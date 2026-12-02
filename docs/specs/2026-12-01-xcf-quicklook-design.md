# XCF Quick Look — Design

_Date: 2026-12-01 · Status: approved_

## Goal

An open-source macOS app ("XCF Quick Look") that adds Finder thumbnails and spacebar
Quick Look previews for GIMP `.xcf` files, distributed as a notarized download and a
Homebrew cask, and easy to find online.

## Decisions

| Topic | Decision |
|---|---|
| App name | XCF Quick Look ("GIMP" only in descriptions, not the product name) |
| Repo | `github.com/GUP-SO/xcf-quicklook` (public) |
| Homebrew | Own tap `GUP-SO/homebrew-tap` → `brew install --cask gup-so/tap/xcf-quicklook` |
| Bundle ID prefix | `nl.gupbeheer.xcfquicklook` (app), `.thumbnail`, `.preview` (extensions) |
| License | MIT |
| Minimum macOS | 13 Ventura |
| Language | Swift only, no third-party runtime dependencies |
| Blend modes v1 | Normal + common set (see below); others fall back to Normal |
| Distribution | Developer ID signed + notarized, GitHub Releases + own Homebrew tap |

Rejected: legacy `.qlgenerator` (no longer loaded since macOS 15); wrapping Rust `xcf-rs`
(immature, adds toolchain); C decoder (memory-safety risk on untrusted input); reusing GIMP
or xcftools code (GPL, incompatible with MIT).

## Scope

### In scope (v1)
- XCF file versions 0 through the latest documented version in the GIMP spec at implementation time.
- Base types: RGB, Grayscale, Indexed (with colormap).
- Precisions: 8/16/32-bit integer, 16-bit half float, 32-bit float, 64-bit float; linear and perceptual (gamma) variants.
- Tile compression: none, RLE, zlib.
- 32-bit and 64-bit (XCF v11+) file offsets.
- Layers: visibility, opacity, offsets, layer masks (applied), layer groups (nested, composited recursively).
- Blend modes, both legacy and current GIMP variants: Normal, Multiply, Screen, Overlay,
  Darken only, Lighten only, Addition, Subtract, Difference, Soft light, Hard light.
- Finder thumbnails (QLThumbnailProvider) and spacebar previews (QLPreviewProvider, image reply).
- Host app showing status and instructions for enabling the extensions.

### Non-goals (v1) — documented in README as known limitations
- GIMP 3 non-destructive filters/effects (stored separately from layer pixels): not applied.
- Blend modes outside the common set (HSV/LCh modes, Dodge/Burn, Divide, Grain, etc.): rendered as Normal.
- Pass-through groups with opacity < 100% or a group mask: composited as isolated Normal-mode groups (approximation). Pass-through groups at full opacity without a mask are rendered exactly (children composited directly into the parent stack).
- Exact color management: composite/blend space properties honored only where cheap; ICC profiles ignored (output treated as sRGB).
- Channels, paths, guides, selections, text/vector metadata: ignored (layers' stored pixels are used).
- Delta-encoded zlib or unknown compression: file reported unsupported → Finder default icon.
- Mac App Store distribution.

## Architecture

```
xcf-quicklook/
├── Packages/XCFKit/                 Swift package (library + tests)
│   ├── Sources/XCFKit/
│   │   ├── ByteReader.swift         bounds-checked big-endian reader (32/64-bit offsets)
│   │   ├── XCFDocument.swift        header, image properties, layer tree (tile offsets only)
│   │   ├── Properties.swift         property IDs and parsing
│   │   ├── TileDecoder.swift        none / RLE / zlib → pixel buffer per tile
│   │   ├── PixelFormat.swift        precision + base type → float RGBA conversion
│   │   ├── BlendModes.swift         blend + composite functions
│   │   ├── Renderer.swift           downsampling compositor → CGImage
│   │   └── Limits.swift             safety caps
│   └── Tests/XCFKitTests/           unit, fixture-comparison and fuzz tests + Fixtures/
├── App/                             SwiftUI host app; declares the XCF UTI
├── ThumbnailExtension/              QLThumbnailProvider
├── PreviewExtension/                QLPreviewProvider
├── project.yml                      XcodeGen spec (.xcodeproj generated, gitignored)
├── scripts/release.sh               archive → sign → notarize → staple → zip+dmg → gh release → tap update
├── scripts/make-fixtures.*          GIMP batch script producing .xcf fixtures + reference PNGs
└── .github/workflows/ci.yml         build + `swift test` + xcodebuild on push/PR (no signing)
```

The file names inside `Sources/XCFKit/` are indicative; the plan may merge or split them.

### Data flow

1. Extension receives a file URL → reads `Data` (memory-mapped).
2. `XCFDocument(data:)` parses the header, image properties and layer tree. Tile data is
   located (offsets) but not decoded. Throws `XCFError` on anything malformed/unsupported.
3. `XCFRenderer(document:).render(maxPixelSize:) -> CGImage`:
   - Computes target canvas size (fit within `maxPixelSize`, never upscale).
   - For each visible layer bottom-to-top (groups recursively into their own canvas):
     decode one tile at a time → convert to float RGBA → apply mask → box-downsample into a
     target-size layer buffer → blend onto the canvas with mode + opacity.
   - Peak memory ≈ a few target-size float buffers + one tile, independent of source size.
4. Canvas → 8-bit sRGB `CGImage`.

### Interfaces

```swift
public struct XCFDocument {
    public init(data: Data) throws          // throws XCFError
    public var width: Int { get }
    public var height: Int { get }
    public var layers: [XCFLayer] { get }   // tree, top-to-bottom as stored
}
public struct XCFRenderer {
    public init(document: XCFDocument)
    public func render(maxPixelSize: Int) throws -> CGImage
}
public enum XCFError: Error { case notXCF, truncated, invalidOffset, unsupportedVersion(Int),
    unsupportedCompression(Int), unsupportedPrecision(Int), limitExceeded(String), corrupt(String) }
```

### Extensions

- Host app `Info.plist` declares `UTImportedTypeDeclarations` for the XCF type: extension
  `xcf`, MIME `image/x-xcf`, conforming to `public.image` and `public.data`. The identifier
  must match the one GIMP's own app declares (expected `org.gimp.xcf`; verified in the spike).
- Both extensions list that identifier in `QLSupportedContentTypes`.
- Thumbnail: renders at `request.maximumSize × request.scale`, replies with a drawing-based
  `QLThumbnailReply`.
- Preview: renders at a capped size (e.g. 2048 px longest side, tuned in testing) and returns a
  `QLPreviewReply` with PNG data and the image's pixel size.
- Both are sandboxed with read-only access to the requested file only.

## Error handling and safety

- XCF files are untrusted input parsed automatically by Finder. Every offset, length and count
  is validated against the data size before use (`ByteReader` is the only way to read bytes).
- Hard limits (`Limits.swift`): max canvas dimension 262,144 (spec maximum), max layers,
  max nesting depth, max decompressed bytes per tile (64×64×bpp), max total work.
- Any `XCFError` → the extension calls its completion with an error → Finder shows the default
  icon/preview. Extensions never trap; no force-unwraps/`fatalError` on data-dependent paths.

## Testing

- **Fixtures:** GIMP 3 (`brew install --cask gimp`) generates `.xcf` files covering each feature
  (base types, precisions, compressions, masks, groups, offsets, each blend mode, large canvas)
  plus a reference PNG exported by GIMP for each. Some fixtures saved in GIMP 2.10-compatible
  versions where GIMP 3 allows it.
- **Fixture comparison:** render at full size and compare to the reference PNG; pass if mean
  absolute error and max channel delta stay under set tolerances.
- **Unit tests:** ByteReader bounds, RLE/zlib decoders, pixel conversions, blend formulas.
- **Fuzz/robustness:** truncated and randomly mutated fixtures must throw or render, never crash.
- **Downsampling:** a large fixture renders at thumbnail size within a memory/time budget.
- **End-to-end:** `qlmanage -t` and `qlmanage -p` against the built app on fixtures.
- CI runs `swift test` and an unsigned `xcodebuild` build.

## Phasing

0. **Spike (go/no-go):** minimal host app + thumbnail + preview extensions returning a solid
   color for `.xcf`. Verify: extensions register; GIMP's declared UTI and ours match (with GIMP
   installed and not); Finder shows the thumbnail as an image (not a generic document frame);
   `.xcf` is not blocklisted for third-party thumbnailers. Re-plan if any fail.
1. XCFKit parser + decoders + Normal compositing, with fixtures and fuzz tests.
2. Common blend modes, groups, masks, all precisions.
3. Wire XCFKit into the extensions; host app UI.
4. Release pipeline, Homebrew tap, README, findability.

## Release and findability

- `scripts/release.sh` (runs locally; signing credentials never leave the Mac): versioned
  archive, Developer ID signing, `notarytool` submit + staple, zip + dmg, `gh release create`,
  then update the cask in `GUP-SO/homebrew-tap` (version + sha256).
- README: screenshot/GIF, one-line install, phrases like "preview GIMP XCF files in Finder on
  macOS", known limitations, how to enable the extension, how to contribute.
- GitHub topics: `quicklook`, `quick-look-extension`, `gimp`, `xcf`, `macos`, `finder`, `thumbnails`.
- Announce: PRs to `sindresorhus/quick-look-plugins` and `haokaiyang/Mac-QuickLook`, comment on
  GIMP issue #688, gimp-forum.net, r/GIMP, r/macapps, Show HN. Submit to the official
  Homebrew cask repo once it meets notability requirements.
