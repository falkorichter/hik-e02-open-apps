# hikmikro: HIKMICRO E02 live view on macOS

The HIKMICRO E02 thermal camera has a USB "UVC" (webcam) mode. On Windows it
works as a webcam. On macOS it shows up as **"UVC Camera"**, but QuickTime,
Photo Booth, Chrome, Zoom and other apps only show a black picture.

`hikstream` reads the camera directly over USB and serves the live picture to
your browser at `http://localhost:8765/`.

![Live E02 view in the browser](docs/screenshot.png)

## Quick start

```sh
brew install libusb
make
sudo ./hikstream            # optional: sudo ./hikstream 9000  (other port)
```

Then open <http://localhost:8765/>.

1. On the E02, set the USB mode to **UVC** and plug it in.
2. When macOS asks "Allow accessory to connect?", click **Allow**.
3. Press **Ctrl+C** to stop. The camera is handed back to macOS.

| URL             | What                                                          |
|-----------------|---------------------------------------------------------------|
| `/`             | Viewer page (pixelated/smooth toggle, snapshot button)        |
| `/stream.mjpg`  | Live stream (`multipart/x-mixed-replace`), about 30 fps      |
| `/snapshot.jpg` | The newest frame as a JPEG                                    |

The server only listens on `127.0.0.1`, so other machines can't reach it.

### Why `sudo`?

macOS's own webcam driver (`UVCAssistant`) holds the camera. Taking it over
with libusb requires root. When `hikstream` exits it gives the camera back to
macOS.

## Why it doesn't work in QuickTime

USB details:

| | |
|---|---|
| USB ID | `2bdf:017f`, product string "UVC Camera" |
| Transfer type | USB 2.0 high speed, video streamed over bulk endpoint `0x81` |
| Advertised formats | MJPEG and H.264 at 1280×960, 1024×768, 1024×600, 720×576, 640×512, 640×480, 320×240, 120×160; YUY2 at 1280×720, 640×480, 640×512, 640×256 |
| What the camera sends | A **240×320 portrait MJPEG** (a copy of its own screen, with the temperature overlay), whatever format or size was requested |

What happens on macOS:

1. AVFoundation lists the device and all its formats.
2. `UVCAssistant` negotiates format 1 (MJPEG), even when an app asks for
   YUY2, and receives about 30 complete frames per second of about 7.4 KB
   each.
3. The VideoToolbox decoder is set up for the size the camera *advertised*.
   It rejects every 240×320 frame:

   ```
   UVCFrameProcessorMJPEGDecode decode callback with error ffffcd9a for frame with size:7439
   VTDecompressionSessionInvalidate: decoded 0 dropped 151
   ```

4. Apps therefore receive **zero frames**.

The JPEGs themselves are valid (baseline, 4:2:0, with Huffman tables). They
just don't match the size the camera announced. Windows' decoder accepts the
mismatch.

To see this yourself:

```sh
log show --last 1m --style compact --predicate 'process == "UVCAssistant"' | grep -i decode
```

`hikstream` sidesteps the problem. It performs the standard UVC PROBE/COMMIT
handshake, reads the bulk stream, rebuilds each frame from the payload
headers, and passes the JPEG through unchanged.

## Run hikstream in the background (launchd)

```sh
make install-daemon      # installs /usr/local/bin/hikstream + a root LaunchDaemon
make uninstall-daemon
```

The daemon starts at boot. It exits when the camera is unplugged and launchd
restarts it every 5 seconds, so replugging just works. It logs to
`/var/log/hikstream.log`. libusb is linked statically, so the installed binary
doesn't need Homebrew.

## Using it as a webcam in QuickTime, Zoom or Meet: HikCam camera extension

`camera/` contains **HikCam**, a CoreMediaIO camera extension. It publishes a
regular camera called **"HIKMICRO E02"** (1280×720 at 30 fps, with the
portrait thermal image centered) that every macOS app can use.

```
E02 --USB--> hikstream (root, libusb) --http://127.0.0.1:8765/stream.mjpg--> HikCam extension --> QuickTime / Zoom / ...
```

The extension can't talk to USB itself. Camera extensions run sandboxed as an
unprivileged system user, and taking the camera from Apple's driver requires
root. So `hikstream` does the USB side and the extension only reads the
localhost stream. While `hikstream` isn't running, the camera shows a "Waiting
for hikstream" placeholder.

### Build and install

You need Xcode, [tuist](https://tuist.dev) and an Apple developer signing
identity that is allowed to sign System Extensions.

```sh
export TUIST_DEVELOPMENT_TEAM=XXXXXXXXXX   # your team ID
make camera
cp -R build/camera/Build/Products/Release/HikCam.app /Applications/
open /Applications/HikCam.app              # click "Install Camera Extension"
```

1. Approve the extension in **System Settings → General → Login Items &
   Extensions → Camera Extensions**.
2. Select **HIKMICRO E02** as the camera in QuickTime (File → New Movie
   Recording → the arrow next to the record button), Zoom, Meet and other
   apps.

The HikCam window also shows a live preview and whether `hikstream` is reachable.

### Without the extension: OBS

Add a *Media Source* in OBS (uncheck "Local File", input
`http://localhost:8765/stream.mjpg`), then click **Start Virtual Camera**.

## Files

```
src/hikstream.c                       libusb UVC bulk reader + MJPEG-over-HTTP server
src/index_html.c                      the viewer page
packaging/org.hikmikro.hikstream.plist  LaunchDaemon
camera/Project.swift                  tuist manifest (HikCam app + extension)
camera/HikCam/                        host app: installs the extension, preview
camera/HikCamExtension/               CoreMediaIO camera extension + MJPEG client
Makefile                              hikstream, install-daemon, camera
```

## Troubleshooting

* **`HIKMICRO camera (2bdf:017f) not found`**: the camera isn't in UVC mode,
  or the "Allow accessory to connect" prompt was declined. Replug it, or
  check System Settings → Privacy & Security → Allow accessories to connect.
* **`http bind: Address already in use`**: another program is using the port.
  Pass a different one, for example `sudo ./hikstream 9000`.
* **The camera stays unavailable after a crash**: unplug it and plug it back
  in. macOS then reloads its own driver.
