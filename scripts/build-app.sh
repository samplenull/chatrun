#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PACKAGE="$ROOT/macos/ChatRun"
MODE=dev
case "$#" in
  0) ;;
  1) case "$1" in
    --dev) MODE=dev ;;
    --motion) MODE=motion ;;
    --stable) MODE=stable ;;
    -h|--help) echo "Usage: bash scripts/build-app.sh [--dev|--stable|--motion]"; exit 0 ;;
    *) echo "Unknown build mode" >&2; exit 2 ;;
  esac ;;
  *) echo "Expected at most one build mode" >&2; exit 2 ;;
esac
[[ "$(uname -s)" == Darwin ]] || { echo "ChatRun requires macOS." >&2; exit 1; }

NAME=ChatRunDev
DISPLAY='ChatRun Dev'
ID=com.samplenull.chatrun.dev
CONFIG=debug
BUILD_FLAGS=()
ICON_MODE="$MODE"
if [[ "$MODE" == motion ]]; then
  NAME=ChatRunMotion
  DISPLAY='ChatRun Motion'
  ID=com.samplenull.chatrun.motion
  ICON_MODE=dev
  CONFIG=release
  BUILD_FLAGS=(-Xswiftc -DMOTION_LAB)
fi
if [[ "$MODE" == stable ]]; then
  NAME=ChatRun
  DISPLAY=ChatRun
  ID=com.samplenull.chatrun
  CONFIG=release
fi
VERSION=0.2.0
BUILD="$(git -C "$ROOT" rev-list --count HEAD)"
COMMIT="$(git -C "$ROOT" rev-parse HEAD)"
BRANCH="$(git -C "$ROOT" symbolic-ref --quiet --short HEAD || printf detached)"
BUILT_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# Shared local identity convention from EchoChronicles and Bluetti Monitor.
IDENTITY="${SIGN_IDENTITY:-}"
IDENTITY_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/local-macos-signing/identity"
if [[ -z "$IDENTITY" && "${GITHUB_ACTIONS:-}" != true && ( -e "$IDENTITY_FILE" || -L "$IDENTITY_FILE" ) ]]; then
  [[ -f "$IDENTITY_FILE" && -r "$IDENTITY_FILE" ]] || { echo "Local signing identity is unreadable." >&2; exit 1; }
  # Read exactly one line; allow a missing final newline but reject extra lines.
  {
    IFS= read -r IDENTITY || [[ -n "$IDENTITY" ]] || { echo "Empty signing identity." >&2; exit 1; }
    EXTRA=
    if IFS= read -r EXTRA || [[ -n "$EXTRA" ]]; then
      echo "Signing identity must contain exactly one line." >&2
      exit 1
    fi
  } < "$IDENTITY_FILE"
  [[ "$IDENTITY" != "-" ]] || { echo "Use SIGN_IDENTITY=- for explicit ad-hoc signing." >&2; exit 1; }
fi
if [[ -n "$IDENTITY" ]]; then
  [[ "$IDENTITY" =~ [^[:space:]] && "$IDENTITY" != *$'\n'* && "$IDENTITY" != *$'\r'* ]] || { echo "Invalid signing identity." >&2; exit 1; }
fi
IDENTITY="${IDENTITY:--}"
SIGN=(--force --sign "$IDENTITY")
if [[ "$IDENTITY" != "-" ]]; then
  SIGN+=(--timestamp=none)
  echo "Signing: configured certificate"
else
  echo "Signing: ad-hoc"
fi

swift build --package-path "$PACKAGE" --configuration "$CONFIG" --product ChatRun ${BUILD_FLAGS[@]+"${BUILD_FLAGS[@]}"}
BIN="$(swift build --package-path "$PACKAGE" --configuration "$CONFIG" --show-bin-path)"
mkdir -p "$ROOT/build"
WORK="$(mktemp -d "$ROOT/build/.chatrun-build.XXXXXXXX")"
APP="$WORK/$NAME.app"
DEST="$ROOT/build/$NAME.app"
BACKUP="$WORK/previous.app"
cleanup() {
  local result=$?
  trap - EXIT
  if [[ -d "$BACKUP" && ! -e "$DEST" && ! -L "$DEST" ]]; then
    mv "$BACKUP" "$DEST" || { echo "Previous build retained at $BACKUP" >&2; exit 1; }
  fi
  rm -rf "$WORK"
  exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/ChatRun" "$APP/Contents/MacOS/ChatRun"
chmod 755 "$APP/Contents/MacOS/ChatRun"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$ID</string>
  <key>CFBundleName</key><string>$DISPLAY</string>
  <key>CFBundleDisplayName</key><string>$DISPLAY</string>
  <key>CFBundleExecutable</key><string>ChatRun</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
/usr/bin/plutil -insert ChatRunGitBranch -string "$BRANCH" "$APP/Contents/Info.plist"
/usr/bin/plutil -insert ChatRunGitCommit -string "$COMMIT" "$APP/Contents/Info.plist"
/usr/bin/plutil -insert ChatRunBuiltAt -string "$BUILT_AT" "$APP/Contents/Info.plist"
/usr/bin/plutil -lint "$APP/Contents/Info.plist"
ICONSET="$WORK/AppIcon.iconset"
mkdir "$ICONSET"
swift "$PACKAGE/Branding/render-icon.swift" "$ICONSET" "$ICON_MODE"
/usr/bin/iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
# Do not expose the configured certificate name in codesign diagnostics.
if ! /usr/bin/codesign "${SIGN[@]}" "$APP" >"$WORK/sign.log" 2>&1; then
  echo "Code signing failed. Check the configured identity and keychain." >&2
  exit 1
fi
/usr/bin/codesign --verify --strict "$APP"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")" == "$ID" ]]
[[ ! -L "$DEST" ]] || { echo "Refusing build destination symlink." >&2; exit 1; }
if [[ -e "$DEST" ]]; then
  [[ -d "$DEST" && "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$DEST/Contents/Info.plist")" == "$ID" ]] || { echo "Unexpected build destination." >&2; exit 1; }
  mv "$DEST" "$BACKUP"
fi
mv "$APP" "$DEST"
printf 'Built: %s\nVersion: %s (%s)\nGit: %s\n' "$DEST" "$VERSION" "$BUILD" "$COMMIT"
