#!/bin/zsh
set -euo pipefail

PROJECT_ROOT=${0:A:h:h}
DIST_DIR="$PROJECT_ROOT/dist"
APP="$DIST_DIR/NotchIsland.app"
INSTALL_DIR="$HOME/Applications"
INSTALLED_APP="$INSTALL_DIR/NotchIsland.app"
SWIFTPM_OPTIONS=()
DO_INSTALL=1
BUILD_STAGING=""
INSTALL_STAGING=""

for arg in "$@"; do
    case "$arg" in
        --disable-sandbox) SWIFTPM_OPTIONS+=(--disable-sandbox) ;;
        --no-install) DO_INSTALL=0 ;;
        *)
            print -u2 "用法：scripts/build-app.sh [--disable-sandbox] [--no-install]"
            exit 2
            ;;
    esac
done

cleanup() {
    if [[ -n "$BUILD_STAGING" ]]; then rm -rf -- "$BUILD_STAGING"; fi
    if [[ -n "$INSTALL_STAGING" ]]; then rm -rf -- "$INSTALL_STAGING"; fi
}
trap cleanup EXIT

publish_app() {
    # 构建和安装分别在目标目录中暂存，确保同一卷上的重命名和替换是原子的。
    swift -e '
        import Darwin
        let staged = CommandLine.arguments[1]
        let destination = CommandLine.arguments[2]
        if renamex_np(staged, destination, UInt32(RENAME_EXCL)) != 0 {
            guard errno == EEXIST, renamex_np(staged, destination, UInt32(RENAME_SWAP)) == 0 else {
                perror("Could not publish NotchIsland.app")
                exit(1)
            }
        }
    ' "$1" "$2"
}

cd "$PROJECT_ROOT"
swift build "${SWIFTPM_OPTIONS[@]}" --configuration release --arch arm64 --product NotchIsland
swift build "${SWIFTPM_OPTIONS[@]}" --configuration release --arch arm64 --product notch-ctl
BIN_DIRECTORY=$(swift build "${SWIFTPM_OPTIONS[@]}" --configuration release --arch arm64 --show-bin-path)

mkdir -p "$DIST_DIR"
BUILD_STAGING=$(mktemp -d "$DIST_DIR/.notchisland-build.XXXXXX")
STAGED_APP="$BUILD_STAGING/NotchIsland.app"
mkdir -p "$STAGED_APP/Contents/MacOS" "$STAGED_APP/Contents/Resources"
cp "$BIN_DIRECTORY/NotchIsland" "$STAGED_APP/Contents/MacOS/NotchIsland"
cp "$BIN_DIRECTORY/notch-ctl" "$STAGED_APP/Contents/MacOS/notch-ctl"
strip -x "$STAGED_APP/Contents/MacOS/NotchIsland" "$STAGED_APP/Contents/MacOS/notch-ctl"
chmod 755 "$STAGED_APP/Contents/MacOS/notch-ctl"
cp "$PROJECT_ROOT/Resources/Info.plist" "$STAGED_APP/Contents/Info.plist"
if [[ -f "$PROJECT_ROOT/Resources/AppIcon.icns" ]]; then
    cp "$PROJECT_ROOT/Resources/AppIcon.icns" "$STAGED_APP/Contents/Resources/AppIcon.icns"
fi
plutil -lint "$STAGED_APP/Contents/Info.plist"

SIGN_IDENTITY="${NOTCHISLAND_SIGN_IDENTITY:--}"
codesign --force --sign "$SIGN_IDENTITY" --timestamp=none "$STAGED_APP/Contents/MacOS/notch-ctl"
codesign --force --sign "$SIGN_IDENTITY" --timestamp=none "$STAGED_APP"
codesign --verify --deep --strict "$STAGED_APP"
publish_app "$STAGED_APP" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

if (( DO_INSTALL )); then
    mkdir -p "$INSTALL_DIR"
    INSTALL_STAGING=$(mktemp -d "$INSTALL_DIR/.notchisland-install.XXXXXX")
    ditto "$APP" "$INSTALL_STAGING/NotchIsland.app"
    codesign --verify --deep --strict "$INSTALL_STAGING/NotchIsland.app"
    publish_app "$INSTALL_STAGING/NotchIsland.app" "$INSTALLED_APP"
    codesign --verify --deep --strict "$INSTALLED_APP"
    print -r -- "$INSTALLED_APP"
else
    print -r -- "$APP"
fi
