import Foundation

/// Local log of what was added where. Drives the "frecency" ranking:
/// each past add counts 1.0, halving every week.
@MainActor
final class History {
    struct Event: Codable {
        let playlistID: String
        let trackURI: String
        let date: Date
    }

    private(set) var events: [Event] = []
    private let url = AppPaths.support.appendingPathComponent("history.json")
    private let halfLifeDays = 7.0
    private let maxEvents = 5000

    init() {
        if let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder().decode([Event].self, from: data) {
            events = saved
        }
    }

    func record(trackURI: String, playlistID: String) {
        events.append(Event(playlistID: playlistID, trackURI: trackURI, date: Date()))
        if events.count > maxEvents { events.removeFirst(events.count - maxEvents) }
        if let data = try? JSONEncoder().encode(events) {
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Frecency score per playlist ID.
    func scores(now: Date = Date()) -> [String: Double] {
        var result: [String: Double] = [:]
        for event in events {
            let ageDays = max(0, now.timeIntervalSince(event.date)) / 86_400
            result[event.playlistID, default: 0] += pow(0.5, ageDays / halfLifeDays)
        }
        return result
    }

    /// Playlists this track has already been added to through Tunepie.
    func playlists(containing trackURI: String) -> Set<String> {
        Set(events.lazy.filter { $0.trackURI == trackURI }.map(\.playlistID))
    }
}
