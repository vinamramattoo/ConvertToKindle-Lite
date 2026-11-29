# ConvertToKindle Lite

A lightweight (~2.8 MB) native macOS (Apple Silicon) app to convert EPUB and PDF files into Kindle-ready AZW3, MOBI, or 6-inch cropped PDFs and send them directly to a connected Kindle over USB.

## What It Does

- **EPUB to AZW3 / MOBI:** Converts EPUB files natively on Apple Silicon.
- **PDF to AZW3 / MOBI:** Extracts selectable text and cover art into a reflowable Kindle book.
- **PDF to 6" Kindle PDF:** Crops white margins and supports Fit Screen, 2-Column split, and Trim Margins modes for scanned or diagram-heavy PDFs.
- **Send to Kindle over USB:** Copies converted files straight to `/Volumes/Kindle/documents/` (and detects 2024+ MTP Kindles, with optional `libmtp` support).
- **Low-Storage Mode:** Optionally deletes local converted copies right after sending to your Kindle.

## Install (Prebuilt)

Download `.dmg` or `.zip` from **Releases**, move `ConvertToKindle Lite.app` to **Applications**, and on first launch **Right-click → Open** (or run `xattr -cr "/Applications/ConvertToKindle Lite.app"`).

## Build from Source

Requires macOS 13+ on Apple Silicon (`arm64`) with Xcode Command Line Tools (`swiftc`).

```bash
./build.sh
open "build/ConvertToKindle Lite.app"
```

### Optional Extras

- **2024+ MTP Kindles** (12th-gen Paperwhite, Colorsoft, Scribe): Install `libmtp` (`brew install libmtp`) for direct CLI transfer, or use Amazon's Send to Kindle USB File Manager / OpenMTP.
- **k2pdfopt:** If you want `k2pdfopt` instead of the built-in PDF cropper, place the `k2pdfopt` arm64 binary in `bin/k2pdfopt` and re-run `./build.sh`.

## Self-Test

```bash
"build/ConvertToKindle Lite.app/Contents/MacOS/ConvertToKindle Lite" --e2e
```

## Releases

Push a version tag (e.g., `v1.0.0`) to trigger [.github/workflows/release.yml](.github/workflows/release.yml) and publish both `ConvertToKindle-Lite-macos-arm64.zip` and `.dmg` on GitHub Releases.

## Credits

- **[Epub3-Kindle](https://github.com/cbz-tools/Epub3-Kindle)** (`cbz-tools`) — Fast Rust EPUB-to-AZW3/MOBI converter bundled in `ConvertToKindle Lite.app`.
- **[k2pdfopt](https://www.willus.com/k2pdfopt/)** (Willus) — Optional PDF margin-cropping and reflow binary.
- **[libmtp](https://github.com/libmtp/libmtp)** — Optional USB MTP transfer support for newer Kindles.
- **Apple Frameworks** — Built with native SwiftUI, AppKit, PDFKit, and CoreGraphics.
