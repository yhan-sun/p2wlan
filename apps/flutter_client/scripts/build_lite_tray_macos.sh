#!/usr/bin/env bash
set -euo pipefail

FLUTTER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT_DIR="$(cd "$FLUTTER_DIR/../.." && pwd)"
OUTPUT=""
ARCHS=("arm64" "x86_64")
IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:-${CODE_SIGN_IDENTITY:--}}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --output)
      [[ $# -ge 2 ]] || { echo "Missing value for --output" >&2; exit 2; }
      OUTPUT="$2"
      shift 2
      ;;
    --archs)
      [[ $# -ge 2 ]] || { echo "Missing value for --archs" >&2; exit 2; }
      read -r -a ARCHS <<< "$2"
      shift 2
      ;;
    -h|--help)
      cat <<'USAGE'
Usage:
  build_lite_tray_macos.sh --output <P2WLANLiteTray.app> [--archs "arm64 x86_64"]

Builds the fixed-layout, signed macOS menu bar helper used by the release-ui
handoff. Production callers must use the fixed nested path inside P2WLAN.app;
this script only accepts an output path during packaging/tests.
USAGE
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2
      ;;
  esac
done

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "build_lite_tray_macos.sh requires macOS" >&2
  exit 1
fi
if [[ -z "$OUTPUT" ]]; then
  echo "Missing --output <P2WLANLiteTray.app>" >&2
  exit 2
fi

VERSION="${FLUTTER_BUILD_NAME:-}"
BUILD_NUMBER="${FLUTTER_BUILD_NUMBER:-}"
if [[ -z "$VERSION" || -z "$BUILD_NUMBER" ]]; then
  PUBSPEC="$FLUTTER_DIR/pubspec.yaml"
  RAW_VERSION="$(awk '/^version:[[:space:]]*/ { sub(/^version:[[:space:]]*/, ""); print; exit }' "$PUBSPEC")"
  VERSION="${VERSION:-${RAW_VERSION%%+*}}"
  if [[ "$RAW_VERSION" == *+* ]]; then
    BUILD_NUMBER="${BUILD_NUMBER:-${RAW_VERSION##*+}}"
  else
    BUILD_NUMBER="${BUILD_NUMBER:-1}"
  fi
fi
if [[ ! "$VERSION" =~ ^[0-9]+(\.[0-9]+){2}([.-][0-9A-Za-z]+)*$ ]]; then
  echo "Invalid helper version: $VERSION" >&2
  exit 1
fi
if [[ ! "$BUILD_NUMBER" =~ ^[0-9]+$ ]]; then
  echo "Invalid helper build number: $BUILD_NUMBER" >&2
  exit 1
fi
if [[ -z "$IDENTITY" ]]; then IDENTITY="-"; fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/p2wlan-lite-tray-build.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
SDK="$(xcrun --sdk macosx --show-sdk-path)"
SOURCES=(
  "$FLUTTER_DIR/macos/Runner/LiteTrayShared.swift"
  "$FLUTTER_DIR/macos/Runner/LiteTrayValidation.swift"
  "$FLUTTER_DIR/macos/LiteTray/Sources/LiteTrayMain.swift"
)

for arch in "${ARCHS[@]}"; do
  case "$arch" in
    arm64|x86_64) ;;
    *) echo "Unsupported helper architecture: $arch" >&2; exit 1 ;;
  esac
  xcrun swiftc \
    -O -gnone -parse-as-library -swift-version 5 \
    -target "${arch}-apple-macos12.0" \
    -sdk "$SDK" \
    -module-name P2WLANLiteTray \
    -framework Cocoa -framework Security \
    -o "$TMP/p2wlan-lite-tray-$arch" \
    "${SOURCES[@]}"
done
if [[ "${#ARCHS[@]}" -eq 1 ]]; then
  install -m 0755 "$TMP/p2wlan-lite-tray-${ARCHS[0]}" "$TMP/p2wlan-lite-tray"
else
  lipo -create \
    $(for arch in "${ARCHS[@]}"; do printf '%s ' "$TMP/p2wlan-lite-tray-$arch"; done) \
    -output "$TMP/p2wlan-lite-tray"
fi

rm -rf "$OUTPUT"
mkdir -p "$OUTPUT/Contents/MacOS" "$OUTPUT/Contents/Resources"
install -m 0755 "$TMP/p2wlan-lite-tray" "$OUTPUT/Contents/MacOS/p2wlan-lite-tray"
/usr/bin/sed \
  -e "s/__VERSION__/${VERSION}/g" \
  -e "s/__BUILD__/${BUILD_NUMBER}/g" \
  "$FLUTTER_DIR/macos/LiteTray/Info.plist" > "$OUTPUT/Contents/Info.plist"
ICON="$FLUTTER_DIR/assets/tray_icon_macos_on.png"
if [[ -f "$ICON" ]]; then
  install -m 0644 "$ICON" "$OUTPUT/Contents/Resources/tray_icon.png"
fi
/usr/bin/plutil -lint "$OUTPUT/Contents/Info.plist" >/dev/null

# The helper is always signed before it is copied into the signed outer app.
if [[ "$IDENTITY" == "-" ]]; then
  codesign --force --sign - --identifier com.p2wlan.client.lite-tray "$OUTPUT"
else
  codesign --force --sign "$IDENTITY" --identifier com.p2wlan.client.lite-tray "$OUTPUT"
fi
codesign --verify --strict --verbose=2 "$OUTPUT" >/dev/null
echo "[build-lite-tray] app_version=$VERSION build=$BUILD_NUMBER archs=${ARCHS[*]} output=$OUTPUT"
