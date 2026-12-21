#!/bin/bash
# Builds a release Zap.app bundle and installs it into /Applications, so it
# runs as a normal standalone app (Spotlight/Dock/Finder launchable) instead
# of only from .build/ inside the project checkout.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="Zap"
INSTALL_DIR="${ZAP_INSTALL_DIR:-/Applications}"
DEST="$INSTALL_DIR/$APP_NAME.app"

echo "==> building release bundle"
"$ROOT_DIR/scripts/build_app.sh" release

SRC="$ROOT_DIR/.build/$APP_NAME.app"
if [ ! -d "$SRC" ]; then
  echo "error: built bundle not found at $SRC" >&2
  exit 1
fi

# Stage on the destination volume. Only move the working application after
# the new copy has passed signature verification.
if [ -L "$DEST" ] || { [ -e "$DEST" ] && [ ! -d "$DEST" ]; }; then
  echo "error: unexpected destination at $DEST" >&2
  exit 1
fi
if [ -d "$DEST" ] && [ "$(plutil -extract CFBundleIdentifier raw "$DEST/Contents/Info.plist")" != "net.youngsam.zap" ]; then
  echo "error: refusing to replace a different app at $DEST" >&2
  exit 1
fi
STAGE="$(mktemp -d "$INSTALL_DIR/.zap-install.XXXXXXXX")"
BACKUP="$STAGE/previous.app"
cleanup() {
  if [ -d "$BACKUP" ]; then
    if [ -e "$DEST" ] || ! mv "$BACKUP" "$DEST"; then
      echo "Previous installation kept at $BACKUP" >&2
      return
    fi
  fi
  rm -rf "$STAGE"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
ditto "$SRC" "$STAGE/$APP_NAME.app"
codesign --verify --deep --strict "$STAGE/$APP_NAME.app"
if [ -d "$DEST" ]; then
  mv "$DEST" "$BACKUP"
fi
mv "$STAGE/$APP_NAME.app" "$DEST"
if [ -d "$BACKUP" ]; then
  mv "$BACKUP" "$STAGE/retired.app"
fi
echo "==> done: $DEST"
