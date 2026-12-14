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
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) ?? ASPresentationAnchor()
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
            KeychainStore.save(token.accessToken, account: "youtube-access-token")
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
        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case refreshToken = "refresh_token"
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

    static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}
