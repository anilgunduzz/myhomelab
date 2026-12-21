# ⚙️ CPU Affinity: Fast Cores for Packets, Slow Cores for Everything Else

The router also hosts eight containers. This page covers how the two workloads are kept off each other's cores, why the stock OpenWrt setting was not enough, and the conflict between the two that had to be removed.

> Interface names below are the board's defaults. Scripts are in [`scripts/`](scripts), copied from the running router.

## 🧩 The problem

The RK3588S has two kinds of cores:

| Cores | Type | Role here |
|---|---|---|
| 0–3 | Cortex-A55 (small) | Containers, file sharing, web UI, statistics |
| 4–7 | Cortex-A76 (big) | Packet processing and Tailscale |

The network ports have a single receive queue each, so one core takes every interrupt for a port. If that core is a small one, or is busy with a container, it becomes the limit long before the 2.5 GbE port does.

## 🗺️ The layout

```mermaid
flowchart LR
    subgraph BIG["A76 · cores 4–7"]
        C4["4: WAN interrupts"]
        C5["5: LAN 2.5G interrupts"]
        C6["6: LAN 1G interrupts"]
        RPS["4–7: packet processing (RPS)"]
        TS["5–7: Tailscale"]
    end
    subgraph SMALL["A55 · cores 0–3"]
        DK["All containers"]
        BG["Docker daemon, Samba,<br/>web UI, collectd, mDNS"]
    end

    style BIG fill:#1D3660,color:#fff
    style SMALL fill:#2d2d2d,color:#fff
```

| Mechanism | What it does |
|---|---|
| [`set-net-affinity.sh`](scripts/set-net-affinity.sh) | Gives each port's interrupts their own A76 core, then spreads packet processing over all four A76 cores with RPS (mask `f0`) |
| [`pin-daemons.sh`](scripts/pin-daemons.sh) | Pins background daemons to 0–3 and Tailscale to 5–7. Core 4 is left out for Tailscale because it already carries the WAN interrupts |
| Docker `cpuset` `0-3` | Set on every container, so a library scan or a firmware build cannot take a networking core |
| `rc.local` | Applies both scripts at boot. Sets the A76 clusters to the `performance` governor and leaves the A55 cluster on `schedutil` |
| cron, every 5 minutes | Re-applies both scripts, because daemon restarts and driver reloads lose the setting |

**Why pin interrupts and also use RPS?** The interrupt is only the start of the work. RPS moves the rest (PPPoE, NAT, firewall, CAKE) to other cores, chosen per flow, so one connection stays in order while several connections use several cores.

## 📏 Result

With about 900 Mbit/s of download traffic through PPPoE, NAT and CAKE, the core taking the WAN interrupts spent roughly **17%** of its time on packet processing. The CPU is not the limit on this line; the shaper setting is (see [QoS](README.md#-qos--sqm-with-cake)).

## 🥊 The conflict: two owners for one setting

OpenWrt has its own `packet_steering` service, and it writes to the same files as the script. The service runs on **every network or firewall change**; the script ran every five minutes. So after any change in the web UI, the layout was wrong for up to five minutes, with nothing in the log to show it.

What each setting really does on this board, checked with the service's own dry-run mode:

| LuCI option | Value | Effect |
|---|---|---|
| Disabled | `0` | Not "leave it alone": it **writes zero**, which switches RPS off |
| Enabled | `1` | One core per port. In the dry run the 2.5G LAN port landed on a small core |
| Enabled (all CPUs) | `2` | All eight cores, including the ones the containers use |
| The script | – | Cores 4–7 only |

None of the menu options can express "big cores only", so the script has to be the single owner:

1. **Stop** the `packet_steering` service (removes its triggers now).
2. **Disable** it (keeps it from starting at boot). These are two different switches, and doing only the second one leaves it active until the next reboot.
3. Only then set the menu to `Disabled` and flow steering to `none`, so the UI does not contradict reality.

The order matters: setting the menu to `Disabled` while the service is still active makes it zero the layout. This happened here, and the cron run repaired it.

**`steering_flows` was also doing nothing.** It fills the per-queue table for Receive Flow Steering, but the global table (`net.core.rps_sock_flow_entries`) was 0, and both are needed. It would only help services on the router itself, not forwarded traffic.

## 🔍 Check

```sh
# expect f0 on every port
grep . /sys/class/net/eth*/queues/rx-0/rps_cpus

# expect cores 4, 5 and 6
for n in $(awk -F: '/eth[0-9]/{print $1}' /proc/interrupts); do
  echo "irq $n -> core $(cat /proc/irq/$n/smp_affinity_list)"
done

# expect no output
ls /etc/rc.d | grep packet_steering
```

## 🧭 Notes

- A firmware upgrade can bring the `packet_steering` service back. It is on the [after-upgrade checklist](maintenance.md#after-a-firmware-upgrade).
- **A cleaner option exists.** If `/usr/libexec/platform/packet-steering.sh` is present, the service runs it instead of its own logic. Pointing it at the script would apply the layout right after each network event and remove the need for cron. Not done yet: the current setup works and costs almost nothing.
