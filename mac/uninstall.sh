#!/bin/bash
# Removes Private Flow from this Mac: the Mac app, the bridge and its LaunchAgent,
# the pairing keys, the log and the app's preferences. It asks before deleting your
# custom words and replacements, and the speech model, which other apps may share.
# The phone app is removed on the phone. Pass --dry-run to see what it would do.
set -euo pipefail

DRY=""
[ "${1:-}" = --dry-run ] && DRY=1
DATA="${XDG_DATA_HOME:-$HOME/.local/share}/private-flow"
LABEL=dev.privateflow.bridge
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
MODEL="$HOME/.cache/huggingface/hub/models--mlx-community--Qwen3-ASR-1.7B-8bit"

run() { if [ -n "$DRY" ]; then echo "would run: $*"; else "$@"; fi; }
ask() { local answer; read -r -p "$1 [y/N] " answer; [[ "$answer" =~ ^[Yy] ]]; }

echo "Stopping the bridge and the Mac app"
run launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
run pkill -x PrivateFlow 2>/dev/null || true

echo "Removing the Mac app, its settings, its permissions and the bridge's LaunchAgent and log"
run rm -rf "/Applications/Private Flow.app" "$HOME/Library/Application Support/Private Flow" \
  "$PLIST" "$PLIST.bak" "$HOME/Library/Logs/private-flow-bridge.log"
run defaults delete dev.privateflow.mac 2>/dev/null || true
run tccutil reset All dev.privateflow.mac 2>/dev/null || true

if [ -d "$DATA" ]; then
  echo "Removing the bridge's Python environment and pairing keys"
  run rm -rf "$DATA/qwen-venv" "$DATA/devices.json" "$DATA/pairing.json" "$DATA/endpoint" "$DATA/models"
  if ask "Delete your custom words and replacements too?"; then run rm -rf "$DATA"
  else echo "Kept them in $DATA"; fi
fi

if [ -d "$MODEL" ] && ask "Delete the Qwen3-ASR speech model (about 2.3 GB)? Say no if another app uses it."; then
  run rm -rf "$MODEL"
fi

[ -n "$DRY" ] && { echo; echo "Dry run: nothing was changed."; exit 0; }
cat <<EOF

Private Flow is removed from this Mac. Left for you to do, if you want:
  - Delete the "Private Flow Local" certificate in Keychain Access (login keychain, My Certificates).
  - Delete this folder: $(cd "$(dirname "$0")/.." && pwd)
  - Uninstall the Private Flow app on your phone.
EOF
