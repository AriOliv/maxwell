# Maxwell

**A macOS menu bar app for the UGREEN HiTune Max 5c.** UGREEN has no Mac app. Maxwell gives you a
system-wide parametric equalizer plus the headphones' own controls (noise cancelling, LDAC,
battery…) in one window and a menu bar panel.

Unofficial project, not affiliated with UGREEN.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/window-dark.png">
  <img alt="Maxwell: presets, headphone controls and the parametric EQ editor" src="docs/screenshots/window-light.png">
</picture>


## Features

**Sound**
- System-wide parametric EQ: up to 16 bands (peak, low/high shelf, low/high-pass).
- Drag the curve to edit. Double-click adds a band, Shift snaps to 0.5 dB, and a table gives exact values.
- Automatic headroom: Maxwell lowers the level by the largest boost, so the EQ never clips.
- Hold **A/B** to hear the sound without the EQ. The switch is a 30 ms crossfade, so it doesn't click.
- Built-in presets (Clarity, Bass Boost, Vocal, Late Night, Treble Soften) and your own presets.
- Import and export **AutoEQ / Equalizer APO** `ParametricEQ.txt` files.
- Applies only while the Max 5c is the sound output. You can turn it on for every output device.

**Headphones** (over Bluetooth, no phone needed)
- Battery level and firmware version.
- Noise control: off, transparency, or cancelling (adaptive, light, medium, deep).
- Hi-Res audio (LDAC), low-latency game mode, spatial audio, multipoint.
- The headphones' own eight EQ presets.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/menu-dark.png">
    <img alt="Menu bar panel" src="docs/screenshots/menu-light.png" width="340">
  </picture>
</p>

## Requirements

- macOS 14.2 or later (Apple silicon or Intel).
- A UGREEN HiTune Max 5c paired with the Mac.
- To build: the Xcode Command Line Tools (`xcode-select --install`). You don't need the full Xcode.

## Build and run

```sh
git clone https://github.com/AriOliv/maxwell.git
cd maxwell
scripts/build-app.sh          # creates build/Maxwell.app
open build/Maxwell.app
```

Drag `build/Maxwell.app` to `/Applications` to keep it. Maxwell opens a window with every control
(and a Dock icon while it's open) and also lives in the menu bar. On MacBooks with a notch, macOS
hides menu bar icons that don't fit — open the app again from Finder or Spotlight to get the window back. On first use, macOS asks for two permissions:

| Permission | Why |
|---|---|
| **Bluetooth** | To talk to the headphones' control channel. |
| **System Audio Recording** | To pass the sound through the equalizer. Nothing is recorded or sent anywhere. |

The build is signed ad hoc (not notarized). If you download a zip instead of building, right-click
the app and choose **Open** the first time.

Regenerate the README screenshots (offscreen, demo data, no permissions needed):

```sh
build/Maxwell.app/Contents/MacOS/Maxwell --screenshots docs/screenshots
```

Run the self-checks (protocol framing, filter math, rendering, AutoEQ parsing):

```sh
swift run MaxwellSelfTest
```

## How it works

```mermaid
flowchart LR
    Apps[Apps: Music, Safari, Zoom…] -->|audio for the Max 5c| Tap[Core Audio process tap<br/>mutes the original]
    Tap --> EQ[EQProcessor<br/>biquad chain + headroom]
    EQ --> Agg[Private aggregate device]
    Agg --> HP[(HiTune Max 5c)]
    UI[Menu bar UI] -->|RFCOMM channel 1| HP
```

- **EQ without a driver.** Maxwell uses a Core Audio *process tap* (macOS 14.2+). It captures the
  audio headed to the headphones and mutes the original. A private aggregate device plays the
  audio back through the EQ. Nothing is installed in the system, and quitting Maxwell restores
  the normal path.
- **Filters** are RBJ Audio EQ Cookbook biquads, computed in double precision and real-time safe
  (no allocations or locks on the audio thread).
- **Headphone controls** use the UGREEN/Jieli serial protocol over Bluetooth RFCOMM. See
  [docs/PROTOCOL.md](docs/PROTOCOL.md).

### "macOS is holding the controls"

If you connect the headphones from the Mac's Bluetooth menu, macOS's built-in Braille display
support takes their control channel. When nothing is playing, Maxwell fixes this by itself: it
reconnects the headphones (audio pauses about 3 seconds) and takes the channel first. Otherwise,
click **Fix**. Turning the headphones on so they reconnect by themselves avoids the problem.

## Project layout

```
Sources/MaxwellCore      protocol (framing, CRC, parser) + DSP (biquads, presets, AutoEQ)
Sources/Maxwell          the app: Bluetooth link, audio engine, SwiftUI menu bar + editor
Sources/MaxwellSelfTest  dependency-free checks (`swift run MaxwellSelfTest`)
Resources/              Info.plist, translations
docs/PROTOCOL.md        everything known about the headphones' protocol
```

## Known limits

- The built-in presets are starting points tuned by ear. They are not corrections based on
  measurements. If you have an AutoEQ file for the Max 5c, import it.
- During calls the headphones switch to the call profile (16 kHz mono). The EQ keeps working
  but the sound is narrowband, as in any app.
- Maxwell controls one Max 5c. Other UGREEN models may use the same protocol but are untested.

## Roadmap

Spatial sound stage you drag on screen, a notch HUD, and an iPhone app. See [ROADMAP.md](ROADMAP.md).

## Credits

- Protocol research: the [Gadgetbridge](https://codeberg.org/Freeyourgadget/Gadgetbridge) UGREEN driver.
- Filter design: Robert Bristow-Johnson's *Audio EQ Cookbook*.

## License

GPL-3.0-or-later. See [LICENSE](LICENSE).

---

### Em português

O Maxwell é um app de barra de menus para o **UGREEN HiTune Max 5c** no Mac. Ele traz um equalizador
paramétrico para todo o sistema (arrastar a curva, presets, A/B, importar AutoEQ) e os controles do
fone: bateria, cancelamento de ruído, LDAC, modo jogo, áudio espacial e multiponto. Para compilar,
rode `scripts/build-app.sh` e abra `build/Maxwell.app`. Se aparecer "O macOS está segurando os
controles", clique em **Corrigir**: o app reconecta o fone para pegar o canal de controle.
