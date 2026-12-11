import Foundation

struct PlaylistInfo: Identifiable, Hashable, Codable {
    static let likedID = "liked"

    let id: String
    let name: String
    let imageURL: URL?
    var total: Int?
    /// Changes whenever the playlist's contents change.
    var snapshotID: String?

    var isLiked: Bool { id == Self.likedID }

    static let liked = PlaylistInfo(id: likedID, name: "Liked Songs", imageURL: nil, total: nil, snapshotID: nil)
}

/// A song as the taste matcher sees it: which artists and album it belongs to.
struct TrackRef: Codable, Hashable {
    let uri: String
    let artists: [String]
    let album: String?
}

struct NowPlaying: Equatable {
    let uri: String
    let title: String
    let subtitle: String
    let artURL: URL?
    let isPlaying: Bool
    var artistIDs: [String] = []
    var albumID: String?
    var artistNames: [String] = []
    /// Industry song code; used to find the song on MusicBrainz.
    var isrc: String?

    var ref: TrackRef { TrackRef(uri: uri, artists: artistIDs, album: albumID) }
}

/// Thin client for the few Web API calls Tunepie needs.
/// Uses the February 2026 endpoint names (`/playlists/{id}/items`).
@MainActor
final class SpotifyAPI {
    private let auth: SpotifyAuth
    private let base = "https://api.spotify.com/v1"

    /// Set when Spotify asks Tunepie to back off for a long time. Kept across
    /// relaunches, because calling during a block makes Spotify extend it.
    nonisolated static var blockedUntil: Date? {
        get {
            let t = UserDefaults.standard.double(forKey: "spotifyBlockedUntil")
            return t > Date().timeIntervalSince1970 ? Date(timeIntervalSince1970: t) : nil
        }
        set { UserDefaults.standard.set(newValue?.timeIntervalSince1970 ?? 0, forKey: "spotifyBlockedUntil") }
    }

    init(auth: SpotifyAuth) { self.auth = auth }

    struct User: Decodable {
        let id: String
        let display_name: String?
    }

    func me() async throws -> User {
        let (data, _) = try await send("GET", URL(string: "\(base)/me")!)
        return try JSONDecoder().decode(User.self, from: data)
    }

    /// Playlists the user can add to: ones they own, plus collaborative ones.
    func editablePlaylists(userID: String) async throws -> [PlaylistInfo] {
        var result: [PlaylistInfo] = []
        var next: URL? = URL(string: "\(base)/me/playlists?limit=50")
        var first = true
        while let url = next {
            // Background reading is paced so it never crowds out adds.
            if !first { try await Task.sleep(for: .milliseconds(400)) }
            first = false
            let (data, _) = try await send("GET", url)
            let page = try JSONDecoder().decode(Page.self, from: data)
            for case let p? in page.items where p.owner?.id == userID || p.collaborative == true {
                let image = p.images?.last?.url ?? p.images?.first?.url
                result.append(PlaylistInfo(id: p.id, name: p.name,
                                           imageURL: image.flatMap(URL.init(string:)),
                                           total: p.items?.total ?? p.tracks?.total,
                                           snapshotID: p.snapshot_id))
            }
            next = page.next.flatMap(URL.init(string:))
        }
        return result
    }

    /// nil when nothing is playing.
    func currentlyPlaying() async throws -> NowPlaying? {
        let url = URL(string: "\(base)/me/player/currently-playing?additional_types=track,episode")!
        let (data, status) = try await send("GET", url)
        guard status != 204, !data.isEmpty else { return nil }
        let dto = try JSONDecoder().decode(CurrentlyPlaying.self, from: data)
        guard let item = dto.item else { return nil }
        let subtitle = item.artists?.map(\.name).joined(separator: ", ")
            ?? item.show?.name ?? ""
        let images = item.album?.images ?? item.images ?? []
        let art = images.sorted { ($0.width ?? 0) < ($1.width ?? 0) }
            .first { ($0.width ?? 0) >= 64 } ?? images.first
        return NowPlaying(uri: item.uri, title: item.name, subtitle: subtitle,
                          artURL: art.flatMap { URL(string: $0.url) },
                          isPlaying: dto.is_playing ?? false,
                          artistIDs: item.artists?.compactMap(\.id) ?? [],
                          albumID: item.album?.id,
                          artistNames: item.artists?.map(\.name) ?? [],
                          isrc: item.external_ids?.isrc)
    }

    /// Adds the song and returns the playlist's new snapshot ID.
    @discardableResult
    func add(uri: String, toPlaylist id: String) async throws -> String? {
        var url = URL(string: base)!
        url.append(path: "playlists/\(id)/items")
        let body = try JSONEncoder().encode(["uris": [uri]])
        let (data, _) = try await send("POST", url, body: body)
        return (try? JSONDecoder().decode(Snapshot.self, from: data))?.snapshot_id
    }

    /// Removes every copy of the song from the playlist; returns the new snapshot ID.
    @discardableResult
    func remove(uri: String, fromPlaylist id: String) async throws -> String? {
        var url = URL(string: base)!
        url.append(path: "playlists/\(id)/items")
        // Feb 2026: the body field was renamed from `tracks` to `items`.
        let body = try JSONEncoder().encode(["items": [["uri": uri]]])
        let (data, _) = try await send("DELETE", url, body: body)
        return (try? JSONDecoder().decode(Snapshot.self, from: data))?.snapshot_id
    }

    func unlike(uri: String) async throws {
        var comps = URLComponents(string: "\(base)/me/library")!
        comps.queryItems = [.init(name: "uris", value: uri)]
        _ = try await send("DELETE", comps.url!)
    }

    /// Every song in a playlist the user owns or collaborates on, with artists and album.
    func tracks(inPlaylist id: String) async throws -> [TrackRef] {
        var tracks: [TrackRef] = []
        var comps = URLComponents(string: base)!
        comps.path += "/playlists/\(id)/items"
        comps.queryItems = [.init(name: "limit", value: "50"), .init(name: "additional_types", value: "track,episode")]
        var next: URL? = comps.url
        while let url = next {
            let (data, _) = try await send("GET", url)
            let page = try JSONDecoder().decode(ItemsPage.self, from: data)
            for entry in page.items {
                guard let item = entry?.item ?? entry?.track, let uri = item.uri else { continue }
                tracks.append(TrackRef(uri: uri,
                                       artists: item.artists?.compactMap(\.id) ?? [],
                                       album: item.album?.id))
            }
            next = page.next.flatMap(URL.init(string:))
        }
        return tracks
    }

    /// Whether the song is in the user's Liked Songs.
    func isLiked(uri: String) async throws -> Bool {
        var comps = URLComponents(string: "\(base)/me/library/contains")!
        comps.queryItems = [.init(name: "uris", value: uri)]
        let (data, _) = try await send("GET", comps.url!)
        return (try JSONDecoder().decode([Bool].self, from: data)).first ?? false
    }

    func like(uri: String) async throws {
        var comps = URLComponents(string: "\(base)/me/library")!
        comps.queryItems = [.init(name: "uris", value: uri)]
        _ = try await send("PUT", comps.url!)
    }

    // MARK: - Transport

    private struct APIErrorBody: Decodable {
        struct Inner: Decodable { let message: String? }
        let error: Inner?
    }

    @discardableResult
    private func send(_ method: String, _ url: URL, body: Data? = nil,
                      retryOn401: Bool = true, rateLimitRetries: Int = 3) async throws -> (Data, Int) {
        if let until = Self.blockedUntil { throw SpotifyError.rateLimited(until: until) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 15
        request.setValue("Bearer \(try await auth.validAccessToken())", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (200..<300).contains(status) { return (data, status) }

        let message = (try? JSONDecoder().decode(APIErrorBody.self, from: data))?.error?.message
        let retryAfter = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After")
        APILog.write("\(method) \(url.path) → \(status)\(retryAfter.map { " retry-after \($0)s" } ?? "") \(message ?? "")")
        switch status {
        case 401 where retryOn401:
            auth.invalidateAccessToken()
            return try await send(method, url, body: body, retryOn401: false,
                                  rateLimitRetries: rateLimitRetries)
        case 401:
            throw SpotifyError.message("Spotify rejected the sign-in. Sign in again from Settings.")
        case 403 where (message ?? "").lowercased().contains("registered"):
            throw SpotifyError.notRegistered
        case 403 where (message ?? "").lowercased().contains("scope"):
            throw SpotifyError.missingPermission
        case 403:
            throw SpotifyError.message(
                "Spotify refused this (\(message ?? "forbidden")).")
        case 404 where method == "POST" || method == "DELETE":
            throw SpotifyError.message("That playlist no longer exists or you can't edit it.")
        case 429:
            // Short waits: retry quietly. Long waits: stop all calls until then.
            let wait = Double(retryAfter ?? "") ?? 5
            if wait <= 10, rateLimitRetries > 0 {
                try await Task.sleep(for: .seconds(wait))
                return try await send(method, url, body: body, retryOn401: retryOn401,
                                      rateLimitRetries: rateLimitRetries - 1)
            }
            let until = Date().addingTimeInterval(max(wait, 30))
            Self.blockedUntil = until
            throw SpotifyError.rateLimited(until: until)
        default:
            throw SpotifyError.message("Spotify error \(status)\(message.map { ": \($0)" } ?? "").")
        }
    }

    // MARK: - DTOs

    private struct ImageDTO: Decodable { let url: String; let width: Int? }
    private struct CountDTO: Decodable { let total: Int? }
    private struct OwnerDTO: Decodable { let id: String }
    private struct PlaylistDTO: Decodable {
        let id: String
        let name: String
        let images: [ImageDTO]?
        let owner: OwnerDTO?
        let collaborative: Bool?
        let items: CountDTO?   // renamed from `tracks` in Feb 2026
        let tracks: CountDTO?
        let snapshot_id: String?
    }
    private struct Snapshot: Decodable { let snapshot_id: String? }
    private struct IDDTO: Decodable { let id: String? }
    private struct URIDTO: Decodable {
        let uri: String?
        let artists: [IDDTO]?
        let album: IDDTO?
    }
    private struct ItemEntry: Decodable {
        let item: URIDTO?    // Feb 2026 name
        let track: URIDTO?   // older name, just in case
    }
    private struct ItemsPage: Decodable {
        let items: [ItemEntry?]
        let next: String?
    }
    private struct Page: Decodable {
        let items: [PlaylistDTO?]
        let next: String?
    }
    private struct ExternalIDs: Decodable { let isrc: String? }
    private struct NameDTO: Decodable { let name: String; let id: String? }
    private struct AlbumDTO: Decodable { let images: [ImageDTO]?; let id: String? }
    private struct ItemDTO: Decodable {
        let uri: String
        let name: String
        let artists: [NameDTO]?
        let album: AlbumDTO?
        let external_ids: ExternalIDs?
        let show: NameDTO?
        let images: [ImageDTO]?
    }
    private struct CurrentlyPlaying: Decodable {
        let is_playing: Bool?
        let item: ItemDTO?
    }
}


/// Small log of failed Spotify calls, in Application Support/api.log.
/// Only status codes and endpoint paths; no tokens or song data.
enum APILog {
    private static let url = AppPaths.support.appendingPathComponent("api.log")

    static func write(_ line: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let data = Data("\(stamp) \(line)\n".utf8)
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           (attrs[.size] as? Int ?? 0) > 200_000 {
            try? FileManager.default.removeItem(at: url)
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile(); handle.write(data); try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }
}
