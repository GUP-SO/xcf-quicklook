# Announcement drafts

DRAFTS ONLY. Nothing here has been posted. Each item needs the maintainer's approval and, for most, an account only the maintainer has. Post only after the repo is public and release v0.1.0 exists (the links below must work). Replace nothing in the facts; adjust tone as you like.

Facts used throughout: free, MIT licensed, macOS 13+, Apple silicon and Intel, notarized, Finder thumbnails plus space-bar preview, install with `brew install --cask gup-so/tap/xcf-quicklook`, repo https://github.com/GUP-SO/xcf-quicklook. Known limitations: GIMP 3 non-destructive filters are not applied, uncommon blend modes render as Normal, ICC profiles are ignored.

---

## 1. PR to sindresorhus/quick-look-plugins

Their README lists plugins as `### [Name](url)`, a `>` one-line description, a `Run brew install ... or [download manually](.../releases/latest)` line, and a linked screenshot from `screenshots/`. It lists Homebrew commands (including `--cask`). The repo has no separate contributing file at the top level, so match the existing entries. Their screenshots are stored in `screenshots/` in that repo, so the PR needs to add an image (use a cropped `docs/screenshots/thumbnails.png`, saved as `screenshots/XCFQuickLook.png`).

PR title: `Add XCF Quick Look`

Entry to add (in the Plugins section, near the other image plugins):

```markdown
### [XCF Quick Look](https://github.com/GUP-SO/xcf-quicklook)

> Preview GIMP XCF files (thumbnails and space-bar preview). Works on current macOS versions as a Quick Look extension.

Run `brew install --cask gup-so/tap/xcf-quicklook` or [download manually](https://github.com/GUP-SO/xcf-quicklook/releases/latest)

[![](screenshots/XCFQuickLook.png)](https://github.com/GUP-SO/xcf-quicklook)
```

PR description:

> Adds XCF Quick Look, a Quick Look extension app that shows Finder thumbnails and space-bar previews for GIMP `.xcf` files. It is a modern app extension (macOS 13+), not a `.qlgenerator`, so it works on Sequoia and later. MIT licensed, notarized, installable via Homebrew cask. Screenshot added under `screenshots/`.

---

## 2. PR to haokaiyang/Mac-QuickLook

Their README has a table with columns `plugins Name | descript | support file`, with rows like `[Name](url) | description | extensions`. They also note that `.qlgenerator` plugins are no longer supported on macOS 15 and later and point to app extensions, which fits this project.

PR title: `Add XCF Quick Look (GIMP .xcf)`

Row to add to the Plugins table:

```markdown
[XCF Quick Look](https://github.com/GUP-SO/xcf-quicklook) | Finder thumbnails and Quick Look previews for GIMP XCF images. macOS 13+ App Extension (not legacy .qlgenerator), install with `brew install --cask gup-so/tap/xcf-quicklook` | .xcf |
```

PR description:

> Adds XCF Quick Look for GIMP `.xcf` files. It is an App Extension for macOS 13+ (works on Sequoia/Tahoe), MIT licensed, with a Homebrew cask.

---

## 3. Comment on GIMP issue #688 (gitlab.gnome.org, requires a GNOME GitLab login)

Issue #688 "Create Quicklook plug-in for OS X" (https://gitlab.gnome.org/GNOME/gimp/-/work_items/688) is open with the Help Wanted label. Read the latest comments first and only post if nobody has started on it in the meantime. Keep it short and clearly mark it as a third-party tool.

> For anyone landing here looking for XCF previews in macOS Finder: I wrote a small third-party Quick Look extension that shows Finder thumbnails and space-bar previews for .xcf files on macOS 13+ (it works on Sequoia and Tahoe, where old .qlgenerator plugins no longer load). It is free and MIT licensed, notarized, and installs with `brew install --cask gup-so/tap/xcf-quicklook`.
>
> https://github.com/GUP-SO/xcf-quicklook
>
> It renders the layer stack itself (layers, masks, groups, common blend modes, 8/16/32-bit and float precisions) and does not use GIMP code. Known limitations are listed in the README, for example GIMP 3 non-destructive filters are not applied. It is not an official GIMP project. Bug reports with sample files are welcome.
>
> If the GIMP team would be interested in shipping something like this inside the macOS GIMP.app bundle, I'm happy to discuss it; the code is MIT, so it is GPL-compatible.

---

## 4. gimp-forum.net post (and r/GIMP)

Suggested place on gimp-forum.net: a Gimp Chat or macOS-related section; check the forum rules about promoting your own software first. For r/GIMP check the subreddit rules on self-promotion and use an appropriate flair.

Title: `Free Quick Look extension: see XCF thumbnails and previews in macOS Finder`

> I use GIMP on a Mac and was annoyed that .xcf files show up as generic icons in Finder. The old Quick Look plugins stopped working in macOS 15, so I wrote a new one as a modern Quick Look extension.
>
> What it does: Finder thumbnails and space-bar previews for .xcf files, on macOS 13 and later (Apple silicon and Intel). It composites the layers itself, including layer masks, groups, opacity and the common blend modes, and handles 8/16/32-bit integer and float images, RGB, grayscale and indexed.
>
> What it doesn't do: GIMP 3 non-destructive filters are not applied, uncommon blend modes (HSV/LCh, dodge/burn and so on) are drawn as Normal, and ICC profiles are ignored. The README has the full list.
>
> It is free and MIT licensed. Install: `brew install --cask gup-so/tap/xcf-quicklook`, or download the dmg from the releases page. Open the app once afterwards.
>
> https://github.com/GUP-SO/xcf-quicklook
>
> It is not affiliated with the GIMP project. If a file shows a wrong preview, an issue with the file attached (if you can share it) would help a lot.

---

## 5. r/macapps post

Check the subreddit's rules for app posts (some require a specific format, a price/license line, or a flair).

Title: `XCF Quick Look: free, open-source Finder thumbnails and Quick Look previews for GIMP .xcf files`

> A small free utility: it adds Finder thumbnails and space-bar Quick Look previews for GIMP .xcf files. It is a modern Quick Look extension, so it works on macOS 13 through Tahoe, where old .qlgenerator plugins no longer load.
>
> - Free, MIT licensed, open source (Swift, no third-party dependencies)
> - Notarized by Apple, Apple silicon and Intel
> - Install: `brew install --cask gup-so/tap/xcf-quicklook` or download the dmg, then open the app once
> - Handles layers, masks, groups, the common blend modes, 8/16/32-bit and float images
> - Limitations: GIMP 3 non-destructive filters are not applied; uncommon blend modes render as Normal; ICC profiles are ignored
>
> https://github.com/GUP-SO/xcf-quicklook
>
> Not affiliated with the GIMP project. Feedback and bug reports welcome.

---

## 6. Show HN

Title: `Show HN: XCF Quick Look – Finder thumbnails and previews for GIMP files on macOS`

URL: https://github.com/GUP-SO/xcf-quicklook

Text (post as the first comment if submitting with a URL):

> Since macOS 15 the old .qlgenerator Quick Look plugins no longer load, and I could not find a maintained way to get thumbnails or space-bar previews for GIMP .xcf files in Finder. This is a small open-source app (MIT, Swift, no dependencies) that provides them as Quick Look extensions for macOS 13+.
>
> The interesting part is the decoder: XCF files are untrusted input that Finder opens automatically, so the parser is written from the published format spec (no GPL code from GIMP or xcftools), reads everything through a bounds-checked reader, and has fuzz/robustness tests that truncate and mutate fixtures. Rendering is tile by tile with downsampling, so memory use does not depend on the canvas size. It supports layers, masks, nested groups, the common blend modes and 8/16/32-bit integer and float precisions.
>
> Limitations: GIMP 3 non-destructive filters are not applied, uncommon blend modes fall back to Normal, and ICC profiles are ignored. Test fixtures and reference images were generated with GIMP 3.
>
> Install with `brew install --cask gup-so/tap/xcf-quicklook`. Feedback on files that render wrongly is welcome.
