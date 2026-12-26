#!/bin/bash
# Sets up Control Room's helper on this Mac or Linux computer, then shows a QR code to add it to the app.
# It runs as you, starts by itself after a restart, and answers only devices you paired. Run it again to update.
# Options: --no-pair (don't show a code)   --vnc PORT[:NAME] (Linux: a VNC server to show as a screen; repeatable)
set -euo pipefail
REPO="${CONTROL_ROOM_REPO:-}"       # owner/name on GitHub, used when this script runs without its folder
say() { printf '%s\n' "$*"; }
die() { printf '\n%s\n' "$*" >&2; exit 1; }

main() {
PAIR=1; SCREENS=()
while [ $# -gt 0 ]; do case "$1" in
  --no-pair) PAIR=0;;
  --vnc) [ $# -gt 1 ] || die "--vnc needs a port, like --vnc 5901:Desktop"; SCREENS+=("$2"); shift;;
  *) die "Unknown option: $1";;
esac; shift; done
[ "$(id -u)" != 0 ] || die "Run this as yourself, without sudo."

SRC=; [ -z "${BASH_SOURCE[0]:-}" ] || SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"      # empty when piped from curl
if [ -z "$SRC" ] || [ ! -f "$SRC/server.py" ]; then
  [ -n "$REPO" ] || die "Run install.sh from Control Room's helper folder."
  TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
  say "Getting Control Room from github.com/$REPO"
  curl -fsSL "https://codeload.github.com/$REPO/tar.gz/refs/heads/main" | tar -xz -C "$TMP" --strip-components 1
  SRC="$TMP/helper"
fi

OS="$(uname -s)"
case "$OS" in
  Darwin) DEST="$HOME/Library/Application Support/ControlRoomHelper"; PY=/usr/bin/python3
    xcode-select -p >/dev/null 2>&1 || die "This Mac needs Apple's Command Line Tools. Run: xcode-select --install   Then run this again.";;
  Linux) DEST="${XDG_DATA_HOME:-$HOME/.local/share}/control-room"; PY="$(command -v python3 || true)"
    [ -n "$PY" ] || die "This computer needs Python 3. On Ubuntu or Debian: sudo apt install python3"
    systemctl --user show-environment >/dev/null 2>&1 || die "This needs systemd user services, which this Linux session doesn't have.";;
  *) die "Control Room's helper runs on macOS and Linux.";;
esac
"$PY" -c 'import sys; sys.exit(sys.version_info < (3, 9))' || die "Python 3.9 or newer is needed."

# ---- Tailscale
TS="$("$PY" -c 'import sys; sys.dont_write_bytecode = True; sys.path.insert(0, sys.argv[1]); import pairing; print(pairing.tailscale_cli() or "")' "$SRC")"
[ -n "$TS" ] || die "Install Tailscale first and sign in with the same account as your iPhone or iPad: https://tailscale.com/download   Then run this again."
read -r NAME IP <<<"$("$TS" status --json 2>/dev/null | "$PY" -c 'import json,sys
d=json.load(sys.stdin); print(d["Self"]["DNSName"].rstrip("."), d["Self"]["TailscaleIPs"][0]) if d["BackendState"]=="Running" else None' 2>/dev/null || true)"
[ -n "$NAME" ] || die "Tailscale is installed but not connected. Open it, sign in with the same account as your iPhone or iPad, and run this again."

# ---- files
mkdir -p "$DEST"; chmod 700 "$DEST"
for f in server.py agents.py limits.py macstats.py linuxstats.py sleepwatch.py pairing.py qr.py cli.py uninstall.sh; do cp "$SRC/$f" "$DEST/$f"; done
rm -rf "$DEST/public.new"; cp -R "$SRC/public" "$DEST/public.new"; rm -rf "$DEST/public"; mv "$DEST/public.new" "$DEST/public"
RUN="$PY"
if [ "$OS" = Darwin ]; then
  mkdir -p "$DEST/apns"; chmod 700 "$DEST/apns"
  "$DEST/venv/bin/python" -c 'import psutil' 2>/dev/null || { say "Installing psutil, which reads the Mac's numbers"; "$PY" -m venv "$DEST/venv"; "$DEST/venv/bin/pip" -q install --disable-pip-version-check psutil; }
  RUN="$DEST/venv/bin/python"
fi

# ---- settings: keep what is there, choose free ports the first time
read -r PORT PUBLIC PUBLISHED MOVED <<<"$("$TS" serve status --json 2>/dev/null | "$PY" -c '
import json, os, socket, sys
path, name, ip, screens = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]
try: serve = json.load(sys.stdin) or {}
except ValueError: serve = {}
try: c = json.load(open(path))
except FileNotFoundError: c = {}
def free(host, port):
    s = socket.socket(); s.settimeout(2)
    try: return s.connect_ex((host, port)) != 0
    except OSError: return True
    finally: s.close()
if "port" not in c: c["port"] = next(p for p in range(8795, 8895) if free("127.0.0.1", p))
mine = "http://127.0.0.1:%d" % c["port"]
taken, ours = set(map(int, serve.get("TCP") or {})), None
for at, web in (serve.get("Web") or {}).items():
    if any(h.get("Proxy") == mine for h in (web.get("Handlers") or {}).values()): ours = int(at.rsplit(":", 1)[1])
public = ours or next((p for p in (9443, 8443, 10443, 9444, 9445) if p not in taken and free(ip, p)), None)
if not public: sys.exit("No free port for Tailscale to publish Control Room on")
old, c["host"] = c.get("host"), "%s:%d" % (name, public)
# published under this name already? After the computer was renamed it has to be done again
there = (((serve.get("Web") or {}).get(c["host"]) or {}).get("Handlers") or {}).get("/", {}).get("Proxy") == mine
if screens:
    c["own_screens"] = {}
    for i, s in enumerate(screens):
        port, _, label = s.partition(":")
        c["own_screens"]["desktop" if i == 0 else "screen%d" % (i + 1)] = {"label": label or ("Desktop" if i == 0 else "Screen %d" % (i + 1)), "port": int(port)}
with open(os.open(path + ".tmp", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as f: json.dump(c, f, indent=1)
os.replace(path + ".tmp", path)
print(c["port"], public, int(there), int(bool(old) and old != c["host"]))' "$DEST/config.json" "$NAME" "$IP" ${SCREENS[@]+"${SCREENS[@]}"})"
[ -n "${PUBLIC:-}" ] || die "Couldn't prepare the settings in $DEST/config.json"

# ---- run it now and at every start
if [ "$OS" = Darwin ]; then
  LABEL=controlroom.helper
  for p in "$HOME"/Library/LaunchAgents/*controlroom.helper.plist; do [ -f "$p" ] && LABEL="$(basename "$p" .plist)"; done      # keep the name of an older setup
  PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"; mkdir -p "$HOME/Library/LaunchAgents"
  "$PY" - "$PLIST" "$LABEL" "$RUN" "$DEST" <<'P'
import plistlib, sys
path, label, run, dest = sys.argv[1:]
with open(path, "wb") as f:
    plistlib.dump({"Label": label, "ProgramArguments": [run, dest + "/server.py"], "RunAtLoad": True, "KeepAlive": True, "ProcessType": "Interactive",
                   "StandardOutPath": dest + "/helper.log", "StandardErrorPath": dest + "/helper.log"}, f)
P
  launchctl bootout "gui/$UID/$LABEL" 2>/dev/null || true
  for _ in 1 2 3 4 5; do launchctl bootstrap "gui/$UID" "$PLIST" 2>/dev/null && break; sleep 1; done
else
  mkdir -p "$HOME/.config/systemd/user"
  cat > "$HOME/.config/systemd/user/control-room.service" <<U
[Unit]
Description=Control Room helper
After=network.target

[Service]
ExecStart="$RUN" "$DEST/server.py"
Restart=always
RestartSec=3

[Install]
WantedBy=default.target
U
  systemctl --user daemon-reload; systemctl --user enable -q control-room; systemctl --user restart control-room
  # keep it running while nobody is signed in
  [ "$(loginctl show-user "$USER" -p Linger --value 2>/dev/null)" = yes ] || loginctl enable-linger "$USER" 2>/dev/null || say "To keep it running while you're signed out: sudo loginctl enable-linger $USER"
fi
OK=; for _ in 1 2 3 4 5 6 7 8 9 10; do "$PY" -c 'import sys, urllib.request as u; u.build_opener(u.ProxyHandler({})).open(sys.argv[1], timeout=4)' "http://127.0.0.1:$PORT/api/info" 2>/dev/null && { OK=1; break; }; sleep 1; done
[ -n "$OK" ] || die "The helper didn't start. $([ "$OS" = Darwin ] && echo "See $DEST/helper.log" || echo "See: journalctl --user -u control-room")"

# ---- publish it to your own Tailscale network only (never the internet)
if [ "$PUBLISHED" != 1 ]; then
  say "Publishing it on your Tailscale network. If Tailscale shows a link, open it to allow this."
  "$TS" serve --bg --https="$PUBLIC" "http://127.0.0.1:$PORT" || { [ "$OS" = Linux ] && say "Tailscale needs an administrator for this step." && sudo "$TS" serve --bg --https="$PUBLIC" "http://127.0.0.1:$PORT"; } || die "Tailscale couldn't publish it."
fi
! command -v curl >/dev/null || curl -s -m 45 --resolve "$NAME:$PUBLIC:$IP" -o /dev/null "https://$NAME:$PUBLIC/api/info" || say "The secure address isn't ready yet. If adding fails, wait a minute and try again."

mkdir -p "$HOME/.local/bin"
printf '#!/bin/bash\nexec "%s" -B "%s/cli.py" "$@"\n' "$RUN" "$DEST" > "$HOME/.local/bin/controlroom"; chmod 755 "$HOME/.local/bin/controlroom"
say "Control Room's helper is running on this computer."
[ "$MOVED" != 1 ] || say "Its address changed, so add it again in the app on each iPhone and iPad."
case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) say "To show a code again later, run: ~/.local/bin/controlroom pair";; esac
[ "$OS" = Darwin ] && ! nc -z 127.0.0.1 5900 2>/dev/null && say "To see this Mac's screen, turn on System Settings > General > Sharing > Screen Sharing."
if [ $PAIR = 1 ]; then "$HOME/.local/bin/controlroom" pair; fi
}
main "$@"       # last, so a half-downloaded script does nothing
