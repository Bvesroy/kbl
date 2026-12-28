# kbl — macOS Keyboard Backlight Control

Control your MacBook keyboard backlight with fine-grained precision (`0.5%` steps), global `Cmd + F1` / `Cmd + F2` hotkeys, a Keys-Only Wake mode (so touching your trackpad or mouse won't light up the keyboard), and an animated Terminal UI (`kbl`).

![kbl Terminal UI](docs/assets/kbl-tui.svg)

## Installation

```bash
curl -fsSL https://raw.githubusercontent.com/Bvesroy/kbl/main/install.sh | bash
```

Or from a local clone:

```bash
git clone https://github.com/Bvesroy/kbl.git
cd kbl
./install.sh
```

The installer:
1. Compiles `swift/kb_brightness.swift` to `~/.local/bin/kb-brightness`
2. Builds & signs `KB Brightness Hotkey.app` in `~/.local/share/kb-brightness/`
3. Installs the `kbl` TUI command via `uv tool install`
4. Writes default config (`~/.config/kb-brightness/config.json`) and sets the idle fade timeout to `3s`
5. Installs and starts `~/Library/LaunchAgents/com.bves.kb-brightness-hotkey.plist` at login (`Aqua` session, no Dock icon)

> **One-time macOS permission:** On first install, macOS requires Accessibility permission for `KB Brightness Hotkey.app` so `Cmd + F1` / `Cmd + F2` and Keys-Only Wake can listen for global key events. The installer opens **System Settings → Privacy & Security → Accessibility** and reveals the app in Finder if permission is not yet granted.

## Usage

Launch the animated Terminal UI:

```bash
kbl
```

Or check hardware & brightness telemetry as JSON:

```bash
kbl status
```

Use `Cmd + F1` (down 0.5%) and `Cmd + F2` (up 0.5%) anywhere in macOS.

## Features

- **Global Hotkeys (`Cmd + F1` / `Cmd + F2`):** Decreases (`Cmd + F1`) or increases (`Cmd + F2`) keyboard brightness in `0.5%` (`0.005`) steps without needing to hold `Fn`.
- **Animated Terminal UI (`kbl`):**
  - Smoothly interpolated gradient brightness meter
  - Fine (`±0.5%`), coarse (`±5%`), and configurable step controls
  - Presets (`0%`, `Bare Min 0.5%`, `10%`, `25%`, `50%`, `75%`, `100%`), exact percentage input, smooth fade, and pulse test
  - **Keys-Only Wake (`k`):** Keeps the keyboard backlight off when you touch the trackpad or mouse after the idle timeout, waking only when a key is pressed
  - **Idle Fade & Auto-Brightness:** Adjust idle dim timeout (`3s`, `5s`, `10s`, `15s`, `30s`, `60s`, `120s`, `300s`, `Never`), suspend idle dimming, or toggle macOS auto-brightness
  - **Profiles:** Save and apply brightness + auto-brightness + idle timeout presets
- **Native Swift CLI (`kb-brightness`):**
  - `kb-brightness get` / `status` / `set <0.0..1.0> [fade_ms]` / `up [step]` / `down [step]` / `toggle [level]` / `auto <on|off>` / `idle <seconds>` / `suspend <on|off>`

## Keybindings in `kbl`

| Key | Action |
| :--- | :--- |
| `Esc` / `q` | Exit `kbl` |
| `←` / `→` or `h` / `l` | Step `-0.5%` / `+0.5%` |
| `H` / `L` | Step `-5%` / `+5%` |
| `-` / `+` | Step by configured hotkey step |
| `Space` / `t` | Toggle backlight (`0%` ↔ `50%`) |
| `m` | Bare Min (`0.5%`) |
| `0` – `5` | Presets (`0%`, `10%`, `25%`, `50%`, `75%`, `100%`) |
| `k` | Toggle Keys-Only Wake |
| `a` | Toggle Auto-Brightness |
| `s` | Toggle Idle Dimming Suspend |
| `[` / `]` | Cycle idle dim timeout |
| `e` | Cycle hotkey step (`0.5%`, `1%`, `2%`, `5%`, `6.25%`) |
| `p` | Pulse animation |

## Architecture

![kbl Architecture](docs/assets/architecture.svg)

## Uninstall

```bash
./uninstall.sh
```

## Limitations

- Requires macOS on a Mac with a backlit keyboard supported by `CoreBrightness.framework` (`KeyboardBrightnessClient`).
- `CoreBrightness.framework` is a private macOS framework; behavior may vary across macOS releases.
- Very low values such as `0.2%` (`0.0020`) are stored by `CoreBrightness` but fall below the physical LEDs' visible turn-on threshold on MacBook Air M4 hardware; `0.5%` (`0.0050`) is provided as the **Bare Min** preset.

## License

[MIT](LICENSE)
