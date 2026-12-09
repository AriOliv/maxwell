# Maxwell

**A macOS menu bar app for the UGREEN HiTune Max 5c.** UGREEN has no Mac app. Maxwell gives you a
system-wide parametric equalizer, a spatial sound stage you drag around your head, and the
headphones' own controls (noise cancelling, LDAC, battery…) in one window, a menu bar panel and a
notch HUD.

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
- Self-healing audio path: if macOS stalls the audio (volume changes and Bluetooth mode switches
  can do this), Maxwell rebuilds it within about a second instead of leaving you in silence.

**Sound stage**
- Move the left and right speakers around your head: in front, wide, far away, above or behind.
  Shift snaps to 15°, and mirror mode keeps them symmetric.
- Presets: Speakers, Wide, Front Row, Hall, Behind. A Room slider adds reflections.
- Binaural rendering with Apple's spatial mixer (personalized HRTF when you have one set up in
  iOS, a high-quality generic one otherwise). Hold **A/B** to compare with plain stereo.
- No head tracking: the stage turns with your head.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/stage-dark.png">
  <img alt="Sound stage: drag the speakers around your head" src="docs/screenshots/stage-light.png">
</picture>

**Notch HUD**
- A small panel grows out of the notch when the headphones connect, the noise mode changes (also
  from the button on the headphones), you switch presets, or the battery runs low.
- Hover it for quick controls: noise mode, EQ and stage on/off.
- Respects *Reduce motion*. Turn it off in the menu bar panel.

<p align="center">
  <img alt="Notch HUD with quick controls" src="docs/screenshots/notch-hover.png" width="620">
</p>

**Headphones** (over Bluetooth, no phone needed)
- Battery level and firmware version.
- Noise control: off, transparency, or cancelling (adaptive, light, medium, deep).
- Hi-Res audio (LDAC), low-latency game mode, spatial audio, multipoint.
- The headphones' own eight EQ presets.
- Voice prompts: off, low, medium or high. *Off* silences the voice that announces mode changes.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/menu-dark.png">
    <img alt="Menu bar panel" src="docs/screenshots/menu-light.png" width="340">
  </picture>
</p>

**Shortcuts and launchers**

`maxwell://` links work from Shortcuts, Raycast, Alfred or Terminal (`open -g maxwell://…`):

| Link | Does |
|---|---|
| `maxwell://noise/cancelling` | Noise cancelling (add `/adaptive`, `/light`, `/medium` or `/deep`) |
| `maxwell://noise/transparency` · `maxwell://noise/off` | Transparency or off |
| `maxwell://eq/toggle` | EQ on/off (also `/on`, `/off`) |
| `maxwell://stage/toggle` | Sound stage on/off (also `/on`, `/off`) |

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
    EQ --> Stage[SpatialRenderer<br/>AUSpatialMixer, HRTF]
    Stage --> Agg[Private aggregate device]
    Agg --> HP[(HiTune Max 5c)]
    UI[Menu bar UI] -->|RFCOMM channel 1| HP
```

- **EQ without a driver.** Maxwell uses a Core Audio *process tap* (macOS 14.2+). It captures the
  audio headed to the headphones and mutes the original. A private aggregate device plays the
  audio back through the EQ. Nothing is installed in the system, and quitting Maxwell restores
  the normal path.
- **Sound stage**: each channel becomes a virtual source in Apple's `AUSpatialMixer`, rendered
  binaurally for headphones, after the EQ.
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
- Over USB-C the headphones become a USB sound card and turn Bluetooth off. The EQ and the sound
  stage keep working, but the headphone controls (noise, battery, settings) need Bluetooth.
- Maxwell controls one Max 5c. Other UGREEN models may use the same protocol but are untested.

## Roadmap

The sound stage and the notch HUD are done. Next: an iPhone app. See [ROADMAP.md](ROADMAP.md).

## Credits

- Protocol research: the [Gadgetbridge](https://codeberg.org/Freeyourgadget/Gadgetbridge) UGREEN driver.
- Filter design: Robert Bristow-Johnson's *Audio EQ Cookbook*.

## License

GPL-3.0-or-later. See [LICENSE](LICENSE).

---

### Em português

O Maxwell é um app de barra de menus para o **UGREEN HiTune Max 5c** no Mac. Ele traz um equalizador
paramétrico para todo o sistema (arrastar a curva, presets, A/B, importar AutoEQ), um palco sonoro
espacial (arraste as caixas de som ao redor da cabeça), um HUD no notch e os controles do fone:
bateria, cancelamento de ruído, LDAC, modo jogo, áudio espacial e multiponto. Para compilar,
rode `scripts/build-app.sh` e abra `build/Maxwell.app`. Se aparecer "O macOS está segurando os
controles", clique em **Corrigir**: o app reconecta o fone para pegar o canal de controle.
