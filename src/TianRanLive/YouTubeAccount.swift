import Foundation

enum YouTubePrivacy: String, CaseIterable, Identifiable {
    case `public`
    case unlisted
    case `private`

    var id: String { rawValue }
    var title: String {
        switch self {
        case .public: return "公開"
        case .unlisted: return "不公開"
        case .private: return "私人"
        }
    }
}

/// YouTube 登入同直播建立流程。
///
/// 正式啟用前要喺 Google Cloud 建立 iOS OAuth Client ID，
/// 啟用 YouTube Data API v3，並將 Client ID 放入 App 設定。
/// 用戶只會喺 Google 官方頁面登入；App 唔會接觸密碼。
/// OAuth token 同自動取得嘅串流金鑰只存入共享 Keychain。
enum YouTubeAccountService {
    static let scopes = [
        "https://www.googleapis.com/auth/youtube.force-ssl"
    ]

    // TODO: 放入 Google Cloud iOS OAuth Client ID 後，
    // 用 ASWebAuthenticationSession + PKCE 完成登入。
    static let oauthClientID = ""

    static var isConfigured: Bool {
        !oauthClientID.isEmpty
    }

    // TODO 登入後流程：
    // 1. liveBroadcasts.insert 建立直播（標題、時間、公開程度）
    // 2. liveStreams.insert 建立 RTMPS 串流
    // 3. liveBroadcasts.bind 綁定直播同串流
    // 4. 將 ingestionAddress + streamName 存入共享 Keychain
    // 5. ReplayKit Broadcast Extension 開始推流
    // 6. 收到畫面後 liveBroadcasts.transition 轉去 live
    // 7. 結束時 transition 去 complete
}
