#include "Model.h"
#include "Beam.h"
#include <iostream>
#include <iterator>
#include <numeric>
#include <sstream>

namespace lip {
using Phrases = std::vector<std::vector<int>>;

// Score complete phrases with the same weights as free dictation. Leave out the
// Spanish language model. It ignores the video, so it cancels in match().
static std::vector<float> score(Model& model, const std::vector<uint8_t>& pixels, const Phrases& phrases) {
    auto ctc = model.encode(pixels, false);
    mlx::core::eval(ctc);
    int size = model.vocabulary.size(), eos = size - 1;
    Vocabulary none({}, {});
    Search search{ctc.data<float>(), ctc.shape(0), size, none};
    std::vector<Beam> beams(phrases.size(), search.start());
    std::vector<float> scores(phrases.size());
    std::vector<int> tokens(phrases.size()), rows(phrases.size());
    std::iota(rows.begin(), rows.end(), 0);
    size_t longest = 0;
    for (auto& phrase : phrases) longest = std::max(longest, phrase.size());

    for (size_t step = 0; step <= longest; ++step) {
        for (int i : rows) tokens[i] = beams[i].tokens.back();
        auto logits = model.step(tokens, rows, step, false);
        mlx::core::eval(logits);
        for (int i : rows) {
            const float* next = logits.data<float>() + i * size;
            if (step < phrases[i].size()) beams[i] = search.extend(beams[i], i, phrases[i][step], next[phrases[i][step]]);
            else if (step == phrases[i].size()) scores[i] = search.finish(beams[i], next[eos]);
        }
    }
    return scores;
}

// Common words score well with any video. Remove that part with a plain gray
// video of the same length. The model treats a brightness of 107 as zero.
static int match(Model& model, const std::vector<uint8_t>& pixels, const Phrases& phrases) {
    auto scores = score(model, pixels, phrases);
    auto plain = score(model, std::vector<uint8_t>(pixels.size(), 107), phrases);
    for (size_t i = 0; i < scores.size(); ++i) // A phrase that is too long for the clip is no rival.
        scores[i] = scores[i] < 0.01f * impossible ? impossible : scores[i] - plain[i];
    return choose(scores);
}

static string spell(const Model& model, const std::vector<int>& tokens) {
    string text;
    for (int id : tokens) {
        if (id == int(model.vocabulary.size()) - 1) continue; // Start or end of the sentence.
        auto& token = model.vocabulary.at(id);
        if (token == "<space>") text += " ";
        else if (token.starts_with("▁")) text += " " + token.substr(string("▁").size());
        else text += token;
    }
    return text;
}

static string decode(Model& model, const std::vector<uint8_t>& pixels, const Vocabulary& vocabulary, bool draft) {
    auto ctc = model.encode(pixels, draft);
    mlx::core::eval(ctc);
    int size = model.vocabulary.size(), eos = size - 1;
    int width = size < 100 ? 12 : 6;
    Search search{ctc.data<float>(), ctc.shape(0), size, vocabulary};
    std::vector<Beam> beams{search.start()};
    Beam best;
    std::vector<int> candidates(size - 3); // Exclude blank, unknown and end.
    std::iota(candidates.begin(), candidates.end(), 2);

    for (int step = 0; step <= search.frames; ++step) {
        std::vector<int> tokens, parents;
        for (auto& beam : beams) {
            tokens.push_back(beam.tokens.back());
            parents.push_back(beam.parent);
        }
        auto logits = model.step(tokens, parents, step);
        mlx::core::eval(logits);
        std::vector<Beam> next;
        for (int row = 0; row < beams.size(); ++row) {
            const float* scores = logits.data<float>() + row * size;
            float end = search.finish(beams[row], scores[eos]);
            if (end > best.score) {
                next.push_back(beams[row]);
                next.back().tokens.push_back(eos);
                next.back().score = end;
            }
            int count = std::min(width + 2, int(candidates.size()));
            std::partial_sort(candidates.begin(), candidates.begin() + count, candidates.end(),
                              [&](int a, int b) { return scores[a] > scores[b]; });
            std::vector<int> ids(candidates.begin(), candidates.begin() + count);
            for (int id : vocabulary.next(beams[row]))
                if (std::find(ids.begin(), ids.begin() + count, id) == ids.begin() + count) ids.push_back(id);
            for (int id : ids) {
                auto b = search.extend(beams[row], row, id, scores[id]);
                if (b.score > best.score) next.push_back(std::move(b));
            }
        }
        if (next.empty()) break;
        size_t keep = std::min(size_t(width), next.size());
        std::partial_sort(next.begin(), next.begin() + keep, next.end(),
                          [](const Beam& a, const Beam& b) { return a.score > b.score; });
        next.resize(keep);
        beams.clear();
        for (auto& b : next) {
            if (b.tokens.back() == eos) {
                if (b.score > best.score) best = std::move(b);
            } else if (b.score > best.score) {
                beams.push_back(std::move(b));
            }
        }
        if (beams.empty()) break;
    }
    return spell(model, best.tokens);
}

static bool read(std::vector<uint8_t>& pixels) {
    return bool(std::cin.read(reinterpret_cast<char*>(pixels.data()), pixels.size()));
}

static int mistakes(const string& expected, const string& actual) {
    auto words = [](const string& text) {
        std::istringstream input(text);
        return std::vector<string>(std::istream_iterator<string>(input), {});
    };
    auto a = words(expected), b = words(actual);
    std::vector<int> costs(b.size() + 1);
    std::iota(costs.begin(), costs.end(), 0);
    for (size_t i = 0; i < a.size(); ++i) {
        int diagonal = costs[0]++;
        for (size_t j = 0; j < b.size(); ++j) {
            int replace = diagonal + (a[i] != b[j]);
            diagonal = costs[j + 1];
            costs[j + 1] = std::min({replace, diagonal + 1, costs[j] + 1});
        }
    }
    return costs.back();
}

// Read sentences from the private pipe: a line of token IDs, the frame count and 96x96 crops. An empty line ends
// the list. The last six sentences only check the result: print the wrong words with the current and the new face.
static int teach(const string& path, const string& face, const string& output) {
    constexpr size_t checks = 6;
    constexpr int crop = 88, border = (Sample::side - crop) / 2;
    std::vector<Sample> samples;
    for (std::string line; std::getline(std::cin, line) && !line.empty();) {
        std::istringstream input(line);
        auto& sample = samples.emplace_back();
        for (int id; input >> id;) sample.tokens.push_back(id);
        uint32_t frames;
        if (!input.eof() || sample.tokens.empty()) return 2;
        if (!std::cin.read(reinterpret_cast<char*>(&frames), sizeof(frames)) || frames < 8 || frames > 400) return 2;
        sample.pixels.resize(size_t(frames) * Sample::side * Sample::side);
        if (!read(sample.pixels)) return 2;
    }
    if (samples.size() < 4 * checks) return 2;
    std::vector<Sample> held(samples.end() - checks, samples.end());
    samples.resize(samples.size() - checks);
    learn(path, output, samples, [](int step, int steps) { std::cout << step << " " << steps << std::endl; });

    for (const string& current : {face, output}) {
        auto model = Model::open(path, current);
        int wrong = 0;
        for (const auto& sample : held) {
            std::vector<uint8_t> pixels;
            for (int i = 0; i < sample.frames(); ++i) {
                for (int row = 0; row < crop; ++row) {
                    auto start = sample.pixels.begin() + (size_t(i) * Sample::side + row + border) * Sample::side + border;
                    pixels.insert(pixels.end(), start, start + crop);
                }
            }
            wrong += mistakes(spell(*model, sample.tokens), decode(*model, pixels, {model->vocabulary, {}}, false));
        }
        std::cout << "wrong " << wrong << std::endl;
    }
    return 0;
}
} // namespace lip

// Read one or more sequences of 88x88 grayscale mouth crops from a private pipe.
// The high bit of the little-endian frame count marks a draft.
int main(int argc, char** argv) {
    try {
        if (argc == 4 && std::string(argv[1]) == "--pack") {
            lip::pack(argv[2], argv[3]);
            return 0;
        }
        if (argc == 5 && std::string(argv[1]) == "--import") {
            lip::pack(argv[2], argv[3], argv[4]);
            return 0;
        }
        const std::string path = argc > 1 ? argv[1] : "";
        std::string face;
        if (argc > 3 && std::string(argv[2]) == "--face") {
            face = argv[3];
            argc -= 2;
            argv += 2;
        }
        if (argc == 4 && std::string(argv[2]) == "--learn") {
            // Free memory often. A learning step needs much more of it than a read.
            mlx::core::set_cache_limit(size_t(256) << 20);
            return lip::teach(path, face, argv[3]);
        }
        std::string list = argc == 3 ? argv[2] : "";
        if (argc != 2 && list != "--phrases" && list != "--vocabulary") return 2;
        // Each clip length leaves new buffers in the MLX cache. Without a limit it grows to several GB.
        mlx::core::set_cache_limit(size_t(512) << 20);
        auto network = lip::Model::open(path, face);
        auto& model = *network;
        lip::Phrases phrases;
        if (argc == 3) {
            // Read token IDs through the same pipe. Keep private phrases out of argv.
            std::string line;
            while (std::getline(std::cin, line) && !line.empty()) {
                std::istringstream input(line);
                auto& ids = phrases.emplace_back();
                for (int id; input >> id;) {
                    if (id < 2 || id >= int(model.vocabulary.size()) - 1) return 2;
                    ids.push_back(id);
                }
                if (!input.eof() || ids.empty()) return 2;
            }
            if (phrases.empty()) return 2;
        }
        // Both lists use the same format. Phrases replace dictation. Vocabulary guides it.
        lip::Vocabulary vocabulary(model.vocabulary, {});
        if (list == "--vocabulary") {
            vocabulary = {model.vocabulary, phrases};
            phrases.clear();
        }
        uint32_t frames;
        while (std::cin.read(reinterpret_cast<char*>(&frames), sizeof(frames))) {
            constexpr uint32_t draftFlag = 1u << 31;
            bool draft = (frames & draftFlag) != 0;
            frames &= ~draftFlag;
            if (frames == 0 || frames > 400) return 2;
            std::vector<uint8_t> pixels(frames * 88 * 88);
            if (!lip::read(pixels)) return 2;
            std::cout << (phrases.empty() ? lip::decode(model, pixels, vocabulary, draft)
                                          : std::to_string(lip::match(model, pixels, phrases))) << std::endl;
        }
        return std::cin.gcount() == 0 ? 0 : 2;
    } catch (const std::exception& e) {
        std::cerr << "Recognition failed: " << e.what() << std::endl;
        return 1;
    }
}
