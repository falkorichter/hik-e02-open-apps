import Foundation
import Network

/// Latest JPEG frame plus subscribers (one per open /stream.mjpg connection).
final class FrameStore: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: Data?
    private var subscribers: [UUID: (Data) -> Void] = [:]

    var current: Data? {
        lock.lock(); defer { lock.unlock() }
        return latest
    }

    func publish(_ frame: Data) {
        lock.lock()
        latest = frame
        let subs = Array(subscribers.values)
        lock.unlock()
        subs.forEach { $0(frame) }
    }

    func subscribe(_ handler: @escaping (Data) -> Void) -> UUID {
        let id = UUID()
        lock.lock(); subscribers[id] = handler; lock.unlock()
        return id
    }

    func unsubscribe(_ id: UUID) {
        lock.lock(); subscribers[id] = nil; lock.unlock()
    }
}

/// Tiny HTTP/1.0 server on 127.0.0.1: "/", "/stream.mjpg", "/snapshot.jpg".
final class HTTPServer {
    private let listener: NWListener
    private let frames: FrameStore
    private let queue = DispatchQueue(label: "hikstream.http")

    init(port: UInt16, frames: FrameStore) throws {
        self.frames = frames
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        params.allowLocalEndpointReuse = true
        listener = try NWListener(using: params)
    }

    func start(onFailure: @escaping (Error) -> Void) {
        listener.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
        listener.stateUpdateHandler = { state in
            if case .failed(let error) = state { onFailure(error) }
        }
        listener.start(queue: queue)
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            guard let self, let data, let request = String(data: data, encoding: .utf8) else {
                conn.cancel()
                return
            }
            let target = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            let path = target.split(separator: "?").first.map(String.init) ?? "/"
            switch path {
            case "/stream.mjpg": self.stream(conn)
            case "/snapshot.jpg": self.snapshot(conn)
            case "/": self.reply(conn, status: "200 OK", type: "text/html; charset=utf-8", body: Data(indexHTML.utf8))
            default: self.reply(conn, status: "404 Not Found", type: "text/plain", body: Data())
            }
        }
    }

    private func reply(_ conn: NWConnection, status: String, type: String, body: Data) {
        var out = Data(("HTTP/1.0 \(status)\r\nContent-Type: \(type)\r\nAccess-Control-Allow-Origin: *\r\n" +
                        "Content-Length: \(body.count)\r\n\r\n").utf8)
        out.append(body)
        conn.send(content: out, completion: .contentProcessed { _ in conn.cancel() })
    }

    private func snapshot(_ conn: NWConnection) {
        if let frame = frames.current {
            reply(conn, status: "200 OK", type: "image/jpeg", body: frame)
        } else {
            reply(conn, status: "503 Service Unavailable", type: "image/jpeg", body: Data())
        }
    }

    private func stream(_ conn: NWConnection) {
        let header = "HTTP/1.0 200 OK\r\nCache-Control: no-cache\r\nPragma: no-cache\r\n" +
            "Access-Control-Allow-Origin: *\r\nContent-Type: multipart/x-mixed-replace; boundary=frame\r\n\r\n"
        conn.send(content: Data(header.utf8), completion: .idempotent)

        // Slow clients skip frames instead of queueing them up.
        var busy = false
        var id: UUID?
        id = frames.subscribe { [queue] frame in
            queue.async {
                guard !busy else { return }
                busy = true
                var part = Data("--frame\r\nContent-Type: image/jpeg\r\nContent-Length: \(frame.count)\r\n\r\n".utf8)
                part.append(frame)
                part.append(Data("\r\n".utf8))
                conn.send(content: part, completion: .contentProcessed { error in
                    busy = false
                    if error != nil { conn.cancel() }
                })
            }
        }
        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                if let id { self?.frames.unsubscribe(id) }
            default:
                break
            }
        }
    }
}
