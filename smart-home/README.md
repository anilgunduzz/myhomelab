# 🏡 Smart Home

> ✅ **The roller blinds work.** Five shutters and one guillotine glass balcony are controlled from Home Assistant through a small ESP32-C6 + CC1101 bridge. The rest of the [longer-term plan](#-longer-term-vision) is still ahead.

## 🎯 Goal

Control Mosel-brand RF motors from Home Assistant instead of six separate remotes, locally and without a vendor hub or cloud.

## 🔩 Hardware

| Component | Role |
|---|---|
| Seeed XIAO ESP32-C6 | Runs ESPHome, connects to Home Assistant over Wi-Fi |
| CC1101 (433 MHz) with external antenna | Sends and receives the RF commands |
| Mosel motors: 5 shutters, 1 guillotine glass balcony | The devices being controlled |

**Used along the way and retired:** a Sonoff RF Bridge R2 (Tasmota, custom RF firmware) and an ESP8266 NodeMCU, which was the prototype for the current bridge.

## 🗺️ How It Fits Together

```mermaid
flowchart LR
    HA[🏡 Home Assistant] <-->|ESPHome API<br/>Wi-Fi| X[🔧 XIAO ESP32-C6<br/>ESPHome]
    X <-->|SPI + GDO0 / GDO2| C[📡 CC1101]
    C -->|433.92 MHz OOK| M[🪟 5 shutters<br/>1 glass balcony]
    R[🎛️ Original remotes] -->|433.92 MHz OOK| M
    R -.->|learning a remote| C
```

The original remotes keep working. ESPHome configuration: [`esphome/mosel-bridge.example.yaml`](./esphome/mosel-bridge.example.yaml).

## 🔍 From "Captured" to "Working"

Capturing the signals was easy. Sending them back did nothing, or worked only sometimes. These were the steps that solved it.

### 1. The protocol: Dooya, fixed code

The pulse timings match the **Dooya** protocol, which ESPHome supports natively. There is no rolling code. Each frame is 40 bits:

| Field | Bits | Meaning |
|---|---|---|
| ID | 24 | The remote |
| Channel | 8 | Channel selected on the remote |
| Button | 4 | 1 = up, 3 = down, 5 = stop |
| Check | 4 | Changes between the two frame groups, see step 3 |

### 2. Why the replayed codes did nothing

A Dooya frame starts with a header pulse of about 4.85 ms. The receiver was set to `idle: 4ms`, so it treated that pulse as the end of a signal and cut it off. Every captured code was missing its beginning, and the motor had no reason to react.

**Fix:** `idle: 6ms`, which is longer than the header (4.85 ms) and shorter than the gap between frames (about 7.8 ms). Sending with `transmit_dooya` instead of replaying raw pulses then produces a complete frame every time.

### 3. Copying what the remote really does

Listening with the corrected receiver showed that up and down are two groups of frames:

| Button | Sent by the remote |
|---|---|
| Up | 6 × button 1 / check 1, then 6 × button 1 / check 14 |
| Down | 6 × button 3 / check 3, then 6 × button 3 / check 12 |
| Stop | 6 × button 5 / check 5 |

The bridge sends the same sequence.

### 4. Measuring instead of guessing

The same test was run on both transmitters: eight alternating down/up commands, 5.5 seconds apart. If no command is lost, the blind moves eight times.

| Transmitter | Movements out of 8 |
|---|---|
| Sonoff RF Bridge, first frame group only | 4 |
| Sonoff RF Bridge, both frame groups | 2 |
| **CC1101 + ESP8266** | **8** |

The CC1101 result was checked on a video recording. The Sonoff's RF chip acknowledged every command, so the losses came after that point. The exact cause was not investigated further, because the CC1101 solved the problem.

### 5. Moving to the XIAO ESP32-C6

Smaller, USB-C, and a newer chip. Two settings mattered:

| Problem | Cause | Fix | Result |
|---|---|---|---|
| Wi-Fi at −91 dBm, connection dropping | The board's antenna switch is off until GPIO3 is driven low | Drive GPIO3 low at boot, then place the board closer to the access point | −63 dBm |
| Commands delayed by up to 200 ms | Wi-Fi power saving | `power_save_mode: none` | Median ping 114 ms → 2 ms |

One wiring rule applies to every CC1101 project: **the chip accepts transmit data only on GDO0**. GDO2 can only be used for receiving.

### 6. Moving it to the IoT network and locking it down

| Step | Why | What to know |
|---|---|---|
| Join the IoT Wi-Fi | The bridge has no reason to reach the main LAN | For the first upload, the main Wi-Fi stayed in the config as a lower-priority fallback, so a mistyped password could not strand the board. It was removed once the new network worked |
| Fixed DHCP address | Home Assistant did not find the bridge on its own on the other subnet, so it needs an address that does not change | The integration's **Reconfigure** option changes the address and keeps all entities |
| API encryption key | Only a client with the key can move the blinds | Verified: a connection without the key is refused |
| OTA password | Uploading new firmware needs more than network access | Both values live in ESPHome's `secrets.yaml`, not in this repo |

## ⚠️ Safety Choices

The motors have no obstacle detection, and one of them moves a heavy glass panel.

- **Manual control only.** No schedules, no automations, no "close all". Someone presses a button while looking at the blind.
- **Stop has priority.** It does not wait behind queued movements, and it cancels any movement that has not been sent yet.
- **One-way radio.** The motors do not report back, so Home Assistant shows the last command, not a measured position.

## 🌐 The Platform Underneath

- **The bridge lives on the isolated IoT network**, where it cannot reach the main LAN or the internet. Home Assistant runs on the router and connects to it directly. Design: [`network/iot-segmentation.md`](../network/iot-segmentation.md).
- **A Matter controller** runs next to Home Assistant, so Matter devices can be added and controlled locally. Details: [`docker/README.md`](../docker/README.md#-matter-server).

## 📋 Possible Next Steps

1. **Position by travel time.** Measuring how long each blind takes to open and close would allow "half open" from the dashboard.
2. **Reuse the pipeline.** Listen, decode, reproduce, count the misses: the same steps apply to any other fixed-code 433 MHz device.

## 🎓 Why Do This At All

The blinds could be replaced with off-the-shelf smart motors. Building an RF bridge instead is deliberate: it keeps the existing hardware in service, avoids adding another cloud-dependent device to the network, and means everything runs locally on infrastructure I control — consistent with the rest of this homelab, where the DNS chain and firewall exist precisely to keep devices from depending on outside services. It's also a genuinely useful exercise in working from a signal up: capture, decode, understand the protocol, then reproduce it.

## 🔭 Longer-Term Vision

The blinds are the first piece of a broader plan for the space. The intended scope:

| Area | Goal |
|---|---|
| 💡 Light switches & outlets | Retrofit smart switches/outlets so lighting and plugged devices are controllable and automatable, not just the blinds |
| 🚶 Presence sensors | Occupancy-based automation — lighting reacting to whether a room is actually in use, rather than on a fixed schedule alone |
| 💧 Water leak sensors | Early detection near appliances/plumbing most likely to fail, with an alert path independent of whether anyone is home |
| 🚪 Door/window sensors | Contact sensors feeding both security automations (e.g. don't run the AC with a window open) and basic intrusion awareness |
| 📷 Privacy-conscious cameras | Camera coverage limited to points of interest (entryways, common areas), deliberately excluding private spaces — placement and field of view chosen for security value without turning the home into a surveillance environment |

None of this is built yet. It is listed here to be transparent about direction.

## 🛠️ Stack

`ESPHome` `CC1101` `ESP32-C6` `Dooya RF protocol` `Home Assistant` `Matter`
