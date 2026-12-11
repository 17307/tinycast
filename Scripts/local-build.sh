#!/bin/bash
# Downstream fork helper: sync with upstream, run tests, build Release app/DMG, and install locally.
set -euo pipefail

cd "$(dirname "$0")/.." || exit 1
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

CHANNEL="dev"
DO_SYNC=0
DO_TEST=0
DO_TEST_ALL=0
DO_DMG=0
DO_INSTALL=0
VERSION_OVERRIDE=""
IDENTITY="Tinycast Self-Signed"
DERIVED="build/DerivedData"
ARCH="$(uname -m)"

usage() {
    cat <<'EOF'
Usage: ./Scripts/local-build.sh [options]

Options:
  --sync                  Fetch upstream, fast-forward main, and rebase current branch onto main
  --channel <dev|stable>  Target channel (default: dev, isolated from /Applications/Tinycast.app)
  --test                  Run clipboard unit tests before building Release
  --test-all              Run full TinycastTests suite before building Release
  --dmg                   Package a DMG into build/
  --install               Replace /Applications/<App>.app and relaunch it
  --version <semver>      Override MARKETING_VERSION (default: project.yml)
  -h, --help              Show this help

Examples:
  ./Scripts/local-build.sh --dmg
  ./Scripts/local-build.sh --sync --test --install
  ./Scripts/local-build.sh --channel stable --dmg --install
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --sync) DO_SYNC=1; shift ;;
        --channel)
            CHANNEL="${2:?missing value for --channel}"
            shift 2
            ;;
        --test) DO_TEST=1; shift ;;
        --test-all) DO_TEST_ALL=1; shift ;;
        --dmg) DO_DMG=1; shift ;;
        --install) DO_INSTALL=1; shift ;;
        --version)
            VERSION_OVERRIDE="${2:?missing value for --version}"
            shift 2
            ;;
        -h|--help) usage; exit 0 ;;
        *) echo "✗ Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
done

case "$CHANNEL" in
    dev)
        PRODUCT_NAME="Tinycast Dev"
        BUNDLE_ID="com.abueammar.tinycast.dev"
        URL_SCHEME="tinycast-dev"
        DICTATION_NAME="Tinycast Dev Dictation"
        DMG_PREFIX="Tinycast-Dev"
        ;;
    stable)
        PRODUCT_NAME="Tinycast"
        BUNDLE_ID="com.abueammar.tinycast"
        URL_SCHEME="tinycast"
        DICTATION_NAME="Tinycast Dictation"
        DMG_PREFIX="Tinycast"
        ;;
    *)
        echo "✗ Invalid --channel '$CHANNEL' (expected 'dev' or 'stable')." >&2
        exit 2
        ;;
esac

if [[ "$DO_SYNC" -eq 1 ]]; then
    CURRENT_BRANCH="$(git symbolic-ref --short HEAD)"
    if [[ "$CURRENT_BRANCH" == "main" ]]; then
        echo "✗ Refusing to sync while on 'main'; switch to your patch branch (e.g. 'custom')." >&2
        exit 1
    fi
    echo "▸ Syncing main with upstream/main and rebasing '$CURRENT_BRANCH'…"
    git fetch upstream
    git branch -f main upstream/main
    git rebase main
fi

if ! security find-identity -p codesigning | grep -q "$IDENTITY"; then
    echo "✗ '$IDENTITY' code-signing identity not found — create it once (docs/signing.md)." >&2
    exit 1
fi

if [[ "$DO_TEST_ALL" -eq 1 ]]; then
    echo "▸ Running full test suite…"
    find "$DERIVED/Build/Products/Debug" -name '*.cstemp' -delete 2>/dev/null || true
    xcodebuild test -project Tinycast.xcodeproj -scheme Tinycast \
        -destination "platform=macOS,arch=$ARCH" \
        -derivedDataPath "$DERIVED" -quiet \
        OTHER_CODE_SIGN_FLAGS="--timestamp=none"
elif [[ "$DO_TEST" -eq 1 ]]; then
    echo "▸ Running clipboard test suites…"
    find "$DERIVED/Build/Products/Debug" -name '*.cstemp' -delete 2>/dev/null || true
    xcodebuild test -project Tinycast.xcodeproj -scheme Tinycast \
        -destination "platform=macOS,arch=$ARCH" \
        -derivedDataPath "$DERIVED" -quiet \
        OTHER_CODE_SIGN_FLAGS="--timestamp=none" \
        -only-testing:TinycastTests/ClipboardCoordinatorTests \
        -only-testing:TinycastTests/ClipboardTests \
        -only-testing:TinycastTests/ClipboardSearchTests
fi

echo "▸ Building Release '$PRODUCT_NAME.app' ($BUNDLE_ID, $ARCH)…"
find "$DERIVED/Build/Products/Release" -name '*.cstemp' -delete 2>/dev/null || true

BUILD_ARGS=(
    -project Tinycast.xcodeproj
    -scheme Tinycast
    -configuration Release
    -destination "platform=macOS,arch=$ARCH"
    -derivedDataPath "$DERIVED"
    "ARCHS=$ARCH"
    ONLY_ACTIVE_ARCH=YES
    CODE_SIGN_STYLE=Manual
    "CODE_SIGN_IDENTITY=$IDENTITY"
    OTHER_CODE_SIGN_FLAGS="--timestamp=none"
    "PRODUCT_NAME=$PRODUCT_NAME"
    "TINYCAST_BUNDLE_IDENTIFIER=$BUNDLE_ID"
    "TINYCAST_URL_SCHEME=$URL_SCHEME"
    "DICTATION_EXECUTABLE_NAME=$DICTATION_NAME"
    -quiet
)
if [[ -n "$VERSION_OVERRIDE" ]]; then
    BUILD_ARGS+=("MARKETING_VERSION=$VERSION_OVERRIDE")
fi

xcodebuild "${BUILD_ARGS[@]}" build

BUILT_APP="$DERIVED/Build/Products/Release/$PRODUCT_NAME.app"
OUT_APP="build/$PRODUCT_NAME.app"
rm -rf "$OUT_APP"
ditto "$BUILT_APP" "$OUT_APP"
echo "✓ Built $OUT_APP"

if [[ "$DO_DMG" -eq 1 ]]; then
    VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$OUT_APP/Contents/Info.plist")"
    DMG="build/${DMG_PREFIX}-${VERSION}.dmg"
    echo "▸ Packaging ${DMG}…"
    Scripts/make-dmg.sh "$OUT_APP" "$DMG"
    echo "✓ Packaged $DMG"
fi

if [[ "$DO_INSTALL" -eq 1 ]]; then
    DEST="/Applications/$PRODUCT_NAME.app"
    echo "▸ Installing to ${DEST}…"
    osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        pgrep -f "$DEST/Contents/MacOS/" >/dev/null 2>&1 || break
        sleep 0.3
    done
    rm -rf "$DEST"
    ditto "$OUT_APP" "$DEST"
    open -a "$DEST"
    echo "✓ Installed and launched $DEST"
fi
