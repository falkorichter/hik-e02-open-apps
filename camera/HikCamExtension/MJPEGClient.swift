import Foundation
import ImageIO
import Network

/// Minimal client for hikstream's multipart MJPEG stream (`/stream.mjpg`).
/// Reconnects forever while running; decodes each JPEG part to a CGImage.
final class MJPEGClient {
    private let host: NWEndpoint.Host
    private let port: NWEndpoint.Port
    private let queue = DispatchQueue(label: "hikcam.mjpeg")
    private var connection: NWConnection?
    private var buffer = Data()
    private var running = false
    private let onFrame: (CGImage) -> Void

    private static let headerEnd = Data("\r\n\r\n".utf8)

    init(host: String = "127.0.0.1", port: UInt16 = 8765, onFrame: @escaping (CGImage) -> Void) {
        self.host = NWEndpoint.Host(host)
        self.port = NWEndpoint.Port(rawValue: port)!
        self.onFrame = onFrame
    }

    func start() {
        queue.async {
            guard !self.running else { return }
            self.running = true
            self.connect()
        }
    }

    func stop() {
        queue.async {
            self.running = false
            self.connection?.cancel()
            self.connection = nil
        }
    }

    private func connect() {
        guard running else { return }
        buffer.removeAll(keepingCapacity: true)
        let conn = NWConnection(host: host, port: port, using: .tcp)
        connection = conn
        conn.stateUpdateHandler = { [weak self, weak conn] state in
            guard let self, let conn else { return }
            switch state {
            case .ready:
                let req = "GET /stream.mjpg HTTP/1.0\r\nHost: localhost\r\n\r\n"
                conn.send(content: Data(req.utf8), completion: .contentProcessed { _ in })
                self.receive(on: conn)
            case .failed, .waiting:
                self.retry(conn)
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    private func retry(_ conn: NWConnection) {
        guard conn === connection else { return }
        conn.cancel()
        connection = nil
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in self?.connect() }
    }

    private func receive(on conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, conn === self.connection else { return }
            if let data, !data.isEmpty {
                self.buffer.append(data)
                self.parse()
            }
            if isComplete || error != nil {
                self.retry(conn)
            } else {
                self.receive(on: conn)
            }
        }
    }

    /// Every header block (the HTTP response header and each part header) ends with
    /// CRLFCRLF. Blocks carrying a Content-Length are followed by that many JPEG bytes.
    private func parse() {
        while true {
            guard let end = buffer.range(of: Self.headerEnd) else {
                if buffer.count > 64 * 1024 { buffer.removeAll() }  // garbage guard
                return
            }
            let header = String(decoding: buffer[buffer.startIndex..<end.lowerBound], as: UTF8.self)
            guard let length = Self.contentLength(in: header) else {
                buffer.removeSubrange(buffer.startIndex..<end.upperBound)
                continue
            }
            let bodyStart = end.upperBound
            guard buffer.distance(from: bodyStart, to: buffer.endIndex) >= length else { return }
            let bodyEnd = buffer.index(bodyStart, offsetBy: length)
            let jpeg = buffer.subdata(in: bodyStart..<bodyEnd)
            buffer.removeSubrange(buffer.startIndex..<bodyEnd)
            if let src = CGImageSourceCreateWithData(jpeg as CFData, nil),
               let img = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                onFrame(img)
            }
        }
    }

    private static func contentLength(in header: String) -> Int? {
        for line in header.split(separator: "\r\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                return Int(parts[1].trimmingCharacters(in: .whitespaces))
            }
        }
        return nil
    }
}
