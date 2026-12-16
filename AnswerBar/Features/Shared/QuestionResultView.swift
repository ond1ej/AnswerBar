import AnswerBarKit
import SwiftUI

/// A capsule describing how an answer was verified.
struct VerificationBadge: View {
    let status: VerificationStatus

    var body: some View {
        Label(status.displayName, systemImage: symbol)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(tint)
            .background(tint.opacity(0.12), in: .capsule)
            .accessibilityLabel("Verification: \(status.displayName)")
    }

    private var symbol: String {
        switch status {
        case .webVerified: "globe"
        case .studyMaterial: "books.vertical"
        case .multiModelAgreement: "person.2"
        case .adjudicated: "scale.3d"
        case .modelInference: "sparkles"
        case .unresolved: "questionmark.circle"
        }
    }

    private var tint: Color {
        switch status {
        case .webVerified, .studyMaterial, .multiModelAgreement: .green
        case .adjudicated: .blue
        case .modelInference: .secondary
        case .unresolved: .orange
        }
    }
}

/// One analyzed question with its options, suggested answers, explanation and sources.
struct QuestionResultView: View {
    let question: QuestionResult
    var isActive = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(MenuBarDisplay.formattedNumber(question.displayNumber))
                    .font(.headline.monospacedDigit())
                Text(question.text)
                    .font(.body)
                    .textSelection(.enabled)
                Spacer(minLength: 8)
                VerificationBadge(status: question.verification)
            }

            if question.completion == .incomplete {
                Label(question.incompleteReason ?? "This question is not fully visible, so no answer is given.",
                      systemImage: "rectangle.dashed")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }

            VStack(alignment: .leading, spacing: 4) {
                ForEach(question.options) { option in
                    let chosen = question.suggestedOptionIDs.contains(option.id)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(option.displayLabel)
                            .font(.callout.weight(.semibold).monospaced())
                            .frame(minWidth: 22)
                            .padding(.vertical, 1)
                            .overlay(Capsule().stroke(chosen ? Color.accentColor : Color.secondary.opacity(0.4), lineWidth: 1.2))
                        Text(option.text)
                            .font(.callout)
                            .fontWeight(chosen ? .semibold : .regular)
                            .textSelection(.enabled)
                        if chosen {
                            Image(systemName: "checkmark")
                                .foregroundStyle(Color.accentColor)
                                .accessibilityLabel("Suggested answer")
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }

            if !question.explanation.isEmpty {
                Text(question.explanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            if !question.sources.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sources").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(Array(question.sources.enumerated()), id: \.offset) { _, source in
                        SourceRow(source: source)
                    }
                }
            }

            if !question.verdicts.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Models").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(Array(question.verdicts.enumerated()), id: \.offset) { _, verdict in
                        Text(verdictText(verdict))
                            .font(.caption)
                            .foregroundStyle(verdict.failed ? .orange : .secondary)
                    }
                }
            }
        }
        .padding(12)
        .background(isActive ? Color.accentColor.opacity(0.06) : Color.clear, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.2)))
    }

    private func verdictText(_ verdict: ModelVerdict) -> String {
        if verdict.failed { return "\(verdict.providerName) \(verdict.model): failed (\(verdict.failureReason ?? "unknown"))" }
        let answer = verdict.answerLabels.isEmpty ? "unresolved" : verdict.answerLabels.joined(separator: ", ")
        return "\(verdict.providerName) \(verdict.model): \(answer)"
    }
}

struct SourceRow: View {
    let source: SourceReference

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: source.kind == .web ? "link" : "doc.text")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            if let urlString = source.url, let url = URL(string: urlString), url.scheme == "https" || url.scheme == "http" {
                Link(source.title.isEmpty ? urlString : source.title, destination: url)
                    .font(.caption)
                    .lineLimit(1)
                    .help(urlString)
            } else {
                Text(source.title).font(.caption).lineLimit(1)
            }
        }
    }
}

/// Summary of how a capture was analyzed.
struct VerificationSummaryView: View {
    let provider: ProviderInfo?
    let summary: VerificationSummary?
    let date: Date?
    let unsupportedCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let date {
                Text(date, format: .dateTime.day().month().year().hour().minute())
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let provider {
                Text("\(provider.providerName) · \(provider.model)").font(.callout.weight(.medium))
            }
            if let summary {
                if summary.webSearchRequested {
                    Text(summary.webSearchPerformed ? "Web search performed"
                         : "Web search not performed\(summary.webSearchUnavailableReason.map { ": \($0)" } ?? "")")
                        .font(.caption).foregroundStyle(summary.webSearchPerformed ? Color.secondary : Color.orange)
                }
                if summary.studyPassagesUsed > 0 {
                    Text("\(summary.studyPassagesUsed) study passage(s) provided").font(.caption).foregroundStyle(.secondary)
                }
                if summary.multiModelEnabled {
                    Text("Models consulted: \(summary.modelsConsulted.joined(separator: ", "))")
                        .font(.caption).foregroundStyle(.secondary)
                    if summary.disagreements > 0 {
                        Text("Disagreements: \(summary.disagreements)").font(.caption).foregroundStyle(.orange)
                    }
                }
                ForEach(summary.notes, id: \.self) { note in
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
            }
            if unsupportedCount > 0 {
                Text("\(unsupportedCount) unsupported question(s) skipped (open-ended questions are out of scope).")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
