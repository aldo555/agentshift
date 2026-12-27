#!/bin/bash
# Publishes the version in Sources/AgentShiftCore/Support.swift, or tries everything except publishing:
#   scripts/release.sh --try     builds, packs and signs the update list. Uploads nothing
#   scripts/release.sh           also has Apple check it, tags it and publishes it on GitHub
# What it needs once per Mac is in docs/releasing.md.
set -euo pipefail
cd "$(dirname "$0")/.."
try=0; [[ "${1:-}" == --try ]] && try=1
stop() { echo "Stopped: $1" >&2; exit 1; }

repo=aldo555/agentshift
version=$(sed -n 's/.*version = "\(.*\)".*/\1/p' Sources/AgentShiftCore/Support.swift | head -1)
tag="v$version"
identity=$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | head -1)
notes=$(awk -v v="## $version" '$0 == v || index($0, v " ") == 1 { on = 1; next } /^## / { on = 0 } on' CHANGELOG.md)
# In the login keychain, because the default one can't be read while the screen is locked.
notary=(--keychain-profile agentshift --keychain "$HOME/Library/Keychains/login.keychain-db")
key() { security find-generic-password -s "AgentShift updates" -a eddsa -w; }

[[ -n "${notes//[[:space:]]/}" ]] || stop "CHANGELOG.md has nothing under \"## $version\"."
key >/dev/null 2>&1 || stop "the key that signs updates isn’t in this Mac’s keychain."
if [[ $try == 0 ]]; then
  [[ -n "$identity" ]] || stop "this Mac has no Developer ID Application certificate."
  xcrun notarytool history "${notary[@]}" >/dev/null 2>&1 || stop "Apple’s notary service doesn’t accept the saved sign-in called agentshift."
  [[ "$(git branch --show-current)" == main ]] || stop "releases are made from main."
  [[ -z "$(git status --porcelain)" ]] || stop "there are changes that aren’t committed."
  git fetch -q origin main --tags
  [[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || stop "main isn’t the same as on GitHub."
  ! git rev-parse -q --verify "refs/tags/$tag" >/dev/null || stop "$tag is already released. Raise the version in Support.swift."
fi

echo "Testing"
swift test 2>&1 | tail -1

UNIVERSAL=1 SIGN_IDENTITY="${identity:--}" FEED_URL="https://github.com/$repo/releases/latest/download/appcast.xml" scripts/build-app.sh | tail -1

work=$(mktemp -d); trap 'rm -rf "${work:?}"' EXIT
mkdir -p "$work/disk" "$work/feed" dist
dmg="$work/feed/AgentShift.dmg"

# Apple checks the app and the disk image separately, so both open without an internet connection.
notarize() {
  [[ $try == 0 ]] || return 0
  echo "Apple is checking $(basename "$1")"
  local answer; answer=$(xcrun notarytool submit "$1" "${notary[@]}" --wait --output-format json)
  if [[ "$(plutil -extract status raw -o - - <<<"$answer")" != Accepted ]]; then
    xcrun notarytool log "$(plutil -extract id raw -o - - <<<"$answer")" "${notary[@]}" >&2 || true
    stop "Apple didn’t accept it."
  fi
}
ditto -c -k --keepParent dist/AgentShift.app "$work/app.zip"
notarize "$work/app.zip"
[[ $try == 1 ]] || xcrun stapler staple -q dist/AgentShift.app

ditto dist/AgentShift.app "$work/disk/AgentShift.app"
ln -s /Applications "$work/disk/Applications"
hdiutil create -quiet -volname AgentShift -srcfolder "$work/disk" -format ULFO -ov "$dmg"
[[ -z "$identity" ]] || codesign --sign "$identity" --timestamp "$dmg"
notarize "$dmg"
if [[ $try == 0 ]]; then
  xcrun stapler staple -q "$dmg"
  spctl --assess --type execute dist/AgentShift.app || stop "macOS wouldn’t open the app on another Mac."
  spctl --assess --type open --context context:primary-signature "$dmg" || stop "macOS wouldn’t open the disk image on another Mac."
fi

printf '%s\n' "$notes" > "$work/feed/AgentShift.md"
key | .build/artifacts/sparkle/Sparkle/bin/generate_appcast --ed-key-file - --embed-release-notes \
  --download-url-prefix "https://github.com/$repo/releases/download/$tag/" --link "https://github.com/$repo" "$work/feed" >/dev/null
grep -q "sparkle:edSignature" "$work/feed/appcast.xml" || stop "the update list isn’t signed."
cp "$dmg" "$work/feed/appcast.xml" dist/

if [[ $try == 1 ]]; then echo "Made dist/AgentShift.dmg and dist/appcast.xml for $version. Nothing was published."; exit 0; fi
git tag -s "$tag" -m "AgentShift $version"
git push -q origin "$tag"
gh release create "$tag" --repo "$repo" --verify-tag --title "AgentShift $version" --notes-file "$work/feed/AgentShift.md" "$dmg" "$work/feed/appcast.xml"
curl -fsSL "https://github.com/$repo/releases/latest/download/appcast.xml" | grep -q ">$version<" || stop "the release is out, but GitHub doesn’t serve the new update list yet. Check again in a minute."
echo "AgentShift $version is out. Installed copies update themselves within a day."
