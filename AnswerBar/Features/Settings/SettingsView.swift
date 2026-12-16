import SwiftUI

/// Settings window: a sidebar of sections and a grouped form per section.
struct SettingsView: View {
    @Environment(AppCoordinator.self) private var coordinator

    var body: some View {
        @Bindable var coordinator = coordinator
        NavigationSplitView {
            List(SettingsSection.allCases, selection: $coordinator.settingsSection) { section in
                Label(section.title, systemImage: section.symbol)
                    .tag(section)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 240)
        } detail: {
            detail(for: coordinator.settingsSection)
                .navigationTitle(coordinator.settingsSection.title)
        }
        .frame(minWidth: 680, minHeight: 460)
    }

    @ViewBuilder
    private func detail(for section: SettingsSection) -> some View {
        switch section {
        case .general: GeneralSettingsView()
        case .shortcuts: ShortcutsSettingsView()
        case .providers: ProviderSettingsView()
        case .behavior: BehaviorSettingsView()
        case .verification: VerificationSettingsView()
        case .studyLibrary: StudyLibrarySettingsView()
        case .history: HistorySettingsView()
        case .privacy: PrivacySettingsView()
        case .about: AboutView()
        }
    }
}
