import Foundation

enum LiveOrientation: String, Codable, CaseIterable, Identifiable {
    case portrait
    case landscape

    var id: String { rawValue }
    var title: String { self == .portrait ? "直式" : "橫式" }
}

enum AudioMode: String, Codable, CaseIterable, Identifiable {
    case both
    case appOnly
    case microphoneOnly

    var id: String { rawValue }
    var title: String {
        switch self {
        case .both: return "雙開"
        case .appOnly: return "只要 App"
        case .microphoneOnly: return "只要咪高峰"
        }
    }
}

struct LiveSettings: Codable {
    var orientation: LiveOrientation = .portrait
    var audioMode: AudioMode = .both
    var cameraOverlayEnabled = true
    var videoBitrateMbps = 6
    var appAudioVolume = 0.8
    var microphoneVolume = 1.0
}

enum SharedStore {
    static let appGroup = "group.com.tim14466015.tianranlive"
    private static let settingsKey = "liveSettings"

    static func save(_ settings: LiveSettings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        UserDefaults(suiteName: appGroup)?.set(data, forKey: settingsKey)
    }

    static func load() -> LiveSettings {
        guard
            let data = UserDefaults(suiteName: appGroup)?.data(forKey: settingsKey),
            let settings = try? JSONDecoder().decode(LiveSettings.self, from: data)
        else {
            return LiveSettings()
        }
        return settings
    }
}
