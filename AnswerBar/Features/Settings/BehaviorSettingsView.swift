import AnswerBarKit
import SwiftUI

struct BehaviorSettingsView: View {
    @Environment(SettingsStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            Section("Performance mode") {
                Picker("Mode", selection: $store.settings.performanceMode) {
                    ForEach(PerformanceMode.allCases) { mode in
                        VStack(alignment: .leading) {
                            Text(mode.displayName)
                            Text(mode.summary).font(.caption).foregroundStyle(.secondary)
                        }
                        .tag(mode)
                    }
                }
                .pickerStyle(.radioGroup)
            }

            Section {
                Stepper("Answers per menu bar page: \(store.settings.answersPerPage)",
                        value: $store.settings.answersPerPage, in: 3...12)
            } header: {
                Text("Menu bar")
            } footer: {
                Text("Questions with more answers than fit are split into pages (for example 1/2). Press Next Question to see the next page; nothing is ever hidden.")
                    .font(.callout).foregroundStyle(.secondary)
            }

            Section("Answer policy") {
                Text("AnswerBar shows an answer only when the model determined it and it passed validation. Otherwise the question is marked unresolved (?) instead of guessing. Questions cut off at the screen edge are marked incomplete (…).")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
