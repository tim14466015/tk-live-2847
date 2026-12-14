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

/// 一次性推流設定。免費簽署下共享 Keychain access group 會被簽署工具改寫，
/// 故改用 App Group UserDefaults 傳遞，廣播結束即清除，唔長期保存金鑰。
struct PendingStream: Codable {
    var ingestURL: String
    var streamName: String
    var broadcastID: String?
    var createdAt: Date
}

struct BroadcastStatus: Codable {
    var state: String // prepared / live / paused / finished / error
    var message: String?
    var updatedAt: Date
}

enum SharedStore {
    static let appGroup = "group.com.tim14466015.tianranlive"
    private static let settingsKey = "liveSettings"
    private static let pendingKey = "pendingStream"
    private static let statusKey = "broadcastStatus"

    static func savePending(_ pending: PendingStream) {
        guard let data = try? JSONEncoder().encode(pending) else { return }
        UserDefaults(suiteName: appGroup)?.set(data, forKey: pendingKey)
    }

    static func loadPending() -> PendingStream? {
        guard let data = UserDefaults(suiteName: appGroup)?.data(forKey: pendingKey) else { return nil }
        return try? JSONDecoder().decode(PendingStream.self, from: data)
    }

    static func clearPending() {
        UserDefaults(suiteName: appGroup)?.removeObject(forKey: pendingKey)
    }

    static func saveStatus(_ status: BroadcastStatus) {
        guard let data = try? JSONEncoder().encode(status) else { return }
        UserDefaults(suiteName: appGroup)?.set(data, forKey: statusKey)
    }

    static func loadStatus() -> BroadcastStatus? {
        guard let data = UserDefaults(suiteName: appGroup)?.data(forKey: statusKey) else { return nil }
        return try? JSONDecoder().decode(BroadcastStatus.self, from: data)
    }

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
