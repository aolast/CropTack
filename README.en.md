<img src="Design/CropTack-dark.svg" width="80" alt="CropTack">

# CropTack

[简体中文](README.md) · [User guide in Chinese](GUIDE.md) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md)

Pin screenshots above other windows, select text directly in the image, and press **⌘C** to copy it. CropTack is a native menu bar app for Apple Silicon Macs with macOS 15.2 or later. It supports English and Simplified Chinese.

[**Download for Mac**](https://github.com/aolast/CropTack/releases/latest) · [Build from source](#run-from-source)

Open the arm64 DMG, drag CropTack into Applications, then grant screen recording access when prompted. Apple Vision works out of the box.

If you use 0.3.0 or earlier, install a compatible release manually once. Then use Check for Updates in the menu bar to find GitHub releases. You can turn off automatic checks in Settings → General.

## Demos

Select any preview for the 1440 × 900 MP4. These recordings use CropTack’s native views with scripted input and sample data. The grid illustrates the actual tab-separated clipboard contents.

[![Capture, pin and select text](Media/01-capture.gif)](Media/01-capture.mp4)

[Capture, pin and select text · MP4](Media/01-capture.mp4)

| [Edit and move annotations · MP4](Media/02-edit.mp4) | [Zoom and adjust opacity · MP4](Media/03-zoom.mp4) |
| --- | --- |
| [![Edit and move annotations](Media/02-edit.gif)](Media/02-edit.mp4) | [![Zoom and adjust opacity](Media/03-zoom.gif)](Media/03-zoom.mp4) |
| [Copy a table into cells · MP4](Media/04-table.mp4) | [Scan a QR code and barcode · MP4](Media/05-scan.mp4) |
| [![Copy a table into cells](Media/04-table.gif)](Media/04-table.mp4) | [![Scan a QR code and barcode](Media/05-scan.gif)](Media/05-scan.mp4) |

[![Scroll back and forth to stitch a long image](Media/06-scroll.gif)](Media/06-scroll.mp4)

[Scroll back and forth to stitch a long image · MP4](Media/06-scroll.mp4)

## Shortcuts

| Action | Default control |
| --- | --- |
| Capture and pin | ⌥A (Option+A), drag to select, then press Return |
| Watch a window or region live | Pin a window or a rectangle inside it, then right-click the pin and choose Watch Live |
| Capture to clipboard | ⌃⌥S, drag to select, then press Return |
| Copy text or a table | Drag to select text or Command-drag to select a column (change to Control in Settings → Pins), then press ⌘C. Use ⇧⌘C for a table. |
| Review text or tables | ⇧⌘E to proofread text, ⇧⌘T to check cells and dividers on the original image |
| Open a link in a pin | ⌘-click to open directly. To edit the URL first, click it, make your changes, then click ↗. Drag to select text. |
| Move a pin | Drag an edge or a gap between lines, or Option-drag anywhere |
| Zoom or change opacity | Scroll to zoom, Control-scroll to change opacity |
| Edit a pin | ⌘E opens the inline annotation tools |
| Scan codes | ⌘B on a selection or pin |
| Close a pin | Double-click or press Esc |

Use scrolling capture from the menu bar to stitch a manually selected region as you scroll. You can edit individual annotations and export the flattened image.

For short demos, enable **Screen Recording (Experimental)** in Settings → General. Select an area and press ⌘R. You can record microphone and system audio independently, highlight clicks, cut out pauses and export an MP4 in the background. Originals save automatically to Downloads or your chosen folder. Use Recordings and Exports → Recording History to reopen saved videos. Choose Open Video from the same menu to edit a local MP4 or MOV.

## Run from source

Install developer tools with Swift 6.4 or later and the macOS 27 SDK or later. From the project root, run the following commands.

```sh
make local
open ".build/local/CropTack Dev $(cat .local/adhoc-instance-id).app"
```

The first build downloads the AI review dependencies via SwiftPM and needs several GB of disk space. The development app has its own six-digit instance number and uses ad hoc signing and Apple Vision. It requires no signing certificate or model download. Allow screen recording when prompted. macOS may ask again after a rebuild. With an Apple Development certificate, use `make run`. Development builds try ⌃⇧A and ⌃⇧S first. Check the menu bar for the active shortcuts.

## Privacy and licensing

Capture, OCR, table extraction and code recognition run locally. For optional AI review, press ⌘Return in text or table review. Preview the text, optionally include a cropped image and send to OpenAI, Anthropic Claude or Amazon Bedrock with your own API key. Only Anthropic Claude requires macOS 27 or later. Review suggestions before copying.

In releases with online installation, choose a PP-OCRv6 small engine from Text Recognition Engine and confirm the download. CropTack installs it automatically. In Settings → Text Recognition, choose Test OCR Speed to compare installed engines on a built-in sample. The recommendation leaves your selection unchanged. Opening a link from a pin or a scan result sends it to your default browser.

CropTack is licensed under [Apache-2.0](LICENSE). See [third-party notices](THIRD_PARTY_NOTICES.md) for optional dependencies.
