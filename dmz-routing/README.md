# Two uplinks: LAN (`eth0`) and DMZ (`eth1`)

srv-nas-pi has two networks with an internet gateway each and no route between them:

| NIC  | Network            | Address          | Gateway          | Used for |
|------|--------------------|------------------|------------------|----------|
| eth0 | LAN `192.168.111.0/26` | `192.168.111.11` | `192.168.111.30` | clients, admin, default route of the host and the containers |
| eth1 | DMZ `192.168.0.0/24`   | `192.168.0.11`   | `192.168.0.1`    | WAN port forwards (80 -> 9080, 443 -> 9443), Tor relay |

Both interfaces get their address by DHCP. If both installed a default route with the same
metric, the kernel picked whichever came first and the other path silently lost its internet.
This directory pins every flow to the right uplink.

## Files

| File | Install to |
|------|-----------|
| `30-dmz-routing.yaml` | `/etc/netplan/30-dmz-routing.yaml` (mode 600), then `netplan apply`. OMV owns the `20-openmediavault-*.yaml` files, so the overrides live in a separate file. |
| `dmz-reply-mark.service` | `/etc/systemd/system/`, then `systemctl enable --now dmz-reply-mark.service` |

## What the rules do

```
ip rule
0:   from all lookup local
80:  to 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16 lookup main       private destinations: connected nets, docker bridges
90:  fwmark 0x100 lookup 100                                         replies of connections that came in on eth1
100: from 192.168.0.11 lookup 100                                    host traffic sourced from the DMZ address (tor, ...)
110: from 192.168.111.11 lookup 111                                  host traffic sourced from the LAN address
```

- `main` has a single default route, the LAN gateway. `eth1` installs no default route
  (`use-routes: false`).
- Table 100 sends everything out through `eth1` and `192.168.0.1`, table 111 through `eth0`.
- **Priority 80 is required.** Without it the catch-all default of table 111 captures traffic
  between the host and the containers (for example NPM `172.20.0.3` -> `192.168.111.11:8123`),
  and every proxy host with a backend on the NAS fails.
- **The mark is required.** A request from the internet is DNATed by Docker to the NPM
  container. The container's reply has the source `172.20.0.3` when the route is chosen (the
  rewrite back to `192.168.0.11` happens afterwards), so `from 192.168.0.11` does not match and
  the reply would leave through `eth0` and be lost. `dmz-reply-mark.service` marks new
  connections that arrive on `eth1` and restores the mark on the replies, rule 90 sends them
  back through `eth1`. Restore the mark only for packets that did *not* arrive on `eth1`:
  inbound packets that carry the mark are routed by table 100 as well and never reach the
  container (symptom: the handshake starts, the SYN-ACK is repeated, no data).

## Check

```bash
ip rule
ip route | grep default                                # only via 192.168.111.30
ip route get 1.1.1.1 from 192.168.0.11                 # via eth1
ip route get 1.1.1.1 from 192.168.111.11               # via eth0
ip route get 172.20.0.3 from 192.168.111.11            # dev br-... (not a gateway)
sudo iptables -t mangle -S DMZ_REPLY
curl -sk --resolve office.kingma.ch:443:<public ip> https://office.kingma.ch/    # from outside
```

When changing these rules over SSH, keep a copy of the working netplan file, validate with
`netplan generate` before `netplan apply`, and restore the copy if it fails.
