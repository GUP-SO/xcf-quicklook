#!/usr/bin/env bash
# Build, sign, notarize and publish XCF Quick Look.
# Usage: scripts/release.sh <version>   (e.g. 0.1.0)
# Nothing outward-facing happens until you answer "y" at the publish prompt.
set -euo pipefail

die() { echo "error: $*" >&2; exit 1; }

ROOT="$(git rev-parse --show-toplevel)"
cd "$ROOT"

APP_NAME="XCF Quick Look"
REL="build/release"
APP="$REL/export/$APP_NAME.app"
NOTARY_PROFILE="xcf-quicklook-notary"

# 1. Version argument, must match MARKETING_VERSION in project.yml.
VERSION="${1:-}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "usage: scripts/release.sh <major.minor.patch>"
PROJECT_VERSION="$(sed -n -E 's/^[[:space:]]*MARKETING_VERSION:[[:space:]]*"?([0-9]+\.[0-9]+\.[0-9]+)"?[[:space:]]*$/\1/p' project.yml | head -n 1)"
[[ -n "$PROJECT_VERSION" ]] || die "could not read MARKETING_VERSION from project.yml"
[[ "$VERSION" == "$PROJECT_VERSION" ]] || die "version $VERSION does not match MARKETING_VERSION $PROJECT_VERSION in project.yml"

# 2. Clean tree on main.
[[ -z "$(git status --porcelain)" ]] || die "git working tree is not clean"
BRANCH="$(git rev-parse --abbrev-ref HEAD)"
[[ "$BRANCH" == "main" ]] || die "must release from main (current branch: $BRANCH)"

# 3. Developer ID identity.
if ! security find-identity -v -p codesigning | grep -q "Developer ID Application"; then
  cat >&2 <<'MSG'
error: no "Developer ID Application" signing identity found in the keychain.
Create one in Xcode: Settings > Accounts > select your team > Manage Certificates >
+ > Developer ID Application. Then store notary credentials once with:
  xcrun notarytool store-credentials xcf-quicklook-notary --apple-id <apple id> --team-id <team id>
MSG
  exit 1
fi

# Publish prerequisites, checked before any slow work so we fail early.
gh auth status >/dev/null 2>&1 || die "gh is not authenticated (run: gh auth login)"
git remote get-url origin >/dev/null 2>&1 || die "git remote 'origin' does not exist"

rm -rf "$REL"
mkdir -p "$REL"

# 4. Tests.
swift test --package-path Packages/XCFKit

# 5. Generate the Xcode project.
xcodegen generate

# 6. Archive.
xcodebuild archive -scheme XCFQuickLook -configuration Release \
  -archivePath "$REL/XCFQuickLook.xcarchive"

# 7. Export with Developer ID signing.
xcodebuild -exportArchive -archivePath "$REL/XCFQuickLook.xcarchive" \
  -exportOptionsPlist ExportOptions.plist -exportPath "$REL/export"

# 8. Verify signature.
codesign --verify --deep --strict "$APP"

# 9-11. Notarize and staple the app.
ditto -c -k --keepParent "$APP" "$REL/notarize.zip"
xcrun notarytool submit "$REL/notarize.zip" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$APP"

# 12. Distribution zip (contains the stapled app).
ZIP="$REL/XCF-Quick-Look-$VERSION.zip"
ditto -c -k --keepParent "$APP" "$ZIP"

# 13. Disk image.
DMG="$REL/XCF-Quick-Look-$VERSION.dmg"
hdiutil create -volname "$APP_NAME" -srcfolder "$APP" -ov -format UDZO "$DMG"

# 14. Notarize and staple the dmg.
xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$DMG"

# 15. Gatekeeper assessment must say accepted + Notarized Developer ID.
SPCTL_OUT="$(spctl -a -vv -t install "$APP" 2>&1)" || { echo "$SPCTL_OUT" >&2; die "spctl rejected the app"; }
echo "$SPCTL_OUT"
grep -q "accepted" <<<"$SPCTL_OUT" || die "spctl did not report 'accepted'"
grep -q "source=Notarized Developer ID" <<<"$SPCTL_OUT" || die "spctl did not report 'source=Notarized Developer ID'"

# 16. Checksum.
SHA="$(shasum -a 256 "$ZIP" | cut -d' ' -f1)"

# 17. The only gate before outward actions.
cat <<MSG

Release summary
  version : $VERSION
  zip     : $ZIP
  dmg     : $DMG
  sha256  : $SHA
MSG
read -r -p "Publish v$VERSION to GitHub and update the Homebrew tap? [y/N] " ANSWER
if [[ "$ANSWER" != "y" ]]; then
  echo "Not publishing. Artifacts are in $REL."
  exit 0
fi

# 18. Tag and push.
git tag "v$VERSION"
git push origin "v$VERSION"

# 19. GitHub release.
gh release create "v$VERSION" "$ZIP" "$DMG" \
  --repo GUP-SO/xcf-quicklook --title "XCF Quick Look $VERSION" --generate-notes

# 20. Update the Homebrew tap.
gh repo clone GUP-SO/homebrew-tap build/tap
mkdir -p build/tap/Casks
cat > build/tap/Casks/xcf-quicklook.rb <<CASK
cask "xcf-quicklook" do
  version "$VERSION"
  sha256 "$SHA"
  url "https://github.com/GUP-SO/xcf-quicklook/releases/download/v#{version}/XCF-Quick-Look-#{version}.zip"
  name "XCF Quick Look"
  desc "Quick Look previews and Finder thumbnails for GIMP XCF files"
  homepage "https://github.com/GUP-SO/xcf-quicklook"
  depends_on macos: ">= :ventura"
  app "XCF Quick Look.app"
  zap trash: "~/Library/Containers/nl.gupbeheer.xcfquicklook*"
end
CASK
git -C build/tap add Casks/xcf-quicklook.rb
git -C build/tap commit -m "xcf-quicklook $VERSION"
git -C build/tap push
echo "Released v$VERSION."
