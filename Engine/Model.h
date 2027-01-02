#pragma once

#include <functional>
#include <memory>
#include <mlx/mlx.h>
#include <string>
#include <unordered_map>
#include <vector>

namespace lip {
using mlx::core::array;
using std::string;

void pack(const string& input, const string& output, const string& reference = "");

struct Keys {
    array k, v;
};

using Weights = std::unordered_map<string, array>;
using Metadata = std::unordered_map<string, string>;

// One sentence that the user read from the screen: its tokens and 96x96 grayscale mouth crops.
struct Sample {
    static constexpr int side = 96;
    std::vector<int> tokens;
    std::vector<uint8_t> pixels;
    int frames() const { return pixels.size() / (side * side); }
};

// Teach the model one face. Report each finished step. Write only the learned weights.
void learn(const string& path, const string& output, const std::vector<Sample>& samples,
           const std::function<void(int step, int steps)>& report);
// Put a learned face into the weights. Ignore a face that belongs to another model.
void wear(Weights& weights, const string& face);

// Cache attention keys for a single utterance. Each row is one beam.
class Model {
public:
    // Auto-AVSR and FLARE files use the same extension. Tell them apart by their tensors.
    static std::unique_ptr<Model> open(const string& path, const string& face = "");

    Model(Weights weights, const string& path);
    virtual ~Model() = default;
    virtual array encode(const std::vector<uint8_t>& pixels, bool draft);
    virtual array step(const std::vector<int>& tokens, const std::vector<int>& parents, int position,
                       bool useLanguageModel = true);
    std::vector<string> vocabulary;

protected:
    int headSize = 64;
    float epsilon = 1e-12f;
    Weights weights;
    std::vector<Keys> video;

    void reset();
    array linear(const array& x, const string& name) const;
    array norm(const array& x, const string& name) const { return norm(x, name, epsilon); }
    array norm(const array& x, const string& name, float epsilon) const;
    Keys project(const array& x, const string& name) const;
    array decode(array x, const std::vector<int>& parents);

private:
    bool isDraft = false;
    std::unordered_map<string, Keys> history;

    array feed(const array& x, const string& name) const;
    array features(const array& images) const;
    array relative(const array& x, const array& positions, const string& name) const;
    array attend(const array& x, const Keys& keys, const string& name, bool causal = false) const;
    array update(const array& x, const array& parents, const string& name);
};

// The lip reader of FLARE. The decoder layers are the same as in Auto-AVSR.
class Flare : public Model {
public:
    static bool matches(const Weights& weights);

    Flare(Weights weights, const string& path);
    array encode(const std::vector<uint8_t>& pixels, bool draft) override;
    array step(const std::vector<int>& tokens, const std::vector<int>& parents, int position,
               bool useLanguageModel = true) override;

private:
    array plain(const array& x, const string& name) const;
    array rms(const array& x, const string& name) const;
    array gated(const array& x, const string& name) const;
    array features(const array& images) const;
    array attention(const array& x, const string& name) const;
    array convolution(const array& x, const string& name) const;
};

array scaled(const std::vector<uint8_t>& pixels);
array sinusoid(const array& positions, int width);
array heads(const array& x, int size = 64);
array mergeHeads(const array& x);
array swish(const array& x);
array logProb(const array& scores);
} // namespace lip
