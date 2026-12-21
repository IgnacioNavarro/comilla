#include "Model.h"
#include <cmath>
#include <fstream>

namespace lip {
using namespace mlx::core;

// Both visual checkpoints use the same residual network and Conformer.
// Each attention head has 64 channels, even in the smaller Spanish model.
Model::Model(const string& path) : weights(load_safetensors(path + ".safetensors").first) {
    std::ifstream tokens(path + ".txt");
    for (string token; std::getline(tokens, token);) vocabulary.push_back(token);
    if (vocabulary.size() != weights.at("decoder.embed.0.weight").shape(0))
        throw std::runtime_error("Mismatched vocabulary");
}

// Keep the optional subword model separate so custom imports still validate
// against the original English visual network.
void Model::loadEnglishLM(const string& path) {
    auto lm = load_safetensors(path).first;
    if (vocabulary.size() != 5049 || lm.at("embed.weight").shape(0) != vocabulary.size()
        || lm.at("decoder.weight").shape(0) != vocabulary.size())
        throw std::runtime_error("Mismatched English language model");
    for (auto& [key, value] : lm) weights.emplace("lm." + key, std::move(value));
    englishLM = true;
}

int Model::beamWidth(bool draft) const {
    // Use the upstream search width only once the utterance is complete.
    if (englishLM && !draft) return 40;
    return vocabulary.size() < 100 ? 12 : 6;
}

array Model::linear(const array& x, const string& name) const {
    return addmm(weights.at(name + ".bias"), x, transpose(weights.at(name + ".weight")));
}

array Model::norm(const array& x, const string& name, float epsilon) const {
    return fast::layer_norm(x, weights.at(name + ".weight"), weights.at(name + ".bias"), epsilon);
}

array Model::feed(const array& x, const string& name) const {
    return linear(maximum(linear(x, name + ".w_1"), array(0)), name + ".w_2");
}

static array swish(const array& x) { return x * sigmoid(x); }

array Model::features(const array& images) const {
    const string root = "encoder.frontend.";
    const string start = root + "frontend3D.0";
    auto x = swish(conv3d(images, weights.at(start + ".weight"), {1, 2, 2}, {2, 3, 3})
                   + weights.at(start + ".bias"));

    // Spatial 3x3 max pooling, preserving time.
    int n = images.shape(1);
    x = pad(squeeze(x, 0), {1, 2}, {1, 1}, {1, 1}, array(-65504, float16));
    x = max(as_strided(x, {n, 22, 22, 3, 3, 64},
                       {46 * 46 * 64, 2 * 46 * 64, 2 * 64, 46 * 64, 64, 1}, 0), {3, 4});
    auto conv = [&](const array& input, const string& name, int stride, int padding) {
        return conv2d(input, weights.at(name + ".weight"), {stride, stride}, {padding, padding})
               + weights.at(name + ".bias");
    };
    for (int layer = 1; layer <= 4; ++layer) {
        for (int block = 0; block < 2; ++block) {
            string p = root + "trunk.layer" + std::to_string(layer) + "." + std::to_string(block);
            bool down = layer > 1 && block == 0;
            auto skip = down ? conv(x, p + ".downsample.0", 2, 0) : x;
            auto y = swish(conv(x, p + ".conv1", down ? 2 : 1, 1));
            x = swish(conv(y, p + ".conv2", 1, 1) + skip);
        }
    }
    return expand_dims(mean(x, {1, 2}), 0);
}

static array sinusoid(const array& positions, int width) {
    auto rate = exp(arange(0, width, 2) * (-std::log(10000.f) / width));
    auto phase = expand_dims(positions, -1) * rate;
    return astype(reshape(stack({sin(phase), cos(phase)}, -1), {1, -1, width}), float16);
}

static array heads(const array& x) {
    return transpose(reshape(x, {x.shape(0), x.shape(1), -1, 64}), {0, 2, 1, 3});
}

static array mergeHeads(const array& x) {
    return reshape(transpose(x, {0, 2, 1, 3}), {x.shape(0), x.shape(2), -1});
}

Keys Model::project(const array& x, const string& name) const {
    return {heads(linear(x, name + ".linear_k")), heads(linear(x, name + ".linear_v"))};
}

array Model::relative(const array& x, const array& positions, const string& name) const {
    int t = x.shape(1);
    auto [k, v] = project(x, name);
    auto q = heads(linear(x, name + ".linear_q"));
    auto p = heads(matmul(positions, transpose(weights.at(name + ".linear_pos.weight"))));
    auto content = matmul(q + expand_dims(weights.at(name + ".pos_bias_u"), 1), swapaxes(k, -1, -2));
    auto offset = matmul(q + expand_dims(weights.at(name + ".pos_bias_v"), 1), swapaxes(p, -1, -2));
    // For query i and key j, select the embedding of their distance i - j.
    int row = 2 * t - 1;
    auto aligned = as_strided(offset, content.shape(), {0, t * row, row - 1, 1}, t - 1);
    auto scores = softmax((content + aligned) * 0.125f, -1, true);
    return linear(mergeHeads(matmul(scores, v)), name + ".linear_out");
}

static array logProb(const array& scores) {
    auto x = astype(squeeze(scores, 1), float32);
    return x - logsumexp(x, -1, true);
}

array Model::encode(const std::vector<uint8_t>& pixels, bool draft) {
    isDraft = draft;
    history.clear();
    video.clear();
    int frames = pixels.size() / (88 * 88);
    auto images = array(pixels.begin(), {1, frames, 88, 88, 1}, uint8);
    auto gray = astype((astype(images, float32) / 255.f - 0.421f) / 0.165f, float16);
    auto x = linear(features(gray), "encoder.embed.0");
    int width = x.shape(-1);
    x = x * std::sqrt(float(width));
    auto positions = sinusoid(arange(frames - 1, -frames, -1), width);
    for (int i = 0; i < 12; ++i) {
        string p = "encoder.encoders." + std::to_string(i);
        x = x + 0.5f * feed(norm(x, p + ".norm_ff_macaron"), p + ".feed_forward_macaron");
        x = x + relative(norm(x, p + ".norm_mha"), positions, p + ".self_attn");
        string c = p + ".conv_module.";
        auto gate = split(linear(norm(x, p + ".norm_conv"), c + "pointwise_cov1"), 2, -1);
        auto y = gate[0] * sigmoid(gate[1]);
        y = conv1d(y, weights.at(c + "depthwise_conv.weight"), 1, 15, 1, width)
            + weights.at(c + "depthwise_conv.bias");
        x = x + linear(swish(y), c + "pointwise_cov2");
        x = x + 0.5f * feed(norm(x, p + ".norm_ff"), p + ".feed_forward");
        x = norm(x, p + ".norm_final");
    }
    x = norm(x, "encoder.after_norm");
    for (int i = 0; i < 6; ++i)
        video.push_back(project(x, "decoder.decoders." + std::to_string(i) + ".src_attn"));
    return logProb(transpose(linear(x, "ctc.ctc_lo"), {1, 0, 2}));
}

array Model::attend(const array& x, const Keys& keys, const string& name) const {
    auto q = heads(linear(x, name + ".linear_q"));
    // The language model attends once per token in 16 layers.
    // Fusion saves time but changes rounding, so use it only for drafts.
    if (isDraft && name.starts_with("lm.")) {
        auto output = fast::scaled_dot_product_attention(q, keys.k, keys.v, 0.125f);
        return linear(mergeHeads(output), name + ".linear_out");
    }
    auto probs = softmax(matmul(q, swapaxes(keys.k, -1, -2)) * 0.125f, -1, true);
    return linear(mergeHeads(matmul(probs, keys.v)), name + ".linear_out");
}

array Model::update(const array& x, const array& parents, const string& name) {
    auto next = project(x, name);
    if (auto old = history.find(name); old != history.end()) {
        next.k = concatenate({take(old->second.k, parents, 0), next.k}, 2);
        next.v = concatenate({take(old->second.v, parents, 0), next.v}, 2);
    }
    history.insert_or_assign(name, next);
    return attend(x, next, name);
}

array Model::step(const std::vector<int>& tokens, const std::vector<int>& parents, int position) {
    int count = tokens.size();
    auto ids = array(tokens.begin(), {count, 1}, int32);
    auto rows = array(parents.begin(), {count}, int32);
    auto x = take(weights.at("decoder.embed.0.weight"), ids, 0);
    x = x * std::sqrt(float(x.shape(-1))) + sinusoid(array({position}), x.shape(-1));
    for (int i = 0; i < 6; ++i) {
        string p = "decoder.decoders." + std::to_string(i);
        x = x + update(norm(x, p + ".norm1"), rows, p + ".self_attn");
        x = x + attend(norm(x, p + ".norm2"), video[i], p + ".src_attn");
        x = x + feed(norm(x, p + ".norm3"), p + ".feed_forward");
    }
    auto scores = logProb(linear(norm(x, "decoder.after_norm"), "decoder.output_layer"));
    if (weights.contains("lm.embed.weight") && !(englishLM && isDraft)) {
        // Auto-AVSR uses different fusion weights for English subwords and Spanish characters.
        float weight = englishLM ? 0.3f : 0.4f;
        auto y = linear(take(weights.at("lm.embed.weight"), ids, 0), "lm.encoder.embed.0");
        y = maximum(norm(y, "lm.encoder.embed.1", 1e-5f), array(0));
        for (int i = 0; i < 16; ++i) {
            string p = "lm.encoder.encoders." + std::to_string(i);
            y = y + update(norm(y, p + ".norm_mha"), rows, p + ".self_attn");
            y = y + feed(norm(y, p + ".norm_ff"), p + ".feed_forward");
        }
        scores = scores + (weight / 0.9f) * logProb(linear(norm(y, "lm.encoder.after_norm"), "lm.decoder"));
    }
    return scores;
}
} // namespace lip
