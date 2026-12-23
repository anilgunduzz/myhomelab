# 📡 IoT Segmentation

Smart-home devices live on their own VLAN with their own firewall zone. They can reach the few router services they need, and nothing on the main LAN. Internet access is off by default: only the devices that depend on a vendor cloud get it, and only over HTTPS.

> No addresses, VLAN IDs or device names are listed here.

## 💡 Why

- **IoT devices are the least trustworthy things on the network.** Firmware is closed, updates stop early, and most of them talk to a vendor cloud. If one is compromised, it should not be able to reach a PC or the file share.
- **They still have to work.** A setup that breaks the washing machine's app gets switched off within a week, so the rules start from what devices need, not from the strictest possible policy.
- **Most of them don't need the whole internet.** Some need one vendor's cloud, others need nothing outside the house. A device that cannot get out cannot send data home or take part in a botnet.

## 🗺️ Design

```mermaid
flowchart LR
    IOT["📡 iot zone<br/>input: REJECT · forward: REJECT"]
    SVC["🌐 Router services<br/>DHCP · DNS · NTP<br/>mDNS · Matter"]
    WAN["🌍 wan"]
    LAN["🏠 lan"]
    HA["🏡 Home Assistant<br/>(runs on the router)"]

    IOT -->|named rules only| SVC
    IOT -->|listed devices only<br/>IPv4 · TCP 443| WAN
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
| **No internet unless the device is listed** | A new or forgotten device starts with no way out, instead of full access until someone notices. Details [below](#-internet-access-an-allowlist-per-device) |
| **IPv4 only, for listed devices too** | The ISP delegates a single /64 IPv6 prefix, which the main LAN uses. IoT gets a local-only IPv6 prefix, enough for Matter, with no public address |

## 🧱 What is allowed

| Rule | Why |
|---|---|
| DHCP | Address assignment |
| DNS | Name resolution, through the filtered chain |
| NTP | The router serves time, so devices don't need an outside time server. Its address is handed out by DHCP, and requests to other servers are redirected to it |
| mDNS | Discovery by Home Assistant and ESPHome |
| ICMPv6 | Neighbour discovery; IPv6 does not work without it |
| Matter | Matter devices send reports on their own schedule, sometimes after the firewall has forgotten the original UDP flow. Without a rule those reports are dropped |
| Home Assistant web UI | **Disabled.** Switched on only while pairing a device that needs it |

## 🌍 Internet access: an allowlist per device

At first, one rule gave the whole zone IPv4 internet access. In December 2026 it was replaced by an allowlist.

**1. Look before blocking.** The router's connection table and a short packet capture showed what each device really used. Every cloud-connected device (smart plugs and switches, a lamp, the washing machine) held one long-lived connection on TCP 443. The washing machine also asked public time servers for the time, ignoring the one offered by DHCP. The ESPHome bridge needs no cloud: it only talks to Home Assistant.

**2. Decide who gets out.** Devices whose app needs the vendor cloud stay online. Everything else is blocked. HomeKit needs no exception, because accessories are controlled locally and remote access goes through a home hub.

**3. Change three rules:**

| Rule | State | Effect |
|---|---|---|
| `Allow-IoT-Internet` | Disabled, not deleted | The old "everything out" rule, kept as a switch for pairing and troubleshooting |
| `Allow-IoT-Cloud-Devices` | Enabled | `iot` → `wan`, IPv4, TCP 443, only from the listed MAC addresses |
| `Intercept-NTP-IoT` | Enabled | Sends every time request (UDP 123) to the router, the same way as DNS below |

```
# /etc/config/firewall, with placeholder addresses
config rule
	option name 'Allow-IoT-Cloud-Devices'
	option src 'iot'
	option dest 'wan'
	option family 'ipv4'
	option proto 'tcp'
	option dest_port '443'
	list src_mac 'AA:BB:CC:00:00:01'
	list src_mac 'AA:BB:CC:00:00:02'
	option target 'ACCEPT'

config redirect
	option name 'Intercept-NTP-IoT'
	option target 'DNAT'
	option family 'ipv4'
	option src 'iot'
	option proto 'udp'
	option src_dport '123'
	option dest_port '123'
```

**Why by device and not by domain.** dnsmasq can fill a firewall set from DNS answers, which would limit each device to its vendor's servers. It was considered and dropped: some devices were connected to addresses that none of the vendor hostnames I tried resolved to. A domain list could therefore cut them off at random, and that kind of fault is hard to trace.

**4. Test both directions.** A temporary client in a network namespace, attached to the IoT bridge and removed afterwards:

| Test | Result |
|---|---|
| Unlisted client → internet | Blocked |
| Unlisted client → DNS and time | Works |
| Client allowed by an equivalent temporary rule → port 443 | Works |
| The same client → port 80 | Blocked |

**Day to day:**

- **New device that needs a cloud:** add its MAC address to `Allow-IoT-Cloud-Devices`.
- **Pairing a device or a stuck firmware update:** enable `Allow-IoT-Internet` for a few minutes in LuCI, then disable it.
- **Disabling a rule does not end open connections.** They last until they close. Restart the device to cut it off at once.

## 🔗 DNS: closing the hard-coded resolver gap

Many devices ignore the DNS server they are given and ask a public resolver directly, which skips the blocklist. On the main LAN the DoH proxy package already redirects such queries, but only for `lan`, and its web UI has no field to add another network.

So IoT has its own redirect, a port-forward rule used in reverse: source zone `iot`, port 53, TCP and UDP, IPv4 and IPv6, no destination zone and no internal address. With no destination set, the firewall answers the query on the router.

```
device ── "ask 8.8.8.8" ──► router intercepts ──► answers from the local chain
```

This opens nothing towards the internet, because it only matches traffic arriving from `iot`.

## ⚠️ Limits

- **DNS-over-HTTPS is not caught.** It looks like ordinary web traffic on port 443. Plain DNS covers most simple devices, not all.
- **A listed device can reach any address on port 443**, not only its vendor. The list decides who gets out, not where to.
- **MAC addresses can be faked.** The list keeps ordinary devices in check; it would not stop an attacker who is already on the IoT network and copies a listed address.
- **Only port 443 is open.** A vendor that uses another port, for example for firmware updates, will fail until it is allowed.
- **The blocklist now applies to IoT.** An aggressive list can break a vendor app. The fix is an allowlist entry for that domain, not removing the redirect.

## 🔍 Check

```sh
# the redirects exist, and the counters grow as devices make requests
nft list ruleset | grep -E 'Intercept-(DNS|NTP)-IoT'

# who may go out; the counter grows when a listed device opens a new connection
nft list chain inet fw4 forward_iot
```

In LuCI: *Status → Firewall*, chains `dstnat_iot` and `forward_iot`.
