#include "Model.h"
#include <cmath>

namespace lip {
using namespace mlx::core;

// FLARE sees the mouth with a ConvNeXt and a Llama-style Conformer. Its decoder has
// the same layers as Auto-AVSR. Scripts/flare.py gives both the same tensor names.
bool Flare::matches(const Weights& weights) { return weights.contains("encoder.stem.0.weight"); }

Flare::Flare(Weights loaded, const string& path) : Model(std::move(loaded), path) {
    headSize = 192;
    epsilon = 1e-5f;
}

array Flare::plain(const array& x, const string& name) const {
    return matmul(x, transpose(weights.at(name + ".weight")));
}

array Flare::rms(const array& x, const string& name) const {
    return fast::rms_norm(x, weights.at(name + ".weight"), 1e-6f);
}

array Flare::gated(const array& x, const string& name) const {
    return plain(swish(plain(x, name + ".gate_proj")) * plain(x, name + ".up_proj"), name + ".down_proj");
}

static array gelu(const array& x) { return x * 0.5f * (1 + erf(x * float(M_SQRT1_2))); }

array Flare::features(const array& images) const {
    const string root = "encoder.";
    auto x = squeeze(conv3d(images, weights.at(root + "stem.0.weight"), {1, 4, 4}, {2, 0, 0}), 0);
    x = norm(x, root + "stem.1", 1e-6f);
    auto conv = [&](const array& input, const string& name, int stride, int padding, int groups) {
        return conv2d(input, weights.at(name + ".weight"), {stride, stride}, {padding, padding}, {1, 1}, groups)
               + weights.at(name + ".bias");
    };
    for (int stage = 0; stage < 4; ++stage) {
        string s = root + "stages." + std::to_string(stage);
        if (stage) {
            string down = root + "downsample." + std::to_string(stage);
            x = conv(norm(x, down + ".0", 1e-6f), down + ".1", 2, stage == 2, 1); // 11x11 needs a border.
        }
        for (auto block : {".0", ".1"}) {
            string p = s + block;
            int width = x.shape(-1), kernel = weights.at(p + ".dwconv.weight").shape(1);
            auto y = norm(conv(x, p + ".dwconv", 1, kernel / 2, width), p + ".norm", 1e-6f);
            x = x + weights.at(p + ".gamma") * linear(gelu(linear(y, p + ".pwconv1")), p + ".pwconv2");
        }
    }
    return expand_dims(norm(mean(x, {1, 2}), root + "trunk_norm", 1e-6f), 0);
}

array Flare::attention(const array& x, const string& name) const {
    auto turn = [](const array& y) { return fast::rope(y, y.shape(-1), false, 1e6f, 1.f, 0); };
    auto q = turn(heads(linear(x, name + ".q_proj")));
    auto k = turn(heads(linear(x, name + ".k_proj")));
    auto v = heads(linear(x, name + ".v_proj"));
    return plain(mergeHeads(fast::scaled_dot_product_attention(q, k, v, 0.125f)), name + ".o_proj");
}

array Flare::convolution(const array& x, const string& name) const {
    auto gate = split(linear(rms(x, name + ".norm1"), name + ".pointwise1"), 2, -1);
    auto y = conv1d(gate[0] * sigmoid(gate[1]), weights.at(name + ".depthwise.weight"), 1, 7, 1, x.shape(-1))
             + weights.at(name + ".depthwise.bias");
    return linear(swish(rms(y, name + ".norm2")), name + ".pointwise2");
}

array Flare::encode(const std::vector<uint8_t>& pixels, bool) {
    reset();
    auto lips = linear(features(scaled(pixels)), "encoder.proj");
    // The network also has inputs for sound and for the whole face. It was trained with both empty.
    auto none = zeros_like(lips);
    auto x = linear(norm(concatenate({none, none, lips}, -1), "encoder.input_norm"), "encoder.embed");
    for (int i = 0; weights.contains("encoder.layers." + std::to_string(i) + ".norm1.weight"); ++i) {
        string p = "encoder.layers." + std::to_string(i);
        x = x + 0.5f * gated(rms(x, p + ".norm1"), p + ".mlp1");
        x = x + attention(rms(x, p + ".norm2"), p + ".self_attn");
        x = x + convolution(x, p + ".conv");
        x = rms(x + 0.5f * gated(rms(x, p + ".norm3"), p + ".mlp2"), p + ".norm4");
    }
    for (int i = 0; i < 6; ++i)
        video.push_back(project(x, "decoder.decoders." + std::to_string(i) + ".src_attn"));
    return logProb(transpose(linear(x, "ctc.ctc_lo"), {1, 0, 2}));
}

array Flare::step(const std::vector<int>& tokens, const std::vector<int>& parents, int position, bool) {
    auto& embed = weights.at("decoder.embed.0.weight");
    int half = embed.shape(-1) / 2;
    auto phase = (position + 2) * exp(arange(0, half) * (-std::log(10000.f) / (half - 1)));
    auto x = take(embed, array(tokens.begin(), {int(tokens.size()), 1}, int32), 0)
             + astype(concatenate({sin(phase), cos(phase)}), float16);
    return logProb(matmul(decode(x, parents), transpose(embed)));
}
} // namespace lip
