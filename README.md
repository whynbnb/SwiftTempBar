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

A lightweight macOS menu bar temperature monitor for Apple Silicon.

![Preview](docs/preview-en.png)

## Features

**Display**
- Live CPU / GPU temperature; switch from the menu or ⌥-click the icon
- Celsius / Fahrenheit
- Optional color coding: blue < 35°C, green 35–45°C, orange 46–55°C, red ≥ 56°C
- Optional icon-prefix or dot-only mode
- Optional trend indicator: steady ●, rising ▲, falling ▼

**Menu**
- Session peak — highest / lowest per mode since the last wake or unlock, shown at the top
- Fan speed with RPM range, read when the menu opens
- Pause sampling — shows `--°`; resumes when unchecked or on next launch
- Settings submenu — display options, units, language, refresh interval, reset session
- Launch at login, restart, quit, version, GitHub, Activity Monitor

**Performance**
- Temperature reads run on a dedicated serial queue; the UI stays responsive
- CPU reads prefer `PMU tdie` and fall back to other sensors when needed
- Sampling pauses on display sleep / lock and resumes on wake / unlock, with a watchdog if a notification is missed
- Timer tolerance lets macOS coalesce wakeups

**Other**
- Settings persist; a manual pause is not persisted and sampling resumes on next launch
- Accessibility label for VoiceOver
- English / Chinese menu, defaulting to English
- No Dock icon, no third-party dependencies

## Requirements

- macOS 15.0 (Sequoia) or later
- Apple Silicon (M-series) only

## How It Works

Temperatures come from private IOKit/HID APIs; fan speed comes from the Apple SMC.

1. Create a HID event-system client and match temperature sensors (`UsagePage=0xFF00, Usage=5`).
2. Enumerate the matching services and read each sensor's `Product` name.
3. Query only the sensors that match the selected mode, then read the temperature event.
4. CPU prefers `PMU tdie` core sensors and falls back to other CPU names; GPU uses names such as `GPU MTR Temp Sensor` and `PMU2 tdie`.
5. Fan count comes from `FNum`; current / minimum / maximum RPM come from `F%dAc` / `F%dMn` / `F%dMx`.

Reading a name is cheap but reading an event is not, so unmatched sensors are skipped. The HID client is rebuilt on every read for robust enumeration, reads are serialized and skipped while the previous one is still running, and the private APIs are loaded at runtime with `dlopen`/`dlsym`. No bridging headers or ObjC.

## Project Structure

```
Sources/
├── StatusBarController.swift   # App entry, menu bar UI, settings
├── TemperatureReader.swift     # HID temperature reading
├── FanReader.swift             # SMC fan reading
├── Assets.xcassets/            # App icon
└── Info.plist
```

Only 3 Swift files, no Storyboards, no ObjC, no dependencies.

## Building

Requires an Xcode toolchain with Swift 6.

```bash
xcodebuild -project SwiftTempBar.xcodeproj -scheme SwiftTempBar -configuration Release build
```

## Notes

- Uses private IOKit/HID and SMC interfaces; intended for local, personal use, not for the Mac App Store.
- Readings come directly from hardware sensors and are indicative, not calibrated.

## Acknowledgements

Inspired by and derived from:

- [SolitaryJune/TempBarApp](https://github.com/SolitaryJune/TempBarApp) (BSD-3)
- [Cliffback/macos-temp-tool](https://github.com/Cliffback/macos-temp-tool) (BSD-3)
- [freedomtan/sensors](https://github.com/freedomtan/sensors) (BSD-3)

## License

See [LICENSE](LICENSE).
