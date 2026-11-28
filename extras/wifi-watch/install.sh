#!/bin/bash
# Installs the Wi-Fi watchdog: wifi-watch.sh every 10 minutes, as you, from a LaunchAgent.
# Run it again to update; run with --uninstall to remove it.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
DIR="$HOME/tv-remote"
LABEL=com.tvremote.wifiwatch
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
# bootout returns before the old job is gone; bootstrapping too early fails
for _ in $(seq 1 20); do launchctl print "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || break; sleep 0.25; done
if [ "${1:-}" = "--uninstall" ]; then
  rm -f "$PLIST" "$DIR/wifi-watch.sh" "$DIR/.wifi-last-test"
  echo "Wi-Fi watchdog removed (its log stays at $DIR/wifi-watch.log)."
  exit 0
fi

mkdir -p "$DIR" "$HOME/Library/LaunchAgents"
install -m 755 "$HERE/wifi-watch.sh" "$DIR/wifi-watch.sh"
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$DIR/wifi-watch.sh</string></array>
  <key>StartInterval</key><integer>600</integer>
  <key>RunAtLoad</key><true/>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
</dict>
</plist>
EOF
for i in 1 2 3 4 5; do
  launchctl bootstrap "gui/$(id -u)" "$PLIST" 2>/dev/null && break
  [ "$i" = 5 ] && { echo "Could not start $LABEL" >&2; exit 1; }
  sleep 1
done
echo "Wi-Fi watchdog installed. Reconnects are logged to $DIR/wifi-watch.log."
