import Foundation
import Network

/// A one-shot HTTP listener on 127.0.0.1 that catches Spotify's OAuth redirect.
/// Spotify only allows http redirects to an explicit loopback IP (not "localhost").
final class LoopbackServer: @unchecked Sendable { // state is confined to `queue`
    private let queue = DispatchQueue(label: "com.tunepie.loopback")
    private var listener: NWListener?
    private var continuation: CheckedContinuation<[String: String], Error>?

    /// Starts listening, calls `onReady` once the port is bound, and returns the
    /// query parameters of the first request to `/callback`.
    func waitForCallback(port: UInt16, timeout: TimeInterval = 300,
                         onReady: @escaping @Sendable () -> Void) async throws -> [String: String] {
        try await withCheckedThrowingContinuation { cont in
            queue.async {
                self.finish(.failure(SpotifyError.message("Sign-in was restarted.")))
                self.continuation = cont
                do {
                    let params = NWParameters.tcp
                    params.allowLocalEndpointReuse = true
                    params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1",
                                                             port: NWEndpoint.Port(rawValue: port)!)
                    let listener = try NWListener(using: params)
                    listener.stateUpdateHandler = { [weak self] state in
                        switch state {
                        case .ready:
                            DispatchQueue.main.async(execute: onReady)
                        case .failed(let error):
                            self?.finish(.failure(SpotifyError.message(
                                "Couldn't listen on port \(port) for the Spotify sign-in (\(error.localizedDescription)). Is another copy of Tunepie running?")))
                        default:
                            break
                        }
                    }
                    listener.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
                    listener.start(queue: self.queue)
                    self.listener = listener
                    self.queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                        self?.finish(.failure(SpotifyError.message("Sign-in timed out. Try again.")))
                    }
                } catch {
                    self.finish(.failure(error))
                }
            }
        }
    }

    func cancel() {
        queue.async { self.finish(.failure(CancellationError())) }
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, _, _ in
            guard let self else { return }
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let firstLine = request.components(separatedBy: "\r\n").first ?? ""
            let parts = firstLine.split(separator: " ")
            guard parts.count >= 2,
                  let comps = URLComponents(string: String(parts[1])),
                  comps.path == "/callback" else {
                self.respond(conn, status: "404 Not Found", body: "Not found")
                return
            }
            var query: [String: String] = [:]
            comps.queryItems?.forEach { query[$0.name] = $0.value ?? "" }
            self.respond(conn, status: "200 OK", body: Self.page(success: query["code"] != nil))
            self.finish(.success(query))
        }
    }

    private func respond(_ conn: NWConnection, status: String, body: String) {
        let bodyData = Data(body.utf8)
        let header = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n"
        conn.send(content: Data(header.utf8) + bodyData, completion: .contentProcessed { _ in conn.cancel() })
    }

    /// Must run on `queue`.
    private func finish(_ result: Result<[String: String], Error>) {
        guard let cont = continuation else { return }
        continuation = nil
        listener?.cancel()
        listener = nil
        cont.resume(with: result)
    }

    private static func page(success: Bool) -> String {
        let title = success ? "Tunepie is connected" : "Sign-in didn't finish"
        let line = success ? "You can close this tab and press your Tunepie shortcut."
                           : "Go back to Tunepie and try again."
        return """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><title>\(title)</title>
        <style>body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;
        background:#FBF1DC;color:#15151A;font:16px -apple-system,system-ui,sans-serif}
        main{text-align:center;padding:40px}h1{font-size:32px;margin:0 0 8px}p{margin:0;color:#4A4A52}</style>
        </head><body><main><h1>\(title)</h1><p>\(line)</p></main></body></html>
        """
    }
}
