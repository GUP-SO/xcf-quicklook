# Contributing

Thanks for helping. Bug reports with a small `.xcf` file that renders wrongly (or not at all) are especially useful; please make sure you are allowed to share the file.

## Development setup

```sh
brew install xcodegen
cp Configs/Local.xcconfig.example Configs/Local.xcconfig   # then set DEVELOPMENT_TEAM
xcodegen generate
open XCFQuickLook.xcodeproj
```

The Xcode project is generated from `project.yml` and is not committed. `Configs/Local.xcconfig` is gitignored; do not commit team IDs, certificates or notary credentials.

The decoder and renderer are in `Packages/XCFKit` (Swift package, no third-party dependencies). The app and the two Quick Look extensions are in `App/`, `ThumbnailExtension/` and `PreviewExtension/`.

## Running tests

Debug build:

```sh
swift test --package-path Packages/XCFKit
```

Release-mode robustness and fixture tests (the large-canvas tests only run in release mode; this is what CI runs):

```sh
swift test --package-path Packages/XCFKit -c release -Xswiftc -enable-testing --filter "RobustnessTests|FixtureTests|ParseLimitsTests"
```

To try the extensions end to end, build and run the app once, then:

```sh
qlmanage -r && qlmanage -r cache
qlmanage -t -x -o /tmp path/to/file.xcf
```

## Adding or regenerating fixtures

Fixtures are `.xcf` files plus a reference `.png` exported by GIMP, in `Packages/XCFKit/Tests/XCFKitTests/Fixtures`. They are generated headlessly by `scripts/make_fixtures.py`, run through:

```sh
scripts/make-fixtures.sh
```

GIMP 3 must be installed in `/Applications` (`brew install --cask gimp`). To add a fixture, add a case to `scripts/make_fixtures.py`, run the script, and add a test that uses it. Keep fixtures small (the generator uses 150x100 canvases); the output is deterministic, so a regeneration should not change unrelated files. See the README in the Fixtures directory for details.

## No GPL code

XCF Quick Look is MIT licensed. Do not copy, translate or closely paraphrase code from GIMP, xcftools or any other GPL/LGPL project, including snippets from issue trackers or forums. Implement from the published XCF format documentation (https://developer.gimp.org/core/standards/xcf) and from your own observations of fixture files. Blend formulas should come from public specifications of the math, not from source code. Pull requests that include GPL-derived code will be declined.

## Untrusted input

Finder opens `.xcf` files automatically, so every file must be treated as hostile. In `XCFKit`:

- Read bytes only through `ByteReader`, which bounds-checks every access.
- No force-unwraps, `fatalError`, `precondition`, array indexing or unchecked arithmetic on values derived from file data. Use checked arithmetic and throw an `XCFError`.
- Validate every offset, length and count against the data size and against `Limits` before using it.
- Errors must reach the extension's completion handler so Finder falls back to its default icon. Extensions must never crash.
- Changes to the parser should come with a robustness test (truncated or mutated input must throw or render, never trap).

## Pull requests

Keep changes focused, include tests, and make sure both test commands above pass.
