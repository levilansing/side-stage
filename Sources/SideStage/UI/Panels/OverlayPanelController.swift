import AppKit
import Observation
import QuartzCore
import SwiftUI

@MainActor
public final class OverlayPanelController {
    private let coordinator = StageCoordinator.shared
    public var onRequestOpenSettings: () -> Void = {}
    public var onRequestOpenGuidedTour: () -> Void = {}

    private var railPanels: [StageSide: FloatingGlassPanel] = [:]
    private var railResizeHandlePanels: [StageSide: FloatingGlassPanel] = [:]
    private var railAnimGeneration: [StageSide: UInt64] = [:]
    private var railIsDismissing: Set<StageSide> = []
    private var edgePullPanels: [StageSide: FloatingGlassPanel] = [:]
    private var boundaryHandlePanels: [StageSide: FloatingGlassPanel] = [:]
    private var splitDividerPanels: [UUID: FloatingGlassPanel] = [:]
    private var pinnedDividerPanels: [String: FloatingGlassPanel] = [:]
    private var composerPanels: [StageSide: FloatingGlassPanel] = [:]
    private var transitionPanel: FloatingGlassPanel?

    public init() {
        coordinator.interactivePanelWindowNumbersProvider = { [weak self] in
            self?.allInteractiveWindowNumbers() ?? []
        }
        coordinator.railPanelWindowIDProvider = { [weak self] side in
            guard let num = self?.railPanels[side]?.windowNumber, num > 0 else { return nil }
            return UInt32(num)
        }
        coordinator.onPanelsNeedSync = { [weak self] in
            self?.syncAllPanels()
        }
        coordinator.onSetRailPopoverKeyable = { [weak self] side, allow in
            guard let panel = self?.railPanels[side] else { return }
            panel.allowKeyForPopovers = allow
            if allow {
                panel.makeKey()
            } else if panel.isKeyWindow {
                panel.resignKey()
            }
        }
    }

    public func start() {
        setupPassThroughOverlays()
        syncAllPanels()
        startReactiveObservationLoop()
    }

    private func makePinnedHostingView<V: View>(_ rootView: V, size: NSSize) -> NSHostingView<V> {
        let hv = NSHostingView(rootView: rootView)
        hv.sizingOptions = []
        hv.frame = NSRect(origin: .zero, size: size)
        hv.autoresizingMask = [.width, .height]
        return hv
    }

    private func startReactiveObservationLoop() {
        withObservationTracking {
            _ = coordinator.dragMonitor.isDraggingWindow
            _ = coordinator.dragMonitor.composerTarget
            _ = coordinator.dragMonitor.peekingRailSide
            _ = coordinator.dragMonitor.activeEdgePull
            _ = coordinator.activeTransitions.isEmpty
            _ = coordinator.currentlyFocusedWindowID
            _ = coordinator.liveResizeStatusBadge
            _ = coordinator.activeSplitResizePreview
            _ = coordinator.activePinnedResizePreview
            _ = coordinator.isActivelyResizingRailSide
            _ = coordinator.isRailSpotlightElevated
            _ = coordinator.pinnedWindowsBySide
            _ = coordinator.activeManagedDisplayID
            _ = coordinator.settings.rightStageEnabled
            _ = coordinator.settings.leftStageEnabled
            _ = coordinator.settings.coupleDualStageWidths
            _ = coordinator.settings.rightRailCollapsed
            _ = coordinator.settings.leftRailCollapsed
            _ = coordinator.settings.rightThumbnailWidth
            _ = coordinator.settings.leftThumbnailWidth
            _ = coordinator.settings.hideThumbnailHeaders
            _ = coordinator.settings.rightStageWidthFraction
            _ = coordinator.settings.leftStageWidthFraction
            _ = coordinator.settings.windowGap
            _ = coordinator.settings.stageOuterMargin
            _ = coordinator.settings.railLayoutMode
            _ = coordinator.settings.railHighlightPulseCount
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.syncAllPanels()
                self.startReactiveObservationLoop()
            }
        }
    }

    private func setupPassThroughOverlays() {
        // Strictly bounded to `visibleFrame` (below menu bar!) so AntiBurn OLED Guard's Fullscreen Detector never triggers!
        let visAppKit = ScreenCoordinateConverter.cgToAppKit(coordinator.primaryVisibleDisplayCGRect)

        // 1. Transition Proxy Overlay — kept ordered OUT at idle so 0 GPU cost during normal window dragging!
        let trans = FloatingGlassPanel(
            frame: visAppKit,
            level: NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2),
            ignoresMouseEvents: true
        )
        trans.contentView = makePinnedHostingView(TransitionProxyOverlayView(), size: visAppKit.size)
        trans.setFrame(visAppKit, display: false)
        self.transitionPanel = trans

        // 2. Per-Stage Centered Square Mini-Stage Drop Zones (one per side, ordered OUT when not dragging!)
        for side in StageSide.allCases {
            let dropAppKit = ScreenCoordinateConverter.cgToAppKit(coordinator.dropZoneGeometry(for: side).panelGlobalCGRect)
            let comp = FloatingGlassPanel(
                frame: dropAppKit,
                level: .statusBar,
                ignoresMouseEvents: true
            )
            comp.contentView = makePinnedHostingView(StageDropComposerOverlayView(side: side), size: dropAppKit.size)
            comp.setFrame(dropAppKit, display: false)
            self.composerPanels[side] = comp
        }
    }

    public func syncAllPanels() {
        if coordinator.isViewingFullScreenSpace || !coordinator.isSideStageActiveForCurrentDisplays {
            if let trans = transitionPanel, trans.isVisible { trans.orderOut(nil) }
            for (_, comp) in composerPanels where comp.isVisible { comp.orderOut(nil) }
            for (_, rail) in railPanels where rail.isVisible { rail.orderOut(nil) }
            for (_, rHandle) in railResizeHandlePanels where rHandle.isVisible { rHandle.orderOut(nil) }
            for (_, sensor) in edgePullPanels where sensor.isVisible { sensor.orderOut(nil) }
            for (_, handle) in boundaryHandlePanels where handle.isVisible { handle.orderOut(nil) }
            for (splitID, div) in Array(splitDividerPanels) {
                div.orderOut(nil)
                splitDividerPanels.removeValue(forKey: splitID)
            }
            for (pinID, pDiv) in Array(pinnedDividerPanels) {
                pDiv.orderOut(nil)
                pinnedDividerPanels.removeValue(forKey: pinID)
            }
            return
        }

        let isDraggingWindow = coordinator.dragMonitor.isDraggingWindow
        let isActivelyResizingStageOrSplit = coordinator.liveResizeStatusBadge != nil
            || coordinator.activeSplitResizePreview != nil
            || coordinator.activePinnedResizePreview != nil
            || coordinator.isActivelyResizingRailSide != nil
        coordinator.captureEngine.isInteractiveGestureActive = isDraggingWindow || isActivelyResizingStageOrSplit
        let draggedOriginStageID = coordinator.dragMonitor.draggedOriginStageID
        let activePullSide = coordinator.dragMonitor.activeEdgePull?.side
        let dragTarget = coordinator.dragMonitor.composerTarget
        let isTargetingCrossStagePin: Bool = {
            guard isDraggingWindow, let op = dragTarget?.operation else { return false }
            if case .pinAcrossAllStages = op { return true }
            return false
        }()

        // 1. Transition / Stage, Split & Pinned Resize / Cross-Stage Pin Recommendation Overlay!
        let shouldShowTransition = !coordinator.activeTransitions.isEmpty
            || coordinator.liveResizeStatusBadge != nil
            || coordinator.activeSplitResizePreview != nil
            || coordinator.activePinnedResizePreview != nil
            || isTargetingCrossStagePin
        if let trans = transitionPanel {
            if shouldShowTransition {
                let visAppKit = ScreenCoordinateConverter.cgToAppKit(coordinator.primaryVisibleDisplayCGRect)
                if trans.frame != visAppKit {
                    trans.setFrame(visAppKit, display: true)
                }
                if !trans.isVisible {
                    trans.orderFrontRegardless()
                    trans.contentView?.layoutSubtreeIfNeeded()
                    trans.displayIfNeeded()
                }
            } else if trans.isVisible {
                trans.orderOut(nil)
            }
        }

        // 2. Per-Stage Centered Square Mini-Stage Drop Boxes (centered over each enabled stage while dragging!)
        //    Skip showing a stage's own drop box when pulling out its SOLE window OR while previewing full-stage Pin Split!
        for side in StageSide.allCases {
            guard let comp = composerPanels[side] else { continue }
            let activeOnSide = coordinator.activeStage(for: side)
            let isPullingOutSoleStageWindow = isDraggingWindow
                && draggedOriginStageID != nil
                && activeOnSide?.id == draggedOriginStageID
                && (activeOnSide?.slots.count ?? 0) <= 1
            let isPinPreviewingThisSide = isTargetingCrossStagePin && dragTarget?.side == side

            if isDraggingWindow && coordinator.settings.isSideEnabled(side) && !isPullingOutSoleStageWindow && !isPinPreviewingThisSide {
                let dropAppKit = ScreenCoordinateConverter.cgToAppKit(coordinator.dropZoneGeometry(for: side).panelGlobalCGRect)
                if comp.frame != dropAppKit {
                    comp.setFrame(dropAppKit, display: true)
                }
                if !comp.isVisible {
                    comp.orderFrontRegardless()
                }
            } else if comp.isVisible {
                comp.orderOut(nil)
            }
        }

        var wantedDividerIDs = Set<UUID>()
        var wantedPinnedDividerIDs = Set<String>()
        let coupledSplit = coordinator.settings.isFullSplitScreenActive

        for side in StageSide.allCases {
            let sideEnabled = coordinator.settings.isSideEnabled(side)
            let geom = coordinator.geometry(for: side)
            let isPullingThisSide = (activePullSide == side)
            let isTargetingThisRailDuringDrag = isDraggingWindow && dragTarget?.side == side && dragTarget?.isHoveringSidebarNewStage == true

            // A. Thumbnail Rail Panel:
            //    - Docked at rest: sits in `layer == 0` (`.normal`) ordered immediately `.above` the active stage's
            //      topmost window so background desktop windows never bury the rail while higher unstaged windows pass over it!
            //    - Pop-out (edge peek / pull / floating overlay mode / active sidebar drop preview / spotlight): sits ON TOP (`floating + 3`)!
            let shouldShowRail = (sideEnabled && geom.isRailCurrentlyVisible) || isPullingThisSide
            let forceFrontEmptyRail = coordinator.consumePendingEmptyStageRailFrontOrder(for: side)
            if shouldShowRail {
                let railAppKit = ScreenCoordinateConverter.cgToAppKit(geom.railCGRect)
                let hiddenAppKit = ScreenCoordinateConverter.cgToAppKit(geom.hiddenRailCGRect)
                let panel = ensureRailPanel(for: side, initialFrame: geom.isRailPeekingOverlay ? hiddenAppKit : railAppKit)
                panel.ignoresMouseEvents = isDraggingWindow

                let shouldFloatOnTop = geom.isRailPeekingOverlay
                    || isPullingThisSide
                    || coordinator.settings.railLayoutMode == .floatingOverlay
                    || isTargetingThisRailDuringDrag
                    || coordinator.isRailSpotlightElevated

                railAnimGeneration[side, default: 0] &+= 1
                let wasDismissing = railIsDismissing.remove(side) != nil

                if shouldFloatOnTop {
                    let desiredLevel = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 3)
                    let transitionedToFloat = !panel.isFloatingPanel || panel.level != desiredLevel
                    if !panel.isFloatingPanel {
                        panel.isFloatingPanel = true
                    }
                    if panel.level != desiredLevel {
                        panel.level = desiredLevel
                    }
                    if !panel.hasShadow {
                        panel.hasShadow = true
                        panel.invalidateShadow()
                    }

                    if geom.isRailPeekingOverlay && geom.isRailCollapsed && (!panel.isVisible || wasDismissing) {
                        if !panel.isVisible {
                            panel.setFrame(hiddenAppKit, display: false)
                            panel.alphaValue = 0.0
                            panel.orderFrontRegardless()
                            panel.contentView?.layoutSubtreeIfNeeded()
                        }
                        NSAnimationContext.runAnimationGroup({ ctx in
                            ctx.duration = 0.15
                            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                            panel.animator().setFrame(railAppKit, display: true)
                            panel.animator().alphaValue = 1.0
                        }, completionHandler: {
                            Task { @MainActor in
                                panel.invalidateShadow()
                            }
                        })
                    } else {
                        panel.alphaValue = 1.0
                        if panel.frame != railAppKit {
                            panel.setFrame(railAppKit, display: true)
                            panel.invalidateShadow()
                        }
                        if !panel.isVisible || transitionedToFloat {
                            panel.orderFrontRegardless()
                            panel.invalidateShadow()
                        }
                    }
                } else {
                    if panel.hasShadow {
                        panel.hasShadow = false
                    }
                    panel.alphaValue = 1.0
                    if panel.frame != railAppKit {
                        panel.setFrame(railAppKit, display: true)
                    }
                    orderDockedRailPanel(panel, for: side, forceFrontIfUnanchored: forceFrontEmptyRail)
                }
            } else if let panel = railPanels[side], panel.isVisible, !railIsDismissing.contains(side) {
                if sideEnabled && geom.isRailCollapsed {
                    railIsDismissing.insert(side)
                    railAnimGeneration[side, default: 0] &+= 1
                    let gen = railAnimGeneration[side]!
                    let hiddenAppKit = ScreenCoordinateConverter.cgToAppKit(geom.hiddenRailCGRect)
                    NSAnimationContext.runAnimationGroup({ ctx in
                        ctx.duration = 0.14
                        ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.32, 0.0, 0.67, 0.0)
                        panel.animator().setFrame(hiddenAppKit, display: true)
                        panel.animator().alphaValue = 0.0
                    }, completionHandler: { [weak self] in
                        Task { @MainActor [weak self] in
                            guard let self, self.railAnimGeneration[side] == gen else { return }
                            self.railIsDismissing.remove(side)
                            panel.orderOut(nil)
                            panel.alphaValue = 1.0
                        }
                    })
                } else {
                    panel.orderOut(nil)
                }
            }

            // B. Far-Edge Click-Drag Sensor Strip (when rail is hidden; yields during window drag!)
            let shouldEnableEdgeSensor = (!sideEnabled || !geom.isRailCurrentlyVisible) && !isDraggingWindow
            if shouldEnableEdgeSensor {
                let edgeCG = CGRect(
                    x: side == .right ? geom.fullDisplayCGRect.maxX - 3.0 : geom.fullDisplayCGRect.minX,
                    y: geom.edgePullSensorCGRect.minY,
                    width: 3.0,
                    height: geom.edgePullSensorCGRect.height
                )
                let edgeAppKit = ScreenCoordinateConverter.cgToAppKit(edgeCG)
                let sensor = ensureEdgePullPanel(for: side, initialFrame: edgeAppKit)
                sensor.ignoresMouseEvents = false
                if sensor.frame != edgeAppKit {
                    sensor.setFrame(edgeAppKit, display: false)
                }
                sensor.orderFrontRegardless()
            } else if let sensor = edgePullPanels[side], sensor.isVisible {
                sensor.orderOut(nil)
            }

            // B2. Dedicated Layer-0 Thumbnail Sidebar Resize Handle (ordered ABOVE stage windows so it NEVER gets
            //     trapped beneath stage windows even if an app clamps to a wide minWidth, while staying below higher desktop windows!)
            let shouldShowRailResizeHandle = sideEnabled && geom.isRailCurrentlyVisible && !isDraggingWindow && !isPullingThisSide
            if shouldShowRailResizeHandle {
                let rHandleAppKit = ScreenCoordinateConverter.cgToAppKit(geom.railResizeHandleCGRect)
                let rHandle = ensureRailResizeHandlePanel(for: side, initialFrame: rHandleAppKit)
                let isDraggingThisRail = (coordinator.isActivelyResizingRailSide == side)
                if rHandle.frame != rHandleAppKit {
                    rHandle.setFrame(rHandleAppKit, display: !isDraggingThisRail)
                }
                if !isDraggingThisRail {
                    let railFloats = geom.isRailPeekingOverlay
                        || coordinator.settings.railLayoutMode == .floatingOverlay
                        || coordinator.isRailSpotlightElevated
                    if railFloats {
                        let floatHandleLevel = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 4)
                        if !rHandle.isFloatingPanel { rHandle.isFloatingPanel = true }
                        if rHandle.level != floatHandleLevel { rHandle.level = floatHandleLevel }
                        if !rHandle.isVisible { rHandle.orderFrontRegardless() }
                    } else if let railPanel = railPanels[side],
                              railPanel.isVisible,
                              !railPanel.isFloatingPanel,
                              railPanel.level == .normal,
                              railPanel.windowNumber > 0 {
                        orderPanelImmediatelyAbove(rHandle, anchorWID: UInt32(railPanel.windowNumber))
                    } else {
                        orderResizeHandlePanel(rHandle, for: side, coupledSplit: false)
                    }
                    rHandle.invalidateCursorRects(for: rHandle.contentView!)
                }
            } else if let rHandle = railResizeHandlePanels[side], rHandle.isVisible {
                rHandle.orderOut(nil)
            }

            let activeStage = coordinator.activeStage(for: side)
            let resolvedLayout = coordinator.resolvedStageLayout(for: activeStage, side: side, geom: geom)

            // C. Stage Inner Boundary / Center Split-Screen Resize Handle
            // Ordered in `layer == 0` immediately above the active stage's highest window so higher unstaged windows
            // occlude both its visual pill/shadow and mouse hit-testing, while remaining grabbable whenever visible!
            let shouldShowBoundaryHandle = sideEnabled && !isDraggingWindow && !(coupledSplit && side == .left)
            if shouldShowBoundaryHandle {
                let handleAppKit = ScreenCoordinateConverter.cgToAppKit(resolvedLayout.effectiveStageBoundaryHandleCGRect)
                let hPanel = ensureBoundaryHandlePanel(for: side, initialFrame: handleAppKit)
                if hPanel.frame != handleAppKit {
                    hPanel.setFrame(handleAppKit, display: !isActivelyResizingStageOrSplit)
                }
                if !isActivelyResizingStageOrSplit {
                    orderResizeHandlePanel(hPanel, for: side, coupledSplit: coupledSplit)
                    hPanel.invalidateCursorRects(for: hPanel.contentView!)
                }
            } else if let hPanel = boundaryHandlePanels[side], hPanel.isVisible {
                hPanel.orderOut(nil)
            }

            // D. Cross-Stage Pinned Window Seam Dividers (Vertical height + Horizontal width!)
            if sideEnabled && !isDraggingWindow {
                for pDiv in resolvedLayout.pinnedDividers {
                    wantedPinnedDividerIDs.insert(pDiv.id)
                    let pDivAppKit = ScreenCoordinateConverter.cgToAppKit(pDiv.handleFrame)
                    let isDraggingThisPinDiv = (coordinator.activePinnedResizePreview?.side == pDiv.side
                        && coordinator.activePinnedResizePreview?.axis == pDiv.axis)
                    let pPanel = ensurePinnedDividerPanel(divider: pDiv, initialFrame: pDivAppKit)
                    if pPanel.frame != pDivAppKit {
                        if !isDraggingThisPinDiv && pPanel.frame.size != pDivAppKit.size {
                            pPanel.contentView = makePinnedHostingView(
                                PinnedDividerHandleView(divider: pDiv),
                                size: pDivAppKit.size
                            )
                        }
                        pPanel.setFrame(pDivAppKit, display: !isDraggingThisPinDiv)
                    }
                    if !isActivelyResizingStageOrSplit {
                        orderResizeHandlePanel(pPanel, for: side, coupledSplit: false)
                    }
                }
            }

            // E. Internal Split Divider Handles for Active Multi-Window Stage (works even when gap == 0!)
            if sideEnabled,
               !isDraggingWindow,
               let activeStage,
               activeStage.liveSlots.count >= 2 {
                for div in resolvedLayout.stageSplitDividers {
                    wantedDividerIDs.insert(div.splitID)
                    let divAppKit = ScreenCoordinateConverter.cgToAppKit(div.handleFrame)
                    let isDraggingThisSplit = (coordinator.activeSplitResizePreview?.splitID == div.splitID)
                    let dPanel = ensureSplitDividerPanel(stageID: activeStage.id, divider: div, initialFrame: divAppKit)
                    if dPanel.frame != divAppKit {
                        if !isDraggingThisSplit && dPanel.frame.size != divAppKit.size {
                            dPanel.contentView = makePinnedHostingView(
                                SplitDividerHandleView(stageID: activeStage.id, divider: div),
                                size: divAppKit.size
                            )
                        }
                        dPanel.setFrame(divAppKit, display: !isDraggingThisSplit)
                    }
                    if !isActivelyResizingStageOrSplit {
                        orderResizeHandlePanel(dPanel, for: side, coupledSplit: false)
                    }
                }
            }
        }

        for (splitID, panel) in Array(splitDividerPanels) where !wantedDividerIDs.contains(splitID) {
            panel.orderOut(nil)
            splitDividerPanels.removeValue(forKey: splitID)
        }
        for (pinID, panel) in Array(pinnedDividerPanels) where !wantedPinnedDividerIDs.contains(pinID) {
            panel.orderOut(nil)
            pinnedDividerPanels.removeValue(forKey: pinID)
        }
    }

    private func ensureRailPanel(for side: StageSide, initialFrame: NSRect) -> FloatingGlassPanel {
        if let existing = railPanels[side] {
            return existing
        }
        let panel = FloatingGlassPanel(
            frame: initialFrame,
            level: .normal,
            ignoresMouseEvents: false,
            allowKey: false
        )
        let openSettings = self.onRequestOpenSettings
        let openTour = self.onRequestOpenGuidedTour
        panel.contentView = makePinnedHostingView(
            StageRailView(side: side, onOpenSettings: openSettings, onOpenGuidedTour: openTour),
            size: initialFrame.size
        )
        panel.setFrame(initialFrame, display: true)
        railPanels[side] = panel
        return panel
    }

    private func orderPanelImmediatelyAbove(_ panel: FloatingGlassPanel, anchorWID: UInt32) {
        if panel.isFloatingPanel {
            panel.isFloatingPanel = false
        }
        if panel.level != .normal {
            panel.level = .normal
        }
        panel.order(.above, relativeTo: Int(anchorWID))
        if panel.windowNumber > 0 {
            _ = SkyLightBridge.shared.orderWindowAbove(UInt32(panel.windowNumber), relativeTo: anchorWID)
        }
    }

    private func orderDockedRailPanel(
        _ panel: FloatingGlassPanel,
        for side: StageSide,
        forceFrontIfUnanchored: Bool
    ) {
        let wasFloating = panel.isFloatingPanel || panel.level != .normal
        if panel.isFloatingPanel {
            panel.isFloatingPanel = false
        }
        if panel.level != .normal {
            panel.level = .normal
        }
        if let anchorWID = coordinator.topmostVisibleStageWindowID(for: side, includeOtherSideIfCoupled: true) {
            panel.order(.above, relativeTo: Int(anchorWID))
            if panel.windowNumber > 0 {
                _ = SkyLightBridge.shared.orderWindowAbove(UInt32(panel.windowNumber), relativeTo: anchorWID)
            }
        } else if !panel.isVisible || wasFloating || forceFrontIfUnanchored {
            panel.orderFrontRegardless()
        }
    }

    private func ensureEdgePullPanel(for side: StageSide, initialFrame: NSRect) -> FloatingGlassPanel {
        if let existing = edgePullPanels[side] {
            return existing
        }
        let panel = FloatingGlassPanel(
            frame: initialFrame,
            level: .floating,
            ignoresMouseEvents: false
        )
        panel.contentView = makePinnedHostingView(
            Color.white.opacity(0.004)
                .help("Touch edge to peek \(side.displayName) · Click & drag inward to dock"),
            size: initialFrame.size
        )
        panel.setFrame(initialFrame, display: false)
        edgePullPanels[side] = panel
        return panel
    }

    private func orderResizeHandlePanel(
        _ panel: FloatingGlassPanel,
        for side: StageSide,
        coupledSplit: Bool
    ) {
        if let anchorWID = coordinator.topmostVisibleStageWindowID(for: side, includeOtherSideIfCoupled: coupledSplit) {
            if panel.isFloatingPanel {
                panel.isFloatingPanel = false
            }
            if panel.level != .normal {
                panel.level = .normal
            }
            panel.order(.above, relativeTo: Int(anchorWID))
            if panel.windowNumber > 0 {
                _ = SkyLightBridge.shared.orderWindowAbove(UInt32(panel.windowNumber), relativeTo: anchorWID)
            }
        } else {
            let underDesktopWindowsLevel = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
            if panel.isFloatingPanel {
                panel.isFloatingPanel = false
            }
            if panel.level != underDesktopWindowsLevel {
                panel.level = underDesktopWindowsLevel
            }
            if !panel.isVisible {
                panel.orderFrontRegardless()
            }
        }
    }

    private func ensureBoundaryHandlePanel(for side: StageSide, initialFrame: NSRect) -> FloatingGlassPanel {
        if let existing = boundaryHandlePanels[side] {
            return existing
        }
        let panel = FloatingGlassPanel(
            frame: initialFrame,
            level: .normal,
            ignoresMouseEvents: false
        )
        panel.contentView = makePinnedHostingView(
            StageBoundaryHandleView(side: side),
            size: initialFrame.size
        )
        panel.setFrame(initialFrame, display: true)
        boundaryHandlePanels[side] = panel
        return panel
    }

    private func ensureSplitDividerPanel(stageID: UUID, divider: SplitDividerGeometry, initialFrame: NSRect) -> FloatingGlassPanel {
        if let existing = splitDividerPanels[divider.splitID] {
            return existing
        }
        let panel = FloatingGlassPanel(
            frame: initialFrame,
            level: .normal,
            ignoresMouseEvents: false
        )
        panel.contentView = makePinnedHostingView(
            SplitDividerHandleView(stageID: stageID, divider: divider),
            size: initialFrame.size
        )
        panel.setFrame(initialFrame, display: true)
        splitDividerPanels[divider.splitID] = panel
        return panel
    }

    private func ensureRailResizeHandlePanel(for side: StageSide, initialFrame: NSRect) -> FloatingGlassPanel {
        if let existing = railResizeHandlePanels[side] {
            return existing
        }
        let panel = FloatingGlassPanel(
            frame: initialFrame,
            level: .normal,
            ignoresMouseEvents: false
        )
        panel.contentView = makePinnedHostingView(
            RailResizeHandleView(side: side),
            size: initialFrame.size
        )
        panel.setFrame(initialFrame, display: true)
        railResizeHandlePanels[side] = panel
        return panel
    }

    private func ensurePinnedDividerPanel(divider: PinnedDividerGeometry, initialFrame: NSRect) -> FloatingGlassPanel {
        if let existing = pinnedDividerPanels[divider.id] {
            return existing
        }
        let panel = FloatingGlassPanel(
            frame: initialFrame,
            level: .normal,
            ignoresMouseEvents: false
        )
        panel.contentView = makePinnedHostingView(
            PinnedDividerHandleView(divider: divider),
            size: initialFrame.size
        )
        panel.setFrame(initialFrame, display: true)
        pinnedDividerPanels[divider.id] = panel
        return panel
    }

    public func allInteractiveWindowNumbers() -> Set<Int> {
        var nums = Set<Int>()
        for (_, p) in railPanels { nums.insert(p.windowNumber) }
        for (_, p) in railResizeHandlePanels { nums.insert(p.windowNumber) }
        for (_, p) in boundaryHandlePanels { nums.insert(p.windowNumber) }
        for (_, p) in splitDividerPanels { nums.insert(p.windowNumber) }
        for (_, p) in pinnedDividerPanels { nums.insert(p.windowNumber) }
        for (_, p) in edgePullPanels { nums.insert(p.windowNumber) }
        return nums
    }
}
