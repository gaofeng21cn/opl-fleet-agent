#!/bin/zsh
set -euo pipefail

ROOT_DIR="${0:A:h:h}"
DIST_DIR="$ROOT_DIR/dist"
APP_NAME="OPL Fleet Agent.app"
DMG_NAME="${OPL_FLEET_AGENT_DMG_NAME:-OPL-Fleet-Agent.dmg}"
DMG_PATH="$DIST_DIR/$DMG_NAME"
CHECKSUM_PATH="$DMG_PATH.sha256"
SIGNING_IDENTITY="${OPL_FLEET_AGENT_SIGNING_IDENTITY:--}"
SKIP_APP_BUILD="${OPL_FLEET_AGENT_SKIP_APP_BUILD:-0}"
STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/opl-fleet-agent-dmg.XXXXXX")"

cleanup() {
  rm -rf "$STAGING_DIR"
}
trap cleanup EXIT INT TERM

if [[ "$SKIP_APP_BUILD" == "1" ]]; then
  if [[ ! -d "$DIST_DIR/$APP_NAME" ]]; then
    echo "Prebuilt app not found: $DIST_DIR/$APP_NAME" >&2
    exit 1
  fi
else
  OPL_FLEET_AGENT_ARCHS="${OPL_FLEET_AGENT_ARCHS:-arm64 x86_64}" \
    "$ROOT_DIR/scripts/build-app.sh"
fi

ditto "$DIST_DIR/$APP_NAME" "$STAGING_DIR/$APP_NAME"
ln -s /Applications "$STAGING_DIR/Applications"

rm -f "$DMG_PATH" "$CHECKSUM_PATH"
for attempt in 1 2 3 4 5; do
  if hdiutil create \
    -volname "OPL Fleet Agent" \
    -srcfolder "$STAGING_DIR" \
    -format UDZO \
    -ov \
    "$DMG_PATH"; then
    break
  fi
  if [[ "$attempt" -eq 5 ]]; then
    echo "hdiutil create failed after 5 attempts: $DMG_PATH" >&2
    exit 1
  fi
  rm -f "$DMG_PATH"
  sleep "$attempt"
done

sync
for attempt in 1 2 3 4 5; do
  if hdiutil verify "$DMG_PATH"; then
    break
  fi
  if [[ "$attempt" -eq 5 ]]; then
    echo "hdiutil verify failed after 5 attempts: $DMG_PATH" >&2
    exit 1
  fi
  sleep "$attempt"
done

if [[ "$SIGNING_IDENTITY" != "-" ]]; then
  codesign --force --sign "$SIGNING_IDENTITY" --timestamp "$DMG_PATH"
  codesign --verify --verbose=2 "$DMG_PATH"
fi

(
  cd "$DIST_DIR"
  shasum -a 256 "$DMG_NAME" > "$DMG_NAME.sha256"
)

echo "$DMG_PATH"
echo "$CHECKSUM_PATH"
