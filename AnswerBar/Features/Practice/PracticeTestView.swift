import AnswerBarKit
import SwiftUI

/// A built-in practice test to try the whole pipeline safely: lettered, unlabeled,
/// true/false (Czech) and numbered questions. This window is intentionally included in captures.
struct PracticeTestView: View {
    @Environment(AppCoordinator.self) private var coordinator
    @Environment(CaptureSessionManager.self) private var manager
    @Environment(SettingsStore.self) private var store
    @State private var showKey = false

    struct PracticeQuestion: Identifiable {
        let id: String
        let number: String
        let text: String
        let style: Style
        let options: [String]
        let expected: [String]

        enum Style { case lettered, unlabeledCheckboxes, radio, numbered }
    }

    static let questions: [PracticeQuestion] = [
        .init(id: "1", number: "1", text: "Which chemical symbol stands for gold?", style: .lettered,
              options: ["Ag", "Au", "Gd", "Go"], expected: ["B"]),
        .init(id: "2", number: "2", text: "Select all prime numbers.", style: .unlabeledCheckboxes,
              options: ["2", "9", "11", "15", "17"], expected: ["A", "C", "E"]),
        .init(id: "3", number: "3", text: "Pravda, nebo nepravda: Praha je hlavní město České republiky.", style: .radio,
              options: ["Pravda", "Nepravda"], expected: ["T"]),
        .init(id: "4", number: "4", text: "7 × 8 = ?", style: .numbered,
              options: ["54", "56", "58", "64"], expected: ["2"])
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Practice Test").font(.largeTitle.bold())
                    Text("Keep this window visible and press \(store.settings.captureHotkey?.displayString ?? "your Capture and Analyze shortcut"). The answers appear in the menu bar; press \(store.settings.nextHotkey?.displayString ?? "Next Question") to move to the next question.")
                        .foregroundStyle(.secondary)
                }

                ForEach(Self.questions) { question in
                    PracticeQuestionView(question: question)
                }

                Divider()
                resultComparison

                DisclosureGroup("Answer key", isExpanded: $showKey) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Self.questions) { q in
                            Text("\(q.number). \(q.expected.map { "(\($0))" }.joined())")
                                .monospaced()
                        }
                    }
                    .padding(.top, 4)
                }
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    @ViewBuilder
    private var resultComparison: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("AnswerBar result").font(.headline)
                Spacer()
                Button("Capture Now") { coordinator.capture() }
            }
            if let session = manager.activeSession {
                if session.phase == .ready {
                    ForEach(Self.questions) { expected in
                        let found = session.questions.first { $0.displayNumber == expected.number }
                        let labels = found?.displayAnswerLabels ?? []
                        let ok = labels == expected.expected
                        HStack {
                            Image(systemName: found == nil ? "minus.circle" : (ok ? "checkmark.circle.fill" : "xmark.circle.fill"))
                                .foregroundStyle(found == nil ? Color.secondary : (ok ? Color.green : Color.red))
                            Text("\(expected.number). \(found == nil ? "not found" : (labels.isEmpty ? "unresolved" : labels.map { "(\($0))" }.joined()))")
                                .monospaced()
                        }
                        .accessibilityElement(children: .combine)
                    }
                } else {
                    Text(session.phase.label).foregroundStyle(.secondary)
                }
            } else {
                Text("No capture yet.").foregroundStyle(.secondary)
            }
        }
    }
}

struct PracticeQuestionView: View {
    let question: PracticeTestView.PracticeQuestion
    @State private var selected: Set<Int> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(question.number). \(question.text)")
                .font(.title3.weight(.semibold))
            ForEach(Array(question.options.enumerated()), id: \.offset) { index, option in
                Button {
                    toggle(index)
                } label: {
                    HStack(spacing: 10) {
                        marker(index)
                        Text(option).font(.title3)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 12))
    }

    @ViewBuilder
    private func marker(_ index: Int) -> some View {
        let isOn = selected.contains(index)
        switch question.style {
        case .lettered:
            Text("\(String(UnicodeScalar(UInt8(65 + index))))")
                .font(.title3.weight(.medium).monospaced())
        case .numbered:
            Text("\(index + 1))").font(.title3.weight(.medium).monospaced())
        case .unlabeledCheckboxes:
            Image(systemName: isOn ? "checkmark.square.fill" : "square").font(.title3)
        case .radio:
            Image(systemName: isOn ? "largecircle.fill.circle" : "circle").font(.title3)
        }
    }

    private func toggle(_ index: Int) {
        if question.style == .unlabeledCheckboxes {
            if selected.contains(index) { selected.remove(index) } else { selected.insert(index) }
        } else {
            selected = [index]
        }
    }
}
