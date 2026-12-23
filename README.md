# 🏠 Homelab

Documentation of my personal homelab — network infrastructure, container management, home automation, and workstation setup.

Every section answers three questions: **what** was built, **why** that approach was chosen over the alternatives, and **what it actually delivers** in day-to-day operation.

> 🔒 This repository contains no IP addresses, hostnames, credentials, port bindings, or other operational details. It documents architecture and reasoning, not configuration that could be replayed against the environment it describes.

![OpenWrt](https://img.shields.io/badge/OpenWrt-FriendlyWRT-1D3660?logo=openwrt&logoColor=white)
![Docker](https://img.shields.io/badge/Docker-WUD-2496ED?logo=docker&logoColor=white)
![Home Assistant](https://img.shields.io/badge/Home%20Assistant-ESPHome-41BDF5?logo=homeassistant&logoColor=white)
![Tailscale](https://img.shields.io/badge/Tailscale-VPN-000000?logo=tailscale&logoColor=white)
![CachyOS](https://img.shields.io/badge/CachyOS-KDE-1793D1?logo=archlinux&logoColor=white)

---

## 📊 Overview

| Layer | Technology | Status | What it delivers |
|---|---|---|---|
| 🌐 Router / Network OS | FriendlyWRT (NanoPi R6S) | ✅ Active | Full control over NAT, firewall, and routing instead of an opaque ISP-supplied device |
| 🔌 Fibre ONT | V-SOL V2802RH (bridge) | ✅ Active | A 2.5 GbE link to the router instead of the 1 GbE port of the ISP-supplied device |
| 🔗 DNS Chain | Dnsmasq → SmartDNS → DoH | ✅ Active | Encrypted, cached name resolution that is hard to bypass, for every client device — including devices connected remotely over VPN |
| 🚫 Ad/Content Blocking | Adblock (OpenWrt) | ✅ Active | Network-wide filtering with zero client-side setup — covers phones, TVs, and IoT devices alike |
| 📡 IoT Isolation | VLAN + firewall zone | ✅ Active | Smart devices reach a few router services, never the main LAN. Internet is off by default, with a per-device allowlist for those that need a vendor cloud |
| 🚦 QoS | SQM / CAKE | ✅ Active | Latency stays usable during heavy uploads; video calls and gaming no longer degrade |
| 📦 Container Management | Docker + WUD | ✅ Active | Update visibility across the stack without surrendering control to unattended auto-updates |
| 🎬 Media | Jellyfin + qBittorrent + Kiwix | ✅ Active | Local media and offline reference material, started only when their disk is really there |
| 🏡 Home Automation | Home Assistant + ESPHome | 🔧 In progress | Platform is running; device integrations are still being built out |
| 📡 RF Integration | CC1101 + ESP32-C6 | ✅ Working | Five shutters and a glass balcony controlled locally from Home Assistant |
| 💻 Workstation | CachyOS + KDE | 🔧 In progress | Daily driver running; Secure Boot and snapshot automation still open |
| 📺 Living-room TV | Android TV 8 + cleanyourtv | ✅ Active | Telemetry and ad services disabled (not uninstalled), offline home screen, every step reversible |

---

## 💡 Why This Project Exists

I work in IT infrastructure and systems support and I'm moving toward cloud engineering. A homelab is where I get to make architectural decisions end-to-end and then live with the consequences — something that's hard to practise in a production environment where the design is already set and mistakes are expensive.

The problems here are small-scale versions of real ones: layered DNS architecture and resolver bypass prevention, firewall zone segmentation, container lifecycle and update policy, storage layout on constrained hardware, and IoT integration. Getting them wrong has visible consequences (the internet stops working, the blinds don't move), which makes it a fast feedback loop.

**What this repository is meant to show** isn't a list of installed software — it's the reasoning behind each choice, the trade-offs accepted, and an honest account of what isn't finished yet.

---

## 🧭 Architecture

```mermaid
flowchart TD
    NET(("🌍 Internet"))
    REMOTE["💻 Remote PC"] --> NET
    NET <-->|🔐 Tailscale exit node| R6S

    NET <--> ADB["🚫 Adblock - Hagezi"]
    ADB --- DOH["🔗 HTTPS DNS Proxy - DoH"]
    DOH --- SDNS["🔗 SmartDNS"]
    SDNS --- DNSM["🔗 Dnsmasq"]
    DNSM --- SQM["🚦 SQM"]
    SQM <--> R6S["🌐 FriendlyWRT Router<br/>NanoPi R6S"]

    R6S -.->|hosts| DOCKER["📦 Docker Host"]
    DOCKER --> WUD["🔄️ WUD<br/>update monitoring"]
    DOCKER --> HA["🏡 Home Assistant"]
    DOCKER --> MEDIA["🎬 Media stack<br/>Jellyfin · qBittorrent · Kiwix"]
    HA --> MAT["🔗 Matter server"]
    HA --> ESP["💡ESPHome Devices"]
    ESP --> RF["📡 CC1101 + ESP32-C6<br/>RF bridge"]

    R6S --> AX6S["📶 AX6S<br/>Openwrt Wi-Fi AP"]
    AX6S --> SW1["⚙️ 1G Unmanaged Switch"]
    SW1 --> TV["📺 TV"]
    SW1 --> PS4["🎮 PS4"]
    SW1 --> RECAL["🕹️ Recalbox"]

    R6S -->|isolated VLAN| IOT["📡 IoT devices"]

    R6S --> SW2["⚙️ 2.5G Managed Switch"]
    SW2 --> PC1["🖥️ PC"]
    SW2 --> PC2["🖥️ PC"]
    SW2 --> LAP["💻 Laptop"]

    style R6S fill:#1D3660,color:#fff
    style DOCKER fill:#2496ED,color:#fff
    style HA fill:#41BDF5,color:#fff
    style IOT fill:#8e44ad,color:#fff
    style NET fill:#2d2d2d,color:#fff
```

---

## 🧮 Why ARM, Not x86

An x86 mini-PC would have been the conventional choice for a homelab router. This runs on an ARM SoC (Rockchip RK3588S) instead, and that was a deliberate decision rather than a cost compromise.

### The reasons that drove the choice

- **Power draw on an always-on device.** This machine never turns off — it's the router, so every other service depends on it being up. An ARM SoC idles at a few watts where a comparable x86 mini-PC idles several times higher. On a 24/7 device that difference isn't a rounding error; it's the difference between a device you forget about and a line item on the electricity bill.
- **No fans, no moving parts.** Passive cooling was a hard requirement. Fans are the most common mechanical failure point in always-on equipment: they collect dust, they degrade, and they fail gradually rather than cleanly — which on a router means thermal throttling that looks like a mysterious network slowdown long before anything obviously breaks. Removing the moving part removes the entire failure class.
- **Silence.** This lives in a home, not a rack in a basement. A fanless device can sit in a living space without anyone noticing it exists.
- **Less heat into the room.** Lower power draw means less waste heat, which matters both for the device's own longevity and for not warming the space it sits in.

### Additional advantages that came with it

- **Networking hardware is integrated, not bolted on.** The board ships with multi-gigabit interfaces built into the SoC package. Reaching the same interface count on x86 usually means either a specific niche board or adding a NIC — more cost, more power, more heat.
- **Fast cryptography on the CPU cores themselves.** The cores have dedicated AES instructions: a single one reaches about 1.27 GB/s with AES-GCM, far more than this connection needs. The SoC also has a separate crypto engine, but measurements showed no benefit from it here (see [`network/`](./network)).
- **Physical footprint.** The whole device is roughly the size of a paperback, which makes placement a non-issue.
- **Cost for the networking capability delivered.** Getting equivalent multi-gigabit interfaces on x86 costs meaningfully more for a workload that doesn't need x86-class single-thread performance in the first place.

### The trade-offs, honestly

ARM isn't free of downsides, and this project ran into them:

- **Occasional gaps in ARM64 image availability.** Mainstream images — Home Assistant, Mosquitto, ESPHome, and effectively everything else in this stack — publish multi-arch builds, so this is a non-issue day to day. Where it surfaces is smaller utility tooling: the tool used to reverse-engineer the running containers into a compose file (see [`docker/`](./docker)) needed a multi-arch fork. It's a minor detour when it happens, not an ongoing constraint.
- **Lower single-thread performance** than a comparable x86 chip. Irrelevant for routing and DNS, which parallelise well across cores — but it would matter for a workload that doesn't.
- **Less expansion.** No practical PCIe expansion path, so the hardware's capability is essentially fixed at purchase.
- **Some tuning is required to reach rated performance.** The SoC mixes fast and slow cores, and by default network interrupts can land on a slow one. They had to be placed deliberately (see [`network/cpu-affinity.md`](./network/cpu-affinity.md)). On x86 the defaults would more likely have been adequate out of the box.

**The conclusion:** for a router — a workload that's parallel, network-bound, and runs continuously — the ARM trade-offs land almost entirely on the favourable side. The constraints it imposes are real, but they're constraints on things this device doesn't need to do.

---

## 📂 Contents

| Folder | Status | What's documented |
|:---|:---:|---|
| 🌐&nbsp;[`network/`](./network) | ✅&nbsp;Complete | The router: WAN termination, the layered DNS chain and why each layer exists, firewall zone design, QoS, kernel and boot&#8209;time tuning, and monitoring — with the reasoning and the measurable outcome for each decision. Separate pages on [replacing the ONT](./network/ont-replacement.md), [IoT segmentation](./network/iot-segmentation.md), [CPU affinity](./network/cpu-affinity.md) and [maintenance](./network/maintenance.md). |
| 📦&nbsp;[`docker/`](./docker) | ✅&nbsp;Complete | The container stack (Home Assistant, MQTT, ESPHome, Matter, WUD), why host networking was chosen, the deliberate "notify, don't auto&#8209;update" policy — plus an honest backlog of known gaps. The [media stack](./docker/media-stack.md) has its own page. |
| 🏡&nbsp;[`smart‑home/`](./smart-home) | ✅&nbsp;Blinds&nbsp;done | RF&#8209;controlled roller blinds in Home Assistant: how the protocol was decoded, why the first replays failed, and the sensor roadmap that comes next. |
| 📺&nbsp;[`tv/`](./tv) | ✅&nbsp;Complete | Debloating a 2016 Philips Android TV with [cleanyourtv](https://github.com/Gathin23/cleanyourtv): what was disabled and the evidence for each, what was deliberately kept, the safety process, and what it cost versus delivered. |
| 🖥️&nbsp;[`workstation/`](./workstation) | 🚧&nbsp;In&nbsp;progress | CachyOS + KDE daily driver: why each component was chosen, and the open items (Secure Boot, snapshot automation) still to be closed. |

---

## 🛠️ Technologies

`OpenWrt/FriendlyWRT` · `nftables` · `VLAN` · `GPON` · `Dnsmasq` · `SmartDNS` · `DNS-over-HTTPS` · `Adblock` · `SQM/CAKE` · `Docker` · `WUD` · `Home Assistant` · `ESPHome` · `Matter` · `Mosquitto/MQTT` · `Jellyfin` · `qBittorrent` · `Kiwix` · `CC1101` · `Tailscale` · `CachyOS` · `KDE` · `Btrfs` · `Android TV` · `ADB`

---

## 📄 License

Released under the MIT License — see [`LICENSE`](./LICENSE). These are notes and architectural descriptions rather than deployable configuration; adapt anything here to your own security requirements before relying on it.
