#!/usr/bin/env bash
set -euo pipefail

FLUTTER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILT_PRODUCTS_DIR="${BUILT_PRODUCTS_DIR:-}"
CONTENTS_FOLDER_PATH="${CONTENTS_FOLDER_PATH:-}"
if [[ -z "$BUILT_PRODUCTS_DIR" || -z "$CONTENTS_FOLDER_PATH" ]]; then
  echo "[bundle-lite-tray] Xcode build variables are missing; skipping."
  exit 0
fi

DEST="$BUILT_PRODUCTS_DIR/$CONTENTS_FOLDER_PATH/Library/LoginItems/P2WLANLiteTray.app"
"$FLUTTER_DIR/scripts/build_lite_tray_macos.sh" --output "$DEST"
