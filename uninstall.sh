#!/bin/bash
# Stops TV Remote and removes it from login. Keeps ~/tv-remote (your link, sites and
# settings) unless you pass --purge.
set -euo pipefail
DIR="$HOME/tv-remote"

for label in com.tvremote.server com.tvremote.wifiwatch; do
  launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
  rm -f "$HOME/Library/LaunchAgents/$label.plist"
done

if [ "${1:-}" = "--purge" ]; then
  KC="$DIR/signing.keychain-db"
  if security list-keychains -d user | grep -q "$KC"; then
    # shellcheck disable=SC2046
    security list-keychains -d user -s $(security list-keychains -d user | tr -d '"' | grep -v "$KC")
  fi
  rm -rf "$DIR"
  echo "TV Remote removed, including $DIR."
else
  rm -f "$DIR/TVRemote"
  echo "TV Remote stopped and removed from login. Settings are kept in $DIR (use --purge to delete them)."
fi
echo "You can also remove TVRemote from Privacy settings → Accessibility and Screen Recording."
