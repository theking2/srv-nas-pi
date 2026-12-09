# sata-disk-recover

Makes sure the four pool SSDs identify correctly before ZFS imports `pool0`, and rescans the SATA link if they do not.

## Problem

On 2026-12-09, after a planned power cut of all equipment, the four WD Red SA500 4 TB SSDs (Silicon Motion SM2259) came up as `SM2259AC-10-0082`, 1 GiB, 3.0 Gbps instead of 6.0 Gbps. `zfs-import-cache` found no `pool0`, so nothing that lives on the pool started. A plain reboot twelve minutes later fixed it. SMART and the pool were fine.

libata reads a disk's identity once at probe and does not re-read it. A disk probed while it is still initialising keeps the wrong identity until the link is reset. Writing `- - -` to `/sys/class/scsi_host/hostN/scan` makes libata reset the link and re-probe.

## What it does

`/usr/local/sbin/sata-disk-recover` runs before `zfs-import-cache.service`:

1. Counts the disks on AHCI hosts whose model contains `EXPECT_MODEL` and whose size is at least `MIN_GB`.
2. If all `EXPECT_DISKS` are fine it exits at once, so a normal boot is not delayed.
3. Otherwise it deletes the wrongly identified devices, rescans the hosts that have no good disk, waits `INTERVAL` seconds and checks again.
4. After `TIMEOUT` seconds it exits 1. The unit shows as failed (Icinga's `systemd units` check warns on any failed unit) but the import is not blocked.

Hosts that already have a good disk are never touched.

| Setting | Default |
|---|---|
| `EXPECT_DISKS` | `4` |
| `EXPECT_MODEL` | `WD Red SA500` |
| `MIN_GB` | `1000` |
| `TIMEOUT` | `120` |
| `INTERVAL` | `10` |

Override in `/etc/default/sata-disk-recover` (shell syntax) or in the environment. Keep `TIMEOUT` below the unit's `TimeoutStartSec` (150).

## Install

```bash
sudo install -m 755 sata-disk-recover /usr/local/sbin/
sudo install -m 644 sata-disk-recover.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable sata-disk-recover.service
```

## Test

```bash
sudo sata-disk-recover                 # healthy: "OK: 4 of 4 disks ..." and exit 0
sudo sata-disk-recover -n              # dry run, changes nothing
sudo EXPECT_MODEL=Nope TIMEOUT=1 sata-disk-recover -n   # shows what a bad state would trigger
journalctl -b -u sata-disk-recover
```

Never run it without `-n` and a wrong `EXPECT_MODEL` while the pool is imported: it would delete the pool's disks.

The recovery path (delete, rescan, disk re-identifies) has not been seen on a real fallback-state disk yet, only the check and the dry run.
