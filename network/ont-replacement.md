# 🔌 Replacing the ISP's ONT: Nokia G-010G-Q → V-SOL V2802RH

The fibre line used to end in an ISP-supplied Nokia ONT with a 1 GbE port. It now ends in a V-SOL V2802RH with a 2.5 GbE port, in bridge mode, with the router still opening the PPPoE session. This page covers why, how, and what went wrong on the way. Done in September 2026.

> ⚠️ **Do this only on your own line, and at your own risk.** ISPs generally don't support it, and other subscribers share the same fibre. If it does not work, **stop and put the original ONT back** instead of plugging the fibre in and out. Repeated failed registrations can make the ISP's equipment shut the shared port down, which takes the neighbours offline too. Keep the original ONT: you may need it for a fault report.

> 🔒 The serial number is masked, and login details are left out. Vendor default logins are on the device label or in its manual.

## 📊 Before and after

| | Before | After |
|---|---|---|
| ONT | Nokia G-010G-Q | V-SOL V2802RH, firmware V1.1.9 |
| Port to the router | 1 GbE | 2.5 GbE |
| Mode | Bridge | Bridge |
| PPPoE | On the router | On the router |
| ISP VLAN tag set by | Router | ONT |
| Practical ceiling | About 945 Mbit/s, the limit of a 1 GbE port | The line itself |

## 💡 Why

On a 1000 Mbit/s plan, a 1 GbE port is the bottleneck: after Ethernet and TCP overhead, about 945 Mbit/s is all it can carry.

**The honest result:** the port is no longer the limit, but everyday speed barely changed. The router deliberately holds the line slightly below its maximum to keep latency low ([QoS](README.md#-qos--sqm-with-cake)), which lands close to the old figure. What it did bring is control over one more device in the chain, and an understanding of how a GPON line registers.

## 🧩 How it works

An ONT does not just convert light to Ethernet. The ISP's side (the OLT) has to accept it, in two steps:

1. **Registration.** The ONT is recognised by its serial number and, on some networks, a PLOAM password. State `O5` means registered.
2. **Provisioning.** The OLT reads the ONT's identity over a management channel (OMCI): vendor, hardware version, software versions. If that matches what it expects, it sends the configuration, including the VLANs that carry the internet service.

**The trap is a "fake O5".** With only the serial number copied, the ONT registers and shows `O5`, but the OLT does not recognise the rest and never sends the VLANs. Everything looks connected and nothing works. The fix is to copy the **whole** identity, not just the serial number.

```mermaid
flowchart LR
    A["Serial number<br/>+ PLOAM"] --> B["O5<br/>registered"]
    B --> C{"OMCI identity<br/>matches?"}
    C -->|yes| D["VLANs sent<br/>✅ internet"]
    C -->|no| E["No VLANs<br/>❌ fake O5"]

    style D fill:#2ecc71,color:#000
    style E fill:#c0392b,color:#fff
```

## 🛒 Choosing a device

| Label | Meaning |
|---|---|
| GPON | What this line uses, up to 2.5 Gbit/s downstream |
| XPON | Works on both GPON and EPON networks |
| XGS-PON | 10 Gbit/s networks. Not a match for a GPON line |

## 1️⃣ Preparation

- **Check the connectors.** The Nokia has SC/**APC** (green), the V-SOL has SC/**UPC** (blue). Never join them directly: the angled face of an APC plug does not meet the flat UPC face, so light reflects back and the ends can be damaged. Use a hybrid SC/APC–SC/UPC patch cable or a suitable adapter.
- **Write down the router's WAN settings**, especially whether the WAN interface uses a VLAN. Here it was tag 35. It is needed in step 6.
- **Create a way to reach the ONT.** It sits on the router's WAN port, so the LAN cannot see it. A second interface on the same port solves that:

| Setting (*Network → Interfaces → Add*) | Value |
|---|---|
| Name / protocol | `ONT_Access`, static address |
| Device | The **physical** WAN port, not the PPPoE or VLAN interface |
| Address | A free one in the ONT's own subnet, no gateway |
| Bring up on boot | Off |
| Use default gateway, delegate IPv6 prefixes | Off |
| Firewall zone | `wan` |

The ONT must not use the same subnet as the LAN, or the router has two routes to one network. The `wan` zone applies masquerading, so the ONT sees requests coming from an address in its own subnet and needs no route back. The interface stays off and is started by hand when needed.

## 2️⃣ Read the original ONT's identity

The Nokia's web page only answers **while the fibre is disconnected**. With the line active, all management ports are closed.

1. Unplug the fibre, power-cycle the Nokia, wait about a minute.
2. Start `ONT_Access` and open the Nokia's web page.
3. Save the values from *More ONT info*:

| Field | Value on this unit |
|---|---|
| Vendor ID | `ALCL` |
| Hardware version | `3FE47211AEAA02` |
| Active software version | `3FE45655COCK10` |
| Standby software version | `3FE45655COCK02` |
| Serial number | `ALCLxxxxxxxx` |

   Take the hardware version from the web page, not the label. The label prints it in two separate parts; the full value has 14 characters.

4. Read the PLOAM password over telnet with menu option **0 (Retrieve PLOAM Password)**. It is shown in hex. Here it decoded to the word `DEFAULT`, the vendor's factory value. Do not choose option 1, which changes it.
5. Plug the fibre back in. The Nokia carries the internet until the new ONT is ready.

## 3️⃣ First setup of the V-SOL (fibre unplugged)

- **Check the firmware version** under *Status → Device Info*:

| Version | What to know |
|---|---|
| 1.1.7 and older | The hardware version field is too short for the Nokia's 14 characters. Needs O3 Labs' custom 1.9.x firmware |
| 1.1.8 | Reports of constant reboots with some OLTs |
| 1.1.9 | Worked here without changes. Some units reportedly lack the *Advanced* menu and telnet; this one had both |

   Only ever change firmware with the fibre unplugged.

- **Give it an address** in the ONT subnet, and turn its DHCP server off. It has no role in bridge mode.
- **Enable telnet** under *Advanced → Others*. That alone is not enough: the device's own access list still blocks it until *Firewall → ACL → Firewall Level* is set to **Low**.
- **Back up first.** Save the output of `cfgmib all` to a file.

## 4️⃣ Copy the identity (fibre still unplugged)

**Web interface, *Setup → GPON Settings*:**

- **OMCI OLT Mode: Customized Mode. Do this first.** In the default mode the device overwrites the software versions with its own, the most common cause of a fake O5.
- **PLOAM password:** the value read from the original ONT.
- LOID fields: left at their defaults.

**Web interface, *Setup → OMCI Information*:**

| Field | Value |
|---|---|
| OMCI Vendor ID | `ALCL` |
| OMCI software version 1 / 2 | Active / standby version from the Nokia |
| OMCC version | `0x80` |
| Traffic Management option | `2` |
| CWMP Product Class | `G-010G-Q` |
| HW version | `3FE47211AEAA02` |

**Telnet.** The serial number is set here, and the other values are written again to be sure:

```
flash set GPON_SN ALCLxxxxxxxx
flash set HW_HWVER 3FE47211AEAA02
flash set PON_VENDOR_ID ALCL
cfgmib set OMCI_SW_VER1 3FE45655COCK10
cfgmib set OMCI_SW_VER2 3FE45655COCK02
cfgmib set OMCI_TM_OPT 2
cfgmib save
restart
```

- **Two different commands.** `GPON_SN` and items starting with `HW_` need `flash set`; most others need `cfgmib set`. If `PON_VENDOR_ID` refuses one, use the other.
- **The web page can break the Traffic Management value.** Saving the OMCI page may write it wrongly, a known bug according to the O3 Labs wiki. After any change there, set `OMCI_TM_OPT` again over telnet.

**Verify every value after the restart**, one by one:

```
cfgmib get GPON_SN
cfgmib get PON_VENDOR_ID
cfgmib get HW_HWVER
cfgmib get OMCI_SW_VER1
cfgmib get OMCI_SW_VER2
cfgmib get OMCI_TM_OPT
cfgmib get GPON_PLOAM_PASSWD
```

This step earned its place: the vendor ID was still `VSOL` after the first attempt. Also check that the hardware version kept all 14 characters.

## 5️⃣ Connect the fibre and check for a real O5

Power the Nokia off and move the fibre over. *Status → PON* should show `O5`, registered and certificated.

- **`Rx Power -inf` with state `O1` is a physical problem**, never a setting. Here the connector was not fully seated. Push until it clicks and check for a leftover dust cap.
- **Received power was −23.9 dBm.** It works, but without much margin. If the line ever drops, cleaning the connectors comes first.

**Then test whether the O5 is real:**

```
omcicli mib get 84
omcicli mib get 171
```

Table 84 holds the VLANs sent by the OLT. **If it is empty, it is a fake O5**: go back to step 4.

Table 171 shows how tags are translated. On this line, frames arriving with tag 35 leave with tag 232. So the router had been sending tag 35 all along, and the Nokia had been turning it into 232 on the fibre side. These numbers depend on the ISP and region.

## 6️⃣ Bridge profile and router

**On the ONT (*Setup → WAN*):** channel mode *Bridge*, VLAN enabled with the **fibre-side** ID (232 here), application mode *INTERNET*, both LAN ports ticked, then *Add*. LAN2 is the 2.5 GbE port.

Two traps:

- **Tick the LAN boxes.** Without them the profile shows "up" but is connected to no port. To fix it later, select the profile, tick the boxes and press **Modify**; *Add* would create a second profile. The boxes look empty again afterwards, but the setting is saved.
- **Don't press *Connect*.** It is for profiles where the ONT opens PPPoE itself.

**On the router:** the VLAN tag must be added in **one** place only. The ONT does it now, so the WAN interface moved from the tagged device to the plain physical port. While both were tagging, PPPoE failed with `CONNECT_FAILED`. Everything else stayed the same, and IPv6 came up without extra settings.

## 🩺 Symptoms and causes

| Symptom | Cause | Fix |
|---|---|---|
| Nokia's web page does not open | Management is closed while the line is active | Unplug the fibre, power-cycle |
| Telnet enabled but no connection | The V-SOL's access list blocks it | Firewall level: Low |
| `Only hardware config item can be set with this command` | Wrong command for that item | Swap `flash set` and `cfgmib set` |
| `Config item name error` | Typo in the item name | Check the spelling |
| Hardware version is cut short | Firmware 1.1.7 or older | Newer or custom firmware |
| `Rx -inf`, state `O1` | Connector not seated, dust cap, or APC/UPC mismatch | Check and clean the connector |
| `O5`, but table 84 is empty | Fake O5 | Customized Mode, all OMCI values, `OMCI_TM_OPT` 2 |
| PPPoE `CONNECT_FAILED` | Tag added twice, or profile bound to no port | Tag in one place, tick the LAN boxes |

## 🧭 Notes

- **The ONT has no address on the internet side.** In bridge mode it only passes frames, and its management page is reachable only through `ONT_Access`, which is normally off. Telnet is not needed after setup and can be switched off again.
- **Raising the firewall level locks you out easily.** Test access right after changing it. If it is lost, only a factory reset helps, and the setup starts over.
- **The V-SOL can also act as a router** and open PPPoE itself. Not used here, because it would put a second firewall and NAT layer in front of the router.
