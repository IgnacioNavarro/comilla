import Foundation
import Testing
@testable import Comilla

extension Recording {
    func sequences() -> [Data] {
        var copy = self
        copy.endUtterance()
        var results = [Data]()
        while let window = copy.next() { results.append(window.pixels) }
        return results
    }
}

struct RecordingTests {
    private func sample(_ i: Int, fps: Double = 25, still: Bool = false) -> MouthFrame {
        let moving = !still && i % 6 < 3
        return MouthFrame(time: Double(i) / fps, pixels: Data(repeating: moving ? 255 : 0, count: 7744),
                          openness: moving ? 0.3 : 0.05)
    }

    @Test func noSpeech() {
        var recording = Recording()
        #expect(recording.sequences().isEmpty)
        for i in 0..<90 { recording.append(sample(i, still: i != 20)) }
        #expect(recording.sequences().isEmpty)
    }

    @Test func rateConversion() {
        var recording = Recording()
        for i in 0..<60 { recording.append(sample(i, fps: 30)) }
        #expect(recording.sequences().map(\.count) == [50 * 7744])
    }

    @Test func gapDoesNotStretchMissingFrames() {
        var recording = Recording()
        for i in 0..<40 { recording.append(sample(i)) }
        for i in 100..<140 { recording.append(sample(i)) }
        #expect(recording.sequences().map(\.count) == [40 * 7744, 40 * 7744])
    }

    @Test func quietEdgesAndLongSilence() {
        var recording = Recording()
        for i in 0..<300 {
            let talk = (50..<100).contains(i) || (200..<250).contains(i)
            recording.append(sample(i, still: !talk))
        }
        let sizes = recording.sequences().map { $0.count / 7744 }
        #expect(sizes.count == 2)
        #expect(sizes.allSatisfy { (50...70).contains($0) })
    }

    @Test func longClipSplitsWithoutDroppingFrames() {
        var recording = Recording()
        for i in 0..<640 { recording.append(sample(i)) }
        let sizes = recording.sequences().map { $0.count / 7744 }
        #expect(sizes.reduce(0, +) == 640)
        #expect(sizes.allSatisfy { (25...250).contains($0) })
    }

    @Test func words() {
        #expect(Language.english.format("   WHEN I SAID\n I'M HERE  ") == "When I said I'm here")
        #expect(Language.spanish.format("  mañana en españa\n") == "Mañana en españa")
        #expect(Language.spanish.format("  ") == "")
    }

    @MainActor @Test func noMotionNeedsNoModel() async {
        await #expect(throws: Recognizer.Failure.noMotion) {
            let recognizer = Recognizer(language: .english)
            recognizer.finish()
            try await recognizer.run { _, _ in
                Issue.record("Output from silence")
                return false
            }
        }
    }

    @Test func aSlowReaderGetsTheNewestPartialAndEveryEnd() throws {
        var recording = Recording()
        for i in 0..<20 { recording.append(sample(i)) }
        let firstWindow = recording.next()
        let first = try #require(firstWindow)
        #expect(!first.final)
        #expect(first.frames.count == 20)
        #expect(recording.next() == nil)
        for i in 20..<64 { recording.append(sample(i)) }
        #expect(recording.next()?.frames.count == 64)
        for i in 64..<70 { recording.append(sample(i)) }
        #expect(recording.next()?.frames.count == 70)
        for i in 70..<75 { recording.append(sample(i)) }
        for i in 100..<170 { recording.append(sample(i)) }
        for i in 200..<250 { recording.append(sample(i)) }
        let oneWindow = recording.next()
        let one = try #require(oneWindow)
        let twoWindow = recording.next()
        let two = try #require(twoWindow)
        #expect(one.final && two.final)
        #expect(one.frames.count == 75)
        #expect(two.frames.count == 70)
        #expect(recording.next()?.final == false)
        recording.endUtterance()
        #expect(recording.next()?.final == true)
        #expect(recording.next() == nil)
    }

    @Test func aPauseSendsTheLastWordsBeforeStop() throws {
        var recording = Recording()
        for i in 0..<115 { recording.append(sample(i, still: i >= 60)) }
        let clipWindow = recording.next()
        let clip = try #require(clipWindow)
        #expect(clip.final)
        #expect((60...70).contains(clip.frames.count))
        recording.endUtterance()
        #expect(recording.next() == nil)
    }

    @Test func phraseMatchingNeverUsesAnUnfinishedPhrase() {
        var recording = Recording(wholeSentences: true)
        for i in 0..<60 { recording.append(sample(i)) }
        #expect(!recording.hasUpdate)
        for i in 60..<100 { recording.append(sample(i, still: true)) }
        #expect(recording.next()?.final == true)
        #expect(recording.next() == nil)
    }
}

struct LiveWordsTests {
    @Test func confirmsWordsAndFlushesOnlyTheUnwrittenSuffix() {
        var words = LiveWords()
        #expect(words.update("I have a", final: false).isEmpty)
        #expect(words.draft == "I have a")
        #expect(words.update("I have a plan", final: false) == "I have")
        #expect(words.draft == "a plan")
        #expect(words.update("I have a plan", final: false).isEmpty)
        #expect(words.update("I have a plan for you", final: false) == "a")
        #expect(words.update("I have a plan for you", final: true) == "plan for you")
        #expect(words.draft.isEmpty)
        #expect(words.update("again", final: true) == "again")
    }

    @Test func waitsForAnUnstableOpeningToSettle() {
        var words = LiveWords()
        #expect(words.update("Vamos por la", final: false).isEmpty)
        #expect(words.update("Vamos en el tren", final: false).isEmpty)
        #expect(words.update("Vamos en el tren de", final: false) == "Vamos")
        #expect(words.update("Vamos en el tren de mañana", final: false) == "en el tren")
        #expect(words.update("Vamos en el tren de mañana", final: true) == "de mañana")
    }

    @Test func identicalDraftsDoNotConfirmAChangedWord() {
        var words = LiveWords()
        _ = words.update("I need a", final: false)
        #expect(words.update("I need a car", final: false) == "I need")
        #expect(words.update("I need a card for", final: false) == "a")
        #expect(words.update("I need a card for", final: false).isEmpty)
        #expect(words.update("I need a card for tomorrow", final: false).isEmpty)
        #expect(words.draft == "card for tomorrow")
        #expect(words.update("I need a car for tomorrow", final: true) == "car for tomorrow")
    }

    @Test func insertedOrRemovedWordsDoNotRepeatTheLastTypedWord() {
        for (start, end) in [
            ("We can call today", "We can still call today"),
            ("We can still call today", "We can call today"),
        ] {
            var words = LiveWords()
            _ = words.update(start, final: false)
            let first = words.update(start + " if", final: false)
            #expect(first.hasSuffix("call"))
            #expect(words.update(end, final: true) == "today")
        }
    }

    @Test func preservesDeliberateRepetitions() {
        var words = LiveWords()
        _ = words.update("I think so", final: false)
        #expect(words.update("I think so so", final: false) == "I think")
        #expect(words.update("I think so so much", final: true) == "so so much")
        #expect(words.update("I think so", final: true) == "I think so")
    }
}
