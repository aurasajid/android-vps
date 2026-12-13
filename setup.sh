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

log "Installing virtual display, VNC, noVNC, and Qt/XCB emulator libraries..."
sudo apt-get update -y
sudo apt-get install -y --no-install-recommends \
  xvfb openbox x11vnc novnc python3-websockify python3-numpy \
  socat curl jq libpulse0 \
  libgl1 libglu1-mesa libopengl0 libnss3 \
  libxkbcommon-x11-0 libxcb-cursor0 libxcb-xinerama0 libxcb-icccm4 \
  libxcb-image0 libxcb-keysyms1 libxcb-randr0 libxcb-render-util0 \
  libxcb-shape0 libxcb-sync1 libxcb-xfixes0

log "Starting virtual display (:99) and Openbox window manager..."
nohup Xvfb :99 -screen 0 1280x960x24 -ac +extension GLX +render -noreset </dev/null >/tmp/xvfb.log 2>&1 &
sleep 2
DISPLAY=:99 nohup openbox </dev/null >/tmp/openbox.log 2>&1 &
sleep 1

log "Configuring VNC password and starting x11vnc + noVNC (port 6080)..."
mkdir -p "$HOME/.vnc"
x11vnc -storepasswd "$VPS_PASSWORD" "$HOME/.vnc/passwd"
nohup x11vnc -display :99 -rfbport 5900 -rfbauth "$HOME/.vnc/passwd" -forever -shared -xkb </dev/null >/tmp/x11vnc.log 2>&1 &
sleep 1
nohup websockify --web=/usr/share/novnc/ 6080 localhost:5900 </dev/null >/tmp/websockify.log 2>&1 &

log "Locating Android SDK tools..."
export ANDROID_HOME="${ANDROID_HOME:-/usr/local/lib/android/sdk}"
export ANDROID_SDK_ROOT="$ANDROID_HOME"

# ---------------------------------------------------------------------------
# FIX: Pin the AVD home directory so avdmanager (creates) and the emulator
# (reads) agree on where AVDs live. Without this, avdmanager may write to
# $HOME/.android/avd while the emulator looks under the SDK, causing
# "Unknown AVD name [android15]" / "there is no file android15.ini".
# ---------------------------------------------------------------------------
export ANDROID_AVD_HOME="${ANDROID_AVD_HOME:-$HOME/.android/avd}"
mkdir -p "$ANDROID_AVD_HOME"

CMDLINE_BIN=$(find "$ANDROID_HOME/cmdline-tools" -maxdepth 3 -type f -name sdkmanager -exec dirname {} \; 2>/dev/null | head -n1 || true)
if [ -z "$CMDLINE_BIN" ]; then
  err "sdkmanager not found under $ANDROID_HOME/cmdline-tools"
  exit 1
fi
export PATH="$CMDLINE_BIN:$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$PATH"

log "Accepting Android SDK licenses & installing Android 15 (API 35)..."
yes | sdkmanager --licenses >/dev/null 2>&1 || true
sdkmanager --install "platform-tools" "emulator" "platforms;android-35" "$SYS_IMG" </dev/null

log "Creating Android 15 (API 35) AVD '$AVD_NAME' in $ANDROID_AVD_HOME..."
echo "no" | avdmanager create avd \
  --force \
  --name "$AVD_NAME" \
  --package "$SYS_IMG" \
  --path "$ANDROID_AVD_HOME/${AVD_NAME}.avd"

# ---------------------------------------------------------------------------
# FIX: Fail fast if the AVD was not actually created/registered.
# ---------------------------------------------------------------------------
if [ ! -f "$ANDROID_AVD_HOME/${AVD_NAME}.ini" ]; then
  err "AVD creation failed: $ANDROID_AVD_HOME/${AVD_NAME}.ini not found"
  ls -la "$ANDROID_AVD_HOME" || true
  exit 1
fi

log "Verifying AVD is visible to the emulator..."
if ! "$ANDROID_HOME/emulator/emulator" -list-avds | grep -qx "$AVD_NAME"; then
  err "Emulator cannot see AVD '$AVD_NAME'. Available AVDs:"
  "$ANDROID_HOME/emulator/emulator" -list-avds || true
  ls -la "$ANDROID_AVD_HOME" || true
  exit 1
fi
log "AVD '$AVD_NAME' registered and visible to emulator."

AVD_INI="$ANDROID_AVD_HOME/${AVD_NAME}.avd/config.ini"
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

USE_SCRCPY_FALLBACK=0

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
  </dev/null >/tmp/emulator.log 2>&1 &
EMU_PID=$!

sleep 8
if ! kill -0 "$EMU_PID" 2>/dev/null; then
  warn "GUI emulator exited early. Falling back to headless emulator + scrcpy..."
  cat /tmp/emulator.log || true
  USE_SCRCPY_FALLBACK=1
  nohup "$ANDROID_HOME/emulator/emulator" \
    -avd "$AVD_NAME" \
    -no-window \
    -gpu swiftshader_indirect \
    $ACCEL_FLAG \
    -no-audio \
    -no-boot-anim \
    -no-snapshot \
    -memory 4096 \
    -cores 4 \
    </dev/null >/tmp/emulator.log 2>&1 &
  EMU_PID=$!
fi

log "Waiting for Android 15 to finish booting (up to 5 minutes)..."
BOOTED=0
for i in $(seq 1 100); do
  if ! kill -0 "$EMU_PID" 2>/dev/null; then
    err "Emulator process died unexpectedly! Last logs:"
    tail -n 60 /tmp/emulator.log || true
    exit 1
  fi
  STATUS=$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r' || true)
  if [ "$STATUS" = "1" ]; then
    BOOTED=1
    break
  fi
  if [ $((i % 10)) -eq 0 ]; then
    log "Still booting Android 15... (${i}x3s elapsed)"
  fi
  sleep 3
done

if [ "$BOOTED" -ne 1 ]; then
  err "Android 15 failed to boot within 5 minutes. Last emulator logs:"
  tail -n 60 /tmp/emulator.log || true
  exit 1
fi

# Unlock screen and keep screen awake while plugged in
adb shell input keyevent 82 || true
adb shell settings put global stay_on_while_plugged_in 3 || true

# If GUI window crashed and we used headless fallback, display screen via scrcpy on :99
if [ "$USE_SCRCPY_FALLBACK" -eq 1 ]; then
  log "Downloading latest scrcpy for virtual display..."
  SCRCPY_URL=$(curl -fsSL https://api.github.com/repos/Genymobile/scrcpy/releases/latest | jq -r '.assets[] | select(.name | test("scrcpy-linux-x86_64-.*\\.tar\\.gz$")) | .browser_download_url' | head -n1)
  curl -fsSL "$SCRCPY_URL" -o /tmp/scrcpy.tar.gz
  mkdir -p /tmp/scrcpy && tar -xzf /tmp/scrcpy.tar.gz -C /tmp/scrcpy --strip-components=1
  DISPLAY=:99 nohup /tmp/scrcpy/scrcpy --window-title "Android 15" --max-size 900 </dev/null >/tmp/scrcpy.log 2>&1 &
  sleep 2
fi

# Forward ADB port 5555 over Tailscale IP if connected (allows remote scrcpy / adb)
TS_IP=$(tailscale ip -4 2>/dev/null | head -n1 || true)
if [ -n "$TS_IP" ]; then
  nohup socat "TCP-LISTEN:5555,bind=${TS_IP},fork,reuseaddr" TCP:127.0.0.1:5555 </dev/null >/tmp/socat.log 2>&1 &
  log "ADB exposed on ${TS_IP}:5555"
fi

log "Android 15 is booted and ready!"
