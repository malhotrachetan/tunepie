import Foundation

/// Keeps the Spotify refresh token (and which Client ID issued it) in a
/// private file under Application Support.
///
/// TODO before public release: move this to the Keychain. While the app is
/// ad-hoc signed, every rebuild changes its signature and the Keychain would
/// ask for access again after each build.
final class TokenStore {
    struct Credentials: Codable, Equatable {
        var refreshToken: String
        var clientID: String
        /// Space-separated scopes Spotify granted. nil for sign-ins made before v0.2.
        var scope: String?
    }

    private let url: URL

    init(directory: URL = AppPaths.support) {
        url = directory.appendingPathComponent("auth.json")
    }

    var credentials: Credentials? {
        get {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(Credentials.self, from: data)
        }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                try? data.write(to: url, options: [.atomic])
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            } else {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}

enum AppPaths {
    static let support: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Tunepie", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return dir
    }()
}

/// Values baked into Info.plist at build time (see project.yml).
enum AppConfig {
    private static func string(_ key: String) -> String {
        let value = (Bundle.main.object(forInfoDictionaryKey: key) as? String) ?? ""
        return value.hasPrefix("$(") ? "" : value.trimmingCharacters(in: .whitespaces)
    }

    static var builtInClientID: String { string("TPSpotifyClientID") }
    static var redirectURI: String {
        let value = string("TPSpotifyRedirectURI")
        return value.isEmpty ? "tunepie-auth://callback" : value
    }
    static var earlyAccessURL: URL { URL(string: string("TPEarlyAccessURL")) ?? URL(string: "https://tunepie.com")! }
    static var version: String { string("CFBundleShortVersionString") }
}
