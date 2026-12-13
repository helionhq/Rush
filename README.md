# Rush — Endless Highway Driving Game (iOS)

Native iOS 120Hz SceneKit + SwiftUI endless highway driving game built for high-speed acceleration, clean lane-cutting ("no hesi"), visceral real-time synthesized engine & gear-shift audio, and zero-grind access to all cars.

## Cars (All Unlocked Immediately)
- **Valkyrie M5-R** — Twin-Turbo 4.4L V8 Super-Sedan (740 HP • 8-Speed DCT • 342 km/h)
- **Apex V10-X** — Mid-Engine Hybrid V10 Hypercar (1,180 HP • 7-Speed Sequential • 405 km/h)
- **Titan RS-Q** — Supercharged V8 Super-SUV (820 HP • 8-Speed Performance • 324 km/h)

## Features
- **3 Traffic Modes**:
  - **LIGHT**: Open highway runs built for holding full throttle past 350–400 km/h.
  - **RUSH (Default)**: Rhythmic alternation between open full-acceleration sprint patches and staggered multi-car weave clusters.
  - **HEAVY**: Dense, always-solvable traffic packs with `1.5x` score multiplier for non-stop overtaking.
- **3 or 5 Lives**: Switchable anytime right in the Garage or Settings.
- **Clean Cut / Razor Cut / Thread the Needle** combos with momentum surge, directional stereo Doppler whooshes, and haptics.
- **Real-Time Procedural Audio (`AVAudioEngine`)**: Distinct synthesized V8, high-rev V10, and supercharged V8 engine notes, DCT/sequential gear shift bangs, lift-off exhaust crackles, turbo/supercharger whine, wind rush, and stereo traffic whooshes.
- **3 Control Schemes**: Multi-touch Left/Right Buttons, Analog Thumb Slider, or Tilt Steering, plus optional Auto-Gas and Manual Shift Paddles.
- **3 Lighting Vibes & 3 Cameras**: Sunset Dusk, Midnight Neon, Crisp Daylight • Chase Close, Wide, and Hood cameras.

## Building & Sideloading to iPhone (CI/CD via GitHub Actions + Sideloadly)

- **Pull Requests**: Every PR automatically runs a macOS Xcode build and uploads `Rush-unsigned.ipa` as a workflow artifact for testing.
- **Releases (`main`)**: Every push or merged PR into `main` automatically builds `Rush-unsigned.ipa` on a GitHub macOS runner and publishes a new **GitHub Release** (`v1.0.<run_number>`) with `Rush-unsigned.ipa` attached.

### Install on iPhone (No Paid Apple Developer Account Needed)
1. Download **`Rush-unsigned.ipa`** from the latest **GitHub Release** (or from a PR's **Actions** artifact).
2. Connect your iPhone to Windows/macOS, open **Sideloadly**, drag `Rush-unsigned.ipa` in, enter your Apple ID, and click **Start**.
3. On your iPhone: go to **Settings → General → VPN & Device Management**, trust your Apple ID certificate, and launch **Rush**!
