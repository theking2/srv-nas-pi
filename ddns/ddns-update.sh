#!/usr/bin/env bash
# Keep a dynamic DNS name (DuckDNS) pointing at the public IPv4 of the DMZ uplink.
#
# The public names (office.kingma.ch, ...) are CNAMEs to dmz.kingma.ch, which is a
# CNAME to $DDNS_DOMAIN.duckdns.org. Only this script ever has to change an address.
#
# Config comes from the environment (see ddns.env.example):
#   DDNS_DOMAIN   DuckDNS sub domain, without .duckdns.org
#   DDNS_TOKEN    DuckDNS token
#   DMZ_ADDR      local DMZ address to bind to (default 192.168.0.11). Policy routing
#                 (/etc/netplan/30-dmz-routing.yaml) sends it out via eth1.
#   FORCE_AFTER   re-send the address after this many seconds even when unchanged (default 86400)
set -euo pipefail

: "${DDNS_DOMAIN:?DDNS_DOMAIN not set}"
: "${DDNS_TOKEN:?DDNS_TOKEN not set}"
# Tolerate common config slips: stray whitespace/CR and a full ".duckdns.org" name.
DDNS_TOKEN=$(printf '%s' "$DDNS_TOKEN" | tr -d '[:space:]')
DDNS_DOMAIN=$(printf '%s' "$DDNS_DOMAIN" | tr -d '[:space:]')
DDNS_DOMAIN=${DDNS_DOMAIN%.duckdns.org}
DMZ_ADDR="${DMZ_ADDR:-192.168.0.11}"
FORCE_AFTER="${FORCE_AFTER:-86400}"
STATE_DIR="${STATE_DIRECTORY:-/var/lib/ddns-update}"
STATE="$STATE_DIR/last-ip"
mkdir -p "$STATE_DIR"

ipv4_re='^([0-9]{1,3}\.){3}[0-9]{1,3}$'

# Public address as seen from outside, over the DMZ uplink only. Ask two services so a
# single broken one cannot make us publish a wrong address.
ip=""
for url in https://api.ipify.org https://ifconfig.me/ip https://icanhazip.com; do
  cand=$(curl -4 -fsS -m 10 --interface "$DMZ_ADDR" "$url" 2>/dev/null | tr -d '[:space:]') || continue
  if [[ $cand =~ $ipv4_re ]]; then
    if [[ -z $ip ]]; then ip=$cand; continue; fi
    if [[ $cand == "$ip" ]]; then confirmed=1; break; fi
    echo "mismatch between lookup services ($ip vs $cand), not updating" >&2
    exit 2
  fi
done
if [[ -z ${confirmed:-} ]]; then
  echo "could not confirm the public IPv4 on $DMZ_ADDR (uplink down?)" >&2
  exit 1
fi

last=""; [[ -r $STATE ]] && last=$(<"$STATE")
age=$FORCE_AFTER; [[ -e $STATE ]] && age=$(( $(date +%s) - $(stat -c %Y "$STATE") ))

if [[ $ip == "$last" && $age -lt $FORCE_AFTER ]]; then
  echo "unchanged: $ip"
  exit 0
fi

# --get + --data-urlencode keeps the token out of the process list's URL parsing and logs.
reply=$(curl -4 -fsS -m 20 --get \
  --data-urlencode "domains=$DDNS_DOMAIN" \
  --data-urlencode "token=$DDNS_TOKEN" \
  --data-urlencode "ip=$ip" \
  https://www.duckdns.org/update)

if [[ $reply != OK* ]]; then
  echo "DuckDNS refused the update: $reply" >&2
  exit 1
fi

printf '%s\n' "$ip" > "$STATE"
echo "updated $DDNS_DOMAIN.duckdns.org: ${last:-none} -> $ip"
