#include "Model.h"
#include <fstream>
#include <sstream>

namespace lip {
using namespace mlx::core;

// The two upstream networks use the same three naming conventions.
static string convolution(string norm) {
    if (norm.ends_with(".norm.")) return norm.substr(0, norm.size() - 5) + "depthwise_conv.";
    if (norm.ends_with(".1.")) return norm.substr(0, norm.size() - 2) + "0.";
    norm.replace(norm.rfind(".bn"), 3, ".conv");
    return norm;
}

static void requireFinite(const array& x) {
    if (!all(isfinite(x)).item<bool>()) throw std::runtime_error("Invalid tensor values");
}

// A file from Scripts/flare.py is already packed and contains its own tokens.
// No installed model has this layout, so check it with a read of one plain second.
static void packFlare(const Weights& weights, const Metadata& metadata, const string& output) {
    for (const auto& [_, w] : weights) requireFinite(w);
    std::ofstream(output + ".txt") << metadata.at("tokens") << '\n';
    save_safetensors(output + ".safetensors", weights, metadata);
    auto model = Model::open(output);
    requireFinite(model->encode(std::vector<uint8_t>(25 * 88 * 88, 107), false));
    requireFinite(model->step({int(model->vocabulary.size()) - 1}, {0}, 0));
}

// A local import must fit the installed English network and its token table.
void pack(const string& input, const string& output, const string& reference) {
    set_default_device(Device::cpu);
    auto [source, metadata] = load_safetensors(input + ".safetensors");
    if (Flare::matches(source)) return packFlare(source, metadata, output);
    Weights weights;
    std::vector<string> norms;
    for (auto& [name, value] : source) {
        string key = name.starts_with("vsr.") ? name.substr(4) : name;
        if (key.ends_with("running_mean")) norms.push_back(key.substr(0, key.size() - 12));
        if (!weights.emplace(key, value).second) throw std::runtime_error("Duplicate tensor");
    }
    source.clear(); // Free each original after its conversion.
    // Fuse each convolution with its batch normalization before rounding to FP16.
    for (const auto& norm : norms) {
        auto conv = convolution(norm);
        auto scale = weights.at(norm + "weight") / sqrt(weights.at(norm + "running_var") + 1e-5f);
        auto& w = weights.at(conv + "weight");
        if (w.ndim() == 0) throw std::runtime_error("Invalid convolution");
        Shape shape(w.ndim(), 1);
        shape[0] = -1;
        w = w * reshape(scale, shape);
        auto bias = conv + "bias";
        auto b = weights.contains(bias) ? weights.at(bias) : array(0.0f);
        weights.insert_or_assign(bias, weights.at(norm + "bias") + (b - weights.at(norm + "running_mean")) * scale);
        for (auto suffix : {"running_mean", "running_var", "weight", "bias", "num_batches_tracked"})
            weights.erase(norm + suffix);
    }
    // Comilla's packed files already have fused norms and channels-last convolutions.
    if (!norms.empty()) {
        for (auto& [key, w] : weights) {
            if (w.ndim() >= 3) w = moveaxis(w, 1, -1);
            if (key.find("pointwise_cov") != string::npos && w.ndim() == 3) w = squeeze(w, 1);
            w = astype(w, float16);
        }
    }
    if (!reference.empty()) {
        auto expected = load_safetensors(reference + ".safetensors").first;
        if (weights.size() != expected.size()) throw std::runtime_error("Incompatible tensor count");
        for (const auto& [key, w] : weights) {
            const auto& original = expected.at(key);
            if (w.shape() != original.shape() || w.dtype() != original.dtype())
                throw std::runtime_error("Incompatible tensor layout");
            requireFinite(w);
        }
    }
    save_safetensors(output + ".safetensors", std::move(weights));

    std::ifstream table((reference.empty() ? input : reference) + ".txt");
    std::ofstream tokens(output + ".txt");
    tokens.exceptions(std::ios::badbit | std::ios::failbit);
    string line, token;
    if (!std::getline(table, line)) throw std::runtime_error("Missing token table");
    // The English token table has an index column and omits the boundary tokens.
    bool english = line == "<unk> 1";
    if (english) tokens << "<blank>\n";
    do {
        if (english) {
            if (!(std::istringstream(line) >> token)) throw std::runtime_error("Invalid token table");
            tokens << token << '\n';
        } else {
            tokens << line << '\n';
        }
    } while (std::getline(table, line));
    if (english) tokens << "<eos>\n";
    tokens.close();
    Model::open(output); // Check the tokens.
}
} // namespace lip
