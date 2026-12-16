import AnswerBarKit
import SwiftUI
import UniformTypeIdentifiers

/// Import, enable/disable, search and delete study materials.
struct StudyLibraryView: View {
    @Environment(StudyLibrary.self) private var library
    @Environment(SettingsStore.self) private var store
    @State private var showImporter = false
    @State private var isImporting = false
    @State private var isDropTargeted = false
    @State private var query = ""
    @State private var pendingDelete: StudyDocument?

    var body: some View {
        VStack(spacing: 0) {
            if !store.settings.studyLibraryEnabled {
                Label("Study materials are not used during analysis. Turn them on in Settings → Study Library.",
                      systemImage: "info.circle")
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(.yellow.opacity(0.15))
            }
            List {
                Section("Documents") {
                    if library.documents.isEmpty {
                        Text("Add PDFs, notes, Word documents or photos of your textbook. Drop files here or use Add Files.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(library.documents) { document in
                        StudyDocumentRow(document: document) {
                            pendingDelete = document
                        }
                    }
                }
                if !query.isEmpty {
                    Section("Matching passages (searched on this Mac)") {
                        let hits = library.search(query)
                        if hits.isEmpty {
                            Text("No matching passages.").foregroundStyle(.secondary)
                        }
                        ForEach(hits, id: \.chunk.id) { hit in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(hit.chunk.documentTitle).font(.caption.weight(.semibold))
                                Text(hit.chunk.text).font(.callout).lineLimit(4).textSelection(.enabled)
                            }
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: "Search your materials")
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8]))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            importFiles(urls)
            return true
        } isTargeted: { isDropTargeted = $0 }
        .toolbar {
            ToolbarItem {
                if isImporting { ProgressView().controlSize(.small) }
            }
            ToolbarItem {
                Button("Add Files…", systemImage: "plus") { showImporter = true }
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: StudyTextExtractor.supportedTypes,
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { importFiles(urls) }
        }
        .confirmationDialog("Delete “\(pendingDelete?.title ?? "")”?", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
            Button("Delete", role: .destructive) {
                if let document = pendingDelete { library.delete(document.id) }
                pendingDelete = nil
            }
        } message: {
            Text("The extracted text is removed from AnswerBar. Your original file is not touched.")
        }
        .frame(minWidth: 520, minHeight: 360)
    }

    private func importFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        isImporting = true
        Task {
            await library.importFiles(urls)
            isImporting = false
        }
    }
}

struct StudyDocumentRow: View {
    let document: StudyDocument
    let onDelete: () -> Void
    @Environment(StudyLibrary.self) private var library

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(document.title)
                statusText
            }
            Spacer()
            if document.status == .ready {
                Toggle("Use in analysis", isOn: Binding(get: { document.enabled },
                                                        set: { library.setEnabled($0, for: document.id) }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .help("Use this document during analysis")
            }
            Button("Delete", systemImage: "trash", role: .destructive, action: onDelete)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
        }
    }

    @ViewBuilder
    private var statusText: some View {
        switch document.status {
        case .processing:
            Text("Extracting text…").font(.caption).foregroundStyle(.secondary)
        case .ready:
            Text("\(document.kind.displayName) · \(document.characterCount.formatted()) characters · \(document.chunkCount) passages")
                .font(.caption).foregroundStyle(.secondary)
        case .failed(let message):
            Text(message).font(.caption).foregroundStyle(.red)
        }
    }

    private var symbol: String {
        switch document.kind {
        case .pdf: "doc.richtext"
        case .image: "photo"
        case .docx, .rtf: "doc.text"
        case .text, .markdown: "text.alignleft"
        }
    }
}
