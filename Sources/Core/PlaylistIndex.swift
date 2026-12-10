import Foundation

/// Local record of what's in each of the user's playlists: which songs (for
/// the "Saved in" ticks) and which artists and albums (for taste matching).
/// A playlist is only re-read when Spotify's snapshot ID for it changes.
@MainActor
final class PlaylistIndex {
    /// Bump when the stored shape changes, to re-read every playlist once.
    private static let version = 2

    private struct Entry: Codable {
        var snapshotID: String?
        var version: Int?
        var tracks: [TrackRef]
    }

    /// Per-playlist counts derived from `tracks`, kept in memory.
    struct Profile {
        var uris: Set<String> = []
        var artists: [String: Int] = [:]
        var albums: [String: Int] = [:]
        var size = 0
        /// Σ count² over artists, for cosine similarity.
        var artistNormSq = 0.0
    }

    private var entries: [String: Entry] = [:]
    private(set) var profiles: [String: Profile] = [:]
    private let url = AppPaths.support.appendingPathComponent("index.json")

    init() {
        if let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder().decode([String: Entry].self, from: data) {
            entries = saved.filter { $0.value.version == Self.version }
            entries.keys.forEach(rebuildProfile)
        }
    }

    /// Playlists that need (re)reading, given the latest playlist list.
    func stale(_ playlists: [PlaylistInfo]) -> [PlaylistInfo] {
        playlists.filter { p in
            guard let entry = entries[p.id] else { return true }
            return p.snapshotID == nil || entry.snapshotID != p.snapshotID
        }
    }

    func isIndexed(_ playlistID: String) -> Bool { entries[playlistID] != nil }

    func store(_ tracks: [TrackRef], for playlist: PlaylistInfo) {
        entries[playlist.id] = Entry(snapshotID: playlist.snapshotID, version: Self.version, tracks: tracks)
        rebuildProfile(playlist.id)
    }

    /// After Tunepie adds a song itself, update in place instead of re-reading.
    func recordAdd(_ track: TrackRef, to playlistID: String, newSnapshot: String?) {
        guard var entry = entries[playlistID] else { return }
        entry.tracks.append(track)
        entry.snapshotID = newSnapshot ?? entry.snapshotID
        entries[playlistID] = entry
        rebuildProfile(playlistID)
    }

    func recordRemove(_ uri: String, from playlistID: String, newSnapshot: String?) {
        guard var entry = entries[playlistID] else { return }
        entry.tracks.removeAll { $0.uri == uri }
        entry.snapshotID = newSnapshot ?? entry.snapshotID
        entries[playlistID] = entry
        rebuildProfile(playlistID)
    }

    /// Drops playlists that no longer exist.
    func prune(keeping playlists: [PlaylistInfo]) {
        let ids = Set(playlists.map(\.id))
        entries = entries.filter { ids.contains($0.key) }
        profiles = profiles.filter { ids.contains($0.key) }
    }

    func playlists(containing uri: String) -> Set<String> {
        Set(profiles.compactMap { $0.value.uris.contains(uri) ? $0.key : nil })
    }

    /// Every distinct song across the index, for offline evaluation.
    func allTracks() -> [TrackRef] {
        var seen = Set<String>()
        var result: [TrackRef] = []
        for entry in entries.values {
            for track in entry.tracks where seen.insert(track.uri).inserted { result.append(track) }
        }
        return result
    }

    func save() {
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: url, options: .atomic)
        }
    }

    func clear() {
        entries = [:]
        profiles = [:]
        try? FileManager.default.removeItem(at: url)
    }

    private func rebuildProfile(_ id: String) {
        guard let entry = entries[id] else { profiles[id] = nil; return }
        var profile = Profile()
        for track in entry.tracks {
            profile.uris.insert(track.uri)
            for artist in Set(track.artists) { profile.artists[artist, default: 0] += 1 }
            if let album = track.album { profile.albums[album, default: 0] += 1 }
        }
        profile.size = entry.tracks.count
        profile.artistNormSq = profile.artists.values.reduce(0) { $0 + Double($1 * $1) }
        profiles[id] = profile
    }
}
