#!/bin/bash
# Installs (or updates) TV Remote for the current user:
#   builds the page and the server into ~/tv-remote, signs the server with a stable
#   local identity (so macOS keeps its permissions across updates), and starts it at login.
# Re-run it after pulling changes. Nothing here needs sudo.
set -euo pipefail

REPO=$(cd "$(dirname "$0")" && pwd)
DIR="$HOME/tv-remote"
LABEL=com.tvremote.server
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
KC="$DIR/signing.keychain-db"

say() { printf '\n==> %s\n' "$*"; }
die() { printf '\nError: %s\n' "$*" >&2; exit 1; }

# (Re)loads a LaunchAgent. bootout returns before the old job is gone, and bootstrapping
# too early fails with "5: Input/output error", so wait for it and retry.
restart_agent() {
  local label=$1 plist=$2 domain="gui/$(id -u)"
  launchctl bootout "$domain/$label" 2>/dev/null || true
  for _ in $(seq 1 20); do launchctl print "$domain/$label" >/dev/null 2>&1 || break; sleep 0.25; done
  for _ in 1 2 3 4 5; do launchctl bootstrap "$domain" "$plist" 2>/dev/null && return 0; sleep 1; done
  die "Could not start $label. Try: launchctl bootstrap $domain $plist"
}

[ "$(uname -s)" = Darwin ] || die "TV Remote runs on macOS only."
xcode-select -p >/dev/null 2>&1 || die "Apple's Command Line Tools are missing. Run: xcode-select --install"
command -v swiftc >/dev/null || die "swiftc not found. Install the Command Line Tools: xcode-select --install"
command -v python3 >/dev/null || die "python3 not found (it comes with the Command Line Tools)."

mkdir -p "$DIR" "$HOME/Library/LaunchAgents"
chmod 700 "$DIR"

say "Building the remote page"
python3 -I "$REPO/tools/make_page.py" "$REPO/vendor/reicon/icons.json" "$REPO/web/remote.src.html" "$DIR/remote.html"
cp "$REPO/web/icon.png" "$DIR/icon.png"
[ -f "$DIR/config.json" ] || printf '{\n  "port": 8765\n}\n' > "$DIR/config.json"

say "Building the server"
swiftc -O -target "$(uname -m)-apple-macos11" "$REPO/server/TVRemote.swift" -o "$DIR/TVRemote.new"

say "Signing it"
signed=no
if bash "$REPO/tools/setup-signing.sh"; then
  security unlock-keychain -p "$(cat "$DIR/.signing-pass")" "$KC"
  # codesign only finds identities in keychains on the search list
  if ! security list-keychains -d user | grep -q "$KC"; then
    # shellcheck disable=SC2046
    security list-keychains -d user -s $(security list-keychains -d user | tr -d '"') "$KC"
  fi
  if codesign -f -s "$(cat "$DIR/.signing-id")" --keychain "$KC" --identifier "$LABEL" "$DIR/TVRemote.new" 2>/dev/null; then
    signed=yes
  fi
fi
if [ $signed = no ]; then
  echo "Could not use a stable signing identity; signing ad hoc instead."
  echo "macOS will then ask for the Accessibility and Screen Recording permissions again after each update."
  codesign -f -s - --identifier "$LABEL" "$DIR/TVRemote.new"
fi
mv -f "$DIR/TVRemote.new" "$DIR/TVRemote"

say "Starting it at login"
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$DIR/TVRemote</string></array>
  <key>WorkingDirectory</key><string>$DIR</string>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>5</integer>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
  <key>ProcessType</key><string>Interactive</string>
  <key>StandardOutPath</key><string>$DIR/server.log</string>
  <key>StandardErrorPath</key><string>$DIR/server.log</string>
</dict>
</plist>
EOF
restart_agent "$LABEL" "$PLIST"

for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$DIR/secret" ] && break; sleep 0.5; done
[ -s "$DIR/secret" ] || die "The server didn't start. See $DIR/server.log"

port=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get("port", 8765))' "$DIR/config.json" 2>/dev/null || echo 8765)
host="$(scutil --get LocalHostName 2>/dev/null || hostname -s).local"
secret=$(cat "$DIR/secret")

cat <<EOF

TV Remote is running.

1. Allow it to control this Mac (one time, needs a click on the Mac):
   Privacy settings → Accessibility    → turn on TVRemote
   Privacy settings → Screen Recording → turn on TVRemote (for the live picture)
   (macOS may have opened these prompts already. On macOS 11–12 they are in
    System Preferences → Security & Privacy → Privacy.)

2. On your phone (same Wi-Fi), open this link and add it to the Home Screen:
   http://$host:$port/r/$secret/

   Anyone on your network who has this link can control this Mac. To change it,
   delete $DIR/secret and run ./install.sh again.

Log: $DIR/server.log
EOF
