import AuthenticationServices
import CryptoKit
import Foundation
import Security
import SwiftUI
import UIKit

enum GoogleDriveAuthError: LocalizedError {
    case invalidAuthURL
    case missingCallbackURL
    case invalidState
    case oauthError(String)
    case missingAuthCode
    case randomGenerationFailed
    case invalidTokenResponse
    case tokenRequestFailed(Int, String)
    case sessionExpired

    var errorDescription: String? {
        switch self {
        case .invalidAuthURL:
            return "无法构建 Google OAuth 授权地址。"
        case .missingCallbackURL:
            return "未收到 Google 授权回调地址。"
        case .invalidState:
            return "授权状态校验失败（state 不匹配），请重新登录。"
        case .oauthError(let message):
            return "Google 授权失败：\(message)"
        case .missingAuthCode:
            return "Google 授权回调中缺少 authorization code。"
        case .randomGenerationFailed:
            return "无法生成安全的随机 PKCE 校验值。"
        case .invalidTokenResponse:
            return "Google 令牌接口返回了无效响应。"
        case .tokenRequestFailed(let status, let detail):
            return "获取 Google 令牌失败（HTTP \(status)）：\(detail)"
        case .sessionExpired:
            return "Google Drive 登录已过期，请在设置中重新授权登录。"
        }
    }
}

private struct GoogleTokenResponse: Decodable {
    let access_token: String
    let expires_in: Double
    let refresh_token: String?
    let token_type: String?
}

private struct GoogleTokenErrorResponse: Decodable {
    let error: String?
    let error_description: String?
}

private struct GoogleDriveAboutResponse: Decodable {
    struct User: Decodable {
        let emailAddress: String?
        let displayName: String?
    }
    let user: User?
}

@MainActor
final class GoogleDriveAuthService: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    // Note on Sideloadly: when sideloading with a free Apple ID, Sideloadly may append a
    // Team ID suffix to the Bundle ID. ASWebAuthenticationSession matches the registered
    // CFBundleURLSchemes callback URL scheme directly, so OAuth redirect still works.
    static let clientID = "614399012113-vmao7kvoslo438t6sp30r09uq7i6inrt.apps.googleusercontent.com"
    static let callbackScheme = "com.googleusercontent.apps.614399012113-vmao7kvoslo438t6sp30r09uq7i6inrt"
    static let redirectURI = "com.googleusercontent.apps.614399012113-vmao7kvoslo438t6sp30r09uq7i6inrt:/oauth2redirect/google"
    static let scopes = [
        "https://www.googleapis.com/auth/drive.readonly",
        "https://www.googleapis.com/auth/drive.file"
    ]

    private static let authorizationEndpoint = "https://accounts.google.com/o/oauth2/v2/auth"
    private static let tokenEndpoint = "https://oauth2.googleapis.com/token"
    private static let aboutEndpoint = "https://www.googleapis.com/drive/v3/about?fields=user(emailAddress,displayName)"

    private static let formAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    @Published var isSignedIn: Bool = false
    @Published var isAuthenticating: Bool = false
    @Published var userEmail: String?
    @Published var authError: String?

    private var activeSession: ASWebAuthenticationSession?
    private var inFlightRefreshTask: Task<String, Error>?

    override init() {
        super.init()
        let hasRefresh = !(KeychainStore.load(key: KeychainStore.Keys.googleDriveRefreshToken)?.isEmpty ?? true)
        let hasAccess = !(KeychainStore.load(key: KeychainStore.Keys.googleDriveAccessToken)?.isEmpty ?? true)
        isSignedIn = hasRefresh || hasAccess
        userEmail = KeychainStore.load(key: KeychainStore.Keys.googleDriveUserEmail)
    }

    func signIn() async {
        guard !isAuthenticating else { return }
        isAuthenticating = true
        authError = nil
        defer {
            isAuthenticating = false
            activeSession = nil
        }

        do {
            let codeVerifier = try Self.generateBase64URLRandom(byteCount: 32)
            let codeChallenge = Self.codeChallengeS256(for: codeVerifier)
            let expectedState = try Self.generateBase64URLRandom(byteCount: 16)

            guard var components = URLComponents(string: Self.authorizationEndpoint) else {
                throw GoogleDriveAuthError.invalidAuthURL
            }
            components.queryItems = [
                URLQueryItem(name: "client_id", value: Self.clientID),
                URLQueryItem(name: "redirect_uri", value: Self.redirectURI),
                URLQueryItem(name: "response_type", value: "code"),
                URLQueryItem(name: "scope", value: Self.scopes.joined(separator: " ")),
                URLQueryItem(name: "code_challenge", value: codeChallenge),
                URLQueryItem(name: "code_challenge_method", value: "S256"),
                URLQueryItem(name: "state", value: expectedState),
                URLQueryItem(name: "access_type", value: "offline"),
                URLQueryItem(name: "prompt", value: "consent")
            ]
            guard let authURL = components.url else {
                throw GoogleDriveAuthError.invalidAuthURL
            }

            let callbackURL = try await startAuthenticationSession(url: authURL)
            guard let callbackComponents = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false) else {
                throw GoogleDriveAuthError.missingCallbackURL
            }
            let queryItems = callbackComponents.queryItems ?? []
            func queryValue(_ name: String) -> String? {
                queryItems.first(where: { $0.name == name })?.value
            }

            if let errorParam = queryValue("error") {
                let desc = queryValue("error_description") ?? errorParam
                throw GoogleDriveAuthError.oauthError(desc)
            }
            guard queryValue("state") == expectedState else {
                throw GoogleDriveAuthError.invalidState
            }
            guard let authCode = queryValue("code"), !authCode.isEmpty else {
                throw GoogleDriveAuthError.missingAuthCode
            }

            let tokenResponse = try await requestToken(parameters: [
                "client_id": Self.clientID,
                "code": authCode,
                "code_verifier": codeVerifier,
                "grant_type": "authorization_code",
                "redirect_uri": Self.redirectURI
            ])
            persistTokens(tokenResponse)
            isSignedIn = true
            authError = nil

            await fetchAndStoreUserEmail(accessToken: tokenResponse.access_token)
        } catch let err as ASWebAuthenticationSessionError where err.code == .canceledLogin {
            // User cancelled sign-in sheet; do not show an error banner.
            authError = nil
        } catch {
            authError = error.localizedDescription
        }
    }

    func forceRefreshAccessToken() async throws -> String {
        try await validAccessToken(forceRefresh: true)
    }

    func validAccessToken(forceRefresh: Bool = false) async throws -> String {
        if !forceRefresh,
           let accessToken = KeychainStore.load(key: KeychainStore.Keys.googleDriveAccessToken),
           !accessToken.isEmpty,
           let expiryRaw = KeychainStore.load(key: KeychainStore.Keys.googleDriveTokenExpiry),
           let expiryTimestamp = TimeInterval(expiryRaw) {
            let expiryDate = Date(timeIntervalSince1970: expiryTimestamp)
            if expiryDate.timeIntervalSinceNow > 60 {
                return accessToken
            }
        }

        if let existingTask = inFlightRefreshTask {
            return try await existingTask.value
        }

        guard let refreshToken = KeychainStore.load(key: KeychainStore.Keys.googleDriveRefreshToken),
              !refreshToken.isEmpty else {
            signOut()
            throw GoogleDriveAuthError.sessionExpired
        }

        let refreshTask = Task { @MainActor () throws -> String in
            do {
                let tokenResponse = try await self.requestToken(parameters: [
                    "client_id": Self.clientID,
                    "grant_type": "refresh_token",
                    "refresh_token": refreshToken
                ])
                self.persistTokens(tokenResponse)
                self.isSignedIn = true
                return tokenResponse.access_token
            } catch GoogleDriveAuthError.tokenRequestFailed(let status, let detail) {
                if status == 401 || detail.lowercased().contains("invalid_grant") {
                    self.signOut()
                    throw GoogleDriveAuthError.sessionExpired
                }
                throw GoogleDriveAuthError.tokenRequestFailed(status, detail)
            }
        }
        inFlightRefreshTask = refreshTask
        defer { inFlightRefreshTask = nil }
        return try await refreshTask.value
    }

    func signOut() {
        KeychainStore.delete(key: KeychainStore.Keys.googleDriveAccessToken)
        KeychainStore.delete(key: KeychainStore.Keys.googleDriveRefreshToken)
        KeychainStore.delete(key: KeychainStore.Keys.googleDriveTokenExpiry)
        KeychainStore.delete(key: KeychainStore.Keys.googleDriveUserEmail)
        isSignedIn = false
        userEmail = nil
        authError = nil
    }

    func handleRedirectURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == Self.callbackScheme.lowercased()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        if let keyWindow = activeScene?.windows.first(where: { $0.isKeyWindow }) {
            return keyWindow
        }
        if let anyWindow = activeScene?.windows.first {
            return anyWindow
        }
        return ASPresentationAnchor()
    }

    // MARK: - Private Helpers

    private func startAuthenticationSession(url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: url,
                callbackURLScheme: Self.callbackScheme
            ) { callbackURL, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let callbackURL {
                    continuation.resume(returning: callbackURL)
                } else {
                    continuation.resume(throwing: GoogleDriveAuthError.missingCallbackURL)
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.activeSession = session
            if !session.start() {
                self.activeSession = nil
                continuation.resume(throwing: GoogleDriveAuthError.invalidAuthURL)
            }
        }
    }

    private func requestToken(parameters: [String: String]) async throws -> GoogleTokenResponse {
        guard let url = URL(string: Self.tokenEndpoint) else {
            throw GoogleDriveAuthError.invalidTokenResponse
        }

        let bodyString = parameters
            .sorted(by: { $0.key < $1.key })
            .map { "\(Self.formEncode($0.key))=\(Self.formEncode($0.value))" }
            .joined(separator: "&")

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(bodyString.utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw GoogleDriveAuthError.invalidTokenResponse
        }

        guard (200...299).contains(http.statusCode) else {
            let parsed = try? JSONDecoder().decode(GoogleTokenErrorResponse.self, from: data)
            let code = parsed?.error ?? ""
            let desc = parsed?.error_description ?? ""
            let detail = [code, desc].filter { !$0.isEmpty }.joined(separator: ": ")
            throw GoogleDriveAuthError.tokenRequestFailed(http.statusCode, detail.isEmpty ? "未知错误" : detail)
        }

        do {
            return try JSONDecoder().decode(GoogleTokenResponse.self, from: data)
        } catch {
            throw GoogleDriveAuthError.invalidTokenResponse
        }
    }

    private func persistTokens(_ response: GoogleTokenResponse) {
        KeychainStore.save(response.access_token, for: KeychainStore.Keys.googleDriveAccessToken)
        let expiry = Date().timeIntervalSince1970 + response.expires_in
        KeychainStore.save(String(expiry), for: KeychainStore.Keys.googleDriveTokenExpiry)
        if let refreshToken = response.refresh_token, !refreshToken.isEmpty {
            KeychainStore.save(refreshToken, for: KeychainStore.Keys.googleDriveRefreshToken)
        }
    }

    private func fetchAndStoreUserEmail(accessToken: String) async {
        guard let url = URL(string: Self.aboutEndpoint) else { return }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let about = try? JSONDecoder().decode(GoogleDriveAboutResponse.self, from: data),
              let email = about.user?.emailAddress,
              !email.isEmpty else {
            return
        }

        KeychainStore.save(email, for: KeychainStore.Keys.googleDriveUserEmail)
        userEmail = email
    }

    private static func generateBase64URLRandom(byteCount: Int) throws -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        guard status == errSecSuccess else {
            throw GoogleDriveAuthError.randomGenerationFailed
        }
        return base64URLEncode(Data(bytes))
    }

    private static func codeChallengeS256(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return base64URLEncode(Data(digest))
    }

    private static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func formEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: formAllowed) ?? value
    }
}
