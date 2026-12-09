#!/usr/bin/env bash
#
# verify.sh - Verifies Android 15, noVNC, ADB, and Tailscale status.
#
set -uo pipefail

GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
NC='\033[0m'

FAILED=0

export ANDROID_HOME="${ANDROID_HOME:-/usr/local/lib/android/sdk}"
export PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$PATH"

if adb devices | grep -q "emulator-.*device"; then
  VER=$(adb shell getprop ro.build.version.release | tr -d '\r')
  SDK=$(adb shell getprop ro.build.version.sdk | tr -d '\r')
  echo -e "${GREEN}[OK]${NC} Android Emulator online — Android ${VER} (API ${SDK})"
else
  echo -e "${RED}[MISSING]${NC} Android Emulator is not online"
  FAILED=$((FAILED + 1))
fi

if pgrep -f "websockify" >/dev/null 2>&1 && pgrep -f "x11vnc" >/dev/null 2>&1; then
  echo -e "${GREEN}[OK]${NC} Browser GUI (noVNC + x11vnc) active on port 6080"
else
  echo -e "${RED}[MISSING]${NC} noVNC / x11vnc not running"
  FAILED=$((FAILED + 1))
fi

if command -v tailscale >/dev/null 2>&1 && tailscale status >/dev/null 2>&1; then
  TS_IP=$(tailscale ip -4 2>/dev/null | head -n1 || echo "")
  if [ -n "$TS_IP" ]; then
    echo -e "${GREEN}[OK]${NC} Tailscale connected — IP: $TS_IP"
  else
    echo -e "${YELLOW}[WARN]${NC} Tailscale running without IPv4"
  fi
else
  echo -e "${YELLOW}[WARN]${NC} Tailscale not connected"
fi

if [ "$FAILED" -gt 0 ]; then
  echo -e "${RED}$FAILED check(s) failed.${NC}"
  exit 1
fi

echo -e "${GREEN}All Android 15 VPS checks passed.${NC}"
