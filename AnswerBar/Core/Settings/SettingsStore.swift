import Foundation
import Observation

/// Owns the persisted `AppSettings`. Saves to UserDefaults as JSON on every change.
/// Contains no secrets: API keys and tokens live in the Keychain.
@Observable
final class SettingsStore {
    static let defaultsKey = "settings.v1"

    var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            save()
        }
    }

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let stored = try? JSONDecoder().decode(AppSettings.self, from: data) {
            settings = stored
        } else {
            settings = AppSettings()
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}
