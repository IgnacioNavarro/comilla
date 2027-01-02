#include "Model.h"
#include <cmath>
#include <fstream>

namespace lip {
using namespace mlx::core;

// Both visual checkpoints use the same residual network and Conformer.
// Each attention head has 64 channels, even in the smaller Spanish model.
Model::Model(Weights loaded, const string& path) : weights(std::move(loaded)) {
    std::ifstream tokens(path + ".txt");
    for (string token; std::getline(tokens, token);) vocabulary.push_back(token);
    if (vocabulary.size() != weights.at("decoder.embed.0.weight").shape(0))
        throw std::runtime_error("Mismatched vocabulary");
}

std::unique_ptr<Model> Model::open(const string& path, const string& face) {
    auto weights = load_safetensors(path + ".safetensors").first;
    if (Flare::matches(weights)) return std::make_unique<Flare>(std::move(weights), path);
    if (!face.empty()) wear(weights, face);
    return std::make_unique<Model>(std::move(weights), path);
}

void Model::reset() {
    history.clear();
    video.clear();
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

array swish(const array& x) { return x * sigmoid(x); }

// Each part of the picture network takes its input and then the weight and bias of its convolutions.
static std::vector<array> stem(const std::vector<array>& in) {
    auto x = swish(conv3d(in[0], in[1], {1, 2, 2}, {2, 3, 3}) + in[2]);
    // Spatial 3x3 max pooling, preserving time.
    x = pad(squeeze(x, 0), {1, 2}, {1, 1}, {1, 1}, array(-65504, float16));
    return {max(as_strided(x, {x.shape(0), 22, 22, 3, 3, 64},
                           {46 * 46 * 64, 2 * 46 * 64, 2 * 64, 46 * 64, 64, 1}, 0), {3, 4})};
}

static std::vector<array> residual(const std::vector<array>& in) {
    auto conv = [&](const array& x, int i, int stride, int padding) {
        return conv2d(x, in[i], {stride, stride}, {padding, padding}) + in[i + 1];
    };
    bool down = in.size() > 5;
    auto skip = down ? conv(in[0], 5, 2, 0) : in[0];
    auto y = swish(conv(in[0], 1, down ? 2 : 1, 1));
    return {swish(conv(y, 3, 1, 1) + skip)};
}

array Model::features(const array& images) const {
    // Learning computes each part again instead of keeping it. This saves more than 1 GB. Reading is the same.
    auto run = [&](auto part, const array& x, const string& root, std::initializer_list<const char*> names) {
        std::vector<array> in{x};
        for (string name : names) {
            in.push_back(weights.at(root + name + ".weight"));
            in.push_back(weights.at(root + name + ".bias"));
        }
        return checkpoint(part)(in)[0];
    };
    const string root = "encoder.frontend.";
    auto x = run(stem, images, root, {"frontend3D.0"});
    for (int layer = 1; layer <= 4; ++layer) {
        for (int block = 0; block < 2; ++block) {
            string p = root + "trunk.layer" + std::to_string(layer) + "." + std::to_string(block);
            x = layer > 1 && block == 0 ? run(residual, x, p, {".conv1", ".conv2", ".downsample.0"})
                                        : run(residual, x, p, {".conv1", ".conv2"});
        }
    }
    return expand_dims(mean(x, {1, 2}), 0);
}

array sinusoid(const array& positions, int width) {
    auto rate = exp(arange(0, width, 2) * (-std::log(10000.f) / width));
    auto phase = expand_dims(positions, -1) * rate;
    return astype(reshape(stack({sin(phase), cos(phase)}, -1), {1, -1, width}), float16);
}

array heads(const array& x, int size) {
    return transpose(reshape(x, {x.shape(0), x.shape(1), -1, size}), {0, 2, 1, 3});
}

array mergeHeads(const array& x) {
    return reshape(transpose(x, {0, 2, 1, 3}), {x.shape(0), x.shape(2), -1});
}

Keys Model::project(const array& x, const string& name) const {
    return {heads(linear(x, name + ".linear_k"), headSize), heads(linear(x, name + ".linear_v"), headSize)};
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

array logProb(const array& scores) {
    auto x = astype(squeeze(scores, 1), float32);
    return x - logsumexp(x, -1, true);
}

array scaled(const std::vector<uint8_t>& pixels) {
    int frames = pixels.size() / (88 * 88);
    auto images = array(pixels.begin(), {1, frames, 88, 88, 1}, uint8);
    return astype((astype(images, float32) / 255.f - 0.421f) / 0.165f, float16);
}

array Model::encode(const std::vector<uint8_t>& pixels, bool draft) {
    isDraft = draft;
    reset();
    auto x = linear(features(scaled(pixels)), "encoder.embed.0");
    int frames = x.shape(1), width = x.shape(-1);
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

array Model::attend(const array& x, const Keys& keys, const string& name, bool causal) const {
    auto q = heads(linear(x, name + ".linear_q"), headSize);
    // The Spanish language model attends once per character in 16 layers.
    // Fusion saves time but changes rounding, so use it only for drafts.
    if (isDraft && name.starts_with("lm.")) {
        auto output = fast::scaled_dot_product_attention(q, keys.k, keys.v, 0.125f);
        return linear(mergeHeads(output), name + ".linear_out");
    }
    auto scores = matmul(q, swapaxes(keys.k, -1, -2)) / std::sqrt(float(headSize));
    if (causal) scores = scores + triu(full({x.shape(1), x.shape(1)}, -65504.f, float16), 1);
    auto probs = softmax(scores, -1, true);
    return linear(mergeHeads(matmul(probs, keys.v)), name + ".linear_out");
}

array Model::update(const array& x, const array& parents, const string& name) {
    auto next = project(x, name);
    if (auto old = history.find(name); old != history.end()) {
        next.k = concatenate({take(old->second.k, parents, 0), next.k}, 2);
        next.v = concatenate({take(old->second.v, parents, 0), next.v}, 2);
    }
    history.insert_or_assign(name, next);
    return attend(x, next, name, x.shape(1) > 1); // Only learning reads a complete sentence at once.
}

array Model::decode(array x, const std::vector<int>& parents) {
    auto rows = array(parents.begin(), {int(parents.size())}, int32);
    for (int i = 0; i < 6; ++i) {
        string p = "decoder.decoders." + std::to_string(i);
        x = x + update(norm(x, p + ".norm1"), rows, p + ".self_attn");
        x = x + attend(norm(x, p + ".norm2"), video[i], p + ".src_attn");
        x = x + feed(norm(x, p + ".norm3"), p + ".feed_forward");
    }
    return norm(x, "decoder.after_norm");
}

array Model::step(const std::vector<int>& tokens, const std::vector<int>& parents, int position,
                  bool useLanguageModel) {
    auto ids = array(tokens.begin(), {int(tokens.size()), 1}, int32);
    auto x = take(weights.at("decoder.embed.0.weight"), ids, 0);
    x = x * std::sqrt(float(x.shape(-1))) + sinusoid(array({position}), x.shape(-1));
    auto scores = logProb(linear(decode(x, parents), "decoder.output_layer"));
    if (useLanguageModel && weights.contains("lm.embed.weight")) {
        // Spanish uses a character vocabulary and a companion language model.
        auto rows = array(parents.begin(), {int(parents.size())}, int32);
        auto y = linear(take(weights.at("lm.embed.weight"), ids, 0), "lm.encoder.embed.0");
        y = maximum(norm(y, "lm.encoder.embed.1", 1e-5f), array(0));
        for (int i = 0; i < 16; ++i) {
            string p = "lm.encoder.encoders." + std::to_string(i);
            y = y + update(norm(y, p + ".norm_mha"), rows, p + ".self_attn");
            y = y + feed(norm(y, p + ".norm_ff"), p + ".feed_forward");
        }
        scores = scores + (0.4f / 0.9f) * logProb(linear(norm(y, "lm.encoder.after_norm"), "lm.decoder"));
    }
    return scores;
}
} // namespace lip
