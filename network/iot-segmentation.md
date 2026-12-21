# 📡 IoT Segmentation

Smart-home devices live on their own VLAN with their own firewall zone. They can reach the internet and the few router services they need, and nothing on the main LAN.

> No addresses, VLAN IDs or device names are listed here.

## 💡 Why

- **IoT devices are the least trustworthy things on the network.** Firmware is closed, updates stop early, and most of them talk to a vendor cloud. If one is compromised, it should not be able to reach a PC or the file share.
- **They still have to work.** A setup that breaks the washing machine's app gets switched off within a week, so the rules start from what devices need, not from the strictest possible policy.

## 🗺️ Design

```mermaid
flowchart LR
    IOT["📡 iot zone<br/>input: REJECT · forward: REJECT"]
    SVC["🌐 Router services<br/>DHCP · DNS · NTP<br/>mDNS · Matter"]
    WAN["🌍 wan"]
    LAN["🏠 lan"]
    HA["🏡 Home Assistant<br/>(runs on the router)"]

    IOT -->|named rules only| SVC
    IOT -->|IPv4| WAN
    IOT -.->|no path| LAN
    LAN -.->|no path| IOT
    HA -->|router's own traffic| IOT

    style IOT fill:#8e44ad,color:#fff
    style WAN fill:#c0392b,color:#fff
    style LAN fill:#1D3660,color:#fff
    style HA fill:#41BDF5,color:#fff
```

| Decision | Reason |
|---|---|
| **Tagged VLAN on an existing LAN port** | One cable carries the main LAN untagged and the IoT network tagged, each into its own bridge. No extra port or cable |
| **Input `REJECT`, then allow by name** | The router also hosts the web UI, SSH, file sharing and containers. Rejecting by default hides all of that from IoT devices |
| **No forwarding between `lan` and `iot`, in either direction** | Not needed: Home Assistant runs on the router, so it already has a leg in both networks |
| **IPv4 internet only** | The ISP delegates a single /64 IPv6 prefix, which the main LAN uses. IoT gets a local-only IPv6 prefix, enough for Matter, with no public address |

## 🧱 What is allowed

| Rule | Why |
|---|---|
| DHCP | Address assignment |
| DNS | Name resolution, through the filtered chain |
| NTP | The router serves time, so devices don't need an outside time server. Its address is handed out by DHCP |
| mDNS | Discovery by Home Assistant and ESPHome |
| ICMPv6 | Neighbour discovery; IPv6 does not work without it |
| Matter | Matter devices send reports on their own schedule, sometimes after the firewall has forgotten the original UDP flow. Without a rule those reports are dropped |
| Home Assistant web UI | **Disabled.** Switched on only while pairing a device that needs it |

## 🔗 DNS: closing the hard-coded resolver gap

Many devices ignore the DNS server they are given and ask a public resolver directly, which skips the blocklist. On the main LAN the DoH proxy package already redirects such queries, but only for `lan`, and its web UI has no field to add another network.

So IoT has its own redirect, a port-forward rule used in reverse: source zone `iot`, port 53, TCP and UDP, IPv4 and IPv6, no destination zone and no internal address. With no destination set, the firewall answers the query on the router.

```
device ── "ask 8.8.8.8" ──► router intercepts ──► answers from the local chain
```

This opens nothing towards the internet, because it only matches traffic arriving from `iot`.

## ⚠️ Limits

- **DNS-over-HTTPS is not caught.** It looks like ordinary web traffic on port 443. Plain DNS covers most simple devices, not all.
- **Internet access is unrestricted.** Isolation protects the LAN from the devices; it does not stop a device from contacting its vendor.
- **The blocklist now applies to IoT.** An aggressive list can break a vendor app. The fix is an allowlist entry for that domain, not removing the redirect.
- **Not yet observed in use.** The redirect is active, but at the time of writing no IoT device had sent it a query (counter at 0).

## 🔍 Check

```sh
# the redirect exists, and the counters grow as devices make queries
nft list ruleset | grep Intercept-DNS-IoT
```

In LuCI: *Status → Firewall*, chain `dstnat_iot`.
