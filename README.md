# hik-e02-open-apps: open-source apps for the HIKMICRO E02 thermal camera

Unofficial open-source apps for the HIKMICRO E02 thermal camera on **macOS**,
**Android** and **iPad**. This project is not affiliated with HIKMICRO.

The E02 has a USB "UVC" (webcam) mode. On Windows it works as a webcam, for
example in HIKMICRO's "UVC Alarm App". On macOS it shows up as **"UVC
Camera"**, but QuickTime, Photo Booth, Chrome, Zoom and other apps only show a
black picture (see [Root cause](#root-cause-why-it-doesnt-work-in-quicktime)).

This repo contains:

* **`hikstream`** (macOS, C) reads the camera directly over USB and serves the
  live picture at `http://localhost:8765/`, to a browser, OBS or anything that
  understands MJPEG. **Tested and working.**
* **`hikstream-swift`** (macOS, Swift) is the same program built on Apple's
  IOUSBHost framework instead of libusb. **Tested and working.**
* **HikCam** (macOS) is a CoreMediaIO camera extension that turns that stream
  into a regular macOS camera called "HIKMICRO E02", for QuickTime, Zoom and
  Meet. **It compiles but hasn't been signed or run yet.**
* **Android app** (`android/`) captures from the E02 over USB OTG, with live
  view, snapshots and MP4 recording, and needs no root. **Tested on a Pixel
  10 Pro.** Download the APK from
  [Releases](https://github.com/falkorichter/hik-e02-open-apps/releases/latest).
  **F-Droid: not before 7 March 2027** – F-Droid only accepts apps that have
  been maintained for more than three months (see [F-Droid](#f-droid)).
* **iPad app** (`ipad/`, HIK-iPad) shows the live image on an iPad with
  USB-C (iPadOS 17+), with rotation, snapshots and video recording. iPadOS decodes the camera's frames with the 16×16
  blocks in the wrong order; the app puts them back. **Tested on an iPad
  (A16).** Build it with Xcode, see [`ipad/README.md`](ipad/README.md).

See [Status](#status) for details.

![The E02 in front of a MacBook: the browser shows the same live thermal image as the camera's display](docs/mac-e02.jpg)

![Live E02 view in the browser](docs/screenshot.png)

## Status

| Part | State |
|---|---|
| `hikstream` (USB → HTTP MJPEG) | Works: about 30 fps live view in Chrome, verified on the device |
| `hikstream-swift` (Swift port, IOUSBHost) | Works: live view in Chrome, verified on the device. Handing the camera back on Ctrl+C not yet confirmed |
| `make install-daemon` (launchd) | Written, not yet run |
| Android app (`android/`) | Live view, snapshot and recording work (Pixel 10 Pro, Android 17: 240×320, about 25 fps; snapshots are the camera's original JPEG, about 7 KB; a 6.5 s test MP4 is valid H.264 480×640, 161 frames; both saved to the gallery) |
| iPad app (`ipad/`) | Works: iPad (A16), iPadOS 27.2.1, live image 25–27 fps, upright 240×320 after fixing the block order, rotation, snapshots and MP4 recording to Photos; built with a free Personal Team |
| HikCam camera extension | Builds with `CODE_SIGNING_ALLOWED=NO`; signing needs a paid Apple Developer team (free Personal Teams are refused for System Extensions, verified 2026-12-06); never installed or tested |

Tested with an E02 in UVC mode, macOS 27.2 (Darwin 27.2.0) on Apple Silicon,
Xcode 27.2, libusb 1.0.27 (Homebrew) and tuist 4.218.

## What the camera actually sends

The camera **mirrors its own screen**: a 240×320 portrait image including the
UI overlay (clock, battery, Cen/Max/Min temperatures, color bar, emissivity).

It is **not radiometric**. There is no per-pixel temperature data in the
stream, only the rendered picture, so the temperatures can only be read from
the overlay text. Palette, emissivity and the rest are set on the camera
itself.

## Quick start

```sh
brew install libusb          # build-time only; it is linked statically
make
sudo ./hikstream             # or: sudo ./hikstream 9000  (other port)
```

Then open <http://localhost:8765/>.

1. On the E02, set the USB mode to **UVC** and plug it in.
2. When macOS asks **"Allow accessory to connect?"**, click **Allow**. If you
   click Don't Allow, the camera stays invisible until you replug it or change
   System Settings → Privacy & Security → Allow accessories to connect.
3. Press **Ctrl+C** to stop. The camera is handed back to macOS.

| URL             | What                                                          |
|-----------------|---------------------------------------------------------------|
| `/`             | Viewer page (pixelated/smooth toggle, snapshot button)        |
| `/stream.mjpg`  | Live stream (`multipart/x-mixed-replace`), about 30 fps      |
| `/snapshot.jpg` | The newest frame as a JPEG (503 until the first frame arrives) |

The server only listens on `127.0.0.1`. The default port is 8765 because 8080
is commonly taken.

### Why `sudo`?

macOS's own webcam driver, `UVCAssistant` (a user-space driver extension),
holds the camera's interfaces. Without root, libusb and libuvc fail with
`Access denied`. As root, `hikstream` detaches the driver, claims interfaces
0 and 1, and reattaches the driver when it exits.

## Root cause: why it doesn't work in QuickTime

### USB descriptors

| | |
|---|---|
| USB ID | `2bdf:017f`, manufacturer "UVC", product "UVC Camera" |
| Speed | USB 2.0 high speed |
| Interface 0 | Video control, interrupt endpoint `0x85` |
| Interface 1 | Video streaming over a **bulk** endpoint, `0x81` (512-byte packets, alternate setting 0) |
| Interfaces 2–3 | USB audio (isochronous endpoint `0x83`), not used |
| Format 1, MJPEG | 1280×960, 1024×768, 1024×600, 720×576, 640×512, 640×480, 320×240, 120×160 |
| Format 2, H.264 (frame-based) | same 8 sizes |
| Format 3, YUY2 | 1280×720, 640×480, 640×512, 640×256 |
| Negotiated (PROBE/COMMIT) | `dwMaxVideoFrameSize` 655360, `dwMaxPayloadTransferSize` 16384 |
| **What it actually sends** | **Always 240×320 baseline JPEG** (4:2:0, DQT and DHT included, about 7.2–7.5 KB), whatever format or size was requested. 240×320 isn't among the advertised sizes. |

### What macOS does

1. `system_profiler SPCameraDataType` and AVFoundation list the device
   ("UVC Camera VendorID_11231 ProductID_383") with 20 formats, reported
   as `420v`, `2vuy` and `yuvs`.
2. Capturing in **every one** of the 20 formats delivers **0 frames**. The
   built-in FaceTime camera delivers frames in the same test program, so it
   isn't a permissions problem.
3. `UVCAssistant` always negotiates MJPEG (format 1, frame 1), even when an
   app selects a YUY2 format. It then receives about 30 complete frames per
   second over bulk with no packet errors.
4. Its VideoToolbox MJPEG decoder rejects every frame with error `-12902`
   (`0xffffcd9a`, `kVTParameterErr`):

   ```
   UVCFrameProcessorMJPEGDecode decode callback with error ffffcd9a for frame with size:7439
   VTDecompressionSessionInvalidate: decoded 0 dropped 151
   ```

The likeliest explanation is that the decoder is set up for the size the
camera advertised, and the 240×320 frames don't match it. The JPEGs
themselves are valid: `sips`, ImageIO and browsers decode them fine. Windows'
decoder tolerates the mismatch.

To see this yourself (with `hikstream` *not* running), open the camera in
QuickTime, then:

```sh
log show --last 1m --style compact --predicate 'process == "UVCAssistant"' | grep -iE "decode|Probe"
```

The same AVFoundation path is used by Chrome's `getUserMedia`, so browsers
can't show the camera directly either.

### The workaround

`hikstream` performs the standard UVC PROBE/COMMIT handshake itself. It reads
the bulk stream, uses the payload headers (frame ID toggle and end-of-frame
bit) to put each frame back together, checks that it starts with a JPEG
marker (`FFD8`), and passes it through unchanged. No transcoding.

## Swift version: `hikstream-swift`

`swift/` contains a Swift port of `hikstream`, kept alongside the C version.
It works the same way, with the same URLs, port, viewer page and `sudo`
requirement, but uses Apple's **IOUSBHost** framework instead of libusb. It
needs only Xcode or the Swift toolchain, with no Homebrew dependency even at
build time.

```sh
make hikstream-swift          # = swift build -c release --package-path swift
sudo ./hikstream-swift        # or: sudo ./hikstream-swift 9000
make install-daemon BIN=hikstream-swift   # run the Swift version as the daemon
```

| | C (`hikstream`) | Swift (`hikstream-swift`) |
|---|---|---|
| USB access | libusb 1.0 (linked statically) | IOUSBHost (system framework) |
| Taking the camera from macOS | `libusb_detach_kernel_driver` (re-enumerates with capture) | `IOUSBHostDevice(…, options: .deviceCapture)` |
| Giving it back | `libusb_attach_kernel_driver` | `destroy()`: macOS resets the device and re-attaches its driver |
| HTTP | BSD sockets + pthreads | Network framework (`NWListener`) |
| Build | `cc` + `make` | `swift build` |
| Binary | about 100 KB, system frameworks only | about 140 KB, system frameworks + Swift runtime (built into macOS) |

`.deviceCapture` normally requires the `com.apple.vm.device-access`
entitlement. According to Apple's header, root doesn't need it, which is why
`sudo` is enough. This is confirmed on the device.

What happens on the device: capturing it terminates `UVCAssistant`. The
interface for video streaming is still there afterwards, without a driver,
and opens directly. The code also has a fallback that selects the USB
configuration again if it isn't. The UVC handshake then works exactly like
the C version.

IOUSBHost pitfalls found while porting:

* Many methods are only available under `__`-prefixed Swift names (for
  example `IOUSBHostDevice(__ioService:options:queue:interestHandler:)`,
  `__send(_:data:bytesTransferred:completionTimeout:)` and
  `pipe.__sendIORequest(with:bytesTransferred:completionTimeout:)`).
  `swift-synthesize-interface` doesn't list them, but they compile.
* Buffers from `ioData(withCapacity:)` have a **fixed length**. Setting
  `.length` throws `ioDataSetLengthException` ("Length can not be modified for
  ioData buffer") and kills the process. Allocate the buffer once and read
  the received byte count from `bytesTransferred`.
  (`data(withCapacity:options:)` is the newer API but requires macOS 26.4.)
* `kIOMessageServiceIsTerminated` isn't imported into Swift (it's a C macro).
  It's defined by hand as `0xE0000010`.
* If the process crashes, the camera isn't handed back cleanly. Unplug and
  replug it.

Layout:

```
swift/Package.swift
swift/Sources/hikstream/main.swift        startup, signals, reader thread
swift/Sources/hikstream/UVCCamera.swift   IOUSBHost capture, UVC PROBE/COMMIT, bulk reads, frame assembly
swift/Sources/hikstream/HTTPServer.swift  NWListener server + latest-frame store
swift/Sources/hikstream/IndexHTML.swift   viewer page
```

## Run hikstream in the background (launchd)

```sh
make install-daemon      # installs /usr/local/bin/hikstream + /Library/LaunchDaemons/org.hikmikro.hikstream.plist
make uninstall-daemon
```

The daemon runs as root and starts at boot. When the camera is missing or
unplugged, `hikstream` exits and launchd restarts it every 5 seconds, so
replugging just works. It logs to `/var/log/hikstream.log`.

libusb is linked statically (`libusb-1.0.a` plus IOKit, CoreFoundation and
Security). `otool -L hikstream` shows only system frameworks, so the
installed binary doesn't need Homebrew.

## Using it as a webcam in QuickTime, Zoom or Meet: HikCam camera extension

`camera/` contains **HikCam**: a small host app plus a CoreMediaIO camera
system extension. The extension publishes a camera called **"HIKMICRO E02"**
(1280×720 BGRA at 30 fps, with the portrait image centered on black).

```
E02 --USB bulk--> hikstream (root, libusb) --http://127.0.0.1:8765/stream.mjpg--> HikCam extension --> QuickTime / Zoom / Meet
```

Design notes:

* **Why the extension doesn't use libusb:** camera extensions run sandboxed
  as an unprivileged system user, and taking the camera from `UVCAssistant`
  requires root. So `hikstream` does the USB side and the extension only reads
  the localhost stream (the sandbox has the `network.client` entitlement).
* The extension connects only while an app is using the camera, and
  reconnects every second if `hikstream` goes away.
* If no frame has arrived for 2 seconds, it shows a "Waiting for hikstream on
  localhost:8765" screen.
* The camera's device ID is a fixed UUID, so apps remember your camera choice.

Approaches that don't work:

* A legacy DAL plug-in: QuickTime no longer loads third-party DAL plug-ins.
* A DriverKit driver: it needs a USB transport entitlement that Apple has to
  grant.
* WebUSB: not tried. It would face the same driver-claiming problem as libusb.

### Build and install

You need Xcode, [tuist](https://tuist.dev) and a development certificate whose
team is allowed to use the **System Extension** capability, which means a
**paid Apple Developer Program** team. Verified on 2026-12-06 with a free
Personal Team: Xcode refuses with "Personal development teams … do not
support the System Extension capability". With a free account, use
[OBS](#without-the-extension-obs) instead.

```sh
export TUIST_DEVELOPMENT_TEAM=XXXXXXXXXX   # your team ID; kept out of the repo
make camera                                # tuist generate + xcodebuild -allowProvisioningUpdates
cp -R build/camera/Build/Products/Release/HikCam.app /Applications/
open /Applications/HikCam.app              # click "Install Camera Extension"
```

1. Camera extensions can only be activated from `/Applications`.
2. Approve the extension in **System Settings → General → Login Items &
   Extensions → Camera Extensions**.
3. Restart the apps that were already open. Then select **HIKMICRO E02** as
   the camera in QuickTime (File → New Movie Recording → the arrow next to the
   record button), Zoom, Meet and other apps.

The HikCam window also shows a live preview and whether `hikstream` is
reachable.

Identifiers: app `org.hikmikro.HikCam`, extension
`org.hikmikro.HikCam.Extension`, app group and Mach service
`$(TeamIdentifierPrefix)org.hikmikro.HikCam[.Extension]`.

To check the compile without signing:

```sh
cd camera && tuist generate --no-open && cd ..
xcodebuild -workspace camera/HikCam.xcworkspace -scheme HikCam -configuration Release \
  -derivedDataPath build/camera CODE_SIGNING_ALLOWED=NO build
```

Debugging the extension:

```sh
systemextensionsctl list
log stream --predicate 'subsystem == "org.hikmikro.HikCam"'
```

### Without the extension: OBS

Add a *Media Source* in OBS (uncheck "Local File", input
`http://localhost:8765/stream.mjpg`), then click **Start Virtual Camera**.
"OBS Virtual Camera" then appears in every app. This route hasn't been tested.

## Android app (`android/`)

![Android app on a Pixel 10 Pro](docs/android-screenshot.png)

An experimental Android app that captures from the E02 directly over USB OTG,
with live view, **snapshots** and **MP4 recording**. Android needs neither
root nor a helper. Its USB host API lets an app claim the camera after a
one-time permission prompt, so the app speaks UVC itself. It uses the same
protocol as `hikstream`: PROBE/COMMIT MJPEG, bulk reads, and rebuilding each
frame from the payload headers. It doesn't rely on Android's own UVC camera
support, which would most likely have the same problem with the frame size.

| | |
|---|---|
| Live view | `ImageView`, frames decoded with `BitmapFactory`; shows resolution and fps |
| Snapshot | The original JPEG from the camera, unchanged, saved to **Pictures/HIKMICRO** (MediaStore, no storage permission) |
| Record | H.264 MP4 at 480×640 (twice the source, for player compatibility), 30 fps, about 4 Mbit/s, saved to **Movies/HIKMICRO** (MediaCodec input surface + MediaMuxer) |
| Auto-start | Plugging in the E02 (`USB_DEVICE_ATTACHED` filter for `2bdf:017f`) opens the app and grants USB permission |
| App | **HIK-Android**, ID `falkorichter.opensource.android.hike02`, version 1.0.3 (versionCode 4) |
| Requirements | Android 10+ (minSdk 29), a phone with USB host/OTG support |
| Dependencies | None: plain platform `Activity`, no AndroidX |

Build and install:

```sh
cd android
export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"   # JDK 17–21
./gradlew assembleDebug
~/Library/Android/sdk/platform-tools/adb install -r app/build/outputs/apk/debug/app-debug.apk
```

Or open `android/` in Android Studio. It was built with AGP 9.4.1 (built-in
Kotlin), Gradle 9.7.1 and compileSdk/targetSdk 36.

Use it like this: set the E02's USB mode to **UVC**, connect it to the phone
(USB-C cable or OTG adapter), and tap **OK** on "Open HIK-Android?".

Permissions (Android shows both prompts on first use):

1. **USB access:** when the E02 is plugged in, Android lists every app that
   handles USB cameras. Pick **HIK-Android** and tick "Always open…" so it
   doesn't ask again.
2. **Camera:** Android requires the regular `CAMERA` runtime permission to
   open *any* USB video class device. Without it, `openDevice()` returns null
   and logcat shows `UsbUserPermissionManager: Camera permission required for
   USB video class devices`. Choose **"While using the app"**. Android has no
   "Always" option for the camera, and this choice is permanent.

Debugging over Wi-Fi (the phone's USB port is taken by the camera):

```sh
android/tools/adb-qr-pair.swift   # QR code in the terminal (and in Preview); scan it under
                                  # Developer options → Wireless debugging → Pair device with QR code
adb logcat -s UvcCamera           # "streaming, max payload 16384" = camera running
```

The pairing script needs no extra tools: it makes the QR code
(`WIFI:T:ADB;S:<name>;P:<password>;;`) with Core Image, waits for the phone's
`_adb-tls-pairing._tcp` mDNS service, and runs `adb pair`. If `adb devices`
is still empty after pairing, run `adb kill-server` once; the restarted
server finds the phone's `_adb-tls-connect._tcp` service and connects.

Other things to watch for:

* `claimInterface(…, force = true)` detaches the kernel `uvcvideo` driver if
  the phone has one bound.
* `bulkTransfer` returns -1 both for timeouts and for real errors. The app
  stops after 50 failures in a row (for example when the camera is
  unplugged).

### F-Droid

> **Status: waiting until 7 March 2027.** The first submission
> ([fdroiddata!60919](https://gitlab.com/fdroid/fdroiddata/-/merge_requests/60919),
> 6 December 2026) was closed because F-Droid only includes apps that have
> been maintained for more than three months, and this project started on
> 6 December 2026. Resubmit on or after 7 March 2027 with the latest
> `android-v*` tag; the app appears in the F-Droid client days to weeks after
> the merge. Tracked in [issue #1](https://github.com/falkorichter/hik-e02-open-apps/issues/1).
> Until then, the APK is on [Releases](https://github.com/falkorichter/hik-e02-open-apps/releases/latest)
> (debug-signed; switching to the F-Droid build later needs an uninstall).

The app is meant for [F-Droid](https://f-droid.org). It qualifies on the
technical side because it is Apache-2.0 licensed, has no proprietary
dependencies, no tracking and no network access.

What is in place:

| | |
|---|---|
| License | `LICENSE` (Apache-2.0) |
| Store listing | `fastlane/metadata/android/en-US/`: title, short and full description, 512 px icon, 1024×500 feature graphic, 3 phone screenshots (live view, recording, snapshot), changelogs; `de-DE/`: German texts and changelogs (images fall back to en-US) |
| Build | `./gradlew assembleRelease` gives `app-release-unsigned.apk` (about 31 KB: R8 removes the unused Kotlin standard library, which made up 2.1 MB of the unminified APK), which F-Droid builds and signs itself. It needs network access once to fetch the lint tool. The debug APK stays about 2.5 MB. |
| F-Droid metadata | Draft in `fdroid/falkorichter.opensource.android.hike02.yml`: Gradle build in `android/app`, built from tag `android-v1.0.3` (full commit hash, as fdroiddata requires) |

Release process:

1. Bump `versionCode`/`versionName` in `android/app/build.gradle.kts` and
   add `fastlane/metadata/android/en-US/changelogs/<versionCode>.txt`.
2. Tag the commit `android-v<versionName>`, for example `android-v1.0.0`, and
   push the tag. Only `android-v*` tags count as app releases, so macOS changes
   don't trigger F-Droid updates.
3. First release only (not before 7 March 2027, see above): fork
   <https://gitlab.com/fdroid/fdroiddata>, add the metadata file as
   `metadata/falkorichter.opensource.android.hike02.yml` with only the latest
   version and its full commit hash, and open a merge request titled
   "New app: HIK-Android" using the template. The text of the first
   submission can be reused from fdroiddata!60919. After that, F-Droid picks
   up new tags on its own.

Checking the metadata with fdroidserver (`brew install fdroidserver`) in a
fork of fdroiddata, after the tag has been pushed:

```sh
git clone --depth 1 https://gitlab.com/<you>/fdroiddata.git && cd fdroiddata
cp <this repo>/fdroid/falkorichter.opensource.android.hike02.yml metadata/
fdroid readmeta                                            # parses?
fdroid rewritemeta falkorichter.opensource.android.hike02  # must leave the file unchanged
fdroid lint falkorichter.opensource.android.hike02         # categories come from config/categories.yml
fdroid checkupdates --allow-dirty falkorichter.opensource.android.hike02  # finds the android-v* tag?
fdroid build -v -l falkorichter.opensource.android.hike02  # full build from source, like the build server
```

Notes:

* The metadata file has no comments on purpose: `fdroid rewritemeta`
  removes them, and fdroiddata only accepts files that rewritemeta leaves
  unchanged.
* Checked on 2026-12-06 in a real fdroiddata checkout with fdroidserver
  2.4.6: `rewritemeta` leaves the file unchanged and `lint` passes
  (`Multimedia` is a valid category there). A local `fdroid build` was not
  possible because Homebrew's fdroidserver lacks `gradlew-fdroid`; F-Droid's
  merge request pipeline builds the app instead.

Open risk: the project uses very new build tools (AGP 9.4.1, Gradle 9.7.1,
compileSdk 36). If F-Droid's build server isn't on those versions yet, a
version step down may be needed.

Layout:

```
android/app/src/main/java/falkorichter/opensource/android/hike02/UvcCamera.kt     USB claim, UVC PROBE/COMMIT, bulk read, frame assembly
android/app/src/main/java/falkorichter/opensource/android/hike02/Mp4Recorder.kt   MediaCodec H.264 + MediaMuxer
android/app/src/main/java/falkorichter/opensource/android/hike02/MainActivity.kt  permission flow, preview, snapshot, record
android/app/src/main/res/xml/device_filter.xml              2bdf:017f
android/tools/adb-qr-pair.swift                             wireless adb pairing by QR code
```

## Firmware update

HIKMICRO publishes E02 firmware on the
[Eco series product page](https://www.hikmicrotech.com/en/home-products/eco-series-e02/)
(one download for Eco, Eco-V, E01, E02 and D01). Updated on 2026-12-06 from a
Mac to **V5.5.112 build 260205**; it worked. The release notes don't mention
the UVC mode; `hikstream` and the apps still need a retest on the new firmware.

![The E02 showing "Firmware upgrading 4%"](docs/firmware-update.jpg)

The update is a single file, `digicap.dav`, copied to the camera's storage:

1. Charge the camera, turn off Auto Power-Off, and copy your photos off the
   camera first (the release notes don't say whether they survive).
2. On the camera, set the USB mode to **USB Drive** and connect it directly to
   the Mac (no hub or dock). It shows up as a FAT32 drive, here `NO NAME`
   (USB ID `2bdf:0167`, "MassStorage").
3. Unpack `digicap.dav` from the zip and copy it to the top level of the
   drive, without macOS helper files, then eject:

   ```sh
   unzip Firmware_Eco_Series_V5.5.112_260205.zip digicap.dav
   cp -X digicap.dav "/Volumes/NO NAME/"
   dot_clean -m "/Volumes/NO NAME"     # removes ._* files; errors on .Trashes are harmless
   diskutil eject "/Volumes/NO NAME"
   ```

   Don't rename the file. Finder works too but leaves `._digicap.dav` behind.
4. Unplug and restart the camera. It shows "Firmware upgrading" with a
   percentage and takes several minutes; don't switch it off.
5. Check **Settings → Device Information**, delete `digicap.dav` from the
   drive if it is still there, and set the USB mode back to **UVC**.

### Tested firmware

| | V5.5.61 build 240205 (inferred¹) | V5.5.112 build 260205 (read from the camera²) |
|---|---|---|
| `hikstream` / `hikstream-swift` (macOS) | ✅ 240×320 MJPEG, ~30 fps | not retested yet |
| HIK-Android (Pixel 10 Pro) | ✅ 240×320, ~25 fps, snapshot + MP4 | ✅ 240×320, 25 fps (2026-12-06) |
| HIK-iPad (iPad A16) | ✅ 25–27 fps with the block fix | ✅ works (2026-12-06) |
| [QUVCView](docs/quvcview.md) (Qt 6 build, run with sudo) | not tested | ⚠️ 240×320, ~25 fps; not stable yet (2026-12-07) |
| macOS system camera (QuickTime etc.) | ❌ 0 frames (decoder rejects 240×320) | not retested yet |
| UVC USB ID / `bcdDevice` | `2bdf:017f` / 0.10 | `2bdf:017f` / 0.10 |
| UVC serial number | `530550000000100` | `EA1319354` (now the same as in USB Drive mode) |
| UVC audio function (Android `hasAudio`) | yes | no |

¹ Not read from the camera: the folder `Firmware_E01 E02_V5.5.61_240205`
was still on its storage from the previous update (November 2024). The USB
descriptors don't carry the firmware version (`bcdDevice` is 0.10 in UVC
mode and 4.19 in USB Drive mode on both); the camera shows it under
**Settings → Device Information**. HIK-Android, `hikstream` and HIK-iPad
don't depend on the serial number or the audio function, so those changes
don't matter to them.

² Settings → Device Information → Firmware on the camera, read on the Pixel
through HIK-Android's live image (the app shows the camera's own screen) with
`adb exec-out screencap`.

The firmware download is HIKMICRO's and is not part of this repository.
Updating from the Android app is tracked in
[issue #3](https://github.com/falkorichter/hik-e02-open-apps/issues/3).

## Similar software

Is there other free software that does this? One older app does, with fixes:
[QUVCView with the E02](docs/quvcview.md) (needs sudo). Otherwise, as of
December 2026, no: see the
[competitor analysis](docs/competitor-analysis.md) of UVC viewers and HIKMICRO
tools that appeared since November 2024, with an estimate of which could show
the E02's image on a Mac.

## HIKMICRO software

* HIKMICRO's downloads are at
  <https://www.hikmicrotech.com/en/support/download-center/software-download/>.
* **HIKMICRO Analyzer** (for example V2.2.2) is a Windows-only program for
  analysing saved thermal photos. It isn't needed here and doesn't help on
  macOS.
* On Windows, the live UVC view ("UVC Alarm App") shows the same mirrored
  screen that `hikstream` delivers.

## Files

```
src/hikstream.c                         libusb UVC bulk reader + MJPEG-over-HTTP server
src/index_html.c                        the viewer page
packaging/org.hikmikro.hikstream.plist  LaunchDaemon
camera/Project.swift                    tuist manifest (HikCam app + extension)
camera/HikCam/                          host app: installs the extension, preview
camera/HikCamExtension/                 CoreMediaIO camera extension + MJPEG client
docs/screenshot.png                     README screenshot (browser)
docs/mac-e02.jpg                        README photo (E02 + Mac)
docs/android-screenshot.png             README screenshot (Android app)
docs/ipad-screenshot.jpg                README screenshot (iPad app)
docs/firmware-update.jpg                README photo (firmware update on the E02)
docs/competitor-analysis.md             Similar free UVC / thermal-camera software (Dec 2026)
docs/quvcview.md, docs/quvcview-e02.jpg QUVCView on macOS with the E02 (fixes, sudo, screenshot)
swift/                                  Swift port of hikstream (IOUSBHost, no libusb)
android/                                Android capture app HIK-Android (USB host API, snapshot + MP4)
ipad/                                   iPad app HIK-iPad (system camera support + block fix), see ipad/README.md
fastlane/metadata/android/en-US/        F-Droid/Play store listing for HIK-Android
fdroid/                                 draft F-Droid metadata (for fdroiddata)
LICENSE                                 Apache-2.0
Makefile                                hikstream, hikstream-swift, install-daemon [BIN=…], uninstall-daemon, camera, clean
```

## Troubleshooting

* **`HIKMICRO camera (2bdf:017f) not found`**: the camera isn't in UVC mode,
  or the "Allow accessory to connect" prompt was declined. Replug it, or
  check System Settings → Privacy & Security → Allow accessories to connect.
* **`must run as root`** or **`Access denied`**: run with `sudo`, or install
  the daemon.
* **`http bind: Address already in use`**: another program is using the port.
  Pass a different one, for example `sudo ./hikstream 9000`.
* **The camera stays unavailable after a crash**: unplug it and plug it back
  in. macOS then reloads its own driver.
* **Camera apps show nothing while `hikstream` runs**: expected. `hikstream`
  holds the device. Use the HikCam camera, or stop `hikstream` to give the
  camera back to macOS (where it still won't decode, see above).
* **`"HikCam" has entitlements that require signing with a development
  certificate`**: there is no valid development certificate. Sign in under
  Xcode → Settings → Accounts and create an Apple Development certificate.
  A revoked certificate shows up as `CSSMERR_TP_CERT_REVOKED` in
  `security find-identity -p codesigning`.
* **`CoreSimulator is out of date`** or a `DVTCoreDeviceCore` plug-in error
  from xcodebuild: run `sudo xcodebuild -runFirstLaunch`.

## License

[Apache-2.0](LICENSE). HIKMICRO is a trademark of its owner. This project is
not affiliated with HIKMICRO.
