#!/bin/bash
# Builds build/M8 Write.app. Usage: scripts/build.sh [--debug] [--install]
set -euo pipefail
cd "$(dirname "$0")/.."

configuration=Release install=false name="M8 Write" identifier=dev.m8write.app
for argument in "$@"; do
  case "$argument" in
    --debug) configuration=Debug name="M8 Write Debug" identifier=dev.m8write.app.debug ;;
    --install) install=true ;;
    *) echo "Unknown option: $argument" >&2; exit 2 ;;
  esac
done

if ! xcrun metal --version >/dev/null 2>&1; then
  echo "The Metal toolchain is missing. Install it once with:" >&2
  echo "  xcodebuild -downloadComponent MetalToolchain" >&2
  exit 1
fi

# MLX compiles its GPU shaders only under xcodebuild, not under "swift build".
# All packages are public. Without "netrc", Xcode asks for a keychain password to download Sparkle.
# C++ packages write source paths into the app, and these would show the name of whoever built it.
paths="-ffile-prefix-map=$PWD/build/DerivedData/SourcePackages/checkouts/="
xcodebuild -scheme M8Write -configuration "$configuration" -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath build/DerivedData -skipMacroValidation -skipPackagePluginValidation \
  -packageAuthorizationProvider netrc -quiet \
  OTHER_CFLAGS="\$(inherited) $paths" OTHER_CPLUSPLUSFLAGS="\$(inherited) $paths" build

products="build/DerivedData/Build/Products/$configuration"
app="build/$name.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"
cp "$products/M8Write" "$app/Contents/MacOS/M8Write"
cp -R "$products"/*.bundle "$app/Contents/Resources/"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp -R Resources/AppIcon.icns Resources/Logos "$app/Contents/Resources/"
# The licenses ask for their text to travel with the app.
{
  printf 'M8 Write\n\n'
  cat LICENSE
  find -L build/DerivedData/SourcePackages/checkouts Resources/Logos -type f \( -iname 'LICENSE*' -o -iname 'NOTICE*' -o -iname 'ACKNOWLEDGMENTS*' \) \
    -not -ipath '*/tests/*' -not -path '*/swift-syntax/*' -not -name '*.swift' | LC_ALL=C sort | while read -r file; do
    name=${file#build/DerivedData/SourcePackages/checkouts/}
    printf '\n\n%s\n%s\n\n' "────────────────────────────────────────" "${name#Resources/}"
    cat "$file"
  done
} > "$app/Contents/Resources/Licenses.txt"
# Its XPC services are only for sandboxed apps.
ditto "$products/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
sparkle="$app/Contents/Frameworks/Sparkle.framework"
rm -rf "$sparkle"/{XPCServices,Headers,PrivateHeaders,Modules} "$sparkle"/Versions/B/{XPCServices,Headers,PrivateHeaders,Modules}
if [ "$configuration" = Debug ]; then plutil -remove SUFeedURL "$app/Contents/Info.plist"; fi
plutil -replace CFBundleIdentifier -string "$identifier" "$app/Contents/Info.plist"
plutil -replace CFBundleName -string "$name" "$app/Contents/Info.plist"
plutil -replace CFBundleDisplayName -string "$name" "$app/Contents/Info.plist"

# macOS ties the Accessibility permission to the signature. An ad-hoc one changes with every build.
identities=$(security find-identity -v -p codesigning)
identity=$(awk '/Developer ID Application/ { print $2; exit }' <<< "$identities") timestamp=--timestamp
if [ -z "$identity" ]; then identity=$(awk '/Apple Development/ { print $2; exit }' <<< "$identities") timestamp=--timestamp=none; fi
# The hardened runtime is needed for notarization, and rejects frameworks when the signature has no team.
options=(--force --sign "${identity:--}" "$timestamp")
if [ -n "$identity" ]; then options+=(--options runtime); fi
codesign "${options[@]}" "$sparkle/Versions/B/Autoupdate" "$sparkle/Versions/B/Updater.app" "$sparkle" "$app"
codesign --verify --deep --strict "$app"
if [ "$configuration" = Release ] && strings -a "$app/Contents/MacOS/M8Write" | grep -F "$HOME/" >/dev/null; then
  echo "The app contains paths from your home folder." >&2
  exit 1
fi
echo "Built $app"

if $install; then
  pkill -x M8Write 2>/dev/null || true
  rm -rf "/Applications/$name.app"
  ditto "$app" "/Applications/$name.app"
  open "/Applications/$name.app"
  echo "Installed /Applications/$name.app"
fi
