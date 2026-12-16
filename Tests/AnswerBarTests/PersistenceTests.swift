import AnswerBarKit
import Foundation
import Testing
@testable import AnswerBar

@Suite("History")
struct HistoryStoreTests {
    private func store(enabled: Bool = true, retention: Int = 30) -> HistoryStore {
        HistoryStore(inMemory: true, isEnabled: { enabled }, retentionDays: { retention })
    }

    @Test func storesEachSessionExactlyOnce() throws {
        let history = store()
        let session = Fixtures.completed(questions: [Fixtures.question(answers: ["E"])])
        try history.add(session)
        try history.add(session)
        #expect(history.entries.count == 1)
        let entry = try #require(history.entries.first)
        #expect(history.session(for: entry) == session)
        #expect(entry.questionCount == 1)
        #expect(entry.unresolvedCount == 0)
    }

    @Test func disabledHistoryStoresNothing() throws {
        let history = store(enabled: false)
        try history.add(Fixtures.completed(questions: [Fixtures.question(answers: ["A"])]))
        #expect(history.entries.isEmpty)
    }

    @Test func retentionPurgesOldSessions() throws {
        let history = store(retention: 30)
        try history.add(Fixtures.completed(createdAt: Date().addingTimeInterval(-40 * 86_400),
                                           questions: [Fixtures.question(answers: ["A"])]))
        try history.add(Fixtures.completed(questions: [Fixtures.question(answers: ["B"])]))
        #expect(history.entries.count == 1)

        let keepForever = store(retention: 0)
        try keepForever.add(Fixtures.completed(createdAt: Date().addingTimeInterval(-400 * 86_400),
                                               questions: [Fixtures.question(answers: ["A"])]))
        #expect(keepForever.entries.count == 1)
    }

    @Test func searchIsDiacriticAndCaseInsensitive() throws {
        let history = store()
        try history.add(Fixtures.completed(provider: "Anthropic", questions: [
            Fixtures.question(number: "3", text: "Praha je hlavní město České republiky.", answers: ["A"])
        ]))
        try history.add(Fixtures.completed(provider: "OpenAI", questions: [
            Fixtures.question(number: "4", text: "7 × 8", answers: ["B"])
        ]))
        #expect(history.filtered(query: "MESTO ceske", provider: nil).count == 1)
        #expect(history.filtered(query: "", provider: "OpenAI").count == 1)
        #expect(history.filtered(query: "praha", provider: "OpenAI").isEmpty)
        #expect(history.providerNames == ["Anthropic", "OpenAI"])
    }

    @Test func deleteAndClear() throws {
        let history = store()
        for _ in 0..<3 { try history.add(Fixtures.completed(questions: [Fixtures.question(answers: ["A"])])) }
        history.delete(try #require(history.entries.first))
        #expect(history.entries.count == 2)
        history.clearAll()
        #expect(history.entries.isEmpty)
    }

    @Test func storedPayloadHasOnlySessionFields() throws {
        let history = store()
        try history.add(Fixtures.completed(questions: [Fixtures.question(answers: ["A"])]))
        let payload = try #require(history.entries.first).payload
        let object = try #require(try JSONSerialization.jsonObject(with: payload) as? [String: Any])
        // A completed session has no credential fields by construction; only these keys exist.
        #expect(Set(object.keys).isSubset(of: ["id", "createdAt", "completedAt", "displayName", "provider",
                                               "questions", "verification", "unsupportedQuestionCount"]))
        let provider = try #require(object["provider"] as? [String: Any])
        #expect(Set(provider.keys) == ["providerID", "providerName", "model", "authMethod"])
        let text = String(decoding: payload, as: UTF8.self).lowercased()
        for marker in ["bearer", "sk-", "eyj", "refresh_token", "access_token", "password"] {
            #expect(!text.contains(marker))
        }
    }
}

@Suite("Study library")
struct StudyLibraryTests {
    private static let text = """
    Fotosyntéza probíhá v chloroplastech rostlinných buněk. Světelná fáze probíhá na membránách tylakoidů \
    a vzniká při ní ATP a NADPH. Temnostní fáze, Calvinův cyklus, probíhá ve stromatu chloroplastu.

    The mitochondrion is the site of cellular respiration. The Krebs cycle takes place in the mitochondrial \
    matrix, and oxidative phosphorylation happens on the inner membrane.
    """

    @Test func importsSearchesTogglesPersistsAndDeletes() async throws {
        let root = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = root.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("Biologie.txt")
        try Self.text.write(to: source, atomically: true, encoding: .utf8)

        let library = StudyLibrary(directory: storage)
        await library.importFiles([source])
        let document = try #require(library.documents.first)
        #expect(library.documents.count == 1)
        #expect(document.title == "Biologie")
        #expect(document.status == .ready)
        #expect(document.chunkCount >= 1)
        #expect(!library.search("chloroplast stroma").isEmpty)
        #expect(!library.search("Krebs cycle").isEmpty)

        library.setEnabled(false, for: document.id)
        #expect(library.enabledDocumentIDs.isEmpty)
        #expect(library.search("chloroplast").isEmpty)
        library.setEnabled(true, for: document.id)

        // A second instance reads the same library back from disk.
        let reopened = StudyLibrary(directory: storage)
        #expect(reopened.documents.map(\.id) == [document.id])
        #expect(!reopened.search("mitochondrion").isEmpty)

        // Only extracted text is stored, never a copy of the original file.
        let stored = try FileManager.default.contentsOfDirectory(atPath: storage.path)
        #expect(!stored.contains { $0.hasSuffix(".txt") })

        library.delete(document.id)
        #expect(library.documents.isEmpty)
        #expect(StudyLibrary(directory: storage).documents.isEmpty)
        #expect(FileManager.default.fileExists(atPath: source.path), "The user's original file is untouched")
    }

    @Test func rejectsUnsupportedFiles() async throws {
        let root = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("tool.exe")
        try Data([0x4D, 0x5A]).write(to: file)
        let library = StudyLibrary(directory: root.appendingPathComponent("Library"))
        await library.importFiles([file])
        #expect(library.documents.isEmpty)
        #expect(library.lastError != nil)
    }
}
