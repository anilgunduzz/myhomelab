# 🧰 Router Maintenance: Updates, Backup, Checks

What to do before and after touching the router, and the incident that made this page necessary.

## 🚨 The incident: "enabled" with nothing blocked

After a routine package update, network-wide ad blocking stopped. The web UI still showed Adblock as **enabled**, there was no visible error, and the internet worked. The blocklist was simply empty.

**The chain of events**

1. OpenWrt's base commands come from BusyBox, one small binary with simplified versions of `sort`, `find`, `ip` and many more. The full versions are installed next to it, and symlinks decide which one runs.
2. The update replaced the `busybox` package, which pointed about 60 of those symlinks back at BusyBox.
3. Adblock sorts its list with `sort --parallel`. BusyBox's `sort` does not know that option and exits with an error.
4. The result was an empty list, loaded without complaint.

```mermaid
flowchart LR
    A["busybox updated"] --> B["symlinks reset"]
    B --> C["sort --parallel<br/>fails"]
    C --> D["empty blocklist"]
    D --> E["status: enabled<br/>blocked domains: 0"]

    style E fill:#c0392b,color:#fff
```

**The fix.** OpenWrt records the intended target of every symlink in `/lib/apk/packages/*.alternatives`. [`scripts/fix-links.sh`](scripts/fix-links.sh) re-applies those records with OpenWrt's own `update_alternatives` function:

```sh
sh /root/fix-links.sh
/etc/init.d/adblock restart
```

About 294,000 domains were blocked again afterwards. A second package update did **not** repair the links, and neither would restarting Adblock alone.

**What it taught**

- A service's status says it started, not that it works. The number to check is **Blocked Domains**, not "enabled".
- The log could not help. A cron job wrote a line every minute, so the 128 KB buffer held only about seven hours and the failure had already scrolled out. The buffer is now 1 MB and cron no longer logs each run. It lives in RAM, so there is no flash wear.

## 📦 Updating packages

1. Download a backup first (*System → Backup / Flash Firmware → Generate archive*).
2. Refresh the package list before trusting "no updates". With no list loaded, the query comes back empty, which looks exactly like "up to date".
3. **Never install the `kernel` package.** The repository offers one built for stock OpenWrt, while this board runs the vendor's kernel.
4. Update in small groups rather than everything at once, so a problem points at its cause.
5. Run the checks below.

## 🔍 Checks

### After a package update

```sh
/etc/init.d/adblock status | grep blocked_domains   # hundreds of thousands, not 0
readlink /usr/bin/sort                              # ends in sort-coreutils, not busybox
nslookup doubleclick.net 127.0.0.1                  # NXDOMAIN
nslookup example.com 127.0.0.1                      # an address
```

If the first two fail, run `fix-links.sh` and restart Adblock.

### After a firmware upgrade

Everything above, plus:

- *System → Startup*: `packet_steering` is still **Disabled** (see [CPU affinity](cpu-affinity.md)).
- The scripts exist: `ls -l /usr/bin/set-net-affinity.sh /usr/bin/pin-daemons.sh /usr/bin/media-guard.sh /root/fix-links.sh`
- `/opt/docker` is mounted and the containers are running.
- CAKE is attached to the WAN interface: `tc qdisc show dev pppoe-wan`

### After restarting Docker by hand

Restarting the Docker service from LuCI or its init script can leave some containers stopped, even with `restart: unless-stopped`:

1. All containers are told to stop. Home Assistant needs about 16 seconds for a clean shutdown.
2. OpenWrt starts the new Docker daemon before the slow ones have finished.
3. The new daemon finds them still running and stops them itself. That counts as a deliberate stop, so the restart policy does not bring them back.

Start them again, together with the two media containers, which never start on their own:

```sh
docker start homeassistant wud
/usr/bin/media-guard.sh
docker ps --format '{{.Names}}: {{.Status}}'   # expect all eight
```

A reboot of the whole router is different, because no old containers are left over: after the last one, all eight came back on their own.

### After a power cut

The router has no battery behind its clock. After a power loss it starts from the timestamp of the most recently changed file in `/etc`, so it runs hours behind until NTP answers. Two effects to know about:

- **Container start times and early log lines are wrong**, so a container can look as if it has been running longer than the router. That is the clock, not a missed restart.
- A clock that is far off makes TLS certificates look invalid, which would stop DNS-over-HTTPS. A few hours' difference normally does not.

## 💾 Backup

`sysupgrade` and the LuCI backup keep `/etc/config` and a list of base files. Scripts added by hand are lost unless they are listed in `/etc/sysupgrade.conf` (*Backup / Flash Firmware → Configuration*).

| Kept | How |
|---|---|
| Network, firewall, DNS, SQM and VPN settings | Automatic (`/etc/config`) |
| `rc.local`, crontab | Automatic |
| `set-net-affinity.sh`, `pin-daemons.sh`, `media-guard.sh`, `90-media`, `fix-links.sh`, `ha-backup-copy.sh` | Listed by hand |
| `/etc/docker/daemon.json` | Listed by hand. Without it, an upgrade would bring back the public DNS servers |

**Why the list matters:** `rc.local` and the crontab survive an upgrade on their own. Without the scripts they would keep calling files that no longer exist, and the tuning would disappear quietly.

**Not covered by this backup:**

- **Container data** in `/opt/docker`. Home Assistant has [its own backup](../docker/README.md#-home-assistant-backup); the other containers have none, but their settings are quick to rebuild.
- **Disabled services.** A firmware upgrade can re-enable them.

> 🔒 The archive contains the ISP login, VPN state and password hashes. Store it like a password, and never in a repository.

## ⏱️ What runs when

| When | What |
|---|---|
| Boot | CPU governors, 15-second wait, DoH proxy restart, both affinity scripts, media guard |
| Every 5 minutes | Both affinity scripts |
| Daily, 06:00 | Copy of new Home Assistant backups to the external disk |
| On disk connect or disconnect | Media guard ([`docker/media-stack.md`](../docker/media-stack.md)) |
| By hand, after a `busybox` update | `fix-links.sh` |
