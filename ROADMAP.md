# Roadmap

Ideas and plans, with what we already know about whether each one is possible. Nothing here
has a date.

## 1. Spatial sound stage: drag the source on screen ✅ Done

**Shipped:** the *Sound stage* tab. Left and right are two sources in `AUSpatialMixer` (personalized
HRTF when available, HRTFHQ otherwise), with presets, a Room slider, height, mirror mode and A/B.
What follows is the original plan.

**Goal:** an interactive map with your head in the middle. Drag the sound source (or the left and
right "speakers") around it, and the headphones play it from there: in front, behind, far away,
or close.

**How:** process the audio on the Mac, in Maxwell's existing engine (process tap → processing →
headphones):
- Run it through Apple's `AUSpatialMixer` (HRTF, `kSpatializationAlgorithm_HRTFHQ`) or our own
  HRTF convolution. Each input channel becomes a virtual source with a position (azimuth,
  elevation, distance).
- The UI is a 2D canvas, like the EQ curve. Dragging updates the position in real time, with
  smoothing to avoid clicks.
- Presets: "Stereo speakers", "Wide", "Front row", "Back of the room". A/B against plain stereo.
- Turn off the headphones' own *Spatial audio* while this is on, so the sound isn't
  processed twice.

**Open questions:**
- No head tracking. macOS only exposes head motion for AirPods/Beats (`CMHeadphoneMotionManager`),
  and the Max 5c reports no motion data over its protocol.
- A generic HRTF sounds convincing to some people and not to others. Consider loading
  personal SOFA files later.

## 2. Notch HUD (Dynamic Island style) ✅ Done

**Shipped:** connection, noise mode (also from the headphones' button), preset, EQ/stage and low
battery, with quick controls on hover. Still open: the fallback pill on Macs without a notch is
untested. What follows is the original plan.

Macs have no Dynamic Island and no public API for the notch. Apps like this draw a borderless
panel that grows out of the notch. Several open-source apps do this.

**Goal:** short, glanceable feedback around the notch:
- Headphones connected: name, battery, current noise mode.
- Noise mode changed with the button on the headphones (the protocol already sends this as a report).
- Preset switched, EQ on/off, A/B held.
- Low battery.

**How:** an `NSPanel` at the top center, at status-bar level, with SwiftUI and spring animations.
It shows itself, collapses after ~2 s, and expands on hover to give quick controls (noise mode,
preset).

**Open questions:** Macs without a notch need a fallback (a floating pill under the menu bar). Respect
full-screen apps and *Reduce motion*.

## 3. iPhone app (TestFlight is fine)

**Goal:** a small, fast app with the headphone controls, plus the places iOS lets you put them
outside the app.

**What iOS allows, and what it doesn't:**
- **Headphone controls: possible, but the transport is unknown.** iOS doesn't let normal apps
  open Bluetooth Classic serial ports (that requires Apple's MFi program). The official UGREEN app
  works on iOS, so it must use either Bluetooth LE (Jieli chips usually have a BLE GATT channel
  for the same protocol) or MFi. *First step: find it.* A BLE scan from the Mac found no UGREEN
  advertisement while the headphones were connected to the Mac. Next tries: scan while they're
  connected only to the iPhone or in pairing mode, and check the UGREEN app's Bluetooth usage.
- **System-wide EQ: not possible on iOS.** Third-party apps can't process audio from other
  apps. The EQ would only apply to audio the app plays itself. Option: push one of the
  headphones' eight built-in presets instead.
- **Outside the app** (where the "light and useful" part happens):
  - Control Center and Lock Screen controls (iOS 18 `ControlWidget`) for noise mode.
  - Widgets for battery and noise mode.
  - App Intents / Shortcuts: "Set noise cancelling to deep", "Turn on LDAC".
  - Live Activity while connected (optional).

**How:** share `MaxwellCore` (protocol + parser + presets) between macOS and iOS with a
transport protocol (`RFCOMMTransport` on Mac, `BLETransport` on iPhone). Keep the iOS UI the same
cards as the Mac's menu bar panel.

**Needs:** full Xcode (the Mac build only needs the Command Line Tools) and an Apple Developer
Program membership for TestFlight.

## Smaller items

- App icon.
- Notarized releases (zip on GitHub Releases), which also need a Developer ID.
- Launch at login toggle.
- Decode the unknown frames (cmd `0x0D` connected devices list, report `0x07`). Show which
  devices are connected for multipoint.
- Wear detection toggle (command known, state byte unknown).
- Measured correction preset for the Max 5c if a measurement is published (AutoEQ import
  already works).
