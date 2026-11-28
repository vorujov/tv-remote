#!/bin/bash
# Prints the link to open on your phone, and copies it to this Mac's clipboard
# (with Universal Clipboard, you can then paste it straight into Safari on an iPhone).
set -euo pipefail
DIR="$HOME/tv-remote"

[ -s "$DIR/secret" ] || { echo "TV Remote isn't installed yet (no $DIR/secret). Run ./install.sh first." >&2; exit 1; }
secret=$(tr -d '[:space:]' < "$DIR/secret")
port=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get("port", 8765))' "$DIR/config.json" 2>/dev/null || echo 8765)
host="$(scutil --get LocalHostName 2>/dev/null || hostname -s).local"

# The Wi-Fi / Ethernet address, for phones that can't resolve .local names.
iface=$(route -n get default 2>/dev/null | awk '/interface:/ {print $2}')
ip=""
[ -n "$iface" ] && ip=$(ipconfig getifaddr "$iface" 2>/dev/null || true)

link="http://$host:$port/r/$secret/"
printf '%s' "$link" | pbcopy 2>/dev/null && copied=yes || copied=no

cat <<EOF
Open this on your phone (same Wi-Fi as this Mac):

  $link
EOF
[ -n "$ip" ] && cat <<EOF

If the phone can't open it (some Android phones can't use .local names), use:

  http://$ip:$port/r/$secret/
  (this one stops working if your router gives the Mac a new address)
EOF
[ $copied = yes ] && printf '\nThe first link is on this Mac'"'"'s clipboard.\n'
cat <<EOF

Keep it private: anyone on your network with this link can control this Mac.
EOF
