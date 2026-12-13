<div align="center">

# SideStage

**A native macOS virtual stage manager built to coexist with macOS — not fight it.**

[![macOS 26+](https://img.shields.io/badge/macOS-26%2B-000000?logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Swift 6](https://img.shields.io/badge/Swift-6.0-F05138?logo=swift&logoColor=white)](https://swift.org)
[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)

<br />

![SideStage Demo](docs/demo.gif)

</div>

---

## Why SideStage?

macOS Stage Manager forces an all-or-nothing workflow across your entire desktop. **SideStage** gives you dedicated, ultra-fast **Left** and **Right** virtual stages with live Liquid Glass thumbnail rails — while keeping native macOS edge tiling, free-floating windows, and native Full Screen spaces 100% intact.

- **Zero drag lag:** Pure-math 120Hz hit testing with zero Accessibility IPC while dragging windows.
- **Zero purple screen-sharing pill:** Captures live window thumbnails directly from WindowServer's GPU backing store — no persistent `SCStream` sessions.
- **Near-zero idle CPU:** Event-driven thumbnail updates and instant off-main-thread live resizing (~35fps coalesced).

---

## Key Features

### Dual-Stage Split Screen & Centered Mini-Stage Drop Hub
- Run stages on the **Right**, **Left**, or **Both** sides of your display. When both are active, they meet edge-to-edge (`Left + Right = 100%`) with a shared draggable divider.
- Drag any window to reveal a clean **Centered Mini-Stage Drop Card** over each stage. Move around the square to split **Left, Right, Top, Bottom**, split an individual tile, or drop onto **+ New Stage** (or directly onto the sidebar).
- Grab any staged window's titlebar and move it away to **detach** it back into a free-floating window; remaining stage windows automatically reflow.

### Pin a Window Across All Stages
- Push your cursor against the **top** or **bottom** edge of any stage area while dragging a window to preview a **Cross-Stage Pinned Split** (defaults to `max(window height, ½ stage height)`).
- As you switch stages, the pinned window stays visible while every stage's windows automatically reorganize around it.
- Resize the pinned window **both vertically and horizontally** (via SideStage's orange seam handles or the window's native edges) — every stage holds that exact size and wraps neatly into the remaining space.

### Liquid Glass Thumbnail Rail & Sub-Pixel Overflow Deck
- Thumbnails match your stage's true aspect ratio and dim unfocused sibling windows in multi-window splits so active focus is always unmistakable.
- **Optional Headerless Mode:** Hide thumbnail headers in Settings to move the **Pin** and **Close (`×`)** buttons onto a clean hover-only overlay.
- **Dock-Style Overflow Easing:** When stages overflow vertically, hovering shifts neighbors smoothly out of the way via sub-pixel easing (`90%–100%` push across the `25%–75%` center band, decaying smoothly for farther cards) without magnifying thumbnails.
- **Auto-Hide & Edge Pop-Up:** Collapse either sidebar and push your cursor against the screen edge to peek it as a floating glass drawer without resizing your stage windows.

### Per-Monitor Profiles & Laptop Clamshell Support
- **Turn SideStage on or off per monitor** (directly from the menu bar or **Settings → Displays & Monitors**) — ideal for running SideStage on an external ultrawide while leaving your MacBook's built-in display completely unmanaged.
- Each enabled display remembers its own stage sides, split balance, and sidebar widths.
- **Automatic Window Reorganization on Disconnect/Reconnect:** Choose how windows reorganize when you unplug an external monitor and open your MacBook:
  - **Fill Screen:** Unhides all staged windows and fills the display (or restores their pre-stage size).
  - **Align by Stage Side:** Aligns former Left Stage windows flush left and Right Stage windows flush right at up to 90% width.
  - **Only Unpark Windows:** Unhides windows without resizing them.
- All saved stages stay intact while SideStage is paused on a disabled monitor and snap right back into place when you reconnect.

### Pinned Stages & Multi-Window Browser Persistence
- Pin stages (`pin.fill`) so they survive restarts. SideStage matches multi-window browsers (`Safari`, `Chrome`, `Brave`, `Edge`, `Arc`, `Firefox`) using URL/tab-set fingerprinting and offers one-click or automatic relaunch on login.
- Uses native macOS application hiding (`Cmd+H` in-place) for inactive stages with an automatic SkyLight compositor fallback for multi-window apps and active call PiPs (e.g. Microsoft Teams, Zoom).

---

## Requirements

- **macOS 26.0+** (Apple Silicon or Intel)
- **Xcode / Swift 6.0+** (to build from source)
- **Permissions** (guided setup included on first launch):
  - **Accessibility** — required to position, resize, and focus stage windows.
  - **Screen Recording** — required to render live window thumbnails and smooth transitions.

---

## Quick Start (Build & Run)

```bash
git clone https://github.com/levilansing/side-stage.git
cd side-stage

# Build Release bundle (build/SideStage.app)
./scripts/build_app.sh

# Optional: install into /Applications/SideStage.app
# (recommended for persistent macOS TCC permissions & Launch at Login)
./scripts/build_app.sh --install

# Launch SideStage
./scripts/launch_app.sh
```

## Running Tests

```bash
CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test \
  --disable-sandbox \
  --cache-path /tmp/swiftpm-cache \
  -Xswiftc -module-cache-path -Xswiftc /tmp/swift-module-cache
```

---

## Architecture Overview

| Area | Key Files |
| --- | --- |
| **Core Orchestration** | `Sources/SideStage/App/StageCoordinator.swift`, `AppDelegate.swift` |
| **Models & Settings** | `Sources/SideStage/Models/StageModels.swift`, `AppSettings.swift`, `WindowFingerprint.swift` |
| **Layout & Geometry** | `Sources/SideStage/System/ScreenGeometry.swift` |
| **Window & OS Bridges** | `Sources/SideStage/System/AccessibilityBridge.swift`, `SkyLightBridge.swift`, `ThumbnailCaptureEngine.swift`, `DragSessionMonitor.swift` |
| **Liquid Glass UI** | `Sources/SideStage/UI/Rail/`, `UI/Composer/`, `UI/Stage/`, `UI/Panels/`, `UI/Settings/` |
| **Unit Tests** | `Tests/SideStageTests/SideStageCoreTests.swift` |

See [AGENTS.md](AGENTS.md) for detailed architecture invariants, performance rules, and contributor/agent guidelines.

---

## Contributing

Contributions, bug reports, and feature ideas are welcome! Please read [AGENTS.md](AGENTS.md) before making changes to WindowServer, Accessibility, or drag-tracking code, and make sure `swift test` passes with zero warnings before opening a pull request.

---

## License

SideStage is free software licensed under the **GNU General Public License v3.0 (GPL-3.0)**. See [LICENSE](LICENSE) for the full text.
