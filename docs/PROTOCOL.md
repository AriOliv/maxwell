# UGREEN HiTune Max 5c control protocol

What Maxwell knows about the headphones' control channel. Most of it was first documented by
[Gadgetbridge](https://codeberg.org/Freeyourgadget/Gadgetbridge) (UGREEN driver, PR #6854).
Maxwell is an independent Swift implementation; the notes marked **observed** come from
testing on macOS 26 with firmware 2.4.0.

## Transport

- Bluetooth Classic, RFCOMM. SDP service name `JL_SPP` (Jieli chipset; vendor ID `0x05D6`),
  Serial Port UUID `0x1101`, **channel 1**.
- No pairing step, handshake, or encryption beyond normal Bluetooth pairing.

### The macOS Braille gotcha (observed)

When **the Mac** starts the connection (you click the headphones in the Bluetooth menu),
`bluetoothd` also connects its built-in **Braille** profile to every Serial Port service.
That takes RFCOMM channel 1, and any other open fails right away inside the stack
(`OI_RFCOMM_Connect failed (status=911)` in the system log; IOBluetooth returns
`kIOReturnError` or never calls back). `/dev/cu.UGREENHiTuneMax5c` fails the same way.

When **the headphones** start the connection (power on, auto-reconnect), Braille is not
connected and the channel is free.

Workaround used by Maxwell: `closeConnection()`, wait for the link to drop, `openConnection()`,
then open channel 1 immediately — before the Braille service gets to it. Audio pauses for
about three seconds. Maxwell does this automatically once per connection when nothing is
playing, otherwise it shows a **Fix** button.

## Framing

All multi-byte integers are little-endian. CRC is **CRC-16/MODBUS** (poly `0xA001` reflected,
init `0xFFFF`).

| Direction | Layout |
|---|---|
| Request (host → headphones) | `AA BB CC` · cmd · len · data[len] · crc16 over cmd+len+data |
| Response | `DD EE FF` · cmd · status · len · data[len] · crc16 over cmd+status+len+data |
| Report (unsolicited) | `85 86 87` · seq · cmd · data (length depends on cmd: 1→3, 8→0, 9→2, else 1) |

## Commands

| cmd | Name | Request data | Notes |
|---|---|---|---|
| `01` | Firmware version | `00` | Response `xx yy zz` → `x.y.z` |
| `04` | Device state | `00` | See state layout below |
| `05` | On-device EQ preset | preset | 0 Default, 1 Jazz, 2 Electronic, 3 Pop, 4 Classical, 5 Rock, 6 Bass, 7 Treble |
| `06` | Multipoint | 0/1 | |
| `08` | Low-latency game mode | 0/1 | Not with LDAC |
| `09` | Noise control | mode byte | See below |
| `0B` | Hi-Res (LDAC) | 0/1 | Turns game mode and multipoint off |
| `0C` | Voice prompt language | 0 English, 1 Chinese | |
| `0D` | Connected devices | — | **observed**: sent unsolicited after connect; payload looks like `01 01` + the host's Bluetooth name in UTF-8. Not decoded. |
| `0E` | Factory reset | `00` | Maxwell never sends this |
| `11` | Prompt volume | 0–15 | **observed**: `00` is accepted (status `01`) and mutes the voice prompts; the state frame then reports 0 |
| `12` | Spatial audio | 0/1 | |
| `13` | Wear detection | 0/1 | Not in the state frame |

**Observed:** when the noise mode changes, the headphones lower the music for a few seconds and
bring it back. This happens in the firmware: the Mac's A2DP stream keeps going without gaps
(checked in bluetoothd's link reports), and no volume change reaches the Mac. No command to turn
this off is known.

**USB-C:** plugged in, the headphones show up as a USB Audio device (Jieli, VID `0x3654`, PID
`0x4A55`, 48 kHz) plus a HID interface that only sends media keys (Consumer page, input reports, no
output or feature reports). Bluetooth turns off (connection attempts time out), and no control
channel over USB is known.

### Noise control byte

High nibble = ANC strength, low nibble = mode.

| High nibble | Strength | | Low nibble | Mode |
|---|---|---|---|---|
| `A` | Deep | | `0` | Off |
| `B` | Medium | | `1` | Noise cancelling |
| `C` | Light | | `2` | Transparency |
| `D` | Adaptive | | | |

Examples: `A1` deep ANC, `D1` adaptive ANC, `D0` off, `B2` transparency (remembers "medium").

### State response (cmd `04`)

| Byte | Meaning |
|---|---|
| 0–2 | Battery; first value ≤ 100 is the level in % |
| 3 | Noise control byte |
| 4 | On-device EQ preset |
| 5 | Multipoint |
| 6 | Game mode |
| 7 | LDAC |
| 16 | Prompt language |
| 19 | Prompt volume |
| 20 | Spatial audio |

**observed** (FW 2.4.0): `3C FF FF A1 00 00 00 00 08 00 00 07 00 00 00 00 00 00 00 09 00 00`
→ 60 %, deep ANC, default EQ, multipoint off, game off, LDAC off, prompt volume 9.
Bytes 8 and 11 are unknown.

**observed**: `AA BB CC 09 01 D2 …` (transparency) is answered with `DD EE FF 09 01 01 D2 …` and the
next state frame shows `D2`; sending `A1` switches back to deep ANC. Writes are acknowledged
with status `01` and the new value.

### Reports (`85 86 87`)

| cmd | Meaning |
|---|---|
| `01` | Battery (3 bytes) |
| `02` | Noise control byte (button press on the headphones) |
| `04` | Game mode |
| `05` | EQ preset |
| `0A` | Spatial audio |
| `0C` | Multipoint |
| `07` | **observed**, unknown: `85 86 87 05 07 01 02 02 00` after connect |

## Custom EQ

The headphones only offer the eight presets above over this protocol. Maxwell's parametric EQ
runs on the Mac (see the README), on top of whatever preset the headphones use.
