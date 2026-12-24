import Foundation

/// Only phrases that the user saves go into preferences. Each language has its own lists.
/// Phrases replace free dictation. Vocabulary helps it with names and technical terms.
nonisolated struct Phrases {
    enum Kind: String { case phrases, vocabulary }

    let kind: Kind
    let language: Language
    let lines: [String]
    let enabled: Bool

    init(_ language: Language, kind: Kind = .phrases, text: String, enabled: Bool) {
        self.kind = kind
        self.language = language
        lines = text.split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
        self.enabled = enabled && !lines.isEmpty
    }

    init(_ language: Language, kind: Kind = .phrases, defaults: UserDefaults = .standard) {
        self.init(language, kind: kind, text: defaults.string(forKey: "\(kind.rawValue).\(language.rawValue)") ?? "",
                  enabled: kind == .vocabulary || defaults.bool(forKey: "match.\(language.rawValue)"))
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(lines.joined(separator: "\n"), forKey: "\(kind.rawValue).\(language.rawValue)")
        if kind == .phrases { defaults.set(enabled, forKey: "match.\(language.rawValue)") }
    }

    var problem: String? {
        guard lines.count <= 50 else { return "Use up to 50 \(kind == .phrases ? "phrases" : "terms")." }
        let item = kind == .phrases ? "phrase" : "term"
        var seen = Set<String>()
        for (i, line) in lines.enumerated() {
            guard line.count <= 160 else { return "Shorten \(item) \(i + 1) to 160 characters." }
            guard let text = normalized(line) else {
                return "Use words and punctuation in \(item) \(i + 1). Spell out numbers."
            }
            guard seen.insert(text).inserted else { return "\(item.capitalized) \(i + 1) repeats an earlier \(item)." }
        }
        return nil
    }

    // Ignore case and punctuation for matching. Insert the exact line the user saved.
    private func normalized(_ line: String) -> String? {
        let english = language == .english
        var text = line.lowercased().replacingOccurrences(of: "’", with: "'")
        if english { text = text.folding(options: .diacriticInsensitive, locale: nil) }
        let alphabet = "abcdefghijklmnopqrstuvwxyz" + (english ? "" : "áéíóúüñ")
        var words = ""
        for character in text {
            if alphabet.contains(character) || (english && character == "'") { words.append(character) }
            else if character.isWhitespace || character.isPunctuation { words.append(" ") }
            else { return nil }
        }
        guard words.contains(where: \.isLetter) else { return nil }
        return words.split(separator: " ").joined(separator: " ")
    }

    /// Put the user's spelling and capitals back into dictated words.
    func restore(_ words: [String]) -> [String] {
        let terms = lines.compactMap { line in
            normalized(line).map { (words: $0.split(separator: " ").map(String.init), line: line) }
        }.sorted { $0.words.count > $1.words.count }
        var result = [String]()
        var rest = words[...]
        while let word = rest.first {
            let term = terms.first { rest.prefix($0.words.count).map { $0.lowercased() } == $0.words }
            result.append(term?.line ?? word)
            rest = rest.dropFirst(term?.words.count ?? 1)
        }
        return result
    }

    /// The English vocabulary has subwords. Spanish has one token per character.
    func header(vocabulary: URL) throws -> Data {
        guard !lines.isEmpty, problem == nil else { throw Recognizer.Failure.noMatch }
        let tokens = try String(contentsOf: vocabulary, encoding: .utf8).split(separator: "\n")
        var ids = [Substring: Int]()
        for (i, token) in tokens.enumerated() { ids[token == "<space>" ? " " : token] = i }
        let longest = language == .english ? tokens.map(\.count).max() ?? 1 : 1
        var header = ""
        for line in lines {
            guard var text = normalized(line) else { throw Recognizer.Failure.noMatch }
            if language == .english { text = "▁" + text.uppercased().replacingOccurrences(of: " ", with: "▁") }
            var rest = text[...]
            var pieces = [String]()
            while !rest.isEmpty {
                var prefix = rest.prefix(longest)
                while !prefix.isEmpty && ids[prefix] == nil { prefix = prefix.dropLast() }
                guard let id = ids[prefix] else { throw Recognizer.Failure.engine }
                pieces.append(String(id))
                rest = rest.dropFirst(prefix.count)
            }
            header += pieces.joined(separator: " ") + "\n"
        }
        return Data((header + "\n").utf8)
    }
}
