<p align="center">
  <img src="docs/logo.png" width="128" alt="SwiftTempBar logo">
</p>

# SwiftTempBar

<p align="center">
  <img src="https://img.shields.io/badge/macOS-15.0%2B-blue?style=flat-square" alt="macOS 15.0+">
  <img src="https://img.shields.io/badge/Apple%20Silicon-arm64-black?style=flat-square" alt="Apple Silicon">
  <img src="https://img.shields.io/badge/Swift-6.0-orange?style=flat-square" alt="Swift 6">
  <img src="https://img.shields.io/badge/dependencies-none-brightgreen?style=flat-square" alt="No dependencies">
</p>

> Built with Vibe Coding (DeepSeek V4.1 Flash / OpenCode).

[中文文档](README_CN.md)

A lightweight macOS menu bar temperature monitor for Apple Silicon (M-series chips).

![Preview](docs/preview-en.png)

## Features

**Display**
- Real-time CPU / GPU temperature in the menu bar
- Switch between CPU and GPU from the menu, or ⌥-click the icon
- Celsius / Fahrenheit unit switch
- Color-coded temperature (optional):
  - Blue: < 35°C (Low)
  - Green: 35–45°C (Normal)
  - Orange: 46–55°C (High)
  - Red: ≥ 56°C (Overheating)
- Icon prefix mode (optional) — colored dot ● before the temperature
- Dot-only mode (optional) — show only the colored dot ●
- Trend indicator (optional) — steady ●, rising ▲, falling ▼ (equal-width glyphs, no layout shift)

**Menu**
- Session peak — highest / lowest since the last wake / unlock, per mode, shown at the top
- Fan speed with RPM range (read when the menu opens)
- Pause sampling — shows `--°` while paused and resumes automatically on next launch
- Settings submenu — dot-only, color mode, icon prefix, trend, unit, language, refresh interval, reset session
- Launch at login, restart, quit
- Version label, GitHub, Activity Monitor

**Performance**
- Sampling runs on a dedicated serial queue and never blocks the UI
- CPU reads prefer the core die sensors (`PMU tdie`) and fall back when needed
- Sampling pauses while the display sleeps or the screen is locked, and resumes on wake / unlock
- Timer tolerance lets macOS coalesce wakeups

**Other**
- Settings persist across restarts
- Menu bar item exposes an accessibility label for VoiceOver
- English / Chinese menu language (defaults to English)
- No Dock icon, no third-party dependencies

## Requirements

- macOS 15.0 (Sequoia) or later
- Apple Silicon Mac (M-series) only — Intel Macs are not supported

## How It Works

SwiftTempBar reads hardware temperature sensors through macOS private IOKit/HID APIs, and fan speed through the Apple SMC (System Management Controller):

### Temperature

1. **IOHIDEventSystemClientCreate** — creates a HID system client
2. **IOHIDEventSystemClientSetMatching** — filters devices by `UsagePage=0xFF00, Usage=5` (temperature sensors)
3. **IOHIDEventSystemClientCopyServices** — enumerates all matching sensor services
4. **IOHIDServiceClientCopyProperty** — reads each sensor's name ("Product")
5. **IOHIDServiceClientCopyEvent** — for sensors matching the selected mode only, retrieves a temperature event (`kIOHIDEventTypeTemperature = 15`)
6. **IOHIDEventGetFloatValue** — extracts the temperature value

Sensors are classified by name prefix:
- **CPU**: `PMU tdie` (core die, preferred), with `PMU tdev`, `pACC MTR Temp`, `eACC MTR Temp` as fallback
- **GPU**: `GPU MTR Temp Sensor`, `PMU2 tdie`, `PMU2 tdev`, etc.

Reading the name is essentially free while copying the event is comparatively expensive, so names are matched first and only the relevant sensors are queried. For CPU the core die sensors (`PMU tdie*`) are read in a first pass and the broader fallback set is only scanned when no die sensor is present.

The whole read runs on a dedicated serial queue and is skipped if the previous read has not finished yet, so the main thread never waits on HID. The HID client is rebuilt on every read rather than cached, which keeps sensor enumeration robust at negligible cost.

The private APIs are loaded at runtime via `dlopen`/`dlsym` — no bridging headers or ObjC needed.

### Fan Speed

1. **IOServiceMatching("AppleSMC")** — opens a connection to the SMC service
2. **IOConnectCallStructMethod** — sends SMC commands (read key info / read bytes)
3. **FNum** — reads fan count (`ui8` type)
4. **F%dAc / F%dMn / F%dMx** — reads current / minimum / maximum RPM per fan (`flt` or `fpe2` type)

## Project Structure

```
Sources/
├── StatusBarController.swift   # App entry (@main), menu bar UI, settings
├── TemperatureReader.swift     # HID sensor reading (pure Swift)
├── FanReader.swift             # SMC fan speed reading (pure Swift)
├── Assets.xcassets/            # App icon
└── Info.plist
```

Only 3 Swift source files. No Storyboards, no ObjC, no dependencies.

## Building

Requires an Xcode toolchain with Swift 6. The project targets macOS 15.0 and produces an arm64-only binary.

```bash
xcodebuild -project SwiftTempBar.xcodeproj -scheme SwiftTempBar -configuration Release build
```

Open `SwiftTempBar.xcodeproj` in Xcode to run it from the IDE.

## Notes

- SwiftTempBar uses private IOKit/HID and SMC interfaces, so it is intended for local, personal use and is not suitable for distribution on the Mac App Store.
- Temperatures are read directly from hardware sensors and are indicative rather than calibrated.

## Acknowledgements

This project was inspired by and derived from:

- [SolitaryJune/TempBarApp](https://github.com/SolitaryJune/TempBarApp) (BSD-3)
- [Cliffback/macos-temp-tool](https://github.com/Cliffback/macos-temp-tool) (BSD-3)
- [freedomtan/sensors](https://github.com/freedomtan/sensors) (BSD-3)

## License

See [LICENSE](LICENSE).
