#!/bin/bash
# Lets Screen Sharing (port 5900) be used only through Control Room, by blocking it from the network.
# Undo: sudo launchctl bootout system/controlroom.lock; sudo rm /Library/LaunchDaemons/controlroom.lock.plist; sudo pfctl -a com.apple/controlroom -F rules
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "Run this with sudo"; exit 1; }
P=/Library/LaunchDaemons/controlroom.lock.plist
cat > "$P" <<'X'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>controlroom.lock</string>
<key>ProgramArguments</key><array><string>/bin/sh</string><string>-c</string>
<string>echo 'block drop in quick on ! lo0 proto { tcp udp } from any to any port 5900:5902' | /sbin/pfctl -E -a com.apple/controlroom -f -</string></array>
<key>RunAtLoad</key><true/>
</dict></plist>
X
chown root:wheel "$P"; chmod 644 "$P"
launchctl bootout system/controlroom.lock 2>/dev/null || true
launchctl bootstrap system "$P"; sleep 1
pfctl -a com.apple/controlroom -s rules 2>/dev/null | grep -q 5900 && echo "Locked: Screen Sharing now works only through Control Room." || { echo "The lock did not load."; exit 1; }
