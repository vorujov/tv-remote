#!/bin/sh
# Keeps a TV Mac on fast Wi-Fi. Some old Macs' 5 GHz link gets stuck at ~2 Mbps
# (videos stall every few seconds) until Wi-Fi is turned off and on again.
# Runs every 10 minutes from ~/Library/LaunchAgents/com.tvremote.wifiwatch.plist.
#
# Costs no data while the link looks healthy. When the Wi-Fi transmit rate looks low,
# and once an hour regardless, it downloads a 2 MB test file; only when two tests in a
# row are slower than MIN_MBPS does it reconnect (about 10 seconds without network).
LOG=$HOME/tv-remote/wifi-watch.log
STAMP=$HOME/tv-remote/.wifi-last-test
AIRPORT=/System/Library/PrivateFrameworks/Apple80211.framework/Versions/Current/Resources/airport
URL=${SPEED_TEST_URL:-"https://speed.cloudflare.com/__down?bytes=2000000"}
MIN_MBPS=${MIN_MBPS:-8}

log() { echo "$(date "+%F %T") $*" >> "$LOG"; }
# Download speed in whole Mbps, or "fail" when the internet is unreachable.
speed() {
  curl -s -o /dev/null -w "%{http_code} %{speed_download}" --max-time 15 "$URL" |
    awk '{ if ($1 != 200) print "fail"; else printf "%d", $2*8/1e6 }'
}

if [ -f "$LOG" ] && [ "$(wc -l < "$LOG")" -gt 500 ]; then tail -200 "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"; fi

WIFI=$(networksetup -listallhardwareports | awk '/Hardware Port: (Wi-Fi|AirPort)/ { getline; print $2; exit }')
[ -n "$WIFI" ] || exit 0
[ "$(networksetup -getairportpower "$WIFI" | awk '{print $NF}')" = "On" ] || exit 0

# A healthy link shows a high transmit rate. The airport tool is gone on macOS 14.4+,
# where the rate is unknown and the hourly test is all that runs.
rate=""
[ -x "$AIRPORT" ] && rate=$("$AIRPORT" -I | awk '/lastTxRate/ {print $2}')
now=$(date +%s); last=$(cat "$STAMP" 2>/dev/null || echo 0)
if [ $((now - last)) -lt 3600 ]; then
  [ -z "$rate" ] && exit 0
  [ "$rate" -ge 300 ] && exit 0
fi
echo "$now" > "$STAMP"

s=$(speed)
[ "$s" = fail ] && exit 0                     # internet down: reconnecting will not help
[ "$s" -ge "$MIN_MBPS" ] && exit 0
sleep 5; s2=$(speed)
[ "$s2" = fail ] && exit 0
if [ "$s2" -ge "$MIN_MBPS" ]; then log "slow once (${s} Mbps), fine on retry (${s2} Mbps)"; exit 0; fi

networksetup -setairportpower "$WIFI" off; sleep 4; networksetup -setairportpower "$WIFI" on
gw=$(route -n get default 2>/dev/null | awk '/gateway/ {print $2}')
for i in $(seq 1 30); do [ -n "$gw" ] && ping -c1 -t2 "$gw" >/dev/null 2>&1 && break; sleep 1; done
sleep 3
log "Wi-Fi was slow (${s}, ${s2} Mbps; tx rate ${rate:-unknown}); reconnected, now $(speed) Mbps"
