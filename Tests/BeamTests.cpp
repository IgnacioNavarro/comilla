#include "Beam.h"
#include <cassert>
#include <vector>

// Follow a list of tokens and return the vocabulary bonus after the last one.
static float bonus(const lip::Vocabulary& words, std::vector<int> ids, bool end) {
    lip::Beam beam;
    beam.partial = " ";
    for (int id : ids) words.add(beam, id);
    if (end) words.close(beam);
    return words.bonus(beam) / words.weight;
}

static void vocabulary() {
    std::vector<std::string> tokens{"<blank>", "<unk>", "▁API", "▁KEY", "▁A", "PI", "S", "▁K", "<eos>"};
    lip::Vocabulary words(tokens, {{2}, {2, 3}});
    auto near = [](float a, float b) { return std::abs(a - b) < 1e-4f; };
    assert(near(bonus(words, {2}, true), 3));
    assert(near(bonus(words, {4, 5}, true), 3));      // Another split of the same word.
    assert(near(bonus(words, {2, 3}, true), 7));      // A term can contain a space.
    assert(near(bonus(words, {4}, false), 1));
    assert(near(bonus(words, {4}, true), 0));         // Drop the bonus for part of a word.
    assert(near(bonus(words, {2, 6}, true), 0));      // APIS is a different word.
    assert(near(bonus(words, {2, 7, 6}, true), 3));   // Keep API when KEY does not follow.
    assert(near(bonus(words, {2, 3, 6}, true), 3));
    assert(near(bonus(words, {2, 2}, true), 6));
    lip::Beam beam;
    beam.partial = " A";
    auto next = words.next(beam);
    assert(std::find(next.begin(), next.end(), 5) != next.end());
    assert(lip::Vocabulary(tokens, {}).next(beam).empty());

    std::vector<std::string> letters{"<blank>", "<unk>", "<space>", "s", "í", "<eos>"};
    lip::Vocabulary spanish(letters, {{3, 4}});
    assert(bonus(spanish, {3, 4}, true) > 0);
    assert(bonus(spanish, {3, 2, 3, 4}, true) == bonus(spanish, {3, 4}, true));
    assert(bonus(spanish, {3, 3, 4}, true) == 0);
}

// With just a blank and one letter, enumerate every valid alignment.
int main() {
    vocabulary();
    lip::Vocabulary none({}, {});
    float x = std::log(0.5f);
    std::vector<float> ctc(3 * 4, lip::impossible);
    for (int i = 0; i < 3; ++i) ctc[4 * i] = ctc[4 * i + 2] = x;
    lip::Search search{ctc.data(), 3, 4, none};
    auto empty = search.start();
    auto a = search.extend(empty, 0, 2, 0);
    auto aa = search.extend(a, 0, 2, 0);
    auto check = [](float score, float probability) {
        assert(std::abs(std::exp(score / 0.1f) - probability) < 1e-5f);
    };
    check(a.score, 7.f / 8);
    check(search.finish(empty, 0), 1.f / 8);
    check(search.finish(a, 0), 6.f / 8);
    check(search.finish(aa, 0), 1.f / 8);
    check(search.extend(aa, 0, 2, 0).score, 0);

    // Two distinct symbols separated by a blank.
    std::vector<float> clear(3 * 5, lip::impossible);
    clear[2] = clear[5] = clear[13] = 0;
    lip::Search two{clear.data(), 3, 5, none};
    auto alignment = [&](std::vector<int> ids) {
        auto beam = two.start();
        for (int id : ids) beam = two.extend(beam, 0, id, 0);
        return beam.paths.back().total();
    };
    assert(alignment({2, 3}) == 0);
    assert(alignment({3, 2}) < -1e19f);
    assert(alignment({2, 3, 2, 3}) < -1e19f); // Too long for the clip.
    auto beam = two.extend(two.extend(two.start(), 0, 2, -1), 0, 3, -2);
    assert(std::abs(two.finish(beam, -3) - 0.9f * -6) < 1e-5f);

    assert(lip::choose({1, 9, 2}) == 1);
    assert(lip::choose({9, 8}) == -1);      // Too close to another phrase.
    assert(lip::choose({5}) == -1);         // Weak evidence for the only phrase.
    assert(lip::choose({9}) == 0);
    assert(lip::choose({6.1f}) == 0);       // 3 + log(20) is about 6.
    assert(lip::choose({5.9f}) == -1);
    assert(lip::choose({lip::impossible, 6.1f}) == 1);
    std::vector<float> many(50, 3);         // Many fair phrases add up.
    many[7] = 9;
    assert(lip::choose(many) == -1);
}
