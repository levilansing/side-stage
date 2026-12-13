import AppKit
import CoreGraphics
import Foundation
import Observation

public struct ComposerHoverTarget: Equatable, Sendable {
    public var side: StageSide
    /// `nil` means creating a brand-new Stage on `side`.
    public var targetStageID: UUID?
    public var operation: LayoutDropOperation
    public var isHoveringSidebarNewStage: Bool
    public var lockedByPresetIcon: Bool

    public init(
        side: StageSide,
        targetStageID: UUID?,
        operation: LayoutDropOperation,
        isHoveringSidebarNewStage: Bool = false,
        lockedByPresetIcon: Bool = false
    ) {
        self.side = side
        self.targetStageID = targetStageID
        self.operation = operation
        self.isHoveringSidebarNewStage = isHoveringSidebarNewStage
        self.lockedByPresetIcon = lockedByPresetIcon
    }
}

public struct WindowDragSession: Equatable, Sendable {
    public let windowID: UInt32
    public let ownerPID: Int32
    public let bundleIdentifier: String
    public let appName: String
    public let windowTitle: String
    public let initialWindowFrame: CGRect
    public let initialCursorCGPoint: CGPoint
    public var currentCursorCGPoint: CGPoint
    public var originStageID: UUID?
    public var originSlotID: UUID?
    public var originSide: StageSide?
    public var originPinnedSide: StageSide?
    public var originPinnedEdge: PinnedStageEdge?
    public var hasLeftOriginTopPinZone: Bool = false
    /// When dragging an already-staged window whose titlebar started right inside the centered drop box
    /// (e.g. the bottom pane of a 50/50 vertical split), require leaving the drop box first so a 1-inch move detaches cleanly!
    public var mustExitDropBoxSideBeforeTargeting: StageSide?

    public init(
        windowID: UInt32,
        ownerPID: Int32,
        bundleIdentifier: String,
        appName: String,
        windowTitle: String,
        initialWindowFrame: CGRect,
        initialCursorCGPoint: CGPoint? = nil,
        currentCursorCGPoint: CGPoint,
        originStageID: UUID? = nil,
        originSlotID: UUID? = nil,
        originSide: StageSide? = nil,
        originPinnedSide: StageSide? = nil,
        originPinnedEdge: PinnedStageEdge? = nil,
        hasLeftOriginTopPinZone: Bool = false,
        mustExitDropBoxSideBeforeTargeting: StageSide? = nil
    ) {
        self.windowID = windowID
        self.ownerPID = ownerPID
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.windowTitle = windowTitle
        self.initialWindowFrame = initialWindowFrame
        self.initialCursorCGPoint = initialCursorCGPoint ?? currentCursorCGPoint
        self.currentCursorCGPoint = currentCursorCGPoint
        self.originStageID = originStageID
        self.originSlotID = originSlotID
        self.originSide = originSide
        self.originPinnedSide = originPinnedSide
        self.originPinnedEdge = originPinnedEdge
        self.hasLeftOriginTopPinZone = hasLeftOriginTopPinZone
        self.mustExitDropBoxSideBeforeTargeting = mustExitDropBoxSideBeforeTargeting
    }
}

public struct EdgePullState: Equatable, Sendable {
    public let side: StageSide
    public var startCGPoint: CGPoint
    public var currentCGPoint: CGPoint
    public var progress: CGFloat // 0.0 ... 1.0
}

@MainActor
@Observable
public final class DragSessionMonitor {
    // Low-frequency observable states ONLY — never mutated per-pixel on mouse move so window dragging stays 120Hz butter-smooth!
    public private(set) var isDraggingWindow: Bool = false
    public private(set) var draggedAppName: String = ""
    public private(set) var draggedBundleID: String = ""
    public private(set) var draggedWindowID: UInt32?
    public private(set) var draggedInitialWindowFrame: CGRect = .zero
    public private(set) var draggedOriginStageID: UUID?
    public private(set) var draggedOriginSlotID: UUID?
    public private(set) var draggedOriginPinnedSide: StageSide?
    public private(set) var composerTarget: ComposerHoverTarget?
    public private(set) var isDetachingFromOriginStage: Bool = false

    /// Non-nil when an auto-hidden/collapsed sidebar is popped up as a floating overlay via screen-edge touch/push!
    public private(set) var peekingRailSide: StageSide?
    public private(set) var activeEdgePull: EdgePullState?

    // Geometry & lookup closures supplied by `StageCoordinator`
    @ObservationIgnored
    public var isSideStageActiveProvider: () -> Bool = { true }
    @ObservationIgnored
    public var ownInteractiveWindowNumbers: () -> Set<Int> = { [] }
    @ObservationIgnored
    public var lookupOriginStageForWindow: (UInt32) -> (stageID: UUID, slotID: UUID, side: StageSide)? = { _ in nil }
    @ObservationIgnored
    public var lookupPinnedWindow: (UInt32) -> (side: StageSide, edge: PinnedStageEdge)? = { _ in nil }
    @ObservationIgnored
    public var activeGeometriesProvider: () -> [StageSide: StageSideGeometry] = { [:] }
    @ObservationIgnored
    public var allScreenEdgeGeometriesProvider: () -> [StageSide: StageSideGeometry] = { [:] }
    @ObservationIgnored
    public var dropZoneGeometriesProvider: () -> [StageSide: StageSideDropZoneGeometry] = { [:] }
    @ObservationIgnored
    public var activeStageProvider: (StageSide) -> Stage? = { _ in nil }
    @ObservationIgnored
    public var stageByIDProvider: (UUID) -> Stage? = { _ in nil }
    @ObservationIgnored
    public var railHitTester: (CGPoint) -> (side: StageSide, stageID: UUID?)? = { _ in nil }
    @ObservationIgnored
    public var canEdgePeekForSide: (StageSide) -> Bool = { _ in false }
    @ObservationIgnored
    public var canKeepEdgePeekOpenForSide: (StageSide) -> Bool = { _ in false }

    // Callbacks
    @ObservationIgnored
    public var onWindowDragStarted: ((WindowDragSession) -> Void)?
    @ObservationIgnored
    public var onCommitDrop: ((WindowDragSession, ComposerHoverTarget) -> Void)?
    @ObservationIgnored
    public var onCommitDetachFromStage: ((UUID, UUID, UInt32, Int32) -> Void)?
    @ObservationIgnored
    public var onCommitDetachPinnedWindow: ((StageSide, UInt32, Int32) -> Void)?
    @ObservationIgnored
    public var onEdgePullCompleted: ((StageSide, Bool) -> Void)?
    @ObservationIgnored
    public var onUserClickedOutsidePanels: (() -> Void)?
    @ObservationIgnored
    public var onMouseUpVerifyStagedWindowPositions: (() -> Void)?

    // High-frequency internal tracking (STRICTLY @ObservationIgnored!)
    @ObservationIgnored
    private var globalMonitors: [Any] = []
    @ObservationIgnored
    private var localMonitors: [Any] = []
    @ObservationIgnored
    private var internalSession: WindowDragSession?

    private struct PendingMouseDown {
        let mouseCG: CGPoint
        var candidates: [(windowID: UInt32, ownerPID: Int32, initialBounds: CGRect)] = []
        var lastProbeTime: CFAbsoluteTime = 0
        var probeAttempts: Int = 0
    }

    public struct ExternalClickContext: Sendable {
        public let time: CFAbsoluteTime
        public let windowID: UInt32?
        public let ownerPID: Int32?
        public let ownerBundleID: String
        public let layer: Int
    }

    @ObservationIgnored
    public private(set) var lastExternalMouseDown: ExternalClickContext?

    @ObservationIgnored
    private var pendingDown: PendingMouseDown?

    // Edge push / dwell tracking for auto-hide sidebar pop-up
    @ObservationIgnored
    private var edgePushAccumulatorSide: StageSide?
    @ObservationIgnored
    private var edgePushAccumulatorAmount: CGFloat = 0.0
    @ObservationIgnored
    private var edgeDwellTask: Task<Void, Never>?
    @ObservationIgnored
    private var edgePeekDismissTask: Task<Void, Never>?

    public init() {}

    public func dismissEdgePeek() {
        edgePeekDismissTask?.cancel()
        edgeDwellTask?.cancel()
        if peekingRailSide != nil {
            peekingRailSide = nil
        }
    }

    public func start() {
        stop()

        let dragMask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        if let gm = NSEvent.addGlobalMonitorForEvents(matching: dragMask, handler: { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleDragEvent(event, isLocal: false)
            }
        }) {
            globalMonitors.append(gm)
        }

        if let lm = NSEvent.addLocalMonitorForEvents(matching: dragMask, handler: { [weak self] event in
            self?.handleDragEvent(event, isLocal: true)
            return event
        }) {
            localMonitors.append(lm)
        }

        let moveMask: NSEvent.EventTypeMask = [.mouseMoved]
        if let moveGM = NSEvent.addGlobalMonitorForEvents(matching: moveMask, handler: { [weak self] event in
            let dx = event.deltaX
            Task { @MainActor [weak self] in
                self?.handleMouseMoved(deltaX: dx)
            }
        }) {
            globalMonitors.append(moveGM)
        }

        if let moveLM = NSEvent.addLocalMonitorForEvents(matching: moveMask, handler: { [weak self] event in
            self?.handleMouseMoved(deltaX: event.deltaX)
            return event
        }) {
            localMonitors.append(moveLM)
        }
    }

    public func stop() {
        for gm in globalMonitors {
            NSEvent.removeMonitor(gm)
        }
        globalMonitors.removeAll()
        for lm in localMonitors {
            NSEvent.removeMonitor(lm)
        }
        localMonitors.removeAll()
        edgeDwellTask?.cancel()
        edgePeekDismissTask?.cancel()
        resetDragState()
        activeEdgePull = nil
        peekingRailSide = nil
    }

    private func resetDragState() {
        internalSession = nil
        pendingDown = nil
        if isDraggingWindow { isDraggingWindow = false }
        if composerTarget != nil { composerTarget = nil }
        if isDetachingFromOriginStage { isDetachingFromOriginStage = false }
        if draggedWindowID != nil { draggedWindowID = nil }
        if draggedInitialWindowFrame != .zero { draggedInitialWindowFrame = .zero }
        if draggedOriginStageID != nil { draggedOriginStageID = nil }
        if draggedOriginSlotID != nil { draggedOriginSlotID = nil }
        if draggedOriginPinnedSide != nil { draggedOriginPinnedSide = nil }
    }

    // MARK: - Screen Edge Push / Touch Auto-Pop-Up Detection

    private func handleMouseMoved(deltaX: CGFloat) {
        guard isSideStageActiveProvider() else {
            dismissEdgePeek()
            return
        }
        guard !isDraggingWindow, activeEdgePull == nil, NSEvent.pressedMouseButtons == 0 else { return }

        let mouseCG = ScreenCoordinateConverter.appKitPointToCG(NSEvent.mouseLocation)
        let edgeGeoms = allScreenEdgeGeometriesProvider()

        // 1. If a sidebar is currently popped up as an overlay, keep it open while cursor stays near it!
        if let activePeek = peekingRailSide {
            if !canKeepEdgePeekOpenForSide(activePeek) {
                peekingRailSide = nil
                return
            }
            if let geom = edgeGeoms[activePeek] {
                let keepOpenZone = geom.railCGRect.insetBy(dx: -10.0, dy: -12.0)
                if keepOpenZone.contains(mouseCG) {
                    edgePeekDismissTask?.cancel()
                    edgePeekDismissTask = nil
                } else if edgePeekDismissTask == nil {
                    edgePeekDismissTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .milliseconds(85))
                        guard !Task.isCancelled, let self else { return }
                        let nowCG = ScreenCoordinateConverter.appKitPointToCG(NSEvent.mouseLocation)
                        if let currentPeek = self.peekingRailSide,
                           let g = self.allScreenEdgeGeometriesProvider()[currentPeek],
                           !g.railCGRect.insetBy(dx: -10.0, dy: -12.0).contains(nowCG) {
                            self.peekingRailSide = nil
                        }
                        self.edgePeekDismissTask = nil
                    }
                }
            }
            return
        }

        // 2. Otherwise check if cursor is touching/pushing against a screen edge (pure math first -> zero IPC across screen!)
        var touchingSide: StageSide?
        for (side, geom) in edgeGeoms {
            let validY = mouseCG.y >= geom.visibleDisplayCGRect.minY + 32.0 && mouseCG.y <= geom.visibleDisplayCGRect.maxY - 32.0
            guard validY else { continue }
            let atLeft = (side == .left && mouseCG.x <= geom.fullDisplayCGRect.minX + 2.0)
            let atRight = (side == .right && mouseCG.x >= geom.fullDisplayCGRect.maxX - 2.0)
            if (atLeft || atRight) && canEdgePeekForSide(side) {
                touchingSide = side
                break
            }
        }

        guard let side = touchingSide else {
            edgePushAccumulatorSide = nil
            edgePushAccumulatorAmount = 0.0
            edgeDwellTask?.cancel()
            edgeDwellTask = nil
            return
        }

        if edgePushAccumulatorSide != side {
            edgePushAccumulatorSide = side
            edgePushAccumulatorAmount = 0.0
            edgeDwellTask?.cancel()
            edgeDwellTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(75))
                guard !Task.isCancelled, let self, !self.isDraggingWindow else { return }
                if self.edgePushAccumulatorSide == side && self.canEdgePeekForSide(side) {
                    self.peekingRailSide = side
                }
            }
        }

        // Pushing "through" the edge (`deltaX < 0` on left edge, `deltaX > 0` on right edge) pops it up immediately!
        let outwardPush: CGFloat = (side == .left) ? max(0.0, -deltaX) : max(0.0, deltaX)
        edgePushAccumulatorAmount += outwardPush
        if edgePushAccumulatorAmount >= 5.0 {
            edgeDwellTask?.cancel()
            edgeDwellTask = nil
            peekingRailSide = side
        }
    }

    // MARK: - Window Drag & Far-Edge Pull Dispatch

    private func handleDragEvent(_ event: NSEvent, isLocal: Bool) {
        guard isSideStageActiveProvider() else {
            if internalSession != nil || pendingDown != nil || isDraggingWindow || activeEdgePull != nil {
                resetDragState()
                activeEdgePull = nil
            }
            return
        }
        let mouseCG = ScreenCoordinateConverter.appKitPointToCG(NSEvent.mouseLocation)

        switch event.type {
        case .leftMouseDown:
            handleMouseDown(event: event, isLocal: isLocal, mouseCG: mouseCG)
        case .leftMouseDragged:
            handleMouseDragged(mouseCG: mouseCG)
        case .leftMouseUp:
            handleMouseUp(mouseCG: mouseCG)
        default:
            break
        }
    }

    private func handleMouseDown(event: NSEvent, isLocal: Bool, mouseCG: CGPoint) {
        resetDragState()
        activeEdgePull = nil

        // 1. Check Far-Most Screen Edge Click-and-Drag Pull (Left or Right outermost 5pt strip)
        let edgeGeoms = allScreenEdgeGeometriesProvider()
        for (side, geom) in edgeGeoms {
            // Only start an edge-pull if the rail is currently hidden (not docked or peeking)
            if !geom.isRailCurrentlyVisible && geom.edgePullSensorCGRect.insetBy(dx: -2.0, dy: 0).contains(mouseCG) {
                activeEdgePull = EdgePullState(
                    side: side,
                    startCGPoint: mouseCG,
                    currentCGPoint: mouseCG,
                    progress: 0.0
                )
                return
            }
        }

        // Ignore clicks inside our own SideStage interactive panels (Rail, Settings, Resize handles)
        if isLocal, let winNum = event.window?.windowNumber, ownInteractiveWindowNumbers().contains(winNum) {
            return
        }

        // Dismiss floating edge peek if clicking outside the rail
        if let peek = peekingRailSide, let geom = edgeGeoms[peek], !geom.railCGRect.contains(mouseCG) {
            peekingRailSide = nil
        }

        // Notify coordinator so clicking between windows in a split stage updates active focus dimming immediately!
        onUserClickedOutsidePanels?()

        // Capture true pre-move window bounds & click target AT `mouseDown` (`t = 0ms`, ~0.12ms CGWindowList read)
        // so even a 1-inch or downward titlebar drag is detected immediately on the first drag tick AND so
        // clicking unstaged windows / Teams Call PiPs never falsely triggers an inactive-stage switch!
        let excludedPanelWIDs = Set(ownInteractiveWindowNumbers().compactMap { $0 > 0 ? UInt32($0) : nil })
        let snap = AccessibilityBridge.shared.snapshotWindowsUnderPoint(
            cgPoint: mouseCG,
            excludingWindowIDs: excludedPanelWIDs
        )
        if let anyTopHit = snap.topVisible {
            lastExternalMouseDown = ExternalClickContext(
                time: CFAbsoluteTimeGetCurrent(),
                windowID: anyTopHit.windowID,
                ownerPID: anyTopHit.ownerPID,
                ownerBundleID: anyTopHit.ownerBundleID,
                layer: anyTopHit.layer
            )
        } else {
            lastExternalMouseDown = ExternalClickContext(
                time: CFAbsoluteTimeGetCurrent(),
                windowID: nil,
                ownerPID: nil,
                ownerBundleID: "",
                layer: 0
            )
        }

        let stdHits = snap.standardCandidates.map {
            (windowID: $0.windowID, ownerPID: $0.ownerPID, initialBounds: $0.bounds)
        }
        pendingDown = PendingMouseDown(
            mouseCG: mouseCG,
            candidates: stdHits
        )
    }

    private func handleMouseDragged(mouseCG: CGPoint) {
        // 1. Handle Far-Edge Pull Gesture
        if var pull = activeEdgePull {
            pull.currentCGPoint = mouseCG
            let dx = (mouseCG.x - pull.startCGPoint.x) * pull.side.inwardHorizontalSign
            let pullDistance: CGFloat = 125.0
            if dx > 4.0 {
                let nextProgress = min(1.0, max(0.0, (dx - 4.0) / pullDistance))
                if abs(nextProgress - pull.progress) >= 0.015 {
                    pull.progress = nextProgress
                    activeEdgePull = pull
                }
                return
            } else if hypot(mouseCG.x - pull.startCGPoint.x, mouseCG.y - pull.startCGPoint.y) > 24.0 && dx < -4.0 {
                activeEdgePull = nil
            } else {
                return
            }
        }

        // 2. Lazily & Throttled Confirm Real Window Drag across ALL candidate windows under `mouseDown`
        //    (immune to click-through MS Teams screen-sharing borders or dimming overlays!)
        if internalSession == nil, var down = pendingDown {
            let mouseDist = hypot(mouseCG.x - down.mouseCG.x, mouseCG.y - down.mouseCG.y)
            guard mouseDist >= 5.0 else { return }

            let now = CFAbsoluteTimeGetCurrent()
            if down.probeAttempts > 0 {
                guard now - down.lastProbeTime >= 0.022 else { return }
            }
            down.lastProbeTime = now
            down.probeAttempts += 1

            if down.candidates.isEmpty {
                down.candidates = AccessibilityBridge.shared.standardWindowsAt(cgPoint: mouseCG)
                    .map { (windowID: $0.windowID, ownerPID: $0.ownerPID, initialBounds: $0.bounds) }
                if down.candidates.isEmpty {
                    pendingDown = nil
                    return
                }
            }

            var movingCandidates: [(windowID: UInt32, ownerPID: Int32, initialBounds: CGRect)] = []
            for cand in down.candidates {
                guard let nowBounds = AccessibilityBridge.shared.cgWindowBounds(for: cand.windowID) else {
                    continue
                }
                let winMoveDist = hypot(nowBounds.origin.x - cand.initialBounds.origin.x, nowBounds.origin.y - cand.initialBounds.origin.y)
                let sizeDW = abs(nowBounds.width - cand.initialBounds.width)
                let sizeDH = abs(nowBounds.height - cand.initialBounds.height)

                // Window is being resized via its edge/corner, NOT moved -> cancel drag session!
                if sizeDW > 5.0 || sizeDH > 5.0 {
                    pendingDown = nil
                    return
                }
                if winMoveDist >= 3.0 {
                    movingCandidates.append(cand)
                }
            }

            // Window hasn't moved -> user is selecting text / scrolling / dragging inside web content!
            guard !movingCandidates.isEmpty else {
                if mouseDist > 56.0 || down.probeAttempts >= 9 {
                    pendingDown = nil
                } else {
                    pendingDown = down
                }
                return
            }

            // Prefer a moving window that belongs to a SideStage stage or pinned slot (in case a screen-sharing border tracks it too!)
            let chosen = movingCandidates.first(where: { lookupOriginStageForWindow($0.windowID) != nil || lookupPinnedWindow($0.windowID) != nil })
                ?? movingCandidates[0]
            let wid = chosen.windowID
            let pid = chosen.ownerPID
            let initialBounds = chosen.initialBounds

            // Confirmed Real Window Drag!
            let startMouseCG = down.mouseCG
            pendingDown = nil
            let app = NSRunningApplication(processIdentifier: pid)
            let bundleID = app?.bundleIdentifier ?? "pid.\(pid)"
            let appName = app?.localizedName ?? "Window"
            let originInfo = lookupOriginStageForWindow(wid)
            let pinnedInfo = lookupPinnedWindow(wid)

            var initialEscapeDropBoxSide: StageSide?
            if originInfo != nil || pinnedInfo != nil {
                let dropGeoms = dropZoneGeometriesProvider()
                for side in StageSide.allCases {
                    if let box = dropGeoms[side], box.cardCGRect.contains(startMouseCG) {
                        initialEscapeDropBoxSide = side
                        break
                    }
                }
            }

            let session = WindowDragSession(
                windowID: wid,
                ownerPID: pid,
                bundleIdentifier: bundleID,
                appName: appName,
                windowTitle: appName,
                initialWindowFrame: initialBounds,
                initialCursorCGPoint: startMouseCG,
                currentCursorCGPoint: mouseCG,
                originStageID: originInfo?.stageID,
                originSlotID: originInfo?.slotID,
                originSide: originInfo?.side,
                originPinnedSide: pinnedInfo?.side,
                originPinnedEdge: pinnedInfo?.edge,
                hasLeftOriginTopPinZone: false,
                mustExitDropBoxSideBeforeTargeting: initialEscapeDropBoxSide
            )
            internalSession = session
            peekingRailSide = nil
            draggedAppName = appName
            draggedBundleID = bundleID
            draggedWindowID = wid
            draggedInitialWindowFrame = initialBounds
            draggedOriginStageID = originInfo?.stageID
            draggedOriginSlotID = originInfo?.slotID
            draggedOriginPinnedSide = pinnedInfo?.side
            isDraggingWindow = true
            if originInfo != nil || pinnedInfo != nil {
                isDetachingFromOriginStage = true
            }
            onWindowDragStarted?(session)
        }

        // 3. Fast Pure-Math Hit Testing During Active Window Drag (ZERO IPC, ZERO unnecessary Observable updates!)
        guard var session = internalSession else { return }
        session.currentCursorCGPoint = mouseCG

        let geoms = activeGeometriesProvider()

        if let pSide = session.originPinnedSide, session.originPinnedEdge == .top,
           let pGeom = geoms[pSide], mouseCG.y > pGeom.stageWindowCGRect.minY + 48.0 {
            session.hasLeftOriginTopPinZone = true
        }
        internalSession = session

        // Priority 0: Mashing cursor against the TOP or BOTTOM edge of an enabled Stage Area ->
        // Recommends pinning the window across ALL stages on that side!
        // When Left and Right stages overlap, prefer the side whose half of the overlap zone the cursor is in!
        let orderedPinSides: [StageSide] = {
            if let leftGeom = geoms[.left], let rightGeom = geoms[.right] {
                let overlapMinX = max(leftGeom.stageWindowCGRect.minX, rightGeom.stageWindowCGRect.minX)
                let overlapMaxX = min(leftGeom.stageWindowCGRect.maxX, rightGeom.stageWindowCGRect.maxX)
                if overlapMaxX > overlapMinX {
                    let overlapMidX = (overlapMinX + overlapMaxX) * 0.5
                    return (mouseCG.x < overlapMidX) ? [.left, .right] : [.right, .left]
                }
            }
            return StageSide.allCases
        }()
        for side in orderedPinSides {
            guard let geom = geoms[side] else { continue }
            let stageRect = geom.stageWindowCGRect
            let withinStageX = mouseCG.x >= stageRect.minX + 12.0 && mouseCG.x <= stageRect.maxX - 12.0
            guard withinStageX else { continue }

            // Avoid matching if cursor is inside a visible docked/peeking sidebar
            if geom.isRailCurrentlyVisible && geom.railCGRect.insetBy(dx: -2, dy: -2).contains(mouseCG) {
                continue
            }

            let isMashingBottom = mouseCG.y >= stageRect.maxY - 26.0
            let isMashingTop = mouseCG.y <= geom.visibleDisplayCGRect.minY + 6.0
                || (session.initialCursorCGPoint.y > stageRect.minY + 34.0 && mouseCG.y <= stageRect.minY + 22.0)

            if isMashingBottom {
                if session.originPinnedSide == side && session.originPinnedEdge == .bottom {
                    // Already pinned at bottom on this side; only re-target if user dragged away and came back
                } else {
                    setComposerTargetIfChanged(
                        ComposerHoverTarget(
                            side: side,
                            targetStageID: activeStageProvider(side)?.id,
                            operation: .pinAcrossAllStages(edge: .bottom),
                            isHoveringSidebarNewStage: false,
                            lockedByPresetIcon: false
                        )
                    )
                    setDetachingIfChanged(false)
                    return
                }
            } else if isMashingTop {
                let isSameUnmovedTopPin = (session.originPinnedSide == side && session.originPinnedEdge == .top && !session.hasLeftOriginTopPinZone)
                if !isSameUnmovedTopPin {
                    setComposerTargetIfChanged(
                        ComposerHoverTarget(
                            side: side,
                            targetStageID: activeStageProvider(side)?.id,
                            operation: .pinAcrossAllStages(edge: .top),
                            isHoveringSidebarNewStage: false,
                            lockedByPresetIcon: false
                        )
                    )
                    setDetachingIfChanged(false)
                    return
                }
            }
        }

        // Yield immediately if cursor is within 4px of outer LEFT or RIGHT screen edges (or top outside enabled stages)
        for (_, geom) in geoms {
            if mouseCG.x <= geom.fullDisplayCGRect.minX + 4.0 ||
               mouseCG.x >= geom.fullDisplayCGRect.maxX - 4.0 ||
               mouseCG.y <= geom.fullDisplayCGRect.minY + 4.0 {
                setComposerTargetIfChanged(nil)
                updateDetachingFlag(mouseCG: mouseCG, session: session, geoms: geoms)
                return
            }
        }

        // Priority A: Dropping onto Left or Right Sidebar (`StageRailView`) -> Creates New Stage (or targets hovered card)!
        if let railHit = railHitTester(mouseCG) {
            let nextTarget: ComposerHoverTarget
            if let stageID = railHit.stageID, let targetStage = stageByIDProvider(stageID) {
                let op: LayoutDropOperation = targetStage.isEmpty
                    ? .fillEmptyStage
                    : .splitStage(axis: .horizontal, insertFirst: false)
                nextTarget = ComposerHoverTarget(
                    side: railHit.side,
                    targetStageID: stageID,
                    operation: op,
                    isHoveringSidebarNewStage: false,
                    lockedByPresetIcon: false
                )
            } else {
                nextTarget = ComposerHoverTarget(
                    side: railHit.side,
                    targetStageID: nil,
                    operation: .newStage,
                    isHoveringSidebarNewStage: true,
                    lockedByPresetIcon: true
                )
            }
            setComposerTargetIfChanged(nextTarget)
            setDetachingIfChanged(false)
            return
        }

        // Priority B: Per-Stage Centered Square Mini-Stage Drop Zone(s)!
        let dropGeoms = dropZoneGeometriesProvider()
        if let escapeSide = session.mustExitDropBoxSideBeforeTargeting {
            if let escapeBox = dropGeoms[escapeSide], !escapeBox.cardCGRect.contains(mouseCG) {
                session.mustExitDropBoxSideBeforeTargeting = nil
                internalSession = session
            }
        }

        for side in StageSide.allCases {
            if session.mustExitDropBoxSideBeforeTargeting == side {
                continue
            }
            // When pulling out the SOLE window of an active stage ("full stage"), never let that same stage's
            // center drop box re-trap the window back into itself!
            if let originStageID = session.originStageID,
               let activeOnSide = activeStageProvider(side),
               activeOnSide.id == originStageID,
               activeOnSide.slots.count <= 1 {
                continue
            }
            guard let box = dropGeoms[side], box.cardCGRect.contains(mouseCG) else { continue }

            if box.newStageButtonCGRect.insetBy(dx: -4, dy: -4).contains(mouseCG) {
                setComposerTargetIfChanged(
                    ComposerHoverTarget(
                        side: box.side,
                        targetStageID: nil,
                        operation: .newStage,
                        isHoveringSidebarNewStage: false,
                        lockedByPresetIcon: true
                    )
                )
                setDetachingIfChanged(false)
                return
            }

            let activeStage = activeStageProvider(box.side)
            if box.squareCanvasCGRect.contains(mouseCG) {
                if let existingStage = activeStage {
                    var previewBaseStage = existingStage
                    if let originSlotID = session.originSlotID, existingStage.id == session.originStageID {
                        previewBaseStage.slots.removeAll { $0.id == originSlotID }
                        previewBaseStage.layoutRoot = previewBaseStage.layoutRoot?.removing(slotID: originSlotID)
                    }
                    let op = ComposerSpatialHitTester.inferDropOperation(
                        cursorCGPoint: mouseCG,
                        stageBounds: box.squareCanvasCGRect,
                        existingStage: previewBaseStage,
                        gap: 6.0
                    )
                    setComposerTargetIfChanged(
                        ComposerHoverTarget(
                            side: box.side,
                            targetStageID: existingStage.id,
                            operation: op,
                            isHoveringSidebarNewStage: false,
                            lockedByPresetIcon: false
                        )
                    )
                } else {
                    setComposerTargetIfChanged(
                        ComposerHoverTarget(
                            side: box.side,
                            targetStageID: nil,
                            operation: .newStage,
                            isHoveringSidebarNewStage: false,
                            lockedByPresetIcon: false
                        )
                    )
                }
                setDetachingIfChanged(false)
                return
            }

            if let existingStage = activeStage {
                let defaultOp: LayoutDropOperation = existingStage.isEmpty
                    ? .fillEmptyStage
                    : .splitStage(axis: .horizontal, insertFirst: false)
                setComposerTargetIfChanged(
                    ComposerHoverTarget(
                        side: box.side,
                        targetStageID: existingStage.id,
                        operation: defaultOp,
                        isHoveringSidebarNewStage: false,
                        lockedByPresetIcon: false
                    )
                )
            } else {
                setComposerTargetIfChanged(
                    ComposerHoverTarget(
                        side: box.side,
                        targetStageID: nil,
                        operation: .newStage,
                        isHoveringSidebarNewStage: false,
                        lockedByPresetIcon: false
                    )
                )
            }
            setDetachingIfChanged(false)
            return
        }

        // Priority C: Outside both Sidebar & Centered Square -> normal free window move (or detach from origin stage)
        setComposerTargetIfChanged(nil)
        updateDetachingFlag(mouseCG: mouseCG, session: session, geoms: geoms)
    }

    private func updateDetachingFlag(
        mouseCG: CGPoint,
        session: WindowDragSession,
        geoms: [StageSide: StageSideGeometry]
    ) {
        // Any confirmed titlebar move of a staged or cross-stage pinned window released outside drop targets detaches it immediately!
        setDetachingIfChanged((session.originStageID != nil && session.originSlotID != nil) || session.originPinnedSide != nil)
    }

    private func setComposerTargetIfChanged(_ next: ComposerHoverTarget?) {
        if composerTarget != next {
            composerTarget = next
        }
    }

    private func setDetachingIfChanged(_ next: Bool) {
        if isDetachingFromOriginStage != next {
            isDetachingFromOriginStage = next
        }
    }

    private func handleMouseUp(mouseCG: CGPoint) {
        let downStart = pendingDown?.mouseCG
        defer {
            pendingDown = nil
        }

        if let pull = activeEdgePull {
            activeEdgePull = nil
            if pull.progress > 0.05 {
                onEdgePullCompleted?(pull.side, pull.progress >= 0.30)
            }
            return
        }

        guard var session = internalSession else {
            if let downStart, hypot(mouseCG.x - downStart.x, mouseCG.y - downStart.y) >= 14.0 {
                onMouseUpVerifyStagedWindowPositions?()
            }
            return
        }
        session.currentCursorCGPoint = mouseCG
        let finalTarget = composerTarget
        let wasDetaching = isDetachingFromOriginStage

        resetDragState()

        if let target = finalTarget {
            onCommitDrop?(session, target)
        } else if wasDetaching {
            if let stageID = session.originStageID,
               let slotID = session.originSlotID {
                onCommitDetachFromStage?(stageID, slotID, session.windowID, session.ownerPID)
            } else if let pinnedSide = session.originPinnedSide {
                onCommitDetachPinnedWindow?(pinnedSide, session.windowID, session.ownerPID)
            }
        }
    }
}
