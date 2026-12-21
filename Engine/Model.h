#pragma once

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

// Cache attention keys for a single utterance. Each row is one beam.
class Model {
public:
    explicit Model(const string& path);
    void loadEnglishLM(const string& path);
    int beamWidth(bool draft) const;
    array encode(const std::vector<uint8_t>& pixels, bool draft);
    array step(const std::vector<int>& tokens, const std::vector<int>& parents, int position);
    std::vector<string> vocabulary;

private:
    bool englishLM = false;
    bool isDraft = false;
    std::unordered_map<string, array> weights;
    std::vector<Keys> video;
    std::unordered_map<string, Keys> history;

    array linear(const array& x, const string& name) const;
    array norm(const array& x, const string& name, float epsilon = 1e-12f) const;
    array feed(const array& x, const string& name) const;
    array features(const array& images) const;
    array relative(const array& x, const array& positions, const string& name) const;
    Keys project(const array& x, const string& name) const;
    array attend(const array& x, const Keys& keys, const string& name) const;
    array update(const array& x, const array& parents, const string& name);
};
} // namespace lip
