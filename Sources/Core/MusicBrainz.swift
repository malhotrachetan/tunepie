import Foundation

/// Genre labels from MusicBrainz (free, no key). Spotify returns empty genre
/// lists for apps like Tunepie, so this is where the header chips come from.
///
/// Lookup: song ISRC → MusicBrainz artists → their genres. If the ISRC isn't
/// known, falls back to an exact artist-name search. MusicBrainz allows about
/// one request a second, so calls are spaced out and results cached per artist.
actor MusicBrainz {
    static let shared = MusicBrainz()

    private let base = "https://musicbrainz.org/ws/2"
    private let session: URLSession
    private var lastRequest = Date.distantPast
    /// Spotify artist ID → genres (empty = looked up, none found).
    private var cache: [String: [String]]
    private let cacheURL = AppPaths.support.appendingPathComponent("genres.json")

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["User-Agent": "Tunepie/\(AppConfig.version) ( https://tunepie.com )",
                                        "Accept": "application/json"]
        config.timeoutIntervalForRequest = 10
        session = URLSession(configuration: config)
        if let data = try? Data(contentsOf: cacheURL),
           let saved = try? JSONDecoder().decode([String: [String]].self, from: data) {
            cache = saved
        } else {
            cache = [:]
        }
    }

    /// Up to `limit` genres for the song, most voted first.
    func genres(for track: NowPlaying, limit: Int = 3) async -> [String] {
        let ids = track.artistIDs
        if !ids.isEmpty, ids.allSatisfy({ cache[$0] != nil }) {
            return merge(ids.map { cache[$0] ?? [] }, limit: limit)
        }

        var byArtist: [[String]] = []
        var failed = false   // a request errored: don't cache "no genres"
        // 1. Exact song match by ISRC.
        if let isrc = track.isrc {
            switch await artistIDs(isrc: isrc) {
            case .some(let mbids):
                for mbid in mbids.prefix(3) {
                    if let g = await artistGenres(mbid: mbid) { byArtist.append(g) } else { failed = true }
                }
            case .none: failed = true
            }
        }
        // 2. Otherwise the main artist by exact name.
        if byArtist.allSatisfy(\.isEmpty), let name = track.artistNames.first {
            switch await artistID(exactName: name) {
            case .some(.some(let mbid)):
                if let g = await artistGenres(mbid: mbid) { byArtist = [g] } else { failed = true }
            case .some(.none): break
            case .none: failed = true
            }
        }

        let result = merge(byArtist, limit: 6)
        // Cache under the song's main Spotify artist (credits rarely line up 1:1).
        if let main = ids.first, !result.isEmpty || !failed { cache[main] = result; save() }
        return Array(result.prefix(limit))
    }

    private func merge(_ lists: [[String]], limit: Int) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for list in lists { for g in list where seen.insert(g).inserted { out.append(g) } }
        return Array(out.prefix(limit))
    }

    // MARK: Requests

    private func artistIDs(isrc: String) async -> [String]? {
        struct Credit: Decodable { struct A: Decodable { let id: String }; let artist: A }
        struct Recording: Decodable {
            let artistCredit: [Credit]?
            enum CodingKeys: String, CodingKey { case artistCredit = "artist-credit" }
        }
        struct Response: Decodable { let recordings: [Recording]? }
        switch await fetch(Response.self, "isrc/\(isrc)", ["inc": "artist-credits"]) {
        case .ok(let r): return r.recordings?.first?.artistCredit?.map(\.artist.id) ?? []
        case .notFound: return []
        case .failed: return nil
        }
    }

    /// nil = request failed; .some(nil) = no single exact match.
    private func artistID(exactName name: String) async -> String?? {
        struct Artist: Decodable { let id: String; let name: String; let score: Int? }
        struct Response: Decodable { let artists: [Artist]? }
        let escaped = name.replacingOccurrences(of: "\"", with: "")
        guard case .ok(let r) = await fetch(Response.self, "artist", ["query": "artist:\"\(escaped)\"", "limit": "5"]) else { return nil }
        let exact = (r.artists ?? []).filter {
            ($0.score ?? 0) >= 100 && $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        // Several artists share the name: we can't tell which, so show nothing.
        return .some(exact.count == 1 ? exact[0].id : nil)
    }

    private func artistGenres(mbid: String) async -> [String]? {
        struct Genre: Decodable { let name: String; let count: Int? }
        struct Response: Decodable { let genres: [Genre]? }
        guard case .ok(let r) = await fetch(Response.self, "artist/\(mbid)", ["inc": "genres"]) else { return nil }
        return (r.genres ?? [])
            .filter { ($0.count ?? 0) > 0 }
            .sorted { ($0.count ?? 0) > ($1.count ?? 0) }
            .map(\.name)
    }

    private enum Result<T> { case ok(T), notFound, failed }

    /// GET with ~1 request/second spacing and retries while MusicBrainz is busy (503).
    private func fetch<T: Decodable>(_ type: T.Type, _ path: String, _ query: [String: String]) async -> Result<T> {
        var comps = URLComponents(string: "\(base)/\(path)")!
        comps.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } + [.init(name: "fmt", value: "json")]
        guard let url = comps.url else { return .failed }
        for attempt in 0..<4 {
            let wait = 1.1 - Date().timeIntervalSince(lastRequest)
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            lastRequest = Date()
            guard let (data, response) = try? await session.data(from: url),
                  let http = response as? HTTPURLResponse else { return .failed }
            switch http.statusCode {
            case 200:
                guard let value = try? JSONDecoder().decode(T.self, from: data) else { return .failed }
                return .ok(value)
            case 404: return .notFound
            case 503: try? await Task.sleep(for: .seconds(Double(attempt + 1) * 2))
            default: return .failed
            }
        }
        return .failed
    }

    private func save() {
        if let data = try? JSONEncoder().encode(cache) { try? data.write(to: cacheURL, options: .atomic) }
    }

    func clear() {
        cache = [:]
        try? FileManager.default.removeItem(at: cacheURL)
    }
}
