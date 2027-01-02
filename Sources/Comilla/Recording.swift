import Foundation

nonisolated enum Language: String, CaseIterable {
    case english = "en"
    case spanish = "es"

    var title: String { self == .english ? "English" : "Español · Beta" }

    static func installed(in folder: URL) -> [Language] {
        allCases.filter { language in
            ["txt", "safetensors"].allSatisfy { ext in
                let file = folder.appending(path: "\(language.rawValue).\(ext)")
                let attributes = try? file.resourceValues(forKeys: [.fileSizeKey])
                return (attributes?.fileSize ?? 0) > 0
            }
        }
    }

    func format(_ output: String, capitalize: Bool = true, vocabulary: Phrases? = nil) -> String {
        var words = output.split(whereSeparator: \.isWhitespace).map { $0.lowercased() }
        guard !words.isEmpty else { return "" }
        if self == .english {
            for i in words.indices where words[i] == "i" || words[i].hasPrefix("i'") {
                words[i].replaceSubrange(words[i].startIndex...words[i].startIndex, with: "I")
            }
        }
        words = vocabulary?.restore(words) ?? words
        let text = words.joined(separator: " ")
        // Keep the user's capitals in a term such as iPhone.
        guard capitalize, words[0] == words[0].lowercased() else { return text }
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

/// Resample camera frames at 25 fps. Keep completed utterances until the
/// recognizer takes them. A partial read always uses the freshest frames.
nonisolated struct Recording {
    struct Window {
        let frames: [MouthFrame]
        let final: Bool

        var pixels: Data {
            var bytes = Data(capacity: frames.reduce(0) { $0 + $1.pixels.count })
            for frame in frames { bytes.append(frame.pixels) }
            return bytes
        }
    }

    private let wholeSentences: Bool
    private let side: Int
    private var ready = [Window]()
    private var frames = [MouthFrame]()
    private var previous: MouthFrame?
    private var nextTime = 0.0
    private var lastMotion = 0
    private var lastRead = 0

    /// Whole sentences wait for a longer pause. They have no partial reads.
    init(wholeSentences: Bool = false, side: Int = MouthFrame.side) {
        self.wholeSentences = wholeSentences
        self.side = side
    }

    mutating func append(_ frame: MouthFrame) {
        guard frame.time.isFinite, frame.openness.isFinite,
              frame.pixels.count == side * side else { return }
        defer { previous = frame }
        guard let previous, frame.time > previous.time, frame.time - previous.time < 0.32 else {
            endUtterance()
            sample(frame)
            nextTime = frame.time + 0.04
            return
        }
        while nextTime <= frame.time + 0.0001 {
            sample(nextTime - previous.time < frame.time - nextTime ? previous : frame)
            nextTime += 0.04
        }
    }

    private mutating func sample(_ frame: MouthFrame) {
        frames.append(frame)
        guard frames.count >= 6 else { return }
        // Ignore one bad landmark. Smaller movements can sustain speech
        // once it has started. Keep four frames before the first movement.
        let gaps = frames.suffix(6).map(\.openness).sorted()
        if gaps[4] - gaps[1] > (lastMotion == 0 ? 0.043 : 0.030) {
            lastMotion = frames.count
        }
        if lastMotion == 0 {
            if frames.count >= 10 { frames.removeFirst() }
        } else if wholeSentences && lastMotion > 250 {
            finish()
        } else if frames.count - lastMotion >= (wholeSentences ? 24 : 15) {
            finish()
        } else if !wholeSentences, frames.count >= 230 {
            // Split continuous speech near closed lips, after the last partial
            // read. Reserve at least one second for the next window.
            let cut = (190...205).min { frames[$0].openness < frames[$1].openness } ?? 190
            ready.append(Window(frames: Array(frames.prefix(cut)), final: true))
            frames.removeFirst(cut)
            lastMotion -= cut
            lastRead = 0
        }
    }

    mutating func endUtterance() {
        finish()
        previous = nil
    }

    private mutating func finish() {
        if lastMotion > 0, frames.count >= 10 {
            ready.append(Window(frames: Array(frames.prefix(lastMotion + 4)), final: true))
        }
        frames = []
        lastMotion = 0
        lastRead = 0
    }

    var hasFinal: Bool { !ready.isEmpty }
    var isMoving: Bool { lastMotion > 0 }

    var hasUpdate: Bool {
        if hasFinal { return true }
        // Keep the 400 ms cadence even if one read runs late. Require fresh
        // motion before spending another pass on nearly identical frames.
        return !wholeSentences && (20...190).contains(frames.count)
            && frames.count / 10 > lastRead / 10 && lastMotion > lastRead + 3
    }

    mutating func next() -> Window? {
        if !ready.isEmpty { return ready.removeFirst() }
        guard hasUpdate else { return nil }
        lastRead = frames.count
        return Window(frames: frames, final: false)
    }
}
