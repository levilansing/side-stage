# AGENTS.md — SideStage Repository & Engineering Guide

This document describes the architecture, strict macOS performance/compositor invariants, and build/test workflows for human contributors and AI coding agents working on **SideStage**.

---

## Project Overview

- **Product:** SideStage (`com.levilansing.sidestage`), a native Swift 6 / SwiftUI / AppKit macOS 26+ virtual stage manager.
- **Packaging:** Swift Package Manager (`Package.swift`) assembled into `build/SideStage.app` via `./scripts/build_app.sh`.
- **Persistence:** Workspace state, pinned stages, cross-stage pinned windows, and per-monitor profiles are persisted in `~/Library/Application Support/SideStage/workspace-state.json` via `PersistenceStore.swift`.

---

## Build, Test & Launch Commands

Always pass `/tmp` cache paths so SwiftPM and Clang module caches work cleanly in sandboxed or restricted environments:

```bash
# Run full unit test suite (Swift Testing)
CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test \
  --disable-sandbox \
  --cache-path /tmp/swiftpm-cache \
  -Xswiftc -module-cache-path -Xswiftc /tmp/swift-module-cache

# Build Release bundle -> build/SideStage.app
./scripts/build_app.sh

# Build & install into /Applications/SideStage.app
./scripts/build_app.sh --install
```

After rebuilding, relaunch with `/usr/bin/open build/SideStage.app` (never leave an app process spawned inside a short-lived background shell that terminates its process group on exit).

---

## Directory & Module Map

- `Sources/SideStage/App/`
  - `SideStageApp.swift` — App entry point (`NSApplicationDelegateAdaptor`).
  - `AppDelegate.swift` — Menu bar `NSStatusItem` (including per-monitor quick toggles), Settings & Guided Tour windows, dynamic `.regular`/`.accessory` Dock policy, crash/termination safety handlers.
  - `StageCoordinator.swift` — `@MainActor @Observable` central state machine: stage CRUD, switching, cross-stage pinned windows, per-monitor profile switching & disabled-monitor window reorganization, `LiveResizeExecutor` (~35fps off-main AX resizing), startup window reconciliation, and off-screen rescue.
- `Sources/SideStage/Models/`
  - `StageModels.swift` — `Stage`, `WindowSlot`, `StageLayoutNode` (recursive binary split tree), `CrossStagePinnedWindow`, `LayoutDropOperation`, `SplitDividerGeometry`, `PinnedDividerGeometry`.
  - `AppSettings.swift` — `AppSettings`, `PersistedSettingsPayload`, `MonitorDisplayProfile`, `DisabledMonitorWindowBehavior`.
  - `WindowFingerprint.swift` — Multi-window app & browser URL/tab matching across restarts.
- `Sources/SideStage/System/`
  - `ScreenGeometry.swift` — Pure math & layout engines (all unit-tested): `ScreenCoordinateConverter`, `StageSideGeometry`, `StageSideDropZoneGeometry`, `ThumbnailDeckLayout` (sub-pixel overflow easing), `CrossStagePinLayout` (vertical + horizontal pinned split & L-complement tiling), `ComposerSpatialHitTester`, `MonitorDisplayIdentity`, and `MonitorSwitchWindowLayout`.
  - `AccessibilityBridge.swift` — AXUIElement wrappers, `AXObserver` lifecycle events, multi-candidate `CGWindowList` hit-testing, `prepareLiveResizeItems` / `applyPreparedWindowFramesOffMain`, right-edge rail clamping (`maxAllowedX`).
  - `SkyLightBridge.swift` — Private SkyLight bindings (`SLSHWCaptureWindowList`, `SLSSetWindowAlpha`, `SLSSetWindowTransform`, `SLSOrderWindow`, `_SLPSSetFrontProcessWithOptions`) and crash-recovery parked journal.
  - `DragSessionMonitor.swift` — Global/local mouse drag & screen-edge peek monitor, centered drop-box hit-testing, and top/bottom cross-stage pin detection.
  - `ThumbnailCaptureEngine.swift` — Event-driven GPU backing-store thumbnail capture and caching.
  - `PersistenceStore.swift` — Debounced atomic JSON persistence and `SMAppService` / LaunchAgent login item sync.
- `Sources/SideStage/UI/`
  - `Panels/OverlayPanelController.swift` & `FloatingPanel.swift` — Non-activating `NSPanel` lifecycle and z-ordering.
  - `Rail/StageRailView.swift` & `StageThumbnailCardView.swift` — Liquid Glass stage sidebar, continuous sub-pixel overflow deck, headerless hover-only controls, cross-stage pinned banner.
  - `Composer/StageDropComposerView.swift` & `LayoutVectorIcons.swift` — Per-stage centered mini-stage drop boxes.
  - `Stage/ActiveStageHandlesView.swift` & `TransitionProxyOverlayView.swift` — Layer-0 resize handles (stage boundary, rail width, internal splits, pinned seams) and GPU transition / split-preview overlays.
  - `Settings/SettingsView.swift` & `OnboardingWindowView.swift` — Grouped Settings UI (including **Displays & Monitors**) and Guided Permissions Tour.

---

## Critical Performance & macOS Invariants (Do Not Break)

1. **Never subscribe to `kAXWindowMovedNotification` in `AXObserver`:**
   - Firing cross-process AX IPC at 120Hz during window drags causes severe system-wide drag choppiness (~2 FPS).
   - Window move detection uses zero-AX-IPC `CGWindowListCopyWindowInfo` polling in `DragSessionMonitor` plus a single `leftMouseUp` bounds verification (`verifyActiveStagedWindowsDidNotMoveOutOnMouseUp`).
2. **Never call `CGWindowListCreateImage` or `SLSHWCaptureWindowList` on hidden or `alpha <= 0.15` windows:**
   - On macOS 26/27, capturing `Cmd+H` hidden or veiled (`alpha == 0`) windows hits a ~110ms `ScreenCaptureKit` proxy semaphore timeout per window. Always pre-check on-screen `kCGWindowIsOnscreen` and `kCGWindowAlpha > 0.15` via `CGWindowListCopyWindowInfo`.
3. **Never use persistent per-window `SCStream` sessions for thumbnails:**
   - Persistent `SCStream` triggers macOS's purple Window Sharing titlebar pill and alters traffic-light behavior.
4. **Never set `kAXFrontmostAttribute = true` unconditionally when focusing a single window:**
   - Prefer `SkyLightBridge.focusWindowProcess` (`kCPSUserGenerated = 0x200`) + `kAXRaiseAction` so focusing one window of a multi-window app (e.g. Safari, Teams) does not pull unstaged secondary windows above desktop windows.
5. **Preserve z-order layering:**
   - Docked `railPanels` sit in `layer = 0` (`NSWindow.Level.normal`) ordered immediately `.above` `topmostVisibleStageWindowID` so foreground unstaged desktop windows pass over stage thumbnails while background desktop windows behind the active stage never bury the stage rail.
   - Pop-out/peeking/spotlighted rails sit at `floating + 3`.
   - Resize handles (`boundaryHandlePanels`, `splitDividerPanels`, `pinnedDividerPanels`, docked `railResizeHandlePanels`) sit in `layer = 0` ordered `.above` `topmostVisibleStageWindowID` (or `.above` `railPanels` for `railResizeHandlePanels`) — above stage windows so they are never buried, and below higher unstaged desktop windows.
   - `transitionPanel` must stay strictly bounded to `primaryVisibleDisplayCGRect` (below the menu bar) and ordered out when idle.
6. **Keep pure geometry & layout math testable:**
   - All geometry, easing curves, split trees, cross-stage pin L-complements, and monitor-switch window placement logic must live in pure functions in `ScreenGeometry.swift` / `StageModels.swift` with unit test coverage in `Tests/SideStageTests/SideStageCoreTests.swift`.
7. **Preserve saved stages when SideStage is disabled on a monitor:**
   - When `isSideStageActiveForCurrentDisplays == false`, all overlay panels must order out, `DragSessionMonitor` and auto-switch/manual-resize handlers must stand down, and windows must never be detached from their saved stages.
