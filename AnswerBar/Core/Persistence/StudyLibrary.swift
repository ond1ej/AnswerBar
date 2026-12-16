import AnswerBarKit
import Foundation
import OSLog

/// A document in the Study Library. Only its extracted text is kept (in chunks), never the original file.
nonisolated struct StudyDocument: Codable, Identifiable, Hashable, Sendable {
    enum Status: Codable, Hashable, Sendable {
        case processing
        case ready
        case failed(String)
    }

    var id: UUID
    var title: String
    var kind: StudyTextExtractor.Kind
    var importedAt: Date
    var enabled: Bool
    var status: Status
    var characterCount: Int
    var chunkCount: Int
}

/// Study materials the user imports. Text is extracted and indexed locally (BM25); only the
/// few most relevant passages for a capture are sent to the AI provider, never whole documents.
@Observable
final class StudyLibrary {
    private(set) var documents: [StudyDocument] = []
    private(set) var index = SearchIndex(chunks: [])
    private(set) var lastError: String?

    @ObservationIgnored private var chunksByDocument: [UUID: [TextChunk]] = [:]
    @ObservationIgnored private let directory: URL?
    @ObservationIgnored private let log = Logger(subsystem: "app.answerbar.mac", category: "study")

    init(directory: URL? = try? AppDirectories.studyLibrary()) {
        self.directory = directory
        load()
    }

    var enabledDocumentIDs: Set<UUID> {
        Set(documents.filter { $0.enabled && $0.status == .ready }.map(\.id))
    }

    var readyCount: Int { documents.filter { $0.status == .ready }.count }

    // MARK: Import

    /// Imports files picked or dropped by the user (security-scoped URLs).
    func importFiles(_ urls: [URL]) async {
        for url in urls {
            await importFile(url)
        }
    }

    private func importFile(_ url: URL) async {
        let id = UUID()
        let title = url.deletingPathExtension().lastPathComponent
        guard let kind = StudyTextExtractor.kind(for: url) else {
            lastError = StudyTextExtractor.Failure.unsupported(url.pathExtension).localizedDescription
            return
        }
        documents.append(StudyDocument(id: id, title: title, kind: kind, importedAt: Date(), enabled: true,
                                       status: .processing, characterCount: 0, chunkCount: 0))
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        do {
            let (_, text) = try await StudyTextExtractor.extract(from: url)
            let chunks = TextChunker.chunk(text: text, documentID: id, title: title)
            chunksByDocument[id] = chunks
            try saveChunks(chunks, for: id)
            update(id) {
                $0.status = .ready
                $0.characterCount = text.count
                $0.chunkCount = chunks.count
            }
        } catch {
            log.error("Study import failed: \(error.localizedDescription, privacy: .public)")
            update(id) { $0.status = .failed(error.localizedDescription) }
        }
        rebuildIndex()
        saveLibrary()
    }

    // MARK: Management

    func setEnabled(_ enabled: Bool, for id: UUID) {
        update(id) { $0.enabled = enabled }
        rebuildIndex()
        saveLibrary()
    }

    func rename(_ id: UUID, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        update(id) { $0.title = trimmed }
        saveLibrary()
    }

    func delete(_ id: UUID) {
        documents.removeAll { $0.id == id }
        chunksByDocument[id] = nil
        if let url = chunkURL(for: id) { try? FileManager.default.removeItem(at: url) }
        rebuildIndex()
        saveLibrary()
    }

    func deleteAll() {
        for document in documents { delete(document.id) }
    }

    /// Local-only search for the library window.
    func search(_ query: String, limit: Int = 8) -> [SearchIndex.Hit] {
        index.search(query, limit: limit, allowedDocuments: enabledDocumentIDs)
    }

    // MARK: Persistence

    private func update(_ id: UUID, _ change: (inout StudyDocument) -> Void) {
        guard let i = documents.firstIndex(where: { $0.id == id }) else { return }
        change(&documents[i])
    }

    private func rebuildIndex() {
        let enabled = enabledDocumentIDs
        index = SearchIndex(chunks: chunksByDocument.filter { enabled.contains($0.key) }.flatMap(\.value))
    }

    private var libraryURL: URL? { directory?.appendingPathComponent("library.json") }

    private func chunkURL(for id: UUID) -> URL? {
        directory?.appendingPathComponent("\(id.uuidString).chunks.json")
    }

    private func saveChunks(_ chunks: [TextChunk], for id: UUID) throws {
        guard let url = chunkURL(for: id) else { return }
        try JSONEncoder().encode(chunks).write(to: url, options: .atomic)
    }

    private func saveLibrary() {
        guard let url = libraryURL else { return }
        do {
            // Documents still processing are saved as failed so a crash never leaves them stuck.
            let snapshot = documents.map { doc -> StudyDocument in
                var d = doc
                if d.status == .processing { d.status = .failed("Import was interrupted.") }
                return d
            }
            try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
        } catch {
            lastError = "The Study Library could not be saved: \(error.localizedDescription)"
        }
    }

    private func load() {
        guard let url = libraryURL, let data = try? Data(contentsOf: url),
              let stored = try? JSONDecoder().decode([StudyDocument].self, from: data) else { return }
        documents = stored
        for document in stored where document.status == .ready {
            if let chunkURL = chunkURL(for: document.id), let data = try? Data(contentsOf: chunkURL),
               let chunks = try? JSONDecoder().decode([TextChunk].self, from: data) {
                chunksByDocument[document.id] = chunks
            } else {
                update(document.id) { $0.status = .failed("Indexed text is missing. Import the file again.") }
            }
        }
        rebuildIndex()
    }
}
