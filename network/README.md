# 📡 Router & Network — FriendlyWRT on NanoPi R6S

The router is the core of this homelab: it terminates the WAN connection, runs the full DNS stack, enforces firewall policy, hosts Docker, and handles QoS and monitoring. This document covers every meaningful configuration decision made on it.

> ⚠️ All IP addresses, hostnames, MAC addresses, interface names and credentials referenced below are illustrative placeholders — not real values from my network.

**More detail in this folder**

| Page | Covers |
|---|---|
| [`iot-segmentation.md`](iot-segmentation.md) | The IoT VLAN: what devices may reach, the per-device internet allowlist, and how hard-coded DNS and time servers are caught |
| [`ont-replacement.md`](ont-replacement.md) | Swapping the ISP's fibre ONT for one with a 2.5 GbE port, step by step |
| [`cpu-affinity.md`](cpu-affinity.md) | Keeping packets on the fast cores and containers on the slow ones |
| [`maintenance.md`](maintenance.md) | Safe updates, checks, backup, and an incident where ad blocking silently stopped |
| [`scripts/`](scripts) | The scripts those pages refer to |

*Last checked against the running router: 2026-12-21.*

## 🖥️ Platform

| Component | Detail |
|---|---|
| Hardware | NanoPi R6S (Rockchip RK3588S, 8-core, 2× 2.5GbE + 1× 1GbE) |
| OS | FriendlyWRT (OpenWrt-based) |
| Boot / Storage | Boots from onboard eMMC (`boot_from_emmc`) |
| Firewall backend | `nftables` (firewall4) |
| Timezone / NTP | Europe/Istanbul, with a 4-server NTP pool for redundancy |

---

## 🌍 WAN — PPPoE Termination

The router terminates the ISP connection directly over **PPPoE**, rather than leaving the ISP-supplied modem in router mode. The ONT in front of it only bridges. It is my own device instead of the ISP's, and it adds the ISP's VLAN tag, so the PPPoE session on the router runs untagged on the physical port. How that swap was done: [`ont-replacement.md`](ont-replacement.md). This puts NAT, firewall and DNS entirely under my control instead of behind a second, opaque NAT layer.

Key decisions:

- **`peerdns '0'`** — the WAN interface refuses to accept the DNS servers the ISP pushes during PPPoE negotiation. This is the *first* of three independent layers preventing ISP DNS from ever being used. **Result:** browsing metadata never reaches the ISP's resolvers, and ISP-level DNS interception or injection has no path into the network.
- **WAN DNS pinned to `127.0.0.1`** — the router resolves through its own local stack, not upstream.
- **`mtu '1492'`** — the correct PPPoE MTU (1500 minus the 8-byte PPPoE header), paired with `mtu_fix` on the WAN firewall zone for MSS clamping. **Result:** eliminates the classic PMTU black-hole symptom where most of the internet works but a handful of HTTPS sites hang forever — a failure that is notoriously hard to diagnose from the client side.
- **`norelease '1'`** — the session isn't torn down cleanly on reconfiguration, which keeps the ISP from re-assigning a different address on every minor config change.
- **The ISP uses carrier-grade NAT**, so the WAN interface has no public IPv4 address and port forwarding from the internet cannot work. This is one of the reasons remote access runs over Tailscale. IPv6 is the only end-to-end reachable path, and the firewall rejects unsolicited inbound traffic there too.
- **A dedicated, normally-disabled `ONT_Access` interface** sits on the same physical port, set to `auto '0'`. **Why:** the ONT's management interface is occasionally needed for line diagnostics, but leaving a route to it permanently up means every LAN device can reach a separate device with its own credentials and firmware. **Result:** the diagnostic path exists when needed and simply doesn't exist the rest of the time.

---

## 🔗 DNS Chain

The goal: a resolution path that is **encrypted on its way out**, **filtered network-wide**, **fast via local caching**, and **hard to bypass** from a client device.

```mermaid
flowchart LR
    A[LAN Client] -->|DHCP-assigned DNS| B[dnsmasq<br/>:53]
    B -->|forwards to 127.0.0.1:6053| C[SmartDNS<br/>:6053]
    C -->|upstream 1| D1[HTTPS DNS Proxy<br/>:5053]
    C -->|upstream 2| D2[HTTPS DNS Proxy<br/>:5054]
    D1 -->|DoH / 443| E1[Quad9]
    D2 -->|DoH / 443| E2[Cloudflare]

    F[Adblock<br/>Hagezi lists] -.->|blocklists injected at| C

    style B fill:#1D3660,color:#fff
    style C fill:#41BDF5,color:#fff
    style D1 fill:#2496ED,color:#fff
    style D2 fill:#2496ED,color:#fff
    style F fill:#c0392b,color:#fff
```

### 1️⃣ dnsmasq — DHCP + first-hop resolver

- Serves DHCP and resolves local `.lan` hostnames, with `expandhosts` and `readethers` so statically-known hosts resolve without extra configuration.
- **`noresolv '1'` + `no-resolv` in `/etc/dnsmasq.conf`** — dnsmasq never reads `/etc/resolv.conf`. Without this, whenever the upstream chain hiccuped, dnsmasq would silently fall back to whatever resolver the WAN handed out, defeating the entire encrypted path without any visible error. This is the second of the three anti-leak layers.
- **All non-local queries forwarded to `127.0.0.1#6053`** — a single explicit upstream, straight into SmartDNS.
- **`cachesize '1000'`** — a modest front-line cache, since the real caching happens one layer down in SmartDNS.
- **`ednspacket_max '1232'`** — caps EDNS payload size at the value recommended by the DNS Flag Day guidance, avoiding fragmented UDP responses that some middleboxes silently drop.
- **`filter_aaaa` is off, after being on for a long time.** AAAA answers used to be suppressed because native IPv6 from the ISP had been inconsistent and clients stalled before falling back to IPv4. Re-tested in December 2026: no packet loss, latency within about 2 ms of IPv4 (faster to one provider, slower to another), and a 10/10 result on test-ipv6.com. With carrier-grade NAT on the IPv4 side, IPv6 is also the only native end-to-end path. If the old symptom returns, this one option brings the filter back.
- **`rebind_protection '1'`** — discards upstream answers that point at private addresses. Without it, a malicious website can use its own DNS name to make a visitor's browser talk to devices on the LAN. The blocklist does not conflict with this, because blocked names get "does not exist" rather than a private or zero address. A public name that points at an internal address on purpose would need an entry in the domain whitelist.
- **`localservice`** — DNS service is restricted to local subnets only, so the resolver never answers queries arriving from outside the network. **Result:** the router cannot be conscripted into a DNS amplification attack, which is the standard failure mode of an accidentally-open resolver.

### 2️⃣ SmartDNS — caching, dual-stack selection, filter enforcement point

- Listens on `6053`. A port for a second test instance is configured, but the instance is not enabled.
- **`dualstack_ip_selection`** — when both A and AAAA records exist, SmartDNS actively measures and returns the faster of the two rather than blindly preferring IPv6.
- **`serve_expired` + `cache_persist`** — stale entries keep being served while a refresh happens in the background, and the cache survives a reboot. **Result:** a router restart or brief upstream outage is invisible to everyone in the house instead of producing 30 seconds of "the internet is broken" — which matters when the router also serves people who didn't choose to run a homelab.
- **`rr_ttl_min '600'`** — enforces a 10-minute floor on TTLs, overriding CDNs that hand out 30-second TTLs. **Result:** far fewer upstream queries, which here means less DoH round-trip latency on frequently-visited domains and noticeably faster first-connection times.
- **`force_https_soa`** — returns an empty SOA for HTTPS/SVCB record types, which prevents clients from discovering and switching to their own DoH endpoints and bypassing this chain.
- **`bind_device`** — binds the listener to a specific device rather than all addresses, limiting exposure.
- **Two independent upstreams**, each pointed at a *local* DoH proxy instance rather than a public IP directly. SmartDNS can fail over between providers without any client noticing.

### 3️⃣ HTTPS DNS Proxy — DoH termination

- Two instances run in parallel, one per provider (Quad9 and Cloudflare), each listening on its own loopback port and each bootstrapping via that provider's plain resolver IPs before switching to `https://.../dns-query`.
- **`force_dns` with ports `53` and `853`, scoped to `src_interface lan`** — queries to a hardcoded DNS server (port 53) are redirected back into the chain, and DNS-over-TLS (port 853) is rejected so the client falls back. This is the third and final anti-bypass layer, and the one that covers smart TVs that ship with hardcoded resolvers. The IoT network needs its own rule, described in [`iot-segmentation.md`](iot-segmentation.md).
- **`canary_domains_icloud` + `canary_domains_mozilla`** — answers the special "canary" domains that Firefox and Apple devices query to decide whether to enable their own built-in DoH. Responding correctly makes those clients *voluntarily* disable their private DoH and use the network resolver — which is what makes network-wide filtering actually work on them.
- **`notrack_dns`** — exempts the loopback hop between SmartDNS and the two proxies from connection tracking. Those lookups are frequent and short-lived, and tracking them has no value because they never leave the router.
- **`listen_addr '127.0.0.1'`** — the proxies are only reachable from the router itself, never from the LAN.

### 🚫 Adblock

- Uses the **Hagezi "ultimate" wildcard** blocklist feed. **Result:** ads and trackers are blocked on devices that cannot run a blocker themselves — smart TVs, phone apps, and IoT devices phoning home — which no browser extension can achieve.
- Critically, it's bound to the **SmartDNS instance** (`adb_dns 'smartdns'`, `adb_dnsinstance '6053'`) rather than to dnsmasq. Filtering therefore happens at the same hop that everything is forced through, so no client can escape it, and the blocklist doesn't have to be reloaded into dnsmasq's own cache.
- `adb_fetchretry '5'` handles the case where the router boots and tries to fetch lists before the PPPoE session is fully up.
- **"Enabled" does not mean "blocking".** A package update once left Adblock running with an empty list. What happened, and the number to check instead, is in [`maintenance.md`](maintenance.md).

### 🕳️ What the chain does not cover

- **DNS-over-HTTPS to a provider the client picks itself.** It looks like ordinary web traffic. The canary domains handle well-behaved clients only.
- **Traffic that starts on the router itself.** The redirect rules only see queries arriving from a network, so a local process with its own resolver is not caught. This was a real gap: Docker used to hand public resolvers to every container. They now use the router's resolver ([details](../docker/README.md#-known-gaps--backlog)).
- **The DoH proxies' own first lookup.** To find their provider's address they ask that provider's plain DNS once in a while. Only the provider's name is visible, never what a client looked up.

---

## 🧱 Firewall

```mermaid
flowchart TD
    WAN[🌍 wan<br/>input: DROP · forward: REJECT<br/>fullcone NAT · masq · mtu_fix]
    LAN[🏠 lan<br/>ACCEPT within zone]
    DOCKER["📦 docker<br/>bridge networks only<br/>(currently unused)"]
    IOT["📡 iot<br/>input: REJECT · forward: REJECT<br/>named rules only"]
    TS["🔐 tailscale<br/>input: REJECT + allowlist<br/>masq · mtu_fix"]

    LAN -->|forwarding| WAN
    TS -->|forwarding| WAN
    TS -->|forwarding| LAN
    IOT -->|listed devices only<br/>TCP 443| WAN

    style WAN fill:#c0392b,color:#fff
    style LAN fill:#1D3660,color:#fff
    style DOCKER fill:#2496ED,color:#fff
    style TS fill:#000000,color:#fff
    style IOT fill:#8e44ad,color:#fff
```

- **Deny by default**: global policy is `input REJECT` / `forward REJECT`, with `synflood_protect` and `drop_invalid` enabled. The WAN zone specifically overrides input to **`DROP`** rather than `REJECT` — the router stays silent to unsolicited probes instead of advertising its presence with an ICMP rejection.
- **`fullcone4` / `fullcone6` NAT** on WAN instead of the default symmetric NAT. Symmetric NAT breaks peer-to-peer NAT traversal and forces traffic through relay servers. **Result:** VoIP calls, game consoles, and WebRTC connections establish directly rather than being relayed, which removes both the added latency and the dependency on a third party's relay infrastructure.
- **An `iot` zone** on its own VLAN, with input and forwarding rejected and only a handful of named router services allowed. Internet access is blocked by default; devices that depend on a vendor cloud are listed one by one and get HTTPS only. Design and reasoning: [`iot-segmentation.md`](iot-segmentation.md).
- **A `docker` zone exists, but it does not contain anything today.** It covers Docker's bridge interface, while every container here uses host networking and therefore shares the router's own network stack. The `blocked_interfaces` option in the OpenWrt Docker package has no effect either: this setup points to its own `daemon.json`, and in that case the package skips its firewall rules. An earlier version of this page described the zone as containment for a compromised container. It is not; that protection would require bridge networking.
- **A dedicated `tailscale` zone** bound directly to the `tailscale0` device, with its own masquerade and `mtu_fix`, plus explicit forwarding rules to both `lan` and `wan`. This is what lets remote tailnet devices reach local LAN services *and* route their general internet traffic out through this router (exit-node behaviour) — the `mtu_fix` matters because WireGuard's encapsulation overhead otherwise causes the same PMTU black-holing described in the WAN section. Access to the **router itself** is rejected by default, with a short allowlist of services.
- **Inbound allowances are kept to the functional minimum**: DHCP renewal, ping, IGMP, and a rate-limited set of ICMPv6 types. The stock IPSec passthrough rules are disabled. The ICMPv6 rules are not optional decoration — IPv6 depends on ICMPv6 for neighbour discovery and PMTU discovery, so blanket-blocking ICMP (a common instinct) breaks IPv6 entirely. **Result:** a minimal attack surface that still leaves the protocols the network actually needs functioning correctly.
- **LuCI shows a "Legacy rules detected" warning, and it is expected.** Docker writes its rules with the `iptables` command, which on this system is the nftables-backed version, and Tailscale uses iptables-style table names. A packet still has to pass every table, so an accept in one of them does not override a drop in the main firewall.

---

## 🚦 QoS — SQM with CAKE

- **`cake` qdisc** via the `piece_of_cake.qos` script on the WAN device, shaped just below the true line rate in both directions.
- The point is **bufferbloat elimination**, not raw throughput. Without shaping, the ISP's oversized buffers fill during any sustained upload and latency spikes into the hundreds of milliseconds. Shaping slightly below line rate moves the queue into the router, where CAKE can manage it fairly. **Result:** a large upload no longer makes video calls stutter or games unplayable for everyone else — the household stops experiencing "someone is using the internet" as a degradation. This is the single change with the most noticeable day-to-day impact of anything in this repository.
- **`overhead '44'` with `linklayer 'ethernet'`** — accounts for PPPoE plus VLAN tagging encapsulation, so the shaper's accounting matches what actually goes on the wire. Getting this wrong means the shaper is quietly mis-calibrated.
- **Fairness is per device, not per connection.** `dual-dsthost` (download) and `dual-srchost` (upload), together with `nat`, make CAKE share the line between LAN devices. A download client with hundreds of connections gets one device's share.
- **`ack-filter` on upload.** The line is strongly asymmetric, and a fast download produces a steady stream of small acknowledgements. Dropping the redundant ones leaves upload capacity for real data.
- **Flow offloading stays off.** It would lower CPU load by letting packets skip most of the network stack, and CAKE with it.
- **The download limit was chosen by measurement.** On a 1000 Mbit/s line:

  | Shaper | Throughput | Latency under load (idle ≈ 10 ms) |
  |---|---|---|
  | 945 Mbit/s | 889 Mbit/s | up to 10.7 ms |
  | 960–1030 Mbit/s | 915–982 Mbit/s | spikes to about 17 ms |

  Somewhere above 945 the queue moves back into the ISP's equipment, where CAKE cannot manage it. 945 is the highest tested value without that effect. The upload limit is deliberately conservative and has not been swept yet.

---

## ⚙️ System & Performance Tuning

This is an 8-core RK3588S pushing multi-gigabit interfaces, so several defaults needed adjusting:

- **Packets run on the big cores, everything else on the small ones.** By default, interrupt handling for a port lands on a single core, and OpenWrt's own `packet_steering` can only choose "one core" or "all cores", including the ones the containers use. Two small scripts replace it, and the built-in service is switched off so that it cannot overwrite them. **Result:** at about 900 Mbit/s through PPPoE, NAT and CAKE, the busiest network core spends roughly 17% of its time on packets. Details: [`cpu-affinity.md`](cpu-affinity.md).
- **`performance` governor on the big cores only**, set at boot in `/etc/rc.local`. Those cores carry the network traffic, and ramping up from a low clock adds latency to bursts. The small cores stay on `schedutil`, because background services do not benefit from running at full clock all day.
- **`https-dns-proxy` restarted 15 seconds after boot**, from `rc.local`. This works around a genuine startup race: the DoH proxies start before the PPPoE session finishes negotiating, fail to resolve their own bootstrap endpoints, and stay in a broken state. **Result:** DNS works reliably after a cold boot or power cut without anyone needing to log in and restart a service — which is what makes the setup something the household can depend on rather than something only I can operate.
- **OpenSSL's `devcrypto` engine is enabled but does nothing useful here.** It was meant to move encryption to the SoC's crypto engine. Measured: AES-GCM runs at about 1.27 GB/s with and without it, because the CPU cores have their own AES instructions. The DoH proxy does not use OpenSSL at all (it links mbedTLS), and Tailscale brings its own crypto. Harmless, and a candidate for removal.
- **LED triggers** bound to link state on each physical port, so the front-panel LEDs actually indicate WAN/LAN activity at a glance.
- **`ddns` explicitly disabled** via a `uci-defaults` script, so it stays off across firmware upgrades rather than being silently re-enabled by a package default.
- **Logs in `/tmp` have to be bounded.** `/tmp` is a RAM-backed tmpfs here — a runaway log file doesn't fill a disk, it consumes system memory until unrelated services start failing in confusing ways. A cron job removes one service's debug logs once they pass 500 KB. It matches that service only, so anything else that logs to `/tmp` needs its own limit.

---

## 📦 Docker Host

- **`data_root` relocated to `/opt/docker`**, which is a **dedicated ext4 partition on the eMMC** mounted via fstab with `noatime`.
- This matters a lot on OpenWrt: by default the writable filesystem is an overlay on the small firmware partition. Running Docker there fills it almost immediately, and a full overlay causes strange failures across unrelated services — including the routing and DNS this box exists to provide. **Result:** container storage is fully isolated from the firmware overlay and survives firmware upgrades, so container growth can never take the network down with it.
- `noatime` avoids a metadata write on every file read — meaningful for both flash wear and throughput on eMMC.
- **`/etc/docker/daemon.json` is the only Docker configuration that counts.** The OpenWrt package can build one from its own settings, but when an alternative file is set it uses that file as is and ignores the rest, including the options shown in LuCI. Changes to DNS, address ranges or log limits have to go into the file.
- What runs on this host is described in [`docker/`](../docker).

---

## 📊 Monitoring & Observability

- **`nlbwmon`** — per-host bandwidth accounting, with monthly accounting periods and 10 retained generations. Answers "which device is consuming the connection" historically, not just live.
- **`collectd` + `luci_statistics` with RRDtool** — graphing, with only the plugins that matter enabled (CPU, load, memory, temperature, interface throughput) rather than the full default plugin set. Each enabled plugin costs RAM and periodic writes, so on an embedded device this is a deliberate trim rather than leaving everything on. The graphs are kept in RAM to spare the eMMC, so **history is lost on every reboot**.
- **System log: 1 MB, in RAM, with cron logging off.** It used to be 128 KB, and one cron job writing a line every minute limited it to about seven hours of history. When a failure had to be traced, the evidence was already gone.

---

## 🔐 Remote Access

- **Tailscale** provides remote access, running with `fw_mode 'nftables'` to match the firewall backend rather than falling back to iptables compatibility shims. It has its own firewall zone and advertises routes to the LAN.
- **LuCI over HTTPS**, using a self-signed certificate generated with a SAN-compliant configuration (browsers reject certificates that only carry a Common Name, so the certificate had to be generated manually with OpenSSL rather than with the stock helper).
- **`rfc1918_filter`** on the web server rejects requests that arrive from a public source address but target a private one — a DNS-rebinding defence for the admin interface specifically. The resolver's own `rebind_protection` now covers the rest of the LAN.

---

## 🧰 Installed But Intentionally Idle

Several packages are installed and configured but deliberately left disabled, either because they were evaluated and rejected or because they're kept ready for a specific occasion:

| Package | Status | Reason |
|---|---|---|
| AdGuard Home | Removed | Evaluated as an alternative to the SmartDNS + Adblock combination; the current chain gives finer control over the DoH layer |
| `nft-qos` | Removed | Redundant alongside CAKE's fair queueing |
| miniupnpd | Disabled | UPnP/NAT-PMP lets any LAN device open inbound ports on its own; kept configured with `secure_mode` and a default-deny rule in case it's ever needed |
| minidlna / aria2 | Disabled | Superseded by containerised equivalents on the Docker host |
| hd-idle | **In use** | Spins the external media disk down after 10 idle minutes (see [`docker/media-stack.md`](../docker/media-stack.md)) |
| DDNS | Disabled | Explicitly disabled at boot; no dynamic DNS requirement at present |

---

## 🛠️ Stack

`OpenWrt/FriendlyWRT` · `nftables / firewall4` · `dnsmasq` · `SmartDNS` · `HTTPS DNS Proxy (DoH)` · `Adblock (Hagezi)` · `SQM / CAKE` · `Tailscale` · `Docker` · `collectd + RRDtool` · `nlbwmon` · `PPPoE`
