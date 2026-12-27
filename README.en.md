<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/icon-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="docs/assets/icon.png">
  <img alt="Serein App Icon" src="docs/assets/icon.png" width="112" height="112">
</picture>

# Serein

Lightweight native macOS menu bar utility built with SwiftUI + AppKit  
Live disk &amp; memory gauge · Memory reclaim · Smart uninstaller · Junk cleaner · Menu bar icon hider

<p>
  <a href="https://bloodkilory.github.io/Serein/en/">
    <img alt="Website" src="https://img.shields.io/badge/Website-GitHub%20Pages-1757B8?style=flat-square">
  </a>
  <a href="https://github.com/bloodkilory/Serein/releases/latest">
    <img alt="Latest Release" src="https://img.shields.io/github/v/release/bloodkilory/Serein?style=flat-square&color=0A6B4A&label=Release">
  </a>
  <img alt="macOS 13+" src="https://img.shields.io/badge/macOS-13.0%2B-333333?style=flat-square&logo=apple&logoColor=white">
  <img alt="Architecture" src="https://img.shields.io/badge/Arch-arm64%20%7C%20x86__64-D9541F?style=flat-square">
  <img alt="Tech Stack" src="https://img.shields.io/badge/SwiftUI%20%2B%20AppKit-Native-24292F?style=flat-square">
  <a href="LICENSE">
    <img alt="MIT License" src="https://img.shields.io/badge/License-MIT-8B5CF6?style=flat-square">
  </a>
</p>

<p>
  <a href="README.md">中文</a> ·
  <a href="README.en.md">English</a> ·
  <a href="https://bloodkilory.github.io/Serein/en/">Website</a> ·
  <a href="#preview">Preview</a> ·
  <a href="#features">Features</a> ·
  <a href="#comparison">Comparison</a> ·
  <a href="#download--install">Download</a>
</p>

</div>

<p align="center">
  <img alt="Serein v0.2.0 Overview Preview" src="docs/assets/og-preview.png" width="100%">
</p>

**Serein** is a **free, open-source (MIT)** native macOS menu bar utility built with SwiftUI and AppKit — zero Electron, zero telemetry. It brings together a **49 pt live disk &amp; memory gauge, memory reclaim, smart app uninstaller, safe junk cleaner**, and a **native `VisibleCC` menu bar icon hider** inside a single crisp popover that releases its view hierarchy and icon cache when closed.

**What's new in v0.2.0**: Added **Menu Bar Hider** (writes native macOS `VisibleCC` preferences with one-click relaunch and termination guard), completed an **Apple HIG (2026)** refinement pass (material translucency, Increase Contrast / Reduce Transparency, VoiceOver semantics, `≥ 10 pt` badges, consistent continuous squircle corners, macOS 26+ soft scroll edges), and switched releases to **Developer ID Application** signing (Hardened Runtime + timestamp). [Download v0.2.0](https://github.com/bloodkilory/Serein/releases/latest) · [Official Website](https://bloodkilory.github.io/Serein/en/) · [中文文档](README.md)

## Live Menu Bar Status

Inside 49 pt of menu bar width, Serein draws a crisp AppKit gauge: the **left ring** tracks startup disk usage and the **right 10-segment bar** shows physical memory usage with centered vector numerals.

- **Appearance-aware**: Automatically adapts to light/dark mode, Increase Contrast, and Reduce Motion.
- **Disk threshold colors**: Blue below 85%, orange at 85%–91%, and red at 92%+, so storage pressure is visible without opening the popover.

<p align="center">
  <img alt="Menu bar glyph in light and dark appearance across three thresholds" src="docs/assets/menubar-preview.png" width="100%">
</p>

## Preview

### Live v0.2.0 Popover (macOS 27.2.1)

<p align="center">
  <img alt="Serein v0.2.0 live popover screenshot on macOS 27.2.1" src="docs/assets/overview-live.png" width="380">
</p>

### Core Panels (Sample Data, Simplified Chinese UI)

<table>
  <tr>
    <td align="center" width="33%">
      <img alt="Memory reclaim panel" src="docs/assets/memory.png" width="260"><br>
      <strong>Memory Reclaim</strong><br>
      <sub>Sparkline + process-tree memory ranking</sub>
    </td>
    <td align="center" width="33%">
      <img alt="Junk cleaner panel" src="docs/assets/junk.png" width="260"><br>
      <strong>Junk Cleaner</strong><br>
      <sub>Breakdown bar + safe recommended defaults</sub>
    </td>
    <td align="center" width="33%">
      <img alt="Smart uninstaller panel" src="docs/assets/uninstall.png" width="260"><br>
      <strong>Smart Uninstaller</strong><br>
      <sub>App bundle + matched residue selection</sub>
    </td>
  </tr>
</table>

## Features

| Module | Highlights |
| --- | --- |
| **Live Menu Bar Gauge** | 49 pt disk ring and 10-segment memory meter, low-overhead 2-second sampling, subtle 150 ms easing on notable changes |
| **Memory Reclaim** | Runs macOS `purge` with administrator authorization; ranks quittable user apps by combined process-tree memory footprint |
| **Smart Uninstaller** | Browse or drag-and-drop any `.app`; detects caches, preferences, Application Support data, containers, App Groups, cross-vendor subfolders, and launch items while skipping shared updaters |
| **Junk Cleaner** | Cancellable background streaming scan across browser/app caches, developer caches, Xcode intermediates &amp; device symbols, simulator runtimes, stale diagnostic reports, rotated logs, and byte-verified duplicate installers |
| **Menu Bar Hider** | Discovers non-sandboxed third-party menu bar items from preferences (optional Accessibility scan for overflow items), writes native `VisibleCC` keys, supports one-click relaunch, and guards against preference resets on quit; sandboxed apps link directly to System Settings |

## Comparison

| Capability | Serein | Built-in macOS | Commercial Suites |
| --- | --- | --- | --- |
| Pricing &amp; Telemetry | **Free &amp; MIT Open-Source · Local-only · No telemetry** | Built into macOS | Typically paid subscriptions |
| Menu Bar Disk + Memory Gauge | 49 pt ring + 10-segment meter | Separate system apps | Usually standalone paid monitors |
| Developer &amp; System Junk Cleaner | Streaming scan + allocated blocks + safe defaults | Basic storage hints | Often bundled with heavy agents |
| Smart App Uninstaller | **Drop-in `.app` + shared-updater guard** | App bundle only | Commonly supported |
| Native Menu Bar Icon Hider | **Native `VisibleCC` + termination guard** | Limited per-app toggles | Separate menu bar manager app |

## Safety &amp; Accuracy

- **Actual allocated bytes**: Measures disk allocation blocks so sparse files never inflate reclaimable totals.
- **Trash by default**: Junk Cleanup and Smart Uninstaller move files to Trash so changes are reversible. Direct Delete requires explicit toggle + press-and-hold confirmation.
- **Pre-flight re-verification**: Re-checks file identity, timestamps, permissions, and active locks right before acting.
- **Protected folders skipped gracefully**: Unreadable paths never abort scans; view and copy them from the footer tray or drag Serein into System Settings via the floating permission guide.

## Download &amp; Install

1. Download `Serein-0.2.0-macOS-universal.dmg` from [Releases](https://github.com/bloodkilory/Serein/releases/latest) (Apple Silicon &amp; Intel Universal, macOS 13.0+).
2. Open the `.dmg` and drag `Serein.app` into **Applications**.
3. Optional: verify integrity against `SHA256SUMS.txt`:

```sh
shasum -a 256 ~/Downloads/Serein-0.2.0-macOS-universal.dmg
# 91e87923cad25f2691fbc144a91875a662ac5a2904c361a627aa930c56592e8c
```

> Official releases are signed with a `Developer ID Application` certificate (Hardened Runtime + timestamp) but are not yet Apple-notarized. If Gatekeeper blocks first launch, right-click `Serein.app` in Finder and choose **Open**, or run:
>
> ```sh
> xattr -dr com.apple.quarantine /Applications/Serein.app
> ```

Optional permissions in **System Settings → Privacy &amp; Security**: **Full Disk Access** (scan more protected directories) and **Accessibility** (supplement live menu bar overflow discovery).

## Local Checks &amp; Build

```sh
# Run core logic checks
./scripts/check.sh

# Build build/Serein.app for current arch (macOS 13.0+, signs with available stable certificate)
./scripts/build.sh
```

## Project Layout

- `Sources/`: SwiftUI panels, AppKit menu bar glyph, scanner/uninstaller, system metrics, Menu Bar Hider, and floating permission guide
- `Tests/`: `CoreChecks.swift` core verification suite
- `Resources/`: Layered `AppIcon.icon` and `AppIcon.icns`
- `scripts/`: Check, build, and icon generation scripts
- `docs/`: Bilingual GitHub Pages site, design docs, audit report, launch kit, and assets

## Follow Updates

Release notes, demos, and dev clips: [Bluesky](https://bsky.app/profile/miravalebuilds.bsky.social) · [YouTube](https://www.youtube.com/@miravalebuilds)
