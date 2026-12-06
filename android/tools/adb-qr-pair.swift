#!/usr/bin/env swift
// Pair an Android 11+ phone for wireless adb by QR code, without Android Studio.
//
// Phone: Developer options → Wireless debugging → "Pair device with QR code", scan.
// The QR holds WIFI:T:ADB;S:<name>;P:<password>;; — the phone then advertises
// _adb-tls-pairing._tcp under <name>, and we run `adb pair <ip:port> <password>`.
//
// Usage: android/tools/adb-qr-pair.swift   (or: swift android/tools/adb-qr-pair.swift)

import AppKit
import CoreImage
import Foundation

let adb = ProcessInfo.processInfo.environment["ADB"]
    ?? (NSHomeDirectory() + "/Library/Android/sdk/platform-tools/adb")

@discardableResult
func run(_ args: [String]) -> (status: Int32, output: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: adb)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    try? p.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
}

func random(_ n: Int) -> String {
    let chars = Array("abcdefghijkmnpqrstuvwxyz23456789")
    return String((0..<n).map { _ in chars.randomElement()! })
}

guard FileManager.default.isExecutableFile(atPath: adb) else {
    print("adb not found at \(adb) (set ADB=/path/to/adb)")
    exit(1)
}

let name = "hik-" + random(6)
let password = random(10)
let payload = "WIFI:T:ADB;S:\(name);P:\(password);;"

// QR code via Core Image.
let filter = CIFilter(name: "CIQRCodeGenerator")!
filter.setValue(Data(payload.utf8), forKey: "inputMessage")
filter.setValue("M", forKey: "inputCorrectionLevel")
let qr = filter.outputImage!
let ctx = CIContext()
let cg = ctx.createCGImage(qr, from: qr.extent)!
let size = cg.width

// Read modules back (1 px per module).
let rep = NSBitmapImageRep(cgImage: cg)
func dark(_ x: Int, _ y: Int) -> Bool {
    guard x >= 0, y >= 0, x < size, y < size else { return false }
    return (rep.colorAt(x: x, y: y)?.brightnessComponent ?? 1) < 0.5
}

// Terminal rendering with half blocks (2 rows per line), 2-module quiet zone.
var lines: [String] = []
for y in stride(from: -2, to: size + 2, by: 2) {
    var line = ""
    for x in -2..<(size + 2) {
        switch (dark(x, y), dark(x, y + 1)) {
        case (false, false): line += "█"
        case (true, false): line += "▄"
        case (false, true): line += "▀"
        case (true, true): line += " "
        }
    }
    lines.append(line)
}
print(lines.joined(separator: "\n"))

// Also a large PNG, opened in Preview (easier to scan).
let scaled = qr.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
let png = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("adb-pair-qr.png")
if let big = ctx.createCGImage(scaled, from: scaled.extent),
   let data = NSBitmapImageRep(cgImage: big).representation(using: .png, properties: [:]) {
    try? data.write(to: png)
    NSWorkspace.shared.open(png)
}

print("\nPhone: Developer options → Wireless debugging → Pair device with QR code → scan.")
print("Waiting for the phone (service \(name))…")

run(["start-server"])
let deadline = Date().addingTimeInterval(120)
var pairedAddress: String?
while Date() < deadline {
    let services = run(["mdns", "services"]).output
    if let line = services.split(separator: "\n").first(where: { $0.contains(name) && $0.contains("_adb-tls-pairing") }),
       let address = line.split(whereSeparator: { $0 == "\t" || $0 == " " }).last {
        print("Found phone at \(address), pairing…")
        let result = run(["pair", String(address), password])
        print(result.output.trimmingCharacters(in: .whitespacesAndNewlines))
        if result.status == 0 { pairedAddress = String(address) }
        break
    }
    Thread.sleep(forTimeInterval: 1)
}

try? FileManager.default.removeItem(at: png)
guard pairedAddress != nil else {
    print("Pairing failed or timed out. Same Wi-Fi? Try again.")
    exit(1)
}

// After pairing the phone advertises _adb-tls-connect._tcp; adb auto-connects to it.
print("Paired. Waiting for the connection…")
for _ in 0..<15 {
    let devices = run(["devices", "-l"]).output
    let connected = devices.split(separator: "\n").dropFirst().filter { $0.contains("device ") }
    if !connected.isEmpty {
        print(connected.joined(separator: "\n"))
        exit(0)
    }
    Thread.sleep(forTimeInterval: 1)
}
print("Not auto-connected. Run: adb connect <ip:port shown on the Wireless debugging screen>")
