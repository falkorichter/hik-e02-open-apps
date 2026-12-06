import Foundation
import IOKit
import IOUSBHost

enum UVCError: Error, CustomStringConvertible {
    case notFound
    case interfaceNotFound(Int)
    case io(String, Error)

    var description: String {
        switch self {
        case .notFound:
            return "HIKMICRO camera (2bdf:017f) not found. Is it in UVC mode and allowed to connect?"
        case .interfaceNotFound(let n):
            return "USB interface \(n) not found after capturing the device"
        case .io(let what, let err):
            return "\(what) failed: \(err.localizedDescription)"
        }
    }
}

/// Talks to the E02 directly via IOUSBHost.
///
/// Opening the device with `.deviceCapture` terminates Apple's UVCAssistant
/// (allowed for root without the com.apple.vm.device-access entitlement).
/// `close()` destroys the device object, which resets the device and lets
/// macOS re-attach its own driver.
final class UVCCamera {
    static let vendorID = 0x2bdf
    static let productID = 0x017f
    static let streamingInterface = 1
    static let bulkEndpoint = 0x81

    /// kIOMessageServiceIsTerminated (iokit_common_msg(0x010)); the C macro isn't imported.
    static let messageServiceIsTerminated: UInt32 = 0xE000_0010

    private let queue = DispatchQueue(label: "hikstream.usb")
    private var device: IOUSBHostDevice?
    private var interface: IOUSBHostInterface?
    private var pipe: IOUSBHostPipe?
    private var maxPayload = 16384
    private var running = false
    private(set) var removed = false

    func open() throws {
        let service = try Self.findService(className: "IOUSBHostDevice", parent: nil) { props in
            (props["idVendor"] as? Int) == Self.vendorID && (props["idProduct"] as? Int) == Self.productID
        }
        defer { IOObjectRelease(service) }

        do {
            device = try IOUSBHostDevice(__ioService: service, options: [.deviceCapture], queue: queue,
                                         interestHandler: { [weak self] _, type, _ in
                if type == Self.messageServiceIsTerminated { self?.removed = true }
            })
        } catch {
            throw UVCError.io("Capturing the USB device (needs root)", error)
        }

        // After capture the interface nubs normally still exist (without drivers).
        // If not, select the configuration again without driver matching.
        var ifService = try? Self.streamingInterfaceService(of: service)
        if ifService == nil {
            do {
                try device!.__configure(withValue: 1, matchInterfaces: false)
            } catch {
                throw UVCError.io("Setting USB configuration 1", error)
            }
            ifService = try Self.streamingInterfaceService(of: service)
        }
        defer { if let s = ifService { IOObjectRelease(s) } }

        do {
            interface = try IOUSBHostInterface(__ioService: ifService!, options: [], queue: queue, interestHandler: nil)
            pipe = try interface!.copyPipe(withAddress: Self.bulkEndpoint)
        } catch {
            throw UVCError.io("Opening the video streaming interface", error)
        }
    }

    /// UVC PROBE/COMMIT for MJPEG (format 1). The camera ignores the requested
    /// size and always sends 240x320, so the frame index hardly matters.
    func commitMJPEG() throws {
        guard let device else { return }
        var probe = [UInt8](repeating: 0, count: 34)
        probe[0] = 1      // bmHint: dwFrameInterval
        probe[2] = 1      // bFormatIndex: MJPEG
        probe[3] = 5      // bFrameIndex: 640x512
        withUnsafeBytes(of: UInt32(333_333).littleEndian) { probe.replaceSubrange(4..<8, with: $0) }  // 30 fps

        let iface = UInt16(Self.streamingInterface)
        func request(_ type: UInt8, _ req: UInt8, _ selector: UInt16, _ length: Int) -> IOUSBDeviceRequest {
            IOUSBDeviceRequest(bmRequestType: type, bRequest: req, wValue: selector << 8, wIndex: iface, wLength: UInt16(length))
        }
        var n = 0
        do {
            let set = NSMutableData(bytes: probe, length: 26)
            try device.__send(request(0x21, 0x01, 1, 26), data: set, bytesTransferred: &n, completionTimeout: 1)  // SET_CUR PROBE

            let cur = NSMutableData(length: 34)!
            try device.__send(request(0xA1, 0x81, 1, 34), data: cur, bytesTransferred: &n, completionTimeout: 1)  // GET_CUR PROBE
            cur.length = max(n, 26)
            probe = [UInt8](cur as Data)

            try device.__send(request(0x21, 0x01, 2, cur.length), data: cur, bytesTransferred: &n, completionTimeout: 1)  // SET_CUR COMMIT
        } catch {
            throw UVCError.io("UVC probe/commit", error)
        }
        if probe.count >= 26 {
            let payload = probe[22..<26].enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
            if payload >= 512 { maxPayload = payload }
        }
    }

    /// Blocking read loop. Reassembles UVC payloads into JPEG frames.
    func stream(onFrame: (Data) -> Void) {
        guard let pipe, let interface else { return }
        running = true
        // IOUSBHost-allocated buffer; its length is fixed (setting it throws), each read fills up to it.
        guard let buffer = (try? interface.ioData(withCapacity: maxPayload)) ?? NSMutableData(length: maxPayload) else { return }
        var frame = Data()
        var fid: UInt8?
        var errors = 0
        var frames = 0

        while running && !removed {
            var got = 0
            do {
                try pipe.__sendIORequest(with: buffer, bytesTransferred: &got, completionTimeout: 1)
                errors = 0
            } catch {
                let code = (error as NSError).code
                if code == Int(kIOReturnTimeout) { continue }
                try? pipe.clearStall()
                errors += 1
                FileHandle.standardError.write("bulk read error: \(error.localizedDescription)\n")
                if errors > 20 { break }
                continue
            }
            guard got >= 2 else { continue }
            let bytes = buffer.bytes.assumingMemoryBound(to: UInt8.self)
            let headerLength = Int(bytes[0])
            guard headerLength >= 2, headerLength <= got else { continue }
            let info = bytes[1]
            let f = info & 0x01, eof = info & 0x02 != 0, err = info & 0x40 != 0

            if let fid, fid != f, !frame.isEmpty {  // frame ID toggled without EOF
                Self.publish(frame, onFrame)
                frame.removeAll(keepingCapacity: true)
            }
            fid = f
            frame.append(bytes + headerLength, count: got - headerLength)
            if frame.count > 2 << 20 { frame.removeAll(keepingCapacity: true) }

            if eof {
                if !err { Self.publish(frame, onFrame) }
                frame.removeAll(keepingCapacity: true)
                fid = nil
                frames += 1
                if frames % 300 == 0 { FileHandle.standardError.write("\(frames) frames\n") }
            }
        }
        running = false
    }

    func stop() { running = false }

    /// Releases the device; macOS resets it and re-attaches UVCAssistant.
    func close() {
        try? pipe?.__abort(with: .synchronous)
        interface?.destroy()
        device?.destroy()
        pipe = nil
        interface = nil
        device = nil
    }

    private static func publish(_ frame: Data, _ onFrame: (Data) -> Void) {
        guard frame.count >= 4, frame[frame.startIndex] == 0xFF, frame[frame.startIndex + 1] == 0xD8 else { return }
        onFrame(frame)
    }

    // MARK: - IORegistry helpers

    private static func streamingInterfaceService(of device: io_service_t) throws -> io_service_t {
        try findService(className: "IOUSBHostInterface", parent: device) { props in
            (props["bInterfaceNumber"] as? Int) == streamingInterface
        }
    }

    /// Finds a service of `className`: among `parent`'s children if given,
    /// otherwise anywhere in the registry.
    private static func findService(className: String, parent: io_service_t?,
                                    where match: ([String: Any]) -> Bool) throws -> io_service_t {
        var iterator: io_iterator_t = 0
        let kr: kern_return_t
        if let parent {
            kr = IORegistryEntryGetChildIterator(parent, kIOServicePlane, &iterator)
        } else {
            kr = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iterator)
        }
        guard kr == KERN_SUCCESS else { throw UVCError.notFound }
        defer { IOObjectRelease(iterator) }

        while case let service = IOIteratorNext(iterator), service != 0 {
            var props: Unmanaged<CFMutableDictionary>?
            if IOObjectConformsTo(service, className) != 0,
               IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let dict = props?.takeRetainedValue() as? [String: Any], match(dict) {
                return service
            }
            IOObjectRelease(service)
        }
        throw parent == nil ? UVCError.notFound : UVCError.interfaceNotFound(streamingInterface)
    }
}
