import AnswerBarKit
import Foundation
import OSLog
import SwiftData

/// One completed capture session in History. The full result is stored as JSON in `payload`;
/// screenshots are never stored.
@Model
final class HistoryEntry {
    @Attribute(.unique) var sessionID: UUID
    var createdAt: Date
    var providerName: String
    var model: String
    var questionCount: Int
    var unresolvedCount: Int
    /// Lower-cased, diacritic-folded question and option text for local search.
    var searchText: String
    var payload: Data

    init(sessionID: UUID, createdAt: Date, providerName: String, model: String, questionCount: Int,
         unresolvedCount: Int, searchText: String, payload: Data) {
        self.sessionID = sessionID
        self.createdAt = createdAt
        self.providerName = providerName
        self.model = model
        self.questionCount = questionCount
        self.unresolvedCount = unresolvedCount
        self.searchText = searchText
        self.payload = payload
    }
}

/// Local History of completed sessions (SwiftData). Respects the enable switch and retention.
@Observable
final class HistoryStore {
    private(set) var entries: [HistoryEntry] = []
    private(set) var lastError: String?

    @ObservationIgnored private let container: ModelContainer?
    @ObservationIgnored private let isEnabled: () -> Bool
    @ObservationIgnored private let retentionDays: () -> Int
    @ObservationIgnored private let log = Logger(subsystem: "app.answerbar.mac", category: "history")

    init(inMemory: Bool = false, isEnabled: @escaping () -> Bool, retentionDays: @escaping () -> Int) {
        self.isEnabled = isEnabled
        self.retentionDays = retentionDays
        do {
            let configuration: ModelConfiguration
            if inMemory {
                configuration = ModelConfiguration(isStoredInMemoryOnly: true)
            } else {
                let directory = try AppDirectories.applicationSupport()
                configuration = ModelConfiguration(url: directory.appendingPathComponent("History.store"))
            }
            container = try ModelContainer(for: HistoryEntry.self, configurations: configuration)
        } catch {
            container = nil
            lastError = "History is unavailable: \(error.localizedDescription)"
            log.error("History store failed to open: \(error.localizedDescription, privacy: .public)")
        }
        refresh()
    }

    private var context: ModelContext? { container?.mainContext }

    func refresh() {
        guard let context else { return }
        let descriptor = FetchDescriptor<HistoryEntry>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
        entries = (try? context.fetch(descriptor)) ?? []
    }

    /// Stores a completed session once. Ignored while History is disabled.
    func add(_ session: CompletedSession) throws {
        guard isEnabled(), let context else { return }
        let id = session.id
        let existing = FetchDescriptor<HistoryEntry>(predicate: #Predicate { $0.sessionID == id })
        if (try context.fetchCount(existing)) > 0 { return }
        let payload = try JSONEncoder().encode(session)
        let search = session.questions.map { q in
            ([q.displayNumber, q.text] + q.options.map(\.text)).joined(separator: " ")
        }.joined(separator: " ")
        context.insert(HistoryEntry(
            sessionID: session.id, createdAt: session.createdAt,
            providerName: session.provider?.providerName ?? "Unknown",
            model: session.provider?.model ?? "",
            questionCount: session.questions.count,
            unresolvedCount: session.questions.filter { !$0.isResolved }.count,
            searchText: TextUtil.fold(search), payload: payload))
        try context.save()
        purgeExpired()
        refresh()
    }

    func session(for entry: HistoryEntry) -> CompletedSession? {
        try? JSONDecoder().decode(CompletedSession.self, from: entry.payload)
    }

    func entry(for sessionID: UUID) -> HistoryEntry? {
        entries.first { $0.sessionID == sessionID }
    }

    func filtered(query: String, provider: String?) -> [HistoryEntry] {
        let folded = TextUtil.fold(query).trimmingCharacters(in: .whitespaces)
        return entries.filter { entry in
            (provider == nil || entry.providerName == provider) &&
            (folded.isEmpty || entry.searchText.contains(folded) || TextUtil.fold(entry.model).contains(folded))
        }
    }

    var providerNames: [String] { Array(Set(entries.map(\.providerName))).sorted() }

    func delete(_ entry: HistoryEntry) {
        guard let context else { return }
        context.delete(entry)
        saveDeletion(in: context, action: "delete the session")
    }

    func clearAll() {
        guard let context else { return }
        do {
            try context.delete(model: HistoryEntry.self)
        } catch {
            report("Could not clear History", error)
        }
        saveDeletion(in: context, action: "clear History")
    }

    /// Retention value meaning "keep until the user deletes it".
    static let keepForever = 0

    /// Deletes entries older than the retention period (`keepForever` keeps everything).
    func purgeExpired(now: Date = Date()) {
        let days = retentionDays()
        guard days != Self.keepForever, days > 0, let context,
              let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: now) else { return }
        let old = FetchDescriptor<HistoryEntry>(predicate: #Predicate { $0.createdAt < cutoff })
        do {
            for entry in try context.fetch(old) { context.delete(entry) }
        } catch {
            report("Could not remove expired History", error)
            return
        }
        saveDeletion(in: context, action: "remove expired History")
    }

    /// Saves a deletion; on failure rolls it back and says so, so the list never shows a
    /// deletion that did not happen on disk.
    private func saveDeletion(in context: ModelContext, action: String) {
        do {
            try context.save()
            lastError = nil
        } catch {
            context.rollback()
            report("Could not \(action)", error)
        }
        refresh()
    }

    private func report(_ message: String, _ error: Error) {
        lastError = "\(message): \(error.localizedDescription)"
        log.error("\(message, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }
}

/// Bridges the session manager (any isolation) to the main-actor History store.
nonisolated struct HistorySinkAdapter: HistorySink {
    let store: HistoryStore

    @concurrent
    func store(_ session: CompletedSession) async throws {
        try await store.add(session)
    }
}
