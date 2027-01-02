#include "Model.h"
#include <algorithm>
#include <cmath>
#include <map>
#include <random>

// A learned face changes only how the model sees one person. It has new weights for the picture part
// and small add-on weights (LoRA) for the 12 layers after it. The part that knows the language stays the same.
namespace lip {
using namespace mlx::core;
using Random = std::mt19937;

static float uniform(Random& random, float low, float high) {
    return std::uniform_real_distribution<float>(low, high)(random);
}
static int integer(Random& random, int low, int high) {
    return std::uniform_int_distribution<int>(low, high)(random);
}

// A face fits only the model that learned it.
static string fingerprint(const Weights& weights) {
    auto w = contiguous(weights.at("encoder.embed.0.weight"));
    w.eval();
    uint64_t hash = 14695981039346656037u;
    auto bytes = reinterpret_cast<const uint8_t*>(w.data<float16_t>());
    for (size_t i = 0; i < w.nbytes(); ++i) hash = (hash ^ bytes[i]) * 1099511628211u;
    return std::to_string(hash);
}

static string stem(const string& name) { return name.substr(0, name.size() - 2); }

static array add(const array& weight, const array& a, const array& b) {
    return weight + astype(matmul(b, a), weight.dtype());
}

void wear(Weights& weights, const string& path) {
    auto [face, metadata] = load_safetensors(path);
    if (metadata["model"] != fingerprint(weights)) return;
    for (const auto& [name, w] : face) {
        if (name.ends_with(".B")) {
            auto& weight = weights.at(stem(name) + ".weight");
            weight = add(weight, face.at(stem(name) + ".A"), w);
        } else if (!name.ends_with(".A")) {
            weights.insert_or_assign(name, w);
        }
    }
}

// Which source frame to show at each moment. Silent speech is slower and less even than spoken words.
static std::vector<int> pace(int frames, Random& random) {
    constexpr int longest = 300; // Twelve seconds. A longer clip needs too much memory.
    std::vector<int> order(frames);
    std::iota(order.begin(), order.end(), 0);
    auto resample = [&](const std::vector<float>& speed) {
        std::vector<float> time(speed.size());
        std::partial_sum(speed.begin(), speed.end(), time.begin());
        std::vector<int> next;
        for (float t : time)
            next.push_back(order[std::lround((t - time[0]) / (time.back() - time[0]) * (order.size() - 1))]);
        order = next;
    };
    if (integer(random, 0, 1)) {
        float knots[6];
        for (auto& k : knots) k = std::exp(std::normal_distribution<float>(0, 0.22f)(random));
        float length = std::clamp(std::normal_distribution<float>(1.18f, 0.13f)(random), 0.95f, 1.45f);
        std::vector<float> speed(std::max(8, int(frames * length)));
        for (size_t i = 0; i < speed.size(); ++i) {
            float x = 5.f * i / (speed.size() - 1);
            int k = std::min(4, int(x));
            speed[i] = knots[k] + (knots[k + 1] - knots[k]) * (x - k);
        }
        resample(speed);
    }
    resample(std::vector<float>(std::clamp(int(order.size() * uniform(random, 0.85f, 1.2f)), 8, longest), 1));
    return order;
}

// Change the clip a little each time, so the model learns the person and not one recording.
static std::vector<uint8_t> vary(const Sample& sample, Random& random) {
    constexpr int side = Sample::side, crop = 88;
    auto order = pace(sample.frames(), random);
    int n = order.size();
    bool turn = uniform(random, 0, 1) < 0.6f, mirror = integer(random, 0, 1);
    float angle = turn ? uniform(random, -10, 10) * float(M_PI) / 180 : 0;
    float size = turn ? uniform(random, 0.85f, 1.18f) : 1;
    float c = std::cos(angle) / size, s = std::sin(angle) / size;
    int left = integer(random, 0, side - crop), top = integer(random, 0, side - crop);

    std::vector<float> values(n * crop * crop);
    double total = 0;
    for (int row = 0; row < crop; ++row) {
        for (int column = 0; column < crop; ++column) {
            float dx = left + column - side / 2, dy = top + row - side / 2;
            float x = std::clamp(c * dx - s * dy + side / 2, 0.f, side - 1.f);
            float y = std::clamp(s * dx + c * dy + side / 2, 0.f, side - 1.f);
            int x0 = std::min(int(x), side - 2), y0 = std::min(int(y), side - 2);
            float u = x - x0, v = y - y0;
            int target = row * crop + (mirror ? crop - 1 - column : column);
            for (int i = 0; i < n; ++i) {
                auto p = sample.pixels.data() + size_t(order[i]) * side * side + y0 * side + x0;
                float value = (1 - v) * ((1 - u) * p[0] + u * p[1]) + v * ((1 - u) * p[side] + u * p[side + 1]);
                values[size_t(i) * crop * crop + target] = value;
                total += value;
            }
        }
    }
    float mean = total / values.size(), contrast = uniform(random, 0.75f, 1.3f), light = uniform(random, -25, 25);
    std::vector<uint8_t> pixels(values.size());
    for (size_t i = 0; i < values.size(); ++i)
        pixels[i] = std::lround(std::clamp((values[i] - mean) * contrast + mean + light, 0.f, 255.f));
    for (int i = 0; i <= n / 25; ++i) { // Hide a few short moments.
        int length = integer(random, 0, std::min(8, n / 6)), start = integer(random, 0, n - length);
        std::fill_n(pixels.begin() + size_t(start) * crop * crop, size_t(length) * crop * crop, 0);
    }
    return pixels;
}

class Learner : public Model {
public:
    using Model::Model;
    Weights learn(const std::vector<Sample>& samples, const std::function<void(int, int)>& report);

private:
    array loss(const std::vector<uint8_t>& pixels, const std::vector<int>& tokens);
};

// How surprised the decoder is by the sentence that the user read. It has label smoothing of 0.1.
array Learner::loss(const std::vector<uint8_t>& pixels, const std::vector<int>& tokens) {
    encode(pixels, false);
    int size = vocabulary.size(), n = tokens.size() + 1;
    auto input = tokens, target = tokens;
    input.insert(input.begin(), size - 1);
    target.push_back(size - 1);
    auto x = take(weights.at("decoder.embed.0.weight"), array(input.begin(), {1, n}, int32), 0);
    x = x * std::sqrt(float(x.shape(-1))) + sinusoid(arange(n), x.shape(-1));
    auto scores = astype(squeeze(linear(decode(x, {0}), "decoder.output_layer"), 0), float32);
    scores = scores - logsumexp(scores, -1, true);
    auto right = take_along_axis(scores, array(target.begin(), {n, 1}, int32), 1);
    return -sum(0.9f * right + 0.1f / (size - 1) * (sum(scores, 1, true) - right));
}

Weights Learner::learn(const std::vector<Sample>& samples, const std::function<void(int, int)>& report) {
    constexpr int steps = 400, rank = 16;
    constexpr float rate = 3e-4f, lossScale = 64;
    const auto original = weights;
    for (const auto& [_, w] : original) eval(w); // Read the file before the first step needs its memory.

    // Everything that learns has 32 bits. The rest keeps its 16 bits.
    std::map<string, array> start;
    auto key = random::key(0);
    for (const auto& [name, w] : std::map<string, array>(original.begin(), original.end())) {
        if (name.starts_with("encoder.frontend.") || name.starts_with("encoder.embed.0.")) {
            start.emplace(name, astype(w, float32));
        } else if (name.starts_with("encoder.encoders.") && name.ends_with(".weight") && w.ndim() == 2
                   && name.find("linear_pos") == string::npos) {
            auto keys = random::split(key);
            key = keys.first;
            string layer = name.substr(0, name.size() - 7);
            start.emplace(layer + ".A", random::normal({rank, w.shape(1)}, float32, 0, 1 / std::sqrt(float(rank)), keys.second));
            start.emplace(layer + ".B", zeros({w.shape(0), rank}));
        }
    }
    std::vector<string> names;
    std::vector<array> values, first, second, reach;
    for (const auto& [name, w] : start) {
        names.push_back(name);
        values.push_back(w);
        first.push_back(zeros_like(w));
        second.push_back(zeros_like(w));
        // The packed filters contain their batch normalization, so their sizes differ a lot.
        // Move each filter in proportion to its size. An original filter has a size of about 0.22.
        bool picture = name.starts_with("encoder.frontend.");
        if (picture && w.ndim() > 2) {
            std::vector<int> axes(w.ndim() - 1);
            std::iota(axes.begin(), axes.end(), 1);
            reach.push_back(sqrt(mean(w * w, axes, true)) / 0.44f);
        } else {
            reach.push_back(array(picture ? 0.5f : 1.f));
        }
    }
    for (auto& group : {values, first, second, reach}) eval(group);

    std::vector<int> arguments(names.size());
    std::iota(arguments.begin(), arguments.end(), 0);
    Random random(0);
    std::vector<int> queue;
    for (int step = 0; step < steps; ++step) {
        if (queue.empty()) {
            queue.resize(samples.size());
            std::iota(queue.begin(), queue.end(), 0);
            std::shuffle(queue.begin(), queue.end(), random);
        }
        const auto& sample = samples[queue.back()];
        queue.pop_back();
        auto pixels = vary(sample, random);
        auto [value, gradients] = value_and_grad([&](const std::vector<array>& current) {
            for (size_t i = 0; i < names.size(); ++i) {
                const auto& name = names[i];
                if (name.ends_with(".B")) { // Its .A comes just before it.
                    string weight = stem(name) + ".weight";
                    weights.insert_or_assign(weight, add(original.at(weight), current[i - 1], current[i]));
                } else if (!name.ends_with(".A")) {
                    weights.insert_or_assign(name, astype(current[i], float16));
                }
            }
            return loss(pixels, sample.tokens) * lossScale;
        }, arguments)(values);
        weights = original; // Let each merged weight go as soon as its gradient is ready.
        reset();
        auto length = array(0.f);
        for (auto& g : gradients) {
            g = g / lossScale;
            length = length + sum(g * g);
        }
        length = sqrt(length);
        eval(length); // This also computes the gradients.
        eval(gradients);
        float norm = length.item<float>();
        if (std::isfinite(norm)) {
            float now = rate * std::min(1.f, (step + 1) / 10.f)
                * (0.05f + 0.95f * 0.5f * (1 + std::cos(float(M_PI) * step / steps)));
            float limit = std::min(1.f, 5 / (norm + 1e-6f));
            float a = 1 - std::pow(0.9f, step + 1), b = 1 - std::pow(0.98f, step + 1);
            for (size_t i = 0; i < names.size(); ++i) {
                auto g = gradients[i] * limit;
                first[i] = 0.9f * first[i] + 0.1f * g;
                second[i] = 0.98f * second[i] + 0.02f * g * g;
                values[i] = values[i] - now * reach[i] * (first[i] / a) / (sqrt(second[i] / b) + 1e-8f);
            }
            gradients.clear();
            eval(values);
            eval(first);
            eval(second);
        }
        report(step + 1, steps);
    }

    // Keep half of the original. Without it, some people get worse on another day.
    Weights face;
    for (size_t i = 0; i < names.size(); ++i) {
        auto w = names[i].ends_with(".A") ? values[i]
            : names[i].ends_with(".B") ? 0.5f * values[i]
            : 0.5f * (values[i] + astype(original.at(names[i]), float32));
        w = astype(w, float16);
        if (!all(isfinite(w)).item<bool>()) throw std::runtime_error("Invalid tensor values");
        face.emplace(names[i], w);
    }
    return face;
}

void learn(const string& path, const string& output, const std::vector<Sample>& samples,
           const std::function<void(int, int)>& report) {
    auto weights = load_safetensors(path + ".safetensors").first;
    if (Flare::matches(weights)) throw std::runtime_error("This model cannot learn a face");
    Metadata metadata{{"model", fingerprint(weights)}};
    save_safetensors(output, Learner(std::move(weights), path).learn(samples, report), metadata);
}
} // namespace lip
