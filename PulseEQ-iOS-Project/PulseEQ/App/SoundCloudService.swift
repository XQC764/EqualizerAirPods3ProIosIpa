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

    enum CodingKeys: String, CodingKey {
        case id, urn, title, user, duration, access, streamable
        case artworkURL = "artwork_url"
        case permalinkURL = "permalink_url"
    }
}

private struct SearchResponse: Decodable {
    let collection: [SoundCloudTrack]
}

enum SoundCloudServiceError: LocalizedError {
    case invalidBackendURL
    case invalidResponse
    case serverMessage(String)
    case trackUnavailable

    var errorDescription: String? {
        switch self {
        case .invalidBackendURL: return "Enter a valid HTTPS backend URL in Settings."
        case .invalidResponse: return "The SoundCloud service returned an unexpected response."
        case .serverMessage(let message): return message
        case .trackUnavailable: return "This SoundCloud track is not available for playback. Try another public, playable track."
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

    func searchTracks(query: String, backendURL: String) async throws -> [SoundCloudTrack] {
        let base = try validatedBaseURL(backendURL)
        guard var components = URLComponents(url: base.appendingPathComponent("api/search"), resolvingAgainstBaseURL: false) else {
            throw SoundCloudServiceError.invalidBackendURL
        }
        components.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = components.url else { throw SoundCloudServiceError.invalidBackendURL }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        try validate(response: response, data: data)
        return try decoder.decode(SearchResponse.self, from: data).collection
    }

    func downloadTrack(_ track: SoundCloudTrack, backendURL: String) async throws -> URL {
        guard track.access == "playable" || track.streamable == true else {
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
        request.setValue("audio/*,*/*;q=0.8", forHTTPHeaderField: "Accept")

        let (temporaryURL, response) = try await session.download(for: request)
        guard let http = response as? HTTPURLResponse else { throw SoundCloudServiceError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            let data = (try? Data(contentsOf: temporaryURL)) ?? Data()
            try validate(response: http, data: data)
            throw SoundCloudServiceError.invalidResponse
        }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PulseEQ-Audio", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent("soundcloud-\(track.id)-\(UUID().uuidString).audio")
        try FileManager.default.moveItem(at: temporaryURL, to: destination)
        return destination
    }

    private func validatedBaseURL(_ rawValue: String) throws -> URL {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "https",
              url.host != nil else {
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
