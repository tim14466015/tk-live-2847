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

enum VideoQuality: String, Codable, CaseIterable, Identifiable {
    case hd720 = "720p 穩定"
    case fullHD1080 = "1080p 高清"
    var id: String { rawValue }
}

struct LiveSettings: Codable {
    /// 直播畫面方向（唔跟系統）
    var orientation: LiveOrientation = .portrait
    /// 鏡頭小窗方向，獨立設定；Optional 令舊設定解碼到。
    var pipOrientation: LiveOrientation? = .portrait
    /// Optional 令舊版已存設定（冇呢個 key）都解碼到，預設 720p。
    var videoQuality: VideoQuality? = .hd720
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
    var streamID: String? = nil
    /// 標籤／封面圖寫唔入 YouTube 時嘅提示；唔影響推流，舊版 JSON 缺呢個 key 都解到。
    var metadataWarning: String? = nil
    var createdAt: Date
}

/// 快速靜音狀態，獨立檔案存放，唔加落 LiveSettings，
/// 避免舊版已存設定缺新 key 解碼失敗。主 App 寫、廣播擴充即時讀。
struct MuteState: Codable, Equatable {
    var microphoneMuted = false
    var appAudioMuted = false
    var allMuted: Bool { microphoneMuted && appAudioMuted }
}

struct BroadcastStatus: Codable {
    var state: String // prepared / live / paused / finished / error
    var message: String?
    var updatedAt: Date
}

enum SharedStore {
    /// 專案宣告嘅 App Group。側載工具（AltStore/SideStore/iLoader 類）重簽時
    /// 會將實際授予嘅 group 改成「宣告名.TEAMID」，並喺 Info.plist 寫 ALTAppGroups；
    /// 所以唔可以寫死呢個名，要喺 runtime 解析實際授予邊個。
    static let declaredAppGroup = "group.com.tim14466015.tianranlive"
    private static let settingsFile = "liveSettings.json"
    private static let pendingFile = "pendingStream.json"
    private static let statusFile = "broadcastStatus.json"
    private static let muteFile = "muteState.json"

    /// 解析主 App 同 Extension 都會得出同一個結果嘅實際 App Group：
    /// 1. Info.plist ALTAppGroups（側載工具記錄嘅實際授予名）
    /// 2. embedded.mobileprovision 入面 Entitlements 授予嘅 application-groups
    /// 3. 宣告名 + bundle ID 尾綴（重簽後 bundle ID 會加 .TEAMID）
    /// 4. 宣告名本身（正常簽署）
    /// 每個候選都要 containerURL 真係存在先採用。
    static var resolvedAppGroup: String? {
        for candidate in appGroupCandidates() {
            if FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: candidate) != nil {
                return candidate
            }
        }
        return nil
    }

    private static func appGroupCandidates() -> [String] {
        var candidates: [String] = []
        func add(_ value: String?) {
            guard let value, !value.isEmpty, !candidates.contains(value) else { return }
            candidates.append(value)
        }
        if let altGroups = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] {
            altGroups.forEach(add)
        }
        profileAppGroups().forEach(add)
        if let bundleID = Bundle.main.bundleIdentifier,
           let suffix = bundleID.split(separator: ".").last,
           suffix.count >= 8,
           !declaredAppGroup.hasSuffix(String(suffix)) {
            add(declaredAppGroup + "." + suffix)
        }
        add(declaredAppGroup)
        return candidates
    }

    /// embedded.mobileprovision 係 CMS 簽名 blob，入面有明文 XML plist；
    /// 抽出 plist 讀 Entitlements 授予嘅 application-groups。
    private static func profileAppGroups() -> [String] {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .isoLatin1),
              let start = text.range(of: "<?xml"),
              let end = text.range(of: "</plist>"),
              let plistData = String(text[start.lowerBound..<end.upperBound]).data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(
                  from: plistData, options: [], format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any],
              let groups = entitlements["com.apple.security.application-groups"] as? [String]
        else { return [] }
        return groups
    }

    private static func containerURL() -> URL? {
        guard let group = resolvedAppGroup else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    }

    @discardableResult
    private static func write<T: Encodable>(_ value: T, to file: String) -> Bool {
        guard let dir = containerURL(),
              let data = try? JSONEncoder().encode(value) else { return false }
        do {
            try data.write(
                to: dir.appendingPathComponent(file),
                options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch {
            return false
        }
    }

    private static func read<T: Decodable>(_ type: T.Type, from file: String) -> T? {
        guard let dir = containerURL(),
              let data = try? Data(contentsOf: dir.appendingPathComponent(file)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    /// 寫入後即刻讀回驗證；讀唔回就回 false，唔好假裝已準備。
    @discardableResult
    static func savePending(_ pending: PendingStream) -> Bool {
        guard write(pending, to: pendingFile),
              let readBack = loadPending() else { return false }
        return readBack.streamName == pending.streamName
            && readBack.ingestURL == pending.ingestURL
    }

    static func loadPending() -> PendingStream? {
        read(PendingStream.self, from: pendingFile)
    }

    static func clearPending() {
        guard let dir = containerURL() else { return }
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(pendingFile))
    }

    static func saveStatus(_ status: BroadcastStatus) {
        write(status, to: statusFile)
    }

    static func loadStatus() -> BroadcastStatus? {
        read(BroadcastStatus.self, from: statusFile)
    }

    static func save(_ settings: LiveSettings) {
        write(settings, to: settingsFile)
    }

    static func load() -> LiveSettings {
        read(LiveSettings.self, from: settingsFile) ?? LiveSettings()
    }

    static func saveMuteState(_ state: MuteState) {
        write(state, to: muteFile)
    }

    static func loadMuteState() -> MuteState {
        read(MuteState.self, from: muteFile) ?? MuteState()
    }
}
