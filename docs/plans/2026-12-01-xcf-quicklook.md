# XCF Quick Look Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers-optimized:subagent-driven-development (recommended) or superpowers-optimized:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship a notarized macOS app whose Quick Look extensions render Finder thumbnails and spacebar previews for GIMP `.xcf` files, published as open source on GitHub with a Homebrew cask.
**Architecture:** A pure-Swift package `XCFKit` parses XCF files (bounds-checked) and composites layers tile-by-tile straight onto a downsampled canvas. A SwiftUI host app (generated with XcodeGen) embeds a thumbnail extension (`QLThumbnailProvider`) and a data-based preview extension (`QLPreviewProvider`) that both call `XCFKit`. A local release script signs, notarizes, publishes a GitHub release and updates the Homebrew tap.
**Tech Stack:** Swift 6 / Swift Package Manager, SwiftUI, QuickLookThumbnailing, QuickLookUI, CoreGraphics, ImageIO, zlib (`libz` from the SDK), XcodeGen, GIMP 3 (fixture generation only), `gh`, `xcrun notarytool`, Homebrew.
**Spec:** `docs/specs/2026-12-01-xcf-quicklook-design.md`. The XCF format reference is the GIMP developer site page https://developer.gimp.org/core/standards/xcf (raw markdown: `https://gitlab.gnome.org/Infrastructure/gimp-web-devel/-/raw/testing/content/core/standards/xcf.md`). Download it to the scratchpad when a task needs details beyond this plan.
**Assumptions:**
- Assumes the XCF identifier GIMP declares is `org.gimp.xcf`. Task 2 verifies this; if GIMP uses another identifier, every later reference to `org.gimp.xcf` changes to it.
- Assumes macOS lets third-party thumbnail/preview extensions claim `.xcf` and that Finder shows the thumbnail as an image. If Task 2 disproves either, STOP and re-plan with the user.
- Assumes GIMP 3 stores `PROP_COMPOSITE_MODE/SPACE` and `PROP_BLEND_SPACE` for every layer. Defaults for files that lack them (GIMP ≤ 2.8) are a best guess and will NOT exactly match GIMP 2.8 renders.
- Assumes the stored layer pixels are what GIMP displays. This will NOT hold for layers with GIMP 3 live filters/effects; those are a documented non-goal.
- Assumes a Developer ID Application certificate can be created on the user's paid account. Only an "Apple Development" identity exists today. Task 15 needs the Developer ID certificate.

## Global Constraints

- Minimum macOS 13.0; build universal (arm64 + x86_64). Do not use `Float16` (unavailable on Intel macOS); decode half floats manually.
- Swift only; no third-party runtime dependencies. zlib via the SDK's `libz` is allowed.
- License MIT, copyright holder "GUP-SO". Do not copy or translate code from GIMP, xcftools or other GPL sources; implement from the spec text only.
- App product name `XCF Quick Look` (bundle `XCF Quick Look.app`). Bundle IDs: `nl.gupbeheer.xcfquicklook`, `nl.gupbeheer.xcfquicklook.thumbnail`, `nl.gupbeheer.xcfquicklook.preview`.
- Repo `github.com/GUP-SO/xcf-quicklook` (public); tap `github.com/GUP-SO/homebrew-tap`.
- "GIMP" appears only in descriptions, never in the product name. Do not use the GIMP mascot (Wilber) or GIMP logo in icons or screenshots.
- XCF data is untrusted: all byte access goes through `ByteReader`; no force-unwraps, `fatalError`, `precondition` or unchecked arithmetic on data-derived values in `XCFKit`.
- Extensions never crash: any error goes to the Quick Look completion/throw so Finder shows its default icon.
- Signing credentials, notary profiles and the team ID never go into the repo (`Configs/Local.xcconfig` is gitignored).
- Preview render cap: 2048 px on the longest side. `Limits.default.maxWorkingBytes` = 256 MiB.
- Outward-facing actions (creating the GitHub repos, first push, publishing a release, opening PRs on third-party repos, posting anywhere) require the user's explicit go-ahead at that moment.

## Review Focus

1. Layers of size 0 × N, or entirely outside the canvas: skipped silently; the image still renders (test in Task 9).
2. All layers hidden, or the image has no layers: render a fully transparent image, not an error (test in Task 9).
3. Extreme aspect ratios (e.g. 20000 × 3 canvas at thumbnail size): the target canvas is at least 1 px on each side (test in Task 9).
4. Indexed pixels whose index ≥ colormap count: rendered as opaque black, no crash (test in Task 8).
5. Duplicate properties in one list: the later instance wins (test in Task 5).

---

## File Structure

```
xcf-quicklook/
├── LICENSE                                  MIT
├── README.md
├── .gitignore                               build/, *.xcodeproj, Configs/Local.xcconfig, .DS_Store, .build/
├── project.yml                              XcodeGen: app + 2 extensions + local XCFKit package
├── Configs/
│   ├── Base.xcconfig                        shared settings; `#include? "Local.xcconfig"`
│   └── Local.xcconfig.example               DEVELOPMENT_TEAM = XXXXXXXXXX
├── App/
│   ├── XCFQuickLookApp.swift                @main SwiftUI app
│   ├── ContentView.swift                    status + instructions
│   ├── Info.plist                           UTImportedTypeDeclarations for org.gimp.xcf
│   ├── App.entitlements                     sandbox
│   └── Assets.xcassets/                     AppIcon
├── ThumbnailExtension/
│   ├── ThumbnailProvider.swift
│   ├── Info.plist
│   └── ThumbnailExtension.entitlements
├── PreviewExtension/
│   ├── PreviewProvider.swift
│   ├── Info.plist
│   └── PreviewExtension.entitlements
├── Packages/XCFKit/
│   ├── Package.swift                        macOS 13, library XCFKit, links libz
│   ├── Sources/XCFKit/
│   │   ├── XCFError.swift                   error enum
│   │   ├── Limits.swift                     safety caps
│   │   ├── ByteReader.swift                 bounds-checked big-endian reader
│   │   ├── Model.swift                      BaseType, Precision, Compression, LayerMode, XCFLayer, XCFChannel, XCFHierarchy
│   │   ├── PropertyParser.swift             property list → typed values
│   │   ├── XCFDocument.swift                header + layer tree
│   │   ├── TileDecoder.swift                raw / RLE / zlib tiles
│   │   ├── PixelFormat.swift                tile bytes → linear float RGBA
│   │   ├── ColorSpace.swift                 sRGB transfer functions, half-float decode
│   │   ├── BlendModes.swift                 blend + composite functions
│   │   ├── Renderer.swift                   downsampling compositor
│   │   └── QuickLookSupport.swift           URL → CGImage; CGImage → PNG Data
│   └── Tests/XCFKitTests/
│       ├── Support/XCFBuilder.swift         writes synthetic XCF files for tests
│       ├── Support/ImageCompare.swift       PNG load + MAE/max-delta compare
│       ├── ByteReaderTests.swift
│       ├── DocumentTests.swift
│       ├── TileDecoderTests.swift
│       ├── PixelFormatTests.swift
│       ├── RendererTests.swift
│       ├── BlendModeTests.swift
│       ├── FixtureTests.swift               GIMP fixtures vs reference PNGs
│       ├── RobustnessTests.swift            fuzz + limits + performance
│       └── Fixtures/                        *.xcf + *.png produced by scripts/make_fixtures.py
├── scripts/
│   ├── make_fixtures.py                     GIMP 3 Python-Fu batch script
│   ├── make-fixtures.sh                     runs GIMP headless with the script
│   ├── make-icon.swift                      draws the app icon PNGs
│   └── release.sh                           build → sign → notarize → release → tap update
├── ExportOptions.plist                      developer-id export
└── .github/workflows/ci.yml
```

---

## Phase 0 — Spike (go/no-go)

### Task 1: Repository scaffold and toolchain

**Files:**
- Create: `LICENSE`, `.gitignore`, `README.md` (stub), `Packages/XCFKit/Package.swift`, `Packages/XCFKit/Sources/XCFKit/XCFError.swift`, `Packages/XCFKit/Tests/XCFKitTests/ScaffoldTests.swift`, `Configs/Base.xcconfig`, `Configs/Local.xcconfig.example`, `Configs/Local.xcconfig` (untracked)

**Interfaces:**
- Consumes: nothing
- Produces: `public enum XCFError: Error, Equatable { case notXCF, truncated, invalidOffset(Int), unsupportedVersion(Int), unsupportedCompression(Int), unsupportedPrecision(Int), limitExceeded(String), corrupt(String) }`; the package target name `XCFKit`.

**Security flag:** none

- [x] **Step 1: Install tools.** Run `brew install xcodegen`. GIMP 3.2.8 is already installed at `/Applications/GIMP.app` (console binary `Contents/MacOS/gimp-console`); do not reinstall it. Verify: `xcodegen --version` prints a version; `ls /Applications/GIMP.app` succeeds.
- [x] **Step 2: Write files.**
  - `LICENSE`: standard MIT text, `Copyright (c) 2026 GUP-SO`.
  - `.gitignore`: `.DS_Store`, `build/`, `.build/`, `*.xcodeproj/`, `xcuserdata/`, `Configs/Local.xcconfig`, `DerivedData/`, `.superpowers/`, `project-map.md`, `session-log.md`, `state.md`, `known-issues.md` (keep existing lines if the file already exists).
  - `README.md` stub: title "XCF Quick Look" plus the line "Finder thumbnails and Quick Look previews for GIMP `.xcf` files on macOS. Work in progress."
  - `Package.swift`: swift-tools-version 5.9, platforms `.macOS(.v13)`, library `XCFKit`, target `XCFKit` with `linkerSettings: [.linkedLibrary("z")]`, test target `XCFKitTests` with `resources: [.copy("Fixtures")]` (create an empty `Fixtures/.gitkeep`).
  - `Configs/Base.xcconfig`: `MACOSX_DEPLOYMENT_TARGET = 13.0`, `ARCHS = $(ARCHS_STANDARD)`, `ENABLE_HARDENED_RUNTIME = YES`, `CODE_SIGN_STYLE = Automatic`, last line `#include? "Local.xcconfig"`.
  - `Configs/Local.xcconfig.example`: `DEVELOPMENT_TEAM = XXXXXXXXXX`.
  - `Configs/Local.xcconfig`: the real team ID. Get it from the `OU=` field of `security find-certificate -c "Apple Development" -p | openssl x509 -noout -subject`.
- [x] **Step 3: Write the scaffold test.** All test files in this package start with `@testable import XCFKit`, so internal types and memberwise initializers (e.g. `Limits(maxLayers: 2)`) are usable. `testErrorEquatable`: `XCTAssertEqual(XCFError.truncated, .truncated)`; `XCTAssertNotEqual(XCFError.invalidOffset(1), .invalidOffset(2))`.
- [x] **Step 4: Verify.** Run `swift test --package-path Packages/XCFKit`. Expected: PASS (1 test).
- [x] **Step 5: Commit.** `git add -A && git commit -m "chore: scaffold repository, MIT license, XCFKit package"`. Verify first with `git status` that `Configs/Local.xcconfig` is NOT staged.

### Task 2: Spike — extensions that paint a solid color (GO/NO-GO GATE)

**Files:**
- Create: `project.yml`, `App/XCFQuickLookApp.swift`, `App/ContentView.swift`, `App/Info.plist`, `App/App.entitlements`, `ThumbnailExtension/ThumbnailProvider.swift`, `ThumbnailExtension/Info.plist`, `ThumbnailExtension/ThumbnailExtension.entitlements`, `PreviewExtension/PreviewProvider.swift`, `PreviewExtension/Info.plist`, `PreviewExtension/PreviewExtension.entitlements`, `docs/spike-results.md`

**Interfaces:**
- Consumes: `Configs/Base.xcconfig` (Task 1)
- Produces: XcodeGen scheme `XCFQuickLook` building `XCF Quick Look.app` with embedded `XCFThumbnail.appex` and `XCFPreview.appex`; the verified XCF content type identifier (recorded in `docs/spike-results.md`).

**Security flag:** none

**Does NOT cover:** notarized/quarantined install (Task 15); real XCF rendering.

- [x] **Step 1: Find GIMP's declared identifier.** Run `plutil -convert json -o - "/Applications/GIMP.app/Contents/Info.plist" | python3 -m json.tool | grep -n -i -B3 -A12 xcf`. Record the identifier in `docs/spike-results.md`, along with whether it is exported or imported and what it conforms to. If it is not `org.gimp.xcf`, use GIMP's identifier everywhere below.
- [x] **Step 2: Write `project.yml`.**
  - Project `XCFQuickLook`; `configFiles` Debug/Release → `Configs/Base.xcconfig`.
  - Local package `XCFKit: {path: Packages/XCFKit}`.
  - Target `XCFQuickLook`: type `application`, platform macOS, `PRODUCT_NAME: "XCF Quick Look"`, `PRODUCT_BUNDLE_IDENTIFIER: nl.gupbeheer.xcfquicklook`, `MARKETING_VERSION: 0.1.0`, `CURRENT_PROJECT_VERSION: 1`, sources `App`, `info.path: App/Info.plist`, entitlements `App/App.entitlements`, dependencies: both extension targets (embed) and package `XCFKit`.
  - Target `XCFThumbnail`: type `app-extension`, bundle id `nl.gupbeheer.xcfquicklook.thumbnail`, sources `ThumbnailExtension`, dependency package `XCFKit`, SDK frameworks `QuickLookThumbnailing.framework`.
  - Target `XCFPreview`: type `app-extension`, bundle id `nl.gupbeheer.xcfquicklook.preview`, sources `PreviewExtension`, dependency `XCFKit`, frameworks `Quartz.framework`.
  - Scheme `XCFQuickLook` builds all three.
- [x] **Step 3: Write the plists and entitlements (content steps).**
  - `App/Info.plist`: standard app keys plus `UTImportedTypeDeclarations` = one dict:
    - `UTTypeIdentifier` `org.gimp.xcf`
    - `UTTypeDescription` `GIMP image`
    - `UTTypeConformsTo` `[public.image, public.data]`
    - `UTTypeTagSpecification` = `{public.filename-extension: [xcf], public.mime-type: [image/x-xcf]}`
  - `ThumbnailExtension/Info.plist`: `NSExtension` = `{NSExtensionPointIdentifier: com.apple.quicklook.thumbnail, NSExtensionPrincipalClass: $(PRODUCT_MODULE_NAME).ThumbnailProvider, NSExtensionAttributes: {QLSupportedContentTypes: [org.gimp.xcf], QLThumbnailMinimumDimension: 0}}`.
  - `PreviewExtension/Info.plist`: `NSExtension` = `{NSExtensionPointIdentifier: com.apple.quicklook.preview, NSExtensionPrincipalClass: $(PRODUCT_MODULE_NAME).PreviewProvider, NSExtensionAttributes: {QLSupportedContentTypes: [org.gimp.xcf], QLSupportsSearchableItems: false, QLIsDataBasedPreview: true}}`.
  - All three `.entitlements`: `com.apple.security.app-sandbox = true`. Extensions add `com.apple.security.files.user-selected.read-only = true`.
- [x] **Step 4: Write the spike code.**
  - `ThumbnailProvider: QLThumbnailProvider`: override `provideThumbnail(for:_:)`. Reply with `QLThumbnailReply(contextSize: request.maximumSize, currentContextDrawing: { fill the bounds with systemOrange via NSColor; return true })`.
  - `PreviewProvider: QLPreviewProvider, QLPreviewingController`: implement `providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply`. Return `QLPreviewReply(dataOfContentType: .png, contentSize: CGSize(width: 512, height: 512)) { _ in <PNG of a 512×512 orange square> }`.
  - `App`: a window containing `Text("XCF Quick Look")`.
- [x] **Step 5: Build and install.** Run:
  ```bash
  xcodegen generate
  xcodebuild -scheme XCFQuickLook -configuration Debug -derivedDataPath build build
  rm -rf "/Applications/XCF Quick Look.app"
  cp -R "build/Build/Products/Debug/XCF Quick Look.app" /Applications/
  open "/Applications/XCF Quick Look.app"
  ```
  Expected: BUILD SUCCEEDED; the app window opens.
- [x] **Step 6: Verify registration.** Run `pluginkit -m -v -p com.apple.quicklook.thumbnail | grep xcfquicklook` and `pluginkit -m -v -p com.apple.quicklook.preview | grep xcfquicklook`. Expected: one line each. If missing, run `pluginkit -e use -i <bundle id>` and re-check.
- [x] **Step 7: Verify rendering.** Save any small image from GIMP as `/tmp/spike.xcf` (via `scripts/make-fixtures.sh` once Task 3 exists, or ask the user to save one). Then:
  - Run `mdls -name kMDItemContentType -name kMDItemContentTypeTree /tmp/spike.xcf`.
  - Run `qlmanage -r && qlmanage -r cache && qlmanage -t -s 256 -o /tmp /tmp/spike.xcf && qlmanage -p /tmp/spike.xcf`.

  Expected: `/tmp/spike.xcf.png` is solid orange; the preview window shows the orange square.
- [x] **Step 8: Verify Finder appearance (needs the user).** Ask the user to open `/tmp` in Finder in icon view and in gallery view. Record in `docs/spike-results.md` whether the thumbnail looks like a plain image or sits inside a document frame.
- [x] **Step 9: Repeat Steps 6–8 with GIMP uninstalled from /Applications.** Move GIMP to `~/Desktop` temporarily; run `lsregister -f "/Applications/XCF Quick Look.app"` (path: `/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister`); move GIMP back afterwards.
- [x] **Step 10: GATE.** Write `docs/spike-results.md` with GO or NO-GO per check:
  - registration
  - identifier match
  - thumbnail with and without GIMP installed
  - preview
  - Finder framing

  On any NO-GO, STOP and report to the user before continuing.
- [x] **Step 11: Commit.** `git add -A && git commit -m "spike: host app with solid-color Quick Look extensions"`

---

## Phase 1 — XCFKit core

### Task 3: GIMP fixture generator

**Files:**
- Create: `scripts/make_fixtures.py`, `scripts/make-fixtures.sh`, `Packages/XCFKit/Tests/XCFKitTests/Fixtures/*.xcf`, `.../Fixtures/*.png`, `.../Fixtures/README.md`

**Interfaces:**
- Consumes: GIMP 3 installed (Task 1)
- Produces: the fixture files named below. Each `NAME.xcf` has a `NAME.png` beside it: GIMP's export of the flattened visible image, 8-bit RGBA, with straight (non-premultiplied) alpha.

**Security flag:** none

- [x] **Step 1: Write `scripts/make-fixtures.sh`.** It finds the GIMP console binary (`ls /Applications/GIMP*.app/Contents/MacOS/`; use `gimp-console*` if present, else `gimp* -i`). It then runs the Python script headless with `--batch-interpreter=python-fu-eval -b "exec(open('scripts/make_fixtures.py').read())" -b "Gimp.quit()"`, writing into `Packages/XCFKit/Tests/XCFKitTests/Fixtures/`. Exit non-zero if any expected file is missing.
- [x] **Step 2: Write `scripts/make_fixtures.py`.** Use the GIMP 3 GI API (`gi.repository.Gimp`). Draw content only with deterministic rectangle selections + solid fills, plus linear gradient fills; no randomness. Every canvas is 150×100 unless stated, so partial tiles get exercised. Create these fixtures:

  | Name | Content |
  |---|---|
  | `rgb8-opaque` | 1 RGB layer without alpha, a gradient |
  | `rgb8-two-layers` | Opaque gradient background + RGBA layer 80×60 at offset (−20, 50), opacity 60%, red/blue rectangles with a transparent hole |
  | `rgb8-hidden` | `rgb8-two-layers` with the top layer hidden |
  | `rgb8-mask` | Top layer has a layer mask with a horizontal black→white gradient |
  | `rgb8-mask-disabled` | Same, mask apply turned off |
  | `gray8` | Grayscale image, 2 layers |
  | `indexed` | Indexed image (convert from RGB with a 16-color palette), 2 layers, top with alpha |
  | `rgb16-linear`, `rgb16-gamma`, `rgb32int-linear`, `half-linear`, `float-linear`, `float-gamma`, `double-linear` | `rgb8-two-layers` content converted to that precision |
  | `zlib` | `rgb8-two-layers` saved with zlib compression. If the GIMP API has no way to choose zlib, skip it and note this in Fixtures/README.md; Task 7's unit test covers zlib. |
  | `mode-<name>` and `mode-<name>-legacy` | Gradient backdrop + 3-color-bar top layer at 100% opacity, in that mode. One pair for each of: normal, multiply, screen, overlay, softlight, hardlight, darken, lighten, addition, subtract, difference. Overlay has no legacy variant: use `mode-overlay-legacy` = legacy mode 5. |
  | `mode-multiply-60` | `mode-multiply` with top layer opacity 60% |
  | `mode-unsupported` | Top layer in "Hue (LCH)" mode |
  | `group-basic` | A group holding 2 child layers (normal), group opacity 80% |
  | `group-nested` | A group inside a group, with a multiply child |
  | `group-mask` | A group with a layer mask |
  | `group-passthrough` | A pass-through group with a screen child |
  | `group-bottom-multiply` | A group whose bottommost child is in multiply mode |
  | `large` | 5000×4000 RGB, 2 layers of flat-color rectangles (keeps the file small). Write only `.xcf`; no PNG needed. |

- [x] **Step 3: Run and verify.** Run `scripts/make-fixtures.sh`. Expected: exit 0. For each name, `head -c 13 NAME.xcf` prints `gimp xcf ` followed by a version tag. Write `Fixtures/README.md` listing each fixture's version tag (`head -c 13 Fixtures/*.xcf`) and how to regenerate.
- [x] **Step 4: Commit.** `git add -A && git commit -m "test: GIMP-generated XCF fixtures with reference PNGs"`

### Task 4: ByteReader and Limits

**Files:**
- Create: `Packages/XCFKit/Sources/XCFKit/ByteReader.swift`, `Packages/XCFKit/Sources/XCFKit/Limits.swift`
- Test: `Packages/XCFKit/Tests/XCFKitTests/ByteReaderTests.swift`

**Interfaces:**
- Consumes: `XCFError` (Task 1)
- Produces:
  - `struct ByteReader { init(data: Data, pointerSize: Int = 4); var offset: Int; var pointerSize: Int; var count: Int; mutating func seek(to: Int) throws; mutating func skip(_ n: Int) throws; mutating func u8() throws -> UInt8; mutating func u32() throws -> UInt32; mutating func i32() throws -> Int32; mutating func f32() throws -> Float; mutating func pointer() throws -> Int; mutating func string() throws -> String; mutating func bytes(_ n: Int) throws -> Data }` (internal)
  - `public struct Limits: Sendable { public var maxDimension = 262_144; public var maxLayers = 10_000; public var maxGroupDepth = 64; public var maxWorkingBytes = 256 * 1024 * 1024; public static let `default` = Limits() }`

**Security flag:** security (all untrusted-input access goes through this type)

- [x] **Step 1: Write failing tests.**
  - `testU32BigEndian`: bytes `[0x00,0x00,0x01,0x02]` → `u32() == 258`.
  - `testI32Negative`: `[0xFF,0xFF,0xFF,0xFE]` → `-2`.
  - `testF32`: bytes of big-endian `0.5` → `0.5`.
  - `testPointer64`: pointerSize 8, bytes `[0,0,0,1,0,0,0,0]` → `4_294_967_296`.
  - `testStringEmpty`: `[0,0,0,0]` → `""`, offset 4.
  - `testString`: `[0,0,0,3,0x68,0x69,0]` → `"hi"`.
  - `testStringMissingTerminator`: `[0,0,0,2,0x68,0x69]` → throws `.corrupt`.
  - `testTruncated`: 3 bytes, `u32()` throws `.truncated`.
  - `testHugeStringLength`: length `0xFFFFFFFF` → throws `.truncated` (no allocation).
  - `testSeekOutOfRange`: `seek(to: count + 1)` throws `.invalidOffset(count + 1)`.
  - `testNegativePointer64`: high bit set → throws `.invalidOffset`.
- [x] **Step 2: Run.** `swift test --package-path Packages/XCFKit --filter ByteReaderTests`. Expected: FAIL (types missing).
- [x] **Step 3: Implement** both files. Use overflow-checked `offset + n` via `addingReportingOverflow`. A pointer that is > `Int.max` or > `count` throws `.invalidOffset`. Invalid UTF-8 decodes lossily.
- [x] **Step 4: Run tests.** Expected: PASS.
- [x] **Step 5: Commit.** `git commit -am "feat(XCFKit): bounds-checked ByteReader and limits"` (add the new files first).

### Task 5: Header, properties and test builder

**Files:**
- Create: `Packages/XCFKit/Sources/XCFKit/Model.swift`, `Packages/XCFKit/Sources/XCFKit/PropertyParser.swift`, `Packages/XCFKit/Sources/XCFKit/XCFDocument.swift`, `Packages/XCFKit/Tests/XCFKitTests/Support/XCFBuilder.swift`
- Test: `Packages/XCFKit/Tests/XCFKitTests/DocumentTests.swift`

**Interfaces:**
- Consumes: `ByteReader`, `Limits`, `XCFError` (Task 4)
- Produces:
  - `public enum BaseType: Int { case rgb = 0, gray = 1, indexed = 2 }`
  - `public struct Precision: Equatable { public let bytesPerComponent: Int; public let isFloat: Bool; public let isLinear: Bool; static func from(code: UInt32, version: Int) throws -> Precision }`
  - `public enum Compression: UInt8 { case none = 0, rle = 1, zlib = 2 }`
  - `public struct XCFDocument { public init(data: Data, limits: Limits = .default) throws; public let version: Int; public let width: Int; public let height: Int; public let baseType: BaseType; public let precision: Precision; public let compression: Compression; public let colormap: [SIMD3<UInt8>]; public internal(set) var layers: [XCFLayer]; let data: Data }`. `layers` stays empty in this task.
  - `struct PropertyList { static func parse(_ r: inout ByteReader, context: PropertyContext) throws -> [Property] }`, `enum Property` with cases used by Task 6.
  - Test helper `XCFBuilder` (see Step 1).

**Security flag:** security

**Does NOT cover:** CinePaint versions (tag `v100`+) → `.unsupportedVersion`. Versions above 26 are parsed best-effort, not rejected.

- [x] **Step 1: Write the test helper `XCFBuilder`.**
  - Init: `init(version: Int, width: Int, height: Int, baseType: BaseType = .rgb, precisionCode: UInt32? = nil, compression: Compression = .rle)`.
  - Methods:
    - `addImageProperty(type: UInt32, payload: [UInt8], declaredLength: UInt32? = nil)`
    - `addLayer(_ spec: LayerSpec)`
    - `func build() -> Data`
  - `LayerSpec` fields: `name`, `width`, `height`, `type` (`GimpImageType` 0–5), `offset (x, y)`, `opacity: UInt32 = 255`, `visible = true`, `mode: UInt32? = nil`, `extraProperties: [(UInt32, [UInt8])] = []`, `pixels: [UInt8]` (interleaved, `width*height*bpp`), `mask: [UInt8]? = nil`.
  - Behaviour:
    - Writes pointers as 4 bytes when `version < 11`, else 8 bytes.
    - Writes a precision field when `version >= 4`.
    - Writes the effect-pointer terminator when `version >= 20`.
    - Writes tiles uncompressed or RLE. For RLE, use literal runs only: opcode `256 - n` followed by `n` bytes, n ≤ 128, one stream per byte position.
    - Writes no dummy levels (hierarchy = level pointer + 0).
- [x] **Step 2: Write failing tests.**
  - `testRejectsNonXCF`: `Data("hello world!!".utf8)` throws `.notXCF`.
  - `testVersionTags`:
    - "file" → 0; "v003" → 3; "v011" → 11; "v026" → 26.
    - "v101" throws `.unsupportedVersion(101)`.
    - "vabc" throws `.corrupt`.
  - `testHeaderV0`: builder v0 100×50 rgb → width 100, height 50, `precision == 8-bit gamma int`, compression `.rle`.
  - `testPrecisionCodes`, version 12: each code in `100,150,200,250,300,350,500,550,600,650,700,750` maps to (bytes, float, linear):
    - 100: (1,F,T); 150: (1,F,F)
    - 200: (2,F,T); 250: (2,F,F)
    - 300: (4,F,T); 350: (4,F,F)
    - 500: (2,T,T); 550: (2,T,F)
    - 600: (4,T,T); 650: (4,T,F)
    - 700: (8,T,T); 750: (8,T,F)

    Also: version 4: code 0 → (1,F,F), 1 → (2,F,F), 2 → (4,F,T), 3 → (2,T,T), 4 → (4,T,T). Version 5: 400 → (2,T,T), 450 → (2,T,F), 500 → (4,T,T), 550 → (4,T,F). Unknown code 999 → `.unsupportedPrecision(999)`.
  - `testHighBitDevVersionRejected`: version 9 with code 250 throws `.unsupportedPrecision(250)` (XCF 7–11 with > 8-bit has undefined byte order).
  - `testCompressionZlib`: image property 17 payload `[2]` → `.zlib`. Payload `[3]` → `.unsupportedCompression(3)`.
  - `testColormapWrongLength`: indexed image, property 1 with `declaredLength = n + 4` (historic bug), n = 2 colors. Colormap equals the 2 colors, and parsing continues correctly to the next property.
  - `testUnknownPropertySkipped`: property type 999 with a 5-byte payload is skipped.
  - `testDuplicatePropertyLaterWins`: two compression properties `[1]`, then `[2]` → `.zlib`.
  - `testDimensionLimit`: width 300_000 throws `.limitExceeded`.
  - `testZeroDimension`: width 0 throws `.corrupt`.
- [x] **Step 3: Run.** `swift test --package-path Packages/XCFKit --filter DocumentTests`. Expected: FAIL.
- [x] **Step 4: Implement.** Header layout: 9 bytes `gimp xcf `, 4-byte version tag, `0`, then width, height, base_type, then precision (version ≥ 4). Then the image property list, then the layer pointer list (store the offsets for Task 6), then the channel list (ignored). Pointer size is 8 when version ≥ 11. Property parsing:
  - Read `type`, `length`.
  - For property IDs with fixed native payloads, read the native size and ignore `length`. Native sizes:
    - 4 bytes: 6 opacity, 33 float opacity, 8 visible, 11 apply mask, 7 mode, 35/36/37 composite mode/space/blend space
    - 1 byte: 17 compression
    - 8 bytes: 15 offsets
    - 0 bytes: 29 group item
    - `pointerSize` bytes: 5 floating selection
    - `4 + 3n` bytes: 1 colormap
  - 30 item path is a list of `length/4` uint32s.
  - Everything else: skip `length` bytes.
  - `0` ends the list.
- [x] **Step 5: Run tests.** Expected: PASS.
- [x] **Step 6: Commit.** `git add -A && git commit -m "feat(XCFKit): parse header, precision and property lists"`

### Task 6: Layer tree

**Files:**
- Modify: `Packages/XCFKit/Sources/XCFKit/Model.swift`, `Packages/XCFKit/Sources/XCFKit/XCFDocument.swift`
- Test: `Packages/XCFKit/Tests/XCFKitTests/DocumentTests.swift`

**Interfaces:**
- Consumes: `XCFDocument`, `PropertyList`, `XCFBuilder` (Task 5)
- Produces:
  - `public struct XCFHierarchy { public let width: Int; public let height: Int; public let bpp: Int; public let tileOffsets: [Int]; public let tileDataEnd: Int }`. `tileDataEnd` is the upper bound for the last tile = `min(data.count, lastTileOffset + 64*64*bpp*2)`.
  - `public struct XCFChannel { public let width: Int; public let height: Int; public let hierarchy: XCFHierarchy }`
  - `public struct XCFLayer { public let name: String; public let width: Int; public let height: Int; public let hasAlpha: Bool; public let x: Int; public let y: Int; public let opacity: Float; public let visible: Bool; public let mode: UInt32; public let compositeMode: Int32?; public let compositeSpace: Int32?; public let blendSpace: Int32?; public let isGroup: Bool; public let isFloatingSelection: Bool; public let applyMask: Bool; public let mask: XCFChannel?; public let hierarchy: XCFHierarchy?; public var children: [XCFLayer] }`
  - `XCFDocument.layers` is the root list, top-to-bottom as stored. `children` is also top-to-bottom.

**Security flag:** security

**Does NOT cover:** effects (pointer list read and ignored); channels outside masks; floating selections are parsed but flagged (the renderer skips them).

- [x] **Step 1: Write failing tests** (using `XCFBuilder`).
  - `testSingleLayerProperties`: layer "bg" 10×8, type 1, offset (−3, 4), opacity 128, mode 28, visible.
    - x == −3, y == 4, opacity ≈ 128/255 (±0.001), mode 28, `hasAlpha`.
    - `hierarchy.tileOffsets.count == 1`.
  - `testFloatOpacityWins`: opacity 128 followed by float opacity 0.25 → opacity 0.25.
  - `testDefaultsWhenPropertiesMissing`: no visible/opacity/offsets/mode properties → visible true, opacity 1, (0,0), mode 0.
  - `testTileCount`: layer 150×100 → 3 × 2 = 6 tile offsets.
  - `testMaskParsed`: layer with mask → `mask?.width == layer.width`, `applyMask == true`.
  - `testGroupTree`: layers in file order:
    - G (group, item path [0])
    - A (item path [0,0])
    - B (item path [0,1])
    - C (item path [1])

    Expected: roots == [G, C]; G.children names == [A, B].
  - `testOrphanItemPathBecomesRoot`: child path [5,0] with no matching parent → appears in roots.
  - `testGroupDepthLimit`: 65-deep nesting throws `.limitExceeded`.
  - `testLayerCountLimit`: with `Limits(maxLayers: 2)`, a file with 3 layers throws `.limitExceeded`.
  - `testV20EffectListSkipped`: version 20 layer with effect-list terminator parses; the next layer parses.
  - `testLayerPointerPastEnd`: layer pointer = data.count + 10 throws `.invalidOffset`.
  - `testHierarchyBppMismatch`: hierarchy bpp 3 for an RGBA 8-bit layer throws `.corrupt`.
  - `testFixturesParse`: every `Fixtures/*.xcf` parses without throwing. `rgb8-two-layers` has 2 roots with the top layer at offset (−20, 50); `group-nested` contains a group inside a group.
- [x] **Step 2: Run** `swift test --package-path Packages/XCFKit --filter DocumentTests`. Expected: the new tests FAIL.
- [x] **Step 3: Implement.**
  - Layer struct: width, height, type, name, properties, hptr, mptr; then the effect pointers until 0 when version ≥ 20.
  - Channel (mask) struct: width, height, name, properties, hptr.
  - Hierarchy: width, height, bpp, level pointer (ignore the dummy levels).
  - Level: width, height, tile pointers until 0. Tile count must equal `ceil(w/64)*ceil(h/64)`; otherwise throw `.corrupt`.
  - Expected bpp = components (`rgb` 3, `gray` 1, `indexed` 1, +1 if alpha) × `bytesPerComponent` (indexed is always 1 byte per component).
  - Tree building algorithm:

  ```
  for each layer in file order with itemPath p (empty if no PROP_ITEM_PATH):
      parentKey = p.dropLast()
      if p.isEmpty or no group exists with key parentKey: append to roots
      else: append to children of group[parentKey]
      if layer.isGroup: register group[p] = layer
  ```

  Store groups in a dictionary keyed by `[UInt32]`, holding indices into a flat array. Assemble the nested structs at the end. Depth = `p.count`, checked against `maxGroupDepth`.
- [x] **Step 4: Run tests.** Expected: PASS.
- [x] **Step 5: Commit.** `git add -A && git commit -m "feat(XCFKit): parse layers, masks, hierarchies and group tree"`

### Task 7: Tile decoding

**Files:**
- Create: `Packages/XCFKit/Sources/XCFKit/TileDecoder.swift`
- Test: `Packages/XCFKit/Tests/XCFKitTests/TileDecoderTests.swift`

**Interfaces:**
- Consumes: `XCFDocument`, `XCFHierarchy`, `Compression` (Tasks 5–6)
- Produces:
  - `struct TileRect { let x: Int; let y: Int; let width: Int; let height: Int }`
  - `func tileRect(index: Int, hierarchy: XCFHierarchy) -> TileRect` (origin relative to the layer)
  - `func decodeTile(index: Int, hierarchy: XCFHierarchy, in document: XCFDocument) throws -> [UInt8]`. Returns exactly `width*height*bpp` bytes, pixel-interleaved, big-endian components.

**Security flag:** security

- [x] **Step 1: Write failing tests.**
  - `testTileRects`: 150×100 → index 2 = (128, 0, 22, 64); index 5 = (128, 64, 22, 36).
  - `testRLEShortRun`: bpp 1, 4 px, stream `[3, 0x7F]` → `[0x7F ×4]`.
  - `testRLELongRun`: bpp 1, 300 px (a 20×15 tile): `[127, 0x01, 0x2C, 0x09]` → 300 × `0x09`.
  - `testRLELiteralShort`: `[254, 1, 2]` → `[1, 2]`.
  - `testRLELiteralLong`: `[128, 0, 3, 7, 8, 9]` → `[7, 8, 9]`.
  - `testRLEPlanarToInterleaved`: bpp 2, 2 px, streams `[1, 0xAA]` + `[1, 0xBB]` → `[0xAA, 0xBB, 0xAA, 0xBB]`.
  - `testRLEOverrun`: a run longer than the remaining pixels throws `.corrupt`.
  - `testRLETruncated`: stream ends early → `.truncated`.
  - `testZlib`: compress 64×64×4 known bytes with `compress2` in the test, then decode → equal.
  - `testZlibWrongSize`: decompressed length ≠ expected → `.corrupt`.
  - `testRaw`: uncompressed tile → identical bytes.
  - `testFixtureTileDecodes`: decode all tiles of every layer in `rgb8-two-layers` and `float-linear` without throwing.
- [x] **Step 2: Run** `swift test --package-path Packages/XCFKit --filter TileDecoderTests`. Expected: FAIL.
- [x] **Step 3: Implement.**
  - Encoded tile bounds: `[offset_i, offset_{i+1})`, or `[offset_last, tileDataEnd)` for the last tile.
  - RLE: per-byte-plane streams as in the spec (opcodes 0–126, 127, 128, 129–255); write into an interleaved output at `pixel*bpp + plane`.
  - zlib: `uncompress` from `libz` into a buffer of the exact expected size; require `Z_OK` and an exact length.
  - Raw: copy `w*h*bpp` bytes.
- [x] **Step 4: Run tests.** Expected: PASS.
- [x] **Step 5: Commit.** `git add -A && git commit -m "feat(XCFKit): raw, RLE and zlib tile decoding"`

### Task 8: Pixel conversion and color spaces

**Files:**
- Create: `Packages/XCFKit/Sources/XCFKit/ColorSpace.swift`, `Packages/XCFKit/Sources/XCFKit/PixelFormat.swift`
- Test: `Packages/XCFKit/Tests/XCFKitTests/PixelFormatTests.swift`

**Interfaces:**
- Consumes: `Precision`, `BaseType`, `XCFDocument.colormap` (Task 5)
- Produces:
  - `func srgbToLinear(_ v: Float) -> Float`, `func linearToSrgb(_ v: Float) -> Float` (the piecewise sRGB curve: 0.04045 / 12.92 / 2.4 / 1.055 / 0.055 / 0.0031308)
  - `func halfToFloat(_ bits: UInt16) -> Float`
  - `struct PixelLayout { let baseType: BaseType; let precision: Precision; let hasAlpha: Bool; var bpp: Int }`
  - `func convertToLinearRGBA(_ bytes: [UInt8], pixelCount: Int, layout: PixelLayout, colormap: [SIMD3<UInt8>]) -> [SIMD4<Float>]`: linear-light RGB, straight alpha in 0…1; missing alpha = 1.
  - `func convertMask(_ bytes: [UInt8], pixelCount: Int, precision: Precision) -> [Float]`: normalized 0…1, no transfer curve applied.

**Security flag:** none

- [x] **Step 1: Write failing tests.**
  - `testSrgbRoundTrip`: for v in stride(0, 1, 0.05), `linearToSrgb(srgbToLinear(v))` ≈ v (±1e-5); `srgbToLinear(0.5)` ≈ 0.214041 (±1e-5).
  - `testHalf`:
    - 0x3C00 → 1.0; 0xC000 → −2.0; 0x7BFF → 65504
    - 0x0001 → 5.9604645e-8; 0x7C00 → +inf
  - `testRGB8Gamma`: `[255, 128, 0, 255]` RGBA 8-bit gamma → (1, srgbToLinear(128/255), 0, 1).
  - `testRGB16Linear`: big-endian `0x8000` per channel, no alpha → each ≈ 32768/65535, alpha 1.
  - `testRGB32IntGamma`: `0xFFFFFFFF` → 1.0 after the curve.
  - `testFloatLinear`: big-endian `0.25` float → 0.25.
  - `testDoubleGamma`: big-endian double `0.5` → `srgbToLinear(0.5)`.
  - `testGrayAlpha8`: `[64, 255]` → (l, l, l, 1) with l = srgbToLinear(64/255).
  - `testIndexedAlphaThreshold`: colormap `[(255,0,0)]`, pixels `[0, 127]` → alpha 0; `[0, 128]` → (1, 0, 0, 1).
  - `testIndexedOutOfRange`: index 5 with a 1-entry colormap → (0, 0, 0, 1).
  - `testMask16`: `0xFFFF` → 1.0; `0x0000` → 0.0.
- [x] **Step 2: Run** `swift test --package-path Packages/XCFKit --filter PixelFormatTests`. Expected: FAIL.
- [x] **Step 3: Implement.** Component decode by `bytesPerComponent` and `isFloat`: uint8/16/32 normalized by the max value; half via `halfToFloat`; float32/float64 from big-endian bit patterns. Apply `srgbToLinear` to color components when `!isLinear`; never to alpha. Use a 256-entry lookup table for the 8-bit gamma path.
- [x] **Step 4: Run tests.** Expected: PASS.
- [x] **Step 5: Commit.** `git add -A && git commit -m "feat(XCFKit): pixel format conversion for all precisions"`

### Task 9: Renderer — Normal mode with downsampling

**Files:**
- Create: `Packages/XCFKit/Sources/XCFKit/Renderer.swift`, `Packages/XCFKit/Tests/XCFKitTests/Support/ImageCompare.swift`
- Test: `Packages/XCFKit/Tests/XCFKitTests/RendererTests.swift`, `Packages/XCFKit/Tests/XCFKitTests/FixtureTests.swift`

**Interfaces:**
- Consumes: `XCFDocument`, `XCFLayer`, `decodeTile`, `tileRect`, `convertToLinearRGBA`, `convertMask`, `linearToSrgb`, `Limits`
- Produces:
  - `public struct RenderedImage { public let width: Int; public let height: Int; public let pixels: [SIMD4<Float>] }`: straight alpha, sRGB-encoded (perceptual) 0…1.
  - `public struct XCFRenderer { public init(document: XCFDocument, limits: Limits = .default); public func targetSize(maxPixelSize: Int) -> (width: Int, height: Int); public func renderPixels(maxPixelSize: Int) throws -> RenderedImage; public func render(maxPixelSize: Int) throws -> CGImage }`
  - `CGImage` output: 8-bit RGBA, `premultipliedLast`, sRGB color space.
  - Internal hook for Task 10: `func compositeLayer(_ layerBuf: LayerBuffer, onto canvas: inout [SIMD4<Float>], layer: XCFLayer, isBottommost: Bool)`. In this task it only does the Normal-mode union.
  - Test helper `ImageCompare.compare(_ a: RenderedImage, referencePNG: URL) -> (mae: Double, maxDelta: Int)`. It compares 8-bit RGBA and ignores RGB where both alphas are 0.

**Security flag:** none

**Does NOT cover:** blend modes other than Normal; groups (rendered as Normal layers in this task: children composited into their own buffer); masks on groups (Task 11).

- [x] **Step 1: Write failing tests.**
  - `testTargetSize`:
    - 4000×2000 at max 1024 → (1024, 512)
    - 100×50 at 1024 → (100, 50) (never upscale)
    - 20000×3 at 256 → (256, 1)
  - `testWorkingBytesShrink`: `Limits(maxWorkingBytes: 1_000_000)` on 1000×1000 at max 1000 → the target shrinks (by repeated ×0.75) until `(2 + maxDepth) * w * h * 16 ≤ 1_000_000`.
  - `testHiddenLayerIgnored`: builder 2×1 with an opaque red bg and a hidden green top layer → pixels red.
  - `testOpacity`: white bg + black top at opacity 128 → value ≈ `linearToSrgb(0.5 * srgbToLinear(1))` composited in the layer's composite space. With no composite props on a legacy mode the space is perceptual, so the expected value is ≈ 0.498 (±0.01).
  - `testOffsetsClip`: top layer at (−1, 0) of width 2 over a 2×1 canvas covers only pixel 0.
  - `testOffCanvasAndZeroSizeLayersSkipped`: a layer at (500, 500) and a 0×5 layer → render succeeds, equals background.
  - `testNoVisibleLayersTransparent`: all hidden → every pixel alpha 0; no layers → same.
  - `testMaskApplied`: mask bytes `[0, 255]` on a 2×1 black layer over white → pixel 0 white, pixel 1 black.
  - `testMaskDisabled`: `applyMask == false` → both black.
  - `testDownsampleAverage`: 2×2 canvas, 1 layer: pixels opaque white, opaque black, transparent, transparent; at maxPixelSize 1 → alpha 0.5, color white/black average in linear light (premultiplied average).
  - `FixtureTests` (full size = canvas size, compare to `NAME.png`; pass at MAE ≤ 0.5 and maxDelta ≤ 3):
    - `rgb8-opaque`, `rgb8-two-layers`, `rgb8-hidden`, `rgb8-mask`, `rgb8-mask-disabled`
    - `gray8`, `indexed`, `zlib` (if present)
    - every precision fixture
    - `mode-normal`, `mode-normal-legacy`
- [x] **Step 2: Run** `swift test --package-path Packages/XCFKit --filter "RendererTests|FixtureTests"`. Expected: FAIL.
- [x] **Step 3: Implement.**
  - Target size: fit within `maxPixelSize`, never upscale, minimum 1 per side, then apply the working-bytes shrink.
  - Canvas buffer: `[SIMD4<Float>]` of the target size, linear light, premultiplied while accumulating, transparent at start.
  - Per layer, bottom to top; skip hidden, floating-selection, zero-size and fully off-canvas layers.
  - Downsampling, for each tile:

  ```
  sx = Double(targetW) / canvasW ; sy = Double(targetH) / canvasH
  colCount[tx] = number of canvas columns cx in 0..<canvasW with Int(Double(cx) * sx) == tx   (precomputed; same for rows)
  for each layer pixel (lx, ly) in the tile:
      cx = layer.x + lx ; cy = layer.y + ly ; skip if outside canvas
      tx = Int(Double(cx) * sx) ; ty = Int(Double(cy) * sy)
      p = linear RGBA ; a = p.a * maskValue (if mask applied)
      acc[tx,ty] += SIMD4(p.rgb * a, a)
  layer target pixel = acc / Float(colCount[tx] * rowCount[ty])   // premultiplied, transparent where the layer is absent
  ```

  The layer buffer only covers the layer's target-space bounding box. Each mask tile is decoded alongside the matching layer tile; both use the same tile grid because the mask has the same dimensions.
  - Target size rule: `scale = min(1, Double(maxPixelSize) / Double(max(W, H)))`, `w = max(1, Int((Double(W) * scale).rounded()))`, same for h.
  - Compositing (Normal only in this task): un-premultiply the layer pixel and multiply its alpha by `layer.opacity`. Convert backdrop and layer color into the composite space: linear when `abs(layer.compositeSpace ?? 2) == 1`, otherwise perceptual (sRGB curve). Composite with union: `oa = la + ia − la·ia; out = oa > 0 ? (la·b + ia·(1−la)·a) / oa : 0`. Convert back to linear. Task 10 later replaces this with the general mode/composite dispatch.
  - Output: convert the canvas to straight alpha and apply `linearToSrgb` → `RenderedImage`. `render` packs it into an 8-bit premultiplied `CGImage`.
- [x] **Step 4: Run tests.** Expected: PASS. If a precision fixture fails only on the linear-vs-perceptual compositing of a semi-transparent layer, check `PROP_COMPOSITE_SPACE` handling before loosening any tolerance.
- [x] **Step 5: Commit.** `git add -A && git commit -m "feat(XCFKit): downsampling renderer with Normal compositing"`

### Task 10: Blend modes, composite modes and spaces

**Files:**
- Create: `Packages/XCFKit/Sources/XCFKit/BlendModes.swift`
- Modify: `Packages/XCFKit/Sources/XCFKit/Renderer.swift`
- Test: `Packages/XCFKit/Tests/XCFKitTests/BlendModeTests.swift`, `Packages/XCFKit/Tests/XCFKitTests/FixtureTests.swift`

**Interfaces:**
- Consumes: `compositeLayer(...)` hook, `srgbToLinear`, `linearToSrgb` (Tasks 8–9)
- Produces:
  - `enum BlendFunction { case normal, multiply, screen, overlay, softLight, hardLight, darken, lighten, addition, subtract, difference }`
  - `struct ResolvedMode { let blend: BlendFunction; let isLegacy: Bool; let composite: CompositeMode; let blendSpace: Space; let compositeSpace: Space }`
  - `enum CompositeMode { case union, clipToBackdrop, clipToLayer, intersection }`
  - `enum Space { case linear, perceptual }`
  - `func resolveMode(layer: XCFLayer, isBottommost: Bool) -> ResolvedMode`
  - `func blend(_ f: BlendFunction, backdrop a: Float, layer b: Float) -> Float`
  - `func composite(_ m: CompositeMode, backdrop: SIMD4<Float>, layer: SIMD4<Float>, blended: SIMD3<Float>) -> SIMD4<Float>`: straight alpha in, straight alpha out, with `layer.w` already including opacity and mask.

**Security flag:** none

**Does NOT cover:** modes outside the common set (fall back to Normal); LAB space (treated as perceptual); "from color profile" space (treated as perceptual, sRGB assumed); Dissolve (rendered as Normal).

- [ ] **Step 1: Write failing tests.**
  - `testModeMapping`:
    - normal: 0, 28; 1 → normal (dissolve fallback); 2, 29 (behind) → normal
    - multiply: 3, 30; screen: 4, 31
    - softLight: 5, 19, 45; overlay: 23
    - difference: 6, 32; addition: 7, 33; subtract: 8, 34
    - darken: 9, 35; lighten: 10, 36; hardLight: 18, 44
    - 24 (Hue LCH) → normal; 61 (pass-through) → normal
    - isLegacy true for 0…22
  - `testBlendFormulas`, with a = 0.6, b = 0.3:
    - multiply 0.18; screen 0.72; difference 0.3; addition 0.9; subtract 0.3; darken 0.3; lighten 0.6
    - overlay: a ≥ 0.5 → 1 − 2(1−a)(1−b) = 0.44
    - softLight: (1−a)·ab + a·(a+b−ab) = 0.072 + 0.432 = 0.504
    - hardLight: b ≤ 0.5 → 2ab = 0.36; with b = 0.8: 1 − (1−a)(1−2(b−0.5)) = 0.84
  - `testCompositeModes`, with backdrop (rgb 0.2, α 0.5), layer (rgb 0.8, α 0.4), blended 0.5:
    - union α = 0.7, rgb = (0.4·0.5·0.8 + 0.5·0.6·0.2 + 0.4·0.5·0.5)/0.7 = 0.4571
    - clipToBackdrop α = 0.5, rgb = 0.4·0.5 + 0.6·0.2 = 0.32
    - clipToLayer α = 0.4, rgb = 0.5·0.5 + 0.5·0.8 = 0.65
    - intersection α = 0.2, rgb = 0.5
  - `testCompositeZeroAlpha`: union with both alphas 0 → (0,0,0,0) without NaN.
  - `testStoredPropsWin`: layer mode 30, compositeMode −2, compositeSpace −1, blendSpace −1 → clipToBackdrop, linear, linear.
  - `testLegacyDefaultsWithoutProps`: mode 3, no props → clipToBackdrop, perceptual, perceptual. Mode 0, no props → union, perceptual.
  - `testBottommostForcedNormal`: `resolveMode(mode 30, isBottommost: true).blend == .normal`. Mode 1 is unaffected (stays normal via fallback).
  - `testSpaceCodes`: abs values 1 → linear; 2, 3, 4 → perceptual.
  - `FixtureTests` at MAE ≤ 2.0 and maxDelta ≤ 16:
    - every `mode-*` fixture except `mode-unsupported`
    - `mode-multiply-60`
    - `mode-unsupported` is only checked to render without throwing
- [ ] **Step 2: Run** `swift test --package-path Packages/XCFKit --filter "BlendModeTests|FixtureTests"`. Expected: FAIL.
- [ ] **Step 3: Implement.** Composite formulas (la = layer alpha × opacity × mask, ia = backdrop alpha, a = backdrop color, b = layer color, c = blend result; all straight alpha):

  ```
  union:          oa = la + ia - la*ia ;  out = oa > 0 ? (la*(1-ia)*b + ia*(1-la)*a + la*ia*c) / oa : 0
  clipToBackdrop: oa = ia              ;  out = la*c + (1-la)*a
  clipToLayer:    oa = la              ;  out = ia*c + (1-ia)*b
  intersection:   oa = ia*la           ;  out = c
  ```

  Per pixel:
  1. Convert a and b from canvas linear into the blend space; compute c per channel.
  2. Convert c, a and b into the composite space and composite.
  3. Convert the result back to linear for the canvas.
  4. Clamp blend results to 0…1 for legacy modes; clamp the final canvas to 0…1.
  5. `isBottommost` = this layer is the lowest visible layer of the root stack.
- [ ] **Step 4: Run tests.** Expected: PASS.

  If a legacy fixture fails while its non-legacy twin passes: dump `compositeMode/space` from the fixture (they are stored) and check the space conversion order before changing any formula. If a formula still disagrees with GIMP, adjust it only to match the GIMP reference PNGs, and record the deviation in a comment citing the fixture name.
- [ ] **Step 5: Commit.** `git add -A && git commit -m "feat(XCFKit): common blend modes, composite modes and spaces"`

### Task 11: Layer groups

**Files:**
- Modify: `Packages/XCFKit/Sources/XCFKit/Renderer.swift`
- Test: `Packages/XCFKit/Tests/XCFKitTests/RendererTests.swift`, `Packages/XCFKit/Tests/XCFKitTests/FixtureTests.swift`

**Interfaces:**
- Consumes: `XCFLayer.children`, `resolveMode`, `composite`, `blend` (Tasks 6, 10)
- Produces: nothing new (`renderPixels` now handles groups)

**Security flag:** none

**Does NOT cover:** true pass-through semantics (a pass-through group renders as a Normal-mode isolated group).

- [ ] **Step 1: Write failing tests.**
  - `testGroupOpacityAppliesOnce`: a group at opacity 0.5 holding one opaque black child, over white → mid-gray (≈ 0.5 alpha mix in the group's composite space), not 0.25.
  - `testHiddenGroupHidesChildren`.
  - `testGroupMask`: a group mask `[0, 255]` behaves like a layer mask on the group result.
  - `testNestedDepthRecursion`: a 3-deep group renders.
  - `FixtureTests` at MAE ≤ 2.0 / maxDelta ≤ 16: `group-basic`, `group-nested`, `group-mask`, `group-bottom-multiply`.
  - `group-passthrough`: compare at MAE ≤ 6.0 / maxDelta ≤ 64. Pass-through is a documented approximation; the test asserts only that it is close.
- [ ] **Step 2: Run** `swift test --package-path Packages/XCFKit --filter "RendererTests|FixtureTests"`. Expected: the new tests FAIL.
- [ ] **Step 3: Implement.**
  - A group renders its children (bottom-to-top, recursively) into a fresh transparent target-size buffer using the same compositing.
  - The result is then treated as the group's layer buffer: apply the group mask (mask positioned at the group's offsets and size), the group opacity and the group mode.
  - If `group-bottom-multiply` fails, apply the bottommost-forced-Normal rule per stack (each group too) instead of root-only, and keep whichever matches the fixture.
- [ ] **Step 4: Run tests.** Expected: PASS.
- [ ] **Step 5: Commit.** `git add -A && git commit -m "feat(XCFKit): render nested layer groups and group masks"`

### Task 12: Robustness and performance

**Files:**
- Create: `Packages/XCFKit/Tests/XCFKitTests/RobustnessTests.swift`
- Modify: any `XCFKit` source file where a test exposes a crash

**Interfaces:**
- Consumes: `XCFDocument`, `XCFRenderer`
- Produces: nothing new

**Security flag:** security

- [ ] **Step 1: Write the tests.**
  - `testTruncationNeverCrashes`: for each fixture except `large`, for every prefix length in `stride(from: 0, to: count, by: max(1, count/200))`, `try? XCFRenderer(document: XCFDocument(data: prefix)).renderPixels(maxPixelSize: 64)` returns or throws.
  - `testMutationFuzz`: seeded generator (`SplitMix64(seed: 0xC0FFEE)`), 2,000 iterations over the fixtures except `large`. Each iteration flips 1–8 random bytes, then parses + renders at 64 px inside `try?`. Must complete.
  - `testHugeDeclaredDimensions`: the builder sets a 200_000×200_000 canvas with one 1×1 layer → parse OK, render at 256 completes in < 1 s.
  - `testLargeFixturePerformance`: `large.xcf` at maxPixelSize 512 completes in < 3 s (Release: run with `-c release`). Use `measure(metrics: [XCTMemoryMetric(), XCTClockMetric()])` for reporting.
- [ ] **Step 2: Run** `swift test --package-path Packages/XCFKit -c release -Xswiftc -enable-testing --filter RobustnessTests`. Expected: PASS. Any crash (trap) is a bug: fix it in source with a throwing check. Add the failing input as a named regression test in `RobustnessTests` before fixing.
- [ ] **Step 3: Run the full suite.** `swift test --package-path Packages/XCFKit`. Expected: all PASS.
- [ ] **Step 4: Commit.** `git add -A && git commit -m "test(XCFKit): truncation and mutation fuzzing, performance budget"`

---

## Phase 2 — App and extensions

### Task 13: Wire XCFKit into the extensions

**Files:**
- Create: `Packages/XCFKit/Sources/XCFKit/QuickLookSupport.swift`
- Modify: `ThumbnailExtension/ThumbnailProvider.swift`, `PreviewExtension/PreviewProvider.swift`
- Test: `Packages/XCFKit/Tests/XCFKitTests/RendererTests.swift`

**Interfaces:**
- Consumes: `XCFDocument`, `XCFRenderer` (Tasks 5–11)
- Produces:
  - `public enum XCFQuickLook { public static func image(contentsOf url: URL, maxPixelSize: Int) throws -> CGImage; public static func pngData(_ image: CGImage) throws -> Data }`. `image` reads with `Data(contentsOf:options: .mappedIfSafe)`.

**Security flag:** none

- [ ] **Step 1: Write failing tests.**
  - `testImageFromURL`: the `rgb8-two-layers` fixture URL at 64 → a CGImage 64×43 (aspect-fit of 150×100).
  - `testPNGData`: the output begins with the bytes `89 50 4E 47`.
  - `testMissingFileThrows`: a nonexistent URL throws.
- [ ] **Step 2: Run** `swift test --package-path Packages/XCFKit --filter RendererTests`. Expected: FAIL. Then implement `QuickLookSupport.swift` (PNG via `CGImageDestinationCreateWithData`, type `public.png`) and re-run. Expected: PASS.
- [ ] **Step 3: Implement the extensions.**
  - Thumbnail:
    - `maxPixelSize = Int(max(request.maximumSize.width, request.maximumSize.height) * request.scale)`
    - Render with `XCFQuickLook.image`.
    - `contextSize` = the image size aspect-fit into `request.maximumSize` (points).
    - Reply with `QLThumbnailReply(contextSize:currentContextDrawing:)`, drawing the CGImage into the context bounds.
    - On error call `handler(nil, error)`.
  - Preview:
    - Render at 2048.
    - `QLPreviewReply(dataOfContentType: .png, contentSize: CGSize(width: image.width, height: image.height)) { _ in try XCFQuickLook.pngData(image) }`
- [ ] **Step 4: Build, install and verify end-to-end.**
  ```bash
  xcodegen generate
  xcodebuild -scheme XCFQuickLook -configuration Debug -derivedDataPath build build
  rm -rf "/Applications/XCF Quick Look.app"
  cp -R "build/Build/Products/Debug/XCF Quick Look.app" /Applications/
  open "/Applications/XCF Quick Look.app"
  qlmanage -r && qlmanage -r cache
  for f in rgb8-two-layers mode-multiply group-nested float-linear indexed; do
    qlmanage -t -s 512 -o build/ql "Packages/XCFKit/Tests/XCFKitTests/Fixtures/$f.xcf"; done
  qlmanage -p Packages/XCFKit/Tests/XCFKitTests/Fixtures/rgb8-two-layers.xcf
  ```
  Expected: 5 PNGs in `build/ql/` that match the reference PNGs when you look at them; the preview window shows the image.
- [ ] **Step 5: Corrupt-file check.** Run `head -c 200 Fixtures/rgb8-two-layers.xcf > /tmp/broken.xcf; qlmanage -t -o build/ql /tmp/broken.xcf`. Expected: no thumbnail produced, no crash report in `~/Library/Logs/DiagnosticReports/` mentioning `XCFThumbnail`.
- [ ] **Step 6: Commit.** `git add -A && git commit -m "feat: render XCF files in Quick Look thumbnail and preview extensions"`

### Task 14: Host app UI and icon

**Files:**
- Modify: `App/ContentView.swift`, `App/XCFQuickLookApp.swift`
- Create: `scripts/make-icon.swift`, `App/Assets.xcassets/AppIcon.appiconset/*`

**Interfaces:**
- Consumes: the Task 13 build
- Produces: nothing new

**Security flag:** none

- [ ] **Step 1: Write the UI (content step).** A single window, about 480 wide. Contents:
  - The app icon and the title "XCF Quick Look".
  - Text: "Adds Finder thumbnails and Quick Look previews for GIMP .xcf files."
  - A status row:
    - If `Bundle.main.bundlePath` does not start with `/Applications/`: a warning "Move XCF Quick Look to the Applications folder, then open it once."
    - Otherwise: "Installed. Select an .xcf file in Finder and press Space."
  - A section "Previews not showing?" with the steps "Open System Settings → General → Login Items & Extensions → Quick Look and enable XCF Quick Look", plus a button "Open Extensions Settings" that opens `x-apple.systempreferences:com.apple.ExtensionsPreferences`.
  - A footer link "Source code & help" → `https://github.com/GUP-SO/xcf-quicklook`, and the version from `CFBundleShortVersionString`.
- [ ] **Step 2: Make the icon.** `scripts/make-icon.swift` draws, using CoreGraphics:
  - A rounded-square canvas-colored background.
  - A stack of three offset translucent "layer" rectangles (orange, teal, slate).
  - The text "XCF" in bold.

  It writes 16, 32, 64, 128, 256, 512 and 1024 px PNGs plus `Contents.json` into the appiconset. No GIMP logo or Wilber. Run `swift scripts/make-icon.swift App/Assets.xcassets/AppIcon.appiconset`.
- [ ] **Step 3: Build and check.** `xcodegen generate && xcodebuild -scheme XCFQuickLook -configuration Debug -derivedDataPath build build`. Expected: BUILD SUCCEEDED. Install it, open it, and screenshot the window (`screencapture -l` or ask the user) for README use.
- [ ] **Step 4: Commit.** `git add -A && git commit -m "feat: host app with setup instructions and app icon"`

---

## Phase 3 — Release and findability

### Task 15: CI and release pipeline

**Files:**
- Create: `.github/workflows/ci.yml`, `scripts/release.sh`, `ExportOptions.plist`

**Interfaces:**
- Consumes: scheme `XCFQuickLook`; `MARKETING_VERSION` in `project.yml`
- Produces: `scripts/release.sh <version>` → `build/release/XCF-Quick-Look-<version>.zip`, `.dmg`, a GitHub release `v<version>`, and an updated `Casks/xcf-quicklook.rb` in `GUP-SO/homebrew-tap`.

**Security flag:** security (signing and notarization credentials)

- [ ] **Step 1: Write `ci.yml`.**
  - Triggers: push + pull_request.
  - Job on `macos-15`:
    1. checkout
    2. `swift test --package-path Packages/XCFKit`
    3. `brew install xcodegen`
    4. `xcodegen generate`
    5. `xcodebuild -scheme XCFQuickLook -configuration Release -derivedDataPath build CODE_SIGNING_ALLOWED=NO build`
- [ ] **Step 2: Write `ExportOptions.plist`.** `method` = `developer-id`, `signingStyle` = `automatic`; omit `teamID` (it comes from `Local.xcconfig` via the archive).
- [ ] **Step 3: Write `scripts/release.sh`** (`set -euo pipefail`). Steps:
  1. Require arg `VERSION` matching `^[0-9]+\.[0-9]+\.[0-9]+$` and equal to `MARKETING_VERSION` in `project.yml`.
  2. Require a clean git tree and the current branch `main`.
  3. Require the Developer ID identity: `security find-identity -v -p codesigning | grep -q "Developer ID Application"`. On failure, print instructions: Xcode → Settings → Accounts → Manage Certificates → + → Developer ID Application.
  4. `swift test --package-path Packages/XCFKit`
  5. `xcodegen generate`
  6. `xcodebuild archive -scheme XCFQuickLook -configuration Release -archivePath build/release/XCFQuickLook.xcarchive`
  7. `xcodebuild -exportArchive -archivePath … -exportOptionsPlist ExportOptions.plist -exportPath build/release/export`
  8. `codesign --verify --deep --strict "build/release/export/XCF Quick Look.app"`
  9. `ditto -c -k --keepParent "…app" build/release/notarize.zip`
  10. `xcrun notarytool submit build/release/notarize.zip --keychain-profile xcf-quicklook-notary --wait`
  11. `xcrun stapler staple "…app"`
  12. `ditto -c -k --keepParent "…app" "build/release/XCF-Quick-Look-$VERSION.zip"`
  13. `hdiutil create -volname "XCF Quick Look" -srcfolder "…app" -ov -format UDZO "build/release/XCF-Quick-Look-$VERSION.dmg"`
  14. Notarize and staple the dmg (same two commands).
  15. `spctl -a -vv -t install "…app"` must print `accepted` and `source=Notarized Developer ID`.
  16. `SHA=$(shasum -a 256 …zip | cut -d' ' -f1)`
  17. Pause: print a summary, then `read -p "Publish v$VERSION to GitHub and update the Homebrew tap? [y/N]"`. Exit unless `y`.
  18. `git tag v$VERSION && git push origin v$VERSION`
  19. `gh release create v$VERSION <zip> <dmg> --repo GUP-SO/xcf-quicklook --title "XCF Quick Look $VERSION" --generate-notes`
  20. Clone `GUP-SO/homebrew-tap` into `build/tap`, write `Casks/xcf-quicklook.rb` from the template below with VERSION/SHA, then commit "xcf-quicklook $VERSION" and push.

  Cask template (content step):
  ```ruby
  cask "xcf-quicklook" do
    version "VERSION"
    sha256 "SHA"
    url "https://github.com/GUP-SO/xcf-quicklook/releases/download/v#{version}/XCF-Quick-Look-#{version}.zip"
    name "XCF Quick Look"
    desc "Quick Look previews and Finder thumbnails for GIMP XCF files"
    homepage "https://github.com/GUP-SO/xcf-quicklook"
    depends_on macos: ">= :ventura"
    app "XCF Quick Look.app"
    zap trash: "~/Library/Containers/nl.gupbeheer.xcfquicklook*"
  end
  ```
- [ ] **Step 4: One-time credentials (user action).** Ask the user to:
  1. Create the Developer ID Application certificate in Xcode.
  2. Run `! xcrun notarytool store-credentials xcf-quicklook-notary --apple-id <their Apple ID> --team-id <team id>`, entering an app-specific password from appleid.apple.com.

  Verify: `security find-identity -v -p codesigning` lists "Developer ID Application"; `xcrun notarytool history --keychain-profile xcf-quicklook-notary` succeeds.
- [ ] **Step 5: Dry run up to the publish prompt.** Run `scripts/release.sh 0.1.0` and answer `N` at the prompt. Expected: `spctl` reports `accepted … Notarized Developer ID`; zip and dmg exist.
- [ ] **Step 6: Quarantine test.** Run `xattr -w com.apple.quarantine "0081;$(printf %x $(date +%s));Safari;" build/release/XCF-Quick-Look-0.1.0.zip`, unzip with `ditto -x -k` into `/Applications` (replacing the dev build), open the app once, then run `qlmanage -r && qlmanage -r cache && qlmanage -t -s 512 -o build/ql Packages/XCFKit/Tests/XCFKitTests/Fixtures/rgb8-two-layers.xcf`. Expected: `build/ql/rgb8-two-layers.xcf.png` is produced and shows the image.
- [ ] **Step 7: Commit.** `git add -A && git commit -m "build: CI workflow and notarized release script"`

### Task 16: README, publish and announce

**Files:**
- Modify: `README.md`
- Create: `docs/screenshots/*.png`, `CONTRIBUTING.md`

**Interfaces:**
- Consumes: Tasks 14–15
- Produces: public repos `GUP-SO/xcf-quicklook` and `GUP-SO/homebrew-tap`; release v0.1.0

**Security flag:** none

- [ ] **Step 1: Write `README.md` (content step).** Sections in this order:
  1. "XCF Quick Look", with the one-line pitch "Finder thumbnails and Quick Look previews for GIMP .xcf files on macOS 13+ (works on Sequoia and Tahoe, where old .qlgenerator plugins no longer load)."
  2. A screenshot: a Finder gallery view of the fixtures (no GIMP logo).
  3. Install: `brew install --cask gup-so/tap/xcf-quicklook`, or download the dmg from Releases; open the app once.
  4. Troubleshooting: enable it in System Settings → Login Items & Extensions → Quick Look; `qlmanage -r`.
  5. What's supported (the spec's in-scope list).
  6. Known limitations (the spec's non-goals list).
  7. Building from source: `brew install xcodegen`, copy `Configs/Local.xcconfig.example` → `Configs/Local.xcconfig`, `xcodegen generate`, `swift test --package-path Packages/XCFKit`.
  8. License MIT, plus "Not affiliated with the GIMP project. GIMP is a trademark of its respective owners."

  Write `CONTRIBUTING.md`: how to add a fixture (`scripts/make-fixtures.sh`), how to run tests, and that no GPL code may be copied.
- [ ] **Step 2: Ask the user to confirm creating the public repos and pushing.** Then run:
  ```bash
  gh repo create GUP-SO/xcf-quicklook --public --source . --remote origin --description "Quick Look previews and Finder thumbnails for GIMP XCF files on macOS" --homepage "https://github.com/GUP-SO/xcf-quicklook"
  git push -u origin main
  gh repo edit GUP-SO/xcf-quicklook --add-topic quicklook,quick-look-extension,gimp,xcf,macos,finder,thumbnails,swift
  gh repo create GUP-SO/homebrew-tap --public --description "Homebrew casks by GUP-SO" --add-readme
  ```
  Expected: CI runs green (`gh run watch`).
- [ ] **Step 3: Release.** With the user's go-ahead, run `scripts/release.sh 0.1.0` and answer `y`. Verify `brew install --cask gup-so/tap/xcf-quicklook` on this Mac (remove the dev copy from `/Applications` first) and `qlmanage -t` on a fixture.
- [ ] **Step 4: Findability (each item needs the user's go-ahead; draft the text for the user to approve).**
  - PR adding XCF Quick Look to `sindresorhus/quick-look-plugins`. Read its contributing guidelines first.
  - PR adding it to `haokaiyang/Mac-QuickLook`.
  - A comment on GIMP issue #688 (gitlab.gnome.org) — the user posts it, since it requires a GNOME GitLab login.
  - Drafts for gimp-forum.net, r/GIMP, r/macapps and a Show HN post, saved to `docs/announcements.md` for the user to post.
- [ ] **Step 5: Commit.** `git add -A && git commit -m "docs: README, contributing guide and announcement drafts" && git push`
