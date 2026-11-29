# MeTube

Web UI for [yt-dlp](https://github.com/yt-dlp/yt-dlp): paste a link, pick video or audio, quality and codec, and the file lands on the NAS. Replaces the OMV Downloader plugin, which was not ported to OMV 8 (removed 2026-11-29, see the maintenance log in the main README).

- Image: `ghcr.io/alexta69/metube` ([alexta69/metube](https://github.com/alexta69/metube)), arm64
- Managed in OMV under Services > Compose > Files as `metube`
- UI: <http://metube.kingma:8081> (DNS entry in `hosts.base` on net-ns, points to `192.168.111.11`; LAN address only, no NPM yet)
- Downloads: `/pool0/archive/media/downloads/metube`, share `media`, folder `downloads/metube` (`\\srv-nas-pi\media\downloads\metube`)
- Queue and history: `CHANGE_TO_COMPOSE_DATA_PATH/metube` (`/pool0/storage/compose/metube`)
- Files belong to `admin:users` (`PUID=1000`, `PGID=100`)

## No login

MeTube has no authentication. That is why the port is published on the LAN address only and not on the DMZ address `192.168.0.11`. Check:

```sh
curl -s -o /dev/null -w "%{http_code}\n" http://metube.kingma:8081/     # 200
curl -s -m 4 http://192.168.0.11:8081/ || echo "not on DMZ (good)"       # run on srv-nas-pi
```

## Usage notes

- **Codec:** with codec "auto" YouTube often delivers AV1 or VP9, which older players (Dragon Player, Windows without the AV1 extension, older TVs) cannot play. Set Codec to **H.264** in the options next to the URL field; MeTube remembers it per browser.
- **Quality:** "Best" can mean 4K. For talks use 1080p or 720p.
- **Audio:** **opus** uses the direct stream and is the most reliable. m4a sometimes gets HTTP 403 from YouTube or falls back to slow HLS.
- **Subtitles:** download type **Captions** saves an `.srt` with the same name as the video; players load it automatically.
- **Same video again:** if the file already exists, MeTube reports "finished" without downloading.
- **Cancelled downloads** leave `.part` / `.ytdl` files. Delete them before adding the same video in another format, otherwise yt-dlp tries to resume into the wrong file (HTTP 416).

## Later: through NPM

Planned: proxy host `metube.kingma` → `192.168.111.11:8081` with Websockets Support and a LAN-only access list (allow `192.168.111.0/26`), then publish the port on `127.0.0.1` only. The access list must come first: NPM serves LAN-only names on the WAN listener too. The DNS entry already exists, so the address then becomes `https://metube.kingma` without a port.
