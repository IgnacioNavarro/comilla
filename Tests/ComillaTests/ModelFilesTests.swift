import Foundation
import Testing
@testable import Comilla

struct ModelFilesTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    @Test func onlyTheBetaBundleCanOfferSpanish() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let files = ModelFiles(contents: root, support: root.appending(path: "Support"))
        try FileManager.default.createDirectory(at: files.folder, withIntermediateDirectories: true)
        try mockModels(in: files.folder)
        #expect(files.languages == [.english, .spanish])
        #expect(Language.spanish.title.contains("Beta"))
        try Data().write(to: root.appending(path: "Resources/English.json"))
        #expect(files.downloadsEnglish)
        #expect(files.languages.isEmpty)
        try FileManager.default.createDirectory(at: files.folder, withIntermediateDirectories: true)
        try mockModels(in: files.folder)
        #expect(files.languages == [.english])
    }

    private func mockModels(in folder: URL) throws {
        for name in ["en.txt", "en.safetensors", "es.txt", "es.safetensors"] {
            try Data([1]).write(to: folder.appending(path: name))
        }
    }

    @Test func englishLMOnlyAppliesToBundledFreeDictation() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let files = ModelFiles(contents: root, support: root)
        try FileManager.default.createDirectory(at: files.folder, withIntermediateDirectories: true)
        let english = files.folder.appending(path: "en")
        func arguments(_ model: URL) -> [String] {
            files.recognitionArguments(model: model, matchingPhrases: false)
        }
        #expect(arguments(english) == [english.path])
        try Data([1]).write(to: english.appendingPathExtension("lm.safetensors"))
        #expect(arguments(english) == [english.path, "--english-lm"])
        #expect(files.recognitionArguments(model: english, matchingPhrases: true) == [english.path, "--phrases"])
        for other in [files.folder.appending(path: "es"), root.appending(path: "en")] {
            try Data([1]).write(to: other.appendingPathExtension("lm.safetensors"))
            #expect(arguments(other) == [other.path])
        }
    }

    @Test func rejectsChangedDownloads() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let asset = ModelFiles.Asset(url: root, sha: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        try Data("abc".utf8).write(to: root)
        try asset.verify(root)
        try Data("abcd".utf8).write(to: root)
        #expect(throws: ModelFiles.Failure.checksum) { try asset.verify(root) }
    }

    @Test func customSelectionAppliesOnlyToEnglishAndRequiresACompleteCopy() throws {
        let suite = "ComillaTest.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let files = ModelFiles(contents: root, support: root)
        let custom = root.appending(path: "Comilla/Models/custom-en-v1")
        try FileManager.default.createDirectory(at: custom, withIntermediateDirectories: true)
        try mockModels(in: custom)
        try "studio.safetensors".write(to: custom.appending(path: "name.txt"), atomically: true, encoding: .utf8)
        let standard = files.folder.appending(path: "en")
        #expect(files.model(for: .english, defaults: defaults) == standard)
        defaults.set(true, forKey: ModelFiles.customPreference)
        #expect(files.model(for: .english, defaults: defaults) == custom.appending(path: "en"))
        #expect(files.model(for: .spanish, defaults: defaults) == files.folder.appending(path: "es"))
        try FileManager.default.removeItem(at: custom.appending(path: "en.txt"))
        #expect(files.customName == nil)
        #expect(files.model(for: .english, defaults: defaults) == standard)
    }

    @Test func rejectsUnrelatedFilesBeforeRunningTheHelper() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let files = ModelFiles(contents: root, support: root)
        try FileManager.default.createDirectory(at: files.folder, withIntermediateDirectories: true)
        try mockModels(in: files.folder)
        for name in ["en.txt", "en.safetensors"] {
            await #expect(throws: ModelFiles.Failure.incompatible) {
                try await files.importEnglish(from: files.folder.appending(path: name))
            }
        }
        #expect(files.customName == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["COMILLA_MODEL_TESTS"] == "1"))
    func importKeepsTheOriginalAndSurvivesAFailedReplacement() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let build = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: ".build")
        let files = ModelFiles(contents: build.appending(path: "Comilla.app/Contents"), support: root)
        let packed = files.folder.appending(path: "en.safetensors")
        try await files.importEnglish(from: packed)
        #expect(files.customName == packed.lastPathComponent)
        let table = root.appending(path: "Comilla/Models/custom-en-v1/en.txt")
        let expected = try Data(contentsOf: files.folder.appending(path: "en.txt"))
        #expect(try Data(contentsOf: table) == expected)

        let incompatible = root.appending(path: "wrong.safetensors")
        var empty = UInt64(8).littleEndian
        let bytes = withUnsafeBytes(of: &empty) { Data($0) } + Data("{}      ".utf8)
        try bytes.write(to: incompatible)
        await #expect(throws: ModelFiles.Failure.incompatible) {
            try await files.importEnglish(from: incompatible)
        }
        #expect(files.customName == packed.lastPathComponent)
        #expect(try Data(contentsOf: table) == expected)
        #expect(try Data(contentsOf: incompatible) == bytes)
        let raw = build.appending(path: "downloads/en.safetensors")
        if FileManager.default.fileExists(atPath: raw.path) {
            let copy = root.appending(path: "My model.safetensors")
            try FileManager.default.copyItem(at: raw, to: copy)
            try await files.importEnglish(from: copy)
            try FileManager.default.removeItem(at: copy)
            #expect(files.customName == copy.lastPathComponent)
            #expect(try Data(contentsOf: table) == expected)
        }
        let models = root.appending(path: "Comilla/Models")
        #expect(try FileManager.default.contentsOfDirectory(atPath: models.path) == ["custom-en-v1"])
    }

    @Test func requiresHTTPSBeforeAnyRequest() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let files = ModelFiles(contents: root, support: root.appending(path: "Support"))
        let asset = #"{"url":"http://example.test/no","sha":""}"#
        let plan = #"{"weights":\#(asset),"tokens":\#(asset)}"#
        try FileManager.default.createDirectory(at: root.appending(path: "Resources"), withIntermediateDirectories: true)
        try Data(plan.utf8).write(to: root.appending(path: "Resources/English.json"))
        await #expect(throws: ModelFiles.Failure.unavailable) {
            try await files.installEnglish(progress: Progress(totalUnitCount: 100))
        }
        #expect(files.languages.isEmpty)
        let parent = files.folder.deletingLastPathComponent()
        #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["COMILLA_DOWNLOAD_TESTS"] == "1"))
    func installsEnglishFromPublishers() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let contents = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: ".build/dmg/Comilla.app/Contents")
        let files = ModelFiles(contents: contents, support: root)
        try #require(files.downloadsEnglish)
        let progress = Progress(totalUnitCount: 100)
        try await files.installEnglish(progress: progress)
        #expect(progress.fractionCompleted == 1)
        #expect(files.languages == [.english])
        #expect(try String(contentsOf: files.folder.appending(path: "en.txt"), encoding: .utf8).hasPrefix("<blank>\n<unk>\n"))
    }
}
