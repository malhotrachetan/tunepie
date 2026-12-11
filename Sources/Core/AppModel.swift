import AppKit
import Foundation
import ServiceManagement
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    enum NowPlayingState: Equatable {
        case loading
        case playing(NowPlaying)
        case nothing
        case error(String)
    }

    enum Onboarding: Equatable {
        case welcome
        case signingIn
        case blocked
        case done
    }

    /// Tunepie's own Spotify app, baked in at build time.
    let builtInClientID = AppConfig.builtInClientID
    var hasBuiltInApp: Bool { !builtInClientID.isEmpty }

    /// Advanced: sign in through the user's own Spotify developer app.
    @Published var useOwnKey: Bool {
        didSet { UserDefaults.standard.set(useOwnKey, forKey: "useOwnKey") }
    }
    @Published var ownClientID: String {
        didSet { UserDefaults.standard.set(ownClientID, forKey: "ownClientID") }
    }
    @Published var onboarding: Onboarding = .welcome
    @Published var onboardingComplete: Bool {
        didSet { UserDefaults.standard.set(onboardingComplete, forKey: "onboardingComplete") }
    }
    @Published private(set) var isConnected = false
    @Published private(set) var userName: String?
    @Published private(set) var playlists: [PlaylistInfo] = []
    @Published private(set) var nowPlaying: NowPlayingState = .loading
    @Published private(set) var isConnecting = false
    @Published var settingsError: String?
    @Published var hotKeyPreset: HotKeyPreset {
        didSet {
            UserDefaults.standard.set(hotKeyPreset.rawValue, forKey: "hotKey")
            applyHotKey()
        }
    }
    @Published private(set) var hotKeyFailed = false
    @Published var launchAtLogin: Bool {
        didSet { setLaunchAtLogin(launchAtLogin) }
    }

    /// Playlist IDs (and `PlaylistInfo.likedID`) that already hold the current song.
    @Published private(set) var savedIn: Set<String> = []
    /// Playlists still being read for the first time, while the index builds.
    @Published private(set) var indexRemaining = 0
    /// Genre labels for the song playing now, from its artists.
    @Published private(set) var genres: [String] = []

    /// How well the current song fits each playlist (see `Taste`).
    @Published private(set) var tasteScores: [String: Double] = [:]
    /// How much taste counts against past picks when ranking. Tuned with `--eval-taste`.
    static let tasteWeight = 16.0
    /// A taste score this high earns the "Suggested" tag.
    static let suggestThreshold = 0.6

    let history = History()
    private let index = PlaylistIndex()
    private var indexing = false
    private let auth: SpotifyAuth
    private let api: SpotifyAPI
    private let hotKey = HotKey()
    private var playlistsLoadedAt = Date.distantPast
    private let playlistCacheURL = AppPaths.support.appendingPathComponent("playlists.json")

    init() {
        let defaults = UserDefaults.standard
        ownClientID = defaults.string(forKey: "ownClientID") ?? ""
        useOwnKey = defaults.bool(forKey: "useOwnKey")
        onboardingComplete = defaults.bool(forKey: "onboardingComplete")
        hotKeyPreset = HotKeyPreset(rawValue: UserDefaults.standard.string(forKey: "hotKey") ?? "") ?? .optionSpace
        launchAtLogin = SMAppService.mainApp.status == .enabled
        auth = SpotifyAuth(store: TokenStore())
        api = SpotifyAPI(auth: auth)
        isConnected = auth.isConnected
        userName = UserDefaults.standard.string(forKey: "userName")
        if let data = try? Data(contentsOf: playlistCacheURL),
           let cached = try? JSONDecoder().decode([PlaylistInfo].self, from: data) {
            playlists = cached
        }
        if isDemo { loadDemo() }
        if !isConnected { onboarding = .welcome; onboardingComplete = false }
        applyOnboardingPreview()
    }

    /// `--onboarding welcome|blocked|done` shows that screen without Spotify (for design checks).
    private func applyOnboardingPreview() {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--onboarding"), args.indices.contains(i + 1) else { return }
        onboardingComplete = false
        switch args[i + 1] {
        case "blocked": onboarding = .blocked
        case "done": onboarding = .done; userName = "Chetan"
        case "signingIn": onboarding = .signingIn
        default: onboarding = .welcome
        }
    }

    /// The window shows onboarding until the user finishes it.
    var showsOnboarding: Bool { !onboardingComplete || !isConnected }

    var activeClientID: String { useOwnKey || !hasBuiltInApp ? ownClientID : builtInClientID }

    /// `--demo` fills the picker with sample data and never calls Spotify.
    /// Handy for testing the panel and for website screenshots.
    let isDemo = ProcessInfo.processInfo.arguments.contains("--demo")

    private func loadDemo() {
        isConnected = true
        onboardingComplete = true
        userName = "Demo"
        playlists = ["Late Night Focus", "Deep Work", "Sunday Slow", "Gym Bangers", "Indie Finds 2026",
                     "Rainy Window", "Road Trip", "Chill Hindi", "Lo-fi Loops", "Dinner Party"]
            .enumerated().map { PlaylistInfo(id: "demo\($0.offset)", name: $0.element, imageURL: nil, total: 20 + $0.offset * 7) }
        nowPlaying = .playing(NowPlaying(uri: "spotify:track:demo", title: "Magpie Morning",
                                         subtitle: "The Tuckaways", artURL: nil, isPlaying: true))
        savedIn = ["demo1", "demo4", PlaylistInfo.likedID]
        tasteScores = ["demo5": 1.3, "demo0": 0.4]
        genres = ["indie pop", "dream pop", "bedroom pop"]
    }

    /// The sign-in predates the Liked Songs permission.
    var needsReauth: Bool { isConnected && !isDemo && !auth.hasAllScopes }

    /// Liked Songs first, then the user's editable playlists.
    var allPlaylists: [PlaylistInfo] { [PlaylistInfo.liked] + playlists }

    // MARK: Hotkey

    func applyHotKey() {
        hotKeyFailed = !hotKey.register(hotKeyPreset)
    }

    // MARK: Connection

    func setPresentationWindow(_ window: NSWindow?) { auth.presentationWindow = window }

    /// Signs in with Tunepie's own Spotify app, or the user's key if they chose one.
    func connect() async {
        settingsError = nil
        isConnecting = true
        let previous = onboarding
        if !onboardingComplete { onboarding = .signingIn }
        defer { isConnecting = false }
        do {
            try await auth.login(clientID: activeClientID, redirectURI: AppConfig.redirectURI)
            let me = try await api.me()
            UserDefaults.standard.set(me.id, forKey: "userID")
            UserDefaults.standard.set(me.display_name ?? me.id, forKey: "userName")
            userName = me.display_name ?? me.id
            isConnected = true
            if !onboardingComplete { onboarding = .done }
            await refreshPlaylists(force: true)
        } catch is CancellationError {
            if !onboardingComplete { onboarding = previous == .signingIn ? .welcome : previous }
        } catch SpotifyError.notRegistered {
            auth.logout()
            isConnected = false
            onboardingComplete = false
            onboarding = .blocked
        } catch {
            settingsError = error.localizedDescription
            isConnected = auth.isConnected
            if !onboardingComplete { onboarding = previous == .signingIn ? .welcome : previous }
        }
    }

    func cancelConnect() {
        auth.cancelLogin()
    }

    func finishOnboarding() {
        onboardingComplete = true
    }

    func disconnect() {
        auth.logout()
        isConnected = false
        onboardingComplete = false
        onboarding = .welcome
        userName = nil
        playlists = []
        savedIn = []
        index.clear()
        try? FileManager.default.removeItem(at: playlistCacheURL)
        UserDefaults.standard.removeObject(forKey: "userID")
        UserDefaults.standard.removeObject(forKey: "userName")
    }

    // MARK: Data

    func refreshPlaylists(force: Bool = false) async {
        guard !isDemo, isConnected, force || Date().timeIntervalSince(playlistsLoadedAt) > 60 else { return }
        do {
            var userID = UserDefaults.standard.string(forKey: "userID")
            if userID == nil {
                let me = try await api.me()
                userID = me.id
                UserDefaults.standard.set(me.id, forKey: "userID")
            }
            let fresh = try await api.editablePlaylists(userID: userID!)
            playlists = fresh
            playlistsLoadedAt = Date()
            if let data = try? JSONEncoder().encode(fresh) { try? data.write(to: playlistCacheURL) }
            Task { await syncIndex() }
        } catch {
            handleAuthLoss()
        }
    }

    /// Reads any playlist whose contents changed since last time, a few at once.
    func syncIndex() async {
        guard !isDemo, isConnected, !indexing else { return }
        indexing = true
        defer { indexing = false; indexRemaining = 0; index.save() }
        index.prune(keeping: playlists)
        let scores = history.scores()
        // Most-used and smallest first, so useful answers arrive early.
        var queue = index.stale(playlists).sorted {
            let a = scores[$0.id] ?? 0, b = scores[$1.id] ?? 0
            return a != b ? a > b : ($0.total ?? 0) < ($1.total ?? 0)
        }
        indexRemaining = queue.count
        await withTaskGroup(of: (PlaylistInfo, [TrackRef]?).self) { group in
            func launch() {
                // Stop reading if Spotify asked us to back off.
                guard !queue.isEmpty, SpotifyAPI.blockedUntil == nil else { return }
                let playlist = queue.removeFirst()
                group.addTask { @MainActor in
                    (playlist, try? await self.api.tracks(inPlaylist: playlist.id))
                }
            }
            for _ in 0..<2 { launch() }
            var finished = 0
            for await (playlist, tracks) in group {
                if let tracks {
                    index.store(tracks, for: playlist)
                    if case .playing(let track) = nowPlaying, tracks.contains(where: { $0.uri == track.uri }) {
                        savedIn.insert(playlist.id)
                    }
                }
                indexRemaining -= 1
                finished += 1
                if finished % 5 == 0 { index.save() }
                launch()
            }
        }
        if case .playing(let track) = nowPlaying { updateTaste(for: track) }
        if ProcessInfo.processInfo.arguments.contains("--eval-taste") { runTasteEvaluation() }
        if ProcessInfo.processInfo.arguments.contains("--probe-genres") { await probeGenres() }
        if ProcessInfo.processInfo.arguments.contains("--probe-api") {
            _ = try? await api.me()
            _ = try? await api.currentlyPlaying()
            APILog.write("probe done")
            NSApp.terminate(nil)
        }
    }

    /// Genre chips for the header, from MusicBrainz (cached per artist).
    private func updateGenres(for track: NowPlaying) async {
        let found = await MusicBrainz.shared.genres(for: track)
        guard case .playing(let current) = nowPlaying, current.uri == track.uri else { return }
        genres = found
    }

    /// `--probe-genres`: genres for the song playing now, written to
    /// genre-probe.txt in Application Support, then quits.
    private func probeGenres() async {
        await refreshNowPlaying()
        var text = "Nothing playing"
        if case .playing(let track) = nowPlaying {
            let found = await MusicBrainz.shared.genres(for: track)
            text = "\(track.title) — \(track.subtitle)\nISRC: \(track.isrc ?? "none")\nGenres: \(found.joined(separator: ", "))"
        }
        try? text.write(to: AppPaths.support.appendingPathComponent("genre-probe.txt"), atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }

    private func updateTaste(for track: NowPlaying) {
        tasteScores = Taste.scores(for: track.ref, profiles: index.profiles)
    }

    /// The playlist to tag "Suggested", if taste is confident enough.
    func suggestion(among rows: [PlaylistInfo]) -> String? {
        guard let first = rows.first, let score = tasteScores[first.id],
              score >= Self.suggestThreshold else { return nil }
        return first.id
    }

    private func updateSavedIn(for track: NowPlaying) async {
        updateTaste(for: track)
        Task { await updateGenres(for: track) }
        var saved = index.playlists(containing: track.uri)
        if savedIn.contains(PlaylistInfo.likedID) { saved.insert(PlaylistInfo.likedID) }
        savedIn = saved
        guard auth.hasAllScopes, track.uri.hasPrefix("spotify:track:") || track.uri.hasPrefix("spotify:episode:"),
              let liked = try? await api.isLiked(uri: track.uri) else { return }
        guard case .playing(let current) = nowPlaying, current.uri == track.uri else { return }
        if liked { savedIn.insert(PlaylistInfo.likedID) } else { savedIn.remove(PlaylistInfo.likedID) }
    }

    func refreshNowPlaying() async {
        guard !isDemo else { return }
        guard isConnected else { nowPlaying = .error(SpotifyError.notConnected.localizedDescription); return }
        if case .playing = nowPlaying {} else { nowPlaying = .loading }
        do {
            if let track = try await api.currentlyPlaying() {
                if case .playing(let old) = nowPlaying, old.uri != track.uri { savedIn = []; genres = [] }
                nowPlaying = .playing(track)
                await updateSavedIn(for: track)
            } else {
                nowPlaying = .nothing
            }
        } catch {
            nowPlaying = .error(error.localizedDescription)
            handleAuthLoss()
        }
    }

    func add(_ track: NowPlaying, to playlist: PlaylistInfo) async throws {
        if isDemo {
            try await Task.sleep(for: .milliseconds(250))
        } else if playlist.isLiked {
            guard auth.hasAllScopes else { throw SpotifyError.missingPermission }
            try await api.like(uri: track.uri)
        } else {
            let snapshot = try await api.add(uri: track.uri, toPlaylist: playlist.id)
            index.recordAdd(track.ref, to: playlist.id, newSnapshot: snapshot)
            index.save()
            if let i = playlists.firstIndex(where: { $0.id == playlist.id }) {
                playlists[i].total = (playlists[i].total ?? 0) + 1
                playlists[i].snapshotID = snapshot ?? playlists[i].snapshotID
            }
        }
        savedIn.insert(playlist.id)
        history.record(trackURI: track.uri, playlistID: playlist.id)
        objectWillChange.send()
    }

    func remove(_ track: NowPlaying, from playlist: PlaylistInfo) async throws {
        if isDemo {
            try await Task.sleep(for: .milliseconds(250))
        } else if playlist.isLiked {
            guard auth.hasAllScopes else { throw SpotifyError.missingPermission }
            try await api.unlike(uri: track.uri)
        } else {
            let snapshot = try await api.remove(uri: track.uri, fromPlaylist: playlist.id)
            index.recordRemove(track.uri, from: playlist.id, newSnapshot: snapshot)
            index.save()
            if let i = playlists.firstIndex(where: { $0.id == playlist.id }) {
                playlists[i].total = max(0, (playlists[i].total ?? 1) - 1)
                playlists[i].snapshotID = snapshot ?? playlists[i].snapshotID
            }
        }
        savedIn.remove(playlist.id)
    }

    /// Playlists in the order the picker should show them.
    func ranked(matching query: String) -> [PlaylistInfo] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let scores = history.scores()
        var list = Array(allPlaylists.enumerated())
        if !q.isEmpty {
            let tokens = q.split(separator: " ").map(String.init)
            list = list.filter { item in
                let name = item.element.name.lowercased()
                return tokens.allSatisfy { name.contains($0) }
            }
        }
        func score(_ p: PlaylistInfo) -> Double {
            var s = log1p(scores[p.id] ?? 0) + Self.tasteWeight * (tasteScores[p.id] ?? 0)
            guard !q.isEmpty else { return s }
            let name = p.name.lowercased()
            if name == q { s += 1000 }
            if name.hasPrefix(q) { s += 100 }
            else if name.split(separator: " ").contains(where: { $0.hasPrefix(q) }) { s += 50 }
            return s
        }
        return list.sorted { a, b in
            let sa = score(a.element), sb = score(b.element)
            return sa != sb ? sa > sb : a.offset < b.offset
        }.map(\.element)
    }

    // MARK: Offline evaluation

    /// `--eval-taste`: hides each sampled song from its playlists and checks
    /// whether the ranking would have put one of them first. Writes
    /// taste-eval.txt in Application Support, then quits.
    private func runTasteEvaluation() {
        var rng = SeededRandom(seed: 42)
        let sample = index.allTracks().filter { !$0.artists.isEmpty }
            .shuffled(using: &rng).prefix(400)
        let frecency = history.scores()
        let order = Dictionary(uniqueKeysWithValues: playlists.enumerated().map { ($0.element.id, $0.offset) })
        let variants: [(String, Taste.Weights)] = [
            ("artist + related + album", Taste.Weights()),
            ("artist only", Taste.Weights(artist: 1, related: 0, album: 0)),
            ("artist + related", Taste.Weights(artist: 1, related: 0.6, album: 0)),
            ("artist + light related + album", Taste.Weights(artist: 1, related: 0.2, album: 0.3)),
        ]
        var lines = ["Tunepie taste evaluation, \(sample.count) songs from \(playlists.count) playlists",
                     "hit@1 = top pick was a playlist that has the song; hit@3 = in the top 3", ""]
        for (name, weights) in variants {
            let tastes = sample.map { Taste.scores(for: $0, profiles: index.profiles, weights: weights) }
            for w in [0.0, 8, 16, 1000] where name == variants[0].0 || w != 0 {
                var hit1 = 0, hit3 = 0
                for (track, taste) in zip(sample, tastes) {
                    let truth = index.playlists(containing: track.uri)
                    let ranked = playlists.map(\.id).sorted { a, b in
                        let sa = log1p(frecency[a] ?? 0) + w * (taste[a] ?? 0)
                        let sb = log1p(frecency[b] ?? 0) + w * (taste[b] ?? 0)
                        return sa != sb ? sa > sb : (order[a] ?? 0) < (order[b] ?? 0)
                    }
                    if let top = ranked.first, truth.contains(top) { hit1 += 1 }
                    if ranked.prefix(3).contains(where: truth.contains) { hit3 += 1 }
                }
                let n = Double(max(sample.count, 1))
                let label = w == 0 ? "today's ranking (no taste)" : "\(name), weight \(w)"
                lines.append(String(format: "%-44@ hit@1 %5.1f%%   hit@3 %5.1f%%",
                                    label as NSString, Double(hit1) / n * 100, Double(hit3) / n * 100))
            }
        }
        let text = lines.joined(separator: "\n")
        try? text.write(to: AppPaths.support.appendingPathComponent("taste-eval.txt"), atomically: true, encoding: .utf8)
        print(text)
        NSApp.terminate(nil)
    }

    private func handleAuthLoss() {
        if !auth.isConnected && isConnected {
            isConnected = false
            userName = nil
        }
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            settingsError = "Couldn't change Open at Login: \(error.localizedDescription)"
        }
    }
}

/// Small deterministic RNG so evaluation samples are repeatable.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
