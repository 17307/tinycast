#!/bin/bash
# Build native Swift Tinycast extensions (.tcext) and install into DeveloperExtensions.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PKG_DIR="$REPO_ROOT/LocalExtensions"
SCRATCH="$REPO_ROOT/build/LocalExtensions"
OUT_DIR="$REPO_ROOT/build/LocalExtensions/bundles"

CHANNEL="stable"
DO_INSTALL=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --channel)
            CHANNEL="${2:?missing value for --channel}"
            shift 2
            ;;
        --install)
            DO_INSTALL=1
            shift
            ;;
        *)
            echo "Usage: $0 [--channel stable|dev] [--install]" >&2
            exit 2
            ;;
    esac
done

case "$CHANNEL" in
    stable) BUNDLE_ID="com.abueammar.tinycast" ;;
    dev)    BUNDLE_ID="com.abueammar.tinycast.dev" ;;
    *) echo "✗ Invalid channel: $CHANNEL" >&2; exit 2 ;;
esac

echo "▸ Syncing Tinycast extension protocol sources…"
mkdir -p "$PKG_DIR/Sources/ExtensionProtocol"
cp "$REPO_ROOT"/Tinycast/Features/Extensions/Model/Protocol/*.generated.swift \
   "$REPO_ROOT/Sources/ProcessIO/PipeFraming.swift" \
   "$PKG_DIR/Sources/ExtensionProtocol/"

echo "▸ Building Release native extension binaries…"
swift build --package-path "$PKG_DIR" --scratch-path "$SCRATCH" -c release
BIN_DIR="$(swift build --package-path "$PKG_DIR" --scratch-path "$SCRATCH" -c release --show-bin-path)"

pack_bundle() {
    local id="$1"
    local bundle="$OUT_DIR/${id}.tcext"
    rm -rf "$bundle"
    mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
    cp "$BIN_DIR/$id" "$bundle/Contents/MacOS/$id"
    chmod +x "$bundle/Contents/MacOS/$id"
    cp -R "$PKG_DIR/Resources/$id/"* "$bundle/Contents/Resources/"
    codesign --force --sign - "$bundle/Contents/MacOS/$id" >/dev/null 2>&1 || true
    echo "✓ Packed $bundle"
}

mkdir -p "$OUT_DIR"
pack_bundle "my-tools"
pack_bundle "pt-clip-llm"

if [[ "$DO_INSTALL" -eq 1 ]]; then
    DEST="$HOME/Library/Application Support/$BUNDLE_ID/DeveloperExtensions"
    mkdir -p "$DEST"
    for id in my-tools pt-clip-llm; do
        rm -rf "$DEST/${id}.tcext"
        ditto "$OUT_DIR/${id}.tcext" "$DEST/${id}.tcext"
        echo "✓ Installed $DEST/${id}.tcext"
    done
    defaults write "$BUNDLE_ID" extensionsEnabled -bool true
    defaults write "$BUNDLE_ID" extensionDeveloperMode -bool true
    echo "✓ Enabled extensions & developer mode for $BUNDLE_ID"
fi
