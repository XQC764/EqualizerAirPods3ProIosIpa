import AuthenticationServices
import Combine
import CryptoKit
import Foundation
import Security
import UIKit

struct SoundCloudOAuthCredential: Codable {
    let accessToken: String
    let refreshToken: String
    let expiresAt: TimeInterval

    var isExpired: Bool { expiresAt <= Date().timeIntervalSince1970 + 60 }

    init(token: SoundCloudOAuthToken) {
        accessToken = token.accessToken
        refreshToken = token.refreshToken
        expiresAt = Date().timeIntervalSince1970 + max(60, token.expiresIn)
    }
}

@MainActor
final class SoundCloudAccountManager: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = SoundCloudAccountManager()

    @Published private(set) var isConnected = false
    @Published private(set) var username: String?
    @Published private(set) var recentTracks: [SoundCloudTrack] = []
    @Published private(set) var isLoadingRecentTracks = false
    @Published private(set) var isConnecting = false
    @Published private(set) var lastError: String?

    private var credential: SoundCloudOAuthCredential?
    private var authenticationSession: ASWebAuthenticationSession?
    private var tokenRefreshTask: Task<String, Error>?
    private let keychainService = "com.example.PulseEQ.soundcloud"
    private let keychainAccount = "user-oauth-credential"

    private override init() {
        super.init()
        credential = loadCredential()
        isConnected = credential != nil
    }

    func connect(backendURL: String) async throws {
        guard !isConnecting else { return }
        isConnecting = true
        lastError = nil
        defer { isConnecting = false }

        let configuration = try await SoundCloudService.shared.fetchOAuthConfiguration(backendURL: backendURL)
        guard configuration.configured,
              let clientID = configuration.clientID, !clientID.isEmpty,
              let redirectURI = configuration.redirectURI,
              let redirectComponents = URLComponents(string: redirectURI),
              let callbackScheme = redirectComponents.scheme,
              let redirectURL = redirectComponents.url else {
            throw SoundCloudServiceError.serverMessage(
                "SoundCloud sign-in is not configured. Add SOUNDCLOUD_CLIENT_ID, SOUNDCLOUD_CLIENT_SECRET, and SOUNDCLOUD_REDIRECT_URI to your backend environment, then restart it."
            )
        }

        let state = Self.randomURLSafeString(byteCount: 32)
        let verifier = Self.randomURLSafeString(byteCount: 48)
        let challengeData = SHA256.hash(data: Data(verifier.utf8))
        let challenge = Data(challengeData).base64URLEncodedString()

        guard var components = URLComponents(string: "https://secure.soundcloud.com/authorize") else {
            throw SoundCloudServiceError.invalidResponse
        }
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURL.absoluteString),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "display", value: "popup")
        ]
        guard let authorizationURL = components.url else {
            throw SoundCloudServiceError.invalidResponse
        }

        let callbackURL = try await startAuthenticationSession(url: authorizationURL, callbackScheme: callbackScheme)
        guard let callback = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false),
              callback.scheme?.lowercased() == callbackScheme.lowercased(),
              callback.host?.lowercased() == "soundcloud",
              callback.path == "/callback" else {
            throw SoundCloudServiceError.serverMessage("SoundCloud returned an unexpected sign-in callback.")
        }
        let values = Dictionary(callback.queryItems?.map { ($0.name, $0.value ?? "") } ?? [], uniquingKeysWith: { first, _ in first })
        guard values["state"] == state else {
            throw SoundCloudServiceError.serverMessage("SoundCloud sign-in could not be verified. Please try again.")
        }
        if let oauthError = values["error"], !oauthError.isEmpty {
            let description = values["error_description"] ?? oauthError
            throw SoundCloudServiceError.serverMessage("SoundCloud authorization was not completed: \(description)")
        }
        guard let code = values["code"], !code.isEmpty else {
            throw SoundCloudServiceError.serverMessage("SoundCloud did not return an authorization code.")
        }

        let token = try await SoundCloudService.shared.exchangeAuthorizationCode(
            code: code,
            codeVerifier: verifier,
            redirectURI: redirectURL.absoluteString,
            backendURL: backendURL
        )
        let newCredential = SoundCloudOAuthCredential(token: token)
        try saveCredential(newCredential)
        credential = newCredential
        isConnected = true

        do {
            let profile = try await SoundCloudService.shared.fetchAccountProfile(
                accessToken: newCredential.accessToken,
                backendURL: backendURL
            )
            username = profile.username
            try await refreshRecentTracks(backendURL: backendURL)
        } catch {
            // Authentication is still valid. Surface the profile/history error without
            // discarding a successful OAuth grant.
            lastError = error.localizedDescription
        }
    }

    func refreshRecentTracks(backendURL: String) async throws {
        guard isConnected else {
            throw SoundCloudServiceError.serverMessage("Connect your SoundCloud account first.")
        }
        isLoadingRecentTracks = true
        lastError = nil
        defer { isLoadingRecentTracks = false }

        let accessToken = try await validAccessToken(backendURL: backendURL)
        do {
            let profile = try await SoundCloudService.shared.fetchAccountProfile(
                accessToken: accessToken,
                backendURL: backendURL
            )
            username = profile.username
            recentTracks = try await SoundCloudService.shared.fetchRecentlyPlayedTracks(
                accessToken: accessToken,
                backendURL: backendURL
            )
        } catch {
            lastError = error.localizedDescription
            throw error
        }
    }

    func disconnect(backendURL: String) async {
        if let credential {
            let token = (try? await validAccessToken(backendURL: backendURL)) ?? credential.accessToken
            try? await SoundCloudService.shared.disconnectAccount(accessToken: token, backendURL: backendURL)
        }
        clearCredential()
        credential = nil
        tokenRefreshTask = nil
        isConnected = false
        username = nil
        recentTracks = []
        lastError = nil
    }

    private func validAccessToken(backendURL: String) async throws -> String {
        guard let credential else {
            throw SoundCloudServiceError.serverMessage("Connect your SoundCloud account first.")
        }
        guard credential.isExpired else { return credential.accessToken }
        if let tokenRefreshTask { return try await tokenRefreshTask.value }

        let refreshTask = Task { @MainActor in
            let refreshed = try await SoundCloudService.shared.refreshAuthorization(
                refreshToken: credential.refreshToken,
                backendURL: backendURL
            )
            let replacement = SoundCloudOAuthCredential(token: refreshed)
            try saveCredential(replacement)
            self.credential = replacement
            return replacement.accessToken
        }
        tokenRefreshTask = refreshTask
        defer { tokenRefreshTask = nil }
        return try await refreshTask.value
    }

    private func startAuthenticationSession(url: URL, callbackScheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { [weak self] callbackURL, error in
                Task { @MainActor in self?.authenticationSession = nil }
                if let error {
                    continuation.resume(throwing: error)
                } else if let callbackURL {
                    continuation.resume(returning: callbackURL)
                } else {
                    continuation.resume(throwing: SoundCloudServiceError.serverMessage("SoundCloud sign-in was cancelled."))
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            authenticationSession = session
            if !session.start() {
                authenticationSession = nil
                continuation.resume(throwing: SoundCloudServiceError.serverMessage("Could not open the SoundCloud sign-in page."))
            }
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) ?? UIWindow()
    }

    private func saveCredential(_ credential: SoundCloudOAuthCredential) throws {
        let data = try JSONEncoder().encode(credential)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = query
            attributes.forEach { addQuery[$0.key] = $0.value }
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw SoundCloudServiceError.serverMessage("Could not securely save the SoundCloud sign-in on this iPhone (Keychain error \(addStatus)).") }
        } else if status != errSecSuccess {
            throw SoundCloudServiceError.serverMessage("Could not update the secure SoundCloud sign-in (Keychain error \(status)).")
        }
    }

    private func loadCredential() -> SoundCloudOAuthCredential? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(SoundCloudOAuthCredential.self, from: data)
    }

    private func clearCredential() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
        SecItemDelete(query as CFDictionary)
    }

    private static func randomURLSafeString(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            bytes = (0..<byteCount).map { _ in UInt8.random(in: 0...255) }
        }
        return Data(bytes).base64URLEncodedString()
    }
}

private extension Data {
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
