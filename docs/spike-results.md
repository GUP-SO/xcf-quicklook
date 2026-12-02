# Spike results: solid-color Quick Look extensions for .xcf

Date: 2026-12-01. Machine: macOS 27.2, Xcode 27.2, XcodeGen 2.49.0, GIMP 3.2.8 in `/Applications`.
Build: Debug, automatic signing (Apple Development identity), installed to `/Applications/XCF Quick Look.app`.

The overall GO/NO-GO decision is left to the controller and user once the pending checks are done.

## 1. GIMP's declared XCF identifier

Command: `plutil -convert json -o - /Applications/GIMP.app/Contents/Info.plist | python3 -m json.tool | grep -n -i -B3 -A12 xcf`

- GIMP 3.2.8 (`org.gimp.gimp`) declares **no UTI for .xcf**. Its Info.plist has neither
  `UTExportedTypeDeclarations` nor `UTImportedTypeDeclarations`.
- .xcf appears only as a `CFBundleDocumentTypes` entry:
  `CFBundleTypeName` "eXperimental Computing Facility file", `CFBundleTypeExtensions` [xcf, XCF],
  `CFBundleTypeMIMETypes` [image/x-xcf], `CFBundleTypeRole` Editor, `LSHandlerRank` Default.
  It has no `LSItemContentTypes`.
- Because of that, Launch Services gives .xcf a dynamic type, `dyn.ah62d4rv4ge81u25g` (and
  `dyn.ah62d4rv4gq80w5pbq7ww88brtbv0q` for MIME image/x-xcf), which is what GIMP claims.
- `lsregister -dump` shows no app on this machine declaring `org.gimp.xcf` or any other named
  .xcf UTI.

Decision: our app declares `org.gimp.xcf` as an **imported** type
(`UTImportedTypeDeclarations`), conforming to `public.image` and `public.data`, with tags
`.xcf` and `image/x-xcf`. Both extensions list `org.gimp.xcf` in `QLSupportedContentTypes`.

Identifier match: `mdls build/spike.xcf` returns `kMDItemContentType = "org.gimp.xcf"`,
tree `org.gimp.xcf, public.image, public.data, public.item, public.content`. **GO**

## 2. Build and install

`xcodegen generate` and then
`xcodebuild -scheme XCFQuickLook -configuration Debug -derivedDataPath build -allowProvisioningUpdates build`
gave `** BUILD SUCCEEDED **`. The bundle contains `Contents/PlugIns/XCFThumbnail.appex` and
`XCFPreview.appex`. All three bundles are signed with the hardened runtime and the sandbox
entitlement, and both extensions also carry `files.user-selected.read-only`. After copying
the app to `/Applications` and opening it, the app process runs.

## 3. Registration: GO

- `pluginkit -m -v | grep xcfquicklook` lists both, as elected from `/Applications`:
  - `nl.gupbeheer.xcfquicklook.preview(0.1.0) ... /Applications/XCF Quick Look.app/Contents/PlugIns/XCFPreview.appex`
  - `nl.gupbeheer.xcfquicklook.thumbnail(0.1.0) ... /Applications/XCF Quick Look.app/Contents/PlugIns/XCFThumbnail.appex`
- `pluginkit -m -v -p com.apple.quicklook.preview | grep xcfquicklook` gives one line.
- `pluginkit -m -v -p com.apple.quicklook.thumbnail` prints `(no matches)` on macOS 27.2 for
  every plugin, including Apple's own thumbnail extensions. This is a pluginkit filter quirk.
  `pluginkit -m -vv -i nl.gupbeheer.xcfquicklook.thumbnail` shows `SDK = com.apple.quicklook.thumbnail`.
- No `pluginkit -e use` was needed.
- Note: Xcode also registered the copy in `build/Build/Products/Debug/` (`pluginkit -m -A -D`
  shows two thumbnail registrations). The elected copy is the one in `/Applications`.

## 4. Thumbnail (GIMP installed): GO

Test file: `build/spike.xcf` was made by headless GIMP (`gimp-console -i --batch-interpreter=python-fu-eval`).
It is a 64x48 RGB image with one blue-filled layer, header `gimp xcf v011`.

- `qlmanage -r && qlmanage -r cache && qlmanage -t -x -s 256 -o build/ql build/spike.xcf`
  printed "produced one thumbnail". `build/ql/spike.xcf.png` is 256x256, and every pixel is
  (255,141,40,255), which is systemOrange. **Solid orange.**
- `QLThumbnailGenerator` (the API Finder uses), called from a small Swift test tool, returned a
  256x256 representation of type `.thumbnail`. The center pixel is (1.0, 0.553, 0.157), which is
  systemOrange.
- Caveat: plain `qlmanage -t` without `-x` (in-process generation) **hangs** and never writes
  a file. The log shows `No sandbox token for thumbnail request`, ImageIO rejecting
  `kCGImageSourceTypeIdentifierHint:org.gimp.xcf`, and
  `Will not generate thumbnail from image because it has an incorrect size: (0,0)`.
  The in-process qlmanage path seems to try the ImageIO image route because `org.gimp.xcf`
  conforms to `public.image`. The out-of-process path that Finder and `-x` use works. Later
  verification steps should use `qlmanage -t -x`.

## 5. Preview: GO

- `qlmanage -p build/spike.xcf` (window, killed after a few seconds) ran without errors from
  our extension. The log shows the `XCFPreview` process launching and taking the extension
  request (`nl.gupbeheer.xcfquicklook.preview`). A screenshot of the qlmanage window titled
  `[DEBUG] spike.xcf` shows a **solid orange square**.
- `qlmanage -p -o <dir>` (preview to disk) crashes qlmanage itself with
  `NSInvalidArgumentException: -[__NSDictionaryM setObject:forKey:]: key cannot be nil` in
  `-[EXConcreteExtension makeExtensionContextAndXPCConnectionForRequest:error:]`.
  Control: the same command on `README.md` (handled by the third-party QLMarkdown extension)
  crashes the same way, so this is a qlmanage bug on macOS 27.2, not ours.

## 6. Finder appearance (icon view, gallery view): GO

Checked by the user on 2026-12-01 (`build/finder-check/spike.xcf`, icon and gallery view, plus
spacebar preview): the thumbnail shows as a plain orange square like a normal image thumbnail,
with no document frame or label.

## 7. Thumbnail without GIMP in /Applications: NOT NEEDED

Move GIMP to `~/Desktop`, run `lsregister -f "/Applications/XCF Quick Look.app"`, repeat
registration, thumbnail and Finder checks, then move GIMP back. Skipped: GIMP 3.2.8 declares no
UTI for .xcf (only CFBundleDocumentTypes), so our imported `org.gimp.xcf` declaration is the only
one whether or not GIMP is installed; the check could not change the outcome.

## Summary

| Check | Result |
|---|---|
| Registration | GO |
| Identifier match (`org.gimp.xcf`) | GO |
| Thumbnail, GIMP installed | GO (via `qlmanage -t -x` and QLThumbnailGenerator; plain `qlmanage -t` hangs) |
| Thumbnail, GIMP not installed | Not needed (GIMP declares no UTI) |
| Preview | GO (window shows orange square; `qlmanage -p -o` crashes for all third-party extensions) |
| Finder framing | GO (plain image thumbnail, user-verified) |

**Gate verdict: GO** — proceed to the XCF decoder.
