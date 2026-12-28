<div align="center">
  <img src="docs/assets/powerlens-icon.png" width="128" alt="PowerLens app icon">

  <h1>PowerLens</h1>

  <p><strong>See where your Mac's power goes, right from the menu bar.</strong></p>

  <p>
    <a href="https://github.com/progresshans/powerlens/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/progresshans/powerlens?label=release"></a>
    <a href="LICENSE"><img alt="License: AGPL-3.0-only" src="https://img.shields.io/badge/license-AGPL--3.0--only-blue"></a>
    <img alt="macOS 26 or later" src="https://img.shields.io/badge/macOS-26%2B-black">
    <img alt="Apple silicon" src="https://img.shields.io/badge/Apple%20silicon-only-black">
    <img alt="Swift 6.2" src="https://img.shields.io/badge/Swift-6.2-orange">
  </p>
</div>

PowerLens is a menu bar app for Apple silicon Macs. It shows how power moves between your charger, your battery, and your Mac, and says what is happening in plain language: whether the charger is enough, how much is going into the battery, and when the battery has to help. Everything it measures stays on your Mac.

<p align="center">
  <img src="docs/assets/screenshots/dashboard.png" width="860" alt="PowerLens Dashboard Now page: a charger strand splitting into Mac and battery strands, with battery, charger, and Mac power cards, a last-hour chart, and Good to Know notes">
</p>

## What You Can See

### The Menu Bar Popover

<img src="docs/assets/screenshots/popover.png" width="320" align="right" alt="PowerLens popover showing charging status, a power flow diagram, battery, capacity, and temperature tiles, apps using significant energy, and the energy mode">

Click the menu bar item for a quick check:

- **Status in plain words**, such as *Charging the battery: 21.4W goes to your Mac and 27.6W into the battery*.
- **Power flow** drawn as soft strands whose width follows the watts. The battery joins the picture only while it is charging or supplying power.
- **Battery, maximum capacity, and temperature** at a glance.
- **Apps using significant energy**, up to three, sampled only while the popover or Dashboard is open.
- **Energy mode** (Automatic, Low Power, or High Power), with a shortcut to Battery settings.
- **Show Details** lists battery capacities, cycles, voltage and current, charger output, and any reported USB-C output by port.

The menu bar item itself comes in five styles: Detailed, Simple, Battery Icon, Percent Inside (the macOS 27 battery, with the level and charging state inside the icon), and Icon Only. In Low Power Mode the battery and the Detailed style's symbol turn yellow, as the battery does in macOS, and a red badge appears when not enough power is coming in.

<br clear="right">

### The Dashboard

The Dashboard gives the same readings more room across three pages.

- **Now**: the power flow, battery, charger, and Mac power cards, a chart of the last hour, and notes about battery health, temperature, and the app using the most energy.
- **Battery**: maximum capacity compared with the original, charge cycles against the design target, temperature (warm from 36°C, hot from 40°C), and the charging setting macOS is applying, such as a charge limit or Optimized Battery Charging.
- **History**: 24 hours, 7 days, 30 days, or everything, with summary numbers, charts you can scrub, and long-term battery health and cycle trends. Export the saved samples as CSV or JSON.

<table>
  <tr>
    <td><img src="docs/assets/screenshots/dashboard-battery.png" alt="PowerLens Dashboard Battery page with maximum capacity, charge cycles, temperature, charging setting, and battery details"></td>
    <td><img src="docs/assets/screenshots/dashboard-history.png" alt="PowerLens Dashboard History page with 24-hour summary numbers and a battery level chart"></td>
  </tr>
</table>

### When Power Runs Short

PowerLens watches the power flow over time instead of reacting to every sample:

| Status | What it means |
| --- | --- |
| Charging the battery | The charger covers the Mac and sends the rest into the battery. |
| The charger is enough | The charger covers the Mac while the battery rests. |
| Battery is helping out briefly | A short load spike draws on the battery. This is normal. |
| Not enough power coming in | The Mac keeps using more than comes in, and the battery covers the difference. PowerLens reports what it measures and does not guess whether the charger, cable, or dock is the cause. |
| Running on battery | Shows the time left and what the Mac is using right now. |

Charge limits and Optimized Battery Charging get their own statuses. You can also turn on notifications for when not enough power is coming in or the battery gets hot.

### Settings

<p align="center">
  <img src="docs/assets/screenshots/settings.png" width="720" alt="PowerLens Settings General pane with language, menu bar style previews, Dock, Open at Login, and notification options">
</p>

- **General**: language (English or Korean), menu bar style, Dock icon, Open at Login, and notifications.
- **Measurement & History**: the measurement method (Automatic, Reliable, or More Precise) and how long history is kept.
- **Updates**: Stable or Alpha channel and automatic update checks.

<sub>Screenshots use the app's demo mode, which shows scripted readings so
every part of the interface has something to display.</sub>

## How PowerLens Reads Power

Power sensors on a Mac update at slightly different moments, so raw readings rarely add up. PowerLens uses the system power reading to balance the displayed flow and keeps the displayed charger input within its rating. Hover over a value to see the original sensor readings and how it was calculated.

With **More Precise** active, the live flow separates power supplied to USB-C devices from the Mac's own use when the readings allow it. **USB Ports** combines the outputs into one strand. **Show Details** lists individual ports and available device names. A newly connected device can show **Measuring** for up to 90 seconds while macOS averages its first reading. A port without a USB data connection can still report power.

A sustained power warning can include the approximate USB output, or a minimum when only some ports report power. PowerLens omits USB from a new warning if the connection scan fails. It suggests powering devices separately only when the known output exceeds the shortfall in both measured and displayed figures.

The Dashboard and History charts open in **Overview**, which shows total system load including USB output. Choose **Mac · USB** when paired measurements are available. With no device or output, a successful scan keeps Mac power on the chart and USB at 0W. An explicit zero from a connected port counts too. A power-only device can remain undetectable until its first report, usually about a minute.

When only some ports report power and their output can be separated, the popover and Dashboard show an upper bound for the Mac and a lower bound for USB. For example, if the total is 24.3W, one port reports 7.8W and a hub has no reading, the flow shows **Mac ≤ 16.5W** and **USB Ports ≥ 7.8W**. With only a hub attached, or when the known output is below 0.1W, the flow shows just the limit for the Mac, such as **Mac ≤ 24.3W**. The menu bar shows the same number without the symbol. The symbols and explanation disappear when all ports report. Show Details keeps the individual readings.

History needs a complete scan and a valid reading for every directly attached port. A reading without a port number may duplicate another reading, so it prevents a saved total and does not contribute to the minimum in the flow or in warnings. Unknown, older and summarized readings contribute only to the overall chart. The Mac card shows how many samples went into the last-hour average. If none can be split, it shows the overall average including USB.

Each History point represents an average over the paired samples in its interval. Selecting any time in that interval shows the same pair. Missing intervals and gaps between paired samples longer than the interval break the line. The separate chart provides both readings in watts to accessibility tools.

A reading PowerLens cannot get is shown as unknown, never as a healthy default. Battery power calculated from current and voltage is marked with `≈`.

## Private by Design

PowerLens reads battery and power information locally. It sends no analytics, telemetry, or crash reports, and it needs no account.

History is stored in a local SQLite database under `~/Library/Application Support/PowerLens`. You choose how long full-detail samples stay (30 days, 90 days, 1 year, or forever) and whether older data is kept as hourly or daily summaries. See [PRIVACY.md](PRIVACY.md) for exactly what is read and stored.

## Requirements

- A Mac with Apple silicon (M1 or later). Intel Macs are not supported.
- macOS 26 or later. Tested on macOS 26.
- A built-in battery for battery readings.
- Xcode or the Xcode command line tools to build from source.

## Install

1. Download the latest `PowerLens-<version>.dmg` from [Releases](https://github.com/progresshans/powerlens/releases/latest).
2. Open the DMG and drag `PowerLens.app` into `Applications`.
3. Launch PowerLens from `Applications`.

Release builds are Developer ID signed and notarized. PowerLens checks for updates with Sparkle from the app menu or Settings.

### Verify the Download

Each release includes `PowerLens-<version>-checksums.txt`. Download it into the same folder as the DMG, then run:

```bash
grep "PowerLens-<version>.dmg$" PowerLens-<version>-checksums.txt | shasum -a 256 -c -
```

## Uninstall

Quit PowerLens, then remove `PowerLens.app` from `Applications`. To delete local history and preferences as well, follow [PRIVACY.md](PRIVACY.md#delete-local-data).

## Build From Source

```bash
swift build --build-system native --arch arm64
./script/test_swiftpm.sh
./script/build_and_run.sh
```

`./script/build_and_run.sh` builds `dist/PowerLens.app` and launches it. It must run from a native Apple silicon shell; Rosetta and Intel hosts are rejected. Pass `debug`, `logs`, `telemetry`, or `verify` for the helper modes documented in the script. With Swift 6.3 or later, run `POWERLENS_BUILD_SYSTEM=swiftbuild ./script/test_swiftpm.sh` to match the SwiftBuild path in CI.

Debug builds also accept `--demo`, which replaces live readings and history with scripted ones. [docs/assets/screenshots](docs/assets/screenshots/README.md) explains how the README screenshots are captured. Release packaging notes for maintainers live in [Packaging/README.md](Packaging/README.md).

## Contributing and Security

Read [CONTRIBUTING.md](CONTRIBUTING.md) before opening an issue or pull request. Ordinary changes target `develop`.

Report suspected vulnerabilities privately through [GitHub Security Advisories](https://github.com/progresshans/powerlens/security/advisories/new) instead of a public issue. See [SECURITY.md](SECURITY.md) for the process.

## License

Copyright (C) 2026 HYEONJIN HAN.

PowerLens is licensed under the GNU Affero General Public License v3.0 only (`AGPL-3.0-only`). See [LICENSE](LICENSE).
