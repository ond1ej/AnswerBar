import AnswerBarKit
import SwiftUI

/// Browse, search, filter and delete saved sessions.
struct HistoryView: View {
    @Environment(HistoryStore.self) private var history
    @Environment(SettingsStore.self) private var store
    @State private var query = ""
    @State private var providerFilter: String?
    @State private var selection: UUID?
    @State private var confirmClear = false

    var body: some View {
        let entries = history.filtered(query: query, provider: providerFilter)
        NavigationSplitView {
            List(entries, id: \.sessionID, selection: $selection) { entry in
                HistoryRow(entry: entry)
                    .contextMenu {
                        Button("Delete", role: .destructive) { delete(entry) }
                    }
            }
            .overlay {
                if entries.isEmpty {
                    ContentUnavailableView(query.isEmpty ? "No History" : "No Matches",
                                           systemImage: "clock.arrow.circlepath",
                                           description: Text(emptyDescription))
                }
            }
            .searchable(text: $query, placement: .sidebar, prompt: "Search questions")
            .navigationSplitViewColumnWidth(min: 260, ideal: 300)
            .onDeleteCommand {
                if let selection, let entry = history.entry(for: selection) { delete(entry) }
            }
        } detail: {
            if let selection, let entry = history.entry(for: selection), let session = history.session(for: entry) {
                SessionDetailView(session: session)
            } else {
                ContentUnavailableView("Select a Session", systemImage: "list.bullet.rectangle")
            }
        }
        .toolbar {
            ToolbarItem {
                Picker("Provider", selection: $providerFilter) {
                    Text("All Providers").tag(String?.none)
                    ForEach(history.providerNames, id: \.self) { Text($0).tag(String?.some($0)) }
                }
            }
            ToolbarItem {
                Button("Clear History", systemImage: "trash", role: .destructive) { confirmClear = true }
                    .disabled(history.entries.isEmpty)
            }
        }
        .confirmationDialog("Delete all History?", isPresented: $confirmClear) {
            Button("Delete All", role: .destructive) {
                selection = nil
                history.clearAll()
            }
        } message: {
            Text("This permanently deletes \(history.entries.count) saved session(s). It cannot be undone.")
        }
        .onAppear { history.refresh() }
    }

    private var emptyDescription: String {
        if !query.isEmpty { return "No saved question matches “\(query)”." }
        return store.settings.historyEnabled ? "Completed captures appear here." : "History is turned off in Settings."
    }

    private func delete(_ entry: HistoryEntry) {
        if selection == entry.sessionID { selection = nil }
        history.delete(entry)
    }
}

struct HistoryRow: View {
    let entry: HistoryEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(entry.createdAt, format: .dateTime.day().month().year().hour().minute())
                .font(.headline)
            Text("\(entry.questionCount) question\(entry.questionCount == 1 ? "" : "s") · \(entry.providerName)")
                .font(.caption)
                .foregroundStyle(.secondary)
            if entry.unresolvedCount > 0 {
                Text("\(entry.unresolvedCount) unresolved")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 2)
    }
}

struct SessionDetailView: View {
    let session: CompletedSession

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VerificationSummaryView(provider: session.provider, summary: session.verification,
                                        date: session.createdAt, unsupportedCount: session.unsupportedQuestionCount)
                ForEach(session.questions) { question in
                    QuestionResultView(question: question)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
