#!/bin/bash
set -euo pipefail

BUILD_DIR=${1:?Build directory required}
DMG_PATH=${2:?DMG path required}
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
APP="$BUILD_DIR/WorkInsight Tracker.app"
ENTITLEMENTS="$ROOT/macos/Runner/Release.entitlements"
VOLUME_NAME="WorkInsight Tracker"
WORK=""
MOUNT=""

cleanup() {
    local status=$1
    trap - EXIT
    if [[ -n "$MOUNT" ]] && mount | grep -Fq " on $MOUNT ("; then
        hdiutil detach "$MOUNT" || { echo "ERROR: Could not detach $MOUNT" >&2; status=1; }
    fi
    if [[ -n "$WORK" ]]; then
        # Also detach create-dmg's randomly named mount if it failed mid-build.
        hdiutil info -plist > "$WORK/images.plist" || {
            echo "ERROR: Could not inspect mounts; preserving $WORK" >&2; exit 1;
        }
        python3 -c '
import plistlib, sys
with open(sys.argv[1], "rb") as source:
    images = plistlib.load(source)["images"]
for image in images:
    if image.get("image-path", "").startswith(sys.argv[2] + "/"):
        entities = image.get("system-entities", [])
        if entities:
            print(entities[0]["dev-entry"])
' "$WORK/images.plist" "$WORK" > "$WORK/devices" || {
            echo "ERROR: Could not identify mounts; preserving $WORK" >&2; exit 1;
        }
        while IFS= read -r device; do
            hdiutil detach "$device" || {
                echo "ERROR: Could not detach $device; preserving $WORK" >&2
                exit 1
            }
        done < "$WORK/devices"
        if mount | grep -Fq " on $WORK/"; then
            echo "ERROR: Refusing to remove mounted staging directory $WORK" >&2
            exit 1
        fi
        rm -rf "$WORK"
    fi
    exit "$status"
}
trap 'cleanup "$?"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

[[ -d "$APP" ]] || { echo "Missing app: $APP" >&2; exit 1; }
[[ "$DMG_PATH" == *.dmg ]] || { echo "DMG_NAME must end in .dmg" >&2; exit 1; }
mkdir -p "$(dirname "$DMG_PATH")"
DMG_PATH="$(cd "$(dirname "$DMG_PATH")" && pwd)/$(basename "$DMG_PATH")"
WORK="$(mktemp -d "$ROOT/build/dmg-stage.XXXXXX")"
MOUNT="$WORK/mount"
mkdir -p "$WORK/source" "$MOUNT"
rm -f "$DMG_PATH"

IDENTITY="${SIGN_IDENTITY:--}"
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    [[ "$SIGN_IDENTITY" == "Developer ID Application: "* ]] || {
        echo "SIGN_IDENTITY must be a Developer ID Application identity." >&2; exit 1;
    }
fi
sign_code() {
    if [[ "$IDENTITY" == - ]]; then
        codesign --force --sign - "$@"
    else
        codesign --force --sign "$IDENTITY" --options runtime --timestamp "$@"
    fi
}
# Sign nested code inside-out, then the app with only the Release entitlements.
while IFS= read -r -d '' framework; do
    sign_code "$framework"
done < <(find "$APP/Contents/Frameworks" -maxdepth 1 -name '*.framework' -print0)
sign_code --entitlements "$ENTITLEMENTS" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
codesign -d --entitlements :- "$APP" | tee "$WORK/entitlements.plist"
for entitlement in com.apple.security.app-sandbox com.apple.security.network.client; do
    [[ "$(/usr/libexec/PlistBuddy -c "Print :$entitlement" "$WORK/entitlements.plist")" == true ]] || {
        echo "Missing required entitlement: $entitlement" >&2; exit 1;
    }
done

PYTHON="$ROOT/build/dmg-tools/bin/python"
if [[ ! -x "$PYTHON" ]]; then
    python3 -m venv "$ROOT/build/dmg-tools"
fi
if ! "$PYTHON" -c 'import cairosvg, PIL, ds_store, mac_alias' >/dev/null 2>&1; then
    echo "Installing DMG artwork dependencies in build/dmg-tools (isolated virtualenv)."
    "$PYTHON" -m pip install -r tool/requirements-dmg.txt
fi
"$PYTHON" tool/make_dmg_background.py --output "$WORK/artwork"
# A multi-resolution TIFF lets Finder select 1x/2x at the same logical size.
tiffutil -cathidpicheck "$WORK/artwork/background.png" "$WORK/artwork/background@2x.png" \
    -out "$WORK/background.tiff"
ditto "$APP" "$WORK/source/WorkInsight Tracker.app"

if command -v create-dmg >/dev/null 2>&1; then
    # Configure the filesystem directly: Finder Apple Events can time out in CI
    # or while another Finder window is busy.
    create-dmg --volname "$VOLUME_NAME" \
        --volicon "$APP/Contents/Resources/AppIcon.icns" \
        --background "$WORK/background.tiff" \
        --app-drop-link 490 216 --skip-jenkins --skip-finalize \
        "$WORK/writable.dmg" "$WORK/source"
else
    echo "create-dmg unavailable; using hdiutil drag-install fallback."
    mkdir -p "$WORK/source/.background"
    cp "$WORK/background.tiff" "$WORK/source/.background/background.tiff"
    cp "$APP/Contents/Resources/AppIcon.icns" "$WORK/source/.VolumeIcon.icns"
    ln -s /Applications "$WORK/source/Applications"
    hdiutil create -volname "$VOLUME_NAME" -srcfolder "$WORK/source" \
        -ov -format UDRW "$WORK/writable.dmg"
fi

hdiutil attach "$WORK/writable.dmg" -readwrite -noautoopen -nobrowse -mountpoint "$MOUNT"
"$PYTHON" tool/style_dmg.py "$MOUNT"
SetFile -a C "$MOUNT"
hdiutil detach "$MOUNT"
hdiutil convert "$WORK/writable.dmg" -format UDZO -o "$DMG_PATH"

if [[ -n "${SIGN_IDENTITY:-}" && -n "${NOTARY_PROFILE:-}" ]]; then
    codesign --force --sign "$SIGN_IDENTITY" --timestamp "$DMG_PATH"
    xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG_PATH"
    xcrun stapler validate "$DMG_PATH"
    spctl -a -t open --context context:primary-signature -vv "$DMG_PATH"
fi

hdiutil verify "$DMG_PATH"
MOUNT="$WORK/mount"
hdiutil attach "$DMG_PATH" -readonly -nobrowse -mountpoint "$MOUNT"
ls -la "$MOUNT"
[[ -d "$MOUNT/WorkInsight Tracker.app" && -d "$MOUNT/.background" ]]
[[ "$(readlink "$MOUNT/Applications")" == /Applications ]]
codesign --verify --deep --strict --verbose=2 "$MOUNT/WorkInsight Tracker.app"
hdiutil detach "$MOUNT"
MOUNT=""
ls -lh "$DMG_PATH"
echo "DMG created at $DMG_PATH"
if [[ -z "${SIGN_IDENTITY:-}" ]]; then
    echo "First launch on another Mac: Open the app once, then System Settings -> Privacy & Security -> Open Anyway."
fi
