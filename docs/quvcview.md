# QUVCView with the E02 on macOS

[QUVCView](https://github.com/erikmwerner/QUVCView) is an older open-source
macOS viewer for UVC cameras (Qt, libuvc, OpenCV). Unlike QuickTime, it reads
the camera's MJPEG stream itself over USB with libuvc and decodes it with
libjpeg/OpenCV, so it bypasses the macOS decoder that rejects the E02's frames.
With two fixes it shows the E02's live image on a Mac: **24–25 fps, correct
240×320 picture** (tested 2026-12-07, firmware V5.5.112, macOS 27.2.1, M3).

![QUVCView streaming from the HIKMICRO E02](quvcview-e02.jpg)

## What was needed

The fixes are in
[erikmwerner/QUVCView#3](https://github.com/erikmwerner/QUVCView/pull/3)
(not merged upstream yet):

- **Build on Apple Silicon with current Homebrew** (Qt 6.7, OpenCV 4.10,
  libuvc 0.0.7): find libuvc with pkg-config, link only the OpenCV modules the
  app uses, and two workarounds for Qt 6.7 with the current macOS SDK.
- **Serial-number bug:** opening a device passed a dangling pointer to
  `uvc_find_device()`, so every device failed with
  `UVC Error:-4 No such device`, even though the list showed it.
- Qt 6 API updates (`QMatrix` → `QTransform`, `qVariantFromValue`).

## Build and run

```sh
brew install qt opencv libuvc
git clone https://github.com/falkorichter/QUVCView   # PR #3 branch: master
mkdir quvc-build && cd quvc-build
qmake6 ../QUVCView/QUVCView.pro && make -j8
sudo ./QUVCView.app/Contents/MacOS/QUVCView
```

Then pick **UVC Camera** (that's the E02), **Refresh**, format
**240x320 30 FPS (MJPEG)**, and **Connect**.

**Why sudo:** libuvc has to take the camera away from macOS's own camera
driver, which only root may do. Without it, opening fails (`-4` / access
errors). The macOS camera permission prompt doesn't help here, because
QUVCView doesn't use AVFoundation.

## What works and what doesn't

| | |
|---|---|
| Live image | ✅ 240×320 MJPEG, ~25 fps, image correct (no block mix-up) |
| Save frame / sequences / video | Available in the app (OpenCV); not tested with the E02 yet |
| UVC controls (exposure, focus, …) | ❌ the E02 doesn't implement them: every read returns error -9 (`UVC_ERROR_PIPE`); the sliders do nothing |
| Dropped frames | A few at start ("Capture dropped frame"), then steady |
| Without sudo | ❌ `UVC Error:-4` |
| Switching formats / reconnecting | ❌ crashed (use of a freed libuvc context); fix pushed to PR #3, not yet re-tested |
| Other formats | ❌ only **240x320 30 FPS (MJPEG)** works. `320x240 MJPEG` is laid out wrong (the camera still sends 240×320), `640x256 YUYV` most likely sends nothing |
| Moving a control slider | ⚠️ the camera rejects it (`-9`), followed by `-1` I/O errors; leave the sliders alone |

The E02 sends its rendered screen (with the temperature overlay), not raw
temperature data, same as for the other apps in this repo.

## Status: works, not stable yet (2026-12-07)

Live view is fine as long as you stay on 240x320 MJPEG and don't touch the
controls. Open items, also listed in
[PR #3](https://github.com/erikmwerner/QUVCView/pull/3), to pick up later (or
not):

- Re-test the reconnect crash fix (switch formats, Connect repeatedly, Refresh).
- Grey out controls the camera doesn't support, so it never gets requests it rejects.
- Ignore frames whose JPEG size doesn't match the selected format, or hide the
  E02's two unusable formats.
- Test saving frames, sequences and video with the E02.
