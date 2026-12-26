#!/bin/bash
# Removes Control Room's helper from this computer. Screen Sharing, VNC and Tailscale stay as they are.
set -uo pipefail
main() {
DEST="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[ -f "$DEST/config.json" ] && [ -f "$DEST/server.py" ] || { echo "Run the installed copy: controlroom uninstall"; exit 1; }
if [ "${1:-}" != --yes ]; then
  read -r -p "Remove Control Room's helper and its paired devices from this computer? [y/N] " a </dev/tty
  case "$a" in y|Y|yes) ;; *) exit 0;; esac
fi
set -- $(python3 -c 'import json,sys; c=json.load(open(sys.argv[1])); print(c["port"], c["host"].rsplit(":",1)[1])' "$DEST/config.json")
TS="$(cd "$DEST" && python3 -B -c 'import pairing; print(pairing.tailscale_cli() or "")')"
# only the address that leads to this helper
if [ -n "$TS" ] && "$TS" serve status --json 2>/dev/null | grep -q "http://127.0.0.1:$1\""; then
  "$TS" serve --https="$2" off || { [ "$(uname -s)" = Linux ] && sudo "$TS" serve --https="$2" off; }
fi
if [ "$(uname -s)" = Darwin ]; then
  for p in "$HOME"/Library/LaunchAgents/*controlroom.helper.plist; do
    [ -f "$p" ] || continue
    launchctl bootout "gui/$UID/$(basename "$p" .plist)" 2>/dev/null; rm -f "$p"
  done
else
  systemctl --user disable -q --now control-room; rm -f "$HOME/.config/systemd/user/control-room.service"; systemctl --user daemon-reload
fi
rm -f "$HOME/.local/bin/controlroom"
case "$DEST" in */ControlRoomHelper|*/control-room) rm -rf "$DEST";; esac
echo "Control Room's helper is removed."
}
main "$@"; exit
