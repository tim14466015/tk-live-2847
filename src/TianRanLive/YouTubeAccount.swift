import AuthenticationServices
import CryptoKit
import Foundation
import UIKit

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

@MainActor
final class YouTubeAccountService: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    @Published var channelTitle: String?
    @Published var isSigningIn = false
    @Published var errorMessage: String?

    private var authSession: ASWebAuthenticationSession?
    private var codeVerifier = ""

    private let clientID = "161603061103-n80fsgf23aop97kottr07r0mkompm0rm.apps.googleusercontent.com"
    private let redirectScheme = "com.googleusercontent.apps.161603061103-n80fsgf23aop97kottr07r0mkompm0rm"
    private var redirectURI: String { "\(redirectScheme):/oauth2redirect" }

    var isSignedIn: Bool { channelTitle != nil }

    func signIn() {
        errorMessage = nil
        isSigningIn = true
        codeVerifier = Self.randomURLSafeString(length: 64)
        let challenge = Self.codeChallenge(for: codeVerifier)

        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "https://www.googleapis.com/auth/youtube.force-ssl"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent")
        ]

        let session = ASWebAuthenticationSession(
            url: components.url!,
            callbackURLScheme: redirectScheme
        ) { [weak self] callbackURL, error in
            Task { @MainActor in
                guard let self else { return }
                self.isSigningIn = false
                if let error {
                    if (error as? ASWebAuthenticationSessionError)?.code != .canceledLogin {
                        self.errorMessage = "登入未完成，請再試一次。"
                    }
                    return
                }
                guard
                    let callbackURL,
                    let code = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?
                        .queryItems?.first(where: { $0.name == "code" })?.value
                else {
                    self.errorMessage = "登入回應不完整，請再試一次。"
                    return
                }
                await self.exchangeCode(code)
            }
        }
        session.presentationContextProvider = self
        session.prefersEphemeralWebBrowserSession = false
        authSession = session
        session.start()
    }

    func signOut() {
        channelTitle = nil
        KeychainStore.delete(account: "youtube-refresh-token")
        KeychainStore.delete(account: "youtube-access-token")
        KeychainStore.delete(account: "youtube-token-expiry")
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }


    /// App 啟動時用 refresh token 恢復登入狀態。
    func restoreSession() async {
        guard channelTitle == nil, KeychainStore.read(account: "youtube-refresh-token") != nil else { return }
        do {
            let token = try await validAccessToken()
            try await loadChannel(accessToken: token)
        } catch {
            // 恢復失敗唔顯示錯誤，用戶可手動再登入。
        }
    }

    private func saveToken(_ token: TokenResponse) {
        KeychainStore.save(token.accessToken, account: "youtube-access-token")
        let expiry = Date().addingTimeInterval(TimeInterval(token.expiresIn ?? 3600))
        KeychainStore.save(String(expiry.timeIntervalSince1970), account: "youtube-token-expiry")
        if let refreshToken = token.refreshToken {
            KeychainStore.save(refreshToken, account: "youtube-refresh-token")
        }
    }

    func validAccessToken() async throws -> String {
        if let token = KeychainStore.read(account: "youtube-access-token"),
           let expiryText = KeychainStore.read(account: "youtube-token-expiry"),
           let expiry = Double(expiryText),
           Date(timeIntervalSince1970: expiry) > Date().addingTimeInterval(60) {
            return token
        }
        guard let refreshToken = KeychainStore.read(account: "youtube-refresh-token") else {
            throw LiveError.notSignedIn
        }
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let body = [
            "client_id": clientID,
            "refresh_token": refreshToken,
            "grant_type": "refresh_token"
        ]
        request.httpBody = body
            .map { "\(Self.formEncode($0.key))=\(Self.formEncode($0.value))" }
            .joined(separator: "&")
            .data(using: .utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let token = try? JSONDecoder().decode(TokenResponse.self, from: data) else {
            throw LiveError.tokenExpired
        }
        saveToken(token)
        return token.accessToken
    }

    enum LiveError: LocalizedError {
        case notSignedIn
        case tokenExpired
        case api(String)
        var errorDescription: String? {
            switch self {
            case .notSignedIn: return "請先登入 YouTube。"
            case .tokenExpired: return "YouTube 登入已過期，請重新登入。"
            case .api(let message): return message
            }
        }
    }

    /// 自動建立直播 + 串流並綁定，回傳一次性推流設定。
    func createLive(title: String, description: String, tags: String,
                    privacy: YouTubePrivacy) async throws -> PendingStream {
        let token = try await validAccessToken()
        let formatter = ISO8601DateFormatter()
        let tagList = tags.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let effectiveTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "天然直播" : title
        // 注意：liveBroadcast 嘅 snippet 冇 tags 欄，寫入去會俾 YouTube 忽略。
        // 標籤要喺建立 broadcast 之後，用 videos.update 寫入對應影片（見下面）。
        let broadcastBody: [String: Any] = [
            "snippet": [
                "title": effectiveTitle,
                "description": description,
                "scheduledStartTime": formatter.string(from: Date())
            ],
            "status": [
                "privacyStatus": privacy.rawValue,
                "selfDeclaredMadeForKids": false
            ],
            "contentDetails": [
                // 關閉 monitor stream：開住時 broadcast 要先入 testing
                // （只有台主睇到）先可以去 live，觀眾會睇唔到畫面。
                // 關閉後可直接 transition 去 live，autoStart 亦可直接開播。
                "monitorStream": ["enableMonitorStream": false],
                "enableAutoStart": true,
                "enableAutoStop": true,
                "enableDvr": true
            ]
        ]
        let broadcast = try await apiRequest(
            path: "liveBroadcasts", query: ["part": "snippet,status,contentDetails"],
            method: "POST", body: broadcastBody, token: token)
        guard let broadcastID = broadcast["id"] as? String else {
            throw LiveError.api("建立直播失敗，請確認頻道已啟用直播功能。")
        }
        // 標籤同封面圖係錦上添花：寫唔入只提示，唔好阻住開播，
        // 亦唔好因為佢哋失敗而留低一個冇綁串流嘅 broadcast 要用戶重試。
        var metadataWarnings: [String] = []
        if !tagList.isEmpty {
            do {
                try await updateVideoTags(
                    videoID: broadcastID, title: effectiveTitle,
                    description: description, tags: tagList, token: token)
            } catch {
                metadataWarnings.append(
                    "標籤寫唔入 YouTube（\((error as? LocalizedError)?.errorDescription ?? "未知錯誤")），唔影響開播。")
            }
        }
        do {
            try await uploadThumbnail(videoID: broadcastID, token: token)
        } catch {
            metadataWarnings.append(
                "封面圖上傳唔到（\((error as? LocalizedError)?.errorDescription ?? "未知錯誤")），唔影響開播；自訂封面需要頻道完成電話驗證。")
        }
        let streamBody: [String: Any] = [
            "snippet": ["title": "天然直播串流"],
            "cdn": [
                "ingestionType": "rtmp",
                "resolution": "720p",
                "frameRate": "30fps"
            ]
        ]
        let stream = try await apiRequest(
            path: "liveStreams", query: ["part": "snippet,cdn"],
            method: "POST", body: streamBody, token: token)
        guard let streamID = stream["id"] as? String,
              let cdn = stream["cdn"] as? [String: Any],
              let ingestion = cdn["ingestionInfo"] as? [String: Any],
              let address = ingestion["ingestionAddress"] as? String,
              let streamName = ingestion["streamName"] as? String else {
            throw LiveError.api("建立串流失敗，請稍後再試。")
        }
        _ = try await apiRequest(
            path: "liveBroadcasts/bind",
            query: ["part": "id,contentDetails", "id": broadcastID, "streamId": streamID],
            method: "POST", body: nil, token: token)
        return PendingStream(
            ingestURL: Self.rtmpsAddress(address),
            streamName: streamName,
            broadcastID: broadcastID,
            streamID: streamID,
            metadataWarning: metadataWarnings.isEmpty
                ? nil : metadataWarnings.joined(separator: "\n"),
            createdAt: Date())
    }

    /// 標籤屬於影片（video）資源，唔屬於 liveBroadcast。
    /// videos.update 會成個 snippet 覆寫，所以要連 title、description、
    /// categoryId 一齊傳返；categoryId 先讀現有值保留，讀唔到先用 19（旅遊與活動）。
    private func updateVideoTags(videoID: String, title: String,
                                 description: String, tags: [String],
                                 token: String) async throws {
        var categoryID = "19"
        var snippet: [String: Any] = [
            "title": title,
            "description": description,
            "tags": tags
        ]
        if let current = try? await apiRequest(
            path: "videos", query: ["part": "snippet", "id": videoID],
            method: "GET", body: nil, token: token),
           let item = (current["items"] as? [[String: Any]])?.first,
           let currentSnippet = item["snippet"] as? [String: Any] {
            if let existing = currentSnippet["categoryId"] as? String, !existing.isEmpty {
                categoryID = existing
            }
            for key in ["defaultLanguage", "defaultAudioLanguage"] {
                if let value = currentSnippet[key] as? String, !value.isEmpty {
                    snippet[key] = value
                }
            }
        }
        snippet["categoryId"] = categoryID
        _ = try await apiRequest(
            path: "videos", query: ["part": "snippet"],
            method: "PUT",
            body: ["id": videoID, "snippet": snippet],
            token: token)
    }

    /// 上傳 App 內置封面圖做直播封面（thumbnails.set，broadcast ID 即係 video ID）。
    private func uploadThumbnail(videoID: String, token: String) async throws {
        guard let url = Bundle.main.url(forResource: "live-thumbnail", withExtension: "png"),
              let imageData = try? Data(contentsOf: url), !imageData.isEmpty else {
            throw LiveError.api("App 入面搵唔到封面圖檔")
        }
        var components = URLComponents(
            string: "https://www.googleapis.com/upload/youtube/v3/thumbnails/set")!
        components.queryItems = [
            URLQueryItem(name: "videoId", value: videoID),
            URLQueryItem(name: "uploadType", value: "media")
        ]
        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("image/png", forHTTPHeaderField: "Content-Type")
        request.httpBody = imageData
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            let apiError = (json["error"] as? [String: Any])?["message"] as? String
            throw LiveError.api(apiError ?? "YouTube 錯誤（\(status)）")
        }
    }

    enum GoLiveResult {
        case live
        case waiting(String)
        case failed(String)
    }

    /// 主動確保 broadcast 真正去到 live（觀眾睇到），唔只靠 enableAutoStart。
    /// 冪等：已 live / liveStarting 唔重複 transition；stream 未 active 就等下次再試。
    /// 失敗只回報訊息，唔會中斷推流。
    func ensureLive(broadcastID: String, streamID: String?) async -> GoLiveResult {
        do {
            let token = try await validAccessToken()
            let broadcast = try await apiRequest(
                path: "liveBroadcasts",
                query: ["part": "status,contentDetails", "id": broadcastID],
                method: "GET", body: nil, token: token)
            guard let item = (broadcast["items"] as? [[String: Any]])?.first else {
                return .failed("YouTube 搵唔到呢場直播，請重新準備直播。")
            }
            let lifeCycle = (item["status"] as? [String: Any])?["lifeCycleStatus"] as? String ?? ""
            switch lifeCycle {
            case "live":
                return .live
            case "liveStarting", "testStarting":
                return .waiting("YouTube 正在開啟直播，稍等幾秒…")
            case "complete", "revoked":
                return .failed("呢場直播已結束，請重新準備直播。")
            case "ready", "testing":
                break
            default:
                return .waiting("YouTube 直播準備中（\(lifeCycle)），稍等幾秒…")
            }
            let boundStreamID = streamID
                ?? (item["contentDetails"] as? [String: Any])?["boundStreamId"] as? String
            guard let boundStreamID else {
                return .waiting("等待 YouTube 綁定串流…")
            }
            let stream = try await apiRequest(
                path: "liveStreams",
                query: ["part": "status", "id": boundStreamID],
                method: "GET", body: nil, token: token)
            let streamStatus = ((stream["items"] as? [[String: Any]])?.first?["status"]
                as? [String: Any])?["streamStatus"] as? String ?? ""
            guard streamStatus == "active" else {
                return .waiting("已推流，等待 YouTube 收到畫面…")
            }
            _ = try await apiRequest(
                path: "liveBroadcasts/transition",
                query: ["part": "status", "broadcastStatus": "live", "id": broadcastID],
                method: "POST", body: nil, token: token)
            return .waiting("已要求 YouTube 公開直播，確認中…")
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? "未能確認 YouTube 公開狀態，會自動再試。"
            return .waiting(message + "（推流不受影響，會自動再試）")
        }
    }

    /// 將直播轉去 complete。enableAutoStop 開啟時 YouTube 多數會自動結束，
    /// 呢度再補一刀確保結束；失敗唔阻礙用戶。
    func completeLive(broadcastID: String) async {
        guard let token = try? await validAccessToken() else { return }
        _ = try? await apiRequest(
            path: "liveBroadcasts/transition",
            query: ["part": "status", "broadcastStatus": "complete", "id": broadcastID],
            method: "POST", body: nil, token: token)
    }

    private static func rtmpsAddress(_ address: String) -> String {
        // YouTube 回傳 rtmp://a.rtmp.youtube.com/live2，轉 RTMPS 安全連線。
        address
            .replacingOccurrences(of: "rtmp://a.rtmp.youtube.com", with: "rtmps://a.rtmps.youtube.com")
            .replacingOccurrences(of: "rtmp://b.rtmp.youtube.com", with: "rtmps://b.rtmps.youtube.com")
    }

    private func apiRequest(path: String, query: [String: String], method: String,
                            body: [String: Any]?, token: String) async throws -> [String: Any] {
        var components = URLComponents(string: "https://www.googleapis.com/youtube/v3/\(path)")!
        components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (200..<300).contains(status) else {
            let apiError = (json["error"] as? [String: Any])?["message"] as? String
            if status == 403 {
                throw LiveError.api("YouTube 拒絕請求：\(apiError ?? "請確認頻道已啟用直播（首次啟用可能要等 24 小時）。")")
            }
            throw LiveError.api("YouTube 錯誤（\(status)）：\(apiError ?? "請稍後再試。")")
        }
        return json
    }

    private func exchangeCode(_ code: String) async {
        do {
            var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            let body = [
                "code": code,
                "client_id": clientID,
                "redirect_uri": redirectURI,
                "grant_type": "authorization_code",
                "code_verifier": codeVerifier
            ]
            request.httpBody = body
                .map { "\(Self.formEncode($0.key))=\(Self.formEncode($0.value))" }
                .joined(separator: "&")
                .data(using: .utf8)

            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw URLError(.badServerResponse)
            }
            let token = try JSONDecoder().decode(TokenResponse.self, from: data)
            saveToken(token)
            if let refreshToken = token.refreshToken {
                KeychainStore.save(refreshToken, account: "youtube-refresh-token")
            }
            try await loadChannel(accessToken: token.accessToken)
        } catch {
            errorMessage = "YouTube 登入失敗，請確認帳號已加入測試用戶。"
        }
    }

    private func loadChannel(accessToken: String) async throws {
        var components = URLComponents(string: "https://www.googleapis.com/youtube/v3/channels")!
        components.queryItems = [
            URLQueryItem(name: "part", value: "snippet"),
            URLQueryItem(name: "mine", value: "true")
        ]
        var request = URLRequest(url: components.url!)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        let result = try JSONDecoder().decode(ChannelResponse.self, from: data)
        channelTitle = result.items.first?.snippet.title ?? "YouTube 帳號"
    }

    private struct TokenResponse: Decodable {
        let accessToken: String
        let refreshToken: String?
        let expiresIn: Int?
        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case refreshToken = "refresh_token"
            case expiresIn = "expires_in"
        }
    }

    private struct ChannelResponse: Decodable {
        struct Item: Decodable {
            struct Snippet: Decodable { let title: String }
            let snippet: Snippet
        }
        let items: [Item]
    }

    private static func randomURLSafeString(length: Int) -> String {
        let characters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return String((0..<length).map { _ in characters.randomElement()! })
    }

    private static func codeChallenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return Data(digest).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func formEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

enum KeychainStore {
    private static let service = "com.tim14466015.tianranlive"

    static func save(_ value: String, account: String) {
        delete(account: account)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    static func read(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}
