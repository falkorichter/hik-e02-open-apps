// hikstream (Swift): read the HIKMICRO E02 UVC stream via IOUSBHost and
// serve it as MJPEG over HTTP on 127.0.0.1.
//
// Usage: sudo hikstream-swift [port]   then open http://localhost:8765/

import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(message + "\n")
    exit(1)
}

extension FileHandle {
    func write(_ string: String) { write(Data(string.utf8)) }
}

let port = CommandLine.arguments.count > 1 ? UInt16(CommandLine.arguments[1]) ?? 8765 : 8765

guard geteuid() == 0 else {
    fail("hikstream-swift must run as root to capture the camera from macOS: sudo \(CommandLine.arguments[0])")
}

let camera = UVCCamera()
do {
    try camera.open()
    try camera.commitMJPEG()
} catch {
    camera.close()
    fail("\(error)")
}

let frames = FrameStore()
let server: HTTPServer
do {
    server = try HTTPServer(port: port, frames: frames)
} catch {
    camera.close()
    fail("http: \(error)")
}
server.start { error in
    FileHandle.standardError.write("http listener failed: \(error)\n")
    camera.stop()
}
FileHandle.standardError.write("Serving on http://localhost:\(port)/  (stream: /stream.mjpg)\n")

// Ctrl+C / SIGTERM: stop the read loop; cleanup happens on the reader thread.
var signalSources: [DispatchSourceSignal] = []
for sig in [SIGINT, SIGTERM] {
    signal(sig, SIG_IGN)
    let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    src.setEventHandler { camera.stop() }
    src.resume()
    signalSources.append(src)
}
signal(SIGPIPE, SIG_IGN)

Thread.detachNewThread {
    camera.stream { frames.publish($0) }
    let unplugged = camera.removed
    camera.close()
    FileHandle.standardError.write(unplugged ? "camera unplugged\n" : "stopped, camera returned to macOS\n")
    exit(unplugged ? 1 : 0)
}

dispatchMain()
