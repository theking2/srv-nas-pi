# Dynamic DNS for the DMZ uplink

The office ISP reassigns the public IPv4 of the DMZ router (`192.168.0.1`) from time to
time (last seen: `178.39.69.163` to `178.38.54.186`). The Plesk DNS at metanet has no API,
so the address is kept in a free dynamic DNS name that a timer on srv-nas-pi updates.

```
office.kingma.ch  CNAME  dmz.kingma.ch          (Plesk, set once)
cloud.kingma.ch   CNAME  dmz.kingma.ch          (Plesk, set once)
office.king.ma    CNAME  dmz.kingma.ch ...      (same for the other zones)
dmz.kingma.ch     CNAME  <name>.duckdns.org     (Plesk, set once)
<name>.duckdns.org  A    public IPv4            (updated by ddns-update.timer)
```

Tor uses `Address office.kingma.ch` in its torrc, so it follows the chain as well.

## One time setup

1. Create a DuckDNS account, add the sub domain `<name>` and copy the token.
2. In Plesk change `dmz.kingma.ch` from the `A` record to a `CNAME` to `<name>.duckdns.org.`
   (the trailing dot matters). Keep the TTL at 300.
3. On srv-nas-pi:

   ```bash
   sudo install -m 755 ddns-update.sh /usr/local/bin/ddns-update.sh
   sudo install -m 644 ddns-update.service ddns-update.timer /etc/systemd/system/
   sudo install -m 600 -o root ddns.env.example /etc/ddns-update.env
   sudoedit /etc/ddns-update.env            # set DDNS_DOMAIN and DDNS_TOKEN
   sudo systemctl daemon-reload
   sudo systemctl start ddns-update.service  # first run, check the journal
   journalctl -u ddns-update.service -n 5 --no-pager
   sudo systemctl enable --now ddns-update.timer
   ```

## How it works

- Every 5 minutes it asks public lookup services for the IPv4 seen from `192.168.0.11`
  (the DMZ address). Policy routing in `/etc/netplan/30-dmz-routing.yaml` sends traffic
  from that address out through `eth1`, so the answer is the DMZ uplink address and not the
  LAN one. At least two services must agree.
- If it differs from the last published address (or the last update is older than 24 h) it
  sends the new address to DuckDNS.
- If the uplink is down it fails, and does not touch DNS.

## Monitoring

Add an Icinga check that the unit did not fail (`systemctl is-failed ddns-update.service`) and
that `dig +short office.kingma.ch` ends in the same address as `curl --interface 192.168.0.11 https://api.ipify.org`.

## Caches

LAN clients resolve through `net-ns` (dnsmasq, `max-cache-ttl=600`), so a change can take up to
10 minutes to show up locally.
