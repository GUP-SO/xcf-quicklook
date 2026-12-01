# XCF test fixtures

Generated headlessly with GIMP 3.2.8 (`gimp-console`) by `scripts/make_fixtures.py`.
Regenerate with:

    scripts/make-fixtures.sh

Each `NAME.xcf` has a `NAME.png` beside it: GIMP's projection of the visible image,
exported as 8-bit RGBA with straight alpha (no background flattening). The canvas is
150x100 except `large.xcf` (5000x4000, no PNG). The generator is deterministic: two runs
produce byte-identical `.xcf` and `.png` files.

Compression: every fixture is RLE (XCF compression type 1). GIMP 3.2's public API offers
no way to choose zlib when saving, so there is no `zlib.xcf`; zlib decoding is covered by
a unit test that builds tile data in memory.

Known deviations from the task table:

- `mode-overlay-legacy.xcf`: GIMP writes legacy Overlay as layer mode 19 (the same value as
  legacy Soft light) and cannot write legacy mode 5; its PNG equals `mode-softlight-legacy.png`.
- `mode-unsupported.xcf` uses "Hue (LCH)" (mode 24).

## Version tags (`head -c 13 NAME.xcf`)

| Fixture | Tag |
|---|---|
| double-linear | `gimp xcf v012` |
| float-gamma | `gimp xcf v012` |
| float-linear | `gimp xcf v012` |
| gray8 | `gimp xcf v011` |
| group-basic | `gimp xcf v011` |
| group-bottom-multiply | `gimp xcf v011` |
| group-mask | `gimp xcf v013` |
| group-nested | `gimp xcf v011` |
| group-passthrough | `gimp xcf v023` |
| half-linear | `gimp xcf v012` |
| indexed | `gimp xcf v011` |
| large | `gimp xcf v011` |
| mode-addition-legacy | `gimp xcf v011` |
| mode-addition | `gimp xcf v011` |
| mode-darken-legacy | `gimp xcf v011` |
| mode-darken | `gimp xcf v011` |
| mode-difference-legacy | `gimp xcf v011` |
| mode-difference | `gimp xcf v023` |
| mode-hardlight-legacy | `gimp xcf v011` |
| mode-hardlight | `gimp xcf v023` |
| mode-lighten-legacy | `gimp xcf v011` |
| mode-lighten | `gimp xcf v011` |
| mode-multiply-60 | `gimp xcf v011` |
| mode-multiply-legacy | `gimp xcf v011` |
| mode-multiply | `gimp xcf v011` |
| mode-normal-legacy | `gimp xcf v011` |
| mode-normal | `gimp xcf v011` |
| mode-overlay-legacy | `gimp xcf v011` |
| mode-overlay | `gimp xcf v023` |
| mode-screen-legacy | `gimp xcf v011` |
| mode-screen | `gimp xcf v023` |
| mode-softlight-legacy | `gimp xcf v011` |
| mode-softlight | `gimp xcf v023` |
| mode-subtract-legacy | `gimp xcf v011` |
| mode-subtract | `gimp xcf v011` |
| mode-unsupported | `gimp xcf v011` |
| rgb16-gamma | `gimp xcf v012` |
| rgb16-linear | `gimp xcf v012` |
| rgb32int-linear | `gimp xcf v012` |
| rgb8-hidden | `gimp xcf v011` |
| rgb8-mask-disabled | `gimp xcf v011` |
| rgb8-mask | `gimp xcf v011` |
| rgb8-opaque | `gimp xcf v011` |
| rgb8-two-layers | `gimp xcf v011` |
