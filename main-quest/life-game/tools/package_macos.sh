#!/usr/bin/env bash
# Build a local macOS .app bundle for Life Game.
#
# How Godot packaging works:
# - Export templates are precompiled engine binaries for each platform/version.
#   They live outside the project (in Godot's user data folder) and must match
#   the editor version exactly (4.7.2 here). The editor installs them from
#   Editor -> Manage Export Templates.
# - An export preset (export_presets.cfg in the project) stores the platform
#   settings: app name, icon, bundle identifier, architecture, signing, and
#   output path. This script asks Godot to use the preset named "macOS".
# - --headless --export-release runs the same exporter without opening the
#   editor UI, then quits. This is what makes packaging reproducible/scriptable.
# - A .app is actually a folder ("bundle"): Contents/MacOS/<executable>,
#   Contents/Resources/ (including the .pck game data and icon), and
#   Contents/Info.plist (macOS metadata). Finder shows it as one app.
# - The preset uses Godot's built-in ad-hoc code signature: enough for a local
#   Apple Silicon build to launch without an Apple Developer certificate, but
#   not notarized for distribution to other Macs. Ad-hoc signing is why we can
#   still run `codesign --verify` on the result.
# - builds/ is gitignored: generated binaries don't belong in source control.

set -euo pipefail

# Resolve paths from this script's own location, so it works from any cwd.
# tools/package_macos.sh -> project root is one directory up.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

# Overridable for machines where Godot lives elsewhere (e.g. GODOT_BIN=...).
GODOT_BIN="${GODOT_BIN:-/Applications/Godot.app/Contents/MacOS/Godot}"
# Godot stores templates under ~/Library/Application Support/Godot on macOS,
# in a folder named after the exact engine version. GODOT_TEMPLATES_DIR
# overrides only this preflight check (used to test the missing-template
# error path); it does not change where Godot's exporter looks.
GODOT_TEMPLATES_DIR="${GODOT_TEMPLATES_DIR:-$HOME/Library/Application Support/Godot/export_templates/4.7.2.stable}"
PRESET_NAME="macOS"
BUILD_DIR="$PROJECT_DIR/builds"
# The .app path matches the export_path in export_presets.cfg. Spaces are
# deliberately quoted everywhere below.
APP_PATH="$BUILD_DIR/Life Game.app"
BUNDLE_EXECUTABLE="$APP_PATH/Contents/MacOS/Life Game"

echo "==> Checking Godot 4.7.2..."
if [[ ! -x "$GODOT_BIN" ]]; then
    echo "Error: Godot binary not found or not executable: $GODOT_BIN" >&2
    echo "Set GODOT_BIN=/path/to/Godot to point at your Godot app." >&2
    exit 1
fi
GODOT_VERSION="$("$GODOT_BIN" --version 2>/dev/null || true)"
if [[ "$GODOT_VERSION" != *"4.7.2"* ]]; then
    echo "Error: expected Godot 4.7.2, found: ${GODOT_VERSION:-unknown}" >&2
    exit 1
fi
echo "    $GODOT_VERSION"

echo "==> Checking macOS export templates..."
if [[ ! -d "$GODOT_TEMPLATES_DIR" ]]; then
    echo "Error: Godot 4.7.2 export templates are not installed." >&2
    echo "Open Godot: Editor -> Manage Export Templates -> Download and Install," >&2
    echo "or unpack official 4.7.2 templates into:" >&2
    echo "  $GODOT_TEMPLATES_DIR" >&2
    exit 1
fi
# Godot's macOS exporter looks for this exact file: the official 4.7.2 macOS
# template is a universal (arm64 + x86_64) binary zip named macos.zip.
if [[ ! -r "$GODOT_TEMPLATES_DIR/macos.zip" ]]; then
    echo "Error: macOS export template macos.zip not found in $GODOT_TEMPLATES_DIR" >&2
    echo "Install the Godot 4.7.2 export templates via Editor -> Manage Export Templates." >&2
    exit 1
fi

echo "==> Running headless game tests..."
"$GODOT_BIN" --headless --path "$PROJECT_DIR" --script res://tests/test_runner.gd

echo "==> Exporting macOS app (release)..."
# Remove the previous bundle so the export starts clean and replaces it.
rm -rf "$APP_PATH"
mkdir -p "$BUILD_DIR"
# .gdignore tells Godot's project/resource scanner to skip this folder. Without
# it, an app bundle generated inside the project (the .icns icon, etc.) would
# be scanned and packed back into the game data on the next export.
touch "$BUILD_DIR/.gdignore"
"$GODOT_BIN" --headless --path "$PROJECT_DIR" --export-release "$PRESET_NAME" "$APP_PATH"

echo "==> Verifying app bundle..."
if [[ ! -d "$APP_PATH" ]]; then
    echo "Error: export did not produce an app bundle at: $APP_PATH" >&2
    exit 1
fi
if [[ ! -x "$BUNDLE_EXECUTABLE" ]]; then
    echo "Error: bundle executable missing or not executable: $BUNDLE_EXECUTABLE" >&2
    exit 1
fi
# Validate the code signature and its seal over the bundle contents.
codesign --verify --deep --strict "$APP_PATH"
# `codesign -dv` prints details to stderr; require the ad-hoc signature mark.
CODESIGN_INFO="$(codesign -dv "$APP_PATH" 2>&1 || true)"
if [[ "$CODESIGN_INFO" != *"Signature=adhoc"* ]]; then
    echo "Error: expected an ad-hoc signature, got:" >&2
    echo "$CODESIGN_INFO" >&2
    exit 1
fi

echo "    Signed:     ad-hoc"
echo "    Bundle:     $APP_PATH"
echo "    Executable: $BUNDLE_EXECUTABLE"
echo
echo "Built: $APP_PATH"
echo "Open with: open \"$APP_PATH\""
