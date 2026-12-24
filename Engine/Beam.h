#pragma once

#include <algorithm>
#include <cmath>
#include <numeric>
#include <string>
#include <unordered_map>
#include <vector>

namespace lip {
// CTC groups runs of the same symbol. A blank separates repeated symbols.
// Keep both paths for every time step so beams can share their prefix.
constexpr float impossible = -1e20f;

inline float logAdd(float a, float b) {
    float diff = std::abs(a - b);
    return std::max(a, b) + (diff > 18 ? 0.f : std::log1p(std::exp(-diff)));
}

struct Paths {
    float blank = impossible;
    float symbol = impossible;
    float total() const { return logAdd(blank, symbol); }
};

struct Beam {
    std::vector<int> tokens;
    std::vector<Paths> paths;
    float decoder = 0;
    float score = impossible;
    int parent = 0;
    std::string partial;  // The part of a vocabulary term that this beam ends with.
    float earned = 0;     // The bonus for complete terms.
};

// Favor terms from the user's list. Match spelling, not token IDs, because
// the model can split one word into subwords in several ways.
struct Vocabulary {
    std::vector<std::string> pieces;  // Token text. A space marks a word start.
    std::vector<std::string> terms;   // Each term starts with a space.
    std::unordered_map<std::string, int> ids;
    size_t longest = 0;
    float weight = 0.4f;              // Log score per letter. See docs/evaluation.md.

    Vocabulary(const std::vector<std::string>& tokens, const std::vector<std::vector<int>>& list) {
        if (list.empty()) return;
        const std::string mark = "▁";
        for (int id = 0; id < int(tokens.size()); ++id) {
            auto text = tokens[id] == "<space>" ? " " : tokens[id];
            if (text.starts_with(mark)) text = " " + text.substr(mark.size());
            longest = std::max(longest, text.size());
            if (id > 1 && id + 1 < int(tokens.size())) ids[text] = id; // Skip blank, unknown and end.
            pieces.push_back(std::move(text));
        }
        for (auto& line : list) {
            std::string term;
            for (int id : line) term += pieces.at(id);
            terms.push_back(term.starts_with(" ") ? term : " " + term);
        }
    }

    // Tokens that start a term or continue the current one.
    std::vector<int> next(const Beam& beam) const {
        std::vector<int> found;
        for (auto& term : terms) {
            for (size_t from : {size_t(0), beam.partial.size()}) {
                if (from && !term.starts_with(beam.partial)) continue;
                for (size_t n = 1; n <= longest && from + n <= term.size(); ++n)
                    if (auto id = ids.find(term.substr(from, n)); id != ids.end()) found.push_back(id->second);
            }
        }
        std::sort(found.begin(), found.end());
        found.erase(std::unique(found.begin(), found.end()), found.end());
        return found;
    }

    // Keep the bonus only for whole words. A term can start with a shorter term.
    void close(Beam& beam) const {
        size_t whole = 0;
        for (auto& term : terms)
            if ((beam.partial + " ").starts_with(term + " ")) whole = std::max(whole, term.size() - 1);
        beam.earned += weight * whole;
        beam.partial.clear();
    }

    void add(Beam& beam, int id) const {
        if (terms.empty()) return;
        auto starts = [&](const std::string& text) {
            return std::any_of(terms.begin(), terms.end(), [&](auto& term) { return term.starts_with(text); });
        };
        auto& piece = pieces[id];
        bool word = piece.starts_with(" ");
        if (auto longer = beam.partial + piece; (word || !beam.partial.empty()) && starts(longer)) {
            beam.partial = longer;
            return;
        }
        // This piece changes the last word. Only the words before it can count.
        if (!word && !beam.partial.empty()) beam.partial.resize(beam.partial.rfind(' '));
        close(beam);
        if (word && starts(piece)) beam.partial = piece;
    }

    float bonus(const Beam& beam) const {
        return beam.earned + weight * (beam.partial.empty() ? 0 : beam.partial.size() - 1);
    }
};

struct Search {
    const float* ctc;
    int frames;
    int size;
    const Vocabulary& vocabulary;

    Beam start() const {
        Beam beam;
        beam.partial = " ";
        beam.tokens.push_back(size - 1);
        beam.paths.resize(frames + 1);
        beam.paths[0].blank = 0;
        for (int t = 0; t < frames; ++t)
            beam.paths[t + 1].blank = beam.paths[t].blank + ctc[t * size];
        return beam;
    }

    Beam extend(const Beam& beam, int row, int id, float score) const {
        Beam next{beam.tokens, {}, beam.decoder + score, impossible, row, beam.partial, beam.earned};
        vocabulary.add(next, id);
        next.tokens.push_back(id);
        next.paths.resize(frames + 1);
        bool repeats = id == beam.tokens.back();
        float prefix = impossible;
        for (int t = 0; t < frames; ++t) {
            const float* probs = ctc + t * size;
            float first = repeats ? beam.paths[t].blank : beam.paths[t].total();
            next.paths[t + 1] = {
                next.paths[t].total() + probs[0],
                logAdd(first, next.paths[t].symbol) + probs[id]
            };
            prefix = logAdd(prefix, first + probs[id]);
        }
        next.score = 0.9f * next.decoder + 0.1f * prefix + vocabulary.bonus(next);
        return next;
    }

    // Score the end token against a complete alignment, not an open prefix.
    float finish(Beam beam, float eos) const {
        vocabulary.close(beam);
        return 0.9f * (beam.decoder + eos) + 0.1f * beam.paths.back().total() + beam.earned;
    }

    // Compare the full CTC alignments with the best score at each frame.
    // Normalize by token count so a short phrase has no automatic advantage.
    int match(const std::vector<std::vector<int>>& phrases) const {
        float peak = 0;
        for (int t = 0; t < frames; ++t) {
            auto row = ctc + t * size;
            peak += *std::max_element(row, row + size);
        }
        float best = INFINITY, second = INFINITY;
        int winner = -1;
        for (int i = 0; i < phrases.size(); ++i) {
            const auto& ids = phrases[i];
            if (ids.empty() || ids.size() > frames) continue;
            Beam beam = start();
            for (int id : ids) beam = extend(beam, 0, id, 0);
            float cost = (peak - beam.paths.back().total()) / ids.size();
            if (cost < best) {
                second = best;
                best = cost;
                winner = i;
            } else {
                second = std::min(cost, second);
            }
        }
        // Reject weak and near-tied matches. Scale both thresholds for the
        // different vocabularies (English subwords and Spanish letters).
        float scale = std::log(float(size));
        return best < 0.55f * scale && second - best > 0.06f * scale ? winner : -1;
    }
};
} // namespace lip
