#!/bin/bash
# Sets up Private Flow on an Apple Silicon Mac in one go:
#   1. the bridge with Qwen3-ASR, in its own Python environment (model about 2.3 GB),
#   2. a LaunchAgent that keeps the bridge running from login,
#   3. the Mac app, signed, installed in /Applications and paired with the bridge,
#   4. a QR code to pair your Android phone.
# Safe to run again: finished steps are skipped, and it's how you update after a git pull.
set -euo pipefail

REPO=$(cd "$(dirname "$0")/.." && pwd)
DATA="${XDG_DATA_HOME:-$HOME/.local/share}/private-flow"
VENV="$DATA/qwen-venv"
MODEL=mlx-community/Qwen3-ASR-1.7B-8bit
LABEL=dev.privateflow.bridge
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$HOME/Library/Logs/private-flow-bridge.log"
PORT=8767

step() { printf '\n\033[1m==> %s\033[0m\n' "$1"; }
fail() { printf '\nError: %s\n' "$1" >&2; exit 1; }

step "Checking this Mac"
[ "$(uname -s)" = Darwin ] && [ "$(uname -m)" = arm64 ] ||
  fail "This installer needs an Apple Silicon Mac. On Linux or an Intel Mac, use ./bridge/install.sh (whisper.cpp)."
xcode-select -p >/dev/null 2>&1 || fail "Install the Xcode Command Line Tools first: xcode-select --install"
TAILSCALE=$(command -v tailscale || echo /Applications/Tailscale.app/Contents/MacOS/Tailscale)
IP=$("$TAILSCALE" ip -4 2>/dev/null | head -1 || true)
[[ "$IP" =~ ^100\. ]] || fail "Tailscale isn't running or signed in. Install it from https://tailscale.com/download, sign in, then run this again."
PYTHON=""
for candidate in /opt/homebrew/bin/python3 python3.13 python3.12 python3.11 python3; do
  if command -v "$candidate" >/dev/null && "$candidate" -c 'import sys; sys.exit(sys.version_info < (3, 11))' 2>/dev/null; then
    PYTHON=$(command -v "$candidate"); break
  fi
done
[ -n "$PYTHON" ] || fail "Qwen3-ASR needs Python 3.11 or later. Install it with Homebrew (https://brew.sh): brew install python"
echo "Tailscale is up, and Python is $("$PYTHON" --version | cut -d' ' -f2)."

step "Installing the speech model's runtime"
mkdir -p "$DATA" && chmod 700 "$DATA"
[ -x "$VENV/bin/python" ] || "$PYTHON" -m venv "$VENV"
"$VENV/bin/pip" install --quiet --disable-pip-version-check mlx-audio emoji

step "Downloading Qwen3-ASR (about 2.3 GB, once)"
"$VENV/bin/python" -c "from huggingface_hub import snapshot_download; snapshot_download('$MODEL')" >/dev/null

step "Running the bridge at login"
mkdir -p "$(dirname "$PLIST")" "$(dirname "$LOG")"
NEW_PLIST=$(cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$VENV/bin/python</string>
    <string>$REPO/bridge/server.py</string>
    <string>--bind</string>
    <string>$IP</string>
    <string>--engine</string>
    <string>qwen3-asr</string>
    <string>--model</string>
    <string>$MODEL</string>
  </array>
  <key>WorkingDirectory</key><string>$REPO/bridge</string>
  <key>EnvironmentVariables</key><dict>
    <key>PATH</key><string>$VENV/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
    <key>PYTHONUNBUFFERED</key><string>1</string>
    <key>HF_HUB_OFFLINE</key><string>1</string>
  </dict>
  <key>Umask</key><integer>63</integer>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>StandardOutPath</key><string>$LOG</string>
  <key>StandardErrorPath</key><string>$LOG</string>
</dict>
</plist>
EOF
)
if [ -f "$PLIST" ] && [ "$(cat "$PLIST")" != "$NEW_PLIST" ]; then
  cp "$PLIST" "$PLIST.bak" && echo "Replaced your existing LaunchAgent; the old one is $PLIST.bak"
fi
printf '%s\n' "$NEW_PLIST" > "$PLIST"
# (Re)load it so the bridge runs the current code.
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
for _ in $(seq 20); do launchctl print "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || break; sleep 0.5; done
launchctl bootstrap "gui/$(id -u)" "$PLIST"
printf 'Waiting for the bridge to load the model'
for _ in $(seq 60); do
  [ "$(curl -s -o /dev/null -w '%{http_code}' "http://$IP:$PORT/health" || true)" != 000 ] && break
  printf '.'; sleep 2
done
echo
[ "$(curl -s -o /dev/null -w '%{http_code}' "http://$IP:$PORT/health" || true)" != 000 ] ||
  fail "The bridge didn't start. See the log: $LOG"
echo "The bridge is running."

step "Building the Mac app"
# macOS ties the Microphone and Accessibility permissions to the app's signature.
# A stable, self-signed identity keeps them working after each update; without one
# the app would be signed ad hoc and need the permissions granted again.
if ! security find-certificate -c "Private Flow Local" >/dev/null 2>&1; then
  echo "Creating a signing certificate, \"Private Flow Local\", in your login keychain."
  echo "If macOS asks whether codesign may use it, choose Always Allow."
  CERT=$(mktemp -d)
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=Private Flow Local" \
    -addext "basicConstraints=critical,CA:false" -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=critical,codeSigning" -keyout "$CERT/key.pem" -out "$CERT/cert.pem" 2>/dev/null
  /usr/bin/openssl pkcs12 -export -inkey "$CERT/key.pem" -in "$CERT/cert.pem" -name "Private Flow Local" \
    -out "$CERT/identity.p12" -passout pass:private-flow
  security import "$CERT/identity.p12" -P private-flow -T /usr/bin/codesign >/dev/null
  rm -rf "$CERT"
fi
"$REPO/mac/build.sh"
"$VENV/bin/python" "$REPO/mac/pair.py"
open "/Applications/Private Flow.app"

step "Pair your Android phone"
echo "Install the Private Flow app on your phone (see the README), open it and scan this code."
echo "No phone, or already paired? Ignore it; the code expires by itself."
"$VENV/bin/python" "$REPO/bridge/server.py" pair

cat <<EOF

$(printf '\033[1m')Done.$(printf '\033[0m') Two things left on the Mac:
  1. Allow Private Flow under System Settings > Privacy & Security, for Microphone and
     Accessibility, then quit and reopen it from the menu bar.
  2. In System Settings > Keyboard, set "Press 🌐 key to" to "Do Nothing".
Then hold Fn, talk and let go. To use another key, open Settings in the app's menu.

To pair another phone later:
  $VENV/bin/python $REPO/bridge/server.py pair
EOF
