import Foundation
import Testing
@testable import Comilla

@MainActor
struct FaceTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private let side = MouthFrame.learningSide

    /// Move the lips for a time, then hold them still long enough to end the sentence.
    private func read(_ lesson: FaceLesson, frames: Int, from start: inout Int) {
        for i in 0..<(frames + 30) {
            let open = i < frames && i % 6 < 3
            lesson.receive(MouthFrame(time: Double(start + i) / 25, pixels: Data(repeating: open ? 200 : 90, count: side * side),
                                      openness: open ? 0.3 : 0.05))
        }
        start += frames + 30
    }

    @Test func eachSentenceComesByItself() {
        let lesson = FaceLesson()
        lesson.begin()
        var time = 0
        read(lesson, frames: 120, from: &time)
        #expect(lesson.readings.map(\.text) == [FaceLesson.sentences[0]])
        #expect(lesson.sentence == FaceLesson.sentences[1])
        #expect((120...130).contains(lesson.readings[0].frames))
        lesson.goBack()
        #expect(lesson.readings.isEmpty)
        #expect(lesson.sentence == FaceLesson.sentences[0])
    }

    @Test func aShortMovementOrALostFaceIsNoSentence() async throws {
        let lesson = FaceLesson()
        lesson.begin()
        var time = 0
        read(lesson, frames: 20, from: &time)
        #expect(lesson.hint == .short)
        read(lesson, frames: 300, from: &time)
        #expect(lesson.hint == .long)
        #expect(lesson.readings.isEmpty)
        for i in 0..<70 {
            lesson.receive(MouthFrame(time: Double(time + i) / 25, pixels: Data(count: side * side), openness: i % 6 < 3 ? 0.3 : 0.05))
        }
        try await Task.sleep(for: .milliseconds(400))
        lesson.receive(nil)
        #expect(lesson.hint == .noFace)
        time += 80
        read(lesson, frames: 0, from: &time)
        #expect(lesson.readings.isEmpty)
        #expect(lesson.sentence == FaceLesson.sentences[0])
    }

    @Test func skippedSentencesReturnOnlyWhenTheyAreNeeded() {
        let lesson = FaceLesson()
        lesson.begin()
        var time = 0
        for _ in 0..<11 { lesson.skip() }
        while lesson.stage == .reading, lesson.readings.count < FaceLesson.minimum - 1 { read(lesson, frames: 100, from: &time) }
        #expect(lesson.sentence == FaceLesson.sentences[0])
        #expect(lesson.stage == .reading)
        lesson.pause()
        #expect(lesson.stage == .paused)
        lesson.begin()
        while lesson.stage == .reading { read(lesson, frames: 100, from: &time) }
        #expect(lesson.stage == .learning)
        #expect(Set(lesson.readings.map(\.text)).count == FaceLesson.sentences.count)
    }

    @Test func sentencesAreValidAndDifferent() {
        #expect(Phrases(.english, text: FaceLesson.sentences.joined(separator: "\n"), enabled: true).problem == nil)
        #expect(FaceLesson.minimum >= 30)
    }

    @Test func deletesTheLearnedFace() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let files = ModelFiles(contents: root, support: root)
        #expect(!files.hasFace)
        try files.forgetFace()
        try FileManager.default.createDirectory(at: files.face.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: files.face)
        #expect(files.hasFace)
        try files.forgetFace()
        #expect(!files.hasFace)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["COMILLA_MODEL_TESTS"] == "1"))
    func aFailedLessonKeepsTheCurrentFace() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let build = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: ".build")
        let files = ModelFiles(contents: build.appending(path: "Comilla.app/Contents"), support: root)
        try FileManager.default.createDirectory(at: files.face.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: files.face)
        let reading = ModelFiles.Reading(text: FaceLesson.sentences[0], pixels: Data(count: 60 * side * side))
        await #expect(throws: ModelFiles.Failure.learning) { _ = try await files.learnFace(from: [reading]) }
        #expect(try Data(contentsOf: files.face) == Data([1]))
        let left = try FileManager.default.contentsOfDirectory(atPath: files.face.deletingLastPathComponent().path)
        #expect(left == [files.face.lastPathComponent])
    }
}
