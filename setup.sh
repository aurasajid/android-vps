#!/usr/bin/env bash
#
# setup.sh - Installs display/noVNC tools, configures KVM, and boots Android 15 (API 35).
#
set -euo pipefail

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

log()  { echo -e "${GREEN}[ANDROID-VPS]${NC} $*"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $*"; }
err()  { echo -e "${RED}[ERROR]${NC} $*" >&2; }

VPS_PASSWORD="${VPS_PASSWORD:-luffy@123}"
AVD_NAME="android15"
SYS_IMG="system-images;android-35;google_apis_playstore;x86_64"

if [ -z "$VPS_PASSWORD" ]; then
  err "VPS_PASSWORD cannot be empty"
  exit 1
fi

export DEBIAN_FRONTEND=noninteractive

log "Enabling KVM permissions..."
if [ -e /dev/kvm ]; then
  echo 'KERNEL=="kvm", GROUP="kvm", MODE="0666", OPTIONS+="static_node=kvm"' | sudo tee /etc/udev/rules.d/99-kvm4all.rules >/dev/null
  sudo udevadm control --reload-rules || true
  sudo udevadm trigger --name-match=kvm || true
  sudo chmod 666 /dev/kvm || true
  ACCEL_FLAG="-accel on"
  log "KVM hardware acceleration enabled."
else
  warn "/dev/kvm not found — falling back to software emulation."
  ACCEL_FLAG="-accel off"
fi

log "Installing virtual display, VNC, noVNC, and emulator runtime libraries..."
sudo apt-get update -y
sudo apt-get install -y --no-install-recommends \
  xvfb openbox x11vnc novnc python3-websockify python3-numpy \
  socat libpulse0 \
  libgl1 libglu1-mesa libnss3 libxkbcommon-x11-0 libxcb-cursor0

log "Starting virtual display (:99) and Openbox window manager..."
nohup Xvfb :99 -screen 0 1280x960x24 -ac +extension GLX +render -noreset >/tmp/xvfb.log 2>&1 &
sleep 2
DISPLAY=:99 nohup openbox >/tmp/openbox.log 2>&1 &
sleep 1

log "Configuring VNC password and starting x11vnc + noVNC (port 6080)..."
mkdir -p "$HOME/.vnc"
x11vnc -storepasswd "$VPS_PASSWORD" "$HOME/.vnc/passwd"
nohup x11vnc -display :99 -rfbport 5900 -rfbauth "$HOME/.vnc/passwd" -forever -shared -xkb >/tmp/x11vnc.log 2>&1 &
sleep 1
websockify -D --web=/usr/share/novnc/ 6080 localhost:5900

log "Locating Android SDK tools..."
export ANDROID_HOME="${ANDROID_HOME:-/usr/local/lib/android/sdk}"
export ANDROID_SDK_ROOT="$ANDROID_HOME"
CMDLINE_BIN=$(find "$ANDROID_HOME/cmdline-tools" -maxdepth 3 -type f -name sdkmanager -exec dirname {} \; 2>/dev/null | head -n1 || true)
if [ -z "$CMDLINE_BIN" ]; then
  err "sdkmanager not found under $ANDROID_HOME/cmdline-tools"
  exit 1
fi
export PATH="$CMDLINE_BIN:$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$PATH"

log "Accepting Android SDK licenses & installing Android 15 (API 35)..."
yes | sdkmanager --licenses >/dev/null 2>&1 || true
sdkmanager --install "platform-tools" "emulator" "platforms;android-35" "$SYS_IMG"

log "Creating Android 15 (API 35) AVD '$AVD_NAME'..."
echo "no" | avdmanager create avd \
  --force \
  --name "$AVD_NAME" \
  --package "$SYS_IMG"

AVD_INI="$HOME/.android/avd/${AVD_NAME}.avd/config.ini"
if [ -f "$AVD_INI" ]; then
  cat >> "$AVD_INI" << 'EOF'
hw.ramSize=4096
hw.cpu.ncore=4
hw.lcd.width=1080
hw.lcd.height=2400
hw.lcd.density=420
hw.keyboard=yes
hw.gpu.enabled=yes
hw.gpu.mode=swiftshader_indirect
disk.dataPartition.size=8G
EOF
fi

log "Starting Android 15 emulator on virtual display..."
DISPLAY=:99 nohup "$ANDROID_HOME/emulator/emulator" \
  -avd "$AVD_NAME" \
  -gpu swiftshader_indirect \
  $ACCEL_FLAG \
  -no-audio \
  -no-boot-anim \
  -no-snapshot \
  -memory 4096 \
  -cores 4 \
  >/tmp/emulator.log 2>&1 &

log "Waiting for Android 15 to finish booting (this usually takes 1-3 minutes)..."
adb wait-for-device
BOOTED=0
for _ in $(seq 1 120); do
  STATUS=$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r' || true)
  if [ "$STATUS" = "1" ]; then
    BOOTED=1
    break
  fi
  sleep 3
done

if [ "$BOOTED" -ne 1 ]; then
  err "Android 15 failed to boot within timeout. Last emulator logs:"
  tail -n 40 /tmp/emulator.log || true
  exit 1
fi

# Unlock screen and keep screen awake while plugged in
adb shell input keyevent 82 || true
adb shell settings put global stay_on_while_plugged_in 3 || true

# Forward ADB port 5555 over Tailscale IP if connected (allows scrcpy / remote adb)
TS_IP=$(tailscale ip -4 2>/dev/null | head -n1 || true)
if [ -n "$TS_IP" ]; then
  nohup socat "TCP-LISTEN:5555,bind=${TS_IP},fork,reuseaddr" TCP:127.0.0.1:5555 >/tmp/socat.log 2>&1 &
  log "ADB exposed on ${TS_IP}:5555"
fi

log "Android 15 is booted and ready!"
