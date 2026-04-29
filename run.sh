#!/usr/bin/env zsh
# run.sh — build a fresh Release copy and (re)launch SleepScheduler.
# Usage: ./run.sh            # build + launch
#        ./run.sh --no-build # launch the existing ~/Applications copy as-is

set -euo pipefail

APP="$HOME/Applications/SleepScheduler.app"
PROJECT="$(dirname "$0")/SleepScheduler.xcodeproj"
BUILD_DIR="$(dirname "$0")/.build"

if [[ "${1:-}" != "--no-build" ]]; then
  echo "Building Release…"
  BUILD_DATE="$(date '+%Y-%m-%d %H:%M:%S %Z')"
  xcodebuild \
    -project "$PROJECT" \
    -scheme SleepScheduler \
    -configuration Release \
    -derivedDataPath "$BUILD_DIR" \
    SLEEP_SCHEDULER_BUILD_DATE="$BUILD_DATE" \
    build | grep -E "(error:|warning:|BUILD (SUCCEEDED|FAILED))"
  rm -rf "$APP"
  cp -R "$BUILD_DIR/Build/Products/Release/SleepScheduler.app" "$APP"
  echo "Installed → $APP"
fi

# Kill any running instance first so the fresh copy takes over.
if pgrep -x SleepScheduler &>/dev/null; then
  echo "Stopping existing instance…"
  pkill -x SleepScheduler
  sleep 1
fi

echo "Launching…"
open "$APP"
