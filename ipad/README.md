# HIK-iPad

An iPadOS app (SwiftUI, iPadOS 17+) that shows the live image of the
HIKMICRO E02 thermal camera in UVC mode, connected to the iPad over USB-C.

**Status: works.** Tested on 2026-12-06 on an iPad (A16), iPadOS 27.2.1, with a
free Personal Team: live image at 25–27 fps, upright 240×320, rotation,
snapshots and MP4 video recording to Photos. No driver, no paid developer account and no M-series iPad needed.

![HIK-iPad showing the E02's live image on an iPad](../docs/ipad-screenshot.jpg)

The trick: iPadOS does decode the camera's frames, but in the wrong block
order (see [The block mix-up](#the-block-mix-up)); the app puts the blocks
back.

## Two ways to get the image onto an iPad

An iPad app can't talk to USB devices directly: there is no libusb and no
IOUSBHost for apps. That leaves two routes.

### Route A: system camera support (this app)

Since iPadOS 17, iPads with USB-C support external UVC cameras through
AVFoundation: `AVCaptureDevice.DiscoverySession` with device type
`.external`, then a normal `AVCaptureSession`. This app does exactly that.

On the Mac the camera shows up, but the system delivers **0 frames in all
20 formats** (see "Root cause" in the main README): the E02 always sends
240×320 JPEG frames, whatever size it advertises, and macOS rejects every
one. **iPadOS behaves differently:** with the **320×240** formats (the app
picks `420f` automatically) it delivers 25 fps, but the image is scrambled.

### The block mix-up

The E02's JPEG is 240 wide and 320 tall, with 4:2:0 sampling, so it is
made of 15 × 20 = 300 blocks (MCUs) of 16×16 pixels. Asked for 320×240,
iPadOS's decoder decodes all 300 blocks correctly but writes them into a
320×240 buffer, **20 per row instead of 15**. Block *i* ends up at
(*i* mod 20, *i* div 20) instead of (*i* mod 15, *i* div 15).

`BlockFixer.swift` moves every block back. It works on the decoder's own
YUV 4:2:0 output (16×16 luma samples and 8×8 CbCr pairs per block) and
converts to RGB only afterwards; converting first blends colors across the
wrongly placed neighbours and leaves a faint line every 16 rows. A
simulation with a real E02 JPEG reproduces the scrambled picture, and the
reverse step gives back the original exactly. **View → Fix block order**
turns this off to compare.

The other formats (other sizes, 420v) were not checked systematically; the
**Test all formats** report shows which ones deliver frames.

Diagnostics, kept from the prototype for cameras or iPadOS versions that
behave differently:

- **Status line:** camera name, frame size, fps, frames received and frames
  dropped by the system (with the drop reason, if iPadOS gives one).
- **"No frames" message:** if no frame arrives within 5 seconds of starting,
  an orange box explains what's happening.
- **Test all formats** (Format menu): tries every format the camera
  advertises for 3 seconds each and lists which ones delivered frames. That's
  the same test as on the Mac, and the result can be shared from the app.
- **Capture errors and interruptions** (another app using the camera, Split
  View, background) are shown in a red box.

### Controls

| Where | Control | What it does |
|---|---|---|
| Top left | Video camera | Pick the USB camera, if several are connected |
| Top left | Sliders | Pick the format; **Test all formats** |
| Top right | Eye (View menu) | **Fix block order** (on by default), **Sharp pixels** (no smoothing), **Restart camera** |
| Top right | Rotate | Turns the image 90° per tap, for display, snapshots and videos; remembered |
| Top right | Record | Starts/stops an H.264 MP4 at 2× size (480×640 upright, nearest-neighbour like HIK-Android), saved to Photos; the status line shows "● REC m:ss"; rotation is locked while recording |
| Top right | Camera | Snapshot of the corrected, rotated image to Photos |

### Route B: DriverKit driver (not built, not needed)

Written down before Route A was tested; kept in case a future iPadOS stops
decoding the frames.

M-series iPads (M1 or newer, iPadOS 16+) can load **USBDriverKit** driver
extensions (dexts) that ship inside an app. A dext could do what `hikstream`
and HIK-Android do, bypassing Apple's decoder:

1. Match the device (`IOUSBHostInterface`, vendor `0x2BDF`, product
   `0x017F`, interface 1) with a probe score above Apple's UVC driver.
2. UVC PROBE/COMMIT for format 1 (MJPEG), frame 5: `SET_CUR` PROBE
   (`bmRequestType 0x21`, `bRequest 0x01`, `wValue 0x0100`, `wIndex 1`),
   `GET_CUR` (`0xA1`, `0x81`), `SET_CUR` COMMIT (`wValue 0x0200`).
3. Read bulk endpoint `0x81` in 16384-byte transfers and rebuild frames
   from the payload headers (FID toggle, EOF bit `0x02`, error bit `0x40`).
4. Hand each complete JPEG (about 7.5 KB) to the app through a user client:
   the app calls `IOServiceOpen` and gets frames via
   `IOConnectCallStructMethod` or a shared-memory ring buffer
   (`IOConnectMapMemory64`). The app decodes them with ImageIO, which
   handles the 240×320 JPEGs fine.

What it needs:

- A **paid Apple Developer Program team**. Personal Teams can't sign
  DriverKit.
- Entitlements requested from Apple (developer.apple.com → "Request
  DriverKit entitlements"):
  - for the dext: `com.apple.developer.driverkit` and
    `com.apple.developer.driverkit.transport.usb` with `idVendor` 11231
    (`0x2BDF`), plus `com.apple.developer.driverkit.userclient-access` for
    the app's bundle ID;
  - for the app: `com.apple.developer.driverkit.communicates-with-drivers`.
- The user turns the driver on in the iPad's Settings after installing.

Open questions that only a test on a real M-series iPad can answer:

- Can a third-party dext outbid Apple's built-in UVC driver for this
  device on iPadOS?
- Does the approval flow work for a UVC device?

It hasn't been scaffolded here, because without the entitlements the dext
can't even be signed for a test.

### Which route is realistic

**Route A**, and it works today. Route B would only matter if iPadOS stopped
delivering the scrambled frames; it needs a paid team, Apple's approval of
the entitlements and an M-series iPad.

## Try it on an iPad

Needs an iPad with USB-C and iPadOS 17 or newer, Xcode, and
[tuist](https://tuist.dev).

```sh
cd ipad
tuist generate          # creates HIKiPad.xcodeproj and opens it
```

1. In Xcode, select the **HIKiPad** target → **Signing & Capabilities** →
   Team: your **Personal Team** (free Apple ID) is enough. If the bundle ID
   `falkorichter.opensource.ios.hike02` is taken for your team, change it
   to something unique. Alternatively set
   `export TUIST_DEVELOPMENT_TEAM=XXXXXXXXXX` before `tuist generate`.
2. Connect the iPad to the Mac, select it as the run destination and press
   **Run**. The first time, turn on **Developer Mode** on the iPad
   (Settings → Privacy & Security), and trust your developer certificate in
   Settings → General → VPN & Device Management.
3. On the E02, set the USB mode to **UVC**, connect it to the iPad with a
   USB-C cable (USB-C to USB-C, or the camera's cable with an adapter) and
   allow camera access when asked.
4. The live image appears upright within a second or two. If the orange
   "no frames" box appears instead, pick **320×240 420f** in the Format menu
   or tap restart; if that doesn't help, run **Format → Test all formats**
   and share the report.

Personal Team builds expire after 7 days and must be reinstalled from Xcode.

Command-line build check (no signing):

```sh
xcodebuild -project HIKiPad.xcodeproj -scheme HIKiPad \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

The iOS Simulator has no external cameras, so it can only show the "Connect
the thermal camera" screen.

## Files

```
ipad/
├── Project.swift                      tuist project (iPad only, iPadOS 17+)
├── HIKiPad/Sources/
│   ├── HIKiPadApp.swift               app entry point
│   ├── ContentView.swift              UI: pickers, preview, status line, diagnostics
│   ├── CameraModel.swift              discovery, capture session, counters, format test, rotation, snapshot, recording
│   ├── BlockFixer.swift               puts the scrambled 16×16 blocks back (YUV 4:2:0)
│   ├── Recorder.swift                 H.264 MP4 recording (AVAssetWriter)
│   └── PreviewView.swift              draws the fixed frames (CALayer) in SwiftUI
├── HIKiPad/Resources/Assets.xcassets  app icon (same art as HIK-Android)
└── .gitignore                         generated project and build output
```

License: Apache-2.0, like the rest of the repository.
