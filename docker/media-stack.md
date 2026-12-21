# 🎬 Media Stack: Containers That Depend on a USB Disk

Three containers use an external hard disk instead of the internal eMMC. This page covers how they are kept from running without it.

| Container | Role | Access to the disk |
|---|---|---|
| 🎞️ `jellyfin` | Media server | Media folder, **read-only** |
| ⬇️ `qbittorrent` | Downloads | Media folder, read-write |
| 📚 `kiwix` | Offline copies of wikis, manuals and maps | Its own folder, **read-only** |

Jellyfin's and qBittorrent's settings stay on the eMMC. Only the large files are on the disk.

**Why an external disk:** the eMMC is small and wears with writes. Bulk data goes to a disk that can be swapped without touching the router.

## 🧩 The problem

`restart: unless-stopped` is right for most containers, but not for these two. If Docker starts them before the disk is mounted, the mount point is just an empty folder on the router's **system partition**:

- qBittorrent would write downloads into about 1 GB of free space. A full system partition breaks unrelated things, including the routing and DNS this box exists for.
- Jellyfin would find an empty library and could remove its entries.

A USB disk is often slower to appear than Docker, so this is a normal boot, not a rare case.

## 🛡️ The solution: start on mount, not on boot

Both containers use `restart: no`, and a small script decides when they run:

```mermaid
flowchart TD
    BOOT["🔌 Boot (rc.local)"] --> G
    PLUG["💽 Disk connected (hotplug)"] --> G
    G{"Disk mounted AND<br/>Docker ready?"}
    G -->|yes| START["▶️ Start qBittorrent + Jellyfin"]
    G -->|"no, retry every 5 s<br/>for up to 5 min"| G
    G -->|still no| LOG["📝 Log it, leave them stopped"]
    PULL["⏏️ Disk removed (hotplug)"] --> STOP["⏹️ Stop both"]

    style START fill:#2ecc71,color:#000
    style LOG fill:#f39c12,color:#000
    style STOP fill:#c0392b,color:#fff
```

| File | Installed as | Role |
|---|---|---|
| [`scripts/media-guard.sh`](scripts/media-guard.sh) | `/usr/bin/media-guard.sh` | Waits for the disk **and** the Docker daemon, then starts both containers |
| [`scripts/90-media`](scripts/90-media) | `/etc/hotplug.d/block/90-media` | Runs the guard when a disk appears, and stops the containers when the disk goes away |

Details that matter:

- **It checks `/proc/mounts`, not whether the folder exists.** The folder always exists; that is the trap.
- **The file is numbered `90`** so that it runs after OpenWrt's own `10-mount` handler.
- **It ends with `&` in `rc.local`**, so a missing disk cannot hold up the rest of the boot.
- **Giving up is deliberate.** After five minutes it logs one line and stops. Connecting the disk later triggers it again.

Kiwix is not guarded. It only reads, so it cannot fill the system partition; without the disk it has nothing to serve.

**Side effect to remember:** `restart: no` also means these two are not restarted if they crash. That is the price of having a single place that decides when they run.

## 🔍 Check

```sh
grep /mnt/data /proc/mounts        # the disk is really mounted
logread | grep media-guard         # what the guard decided
docker ps --format '{{.Names}}: {{.Status}}'
```

## 🪟 Files that don't show up on a Windows PC

The disk is also a network share. A file created **by the router itself** (a finished download, a backup copy) could stay invisible on a PC that had the folder open, even after a refresh. Reconnecting the network drive made it appear.

The cause is SMB3 directory leases: the PC keeps the folder listing in memory and expects the server to announce changes. Samba announces changes made through the share, not changes made locally on the router. Since this disk is mostly written locally, the feature is switched off in the Samba template:

```ini
[global]
    smb3 directory leases = no
```

## 🧭 Open items

- **Transcoding runs in software, on the small cores.** Hardware acceleration is off in Jellyfin and no video device is passed to the container, although the SoC has a video engine. Direct play is unaffected; a stream that needs converting would be slow.
- **The disk is formatted NTFS**, a leftover from its earlier life on Windows. It works through the kernel's `ntfs3` driver, but a native Linux file system would bring proper permissions and better repair tools. Changing it means moving everything off and back.
- **No disk health monitoring.** `smartctl` is not installed, so a failing disk would go unnoticed until reads fail.
- **No second copy** of anything on this disk. Accepted for media that can be obtained again.
