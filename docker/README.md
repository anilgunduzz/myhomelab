# 📦 Docker — Container Stack & Update Management

Eight containers run on the same FriendlyWRT host described in [`network/`](../network): five for home automation and its upkeep, three for media. Containers were originally created ad-hoc through DockerMan's web UI rather than from a compose file, so the fleet is periodically reverse-engineered into a `docker-compose.yml` using [`docker-autocompose`](https://github.com/Red5d/docker-autocompose) — turning an undocumented, manually-assembled stack into something reproducible.

The media containers depend on an external disk and are started differently. They have their own page: [`media-stack.md`](media-stack.md).

> ⚠️ This document describes architecture and design decisions. Port bindings, privilege flags, socket paths, and authentication details are intentionally omitted.

## 🗺️ Stack Overview

```mermaid
flowchart TD
    subgraph Host["FriendlyWRT Host — all containers share the host network namespace"]
        HA[🏡 Home Assistant]
        MQ[📨 Mosquitto MQTT]
        ESP[🔧 ESPHome]
        WUD[🔄 WUD]
        MAT[🔗 Matter server]
        MEDIA[🎬 Jellyfin · qBittorrent · Kiwix]
    end

    ESP -->|builds & flashes firmware| DEV[📡 ESPHome devices<br/>e.g. CC1101 RF bridge]
    DEV -->|publishes state| MQ
    HA <-->|MQTT integration| MQ
    HA <-->|native ESPHome API| ESP
    HA <-->|Matter integration| MAT
    DISK[(💽 External disk)] --> MEDIA
    WUD -.->|polls image registries<br/>+ local container state| HA
    WUD -.-> MQ
    WUD -.-> ESP
    WUD -.-> MAT
    WUD -.-> MEDIA

    style HA fill:#41BDF5,color:#fff
    style MQ fill:#3C5280,color:#fff
    style ESP fill:#000000,color:#fff
    style WUD fill:#2496ED,color:#fff
    style MAT fill:#8e44ad,color:#fff
    style MEDIA fill:#2d2d2d,color:#fff
```

| Container | Image | Version | Role |
|---|---|---|---|
| 🏡 `homeassistant` | `home-assistant:stable` | 2026.12.3 | Automation engine & dashboard |
| 📨 `mosquitto` | `eclipse-mosquitto` | 2.1.4 | MQTT message broker |
| 🔧 `esphome` | `esphome/esphome:stable` | 2026.12.2 | ESP device compiler & dashboard |
| 🔗 `matterjs-server` | `matterjs-server:stable` | 1.6.2 | Matter controller used by Home Assistant |
| 🔄 `wud` | `getwud/wud` | 8.3.0 | Container update monitoring |
| 🎞️ `jellyfin` | `jellyfin/jellyfin` | 12.4 | Media server |
| ⬇️ `qbittorrent` | `linuxserver/qbittorrent` | 5.3.0 | Downloads |
| 📚 `kiwix` | `kiwix/kiwix-serve` | 3.8.2 | Offline wikis, manuals and maps |

*Versions as running on 2026-12-21, with no updates pending. They were read from the applications, not from the container labels: when WUD updates a container it recreates it with the old labels, so `docker inspect` still showed the July version of Home Assistant after the update.*

---

## 🌐 Why Host Networking Everywhere

All eight containers share the host's network namespace rather than using Docker's default bridge. This is a deliberate trade-off:

- **Home Assistant, ESPHome and the Matter server depend on multicast** (mDNS, SSDP) for device discovery — ESPHome nodes announcing themselves on the LAN, and Home Assistant discovering Chromecasts, HomeKit devices, and similar integrations. Docker's bridge network NATs traffic and does not forward multicast, which silently breaks discovery in ways that are frustrating to diagnose (devices simply never appear). Host networking avoids this entirely, without needing a macvlan network or maintaining per-integration port mappings. Matter also relies on IPv6, which works here without any Docker-side IPv6 setup.
- **The MQTT broker must be reachable by LAN devices** as though it were a bare-metal service, rather than through Docker's NAT layer.
- **The cost is namespace isolation.** These containers have no network stack of their own: they sit on the router's, and the `docker` firewall zone does not apply to them. For the home-automation containers that is a conscious trade, and discovery works reliably out of the box in return.
- **The other four do not have that excuse.** Jellyfin, qBittorrent, Kiwix and WUD do not depend on multicast for their main job. They use host networking for simplicity, and moving them to a bridge network would restore isolation where it is worth most: qBittorrent exchanges data with strangers by design. Listed in the backlog.

A side effect worth noting: because host networking is in use, the `expose:` declarations that `docker-autocompose` emits are inert — `expose` is a bridge-network concept and has no effect in this mode. Services bind directly to host ports.

## 🏡 Home Assistant

- Runs with **elevated device access**, which is required for local hardware integrations — USB radio adapters (Zigbee/Z-Wave) and Bluetooth need direct device visibility that Docker's default restricted device set doesn't provide. This elevation is scoped to this one container; the others run without it.
- Config is bind-mounted from the host, so `configuration.yaml`, automations, and the history database persist independently of the container lifecycle and can be edited or backed up directly from the filesystem.
- Uses the **s6-overlay** init system from Home Assistant's base image, which supervises multiple internal services (the core process, its supervisor hooks, and the wheel-installer) inside a single container.

## 📨 Mosquitto — The Integration Bus

- Acts as the MQTT broker linking **ESPHome devices → Home Assistant**. This runs *alongside* Home Assistant's native ESPHome API integration rather than replacing it — having both transports available means device state can be consumed via whichever path a given ESPHome component supports best.
- Started with an **explicit configuration file** rather than the image's defaults, mounted from the host so broker settings are editable and version-controllable.
- **Config and data are separate volumes**, so broker configuration can be changed without touching persisted retained messages and subscription state.

## 🔧 ESPHome

- Runs in **dashboard mode**, providing the web UI used to author, compile, and OTA-flash firmware for the ESP8266/ESP32 devices in the smart-home setup — including the CC1101 RF bridge documented in [`smart-home/`](../smart-home).
- The config directory is bind-mounted, so device YAML definitions and the build cache live on the host. The build cache matters: ESPHome compiles firmware from source, and losing the cache means every subsequent build recompiles the entire toolchain output from scratch.

## 🔗 Matter Server

- Runs the Matter controller as a separate process, the way Home Assistant expects when it is installed as a container rather than as Home Assistant OS.
- Uses the IoT network as its primary interface for device traffic, while its control interface for Home Assistant listens on loopback only.
- Runs as an unprivileged user.
- Matter devices live in the IoT network, so the firewall needs a rule for them. See [`network/iot-segmentation.md`](../network/iot-segmentation.md).

## 🔄 WUD — Notify, Don't Auto-Update

WUD watches container images and surfaces available updates, but is deliberately configured **not** to apply them:

| Setting | Value | Reasoning |
|---|---|---|
| Watch schedule | Daily (cron, midnight) | Once a day is sufficient; more frequent polling adds registry traffic for no benefit |
| Trigger threshold | `all` | Evaluate every watched container, not just major/minor version bumps |
| Image prune | `true` | Reclaim superseded image layers automatically — important on constrained eMMC storage |
| Auto-apply | **`false`** | The core decision — see below |

**Why `auto = false`:** in a home-automation stack, an unattended overnight update can silently break RF device integrations or trigger a Home Assistant config migration that needs manual intervention. Discovering that the blinds stopped responding because a container updated itself at 03:00 is a far worse outcome than applying updates a few days late. **Result:** the stack stays current without ever changing underneath me — updates are applied deliberately, at a time when there's capacity to verify them and roll back if needed. WUD's job here is *visibility*, not automation.

**Digest watching is enabled selectively**, on `esphome`, `mosquitto`, `matterjs-server` and `kiwix`. They track floating tags (`stable` and `latest`), where the underlying image can change without the tag changing — digest comparison is the only way to detect that. It is deliberately not enabled on `wud` itself, to avoid the tool watching its own image.

WUD requires access to the local Docker API in order to enumerate containers and compare image digests. This is inherent to what the tool does, and is the reason it is treated as a privileged component of the stack rather than an ordinary service.

---

## 🧮 CPU Placement

Every container is limited to cores 0–3 (`cpuset`), the four small cores of the SoC. The big cores are reserved for routing. A library scan or a firmware build can therefore slow other containers down, but not the household's internet. Background and measurements: [`network/cpu-affinity.md`](../network/cpu-affinity.md).

Memory use on a normal day is about 1.7 GB for all eight together, of the router's 8 GB. Home Assistant is the largest at roughly 700 MB.

---

## 📂 Storage Layout

Settings and databases live under `/opt/docker/` — the dedicated eMMC partition described in [`network/README.md`](../network/README.md#-docker-host), which keeps container storage entirely off the OpenWrt firmware overlay. Media files are on an external disk.

```
/opt/docker/
├── homeassistant/config/   # configuration.yaml, automations, history DB
├── mosquitto/
│   ├── config/             # mosquitto.conf
│   └── data/               # persisted retained messages & subscriptions
├── esphome/                # device YAML definitions, build cache
├── matterjs-server/data/   # Matter fabric credentials and device data
├── jellyfin/               # config, metadata, cache
└── qbittorrent/config/     # client settings
```

Six of the eight containers use `restart: unless-stopped`. **Result:** the stack recovers by itself after a power cut or host reboot — important because this hardware is also the router, so it reboots for reasons unrelated to home automation — while a deliberate manual stop is still respected rather than being undone on the next restart. Jellyfin and qBittorrent use `restart: no` on purpose, because they must not start before their disk is mounted ([`media-stack.md`](media-stack.md)).

---

## 💾 Home Assistant Backup

Until December 2026 there was no backup at all. A failed eMMC would have meant rebuilding automations, history and device pairings by hand.

```mermaid
flowchart LR
    HA["🏡 Home Assistant<br/>weekly, encrypted"] --> E["💾 eMMC<br/>last 3"]
    E -->|"daily check,<br/>copy and compare"| D["💽 External disk<br/>last 8"]
    HA -.->|planned| C["☁️ Off-site copy"]

    style HA fill:#41BDF5,color:#fff
    style C fill:#555,color:#fff
```

- **Home Assistant's own scheduler makes the backup**, weekly, with settings and history. Weekly is enough here because the configuration rarely changes. A manual backup before each update and after pairing a new device covers the rest.
- **[`scripts/ha-backup-copy.sh`](scripts/ha-backup-copy.sh) copies it to the external disk.** Home Assistant could write there directly, but then a missing disk would mean no backup. This way the first copy never depends on the disk.
- **The script runs daily although backups are weekly**, so manual backups are picked up the next morning. It skips files that are still being written, compares each copy with the original, and does nothing if the disk is not mounted.
- **The encryption key is kept away from the backups.** Without it they cannot be restored; stored next to them, the encryption would be pointless.

**Still open:** both copies are in the same room, so an off-site location comes next. A restore has not been tested yet, and until it has, this is a backup on trust.

---

## 🧭 Known Gaps & Backlog

Documenting a homelab honestly means documenting what isn't finished. These are real, identified issues in the current stack, listed with the benefit closing each one would deliver:

- **No off-site copy of the Home Assistant backup, and no tested restore.** See [the section above](#-home-assistant-backup).
- **No log rotation is configured.** All containers use the default `json-file` logging driver with no `max-size` or `max-file` limits, so logs can grow without bound. In practice they are small so far (the largest is about 1.4 MB), which makes this a cheap precaution rather than an emergency. A daemon-wide default in `daemon.json` covers it, and applies to containers created afterwards.
- **No memory limits.** CPU use is confined to the small cores, but nothing limits memory. A runaway process could starve the host — which is not just a NAS, but the router handling all network traffic. Bounding Home Assistant's memory in particular is the highest-value change here.
- **Health checks are incomplete.** ESPHome, Jellyfin, the Matter server and WUD ship one in their image. Home Assistant, Mosquitto, qBittorrent and Kiwix have none, so a hung-but-running service there goes unnoticed. Docker only *reports* health; it does not restart an unhealthy container by itself.
- **`latest` tags in use** for Mosquitto, WUD, Jellyfin, qBittorrent and Kiwix. WUD makes changes *visible* rather than silent, but pinning to explicit versions would make rollbacks deterministic.
- **Isolation for the containers that do not need host networking.** Moving qBittorrent, Jellyfin, Kiwix and WUD from host to bridge networking would put them behind the `docker` firewall zone. Docker's default address range overlaps with a range the ISP uses internally, so `bip` should be set in `daemon.json` first.
- **The generated compose file is outdated and not re-deployable as-is.** It covers four of the eight containers and still references Home Assistant by a raw image digest. `docker-autocompose` also emits the legacy `version:` key (obsolete in Compose V2) and declares an auto-created volume as `external: true`, so a fresh `docker compose up` on a clean host would fail. It is a *documentation artifact*, not yet a deployment artifact. Converting it into a genuinely reproducible stack is the next step.
- **Mosquitto runs in UTC** because its timezone was never set, so its log timestamps are offset from the rest of the stack — a small thing that makes cross-container log correlation unnecessarily annoying.
- **No update notifications are configured.** WUD surfaces pending updates in its dashboard only; there's no push notification path, so noticing an update still requires actively looking. Wiring a notification trigger would close the loop on the notify-don't-automate design.

**Closed since the last revision**

- **Home Assistant updates are detected again.** The container used to run from a raw image digest, which gave WUD nothing to compare. It now uses the `stable` tag, and WUD reports new releases.
- **Containers use the filtered DNS chain.** `daemon.json` came with two public resolvers, and every container got them, even with host networking. Container lookups left the network unencrypted and skipped the blocklist: a name blocked for every LAN device still resolved inside the Home Assistant container. `dns` now points at the router's own resolver. Verified afterwards inside all eight containers, and with a packet capture on the WAN side. Restarting Docker for this change had a side effect worth knowing, described in [`network/maintenance.md`](../network/maintenance.md#after-restarting-docker-by-hand).
- **Home Assistant is backed up** every week, with a second copy on the external disk.

---

## 🛠️ Stack

`Docker` · `WUD (What's Up Docker)` · `Home Assistant` · `ESPHome` · `Matter` · `Eclipse Mosquitto (MQTT)` · `Jellyfin` · `qBittorrent` · `Kiwix` · `docker-autocompose` · `s6-overlay`
