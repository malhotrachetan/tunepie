import Foundation

/// Step 1 of taste matching: how well a song fits each playlist, judged only
/// by what's already in the user's playlists. No audio data, no network.
///
/// Three signals, each 0…1:
/// - artist: the playlist already has songs by this artist
/// - related: the playlist looks like other playlists where this artist lives
///   (cosine similarity of artist mixes, leaving this artist out)
/// - album: the playlist has songs from the same album
///
/// The song itself is always left out of the counts ("leave one out"), so a
/// playlist doesn't score higher just because it already holds this song.
enum Taste {
    struct Weights: Equatable {
        var artist = 1.0
        var related = 0.2
        var album = 0.3
    }

    static func scores(for track: TrackRef,
                       profiles: [String: PlaylistIndex.Profile],
                       weights: Weights = Weights()) -> [String: Double] {
        let songArtists = Set(track.artists)
        guard !songArtists.isEmpty || track.album != nil else { return [:] }

        // Counts for this song's own artists, with the song left out.
        func artistHits(_ id: String, _ p: PlaylistIndex.Profile) -> Int {
            let own = p.uris.contains(track.uri) ? 1 : 0
            return songArtists.reduce(0) { $0 + max(0, (p.artists[$1] ?? 0) - own) }
        }

        // Playlists that hold this artist (other than via this very song).
        let homes = profiles.filter { artistHits($0.key, $0.value) > 0 }

        var result: [String: Double] = [:]
        for (id, p) in profiles {
            let own = p.uris.contains(track.uri) ? 1 : 0
            let size = Double(max(0, p.size - own))
            guard size > 0 else { continue }

            let hits = Double(artistHits(id, p))
            let artist = hits > 0 ? 0.5 * (1 - exp(-hits / 3)) + 0.5 * min(hits / size * 10, 1) : 0

            var related = 0.0
            for (homeID, home) in homes where homeID != id {
                related = max(related, cosineExcluding(songArtists, home, p))
            }

            var album = 0.0
            if let albumID = track.album {
                let count = Double(max(0, (p.albums[albumID] ?? 0) - own))
                album = 1 - exp(-count / 2)
            }

            let score = weights.artist * artist + weights.related * related + weights.album * album
            if score > 0 { result[id] = score }
        }
        return result
    }

    /// Cosine similarity of two playlists' artist counts, ignoring `excluded`.
    private static func cosineExcluding(_ excluded: Set<String>,
                                        _ a: PlaylistIndex.Profile,
                                        _ b: PlaylistIndex.Profile) -> Double {
        var normA = a.artistNormSq, normB = b.artistNormSq
        for artist in excluded {
            let ca = Double(a.artists[artist] ?? 0), cb = Double(b.artists[artist] ?? 0)
            normA -= ca * ca
            normB -= cb * cb
        }
        guard normA > 0, normB > 0 else { return 0 }
        let (small, large) = a.artists.count <= b.artists.count ? (a.artists, b.artists) : (b.artists, a.artists)
        var dot = 0.0
        for (artist, count) in small where !excluded.contains(artist) {
            if let other = large[artist] { dot += Double(count * other) }
        }
        return dot / (normA.squareRoot() * normB.squareRoot())
    }
}
