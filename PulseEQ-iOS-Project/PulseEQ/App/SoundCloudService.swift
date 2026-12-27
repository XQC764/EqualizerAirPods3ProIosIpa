import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct SoundCloudTrack: Decodable, Identifiable, Hashable {
    struct User: Decodable, Hashable {
        let username: String?
    }

    let id: Int64
    let urn: String
    let title: String
    let user: User?
    let artworkURL: String?
    let duration: Int?
    let permalinkURL: String?
    let access: String?
    let streamable: Bool?

    var artistName: String { user?.username ?? "SoundCloud creator" }
    var durationText: String {
        guard let duration, duration > 0 else { return "Audio" }
        let totalSeconds = duration / 1_000
        return String(format: "%d:%02d", totalSeconds / 60, totalSeconds % 60)
    }

    var safePermalinkURL: URL? {
        guard let permalinkURL, let url = URL(string: permalinkURL),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              host == "soundcloud.com" || host.hasSuffix(".soundcloud.com") else {
            return nil
        }
        return url
    }

    enum CodingKeys: String, CodingKey {
        case id, urn, title, user, duration, access, streamable
        case artworkURL = "artwork_url"
        case permalinkURL = "permalink_url"
    }
}

private struct SearchResponse: Decodable {
    let collection: [SoundCloudTrack]
}

private struct BackendHealth: Decodable {
    let ok: Bool
    let credentialsConfigured: Bool
}

struct SoundCloudOAuthConfiguration: Decodable {
    let configured: Bool
    let clientID: String?
    let redirectURI: String?

    enum CodingKeys: String, CodingKey {
        case configured
        case clientID = "client_id"
        case redirectURI = "redirect_uri"
    }
}

struct SoundCloudOAuthToken: Decodable {
    let accessToken: String
    let refreshToken: String
    let expiresIn: TimeInterval

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
    }
}

struct SoundCloudAccountProfile: Decodable {
    let username: String
}

private struct SoundCloudTrackCollection: Decodable {
    let collection: [SoundCloudTrack]
}

private struct OAuthExchangeRequest: Encodable {
    let code: String
    let codeVerifier: String
    let redirectURI: String

    enum CodingKeys: String, CodingKey {
        case code
        case codeVerifier = "code_verifier"
        case redirectURI = "redirect_uri"
    }
}

private struct OAuthRefreshRequest: Encodable {
    let refreshToken: String
    enum CodingKeys: String, CodingKey { case refreshToken = "refresh_token" }
}

enum SoundCloudServiceError: LocalizedError {
    case invalidBackendURL
    case invalidResponse
    case serverMessage(String)
    case trackUnavailable
    case backendCredentialsMissing

    var errorDescription: String? {
        switch self {
        case .invalidBackendURL:
            return "Enter your real HTTPS backend address in Settings. The example URL is only a placeholder."
        case .invalidResponse:
            return "The SoundCloud service returned an unexpected response."
        case .serverMessage(let message):
            return message
        case .trackUnavailable:
            return "This SoundCloud track is not available for full playback. Try another public, playable track."
        case .backendCredentialsMissing:
            return "The backend is online, but SoundCloud API credentials are missing. Add them to the backend's private .env file and restart the server."
        }
    }
}

final class SoundCloudService {
    static let shared = SoundCloudService()
    private let session: URLSession
    private let decoder = JSONDecoder()

    private init() {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60 * 60 * 2
        session = URLSession(configuration: configuration)
    }

    func fetchOAuthConfiguration(backendURL: String) async throws -> SoundCloudOAuthConfiguration {
        let base = try validatedBaseURL(backendURL)
        let url = base.appendingPathComponent("api").appendingPathComponent("auth").appendingPathComponent("config")
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        try validate(response: response, data: data)
        return try decoder.decode(SoundCloudOAuthConfiguration.self, from: data)
    }

    func exchangeAuthorizationCode(
        code: String,
        codeVerifier: String,
        redirectURI: String,
        backendURL: String
    ) async throws -> SoundCloudOAuthToken {
        let base = try validatedBaseURL(backendURL)
        let url = base.appendingPathComponent("api").appendingPathComponent("auth").appendingPathComponent("exchange")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(OAuthExchangeRequest(code: code, codeVerifier: codeVerifier, redirectURI: redirectURI))
        let (data, response) = try await session.data(for: request)
        try validate(response: response, data: data)
        return try decoder.decode(SoundCloudOAuthToken.self, from: data)
    }

    func refreshAuthorization(refreshToken: String, backendURL: String) async throws -> SoundCloudOAuthToken {
        let base = try validatedBaseURL(backendURL)
        let url = base.appendingPathComponent("api").appendingPathComponent("auth").appendingPathComponent("refresh")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(OAuthRefreshRequest(refreshToken: refreshToken))
        let (data, response) = try await session.data(for: request)
        try validate(response: response, data: data)
        return try decoder.decode(SoundCloudOAuthToken.self, from: data)
    }

    func fetchAccountProfile(accessToken: String, backendURL: String) async throws -> SoundCloudAccountProfile {
        let url = try validatedBaseURL(backendURL)
            .appendingPathComponent("api").appendingPathComponent("me")
        var request = authenticatedRequest(url: url, accessToken: accessToken)
        request.httpMethod = "GET"
        let (data, response) = try await session.data(for: request)
        try validate(response: response, data: data)
        return try decoder.decode(SoundCloudAccountProfile.self, from: data)
    }

    func fetchRecentlyPlayedTracks(accessToken: String, backendURL: String) async throws -> [SoundCloudTrack] {
        let url = try validatedBaseURL(backendURL)
            .appendingPathComponent("api").appendingPathComponent("me").appendingPathComponent("recently-played")
        var request = authenticatedRequest(url: url, accessToken: accessToken)
        request.httpMethod = "GET"
        let (data, response) = try await session.data(for: request)
        try validate(response: response, data: data)
        return try decoder.decode(SoundCloudTrackCollection.self, from: data).collection
    }

    func disconnectAccount(accessToken: String, backendURL: String) async throws {
        let url = try validatedBaseURL(backendURL)
            .appendingPathComponent("api").appendingPathComponent("auth").appendingPathComponent("disconnect")
        var request = authenticatedRequest(url: url, accessToken: accessToken)
        request.httpMethod = "POST"
        let (data, response) = try await session.data(for: request)
        try validate(response: response, data: data)
    }

    private func authenticatedRequest(url: URL, accessToken: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        return request
    }

    func testBackend(backendURL: String) async throws {
        let base = try validatedBaseURL(backendURL)
        let url = base.appendingPathComponent("health")
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        try validate(response: response, data: data)

        let health = try decoder.decode(BackendHealth.self, from: data)
        guard health.ok else {
            throw SoundCloudServiceError.serverMessage("The backend responded, but its health check failed.")
        }
        guard health.credentialsConfigured else {
            throw SoundCloudServiceError.backendCredentialsMissing
        }
    }

    func searchTracks(query: String, backendURL: String) async throws -> [SoundCloudTrack] {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedQuery.isEmpty, normalizedQuery.count <= 100 else {
            throw SoundCloudServiceError.serverMessage("Enter a search term between 1 and 100 characters.")
        }
        let base = try validatedBaseURL(backendURL)
        var components = URLComponents(url: base.appendingPathComponent("api").appendingPathComponent("search"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "q", value: normalizedQuery)]
        guard let url = components?.url else { throw SoundCloudServiceError.invalidBackendURL }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        try validate(response: response, data: data)
        return try decoder.decode(SearchResponse.self, from: data).collection
    }

    func downloadTrack(_ track: SoundCloudTrack, backendURL: String) async throws -> URL {
        guard track.access != "blocked",
              track.access == "playable" || track.streamable == true,
              track.urn.range(of: "^soundcloud:tracks:[0-9]+$", options: .regularExpression) != nil else {
            throw SoundCloudServiceError.trackUnavailable
        }

        let base = try validatedBaseURL(backendURL)
        let url = base
            .appendingPathComponent("api")
            .appendingPathComponent("tracks")
            .appendingPathComponent(track.urn)
            .appendingPathComponent("audio")
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("audio/mpeg", forHTTPHeaderField: "Accept")

        let (temporaryURL, response) = try await session.download(for: request)
        guard let http = response as? HTTPURLResponse else { throw SoundCloudServiceError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            let data = (try? Data(contentsOf: temporaryURL)) ?? Data()
            try validate(response: http, data: data)
            throw SoundCloudServiceError.invalidResponse
        }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PulseEQ-Audio", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent("soundcloud-\(track.id)-\(UUID().uuidString).mp3")
        try FileManager.default.moveItem(at: temporaryURL, to: destination)
        return destination
    }

    private func validatedBaseURL(_ rawValue: String) throws -> URL {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              let host = components.host,
              !host.isEmpty,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil,
              let url = components.url else {
            throw SoundCloudServiceError.invalidBackendURL
        }
        return url
    }

    private func validate(response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { throw SoundCloudServiceError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            if let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let message = body["error"] as? String {
                throw SoundCloudServiceError.serverMessage(message)
            }
            throw SoundCloudServiceError.serverMessage("Backend request failed (HTTP \(http.statusCode)). Check the backend URL and SoundCloud credentials.")
        }
    }
}
