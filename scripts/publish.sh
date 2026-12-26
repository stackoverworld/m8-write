#!/bin/bash
# Publishes a new version. Every installed M8 Write downloads and installs it by itself.
# Usage: scripts/publish.sh <version> "<what is new>" [--first] [--dry-run] [--unnotarized]
#   --first        for the very first version, when nothing is published yet
#   --dry-run      prepares and checks everything, but uploads nothing
#   --unnotarized  allows a build without a Developer ID, which macOS blocks at first launch on other people's Macs
set -euo pipefail
cd "$(dirname "$0")/.."

usage() { sed -n '3,6s/^# *//p' "$0" >&2; exit 2; }
fail() { echo "$1" >&2; exit 1; }

[ $# -ge 2 ] || usage
version=$1 notes=$2 dry_run=false notarize=true first=false
shift 2
for option in "$@"; do
  case "$option" in
    --first) first=true ;;
    --dry-run) dry_run=true ;;
    --unnotarized) notarize=false ;;
    *) usage ;;
  esac
done
[[ $version =~ ^[0-9]+(\.[0-9]+){1,2}$ ]] || usage
if [ -z "$notes" ] || [[ $notes == --* ]]; then usage; fi

site=https://write.moiseencov.com
# Earlier releases come from this Mac and never from the site, so nothing foreign can end up signed.
releases=releases updates=build/updates public=build/site plist=Resources/Info.plist
sparkle=build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin
if [ -e "$releases/M8-Write-$version.zip" ]; then fail "Version $version is already in $releases."; fi

mkdir -p build
mkdir build/publishing 2>/dev/null || fail "Another publish is running. If not, remove build/publishing."
trap 'rmdir build/publishing' EXIT

echo "→ Reading what is published now"
rm -rf "$updates" "$public"
mkdir -p "$updates" "$public/releases" "$releases"
touch "$updates/live.xml"
status=$(curl -sS "$site/appcast.xml" -o "$updates/live.xml" -w '%{http_code}' || true)
case "$status" in
  200)
    if $first; then fail "$site already has a published version. Leave out --first."; fi
    latest=$(grep -oE '<sparkle:version>[0-9]+' "$updates/live.xml" | grep -oE '[0-9]+$' | sort -n | tail -1 || true) ;;
  000|404|530) $first || fail "$site has no update feed ($status). Add --first only if nothing was ever published." ; latest=0 ;;
  *) fail "$site answered with $status." ;;
esac
if grep -qF "<sparkle:shortVersionString>$version<" "$updates/live.xml"; then fail "Version $version is already published."; fi
live=$(grep -oE "$site/releases/[^\"]+" "$updates/live.xml" | sort -u || true)
rm "$updates/live.xml"

saved=$(mktemp)
cp "$plist" "$saved"
published=false
trap 'if ! $published; then cp "$saved" "$plist"; fi; rm -f "$saved"; rmdir build/publishing' EXIT
current=$(plutil -extract CFBundleVersion raw "$plist")
if [ "${latest:-0}" -gt "$current" ]; then current=$latest; fi
build=$((current + 1))
plutil -replace CFBundleShortVersionString -string "$version" "$plist"
plutil -replace CFBundleVersion -string "$build" "$plist"

echo "→ Testing and building $version ($build)"
swift test --quiet --package-path Core
scripts/build.sh
app="build/M8 Write.app"
signature=$(codesign -dvv "$app" 2>&1)
grep -q "^TeamIdentifier=[A-Z0-9]" <<< "$signature" || fail "The app is not signed with a certificate."

if $notarize && ! $dry_run; then
  if grep -q "^Authority=Developer ID" <<< "$signature"; then
    echo "→ Notarizing"
    ditto -c -k --keepParent "$app" build/notarize.zip
    # Stored once with: xcrun notarytool store-credentials m8-write
    xcrun notarytool submit build/notarize.zip --keychain-profile m8-write --wait
    xcrun stapler staple "$app"
    spctl --assess --type execute "$app"
  else
    fail "No Developer ID certificate. macOS would block the first launch on other people's Macs. Add --unnotarized to publish anyway."
  fi
fi

echo "→ Signing the update"
archive="M8-Write-$version.zip"
# The two versions before this one, so their users download only the difference.
{ ls -t "$releases"/*.zip 2>/dev/null || true; } | head -2 | while read -r file; do cp "$file" "$updates/"; done
ditto -c -k --keepParent "$app" "$updates/$archive"
printf '%s\n' "$notes" > "$updates/M8-Write-$version.md"
# macOS asks once whether this tool may use the signing key in your keychain.
"$sparkle/generate_appcast" --account dev.m8write.app --download-url-prefix "$site/releases/" --embed-release-notes \
  --maximum-versions 3 --maximum-deltas 2 "$updates"

cp -R site/public/. "$public/"
# Someone can still hold the previous feed for a few minutes, so its files stay for a while.
find "$releases" -type f \( -name '*.zip' -o -name '*.delta' \) -mtime -90 -exec cp {} "$public/releases/" \;
cp "$updates/appcast.xml" "$public/"
find "$updates" -maxdepth 1 \( -name '*.zip' -o -name '*.delta' \) -exec cp {} "$public/releases/" \;
echo "/download $site/releases/$archive 302" > "$public/_redirects"
sed -i '' "s|<!--version-->|$version|g" "$public/index.html"
swift scripts/verify-feed.swift "$public" "$(plutil -extract SUPublicEDKey raw "$plist")" "$version"
for url in $live; do
  name=$(basename "$url")
  name=$(printf '%b' "${name//%/\\x}")
  # The feed comes from the network, so a name must not lead out of the folder.
  [[ $name =~ ^[A-Za-z0-9][A-Za-z0-9._\ -]*\.(zip|delta)$ ]] || fail "The current feed names an unexpected file: $name"
  [ -e "$public/releases/$name" ] || cp "$releases/$name" "$public/releases/" 2>/dev/null || fail "$name is in the current feed but not in $releases. Copy that folder from the Mac that published last."
done
large=$(find "$public" -type f -size +25600k)
[ -z "$large" ] || fail "Cloudflare takes files up to 25 MiB. Too large: $large"

if $dry_run; then
  npx --yes wrangler@4.177.0 deploy --dry-run --config site/wrangler.jsonc
  echo "Ready in $public. Nothing was published."
  exit 0
fi

echo "→ Publishing"
npx --yes wrangler@4.177.0 deploy --config site/wrangler.jsonc
published=true
cp "$updates/$archive" "$releases/"
find "$updates" -maxdepth 1 -name '*.delta' -exec cp {} "$releases/" \;
for _ in {1..20}; do
  if curl -fsS "$site/appcast.xml?$RANDOM" | grep -qF "<sparkle:shortVersionString>$version<"; then
    curl -fsS "$site/releases/$archive" | cmp - "$updates/$archive"
    echo "Published $version. Installed copies update within 6 hours."
    exit 0
  fi
  sleep 3
done
fail "Uploaded, but $site does not show $version yet. Check it in a few minutes."
