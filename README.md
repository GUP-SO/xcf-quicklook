# XCF Quick Look

[![CI](https://github.com/GUP-SO/xcf-quicklook/actions/workflows/ci.yml/badge.svg)](https://github.com/GUP-SO/xcf-quicklook/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Finder thumbnails and Quick Look previews for GIMP `.xcf` files on macOS 13+ (works on Sequoia and Tahoe, where old `.qlgenerator` plugins no longer load).

Select an `.xcf` file in Finder and press the space bar to preview it, and see a real thumbnail instead of a generic document icon in icon, gallery and column views.

![Finder thumbnails of XCF files rendered by XCF Quick Look](docs/screenshots/thumbnails.png)

These thumbnails were produced by the extension from the test files in `Packages/XCFKit/Tests/XCFKitTests/Fixtures`.

## Install

With [Homebrew](https://brew.sh):

```sh
brew install --cask gup-so/tap/xcf-quicklook
```

Or download the `.dmg` from [Releases](https://github.com/GUP-SO/xcf-quicklook/releases), drag **XCF Quick Look** to `/Applications`, and open it. The app is notarized by Apple.

Open the app once after installing so macOS registers the Quick Look extensions. Requires macOS 13 (Ventura) or later; runs natively on Apple silicon and Intel.

![The XCF Quick Look app window](docs/screenshots/app-window.png)

## Troubleshooting

- Make sure the extensions are enabled: **System Settings → General → Login Items & Extensions → Quick Look**, and switch on the XCF Quick Look entries.
- Reset Quick Look and its cache:

  ```sh
  qlmanage -r
  qlmanage -r cache
  ```

- Test a file from the command line (this writes a PNG thumbnail into the directory given with `-o`):

  ```sh
  qlmanage -t -x -o /tmp some-file.xcf
  ```

- If a file shows a generic icon, it is probably damaged or uses something listed under Known limitations. Finder falls back to its default icon rather than showing a wrong image.

## What's supported

- XCF files from version 0 up to the latest documented version, including 32-bit and 64-bit file offsets (XCF v11 and later).
- Color modes: RGB, grayscale and indexed (with colormap).
- Precisions: 8, 16 and 32-bit integer, and 16-bit half, 32-bit and 64-bit floating point, in linear and perceptual (gamma) variants.
- Tile compression: none, RLE and zlib.
- Layers with visibility, opacity, offsets and layer masks.
- Layer groups, nested and composited recursively, including group masks.
- Blend modes (legacy and current GIMP variants): Normal, Multiply, Screen, Overlay, Darken only, Lighten only, Addition, Subtract, Difference, Soft light and Hard light.
- Large images: files are decoded tile by tile and downsampled while rendering, so memory use does not grow with the canvas size. Previews are rendered up to 2048 px on the longest side.

## Known limitations

- GIMP 3 non-destructive filters (effects stored separately from layer pixels) are not applied.
- Blend modes outside the list above (HSV and LCh modes, Dodge/Burn, Divide, Grain and so on) are rendered as Normal.
- Pass-through groups with an opacity below 100% or with a group mask are approximated as normal-mode groups. Pass-through groups at full opacity without a mask are rendered exactly.
- Color management is basic: ICC profiles are ignored and the output is treated as sRGB.
- Channels, paths, guides, selections and text/vector metadata are ignored. The stored pixels of each layer are used, so text layers show their last rendered pixels.
- Files that use unknown or unsupported compression are not rendered; Finder shows its default icon.
- Not distributed through the Mac App Store.

## Building from source

You need Xcode and an Apple Developer team to sign the extensions locally.

```sh
brew install xcodegen
cp Configs/Local.xcconfig.example Configs/Local.xcconfig
# edit Configs/Local.xcconfig and set DEVELOPMENT_TEAM to your team ID
xcodegen generate
swift test --package-path Packages/XCFKit
open XCFQuickLook.xcodeproj
```

`Configs/Local.xcconfig` is gitignored; signing settings never go into the repository. See [CONTRIBUTING.md](CONTRIBUTING.md) for more.

The decoder lives in `Packages/XCFKit`, a dependency-free Swift package that treats every XCF file as untrusted input.

## License

[MIT](LICENSE) © GUP-SO. Free to use, modify and redistribute.

Not affiliated with the GIMP project. GIMP is a trademark of its respective owners.
