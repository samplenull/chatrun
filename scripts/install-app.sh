#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MODE=--dev
NAME=ChatRunDev
ID=com.samplenull.chatrun.dev
LAUNCH=1
for option in "$@"; do
  case "$option" in
    --dev) MODE=--dev; NAME=ChatRunDev; ID=com.samplenull.chatrun.dev ;;
    --motion) MODE=--motion; NAME=ChatRunMotion; ID=com.samplenull.chatrun.motion ;;
    --stable) MODE=--stable; NAME=ChatRun; ID=com.samplenull.chatrun ;;
    --no-launch) LAUNCH=0 ;;
    -h|--help) echo "Usage: bash scripts/install-app.sh [--dev|--stable|--motion] [--no-launch]"; exit 0 ;;
    *) echo "Unknown install option: $option" >&2; exit 2 ;;
  esac
done
[[ "$(uname -s)" == Darwin ]] || { echo "ChatRun requires macOS." >&2; exit 1; }
bash "$ROOT/scripts/build-app.sh" "$MODE"
SOURCE="$ROOT/build/$NAME.app"
APPLICATIONS="$HOME/Applications"
DEST="$APPLICATIONS/$NAME.app"
mkdir -p "$APPLICATIONS"
[[ ! -L "$DEST" ]] || { echo "Refusing app symlink." >&2; exit 1; }
if [[ -e "$DEST" ]]; then
  [[ -d "$DEST" && "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$DEST/Contents/Info.plist")" == "$ID" ]] || { echo "Refusing unrelated destination." >&2; exit 1; }
fi
WORK="$(mktemp -d "$APPLICATIONS/.chatrun-install.XXXXXXXX")"
STAGED="$WORK/$NAME.app"
BACKUP="$WORK/previous.app"
PUBLISHED=0
cleanup() {
  local result=$?
  trap - EXIT
  if [[ "$result" != 0 && "$PUBLISHED" == 1 ]]; then
    if [[ -d "$DEST" && ! -L "$DEST" ]]; then
      mv "$DEST" "$WORK/failed.app" || { echo "Rollback blocked; previous app retained at $BACKUP" >&2; exit 1; }
    fi
  fi
  if [[ -d "$BACKUP" && ! -e "$DEST" && ! -L "$DEST" ]]; then
    mv "$BACKUP" "$DEST" || { echo "Previous app retained at $BACKUP" >&2; exit 1; }
  fi
  rm -rf "$WORK"
  exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
ditto "$SOURCE" "$STAGED"
codesign --verify --strict "$STAGED"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$STAGED/Contents/Info.plist")" == "$ID" ]]

# Only the selected bundle receives a graceful quit request. The native
# runner must veto termination during execution when it is implemented.
swift - "$ID" "$DEST" <<'SWIFT'
import AppKit
import Foundation

let identifier = CommandLine.arguments[1]
let destination = URL(fileURLWithPath: CommandLine.arguments[2]).resolvingSymlinksInPath()
let running = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
guard running.allSatisfy({ $0.bundleURL?.resolvingSymlinksInPath() == destination }) else {
    FileHandle.standardError.write(Data("Another copy of the target bundle is running; quit it manually.\n".utf8))
    exit(1)
}
for app in running where !app.isTerminated { _ = app.terminate() }
let deadline = Date().addingTimeInterval(10)
while running.contains(where: { !$0.isTerminated }) && Date() < deadline {
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
}
guard NSRunningApplication.runningApplications(withBundleIdentifier: identifier).allSatisfy({ $0.isTerminated }) else {
    FileHandle.standardError.write(Data("Target app did not quit; installation refused.\n".utf8))
    exit(1)
}
SWIFT

if [[ -d "$DEST" ]]; then mv "$DEST" "$BACKUP"; fi
mv "$STAGED" "$DEST"
PUBLISHED=1
codesign --verify --strict "$DEST"
if [[ "$LAUNCH" == 1 ]]; then open "$DEST"; fi
printf 'Installed: %s\n' "$DEST"
