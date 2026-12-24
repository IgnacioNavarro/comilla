import Foundation
import Testing
@testable import Comilla

struct PhraseTests {
    @Test func emptyListRestoresDictation() {
        let empty = Phrases(.english, text: "  \n\t \r\n ", enabled: true)
        #expect(empty.lines.isEmpty)
        #expect(!empty.enabled)
        #expect(empty.problem == nil)
    }

    @Test func validateSpelling() {
        for text in ["¿Qué hora es?\nqué hora es", "!!!!", "Son las 11", "Sí 🙂",
                     String(repeating: "a", count: 161)] {
            #expect(Phrases(.spanish, text: text, enabled: true).problem != nil)
        }
        let text = "  ¿Qué día es hoy?\r\n ¡Mañana!  "
        let list = Phrases(.spanish, text: text, enabled: true)
        #expect(list.problem == nil)
        #expect(list.lines == ["¿Qué día es hoy?", "¡Mañana!"])
    }

    @Test func independentLanguageSettings() throws {
        let suite = "ComillaTest.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        Phrases(.english, text: "I’ll be right back.", enabled: false).save(to: defaults)
        Phrases(.spanish, text: "Vuelvo pronto.", enabled: true).save(to: defaults)
        #expect(!Phrases(.english, defaults: defaults).enabled)
        #expect(Phrases(.english, defaults: defaults).lines == ["I’ll be right back."])
        #expect(Phrases(.spanish, defaults: defaults).enabled)
        #expect(Phrases(.spanish, defaults: defaults).lines == ["Vuelvo pronto."])
    }

    @Test func tokenizesSubwordsAndLetters() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try "<blank>\n<unk>\n▁HI\n▁I\n'\nM\n▁SAM\n<eos>\n".write(to: file, atomically: true, encoding: .utf8)
        let en = Phrases(.english, text: "Hi, I’m Sam!", enabled: true)
        #expect(try en.header(vocabulary: file) == Data("2 3 4 5 6\n\n".utf8))
        try "<blank>\n<unk>\n<space>\ns\ní\ny\no\n<eos>\n".write(to: file, atomically: true, encoding: .utf8)
        let es = Phrases(.spanish, text: "Sí, soy yo.", enabled: true)
        #expect(try es.header(vocabulary: file) == Data("3 4 2 3 6 5 2 5 6\n\n".utf8))
    }

    @Test func vocabularyHasItsOwnList() throws {
        let suite = "ComillaTest.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        Phrases(.english, text: "See you soon.", enabled: false).save(to: defaults)
        #expect(!Phrases(.english, kind: .vocabulary, defaults: defaults).enabled)
        Phrases(.english, kind: .vocabulary, text: "GraphQL", enabled: true).save(to: defaults)
        #expect(Phrases(.english, kind: .vocabulary, defaults: defaults).enabled)
        #expect(Phrases(.english, kind: .vocabulary, defaults: defaults).lines == ["GraphQL"])
        #expect(!Phrases(.english, defaults: defaults).enabled)
        #expect(Phrases(.english, defaults: defaults).lines == ["See you soon."])
        #expect(Phrases(.english, kind: .vocabulary, text: "k8s", enabled: true).problem?.contains("term 1") == true)
    }

    @Test(arguments: [
        ("OPEN THE GRAPHQL SCHEMA", "Open the GraphQL schema"),
        ("ROTATE THE API KEY NOW", "Rotate the API key now"),
        ("THE API IS DOWN", "The API is down"),
        ("IPHONE AND I", "iPhone and I"),
        ("KUBERNETES IS UP", "Kubernetes is up"),
        ("GRAPHQLS", "Graphqls")
    ])
    func restoresSavedSpelling(output: String, expected: String) {
        let list = Phrases(.english, kind: .vocabulary,
                           text: "GraphQL\nAPI\nAPI key\niPhone\nkubernetes", enabled: true)
        #expect(Language.english.format(output, vocabulary: list) == expected)
    }
}
