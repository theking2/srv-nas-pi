# srv-nas-pi

Is a home server project that was build with Pi5, Radxa Penta PCI board, 4 4TB SSDs (WD Red SA500), a USB-Ethernet adaptor. Software Open Media Vault with Plugins ZFS and Compose. As container Lyrion Music Server, OpenSpeedTest, Nextcloud, Collabora and a small home webserver for the local IoT appliances. Backups are on the eSATAx connected HDD and a standby TrueNAS. A seconds Pi5 Based OMV with virtually the same setup is used for lab tests.

## PI5

Connected to LAN on the PI's ethernet port and to WAN on a Renkforce USB-Ethernet cable.

Add this to `/boot/firmware/config.txt`

```ini
dtparam=pciex1
dtparam=pciex1_gen=3
dtoverlay=pcie-32bit-dma-pi5
dtoverlay=dwc2,dr_mode=host
```

Needed for:

- penta pcie board
- Renkforce USB-Ethernet adaptor (???)
- pcie-32bit-dma-pi5 is needed because of newer kernel: ([dtoverlay=pcie-32bit-dma-pi5](https://forum.openmediavault.org/index.php?thread/59049-psa-rpi5-users-of-the-radxa-sata-hat-now-need-to-use-dtoverlay-pcie-32bit-dma-pi/#post437357))



Open Mediavault installed

## Monitoring

Icinga agent, monitored from srv-monitor: see [`icinga/`](icinga/README.md).

## zpool list

      NAME    SIZE  ALLOC   FREE  CKPOINT  EXPANDSZ   FRAG    CAP  DEDUP    HEALTH  ALTROOT
      pool0  14.5T  4.46T  10.1T        -         -    18%    30%  1.08x    ONLINE  -

## zfs list

      NAME            USED  AVAIL  REFER  MOUNTPOINT
      pool0          3.35T  7.42T  35.9K  /pool0
      pool0/archive  3.19T  1.44T  3.06T  /pool0/archive
      pool0/main     90.2G  59.8G  13.5G  /pool0/main
      pool0/storage  69.4G   553G  46.9G  /pool0/storage
      pool0/swap     4.18G  7.42T  2.55G  -


## Shares

 * `CHANGE_TO_COMPOSE_DATA_PATH` is set to point to `/pool0/storage/compose` and is used for large data
 * Compose `yaml` files that use `./` point to `/pool0/main/compose/appdata/<container-name>` and is used for configuration files.

| Name                  | Device        | Relative Path                       | Absolute Path                                                  |
|-----------------------|---------------|-------------------------------------|----------------------------------------------------------------|
| appdata<br>`./<container-name>`| pool0/main | compose/appdata/              | /pool0/main/compose/appdata                                    |
| backup                | pool0/storage | backup/                             | /pool0/storage/backup                                          |
| compose<br>`CHANGE_TO_COMPOSE_DATA_PATH`| pool0/storage | compose/          | /pool0/storage/compose                                         |
| compose_backup        | pool0/archive | long_archive/backup                 | /pool0/archive/long_archive/backup                             |
| media                 | pool0/archive | media/                              | /pool0/archive/media                                           |

## Router setup

IP | what | notes
-|-|-
192.168.0.1 | LAN | ISP1 router
192.168.0.11 | srv-nas-pi | via Renkforce USB
192.168.0.33 | ws-white | DMZ, llama-server for internal LAN use (`ki.kingma.ch` not served since 2026-12-19)
xxx.xxx.xxx.xxx | WAN | https://\*.kingma.ch and https://\*.king.ma all proxied through npm

## Nameserver

All public names are in metanet NS (Plesk, no API). The office ISP changes the public IPv4 of the DMZ router now and then (twice a year), so the names are a chain and only the last link is updated, by a timer on srv-nas-pi:

```
office.kingma.ch, cloud.kingma.ch, ...  CNAME  dmz.kingma.ch  CNAME  kingma-dmz.duckdns.org  A  <public IPv4>
```

See [`ddns/`](ddns/README.md).

## Routing and PAT

In a dedicated office ISP with provided Sagecom router. (Home traffic and LAN over a secondary ISP, hence the two nic)

Port | forwared | What
-|-|-
80 | 192.168.0.11:9080 | needed for speedtest (and let's encrypt renewals?)
443 | 192.168.0.11:9443 | nextcloud/onlyoffice-docserver
81 | 192.168.0.11:81 | NPM admin, off (we manage from LAN only)

srv-nas-pi has a gateway on each NIC. Replies of the port forwards must leave through the DMZ NIC, everything else through the LAN NIC: see [`dmz-routing/`](dmz-routing/README.md).

## Ports on srv-nas-pi

NPM runs in Docker and owns the standard ports on the LAN. The OMV web UI was moved off 443 to 8443. On the DMZ side NPM keeps the non-standard ports, because the router forwards to them (see above).

| Network | Address | Port | Service |
|---------|---------|------|---------|
| LAN | `192.168.111.11` | 80 | NPM, http → https redirect |
| LAN | `192.168.111.11` | 443 | NPM, https (e.g. `https://npm.kingma`) |
| LAN | `192.168.111.11` | 81 | NPM admin (http, via proxy host `npm.kingma`) |
| LAN | `192.168.111.11` | 8443 | OMV web UI (`https://srv-nas-pi.kingma:8443`) |
| DMZ | `192.168.0.11` | 9080 | NPM, WAN 80 forward |
| DMZ | `192.168.0.11` | 9443 | NPM, WAN 443 forward |

The published ports are defined in `containers/npm/compose.yaml`. The OMV port is set in System > Workbench.

## ws-white (LLM server in the DMZ)

ws-white runs `llama-server` (llama.cpp, router mode) on an RTX 2000 Ada. It sits in the DMZ. llama-server serves T3 Code and opencode on ws-white itself and, through srv-nas-pi, **internal LAN use only** (decided 2026-12-22). It is not public: `https://ki.kingma.ch` is no longer served since 2026-12-19. Reason: the public API had one gate (the API key), and llama.cpp parses untrusted network input. Hardening scripts and details: `~/Projects/ws-white-hardening` on ws-white. Documentation of the host itself (hardware, models, T3 Code, operations): [theking2/ws-white](https://github.com/theking2/ws-white) (private).

| What | Value |
|------|-------|
| DMZ address | `192.168.0.33` (DHCP reservation on the office router, MAC `d8:5e:d3:86:6e:e1`) |
| Service | `llama-server.service`, `127.0.0.1:8080` and `192.168.0.33:8080`, OpenAI-compatible API |
| Listen address | `LLAMA_LISTEN=127.0.0.1,192.168.0.33` in `/etc/llama-server/llama-server.env` |
| Public name | none. `ki.kingma.ch` (metanet NS, A record to the office WAN address) is not served |
| Auth | API key still required, `Authorization: Bearer <key>` or `X-Api-Key: <key>` |

### Network rules on ws-white

There is no route between LAN and DMZ, and ws-white has no LAN link (Wi-Fi off). Its firewall drops everything except srv-nas-pi's DMZ address:

| From | To ws-white | Why |
|------|-------------|-----|
| `192.168.0.11` (srv-nas-pi) | `22/tcp` | SSH jump host |
| `192.168.0.11` (srv-nas-pi) | ICMP | ping |
| `192.168.0.11` (srv-nas-pi) | `8080/tcp` | llama-server for LAN clients, through NPM. Keep |
| anything else | – | dropped |

SSH on ws-white takes keys only and only `johannes@192.168.0.11`.

### NPM and llama-server

Keep the public proxy host `ki.kingma.ch` disabled (NPM no longer answers for it, checked 2026-12-22). Keep the 8080 rule on ws-white.

For LAN access through NPM, use a proxy host with these settings (whether one exists was not checked when this was written):

1. Details: an internal domain name, scheme `http`, forward `192.168.0.33` port `8080`, Websockets Support on, Block Common Exploits on.
2. SSL: certificate, Force SSL, HTTP/2.
3. Access: `LAN only`, see [NPM](containers/npm/README.md). The API key is required as well.
4. Advanced, for long and streamed answers:

```nginx
proxy_read_timeout 600s;
proxy_send_timeout 600s;
proxy_buffering off;
proxy_request_buffering off;
client_max_body_size 50m;
```

### Console access from the LAN

Through srv-nas-pi, the only host in both networks. In `~/.ssh/config` on LAN clients:

```
Host ws-white
    HostName 192.168.0.33
    User johannes
    ProxyJump srv-nas-pi
```

The key stays on the client; srv-nas-pi only forwards the TCP connection. Cockpit is masked on ws-white: its login takes the account password and would bypass key-only SSH.

To use llama-server from a LAN client without NPM, tunnel it over that SSH connection: `ssh -N -L 8080:127.0.0.1:8080 ws-white`, then `http://127.0.0.1:8080` on the client.

### Test

```sh
# on ws-white: backend answers locally
curl -s http://127.0.0.1:8080/health                         # {"status":"ok"}

# on srv-nas-pi: reachable (firewall admits 192.168.0.11)
curl -s -m 5 http://192.168.0.33:8080/health                 # {"status":"ok"}

# from the LAN: console
ssh ws-white
```

### API keys

`/etc/llama-server/api-keys` on ws-white, one key per line, `#` for comments, `root:llama` 0640. One key per user or client, so a key can be revoked alone. After a change: `sudo systemctl restart llama-server`.

### Effect on srv-nas-pi jobs

- The OMV rsync job to `Johannes@ws-white/e$` (see Maintenance log 2026-11-28) cannot reach ws-white from the LAN. ws-white's firewall admits only SSH, ping and 8080 from `192.168.0.11`, so SMB is closed; an rsync over SSH to `192.168.0.33` would work, but pulling from a DMZ host into the NAS should be a deliberate decision.
- Icinga on srv-monitor (LAN) cannot check ws-white.
- No job on srv-nas-pi uses llama-server; it only passes LAN clients on.

## pool0 – tree

```
/pool0 $ tree -L 2
.
├── archive
│   ├── archive
│   ├── long_archive
│   └── media
├── main
│   └── compose
│       ├── appdata
│       ├── docker
│       ├── global.env
│       └── rclone
└── storage
    ├── Dropbox
    ├── backup
    ├── compose
    └── nextcloud_data
```

## pool0/storage/compose – tree

```
storage/compose/
├── collabora_coolwsd
│   ├── coolkitconfig.xcu
│   └── coolwsd.xml
├── lms_config
│   ├── cache
│   ├── core
│   ├── logs
│   └── prefs
├── mariadb_data
...
├── my-strom_htdocs
...
├── nextcloud
│   ├── config
│   ├── custom_apps
│   ├── nextclouddb
│   └── redis
├── npm
│   ├── data
│   └── letsencrypt
├── onlyoffice
│   ├── data
│   ├── db
│   ├── fonts
│   ├── lib
│   ├── logs
│   ├── rabbitmq
│   └── redis
├── torrelay
│   └── torrc
└── transmission
    ├── config
    └── watch
``` 



## Swap

### create swap volume on zfs pool:

```
zfs create -V 4G -b $(getconf PAGESIZE) -o compression=zle \
      -o logbias=throughput -o sync=always \
      -o primarycache=metadata -o secondarycache=none \
      -o com.sun:auto-snapshot=false pool0/swap

mkswap /dev/zvol/pool0/swap
```

### add the swap to fstab

```
/dev/zvol/pool0/swap none swap discard 0 0
```

### disable swap creation

```
sudo systemctl disable dphys-swapfile
```


## Maintenance log

2026-11-28, found by the new Icinga checks:

- Removed the orphaned remote mount `srv-remotemount-ws_white_E.mount` (`//ws-white/E$`). The workstation was retired (its replacement has the same name), and the Remote Mount plugin list was already empty, but the systemd unit was still enabled and failed on every boot. Also removed: its `remote-fs.target.wants` link and the dangling one of the older `wswhite_E` mount, the entry in `docker.service.d/waitAllMounts.conf`, the CIFS credentials file in `/root` and the empty folders under `/srv/remotemount`. Backup of the unit and drop-in: `/root/backup-remotemount-20261128-143539.tar.gz`. A new mount to ws-white belongs in Storage > Remote Mount, so OMV manages it.
- Disabled `clamav-freshclam-once.timer`. It clashed with the running `clamav-freshclam.service` daemon over the log lock and failed nightly; the daemon keeps the database up to date.
- `/etc/sudoers.d/debian_frontend` set to mode 0440. With 0644 sudo ignored the file, so `env_keep += DEBIAN_FRONTEND` is now in effect.
- Still open: the OMV rsync job to `Johannes@ws-white/e$` now points at the new workstation; check account, share and SSH key there.

2026-11-29:

- Removed the Downloader plugin (`apt purge openmediavault-downloader`). Version 7.0 was left over from OMV 7. No repo offers an 8.x build, and on OMV 8.7.1 its config failed validation (`uploadref: The value '0' is not a valid UUIDv4.`), so the Services > Downloader page could not load. Two queued jobs were lost: an NPO episode (curl) and a YouTube track (yt-dlp, m4a), both for `media`. Backup of the plugin config, the job list and `config.xml`: `/root/backup-downloader-20261129-185322.tar.gz`.
- `/usr/bin/youtube-dl` (yt-dlp, not owned by a package) is still there for manual downloads.
- Upstream issue for an OMV 8 release: [openmediavault-downloader#30](https://github.com/OpenMediaVault-Plugin-Developers/openmediavault-downloader/issues/30). Port in progress in the fork [theking2/openmediavault-downloader](https://github.com/theking2/openmediavault-downloader).
