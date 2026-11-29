import Foundation

/// Minimal SockJS websocket-transport client for the panel's /api/ws
/// broadcast channel. The server pushes script-run output as JSON
/// messages {"type":"manuallyRunScript","message":"<chunk>"} to every
/// authenticated client; there is no end-of-run message.
///
/// SockJS frames: "o" open, "a[...]" message array, "h" heartbeat,
/// "c[code,\"reason\"]" close. Callbacks fire on a background queue.
final class SockJSClient {
    private var task: URLSessionWebSocketTask?
    var onMessage: ((String) -> Void)?
    var onClose: ((String?) -> Void)?

    func connect(url: URL, session: URLSession) {
        var req = URLRequest(url: url)
        // Same UA as API requests: the panel derives the token platform
        // from the User-Agent and rejects mismatches.
        req.setValue("AzureQL-iOS/1.0", forHTTPHeaderField: "User-Agent")
        let t = session.webSocketTask(with: req)
        task = t
        t.resume()
        receiveLoop()
    }

    func disconnect() {
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
    }

    private func receiveLoop() {
        task?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                self.onClose?(error.localizedDescription)
            case .success(let message):
                switch message {
                case .string(let s):
                    self.handle(frame: s)
                case .data(let d):
                    if let s = String(data: d, encoding: .utf8) { self.handle(frame: s) }
                @unknown default:
                    break
                }
                self.receiveLoop()
            }
        }
    }

    private func handle(frame: String) {
        guard let first = frame.first else { return }
        switch first {
        case "a":
            let json = String(frame.dropFirst())
            if let data = json.data(using: .utf8),
               let arr = try? JSONSerialization.jsonObject(with: data) as? [String] {
                for m in arr { onMessage?(m) }
            }
        case "c":
            onClose?(frame)
        default:
            break // "o" open, "h" heartbeat
        }
    }
}
