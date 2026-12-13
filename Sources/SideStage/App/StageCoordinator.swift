import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import Observation
import QuartzCore
import SwiftUI

// MARK: - 120Hz Virtual Window Transition Proxy Model

public struct TransitionProxyItem: Identifiable, Sendable {
    public let id: UUID
    public let windowID: UInt32?
    public let appIconBundleID: String
    public let title: String
    public let beforeImage: CGImage?
    public var afterImage: CGImage?
    public let fromGlobalCGRect: CGRect
    public let toGlobalCGRect: CGRect
    public var animateToTarget: Bool
    public var showAfterImage: Bool
    public var fadeOutProxy: Bool
    public let targetOpacity: Double
    public var linearFadeDuringFlight: Bool
    public var animationDuration: Double

    public init(
        id: UUID = UUID(),
        windowID: UInt32?,
        appIconBundleID: String,
        title: String,
        beforeImage: CGImage?,
        afterImage: CGImage? = nil,
        fromGlobalCGRect: CGRect,
        toGlobalCGRect: CGRect,
        animateToTarget: Bool = false,
        showAfterImage: Bool = false,
        fadeOutProxy: Bool = false,
        targetOpacity: Double = 1.0,
        linearFadeDuringFlight: Bool = false,
        animationDuration: Double = 0.22
    ) {
        self.id = id
        self.windowID = windowID
        self.appIconBundleID = appIconBundleID
        self.title = title
        self.beforeImage = beforeImage
        self.afterImage = afterImage
        self.fromGlobalCGRect = fromGlobalCGRect
        self.toGlobalCGRect = toGlobalCGRect
        self.animateToTarget = animateToTarget
        self.showAfterImage = showAfterImage
        self.fadeOutProxy = fadeOutProxy
        self.targetOpacity = targetOpacity
        self.linearFadeDuringFlight = linearFadeDuringFlight
        self.animationDuration = animationDuration
    }
}

public struct SplitResizePreviewState: Equatable, Sendable {
    public let stageID: UUID
    public let side: StageSide
    public let splitID: UUID
    public let axis: SplitAxis
    public let containerBounds: CGRect
    public let ratio: Double
}

public struct PinnedResizePreviewState: Equatable, Sendable {
    public let side: StageSide
    public let axis: PinnedResizeAxis
    public let pinnedRect: CGRect
    public let remainingRect: CGRect
    public let label: String
}

private struct LayoutGeometrySignature: Equatable {
    let rightEnabled: Bool
    let leftEnabled: Bool
    let coupled: Bool
    let rightFraction: Double
    let leftFraction: Double
    let rightCollapsed: Bool
    let leftCollapsed: Bool
    let rightThumbW: Double
    let leftThumbW: Double
    let hideHeaders: Bool
    let railMode: RailLayoutMode
    let gap: Double
    let outerMargin: Double
}

/// Latest-wins, off-main-thread AX resize worker (~28ms / ~35fps coalesced) so dragging a Stage boundary, Rail width,
/// or Split/Pinned divider reflows browser/app contents live in real time without EVER blocking 120Hz cursor tracking!
private final class LiveResizeExecutor: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.levilansing.sidestage.liveresize", qos: .userInteractive)
    private var pendingItems: [(elem: AXUIElement, frame: CGRect, maxAllowedX: CGFloat?)]?
    private var isWorkerScheduled = false
    private var lastApplyTime: CFAbsoluteTime = 0
    private let minIntervalSeconds: CFAbsoluteTime = 0.028

    func submit(_ items: [(elem: AXUIElement, frame: CGRect, maxAllowedX: CGFloat?)], immediateFlush: Bool = false) {
        guard !items.isEmpty else { return }
        lock.lock()
        pendingItems = items
        if isWorkerScheduled && !immediateFlush {
            lock.unlock()
            return
        }
        let now = CFAbsoluteTimeGetCurrent()
        let elapsed = now - lastApplyTime
        let delay: TimeInterval = immediateFlush ? 0.0 : max(0.0, minIntervalSeconds - elapsed)
        isWorkerScheduled = true
        lock.unlock()

        if delay <= 0.001 {
            queue.async { [weak self] in self?.drain() }
        } else {
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.drain() }
        }
    }

    private func drain() {
        while true {
            lock.lock()
            guard let batch = pendingItems else {
                isWorkerScheduled = false
                lock.unlock()
                return
            }
            pendingItems = nil
            lastApplyTime = CFAbsoluteTimeGetCurrent()
            lock.unlock()

            AccessibilityBridge.applyPreparedWindowFramesOffMain(batch)

            lock.lock()
            if pendingItems == nil {
                isWorkerScheduled = false
                lock.unlock()
                return
            }
            let elapsed = CFAbsoluteTimeGetCurrent() - lastApplyTime
            let wait = max(0.0, minIntervalSeconds - elapsed)
            lock.unlock()

            if wait > 0.001 {
                Thread.sleep(forTimeInterval: wait)
            }
        }
    }
}

@MainActor
@Observable
public final class StageCoordinator {
    public static let shared = StageCoordinator()

    // Core Observable State
    public var stages: [Stage] = []
    public var activeStageIDBySide: [StageSide: UUID] = [:]
    public var pinnedWindowsBySide: [StageSide: CrossStagePinnedWindow] = [:]
    public let settings: AppSettings = AppSettings()
    public let dragMonitor: DragSessionMonitor = DragSessionMonitor()
    public let permissions = PermissionsManager.shared
    public let captureEngine = ThumbnailCaptureEngine.shared

    // Transition & Interactive Feedback State
    public var activeTransitions: [TransitionProxyItem] = []
    public var liveResizeStatusBadge: String?
    public var activeSplitResizePreview: SplitResizePreviewState?
    public var activePinnedResizePreview: PinnedResizePreviewState?
    public var isActivelyResizingRailSide: StageSide?
    public var isRailSpotlightElevated: Bool = false
    public private(set) var activeForegroundSide: StageSide = .right
    public var currentlyFocusedWindowID: UInt32?
    public var showStartupPinnedRestorePrompt: Bool = false
    public var missingPinnedStagesCount: Int = 0
    public private(set) var connectedMonitors: [ConnectedMonitorDescriptor] = []
    public private(set) var activeManagedDisplayID: String? = nil

    public var isSideStageActiveForCurrentDisplays: Bool {
        activeManagedDisplayID != nil
    }

    public var currentPrimaryDisplayDescriptor: ConnectedMonitorDescriptor? {
        connectedMonitors.first
    }

    // Hit-Test & Exact Card Preview Rect Registries populated by Rail Views
    @ObservationIgnored
    public var railCardGlobalCGRects: [UUID: (side: StageSide, cardRect: CGRect, previewRect: CGRect)] = [:]
    @ObservationIgnored
    public var interactivePanelWindowNumbersProvider: () -> Set<Int> = { [] }
    @ObservationIgnored
    public var railPanelWindowIDProvider: (StageSide) -> UInt32? = { _ in nil }
    @ObservationIgnored
    public var onPanelsNeedSync: (() -> Void)?
    @ObservationIgnored
    public var onMonitorActiveStateChanged: (() -> Void)?
    @ObservationIgnored
    public var onSetRailPopoverKeyable: ((StageSide, Bool) -> Void)?

    // Internal Coordination
    @ObservationIgnored
    private var spotlightElevationTask: Task<Void, Never>?
    @ObservationIgnored
    private var pendingEmptyStageRailFrontOrderSides: Set<StageSide> = Set(StageSide.allCases)
    @ObservationIgnored
    private var knownUntrackedWindowIDs: Set<UInt32> = []
    @ObservationIgnored
    private var hiddenBySideStagePIDs: Set<Int32> = []
    @ObservationIgnored
    private var edgeTuckedWindowIDs: Set<UInt32> = []
    @ObservationIgnored
    private var isBootstrapped = false
    @ObservationIgnored
    private var isSystemPoweringOff = false
    @ObservationIgnored
    private var screenObserverToken: NSObjectProtocol?
    @ObservationIgnored
    private var spaceObserverToken: NSObjectProtocol?
    @ObservationIgnored
    private var powerOffObserverToken: NSObjectProtocol?
    @ObservationIgnored
    private var startupReconcileTask: Task<Void, Never>?
    @ObservationIgnored
    private var pendingCloseReconcileTask: Task<Void, Never>?
    @ObservationIgnored
    private var titleChangeReconcileTask: Task<Void, Never>?
    @ObservationIgnored
    private var focusClickProbeTask: Task<Void, Never>?
    @ObservationIgnored
    private var activeTransitionGeneration: UInt64 = 0
    @ObservationIgnored
    private var lastLayoutSignature: LayoutGeometrySignature?
    @ObservationIgnored
    private var liveSettingsRelayoutTask: Task<Void, Never>?
    @ObservationIgnored
    private var programmaticSuppressUntil: CFAbsoluteTime = 0
    @ObservationIgnored
    private var suppressFocusDrivenSwitchUntil: CFAbsoluteTime = 0
    @ObservationIgnored
    private var suppressedOutgoingPIDs: Set<Int32> = []
    @ObservationIgnored
    private var programmaticFocusLock: (wid: UInt32, until: CFAbsoluteTime)?
    @ObservationIgnored
    private var focusAffirmTask: Task<Void, Never>?
    @ObservationIgnored
    private var deferredInactiveParkTask: Task<Void, Never>?
    @ObservationIgnored
    private var veiledWindowGeneration: [UInt32: UInt64] = [:]
    @ObservationIgnored
    private var nextVeilGeneration: UInt64 = 0
    @ObservationIgnored
    private var fullScreenOrSpaceTransitionSuppressUntil: CFAbsoluteTime = 0
    @ObservationIgnored
    private var manualResizeSettleTasks: [UInt32: Task<Void, Never>] = [:]
    @ObservationIgnored
    private var manualMoveDetachTasks: [UInt32: Task<Void, Never>] = [:]
    @ObservationIgnored
    private var fullScreenCheckTasks: [Int32: Task<Void, Never>] = [:]
    @ObservationIgnored
    private let liveResizeExecutor = LiveResizeExecutor()

    /// Cached boolean updated ONLY on Space switches & Fullscreen transitions (0.00ms read inside `syncAllPanels()`!).
    @ObservationIgnored
    public private(set) var isViewingFullScreenSpace: Bool = false

    private func refreshViewingFullScreenSpaceCache() {
        var fsWIDs = Set(stages.flatMap(\.slots).filter(\.inNativeFullScreen).compactMap(\.runtimeWindowID))
        for pin in pinnedWindowsBySide.values where pin.slot.inNativeFullScreen {
            if let wid = pin.slot.runtimeWindowID {
                fsWIDs.insert(wid)
            }
        }
        isViewingFullScreenSpace = AccessibilityBridge.shared.isCurrentSpaceFullScreen(stagedFullScreenWIDs: fsWIDs)
    }

    private init() {}

    // MARK: - Bootstrap & Crash Recovery

    public func bootstrap() {
        guard !isBootstrapped else { return }
        isBootstrapped = true

        SkyLightBridge.shared.enableBackgroundCursorSetting()

        // 1. Recover any parked windows from an unexpected prior termination
        recoverCrashedParkedWindowsIfNeeded()

        // 2. Load persisted workspace & settings
        if let saved = PersistenceStore.shared.loadState() {
            settings.apply(payload: saved.settings)
            stages = saved.stages
            if let leftID = saved.activeLeftStageID {
                activeStageIDBySide[.left] = leftID
            }
            if let rightID = saved.activeRightStageID {
                activeStageIDBySide[.right] = rightID
            }
            if let leftPin = saved.pinnedLeftWindow {
                pinnedWindowsBySide[.left] = leftPin
            }
            if let rightPin = saved.pinnedRightWindow {
                pinnedWindowsBySide[.right] = rightPin
            }
        } else {
            let initial = Stage(side: .right, isPinned: false)
            stages = [initial]
            activeStageIDBySide[.right] = initial.id
        }

        ensureValidActiveStages()
        refreshConnectedMonitorsAndEvaluateActiveProfile(reorganizeOnChange: false)
        lastLayoutSignature = currentLayoutSignature()
        captureEngine.preloadPersistedThumbnails(for: stages)

        // 3. Wire Settings Persistence & Automatic Live Stage Relayout!
        settings.onChanged = { [weak self] in
            guard let self else { return }
            if self.settings.hasCompletedOnboarding {
                PersistenceStore.shared.syncLaunchAtLogin(enabled: self.settings.launchAtLogin)
            }
            if let activeDispID = self.activeManagedDisplayID,
               let activeDesc = self.connectedMonitors.first(where: { $0.displayID == activeDispID }) {
                self.settings.saveCurrentLayoutIntoMonitorProfile(
                    displayID: activeDispID,
                    displayName: activeDesc.displayName,
                    isBuiltIn: activeDesc.isBuiltIn
                )
            }
            let nextSig = self.currentLayoutSignature()
            let prevSig = self.lastLayoutSignature
            if nextSig != prevSig {
                self.lastLayoutSignature = nextSig
                // If a side was just turned OFF, unpark its windows cleanly; if turned ON or uncollapsed, order empty rail front
                if self.isSideStageActiveForCurrentDisplays {
                    if prevSig?.leftEnabled == true && !nextSig.leftEnabled {
                        self.unparkSideWindows(.left)
                    } else if (prevSig?.leftEnabled == false && nextSig.leftEnabled)
                        || (prevSig?.leftCollapsed == true && !nextSig.leftCollapsed) {
                        self.requestEmptyStageRailFrontOrder(for: .left)
                    }
                    if prevSig?.rightEnabled == true && !nextSig.rightEnabled {
                        self.unparkSideWindows(.right)
                    } else if (prevSig?.rightEnabled == false && nextSig.rightEnabled)
                        || (prevSig?.rightCollapsed == true && !nextSig.rightCollapsed) {
                        self.requestEmptyStageRailFrontOrder(for: .right)
                    }
                    self.scheduleCoalescedSettingsRelayout()
                }
            }
            self.persistWorkspaceState()
            self.syncThumbnailMonitoring()
            self.onPanelsNeedSync?()
        }
        if settings.hasCompletedOnboarding {
            PersistenceStore.shared.syncLaunchAtLogin(enabled: settings.launchAtLogin)
        }

        // 4. Wire Drag & Edge-Peek Monitor
        configureDragMonitorBindings()
        dragMonitor.start()

        // 5. Wire Permissions & Accessibility Lifecycle Events
        permissions.onPermissionsUpdated = { [weak self] in
            guard let self else { return }
            if self.permissions.hasAccessibility {
                AccessibilityBridge.shared.startObservingApps()
                self.reconcileLiveWindowsAndRestoreSlots(initialLaunch: false)
                self.layoutActiveStagesImmediately(animated: false)
                self.syncInactiveStagesParkingAndHiding()
                self.rescueStrandedOffScreenWindows()
                self.refreshCurrentFocusedWindowState()
            }
            self.syncThumbnailMonitoring()
            self.onPanelsNeedSync?()
        }
        permissions.startMonitoring()

        AccessibilityBridge.shared.onLifecycleEvent = { [weak self] event in
            self?.handleWindowLifecycleEvent(event)
        }
        if permissions.hasAccessibility {
            AccessibilityBridge.shared.startObservingApps()
        }

        // 6. Observe Display Reconfiguration & System Restart/Logout
        screenObserverToken = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isSystemPoweringOff else { return }
                self.handleDisplayConfigurationChanged()
            }
        }

        spaceObserverToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isSystemPoweringOff else { return }
                // Suppress focus-driven stage switches across Space/Fullscreen transitions so entering full-screen
                // NEVER activates another stage on the desktop and yanks macOS out of Full Screen!
                self.fullScreenOrSpaceTransitionSuppressUntil = max(
                    self.fullScreenOrSpaceTransitionSuppressUntil,
                    CFAbsoluteTimeGetCurrent() + 1.15
                )
                self.refreshAllFullScreenStates()
                self.refreshViewingFullScreenSpaceCache()
                self.onPanelsNeedSync?()
                try? await Task.sleep(for: .milliseconds(350))
                guard !self.isSystemPoweringOff else { return }
                self.refreshAllFullScreenStates()
                self.refreshViewingFullScreenSpaceCache()
                self.onPanelsNeedSync?()
            }
        }

        powerOffObserverToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willPowerOffNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSystemPoweringOff = true
                self.pendingCloseReconcileTask?.cancel()
                self.persistWorkspaceStateImmediately()
                self.unparkAllWindowsForShutdown()
            }
        }

        // 7. Reconcile already-open windows on launch, rescue any off-screen windows, & schedule multi-wave login sweeps!
        reconcileLiveWindowsAndRestoreSlots(initialLaunch: true)
        layoutActiveStagesImmediately(animated: false)
        syncInactiveStagesParkingAndHiding()
        rescueStrandedOffScreenWindows()
        refreshCurrentFocusedWindowState()
        syncThumbnailMonitoring()
        onPanelsNeedSync?()
        startStartupReconciliationWaves()
    }

    private func startStartupReconciliationWaves() {
        startupReconcileTask?.cancel()
        startupReconcileTask = Task { @MainActor [weak self] in
            for delayMs in [500, 1500, 3000, 6000, 10000] {
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard !Task.isCancelled, let self, !self.isSystemPoweringOff else { return }
                if self.permissions.hasAccessibility {
                    _ = self.reconcileLiveWindowsAndRestoreSlots(initialLaunch: false)
                    self.rescueStrandedOffScreenWindows()
                    self.refreshCurrentFocusedWindowState()
                }
            }
        }
    }

    private func currentLayoutSignature() -> LayoutGeometrySignature {
        LayoutGeometrySignature(
            rightEnabled: settings.rightStageEnabled,
            leftEnabled: settings.leftStageEnabled,
            coupled: settings.coupleDualStageWidths,
            rightFraction: settings.rightStageWidthFraction,
            leftFraction: settings.leftStageWidthFraction,
            rightCollapsed: settings.rightRailCollapsed,
            leftCollapsed: settings.leftRailCollapsed,
            rightThumbW: settings.rightThumbnailWidth,
            leftThumbW: settings.leftThumbnailWidth,
            hideHeaders: settings.hideThumbnailHeaders,
            railMode: settings.railLayoutMode,
            gap: settings.windowGap,
            outerMargin: settings.stageOuterMargin
        )
    }

    private func scheduleCoalescedSettingsRelayout() {
        // Skip duplicate settings relayout while an interactive handle drag is already driving `LiveResizeExecutor`
        guard isSideStageActiveForCurrentDisplays,
              liveResizeStatusBadge == nil,
              isActivelyResizingRailSide == nil else { return }
        // Stream live ~35fps off-main resize immediately so continuous Settings sliders & sidebar grips never stall!
        submitLiveActiveStageFrames(sides: StageSide.allCases, immediateFlush: false)
        liveSettingsRelayoutTask?.cancel()
        liveSettingsRelayoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled, let self,
                  self.liveResizeStatusBadge == nil,
                  self.isActivelyResizingRailSide == nil else { return }
            self.layoutActiveStagesImmediately(animated: false)
        }
    }

    private func markProgrammaticWindowMutation(duration: TimeInterval = 0.35) {
        programmaticSuppressUntil = max(programmaticSuppressUntil, CFAbsoluteTimeGetCurrent() + duration)
    }

    private func suppressFocusActivation(duration: TimeInterval = 0.45, outgoingPIDs: Set<Int32> = []) {
        let now = CFAbsoluteTimeGetCurrent()
        if now > suppressFocusDrivenSwitchUntil {
            suppressedOutgoingPIDs = outgoingPIDs
        } else {
            suppressedOutgoingPIDs.formUnion(outgoingPIDs)
        }
        suppressFocusDrivenSwitchUntil = max(suppressFocusDrivenSwitchUntil, now + duration)
    }

    private func recoverCrashedParkedWindowsIfNeeded() {
        SkyLightBridge.shared.restoreAllWindowAlphasSync()
        let records = SkyLightBridge.shared.loadAndClearParkedJournal()
        guard !records.isEmpty else { return }
        markProgrammaticWindowMutation()
        for rec in records {
            if rec.wasAppHidden {
                AccessibilityBridge.shared.setApplicationHidden(pid: rec.ownerPID, hidden: false)
            }
            _ = SkyLightBridge.shared.setWindowParkedTransform(rec.windowID, parked: false)
            _ = SkyLightBridge.shared.setWindowAlpha(rec.windowID, alpha: 1.0)
            if !rec.wasAppHidden {
                _ = AccessibilityBridge.shared.setWindowFrame(
                    windowID: rec.windowID,
                    ownerPID: rec.ownerPID,
                    frame: rec.restoreFrame.cgRect
                )
            }
        }
    }

    // MARK: - Per-Monitor Display Profiles & Switch Reorganization

    @ObservationIgnored
    private var displaySwitchSettleTask: Task<Void, Never>?

    public func setSideStageEnabled(
        _ enabled: Bool,
        forDisplayID displayID: String,
        displayName: String,
        isBuiltIn: Bool
    ) {
        settings.setMonitorEnabled(
            enabled,
            displayID: displayID,
            displayName: displayName,
            isBuiltIn: isBuiltIn
        )
        refreshConnectedMonitorsAndEvaluateActiveProfile(reorganizeOnChange: true)
        persistWorkspaceState()
    }

    private func handleDisplayConfigurationChanged() {
        refreshConnectedMonitorsAndEvaluateActiveProfile(reorganizeOnChange: true)
        displaySwitchSettleTask?.cancel()
        displaySwitchSettleTask = Task { @MainActor [weak self] in
            // macOS often finishes moving windows onto a newly connected/disconnected display ~260ms after the notification
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled, let self, !self.isSystemPoweringOff else { return }
            if self.isSideStageActiveForCurrentDisplays {
                self.layoutActiveStagesImmediately(animated: false)
                self.syncInactiveStagesParkingAndHiding(skipFreshSnapshot: true)
                self.rescueStrandedOffScreenWindows()
            } else if let targetVis = self.connectedMonitors.first?.visibleCGRect {
                self.reorganizeWindowsForDisabledMonitor(on: targetVis)
            }
            self.onPanelsNeedSync?()
        }
    }

    public func refreshConnectedMonitorsAndEvaluateActiveProfile(reorganizeOnChange: Bool) {
        let current = MonitorDisplayIdentity.connectedMonitors()
        connectedMonitors = current

        let hasExternalConnected = current.contains { !$0.isBuiltIn }

        // Ensure every connected monitor has a saved profile
        for mon in current {
            let defaultEnabled: Bool = mon.isBuiltIn ? !hasExternalConnected : true
            _ = settings.ensureMonitorProfile(
                displayID: mon.displayID,
                displayName: mon.displayName,
                isBuiltIn: mon.isBuiltIn,
                defaultEnabled: defaultEnabled
            )
        }

        // On MacBooks in clamshell mode, pre-register the Built-in display profile (defaulting OFF when docked to external)
        // so users can inspect & toggle it in Settings even while the lid is closed!
        if MonitorDisplayIdentity.isMacBookHost(),
           settings.monitorProfile(for: MonitorDisplayIdentity.builtInDisplayID) == nil {
            _ = settings.ensureMonitorProfile(
                displayID: MonitorDisplayIdentity.builtInDisplayID,
                displayName: MonitorDisplayIdentity.builtInFallbackName,
                isBuiltIn: true,
                defaultEnabled: !hasExternalConnected
            )
        }

        // Choose which connected display SideStage should actively manage (preferring already-managed or primary enabled display)
        let nextManaged: ConnectedMonitorDescriptor? = {
            if let currentID = activeManagedDisplayID,
               let stillHere = current.first(where: { $0.displayID == currentID }),
               settings.isMonitorEnabled(stillHere.displayID) {
                return stillHere
            }
            if let primary = current.first, settings.isMonitorEnabled(primary.displayID) {
                return primary
            }
            return current.first(where: { settings.isMonitorEnabled($0.displayID) })
        }()

        let previousManagedID = activeManagedDisplayID
        let nextManagedID = nextManaged?.displayID
        activeManagedDisplayID = nextManagedID

        if let nextID = nextManagedID, nextID != previousManagedID {
            settings.applyMonitorLayoutProfile(for: nextID)
            lastLayoutSignature = currentLayoutSignature()
        }

        if previousManagedID != nextManagedID {
            onMonitorActiveStateChanged?()
        }

        guard reorganizeOnChange else { return }

        if previousManagedID != nil && nextManagedID == nil {
            // Transitioned Enabled -> Disabled Monitor (e.g. unplugged external monitor & opened MacBook!)
            activeTransitionGeneration &+= 1
            activeTransitions.removeAll()
            deferredInactiveParkTask?.cancel()
            deferredInactiveParkTask = nil
            liveResizeStatusBadge = nil
            activeSplitResizePreview = nil
            activePinnedResizePreview = nil
            isActivelyResizingRailSide = nil
            dragMonitor.dismissEdgePeek()
            onPanelsNeedSync?()
            if let fallbackVis = current.first?.visibleCGRect {
                reorganizeWindowsForDisabledMonitor(on: fallbackVis)
            }
            syncThumbnailMonitoring()
        } else if nextManagedID != nil {
            // Transitioned Disabled -> Enabled Monitor, or switched between two enabled monitors!
            layoutActiveStagesImmediately(animated: false)
            syncInactiveStagesParkingAndHiding(skipFreshSnapshot: true)
            rescueStrandedOffScreenWindows()
            refreshCurrentFocusedWindowState()
            syncThumbnailMonitoring()
            onPanelsNeedSync?()
        }
    }

    /// Unhides & unparks all staged and cross-stage pinned windows and reorganizes them cleanly onto a disabled display
    /// (such as the MacBook's built-in screen) without detaching or losing any saved stage assignments.
    public func reorganizeWindowsForDisabledMonitor(on visibleDisplayCGRect: CGRect) {
        guard permissions.hasAccessibility else { return }
        deferredInactiveParkTask?.cancel()
        deferredInactiveParkTask = nil
        veiledWindowGeneration.removeAll()
        markProgrammaticWindowMutation(duration: 0.70)
        SkyLightBridge.shared.restoreAllWindowAlphasSync()

        for pid in Array(hiddenBySideStagePIDs) {
            AccessibilityBridge.shared.setApplicationHidden(pid: pid, hidden: false)
        }
        hiddenBySideStagePIDs.removeAll()

        let behavior = settings.disabledMonitorWindowBehavior
        var processedWIDs = Set<UInt32>()

        // 1. Reorganize cross-stage pinned windows first
        for (side, pin) in pinnedWindowsBySide {
            guard let wid = pin.slot.runtimeWindowID,
                  let pid = pin.slot.ownerPID,
                  !pin.slot.inNativeFullScreen,
                  processedWIDs.insert(wid).inserted else { continue }
            unhideAndUnparkWindow(wid: wid, pid: pid)
            let currentFrame = AccessibilityBridge.shared.getWindowFrame(windowID: wid, ownerPID: pid)
            if let target = MonitorSwitchWindowLayout.computeDisabledMonitorFrame(
                behavior: behavior,
                side: side,
                visibleDisplayCGRect: visibleDisplayCGRect,
                preStageFrame: pin.slot.preStageFrame?.cgRect,
                currentFrame: currentFrame
            ) {
                _ = AccessibilityBridge.shared.setWindowFrame(windowID: wid, ownerPID: pid, frame: target)
            }
        }

        // 2. Reorganize all staged windows (inactive stages first, active stages last so active windows stay on top!)
        let orderedStages = stages.sorted { lhs, rhs in
            let lActive = (activeStageIDBySide[lhs.side] == lhs.id)
            let rActive = (activeStageIDBySide[rhs.side] == rhs.id)
            if lActive != rActive { return !lActive }
            return false
        }

        for stage in orderedStages {
            for slot in stage.liveSlots {
                guard let wid = slot.runtimeWindowID,
                      let pid = slot.ownerPID,
                      !slot.inNativeFullScreen,
                      processedWIDs.insert(wid).inserted else { continue }
                unhideAndUnparkWindow(wid: wid, pid: pid)
                let currentFrame = AccessibilityBridge.shared.getWindowFrame(windowID: wid, ownerPID: pid)
                if let target = MonitorSwitchWindowLayout.computeDisabledMonitorFrame(
                    behavior: behavior,
                    side: stage.side,
                    visibleDisplayCGRect: visibleDisplayCGRect,
                    preStageFrame: slot.preStageFrame?.cgRect,
                    currentFrame: currentFrame
                ) {
                    _ = AccessibilityBridge.shared.setWindowFrame(windowID: wid, ownerPID: pid, frame: target)
                }
            }
        }

        edgeTuckedWindowIDs.removeAll()
        _ = SkyLightBridge.shared.loadAndClearParkedJournal()
    }

    // MARK: - Geometry Queries

    private var activeTargetScreen: NSScreen? {
        if let managedID = activeManagedDisplayID {
            for screen in NSScreen.screens {
                if MonitorDisplayIdentity.descriptor(for: screen).displayID == managedID {
                    return screen
                }
            }
        }
        let mouse = NSEvent.mouseLocation
        if let underMouse = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) {
            return underMouse
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    public var primaryFullDisplayCGRect: CGRect {
        guard let screen = activeTargetScreen else {
            return CGRect(x: 0, y: 0, width: 1728, height: 1117)
        }
        return ScreenCoordinateConverter.appKitToCG(screen.frame)
    }

    public var primaryVisibleDisplayCGRect: CGRect {
        guard let screen = activeTargetScreen else {
            return CGRect(x: 0, y: 28, width: 1728, height: 1089)
        }
        return ScreenCoordinateConverter.appKitToCG(screen.visibleFrame)
    }

    public func requestEmptyStageRailFrontOrder(for side: StageSide) {
        pendingEmptyStageRailFrontOrderSides.insert(side)
    }

    public func consumePendingEmptyStageRailFrontOrder(for side: StageSide) -> Bool {
        pendingEmptyStageRailFrontOrderSides.remove(side) != nil
    }

    public func pulseHighlightRail() {
        guard isSideStageActiveForCurrentDisplays else { return }
        if !settings.rightStageEnabled && !settings.leftStageEnabled {
            settings.rightStageEnabled = true
        }
        if settings.rightStageEnabled && settings.rightRailCollapsed {
            settings.rightRailCollapsed = false
        }
        for side in StageSide.allCases where settings.isSideEnabled(side) {
            requestEmptyStageRailFrontOrder(for: side)
        }
        isRailSpotlightElevated = true
        spotlightElevationTask?.cancel()
        spotlightElevationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1650))
            guard !Task.isCancelled, let self else { return }
            self.isRailSpotlightElevated = false
            self.onPanelsNeedSync?()
        }
        settings.railHighlightPulseCount &+= 1
        onPanelsNeedSync?()
    }

    public func geometry(for side: StageSide) -> StageSideGeometry {
        let pullProgress: CGFloat = (dragMonitor.activeEdgePull?.side == side)
            ? (dragMonitor.activeEdgePull?.progress ?? 0.0)
            : 0.0
        let hiddenAtRest = !settings.isSideEnabled(side) || settings.isRailCollapsed(for: side)
        let isPeeking = settings.isSideEnabled(side) && (dragMonitor.peekingRailSide == side)

        let oppositeSide: StageSide = (side == .right) ? .left : .right
        let oppositeDockedRailWidth: CGFloat = {
            guard settings.isSideEnabled(oppositeSide),
                  settings.railLayoutMode == .dockedBesideStage,
                  !settings.isRailCollapsed(for: oppositeSide) else {
                return 0.0
            }
            let oppThumbW = round(CGFloat(min(
                AppSettings.maxThumbnailWidth,
                max(AppSettings.minThumbnailWidth, settings.thumbnailWidth(for: oppositeSide))
            )))
            return oppThumbW + ThumbnailDeckLayout.cardInnerPadding * 2.0
        }()

        return StageSideGeometry.compute(
            side: side,
            fullDisplayCGRect: primaryFullDisplayCGRect,
            visibleDisplayCGRect: primaryVisibleDisplayCGRect,
            stageWidthFraction: settings.stageWidthFraction(for: side),
            isCoupledSplitScreen: settings.isFullSplitScreenActive,
            thumbnailWidth: settings.thumbnailWidth(for: side),
            railLayoutMode: settings.railLayoutMode,
            isRailCollapsed: hiddenAtRest,
            isRailPeekingOverlay: isPeeking,
            edgePullRevealProgress: pullProgress,
            outerMargin: settings.stageOuterMargin,
            oppositeDockedRailWidth: oppositeDockedRailWidth
        )
    }

    public var stagesCurrentlyOverlap: Bool {
        guard settings.leftStageEnabled && settings.rightStageEnabled && !settings.isFullSplitScreenActive else {
            return false
        }
        let leftRect = geometry(for: .left).stageWindowCGRect
        let rightRect = geometry(for: .right).stageWindowCGRect
        return leftRect.maxX > rightRect.minX + 1.0
    }

    public func dropZoneGeometry(for side: StageSide) -> StageSideDropZoneGeometry {
        let geom = geometry(for: side)
        let oppositeSide: StageSide = (side == .right) ? .left : .right
        let oppositeRect: CGRect? = {
            guard settings.isSideEnabled(oppositeSide) else { return nil }
            if dragMonitor.isDraggingWindow,
               let originStageID = dragMonitor.draggedOriginStageID,
               let activeOpp = activeStage(for: oppositeSide),
               activeOpp.id == originStageID,
               activeOpp.slots.count <= 1 {
                return nil
            }
            return geometry(for: oppositeSide).stageWindowCGRect
        }()
        return StageSideDropZoneGeometry.compute(
            side: side,
            stageWindowCGRect: geom.stageWindowCGRect,
            visibleDisplayCGRect: geom.visibleDisplayCGRect,
            oppositeStageWindowCGRect: oppositeRect
        )
    }

    public func enabledDropZoneGeometries() -> [StageSide: StageSideDropZoneGeometry] {
        var map: [StageSide: StageSideDropZoneGeometry] = [:]
        for side in StageSide.allCases where settings.isSideEnabled(side) {
            map[side] = dropZoneGeometry(for: side)
        }
        return map
    }

    public func enabledGeometries() -> [StageSide: StageSideGeometry] {
        var map: [StageSide: StageSideGeometry] = [:]
        for side in StageSide.allCases where settings.isSideEnabled(side) {
            map[side] = geometry(for: side)
        }
        return map
    }

    public func allEdgeGeometries() -> [StageSide: StageSideGeometry] {
        var map: [StageSide: StageSideGeometry] = [:]
        for side in StageSide.allCases {
            map[side] = geometry(for: side)
        }
        return map
    }

    // MARK: - Stage Queries

    public func stages(for side: StageSide) -> [Stage] {
        stages.filter { $0.side == side }
    }

    public func stage(by id: UUID) -> Stage? {
        stages.first { $0.id == id }
    }

    public func activeStage(for side: StageSide) -> Stage? {
        guard let id = activeStageIDBySide[side] else { return nil }
        return stages.first { $0.id == id && $0.side == side }
    }

    public func activePinnedWindow(for side: StageSide) -> CrossStagePinnedWindow? {
        guard settings.isSideEnabled(side) else { return nil }
        return pinnedWindowsBySide[side]
    }

    public func maxAllowedWindowX(for side: StageSide, geom: StageSideGeometry) -> CGFloat? {
        if settings.railLayoutMode == .dockedBesideStage {
            if side == .right && !geom.isRailCollapsed {
                return geom.railCGRect.minX
            }
            if side == .left && settings.rightStageEnabled && !settings.rightRailCollapsed {
                return geometry(for: .right).railCGRect.minX
            }
        }
        return nil
    }

    public func resolvedStageLayout(
        for stage: Stage?,
        side: StageSide,
        geom: StageSideGeometry? = nil,
        requireLiveConnectedPin: Bool = true
    ) -> CrossStageResolvedLayout {
        let g = geom ?? geometry(for: side)
        return CrossStagePinLayout.computeLayout(
            stageWindowCGRect: g.stageWindowCGRect,
            defaultBoundaryHandleCGRect: g.stageBoundaryHandleCGRect,
            side: side,
            pinned: activePinnedWindow(for: side),
            gap: CGFloat(settings.windowGap),
            stage: stage,
            activeSlotFilter: stage.map { Set($0.liveSlots.map(\.id)) },
            requireLiveConnectedPin: requireLiveConnectedPin
        )
    }

    private func ensureValidActiveStages() {
        for side in StageSide.allCases {
            let sideStages = stages(for: side)
            if let currentID = activeStageIDBySide[side],
               sideStages.contains(where: { $0.id == currentID }) {
                continue
            }
            activeStageIDBySide[side] = sideStages.first?.id
        }
    }

    // MARK: - Stage Creation, Switching, Pinning & Management

    @discardableResult
    public func createEmptyStage(on side: StageSide, activate: Bool = true) -> Stage {
        if !settings.isSideEnabled(side) {
            settings.setSideEnabled(side, true)
        }
        let stage = Stage(side: side, isPinned: false)
        stages.append(stage)
        if activate {
            activateStage(stage.id)
        } else {
            persistWorkspaceState()
            onPanelsNeedSync?()
        }
        return stage
    }

    public func activateStage(
        _ targetStageID: UUID,
        preferredSlotID: UUID? = nil,
        preferredFocusWindowID: UInt32? = nil
    ) {
        guard let targetIdx = stages.firstIndex(where: { $0.id == targetStageID }) else { return }
        let side = stages[targetIdx].side
        activeForegroundSide = side
        if !settings.isSideEnabled(side) {
            settings.setSideEnabled(side, true)
        }
        stages[targetIdx].lastActivatedAt = Date()

        if let preferredSlotID {
            recordLastFocusedSlot(stageID: targetStageID, slotID: preferredSlotID)
        }
        let resolvedFocusWID: UInt32? = preferredFocusWindowID
            ?? preferredSlotID.flatMap { sid in stages[targetIdx].slots.first(where: { $0.id == sid })?.runtimeWindowID }

        let previousStageID = activeStageIDBySide[side]
        if previousStageID == targetStageID {
            let current = stages[targetIdx]
            if !current.missingSlots.isEmpty {
                Task { await restoreMissingWindows(in: targetStageID) }
            }
            if current.liveSlots.isEmpty {
                requestEmptyStageRailFrontOrder(for: side)
                onPanelsNeedSync?()
            } else {
                focusLiveWindows(of: current, preferredWindowID: resolvedFocusWID)
            }
            persistWorkspaceState()
            return
        }

        let previousStage = previousStageID.flatMap { stage(by: $0) }
        let outgoingPIDs = Set(previousStage?.liveSlots.compactMap(\.ownerPID) ?? [])
        suppressFocusActivation(duration: 0.50, outgoingPIDs: outgoingPIDs)
        activeStageIDBySide[side] = targetStageID
        let incomingStage = stages[targetIdx]
        if incomingStage.liveSlots.isEmpty {
            requestEmptyStageRailFrontOrder(for: side)
        }

        // Immediately freeze the newly selected stage's thumbnails and resume live captures on the deselected stage!
        syncThumbnailMonitoring()

        // Mount Frame 0 SYNCHRONOUSLY right inside the `mouseDown` event turn
        // so `transitionPanel` is visible on screen before the async animation task even starts!
        let prepared = prepareStageSwitchTransition(
            side: side,
            outgoing: previousStage,
            incoming: incomingStage,
            preferredFocusWindowID: resolvedFocusWID
        )

        Task { @MainActor in
            if let prepared {
                await self.runPreparedStageSwitchTransition(prepared)
            }
            if !incomingStage.missingSlots.isEmpty {
                await self.restoreMissingWindows(in: targetStageID)
            }
            self.persistWorkspaceState()
            self.updateParkedRecoveryJournal()
            self.onPanelsNeedSync?()
        }
    }

    public func togglePin(stageID: UUID) {
        guard let idx = stages.firstIndex(where: { $0.id == stageID }) else { return }
        stages[idx].isPinned.toggle()
        let isNowPinned = stages[idx].isPinned
        let slots = stages[idx].slots
        if isNowPinned {
            for slot in slots {
                if let wid = slot.runtimeWindowID {
                    Task {
                        _ = await captureEngine.captureThumbnailForWindow(windowID: wid, slotID: slot.id, isPinned: true)
                    }
                }
            }
        }
        persistWorkspaceState()
        syncThumbnailMonitoring()
    }

    public func renameStage(stageID: UUID, newName: String?) {
        guard let idx = stages.firstIndex(where: { $0.id == stageID }) else { return }
        let trimmed = newName?.trimmingCharacters(in: .whitespacesAndNewlines)
        stages[idx].customName = (trimmed?.isEmpty == true) ? nil : trimmed
        persistWorkspaceState()
    }

    /// Reorders a Stage within its side's rail deck while preserving the other side's stages untouched.
    public func moveStage(stageID: UUID, toSideIndex targetSideIdx: Int) {
        guard let globalSourceIdx = stages.firstIndex(where: { $0.id == stageID }) else { return }
        let side = stages[globalSourceIdx].side
        var sideStages = stages.filter { $0.side == side }
        guard let currentSideIdx = sideStages.firstIndex(where: { $0.id == stageID }) else { return }
        let clampedTarget = min(max(0, targetSideIdx), sideStages.count - 1)
        guard clampedTarget != currentSideIdx else { return }

        let moving = sideStages.remove(at: currentSideIdx)
        sideStages.insert(moving, at: clampedTarget)

        var rebuilt: [Stage] = []
        rebuilt.reserveCapacity(stages.count)
        var sideIter = sideStages.makeIterator()
        for s in stages {
            if s.side == side {
                if let next = sideIter.next() {
                    rebuilt.append(next)
                }
            } else {
                rebuilt.append(s)
            }
        }
        stages = rebuilt
        persistWorkspaceState()
    }

    public func applyLayoutPreset(stageID: UUID, preset: StageLayoutPreset) {
        guard let idx = stages.firstIndex(where: { $0.id == stageID }) else { return }
        let slotIDs = stages[idx].slots.map(\.id)
        guard let newTree = StageLayoutNode.buildPreset(preset, slotIDs: slotIDs) else { return }
        stages[idx].layoutRoot = newTree
        let side = stages[idx].side
        persistWorkspaceState()

        if activeStageIDBySide[side] == stageID {
            let updatedStage = stages[idx]
            Task {
                await applyStageLayoutWithSmoothCrossfade(stage: updatedStage, newlyDroppedWindow: nil)
                self.onPanelsNeedSync?()
            }
        }
    }

    /// Dissolves ANY Stage (including the very first/last stage!) without closing user apps — allows 0 stages cleanly!
    public func dissolveStage(stageID: UUID) {
        guard let idx = stages.firstIndex(where: { $0.id == stageID }) else { return }
        let removed = stages.remove(at: idx)
        railCardGlobalCGRects.removeValue(forKey: stageID)
        let side = removed.side
        let geom = geometry(for: side)

        markProgrammaticWindowMutation()
        for (i, slot) in removed.slots.enumerated() {
            captureEngine.removeSlotCache(slotID: slot.id)
            if let wid = slot.runtimeWindowID, let pid = slot.ownerPID {
                unhideAndUnparkWindow(wid: wid, pid: pid)
                let savedPreRect = slot.preStageFrame?.cgRect
                let fallbackRect: CGRect
                if let saved = savedPreRect, !Self.isWindowStrandedOffScreen(saved) {
                    fallbackRect = saved
                } else {
                    fallbackRect = CGRect(
                        x: geom.visibleDisplayCGRect.minX + 80 + CGFloat(i * 32),
                        y: geom.visibleDisplayCGRect.minY + 60 + CGFloat(i * 28),
                        width: min(920, geom.stageWindowCGRect.width),
                        height: min(700, geom.stageWindowCGRect.height * 0.82)
                    )
                }
                _ = AccessibilityBridge.shared.setWindowFrame(windowID: wid, ownerPID: pid, frame: fallbackRect)
            }
        }

        if activeStageIDBySide[side] == stageID {
            let remaining = stages(for: side)
            if let next = remaining.first {
                activeStageIDBySide[side] = next.id
                Task {
                    await performStageSwitchTransition(side: side, outgoing: nil, incoming: next)
                    self.onPanelsNeedSync?()
                }
            } else {
                // Allow 0 stages cleanly when the user closes all stages!
                activeStageIDBySide[side] = nil
            }
        }

        persistWorkspaceState()
        syncThumbnailMonitoring()
        updateParkedRecoveryJournal()
        onPanelsNeedSync?()
    }

    // MARK: - Drag & Drop Commit & Detach

    private func configureDragMonitorBindings() {
        dragMonitor.isSideStageActiveProvider = { [weak self] in
            self?.isSideStageActiveForCurrentDisplays ?? false
        }
        dragMonitor.ownInteractiveWindowNumbers = { [weak self] in
            self?.interactivePanelWindowNumbersProvider() ?? []
        }
        dragMonitor.lookupOriginStageForWindow = { [weak self] wid in
            guard let self else { return nil }
            for stage in self.stages {
                if let slot = stage.slots.first(where: { $0.runtimeWindowID == wid }) {
                    return (stage.id, slot.id, stage.side)
                }
            }
            return nil
        }
        dragMonitor.lookupPinnedWindow = { [weak self] wid in
            guard let self else { return nil }
            for (side, pin) in self.pinnedWindowsBySide where pin.slot.runtimeWindowID == wid {
                return (side, pin.edge)
            }
            return nil
        }
        dragMonitor.activeGeometriesProvider = { [weak self] in
            self?.enabledGeometries() ?? [:]
        }
        dragMonitor.allScreenEdgeGeometriesProvider = { [weak self] in
            self?.allEdgeGeometries() ?? [:]
        }
        dragMonitor.dropZoneGeometriesProvider = { [weak self] in
            self?.enabledDropZoneGeometries() ?? [:]
        }
        dragMonitor.activeStageProvider = { [weak self] side in
            self?.activeStage(for: side)
        }
        dragMonitor.stageByIDProvider = { [weak self] id in
            self?.stage(by: id)
        }
        dragMonitor.canKeepEdgePeekOpenForSide = { [weak self] side in
            guard let self else { return false }
            return self.settings.edgePushPopUpEnabled
                && self.settings.isSideEnabled(side)
        }
        dragMonitor.canEdgePeekForSide = { [weak self] side in
            guard let self else { return false }
            guard self.settings.edgePushPopUpEnabled && self.settings.isSideEnabled(side) else { return false }
            if self.settings.isRailCollapsed(for: side) {
                return true
            }
            guard self.settings.railLayoutMode == .dockedBesideStage,
                  let railWID = self.railPanelWindowIDProvider(side),
                  railWID > 0 else {
                return false
            }
            let railRect = self.geometry(for: side).railCGRect
            return AccessibilityBridge.shared.isWindowOccludedByHigherNormalWindow(
                windowID: railWID,
                targetRect: railRect
            )
        }
        dragMonitor.railHitTester = { [weak self] cgPoint in
            guard let self else { return nil }
            for side in StageSide.allCases where self.settings.isSideEnabled(side) {
                let geom = self.geometry(for: side)
                guard geom.isRailCurrentlyVisible else { continue }
                guard geom.railCGRect.insetBy(dx: -4, dy: -4).contains(cgPoint) else { continue }

                // Check stages in reverse order so top stacked deck cards win hit-testing;
                // hovering near top control bar or empty rail space creates a New Stage!
                for stage in self.stages.reversed() where stage.side == side {
                    if let entry = self.railCardGlobalCGRects[stage.id], entry.cardRect.contains(cgPoint) {
                        return (side, stage.id)
                    }
                }
                return (side, nil)
            }
            return nil
        }
        dragMonitor.onUserClickedOutsidePanels = { [weak self] in
            guard let self else { return }
            self.focusClickProbeTask?.cancel()
            self.focusClickProbeTask = Task { @MainActor [weak self] in
                for delayMs in [35, 110] {
                    try? await Task.sleep(for: .milliseconds(delayMs))
                    guard !Task.isCancelled, let self, !self.dragMonitor.isDraggingWindow else { return }
                    self.refreshCurrentFocusedWindowState()
                    self.onPanelsNeedSync?()
                }
            }
        }
        dragMonitor.onWindowDragStarted = { [weak self] session in
            guard let self else { return }
            Task {
                _ = await self.captureEngine.captureThumbnailForWindow(windowID: session.windowID)
            }
            self.onPanelsNeedSync?()
        }
        dragMonitor.onCommitDrop = { [weak self] session, target in
            self?.handleCommittedWindowDrop(session: session, target: target)
        }
        dragMonitor.onCommitDetachFromStage = { [weak self] stageID, slotID, wid, pid in
            self?.handleDetachedWindow(stageID: stageID, slotID: slotID, windowID: wid, ownerPID: pid)
        }
        dragMonitor.onCommitDetachPinnedWindow = { [weak self] pinnedSide, wid, pid in
            self?.handleDetachedPinnedWindow(side: pinnedSide, windowID: wid, ownerPID: pid)
        }
        dragMonitor.onMouseUpVerifyStagedWindowPositions = { [weak self] in
            self?.verifyActiveStagedWindowsDidNotMoveOutOnMouseUp()
        }
        dragMonitor.onEdgePullCompleted = { [weak self] side, shouldOpen in
            guard let self else { return }
            if shouldOpen {
                if !self.settings.isSideEnabled(side) {
                    self.settings.setSideEnabled(side, true)
                }
                self.dragMonitor.dismissEdgePeek()
                self.settings.setRailCollapsed(false, for: side)
                self.layoutActiveStagesImmediately(animated: true)
            }
            self.onPanelsNeedSync?()
        }
    }

    private func handleCommittedWindowDrop(session: WindowDragSession, target: ComposerHoverTarget) {
        guard permissions.hasAccessibility else {
            return
        }
        if !settings.isSideEnabled(target.side) {
            settings.setSideEnabled(target.side, true)
        }

        let inspected = AccessibilityBridge.shared.inspectWindow(
            windowID: session.windowID,
            ownerPID: session.ownerPID,
            includeBrowserURL: true
        )
        let fp = WindowFingerprint(
            bundleIdentifier: session.bundleIdentifier,
            appName: session.appName,
            appBundlePath: inspected?.appBundlePath ?? NSRunningApplication(processIdentifier: session.ownerPID)?.bundleURL?.path,
            windowTitle: inspected?.title ?? session.windowTitle,
            documentURL: inspected?.documentURL,
            browserMetadata: inspected?.axDetectedURL.map { BrowserWindowMetadata(activeURL: $0, tabURLs: [$0]) },
            windowOrdinalHint: inspected?.windowOrdinal ?? 0
        )

        var preservedPreStageFrame: CodableRect? = CodableRect(session.initialWindowFrame)
        var slotIDToUse = UUID()

        // If dragged from an existing cross-stage pinned slot, detach from that pinned slot first
        if let originPinSide = session.originPinnedSide,
           let existingPin = pinnedWindowsBySide[originPinSide],
           existingPin.slot.runtimeWindowID == session.windowID {
            preservedPreStageFrame = existingPin.slot.preStageFrame ?? preservedPreStageFrame
            slotIDToUse = existingPin.slot.id
            pinnedWindowsBySide.removeValue(forKey: originPinSide)
            if originPinSide != target.side, let oldActive = activeStage(for: originPinSide), !oldActive.isEmpty {
                Task {
                    await applyStageLayoutWithSmoothCrossfade(stage: oldActive, newlyDroppedWindow: nil)
                }
            }
        }

        var isRemovingFromSameStageForPin = false
        if case .pinAcrossAllStages = target.operation {
            isRemovingFromSameStageForPin = true
        }

        if let originStageID = session.originStageID,
           let originSlotID = session.originSlotID,
           let originIdx = stages.firstIndex(where: { $0.id == originStageID }) {
            preservedPreStageFrame = stages[originIdx].slots.first(where: { $0.id == originSlotID })?.preStageFrame ?? preservedPreStageFrame

            if !isRemovingFromSameStageForPin && originStageID == target.targetStageID && target.operation != .newStage {
                slotIDToUse = originSlotID
            } else {
                stages[originIdx].slots.removeAll { $0.id == originSlotID }
                stages[originIdx].layoutRoot = stages[originIdx].layoutRoot?.removing(slotID: originSlotID)
                stages[originIdx].sanitizeLayoutTree()
                let updatedOldStage = stages[originIdx]
                if activeStageIDBySide[updatedOldStage.side] == updatedOldStage.id && updatedOldStage.side != target.side {
                    Task {
                        await applyStageLayoutWithSmoothCrossfade(stage: updatedOldStage, newlyDroppedWindow: nil)
                    }
                }
            }
        }

        let newSlot = WindowSlot(
            id: slotIDToUse,
            runtimeWindowID: session.windowID,
            ownerPID: session.ownerPID,
            inNativeFullScreen: false,
            preStageFrame: preservedPreStageFrame,
            fingerprint: fp
        )

        // Special Operation: Pin Window Across ALL Stages on `target.side`!
        if case .pinAcrossAllStages(let edge) = target.operation {
            let geom = geometry(for: target.side)
            // If another window was previously pinned on `target.side`, restore it cleanly onto the desktop
            if let replacedPin = pinnedWindowsBySide[target.side],
               replacedPin.slot.runtimeWindowID != session.windowID {
                captureEngine.removeSlotCache(slotID: replacedPin.slot.id)
                if let oldWID = replacedPin.slot.runtimeWindowID, let oldPID = replacedPin.slot.ownerPID {
                    unhideAndUnparkWindow(wid: oldWID, pid: oldPID)
                    let fallback = replacedPin.slot.preStageFrame?.cgRect ?? CGRect(
                        x: geom.visibleDisplayCGRect.minX + 72,
                        y: geom.visibleDisplayCGRect.minY + 64,
                        width: min(880, geom.stageWindowCGRect.width),
                        height: min(640, geom.stageWindowCGRect.height * 0.72)
                    )
                    _ = AccessibilityBridge.shared.setWindowFrame(windowID: oldWID, ownerPID: oldPID, frame: fallback)
                }
            }

            let currentLiveBounds = AccessibilityBridge.shared.getWindowFrame(
                windowID: session.windowID,
                ownerPID: session.ownerPID
            ) ?? session.initialWindowFrame
            let wasAlreadyFullStage = (session.originStageID != nil
                && abs(session.initialWindowFrame.height - geom.stageWindowCGRect.height) <= 14.0)
            let reservedH = CrossStagePinLayout.defaultPinnedHeight(
                windowHeight: currentLiveBounds.height,
                stageHeight: geom.stageWindowCGRect.height,
                isAlreadyFullStageWindow: wasAlreadyFullStage,
                gap: CGFloat(settings.windowGap)
            )
            let defaultAlign: PinnedHorizontalAlignment = (target.side == .right) ? .trailing : .leading

            pinnedWindowsBySide[target.side] = CrossStagePinnedWindow(
                side: target.side,
                edge: edge,
                slot: newSlot,
                reservedHeight: Double(reservedH),
                customWidth: nil,
                horizontalAlignment: defaultAlign
            )
            currentlyFocusedWindowID = session.windowID

            let activeOnSide = activeStage(for: target.side)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(24))
                let refreshedGeom = self.geometry(for: target.side)
                let resolved = self.resolvedStageLayout(for: activeOnSide, side: target.side, geom: refreshedGeom)
                self.markProgrammaticWindowMutation(duration: 0.45)
                if let pinRect = resolved.pinnedWindowRect {
                    self.unhideAndUnparkWindow(wid: session.windowID, pid: session.ownerPID)
                    _ = AccessibilityBridge.shared.setWindowFrame(
                        windowID: session.windowID,
                        ownerPID: session.ownerPID,
                        frame: pinRect,
                        maxAllowedX: self.maxAllowedWindowX(for: target.side, geom: refreshedGeom)
                    )
                    AccessibilityBridge.shared.raiseWindow(
                        windowID: session.windowID,
                        ownerPID: session.ownerPID,
                        makeKey: true,
                        protectedStageWIDs: self.activeStageWindowIDs()
                    )
                }
                if let activeOnSide, !activeOnSide.liveSlots.isEmpty {
                    await self.applyStageLayoutWithSmoothCrossfade(stage: activeOnSide, newlyDroppedWindow: nil)
                }
                self.syncThumbnailMonitoring()
                self.persistWorkspaceState()
                self.updateParkedRecoveryJournal()
                self.onPanelsNeedSync?()
            }
            return
        }

        var targetStageIDToActivate: UUID

        if target.operation == .newStage || target.targetStageID == nil {
            let created = Stage(
                side: target.side,
                isPinned: false,
                slots: [newSlot],
                layoutRoot: .leaf(slotID: newSlot.id),
                lastFocusedSlotID: newSlot.id
            )
            stages.append(created)
            targetStageIDToActivate = created.id
        } else if let existingID = target.targetStageID,
                  let sIdx = stages.firstIndex(where: { $0.id == existingID }) {
            if let existingSlotIdx = stages[sIdx].slots.firstIndex(where: { $0.id == newSlot.id }) {
                stages[sIdx].slots[existingSlotIdx] = newSlot
            } else {
                stages[sIdx].slots.append(newSlot)
            }
            if let root = stages[sIdx].layoutRoot {
                stages[sIdx].layoutRoot = root.inserting(slotID: newSlot.id, operation: target.operation)
            } else {
                stages[sIdx].layoutRoot = .leaf(slotID: newSlot.id)
            }
            stages[sIdx].lastFocusedSlotID = newSlot.id
            stages[sIdx].sanitizeLayoutTree()
            targetStageIDToActivate = existingID
        } else {
            return
        }

        if fp.isBrowserWindow {
            let stageIDCopy = targetStageIDToActivate
            let slotIDCopy = newSlot.id
            Task {
                if let richMeta = await BrowserInspector.shared.inspectMetadata(
                    bundleIdentifier: fp.bundleIdentifier,
                    windowTitle: fp.windowTitle,
                    axDetectedURL: fp.browserMetadata?.activeURL
                ) {
                    if let sIdx = self.stages.firstIndex(where: { $0.id == stageIDCopy }),
                       let wIdx = self.stages[sIdx].slots.firstIndex(where: { $0.id == slotIDCopy }) {
                        self.stages[sIdx].slots[wIdx].fingerprint.browserMetadata = richMeta
                        self.persistWorkspaceState()
                    }
                }
            }
        }

        let previousActiveID = activeStageIDBySide[target.side]
        activeStageIDBySide[target.side] = targetStageIDToActivate
        currentlyFocusedWindowID = session.windowID
        guard let finalStage = stage(by: targetStageIDToActivate) else { return }

        let currentLiveBounds = AccessibilityBridge.shared.getWindowFrame(
            windowID: session.windowID,
            ownerPID: session.ownerPID
        ) ?? session.initialWindowFrame

        Task { @MainActor in
            // Let macOS finish its native mouseUp window drag transaction cleanly
            try? await Task.sleep(for: .milliseconds(24))

            await self.applyStageLayoutWithSmoothCrossfade(
                stage: finalStage,
                newlyDroppedWindow: (windowID: session.windowID, startRect: currentLiveBounds)
            )

            if let prevID = previousActiveID, prevID != targetStageIDToActivate, let outgoing = self.stage(by: prevID) {
                self.parkStageWindows(outgoing)
            }

            self.syncThumbnailMonitoring()
            self.persistWorkspaceState()
            self.updateParkedRecoveryJournal()
            self.onPanelsNeedSync?()
        }
    }

    private func handleDetachedWindow(stageID: UUID, slotID: UUID, windowID: UInt32, ownerPID: Int32) {
        manualResizeSettleTasks[windowID]?.cancel()
        manualResizeSettleTasks.removeValue(forKey: windowID)
        manualMoveDetachTasks[windowID]?.cancel()
        manualMoveDetachTasks.removeValue(forKey: windowID)
        unhideAndUnparkWindow(wid: windowID, pid: ownerPID)
        guard let idx = stages.firstIndex(where: { $0.id == stageID }) else { return }

        stages[idx].slots.removeAll { $0.id == slotID }
        stages[idx].layoutRoot = stages[idx].layoutRoot?.removing(slotID: slotID)
        stages[idx].sanitizeLayoutTree()
        captureEngine.removeSlotCache(slotID: slotID)

        // Keep the window at the exact position & size where the user just dragged it so it never jumps away
        // from the cursor and can immediately be resized/moved completely independently of the stage!
        let updatedStage = stages[idx]
        if activeStageIDBySide[updatedStage.side] == updatedStage.id && !updatedStage.isEmpty {
            Task {
                await applyStageLayoutWithSmoothCrossfade(stage: updatedStage, newlyDroppedWindow: nil)
                self.onPanelsNeedSync?()
            }
        } else {
            onPanelsNeedSync?()
        }

        syncThumbnailMonitoring()
        persistWorkspaceState()
        updateParkedRecoveryJournal()
    }

    private func handleDetachedPinnedWindow(side: StageSide, windowID: UInt32, ownerPID: Int32) {
        manualResizeSettleTasks[windowID]?.cancel()
        manualResizeSettleTasks.removeValue(forKey: windowID)
        manualMoveDetachTasks[windowID]?.cancel()
        manualMoveDetachTasks.removeValue(forKey: windowID)
        unhideAndUnparkWindow(wid: windowID, pid: ownerPID)

        guard let removed = pinnedWindowsBySide.removeValue(forKey: side) else { return }
        captureEngine.removeSlotCache(slotID: removed.slot.id)

        if let active = activeStage(for: side), !active.liveSlots.isEmpty {
            Task {
                await applyStageLayoutWithSmoothCrossfade(stage: active, newlyDroppedWindow: nil)
                self.onPanelsNeedSync?()
            }
        } else {
            onPanelsNeedSync?()
        }

        syncThumbnailMonitoring()
        persistWorkspaceState()
        updateParkedRecoveryJournal()
    }

    public func unpinCrossStageWindow(for side: StageSide, restoreToPreStageFrame: Bool = true) {
        guard let removed = pinnedWindowsBySide.removeValue(forKey: side) else { return }
        captureEngine.removeSlotCache(slotID: removed.slot.id)
        let geom = geometry(for: side)

        if restoreToPreStageFrame, let wid = removed.slot.runtimeWindowID, let pid = removed.slot.ownerPID {
            markProgrammaticWindowMutation(duration: 0.35)
            unhideAndUnparkWindow(wid: wid, pid: pid)
            let saved = removed.slot.preStageFrame?.cgRect
            let fallback: CGRect
            if let saved, !Self.isWindowStrandedOffScreen(saved) {
                fallback = saved
            } else {
                fallback = CGRect(
                    x: geom.visibleDisplayCGRect.minX + 84,
                    y: geom.visibleDisplayCGRect.minY + 68,
                    width: min(880, geom.stageWindowCGRect.width),
                    height: min(620, geom.stageWindowCGRect.height * 0.68)
                )
            }
            _ = AccessibilityBridge.shared.setWindowFrame(windowID: wid, ownerPID: pid, frame: fallback)
        }

        if let active = activeStage(for: side), !active.liveSlots.isEmpty {
            Task {
                await applyStageLayoutWithSmoothCrossfade(stage: active, newlyDroppedWindow: nil)
                self.onPanelsNeedSync?()
            }
        } else {
            onPanelsNeedSync?()
        }

        syncThumbnailMonitoring()
        persistWorkspaceState()
        updateParkedRecoveryJournal()
    }

    public func focusPinnedWindow(for side: StageSide) {
        guard let pin = pinnedWindowsBySide[side],
              let wid = pin.slot.runtimeWindowID,
              let pid = pin.slot.ownerPID else { return }
        suppressFocusActivation(duration: 0.40)
        lockProgrammaticFocus(windowID: wid)
        unhideAndUnparkWindow(wid: wid, pid: pid)
        AccessibilityBridge.shared.unminimizeWindowIfNeeded(windowID: wid, ownerPID: pid)
        AccessibilityBridge.shared.raiseWindow(
            windowID: wid,
            ownerPID: pid,
            makeKey: true,
            protectedStageWIDs: activeStageWindowIDs()
        )
        scheduleFocusReaffirmation(windowID: wid, ownerPID: pid)
        onPanelsNeedSync?()
    }

    // MARK: - Interactive Stage Width, Sidebar Rail, Split & Pinned Divider Dragging (Live ~35fps Content Reflow!)

    private func submitLiveActiveStageFrames(sides: [StageSide], immediateFlush: Bool) {
        markProgrammaticWindowMutation(duration: 0.45)
        var rawTargets: [(windowID: UInt32, ownerPID: Int32, frame: CGRect, maxAllowedX: CGFloat?)] = []

        for s in sides where settings.isSideEnabled(s) {
            let geom = geometry(for: s)
            let maxX = maxAllowedWindowX(for: s, geom: geom)
            let active = activeStage(for: s)
            let resolved = resolvedStageLayout(for: active, side: s, geom: geom)

            if let pin = activePinnedWindow(for: s),
               pin.isLiveActiveOnDesktop,
               let pWID = pin.slot.runtimeWindowID,
               let pPID = pin.slot.ownerPID,
               let pinRect = resolved.pinnedWindowRect {
                rawTargets.append((pWID, pPID, pinRect, maxX))
            }

            if let active {
                for slot in active.liveSlots {
                    if let wid = slot.runtimeWindowID,
                       let pid = slot.ownerPID,
                       let rect = resolved.stageTileFrames[slot.id] {
                        rawTargets.append((wid, pid, rect, maxX))
                    }
                }
            }
        }
        guard !rawTargets.isEmpty else { return }
        let prepared = AccessibilityBridge.shared.prepareLiveResizeItems(rawTargets)
        liveResizeExecutor.submit(prepared, immediateFlush: immediateFlush)
    }

    /// Expands `stageWidthFraction` automatically when a docked sidebar widens against an app whose native minimum
    /// window width exceeds `stageWindowCGRect.width` so stage windows never collide with the sidebar!
    private func expandStageWidthIfWindowClampedWider(for side: StageSide) {
        guard settings.isSideEnabled(side),
              settings.railLayoutMode == .dockedBesideStage,
              !settings.isRailCollapsed(for: side) else { return }
        let geom = geometry(for: side)
        var widestActual: CGFloat = 0

        if let pin = activePinnedWindow(for: side),
           pin.customWidth == nil,
           let pWID = pin.slot.runtimeWindowID,
           let bounds = AccessibilityBridge.shared.cgWindowBounds(for: pWID) {
            widestActual = max(widestActual, bounds.width)
        }
        if let active = activeStage(for: side), active.liveSlots.count == 1,
           let wid = active.liveSlots[0].runtimeWindowID,
           let bounds = AccessibilityBridge.shared.cgWindowBounds(for: wid) {
            widestActual = max(widestActual, bounds.width)
        }

        guard widestActual > geom.stageWindowCGRect.width + 3.0 else { return }
        let vis = geom.visibleDisplayCGRect
        let neededTotalSideW = widestActual + geom.railCGRect.width + CGFloat(settings.stageOuterMargin)
        let neededFraction = Double(neededTotalSideW / max(1.0, vis.width))
        if neededFraction > settings.stageWidthFraction(for: side) + 0.002 {
            settings.setStageWidthFraction(neededFraction, for: side)
        }
    }

    public func handleThumbnailRailResizeDrag(side: StageSide, cursorCGX: CGFloat, isEnded: Bool) {
        let vis = primaryVisibleDisplayCGRect
        let isCollapsed = settings.isRailCollapsed(for: side)
        let chromePad = Double(ThumbnailDeckLayout.cardInnerPadding * 2.0 + (isCollapsed ? StageSideGeometry.peekContainerPadding * 2.0 : 0.0))
        let rawWidth: Double
        switch side {
        case .right:
            rawWidth = Double(vis.maxX - cursorCGX) - chromePad
        case .left:
            rawWidth = Double(cursorCGX - vis.minX) - chromePad
        }

        // Dragging all the way toward the outer edge (< 44pt) collapses into Auto-Hide Edge Pop-Up mode!
        if rawWidth < 44.0 {
            isActivelyResizingRailSide = nil
            dragMonitor.dismissEdgePeek()
            settings.setRailCollapsed(true, for: side)
            submitLiveActiveStageFrames(sides: [side], immediateFlush: true)
            persistWorkspaceState()
            onPanelsNeedSync?()
            return
        }

        isActivelyResizingRailSide = isEnded ? nil : side
        settings.setClampedThumbnailWidth(rawWidth, for: side)
        submitLiveActiveStageFrames(sides: [side], immediateFlush: isEnded)

        if isEnded {
            isActivelyResizingRailSide = nil
            persistWorkspaceState()
            onPanelsNeedSync?()
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(40))
                guard let self, self.isActivelyResizingRailSide == nil else { return }
                self.expandStageWidthIfWindowClampedWider(for: side)
                self.layoutActiveStagesImmediately(animated: false)
            }
        } else {
            onPanelsNeedSync?()
        }
    }

    public func handlePinnedDividerDrag(divider: PinnedDividerGeometry, cursorCG: CGPoint, isEnded: Bool) {
        guard var pin = pinnedWindowsBySide[divider.side] else {
            activePinnedResizePreview = nil
            onPanelsNeedSync?()
            return
        }
        let B = divider.stageBounds
        let gap = CGFloat(settings.windowGap)

        switch divider.axis {
        case .verticalHeight:
            let rawH: CGFloat = (pin.edge == .top)
                ? (cursorCG.y - B.minY)
                : (B.maxY - cursorCG.y)
            let clampedH = CrossStagePinLayout.clampedPinnedHeight(rawH, stageHeight: B.height, gap: gap)
            pin.reservedHeight = Double(clampedH)

        case .horizontalWidth:
            // When full-width (`customWidth == nil`), infer horizontal alignment from the side being dragged inward!
            if pin.customWidth == nil {
                pin.horizontalAlignment = (divider.side == .right) ? .trailing : .leading
            }
            let rawW: CGFloat = (pin.horizontalAlignment == .leading)
                ? (cursorCG.x - B.minX)
                : (B.maxX - cursorCG.x)
            let clampedCustomW = CrossStagePinLayout.clampedPinnedCustomWidth(rawW, stageWidth: B.width, gap: gap)
            pin.customWidth = clampedCustomW.map(Double.init)
        }

        pinnedWindowsBySide[divider.side] = pin
        submitLiveActiveStageFrames(sides: [divider.side], immediateFlush: isEnded)

        if isEnded {
            activePinnedResizePreview = nil
            persistWorkspaceState()
            onPanelsNeedSync?()
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(40))
                guard let self, self.activePinnedResizePreview == nil else { return }
                self.layoutActiveStagesImmediately(animated: false)
            }
        } else {
            let resolved = resolvedStageLayout(for: activeStage(for: divider.side), side: divider.side)
            if let pRect = resolved.pinnedWindowRect {
                let wText = pin.customWidth == nil ? "Full Width" : "\(Int(round(pRect.width))) px"
                let label = "Pinned (\(pin.edge.displayName)) · \(wText) × \(Int(round(pRect.height))) px"
                let nextPreview = PinnedResizePreviewState(
                    side: divider.side,
                    axis: divider.axis,
                    pinnedRect: pRect,
                    remainingRect: resolved.primaryRemainingStageRect,
                    label: label
                )
                if activePinnedResizePreview != nextPreview {
                    activePinnedResizePreview = nextPreview
                    onPanelsNeedSync?()
                }
            }
        }
    }

    public func handleStageBoundaryDrag(side: StageSide, cursorCGX: CGFloat, isEnded: Bool) {
        let vis = primaryVisibleDisplayCGRect
        let rawFraction: Double
        switch side {
        case .right:
            rawFraction = Double((vis.maxX - cursorCGX) / max(1.0, vis.width))
        case .left:
            rawFraction = Double((cursorCGX - vis.minX) / max(1.0, vis.width))
        }

        // Update fraction & apply live ~35fps coalesced window resizing off `@MainActor` so browser/app contents
        // reflow smoothly as you drag!
        activeForegroundSide = side
        promoteActiveStageSideAboveOverlappingOppositeIfNeeded(side: side, anchorFocusedWindowID: nil)
        liveResizeStatusBadge = formatBoundaryResizeBadge(primarySide: side)
        settings.setStageWidthFraction(rawFraction, for: side)
        liveResizeStatusBadge = formatBoundaryResizeBadge(primarySide: side)

        let affectedSides: [StageSide] = settings.isFullSplitScreenActive ? StageSide.allCases : [side]
        submitLiveActiveStageFrames(sides: affectedSides, immediateFlush: isEnded)

        if isEnded {
            liveResizeStatusBadge = nil
            persistWorkspaceState()
            onPanelsNeedSync?()
            // Ensure final crisp pixel alignment once the background worker finishes
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(40))
                guard let self, self.liveResizeStatusBadge == nil else { return }
                self.layoutActiveStagesImmediately(animated: false)
            }
        } else {
            onPanelsNeedSync?()
        }
    }

    private func formatBoundaryResizeBadge(primarySide: StageSide) -> String {
        if settings.isFullSplitScreenActive {
            let lPct = Int(round(settings.leftStageWidthFraction * 100))
            let rPct = Int(round(settings.rightStageWidthFraction * 100))
            return "Left \(lPct)%  |  Right \(rPct)%"
        }
        let geom = geometry(for: primarySide)
        let pct = Int(round(settings.stageWidthFraction(for: primarySide) * 100))
        let px = Int(round(geom.stageWindowCGRect.width))
        return "\(primarySide.displayName) · \(pct)% (\(px) px)"
    }

    public func handleSplitDividerDrag(stageID: UUID, divider: SplitDividerGeometry, cursorCG: CGPoint, isEnded: Bool) {
        let ratio: Double
        switch divider.axis {
        case .horizontal:
            ratio = Double((cursorCG.x - divider.containerBounds.minX) / max(1.0, divider.containerBounds.width))
        case .vertical:
            ratio = Double((cursorCG.y - divider.containerBounds.minY) / max(1.0, divider.containerBounds.height))
        }
        let clamped = StageLayoutNode.clampedRatio(ratio)
        guard let idx = stages.firstIndex(where: { $0.id == stageID }) else {
            activeSplitResizePreview = nil
            onPanelsNeedSync?()
            return
        }
        let stageSide = stages[idx].side
        stages[idx].layoutRoot = stages[idx].layoutRoot?.updatingRatio(splitID: divider.splitID, newRatio: clamped)

        submitLiveActiveStageFrames(sides: [stageSide], immediateFlush: isEnded)

        if isEnded {
            activeSplitResizePreview = nil
            persistWorkspaceState()
            onPanelsNeedSync?()
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(40))
                guard let self, self.activeSplitResizePreview == nil else { return }
                self.layoutActiveStagesImmediately(animated: false)
            }
        } else {
            let nextPreview = SplitResizePreviewState(
                stageID: stageID,
                side: stageSide,
                splitID: divider.splitID,
                axis: divider.axis,
                containerBounds: divider.containerBounds,
                ratio: clamped
            )
            if activeSplitResizePreview != nextPreview {
                activeSplitResizePreview = nextPreview
                onPanelsNeedSync?()
            }
        }
    }

    // MARK: - 120Hz Flicker-Free Stage Switch & Browser Crossfade Engine

    /// Resolves the exact global preview cell rect for any Stage Card — even if the sidebar is currently auto-hidden
    /// or `StageRailView` hasn't reported geometry for a newly added card yet!
    private func resolvedPreviewArea(for stageID: UUID, side: StageSide, geom: StageSideGeometry) -> CGRect {
        if geom.isRailCurrentlyVisible, let recorded = railCardGlobalCGRects[stageID]?.previewRect {
            return recorded
        }

        let sideStages = stages(for: side)
        let topControlsOffset: CGFloat = 35.0
        let deckHeight = max(140.0, geom.railCGRect.height - topControlsOffset - 8.0)
        let showHeaders = !settings.hideThumbnailHeaders
        let topChrome = ThumbnailDeckLayout.effectiveTopChromeHeight(showHeaders: showHeaders)
        let layout = ThumbnailDeckLayout.computePlacements(
            stageIDs: sideStages.map(\.id),
            availableSize: CGSize(width: geom.thumbnailCardWidth, height: deckHeight),
            cardWidth: geom.thumbnailCardWidth,
            stageAspectRatio: geom.stageAspectRatio,
            hoveredIndex: nil,
            showHeaders: showHeaders
        )

        // When sidebar is collapsed/auto-hidden, zoom smoothly toward/from a slim strip right on that screen edge!
        let innerPad = ThumbnailDeckLayout.cardInnerPadding
        let anchorX: CGFloat
        if geom.isRailCurrentlyVisible {
            anchorX = geom.railCGRect.minX
        } else {
            anchorX = (side == .right)
                ? (geom.visibleDisplayCGRect.maxX - geom.thumbnailCardWidth * 0.35)
                : (geom.visibleDisplayCGRect.minX - geom.thumbnailCardWidth * 0.65)
        }

        if let p = layout.placements.first(where: { $0.id == stageID }) {
            return CGRect(
                x: anchorX + p.frame.minX + innerPad,
                y: geom.railCGRect.minY + topControlsOffset + p.frame.minY + topChrome,
                width: p.previewSize.width,
                height: p.previewSize.height
            )
        }

        let w = max(56.0, geom.thumbnailCardWidth - innerPad * 2.0)
        let h = round(w / max(0.4, geom.stageAspectRatio))
        return CGRect(
            x: anchorX + innerPad,
            y: geom.railCGRect.minY + topControlsOffset + topChrome,
            width: w,
            height: h
        )
    }

    /// Resolves which window in `stage` should receive focus:
    /// 1) `preferredWindowID` (e.g. exact window the user `Cmd+Tab`bed / `Cmd+~`d to),
    /// 2) `stage.lastFocusedSlotID` (whichever window in a multi-window stage was last active!),
    /// 3) `stage.liveSlots.first`.
    public func preferredSlotForFocus(in stage: Stage, preferredWindowID: UInt32? = nil) -> WindowSlot? {
        if let wid = preferredWindowID,
           let matched = stage.liveSlots.first(where: { $0.runtimeWindowID == wid }) {
            return matched
        }
        if let lastSlotID = stage.lastFocusedSlotID,
           let matched = stage.liveSlots.first(where: { $0.id == lastSlotID }) {
            return matched
        }
        return stage.liveSlots.first
    }

    /// Returns the slot in `stage` that currently holds focus (so active thumbnails dim non-focused sibling windows!).
    public func effectiveFocusedSlotID(for stage: Stage) -> UUID? {
        if let fw = currentlyFocusedWindowID {
            if let matchedInThisStage = stage.slots.first(where: { $0.runtimeWindowID == fw }) {
                return matchedInThisStage.id
            }
            for otherSide in StageSide.allCases where otherSide != stage.side && settings.isSideEnabled(otherSide) {
                if let otherActive = activeStage(for: otherSide),
                   otherActive.slots.contains(where: { $0.runtimeWindowID == fw }) {
                    return nil
                }
            }
        }
        if let last = stage.lastFocusedSlotID, stage.slots.contains(where: { $0.id == last }) {
            return last
        }
        return stage.slots.first?.id
    }

    private func lockProgrammaticFocus(windowID: UInt32?, duration: TimeInterval = 0.38) {
        guard let windowID, windowID != 0 else { return }
        if currentlyFocusedWindowID != windowID {
            currentlyFocusedWindowID = windowID
        }
        programmaticFocusLock = (windowID, CFAbsoluteTimeGetCurrent() + duration)
    }

    private func isBlockedByProgrammaticFocusLock(candidateWID: UInt32?, candidatePID: Int32) -> Bool {
        guard let lock = programmaticFocusLock else { return false }
        guard CFAbsoluteTimeGetCurrent() <= lock.until else {
            programmaticFocusLock = nil
            return false
        }
        if let wid = candidateWID {
            return wid != lock.wid
        }
        // Check if `lock.wid` belongs to a different PID in an active stage
        for side in StageSide.allCases where settings.isSideEnabled(side) {
            if let active = activeStage(for: side),
               let lockedSlot = active.liveSlots.first(where: { $0.runtimeWindowID == lock.wid }) {
                return lockedSlot.ownerPID != candidatePID
            }
        }
        return false
    }

    private func scheduleFocusReaffirmation(windowID: UInt32, ownerPID: Int32) {
        focusAffirmTask?.cancel()
        let gen = activeTransitionGeneration
        focusAffirmTask = Task { @MainActor [weak self] in
            // Re-affirm target key window after WindowServer finishes async `app.unhide()` on sibling split apps!
            try? await Task.sleep(for: .milliseconds(38))
            guard !Task.isCancelled, let self, self.activeTransitionGeneration == gen else { return }
            if self.currentlyFocusedWindowID != windowID {
                self.currentlyFocusedWindowID = windowID
            }
            AccessibilityBridge.shared.raiseWindow(
                windowID: windowID,
                ownerPID: ownerPID,
                makeKey: true,
                protectedStageWIDs: self.activeStageWindowIDs()
            )
            self.onPanelsNeedSync?()
        }
    }

    /// Returns the topmost visible `CGWindowID` belonging to the active stage on `side` (or across both sides when
    /// coupled split-screen is active), so resize handles order immediately above the stage and below higher windows!
    public func topmostVisibleStageWindowID(for side: StageSide, includeOtherSideIfCoupled: Bool = false) -> UInt32? {
        var candidates = Set<UInt32>()
        let sidesToCheck: [StageSide] = includeOtherSideIfCoupled ? StageSide.allCases : [side]
        for s in sidesToCheck where settings.isSideEnabled(s) {
            if let pin = activePinnedWindow(for: s), pin.isLiveActiveOnDesktop, let pWID = pin.slot.runtimeWindowID {
                candidates.insert(pWID)
            }
            if let active = activeStage(for: s) {
                for slot in active.liveSlots where !slot.inNativeFullScreen {
                    if let wid = slot.runtimeWindowID {
                        candidates.insert(wid)
                    }
                }
            }
        }
        return AccessibilityBridge.shared.topmostVisibleWindowID(in: candidates)
    }

    public func refreshCurrentFocusedWindowState() {
        guard let (frontPID, frontWID) = AccessibilityBridge.shared.frontmostFocusedWindow() else { return }
        if isBlockedByProgrammaticFocusLock(candidateWID: frontWID, candidatePID: frontPID) {
            return
        }
        if let wid = frontWID {
            if currentlyFocusedWindowID != wid {
                currentlyFocusedWindowID = wid
            }
            for side in StageSide.allCases where settings.isSideEnabled(side) {
                if let active = activeStage(for: side),
                   let slot = active.liveSlots.first(where: { $0.runtimeWindowID == wid }) {
                    recordLastFocusedSlot(stageID: active.id, slotID: slot.id)
                }
            }
        } else {
            for side in StageSide.allCases where settings.isSideEnabled(side) {
                if let active = activeStage(for: side),
                   let slot = active.liveSlots.first(where: { $0.ownerPID == frontPID }) {
                    // Only infer slot by PID when this app has a SINGLE window in the stage!
                    let matchingSlots = active.liveSlots.filter { $0.ownerPID == frontPID }
                    if matchingSlots.count == 1 {
                        recordLastFocusedSlot(stageID: active.id, slotID: slot.id)
                        if let wid = slot.runtimeWindowID, currentlyFocusedWindowID != wid {
                            currentlyFocusedWindowID = wid
                        }
                    }
                }
            }
        }
    }

    private func recordLastFocusedSlot(stageID: UUID, slotID: UUID) {
        guard let idx = stages.firstIndex(where: { $0.id == stageID }) else { return }
        if stages[idx].lastFocusedSlotID != slotID {
            stages[idx].lastFocusedSlotID = slotID
        }
    }

    private struct PreparedStageSwitch {
        let generation: UInt64
        let side: StageSide
        let maxAllowedX: CGFloat?
        let outgoing: Stage?
        let chosenFocusWID: UInt32?
        let pinnedTarget: (wid: UInt32, pid: Int32, rect: CGRect)?
        let incomingTargetFrames: [(slot: WindowSlot, wid: UInt32, pid: Int32, rect: CGRect)]
        let duration: Double
        let isInstantVisualSwap: Bool
    }

    private func placeAndFocusIncomingImmediately(
        _ incomingTargetFrames: [(slot: WindowSlot, wid: UInt32, pid: Int32, rect: CGRect)],
        pinnedTarget: (wid: UInt32, pid: Int32, rect: CGRect)?,
        maxAllowedX: CGFloat?,
        focusWID: UInt32?
    ) {
        let focusItem = incomingTargetFrames.first(where: { $0.wid == focusWID }) ?? incomingTargetFrames.first
        let targetWID = focusItem?.wid ?? pinnedTarget?.wid
        lockProgrammaticFocus(windowID: targetWID)

        // 0. Keep cross-stage pinned window unhidden, properly sized, and above desktop windows!
        if let pin = pinnedTarget {
            unhideAndUnparkWindow(wid: pin.wid, pid: pin.pid)
            _ = AccessibilityBridge.shared.setWindowFrame(
                windowID: pin.wid,
                ownerPID: pin.pid,
                frame: pin.rect,
                maxAllowedX: maxAllowedX
            )
            AccessibilityBridge.shared.raiseWindow(windowID: pin.wid, ownerPID: pin.pid, makeKey: focusItem == nil)
        }

        // 1. Unhide, frame, and raise (`makeKey: false`) non-focused split siblings FIRST so they sit above
        //    unstaged desktop windows, while `lockProgrammaticFocus` + `strictFocusedWindowID` block spurious events!
        for item in incomingTargetFrames where item.wid != targetWID {
            unhideAndUnparkWindow(wid: item.wid, pid: item.pid)
            _ = AccessibilityBridge.shared.setWindowFrame(
                windowID: item.wid,
                ownerPID: item.pid,
                frame: item.rect,
                maxAllowedX: maxAllowedX
            )
            AccessibilityBridge.shared.raiseWindow(windowID: item.wid, ownerPID: item.pid, makeKey: false)
        }

        // 2. Unhide, frame, and focus (`makeKey: true`) the exact target window LAST so it sits at index 0!
        if let focusItem {
            unhideAndUnparkWindow(wid: focusItem.wid, pid: focusItem.pid)
            _ = AccessibilityBridge.shared.setWindowFrame(
                windowID: focusItem.wid,
                ownerPID: focusItem.pid,
                frame: focusItem.rect,
                maxAllowedX: maxAllowedX
            )
            AccessibilityBridge.shared.raiseWindow(
                windowID: focusItem.wid,
                ownerPID: focusItem.pid,
                makeKey: true
            )
            scheduleFocusReaffirmation(windowID: focusItem.wid, ownerPID: focusItem.pid)
        }
    }

    private func prepareStageSwitchTransition(
        side: StageSide,
        outgoing: Stage?,
        incoming: Stage,
        preferredFocusWindowID: UInt32? = nil
    ) -> PreparedStageSwitch? {
        activeTransitionGeneration &+= 1
        let gen = activeTransitionGeneration
        markProgrammaticWindowMutation(duration: 0.70)
        let inactivePIDs = Set(
            stages
                .filter { !(settings.isSideEnabled($0.side) && activeStageIDBySide[$0.side] == $0.id) }
                .flatMap(\.liveSlots)
                .compactMap(\.ownerPID)
        )
        let outgoingPIDs = Set(outgoing?.liveSlots.compactMap(\.ownerPID) ?? []).union(inactivePIDs)
        suppressFocusActivation(duration: 0.65, outgoingPIDs: outgoingPIDs)

        let geom = geometry(for: side)
        let maxX = maxAllowedWindowX(for: side, geom: geom)
        let duration = settings.animationProfile.responseSeconds

        let chosenFocusSlot = preferredSlotForFocus(in: incoming, preferredWindowID: preferredFocusWindowID)
        if let chosenFocusSlot {
            recordLastFocusedSlot(stageID: incoming.id, slotID: chosenFocusSlot.id)
        }

        // Always capture fresh pre-hide thumbnails of outgoing windows right now while their `alpha == 1.0`!
        if let outgoing {
            for slot in outgoing.liveSlots {
                if let wid = slot.runtimeWindowID {
                    captureEngine.captureFreshSnapshotBeforeHiding(slotID: slot.id, windowID: wid)
                }
            }
        }

        // 1. Compute destination rects for the newly selected stage (reorganized around any cross-stage pinned window!)
        let incomingResolved = resolvedStageLayout(for: incoming, side: side, geom: geom)
        let pinnedTarget: (wid: UInt32, pid: Int32, rect: CGRect)? = {
            guard let pin = activePinnedWindow(for: side),
                  pin.isLiveActiveOnDesktop,
                  let pWID = pin.slot.runtimeWindowID,
                  let pPID = pin.slot.ownerPID,
                  let pRect = incomingResolved.pinnedWindowRect else {
                return nil
            }
            return (pWID, pPID, pRect)
        }()

        var incomingTargetFrames: [(slot: WindowSlot, wid: UInt32, pid: Int32, rect: CGRect)] = []
        for slot in incoming.liveSlots {
            guard let wid = slot.runtimeWindowID,
                  let pid = slot.ownerPID,
                  let targetRect = incomingResolved.stageTileFrames[slot.id] else { continue }
            incomingTargetFrames.append((slot, wid, pid, targetRect))
        }
        let chosenFocusWID = chosenFocusSlot?.runtimeWindowID ?? incomingTargetFrames.first?.wid

        // Instant Switch Option (`AnimationProfile.none`): swap main stage windows with zero transition proxy
        // while still routing through the seamless WindowServer focus handoff so AntiBurn never flashes bright!
        if settings.animationProfile == .none {
            activeTransitions.removeAll()
            onPanelsNeedSync?()
            if incomingTargetFrames.isEmpty && pinnedTarget == nil {
                if let outgoing {
                    parkStageWindows(outgoing, skipFreshSnapshot: true)
                }
                captureEngine.refreshAllWatchedNow()
                return nil
            }
            return PreparedStageSwitch(
                generation: gen,
                side: side,
                maxAllowedX: maxX,
                outgoing: outgoing,
                chosenFocusWID: chosenFocusWID,
                pinnedTarget: pinnedTarget,
                incomingTargetFrames: incomingTargetFrames,
                duration: 0.0,
                isInstantVisualSwap: true
            )
        }

        // 2. Outgoing stage proxies ONLY: animate the previous stage OUT of the stage (shrinking toward its sidebar cell
        //    with fast Ease-Out + Linear 100% -> 0% fade) to reveal the newly selected stage already sitting underneath!
        var proxyItems: [TransitionProxyItem] = []
        if let outgoing, let outRoot = outgoing.layoutRoot {
            let outgoingPreviewArea = resolvedPreviewArea(for: outgoing.id, side: side, geom: geom)
            let activeIDs = Set(outgoing.liveSlots.map(\.id))
            let outgoingResolved = resolvedStageLayout(for: outgoing, side: side, geom: geom)
            let (cardSubTiles, _) = outRoot.computeFrames(
                in: outgoingPreviewArea,
                gap: 1.0,
                activeSlotFilter: activeIDs
            )
            for slot in outgoing.liveSlots {
                guard let wid = slot.runtimeWindowID else { continue }
                let fromRect = outgoingResolved.stageTileFrames[slot.id] ?? outgoingResolved.primaryRemainingStageRect
                let toRect = cardSubTiles[slot.id] ?? outgoingPreviewArea
                let snap = captureEngine.instantTransitionSnapshot(
                    slotID: slot.id,
                    windowID: wid,
                    preferFreshSync: false
                )
                proxyItems.append(
                    TransitionProxyItem(
                        windowID: wid,
                        appIconBundleID: slot.fingerprint.bundleIdentifier,
                        title: slot.fingerprint.windowTitle.isEmpty ? slot.fingerprint.appName : slot.fingerprint.windowTitle,
                        beforeImage: snap,
                        fromGlobalCGRect: fromRect,
                        toGlobalCGRect: toRect,
                        targetOpacity: 0.0,
                        linearFadeDuringFlight: true,
                        animationDuration: duration
                    )
                )
            }
        }

        // If the previous stage was empty (no outgoing windows to animate out), still perform seamless focus handoff!
        guard !proxyItems.isEmpty else {
            activeTransitions.removeAll()
            onPanelsNeedSync?()
            if incomingTargetFrames.isEmpty && pinnedTarget == nil {
                if let outgoing {
                    parkStageWindows(outgoing, skipFreshSnapshot: true)
                }
                captureEngine.refreshAllWatchedNow()
                return nil
            }
            return PreparedStageSwitch(
                generation: gen,
                side: side,
                maxAllowedX: maxX,
                outgoing: outgoing,
                chosenFocusWID: chosenFocusWID,
                pinnedTarget: pinnedTarget,
                incomingTargetFrames: incomingTargetFrames,
                duration: 0.0,
                isInstantVisualSwap: true
            )
        }

        // 3. Commit Frame 0 of the outgoing proxy SYNCHRONOUSLY inside `mouseDown` (< 0.5ms total!) & flush CoreAnimation!
        activeTransitions = proxyItems
        onPanelsNeedSync?()
        CATransaction.flush()

        return PreparedStageSwitch(
            generation: gen,
            side: side,
            maxAllowedX: maxX,
            outgoing: outgoing,
            chosenFocusWID: chosenFocusWID,
            pinnedTarget: pinnedTarget,
            incomingTargetFrames: incomingTargetFrames,
            duration: duration,
            isInstantVisualSwap: false
        )
    }

    private func runPreparedStageSwitchTransition(_ prep: PreparedStageSwitch) async {
        let gen = prep.generation
        let flightStart = CFAbsoluteTimeGetCurrent()

        if !prep.isInstantVisualSwap {
            // Wait strictly 1 VSync tick (8ms) so Frame 0 of the outgoing proxy covers the stage, then start the proxy fade-out immediately!
            try? await Task.sleep(for: .milliseconds(8))
            guard activeTransitionGeneration == gen else { return }

            for i in activeTransitions.indices {
                activeTransitions[i].animateToTarget = true
                activeTransitions[i].fadeOutProxy = true
            }
            CATransaction.flush()
        }

        // 4. Seamless Focus Handoff (Zero AntiBurn Full-Screen Bright Flash):
        //    - Unhide & raise the incoming stage window FIRST while keeping outgoing unhidden at index 0 until incoming
        //      is confirmed topmost in `CGWindowList` (so no background desktop window ever becomes index 0 during async `unhide()`!).
        //    - The instant incoming reaches index 0, veil outgoing in-place (`alpha = 0.0`) WITHOUT calling `app.hide()` yet
        //      (because `app.hide()` pushes `oldWID` to the back of WindowServer's z-order, which would drag AntiBurn's `bWin`
        //      behind all desktop windows during AntiBurn's 150ms `windowSwitchProgress`!).
        //    - Defer `app.hide()` to `+185ms` after focus handoff when AntiBurn's 150ms transition is already finished (`== 1.0`).
        placeAndFocusIncomingImmediately(
            prep.incomingTargetFrames,
            pinnedTarget: prep.pinnedTarget,
            maxAllowedX: prep.maxAllowedX,
            focusWID: prep.chosenFocusWID
        )

        if let focusItem = prep.incomingTargetFrames.first(where: { $0.wid == prep.chosenFocusWID }) ?? prep.incomingTargetFrames.first {
            let siblingWIDs = prep.incomingTargetFrames.compactMap { $0.wid == focusItem.wid ? nil : $0.wid }
            var attempts = 0
            while attempts < 24 {
                guard let targetApp = NSRunningApplication(processIdentifier: focusItem.pid),
                      !targetApp.isTerminated else {
                    break
                }
                if AccessibilityBridge.shared.isTopmostOnScreenStandardWindow(
                    windowID: focusItem.wid,
                    ownerPID: focusItem.pid
                ) {
                    break
                }
                try? await Task.sleep(for: .milliseconds(4))
                guard activeTransitionGeneration == gen else { return }
                for item in prep.incomingTargetFrames where item.wid != focusItem.wid {
                    AccessibilityBridge.shared.setApplicationHidden(pid: item.pid, hidden: false)
                }
                AccessibilityBridge.shared.raiseWindow(
                    windowID: focusItem.wid,
                    ownerPID: focusItem.pid,
                    makeKey: true,
                    protectedStageWIDs: activeStageWindowIDs()
                )
                attempts += 1
            }

            veilInactiveStageWindowsInPlace()
            onPanelsNeedSync?()
            scheduleDeferredInactiveStagesPark(afterMilliseconds: 185)

            if !siblingWIDs.isEmpty {
                let siblingPairs = prep.incomingTargetFrames
                    .filter { $0.wid != focusItem.wid }
                    .map { (wid: $0.wid, pid: $0.pid) }
                // Ensure any split sibling whose `app.unhide()` settled a few ms after `focusItem` rises above desktop windows
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(36))
                    guard let self, self.activeTransitionGeneration == gen else { return }
                    for sib in siblingPairs {
                        AccessibilityBridge.shared.raiseWindow(windowID: sib.wid, ownerPID: sib.pid, makeKey: false)
                    }
                    AccessibilityBridge.shared.raiseWindow(
                        windowID: focusItem.wid,
                        ownerPID: focusItem.pid,
                        makeKey: true
                    )
                    self.onPanelsNeedSync?()
                }
            }
        } else if let outgoing = prep.outgoing {
            parkStageWindows(outgoing, skipFreshSnapshot: true)
        }

        if prep.isInstantVisualSwap {
            captureEngine.refreshAllWatchedNow()
            return
        }

        let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - flightStart) * 1000)
        let totalDurationMs = Int(prep.duration * 1000) + 14
        let remainingMs = totalDurationMs - elapsedMs
        if remainingMs > 0 {
            try? await Task.sleep(for: .milliseconds(remainingMs))
        }
        guard activeTransitionGeneration == gen else { return }

        activeTransitions.removeAll()
        onPanelsNeedSync?()
        captureEngine.refreshAllWatchedNow()
    }

    private func performStageSwitchTransition(
        side: StageSide,
        outgoing: Stage?,
        incoming: Stage,
        preferredFocusWindowID: UInt32? = nil
    ) async {
        guard let prepared = prepareStageSwitchTransition(
            side: side,
            outgoing: outgoing,
            incoming: incoming,
            preferredFocusWindowID: preferredFocusWindowID
        ) else { return }
        await runPreparedStageSwitchTransition(prepared)
    }

    /// Smoothly resizes & repositions windows within an active stage using Fast Ease-Out + Hardware Crossfade
    /// so browsers, Electron apps, and IDEs never exhibit frame-by-frame resize jitter.
    public func applyStageLayoutWithSmoothCrossfade(
        stage: Stage,
        newlyDroppedWindow: (windowID: UInt32, startRect: CGRect)?
    ) async {
        guard stage.layoutRoot != nil else { return }
        activeTransitionGeneration &+= 1
        let gen = activeTransitionGeneration
        markProgrammaticWindowMutation(duration: 0.60)
        suppressFocusActivation(duration: 0.60)

        let geom = geometry(for: stage.side)
        let maxX = maxAllowedWindowX(for: stage.side, geom: geom)
        let duration = settings.animationProfile.responseSeconds
        let resolved = resolvedStageLayout(for: stage, side: stage.side, geom: geom)
        let targetTiles = resolved.stageTileFrames

        // Keep any cross-stage pinned window on `stage.side` framed cleanly in its reserved split!
        if let pin = activePinnedWindow(for: stage.side),
           pin.isLiveActiveOnDesktop,
           let pWID = pin.slot.runtimeWindowID,
           let pPID = pin.slot.ownerPID,
           let pRect = resolved.pinnedWindowRect {
            unhideAndUnparkWindow(wid: pWID, pid: pPID)
            _ = AccessibilityBridge.shared.setWindowFrame(
                windowID: pWID,
                ownerPID: pPID,
                frame: pRect,
                maxAllowedX: maxX
            )
            AccessibilityBridge.shared.raiseWindow(windowID: pWID, ownerPID: pPID, makeKey: false)
        }

        let focusSlot = preferredSlotForFocus(in: stage, preferredWindowID: newlyDroppedWindow?.windowID)
        if let focusSlot {
            recordLastFocusedSlot(stageID: stage.id, slotID: focusSlot.id)
        }
        let focusWID = focusSlot?.runtimeWindowID

        var proxies: [TransitionProxyItem] = []
        var workItems: [(slot: WindowSlot, wid: UInt32, pid: Int32, targetRect: CGRect, proxyID: UUID)] = []

        for slot in stage.liveSlots {
            guard let wid = slot.runtimeWindowID,
                  let pid = slot.ownerPID,
                  let targetRect = targetTiles[slot.id] else { continue }

            let startRect: CGRect
            if let dropped = newlyDroppedWindow, dropped.windowID == wid {
                startRect = dropped.startRect
            } else {
                startRect = AccessibilityBridge.shared.getWindowFrame(windowID: wid, ownerPID: pid) ?? targetRect
            }

            let beforeImg: CGImage?
            if let live = await captureEngine.captureHighResTransitionSnapshot(windowID: wid) {
                beforeImg = live
            } else {
                beforeImg = captureEngine.windowThumbnails[wid] ?? captureEngine.slotThumbnails[slot.id]
            }

            let proxyID = UUID()
            proxies.append(
                TransitionProxyItem(
                    id: proxyID,
                    windowID: wid,
                    appIconBundleID: slot.fingerprint.bundleIdentifier,
                    title: slot.fingerprint.windowTitle,
                    beforeImage: beforeImg,
                    fromGlobalCGRect: startRect,
                    toGlobalCGRect: targetRect,
                    targetOpacity: 1.0,
                    linearFadeDuringFlight: false,
                    animationDuration: duration
                )
            )
            workItems.append((slot, wid, pid, targetRect, proxyID))
        }

        guard !workItems.isEmpty else { return }

        if settings.browserSmoothCrossfade && settings.animationProfile != .none {
            activeTransitions = proxies
            onPanelsNeedSync?()
            CATransaction.flush()

            try? await Task.sleep(for: .milliseconds(10))
            guard activeTransitionGeneration == gen else { return }

            // Veil real windows at alpha = 0.0, perform ONE atomic resize to targetRect, & focus immediately!
            let focusItem = workItems.first(where: { $0.wid == focusWID }) ?? workItems.first
            let targetWID = focusItem?.wid
            lockProgrammaticFocus(windowID: targetWID)

            for item in workItems where item.wid != targetWID {
                unhideAndUnparkWindow(wid: item.wid, pid: item.pid)
                _ = SkyLightBridge.shared.setWindowAlpha(item.wid, alpha: 0.0)
                _ = AccessibilityBridge.shared.setWindowFrame(
                    windowID: item.wid,
                    ownerPID: item.pid,
                    frame: item.targetRect,
                    maxAllowedX: maxX
                )
            }
            if let focusItem {
                unhideAndUnparkWindow(wid: focusItem.wid, pid: focusItem.pid)
                _ = SkyLightBridge.shared.setWindowAlpha(focusItem.wid, alpha: 0.0)
                _ = AccessibilityBridge.shared.setWindowFrame(
                    windowID: focusItem.wid,
                    ownerPID: focusItem.pid,
                    frame: focusItem.targetRect,
                    maxAllowedX: maxX
                )
                AccessibilityBridge.shared.raiseWindow(
                    windowID: focusItem.wid,
                    ownerPID: focusItem.pid,
                    makeKey: true,
                    protectedStageWIDs: activeStageWindowIDs()
                )
                scheduleFocusReaffirmation(windowID: focusItem.wid, ownerPID: focusItem.pid)
            }

            let durationMs = Int(duration * 1000)
            for i in activeTransitions.indices {
                activeTransitions[i].animateToTarget = true
            }
            CATransaction.flush()

            try? await Task.sleep(for: .milliseconds(durationMs + 8))
            guard activeTransitionGeneration == gen else { return }

            markProgrammaticWindowMutation(duration: 0.25)
            for item in workItems {
                _ = AccessibilityBridge.shared.setWindowFrame(
                    windowID: item.wid,
                    ownerPID: item.pid,
                    frame: item.targetRect,
                    maxAllowedX: maxX
                )
                _ = SkyLightBridge.shared.setWindowAlpha(item.wid, alpha: 1.0)
            }

            try? await Task.sleep(for: .milliseconds(14))
            guard activeTransitionGeneration == gen else { return }

            // Smooth GPU crossfade from `beforeImage` proxy directly into the freshly reflowed live window underneath!
            for i in activeTransitions.indices {
                activeTransitions[i].fadeOutProxy = true
            }
            try? await Task.sleep(for: .milliseconds(70))
            if activeTransitionGeneration == gen {
                activeTransitions.removeAll()
                onPanelsNeedSync?()
            }
            captureEngine.refreshAllWatchedNow()
        } else {
            markProgrammaticWindowMutation(duration: 0.30)
            let focusItem = workItems.first(where: { $0.wid == focusWID }) ?? workItems.first
            let targetWID = focusItem?.wid
            lockProgrammaticFocus(windowID: targetWID)

            for item in workItems where item.wid != targetWID {
                unhideAndUnparkWindow(wid: item.wid, pid: item.pid)
                _ = AccessibilityBridge.shared.setWindowFrame(
                    windowID: item.wid,
                    ownerPID: item.pid,
                    frame: item.targetRect,
                    maxAllowedX: maxX
                )
            }
            if let focusItem {
                unhideAndUnparkWindow(wid: focusItem.wid, pid: focusItem.pid)
                _ = AccessibilityBridge.shared.setWindowFrame(
                    windowID: focusItem.wid,
                    ownerPID: focusItem.pid,
                    frame: focusItem.targetRect,
                    maxAllowedX: maxX
                )
                AccessibilityBridge.shared.raiseWindow(
                    windowID: focusItem.wid,
                    ownerPID: focusItem.pid,
                    makeKey: true,
                    protectedStageWIDs: activeStageWindowIDs()
                )
                scheduleFocusReaffirmation(windowID: focusItem.wid, ownerPID: focusItem.pid)
            }
            captureEngine.refreshAllWatchedNow()
        }
    }

    // MARK: - In-Place Native macOS Hide & Multi-Window Same-App Fallback

    private func unhideAndUnparkWindow(wid: UInt32, pid: Int32) {
        veiledWindowGeneration.removeValue(forKey: wid)
        edgeTuckedWindowIDs.remove(wid)
        hiddenBySideStagePIDs.remove(pid)
        AccessibilityBridge.shared.setApplicationHidden(pid: pid, hidden: false)
        _ = SkyLightBridge.shared.setWindowParkedTransform(wid, parked: false)
        _ = SkyLightBridge.shared.setWindowAlpha(wid, alpha: 1.0)
    }

    private func activeStageWindowIDs() -> Set<UInt32> {
        var activeWIDs = Set<UInt32>()
        for side in StageSide.allCases where settings.isSideEnabled(side) {
            if let pin = activePinnedWindow(for: side), pin.isLiveActiveOnDesktop, let pWID = pin.slot.runtimeWindowID {
                activeWIDs.insert(pWID)
            }
            if let active = activeStage(for: side) {
                for slot in active.liveSlots {
                    if let wid = slot.runtimeWindowID {
                        activeWIDs.insert(wid)
                    }
                }
            }
        }
        return activeWIDs
    }

    /// Veils all currently-inactive stage windows at `alpha = 0.0` in-place WITHOUT calling `app.hide()` yet —
    /// keeping their WindowServer z-order right below the newly focused incoming stage (and above background desktop
    /// windows!) so AntiBurn OLED Guard's `bWin` never drops behind desktop windows during its 150ms fade!
    private func veilInactiveStageWindowsInPlace() {
        let activeWIDs = activeStageWindowIDs()
        nextVeilGeneration &+= 1
        let veilGen = nextVeilGeneration

        for stage in stages {
            let isActive = settings.isSideEnabled(stage.side) && activeStageIDBySide[stage.side] == stage.id
            guard !isActive else { continue }
            for slot in stage.liveSlots {
                guard let wid = slot.runtimeWindowID, !activeWIDs.contains(wid) else { continue }
                if let pid = slot.ownerPID, AccessibilityBridge.shared.isApplicationHidden(pid: pid) {
                    continue
                }
                if edgeTuckedWindowIDs.contains(wid) {
                    continue
                }
                veiledWindowGeneration[wid] = veilGen
                _ = SkyLightBridge.shared.setWindowAlpha(wid, alpha: 0.0)
            }
        }
    }

    private func scheduleDeferredInactiveStagesPark(afterMilliseconds delayMs: Int = 185) {
        deferredInactiveParkTask?.cancel()
        deferredInactiveParkTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, let self, !self.isSystemPoweringOff else { return }
            self.syncInactiveStagesParkingAndHiding(skipFreshSnapshot: true)
            self.updateParkedRecoveryJournal()
        }
    }

    /// Returns `true` when ALL open windows & floating call/PiP overlays of `pid` belong to inactive stages
    /// (no window or call bar of `pid` is in an active stage or visible on the desktop), so `NSRunningApplication.hide()`
    /// can hide it in-place — while NEVER hiding MS Teams / Safari / Zoom when a second window or active Call PiP is on screen!
    private func canHideApplicationInPlace(pid: Int32) -> Bool {
        for side in StageSide.allCases where settings.isSideEnabled(side) {
            if let pin = activePinnedWindow(for: side),
               pin.slot.ownerPID == pid && !pin.slot.inNativeFullScreen {
                return false
            }
            if let active = activeStage(for: side),
               active.liveSlots.contains(where: { $0.ownerPID == pid && !$0.inNativeFullScreen }) {
                return false
            }
        }
        var allStagedWIDs = Set(stages.flatMap(\.liveSlots).compactMap(\.runtimeWindowID))
        for pin in pinnedWindowsBySide.values {
            if let pWID = pin.slot.runtimeWindowID {
                allStagedWIDs.insert(pWID)
            }
        }
        if AccessibilityBridge.shared.hasAnyUnstagedVisibleWindowOnScreen(
            pid: pid,
            stagedWindowIDs: allStagedWIDs,
            parkedWindowIDs: edgeTuckedWindowIDs
        ) {
            return false
        }
        if let app = NSRunningApplication(processIdentifier: pid), !app.isHidden {
            let appWins = AccessibilityBridge.shared.windowsForApp(app: app, includeBrowserURL: false)
            if appWins.contains(where: { !allStagedWIDs.contains($0.windowID) && !$0.isMinimized }) {
                return false
            }
        }
        return true
    }

    private func parkStageWindows(_ stage: Stage, skipFreshSnapshot: Bool = false) {
        markProgrammaticWindowMutation(duration: 0.30)
        let activeWIDs = activeStageWindowIDs()
        let topActiveAnchorWID = AccessibilityBridge.shared.topmostVisibleWindowID(in: activeWIDs)
        let geom = geometry(for: stage.side)
        let maxX = maxAllowedWindowX(for: stage.side, geom: geom)
        let tileFrames = resolvedStageLayout(for: stage, side: stage.side, geom: geom).stageTileFrames

        // Hide non-frontmost apps in this stage FIRST and the frontmost app LAST so macOS never hands
        // transient focus to the other split window while deactivating the stage!
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let orderedSlots = stage.liveSlots.sorted { lhs, rhs in
            let lFront = (lhs.ownerPID == frontPID)
            let rFront = (rhs.ownerPID == frontPID)
            if lFront != rFront { return !lFront }
            return false
        }

        for slot in orderedSlots {
            guard let wid = slot.runtimeWindowID,
                  let pid = slot.ownerPID,
                  !activeWIDs.contains(wid) else { continue }
            if !skipFreshSnapshot {
                captureEngine.captureFreshSnapshotBeforeHiding(slotID: slot.id, windowID: wid)
            }

            if canHideApplicationInPlace(pid: pid) {
                // Native macOS Hide (`Cmd+H`): keep the window 100% IN PLACE at its stage coordinates!
                let veilGen = veiledWindowGeneration[wid]
                edgeTuckedWindowIDs.remove(wid)
                _ = SkyLightBridge.shared.setWindowParkedTransform(wid, parked: false)
                if let stageRect = tileFrames[slot.id] {
                    _ = AccessibilityBridge.shared.setWindowFrame(
                        windowID: wid,
                        ownerPID: pid,
                        frame: stageRect,
                        maxAllowedX: maxX
                    )
                }
                AccessibilityBridge.shared.setApplicationHidden(pid: pid, hidden: true)
                hiddenBySideStagePIDs.insert(pid)
                if let veilGen {
                    // Restore window buffer `alpha = 1.0` AFTER `app.hide()` finishes taking the window off-screen!
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .milliseconds(45))
                        guard let self, self.veiledWindowGeneration[wid] == veilGen else { return }
                        self.veiledWindowGeneration.removeValue(forKey: wid)
                        _ = SkyLightBridge.shared.setWindowAlpha(wid, alpha: 1.0)
                    }
                } else {
                    _ = SkyLightBridge.shared.setWindowAlpha(wid, alpha: 1.0)
                }
            } else {
                // Multi-window / Active Call fallback (e.g. Safari Win 2 or MS Teams Call PiP is visible on screen):
                // Park ONLY this specific window in SkyLight's compositor matrix (`+15000, +15000`) WITHOUT mutating
                // `kAXPositionAttribute` (so Teams/Electron never fights window moves or steals focus during a call!).
                veiledWindowGeneration.removeValue(forKey: wid)
                hiddenBySideStagePIDs.remove(pid)
                if AccessibilityBridge.shared.isApplicationHidden(pid: pid) {
                    AccessibilityBridge.shared.setApplicationHidden(pid: pid, hidden: false)
                }
                let transformed = SkyLightBridge.shared.setWindowParkedTransform(wid, parked: true)
                if let topActiveAnchorWID {
                    _ = SkyLightBridge.shared.orderWindowBelow(wid, relativeTo: topActiveAnchorWID)
                }
                if !transformed {
                    let winSize = tileFrames[slot.id]?.size
                        ?? AccessibilityBridge.shared.getWindowFrame(windowID: wid, ownerPID: pid)?.size
                        ?? CGSize(width: 600, height: 600)
                    let parkPt = geom.parkingOrigin(forWindowSize: winSize)
                    _ = AccessibilityBridge.shared.setWindowOrigin(windowID: wid, ownerPID: pid, origin: parkPt)
                    edgeTuckedWindowIDs.insert(wid)
                } else {
                    edgeTuckedWindowIDs.insert(wid)
                }
            }
        }
    }

    private func syncInactiveStagesParkingAndHiding(skipFreshSnapshot: Bool = false) {
        guard isSideStageActiveForCurrentDisplays else { return }
        for stage in stages {
            let isActiveOnEnabledSide = settings.isSideEnabled(stage.side) && activeStageIDBySide[stage.side] == stage.id
            if !isActiveOnEnabledSide && !stage.liveSlots.isEmpty {
                parkStageWindows(stage, skipFreshSnapshot: skipFreshSnapshot)
            }
        }
    }

    private func unparkSideWindows(_ side: StageSide) {
        markProgrammaticWindowMutation(duration: 0.35)
        let geom = geometry(for: side)
        if let pin = pinnedWindowsBySide[side], let pWID = pin.slot.runtimeWindowID, let pPID = pin.slot.ownerPID {
            unhideAndUnparkWindow(wid: pWID, pid: pPID)
        }
        for stage in stages(for: side) {
            for (idx, slot) in stage.liveSlots.enumerated() {
                guard let wid = slot.runtimeWindowID, let pid = slot.ownerPID else { continue }
                unhideAndUnparkWindow(wid: wid, pid: pid)
                if activeStageIDBySide[side] != stage.id {
                    let restoreOrigin = CGPoint(
                        x: geom.visibleDisplayCGRect.minX + 60 + CGFloat(idx * 28),
                        y: geom.visibleDisplayCGRect.minY + 60 + CGFloat(idx * 28)
                    )
                    _ = AccessibilityBridge.shared.setWindowOrigin(windowID: wid, ownerPID: pid, origin: restoreOrigin)
                }
            }
        }
    }

    private func focusLiveWindows(of stage: Stage, preferredWindowID: UInt32? = nil) {
        activeForegroundSide = stage.side
        suppressFocusActivation(duration: 0.50)
        let focusSlot = preferredSlotForFocus(in: stage, preferredWindowID: preferredWindowID)
        if let focusSlot {
            recordLastFocusedSlot(stageID: stage.id, slotID: focusSlot.id)
        }
        let targetWID = focusSlot?.runtimeWindowID
        lockProgrammaticFocus(windowID: targetWID)

        if let pin = activePinnedWindow(for: stage.side),
           pin.isLiveActiveOnDesktop,
           let pWID = pin.slot.runtimeWindowID,
           let pPID = pin.slot.ownerPID {
            unhideAndUnparkWindow(wid: pWID, pid: pPID)
            AccessibilityBridge.shared.unminimizeWindowIfNeeded(windowID: pWID, ownerPID: pPID)
            AccessibilityBridge.shared.raiseWindow(windowID: pWID, ownerPID: pPID, makeKey: focusSlot == nil)
        }

        for slot in stage.liveSlots where slot.runtimeWindowID != targetWID {
            guard let wid = slot.runtimeWindowID, let pid = slot.ownerPID else { continue }
            unhideAndUnparkWindow(wid: wid, pid: pid)
            AccessibilityBridge.shared.unminimizeWindowIfNeeded(windowID: wid, ownerPID: pid)
            AccessibilityBridge.shared.raiseWindow(windowID: wid, ownerPID: pid, makeKey: false)
        }
        if let focusSlot,
           let wid = focusSlot.runtimeWindowID,
           let pid = focusSlot.ownerPID {
            unhideAndUnparkWindow(wid: wid, pid: pid)
            AccessibilityBridge.shared.unminimizeWindowIfNeeded(windowID: wid, ownerPID: pid)
            AccessibilityBridge.shared.raiseWindow(
                windowID: wid,
                ownerPID: pid,
                makeKey: true
            )
            scheduleFocusReaffirmation(windowID: wid, ownerPID: pid)
        }
        onPanelsNeedSync?()
    }

    public func layoutActiveStagesImmediately(animated: Bool) {
        guard isSideStageActiveForCurrentDisplays else {
            onPanelsNeedSync?()
            return
        }
        let orderedSides: [StageSide] = (activeForegroundSide == .right) ? [.left, .right] : [.right, .left]
        for side in orderedSides where settings.isSideEnabled(side) {
            let geom = geometry(for: side)
            let maxX = maxAllowedWindowX(for: side, geom: geom)
            let active = activeStage(for: side)
            let resolved = resolvedStageLayout(for: active, side: side, geom: geom)

            if let pin = activePinnedWindow(for: side),
               pin.isLiveActiveOnDesktop,
               let pWID = pin.slot.runtimeWindowID,
               let pPID = pin.slot.ownerPID,
               let pinRect = resolved.pinnedWindowRect {
                markProgrammaticWindowMutation(duration: 0.30)
                unhideAndUnparkWindow(wid: pWID, pid: pPID)
                _ = AccessibilityBridge.shared.setWindowFrame(
                    windowID: pWID,
                    ownerPID: pPID,
                    frame: pinRect,
                    maxAllowedX: maxX
                )
            }

            guard let active, !active.isEmpty else { continue }
            if animated {
                Task {
                    await applyStageLayoutWithSmoothCrossfade(stage: active, newlyDroppedWindow: nil)
                }
            } else {
                markProgrammaticWindowMutation(duration: 0.30)
                for slot in active.liveSlots {
                    if let wid = slot.runtimeWindowID, let pid = slot.ownerPID, let rect = resolved.stageTileFrames[slot.id] {
                        unhideAndUnparkWindow(wid: wid, pid: pid)
                        _ = AccessibilityBridge.shared.setWindowFrame(
                            windowID: wid,
                            ownerPID: pid,
                            frame: rect,
                            maxAllowedX: maxX
                        )
                    }
                }
            }
        }
        onPanelsNeedSync?()
    }

    /// When Left and Right stages overlap, ensures all visible windows of `side`'s active stage (split siblings + cross-stage
    /// pinned window) rise together as a cohesive group above the opposite side's stage without stealing focus!
    private func promoteActiveStageSideAboveOverlappingOppositeIfNeeded(
        side: StageSide,
        anchorFocusedWindowID: UInt32?
    ) {
        activeForegroundSide = side
        guard stagesCurrentlyOverlap else { return }

        var sideWIDs: [UInt32] = []
        if let pin = activePinnedWindow(for: side), pin.isLiveActiveOnDesktop, let pWID = pin.slot.runtimeWindowID {
            sideWIDs.append(pWID)
        }
        if let active = activeStage(for: side) {
            for slot in active.liveSlots where !slot.inNativeFullScreen {
                if let wid = slot.runtimeWindowID, !sideWIDs.contains(wid) {
                    sideWIDs.append(wid)
                }
            }
        }
        guard !sideWIDs.isEmpty else { return }

        let resolvedAnchor: UInt32? = {
            if let explicit = anchorFocusedWindowID, sideWIDs.contains(explicit) {
                return explicit
            }
            return AccessibilityBridge.shared.topmostVisibleWindowID(in: Set(sideWIDs)) ?? sideWIDs.first
        }()
        guard let anchorWID = resolvedAnchor else { return }

        let oppositeSide: StageSide = (side == .right) ? .left : .right
        if anchorFocusedWindowID == nil,
           let oppTopWID = topmostVisibleStageWindowID(for: oppositeSide, includeOtherSideIfCoupled: false),
           AccessibilityBridge.shared.topmostVisibleWindowID(in: [anchorWID, oppTopWID]) == oppTopWID {
            _ = SkyLightBridge.shared.orderWindowAbove(anchorWID, relativeTo: oppTopWID)
        }

        var prevAboveWID = anchorWID
        for sibWID in sideWIDs where sibWID != anchorWID {
            _ = SkyLightBridge.shared.orderWindowBelow(sibWID, relativeTo: prevAboveWID)
            prevAboveWID = sibWID
        }
    }

    // MARK: - Window Lifecycle, Manual Resize Auto-Reflow, Fullscreen Return, & Restoration

    private func handleWindowLifecycleEvent(_ event: AccessibilityBridge.WindowLifecycleEvent) {
        switch event {
        case .appLaunched(_, _):
            Task { @MainActor in
                for delay in [300, 1200, 3000] {
                    try? await Task.sleep(for: .milliseconds(delay))
                    guard !self.isSystemPoweringOff else { return }
                    _ = self.reconcileLiveWindowsAndRestoreSlots(initialLaunch: false)
                    self.rescueStrandedOffScreenWindows()
                }
            }

        case .windowCreated(let pid, let wid):
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(180))
                self.handleNewlyCreatedWindow(pid: pid, windowID: wid)
                self.rescueStrandedOffScreenWindows()
            }

        case .windowTitleChanged:
            // If any stage or cross-stage pinned window still has waiting unbound slots, re-reconcile!
            let hasMissingPin = pinnedWindowsBySide.values.contains { !$0.slot.isLiveConnected }
            if hasMissingPin || stages.contains(where: { !$0.missingSlots.isEmpty }) {
                titleChangeReconcileTask?.cancel()
                titleChangeReconcileTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled, let self, !self.isSystemPoweringOff else { return }
                    _ = self.reconcileLiveWindowsAndRestoreSlots(initialLaunch: false)
                }
            }

        case .windowDestroyed, .appTerminated:
            scheduleClosedWindowReconciliation()

        case .windowGeometryOrFullScreenChanged(let pid, let wid):
            scheduleDebouncedFullScreenCheck(pid: pid, windowID: wid)
            handleManualUserResizeIfNeeded(pid: pid, windowID: wid)

        case .windowMoved(let pid, let wid):
            scheduleDebouncedFullScreenCheck(pid: pid, windowID: wid)

        case .windowMiniaturizedChanged:
            break

        case .appActivated(let pid, let focusedWID):
            handleExternalAppOrWindowActivation(pid: pid, focusedWindowID: focusedWID)

        case .windowFocused(let pid, let wid):
            handleExternalAppOrWindowActivation(pid: pid, focusedWindowID: wid)
        }
    }

    private func shouldAllowInactiveStageAutoSwitch(
        forPID pid: Int32,
        candidateWID: UInt32?,
        allStagedWIDs: Set<UInt32>
    ) -> Bool {
        // 1. If the user just clicked directly on an unstaged desktop window or floating Call PiP / Screen-Share bar
        //    (anything except Dock / Notification Center / Spotlight), NEVER hijack that click into switching stages!
        if let click = dragMonitor.lastExternalMouseDown,
           CFAbsoluteTimeGetCurrent() - click.time < 0.90 {
            let allowedLauncherBundles: Set<String> = [
                "com.apple.dock",
                "com.apple.notificationcenterui",
                "com.apple.Spotlight"
            ]
            if !allowedLauncherBundles.contains(click.ownerBundleID) {
                return false
            }
        }

        // 2. If `pid` currently has an active floating (`layer > 0`) Call PiP / Screen-Sharing overlay on screen
        //    (e.g. active MS Teams or Zoom call) while its staged window is parked off-screen, ignore spontaneous
        //    background focus/activation bounces unless explicitly launched via Dock / Notification click above!
        if let wid = candidateWID,
           edgeTuckedWindowIDs.contains(wid),
           AccessibilityBridge.shared.hasFloatingOverlayWindowOnScreen(pid: pid) {
            if let click = dragMonitor.lastExternalMouseDown,
               CFAbsoluteTimeGetCurrent() - click.time < 0.90,
               click.ownerBundleID == "com.apple.dock" {
                return true
            }
            return false
        }

        return true
    }

    /// Automatically switches to a window's stage when the user `Cmd+Tab`s, clicks a Dock icon, uses `Cmd+~`,
    /// or clicks a notification for an app whose window is parked in an inactive stage — AND always updates live
    /// focused-window dimming in active stage thumbnails & resize handle z-order whenever focus changes!
    private func handleExternalAppOrWindowActivation(pid: Int32, focusedWindowID: UInt32?) {
        guard isSideStageActiveForCurrentDisplays, !dragMonitor.isDraggingWindow else { return }

        // NEVER switch stages or steal Space focus while entering/viewing/exiting Full Screen (e.g. MS Teams video full-screen)!
        if CFAbsoluteTimeGetCurrent() <= fullScreenOrSpaceTransitionSuppressUntil || isViewingFullScreenSpace {
            return
        }

        // Ignore stale focus/unhide notifications from outgoing deactivated stages OR non-target sibling windows
        // during the window right after clicking a stage card or specific split segment!
        if CFAbsoluteTimeGetCurrent() <= suppressFocusDrivenSwitchUntil && suppressedOutgoingPIDs.contains(pid) {
            return
        }
        if isBlockedByProgrammaticFocusLock(candidateWID: focusedWindowID, candidatePID: pid) {
            return
        }

        // Update active-stage focus tracking & resize handle z-order immediately for genuine user focus changes
        if let wid = focusedWindowID {
            if currentlyFocusedWindowID != wid {
                currentlyFocusedWindowID = wid
            }
            for side in StageSide.allCases where settings.isSideEnabled(side) {
                if let active = activeStage(for: side),
                   let matchedActiveSlot = active.liveSlots.first(where: { $0.runtimeWindowID == wid }) {
                    recordLastFocusedSlot(stageID: active.id, slotID: matchedActiveSlot.id)
                }
            }
        }
        onPanelsNeedSync?()

        var stagedWIDs = Set(stages.flatMap(\.liveSlots).compactMap(\.runtimeWindowID))
        for pin in pinnedWindowsBySide.values {
            if let pWID = pin.slot.runtimeWindowID {
                stagedWIDs.insert(pWID)
            }
        }

        // 1. Exact focused window ID match (covers clicking between tiled windows, Cmd+Tab, Cmd+~, Window menu, notifications)
        if let wid = focusedWindowID {
            for side in StageSide.allCases where settings.isSideEnabled(side) {
                if let pin = activePinnedWindow(for: side), pin.slot.runtimeWindowID == wid {
                    unhideAndUnparkWindow(wid: wid, pid: pid)
                    AccessibilityBridge.shared.unminimizeWindowIfNeeded(windowID: wid, ownerPID: pid)
                    promoteActiveStageSideAboveOverlappingOppositeIfNeeded(side: side, anchorFocusedWindowID: wid)
                    onPanelsNeedSync?()
                    return
                }
            }
            for stage in stages where settings.isSideEnabled(stage.side) {
                if let matchedSlot = stage.liveSlots.first(where: { $0.runtimeWindowID == wid }) {
                    if activeStageIDBySide[stage.side] != stage.id {
                        guard shouldAllowInactiveStageAutoSwitch(
                            forPID: pid,
                            candidateWID: wid,
                            allStagedWIDs: stagedWIDs
                        ) else {
                            return
                        }
                        recordLastFocusedSlot(stageID: stage.id, slotID: matchedSlot.id)
                        activateStage(stage.id, preferredFocusWindowID: wid)
                    } else {
                        recordLastFocusedSlot(stageID: stage.id, slotID: matchedSlot.id)
                        unhideAndUnparkWindow(wid: wid, pid: pid)
                        AccessibilityBridge.shared.unminimizeWindowIfNeeded(windowID: wid, ownerPID: pid)
                        promoteActiveStageSideAboveOverlappingOppositeIfNeeded(side: stage.side, anchorFocusedWindowID: wid)
                        onPanelsNeedSync?()
                        persistWorkspaceState()
                    }
                    return
                }
            }
            return
        }

        // 2. Fallback when `focusedWindowID` is nil (e.g. Cmd+Tab to an app hidden in an inactive stage):
        for side in StageSide.allCases where settings.isSideEnabled(side) {
            if let pin = activePinnedWindow(for: side), pin.slot.ownerPID == pid, !pin.slot.inNativeFullScreen {
                if let pWID = pin.slot.runtimeWindowID {
                    currentlyFocusedWindowID = pWID
                    promoteActiveStageSideAboveOverlappingOppositeIfNeeded(side: side, anchorFocusedWindowID: pWID)
                }
                onPanelsNeedSync?()
                return
            }
            if let active = activeStage(for: side),
               let activeSlot = active.liveSlots.first(where: { $0.ownerPID == pid }) {
                let matchingSlots = active.liveSlots.filter { $0.ownerPID == pid }
                if matchingSlots.count == 1 {
                    recordLastFocusedSlot(stageID: active.id, slotID: activeSlot.id)
                    if let wid = activeSlot.runtimeWindowID {
                        currentlyFocusedWindowID = wid
                        promoteActiveStageSideAboveOverlappingOppositeIfNeeded(side: side, anchorFocusedWindowID: wid)
                    }
                } else {
                    promoteActiveStageSideAboveOverlappingOppositeIfNeeded(side: side, anchorFocusedWindowID: nil)
                }
                onPanelsNeedSync?()
                return
            }
        }

        guard shouldAllowInactiveStageAutoSwitch(
            forPID: pid,
            candidateWID: nil,
            allStagedWIDs: stagedWIDs
        ) else {
            return
        }

        // Never auto-switch when `pid` already has ANY visible unstaged window, Call PiP, or Screen-Sharing bar on screen!
        if AccessibilityBridge.shared.hasAnyUnstagedVisibleWindowOnScreen(
            pid: pid,
            stagedWindowIDs: stagedWIDs,
            parkedWindowIDs: edgeTuckedWindowIDs
        ) {
            return
        }
        if let app = NSRunningApplication(processIdentifier: pid), !app.isHidden {
            let appWins = AccessibilityBridge.shared.windowsForApp(app: app, includeBrowserURL: false)
            if appWins.contains(where: { !stagedWIDs.contains($0.windowID) && !$0.isMinimized }) {
                return
            }
        }

        let candidateStages = stages.filter { stage in
            settings.isSideEnabled(stage.side)
                && activeStageIDBySide[stage.side] != stage.id
                && stage.liveSlots.contains(where: { $0.ownerPID == pid })
        }
        if let bestStage = candidateStages.max(by: { $0.lastActivatedAt < $1.lastActivatedAt }) {
            let preferredAppSlot = bestStage.lastFocusedSlotID.flatMap { lastID in
                bestStage.liveSlots.first(where: { $0.id == lastID && $0.ownerPID == pid })
            } ?? bestStage.liveSlots.first(where: { $0.ownerPID == pid })
            activateStage(bestStage.id, preferredFocusWindowID: preferredAppSlot?.runtimeWindowID)
        }
    }

    /// Detects when the user manually resizes a window inside an active stage (or a cross-stage pinned window!) via its
    /// native window edge/corner: waits until the user finishes dragging the border (`pressedMouseButtons == 0`), updates
    /// pinned dimensions or internal split ratios so sibling/stage windows reorganize around it automatically!
    private func handleManualUserResizeIfNeeded(pid: Int32, windowID: UInt32?) {
        guard isSideStageActiveForCurrentDisplays,
              CFAbsoluteTimeGetCurrent() > programmaticSuppressUntil,
              CFAbsoluteTimeGetCurrent() > fullScreenOrSpaceTransitionSuppressUntil,
              !isViewingFullScreenSpace,
              !dragMonitor.isDraggingWindow,
              activeTransitions.isEmpty else {
            return
        }

        // A. Check if the resized window is a Cross-Stage Pinned Window first!
        for side in StageSide.allCases where settings.isSideEnabled(side) {
            if let pin = activePinnedWindow(for: side),
               pin.isLiveActiveOnDesktop,
               pin.slot.ownerPID == pid,
               let pWID = pin.slot.runtimeWindowID,
               (windowID == nil || windowID == pWID) {
                manualResizeSettleTasks[pWID]?.cancel()
                manualResizeSettleTasks[pWID] = Task { @MainActor [weak self] in
                    var safetyTicks = 0
                    while NSEvent.pressedMouseButtons != 0 && safetyTicks < 120 {
                        try? await Task.sleep(for: .milliseconds(45))
                        guard !Task.isCancelled else { return }
                        safetyTicks += 1
                    }
                    try? await Task.sleep(for: .milliseconds(90))
                    guard !Task.isCancelled, let self else { return }
                    self.manualResizeSettleTasks.removeValue(forKey: pWID)

                    guard !self.dragMonitor.isDraggingWindow,
                          CFAbsoluteTimeGetCurrent() > self.programmaticSuppressUntil,
                          CFAbsoluteTimeGetCurrent() > self.fullScreenOrSpaceTransitionSuppressUntil,
                          !self.isViewingFullScreenSpace,
                          var currentPin = self.pinnedWindowsBySide[side],
                          currentPin.slot.runtimeWindowID == pWID else {
                        return
                    }

                    if AccessibilityBridge.shared.isWindowInFullScreen(windowID: pWID, ownerPID: pid) {
                        self.checkFullScreenTransitions(pid: pid, windowID: pWID)
                        return
                    }

                    guard let liveFrame = AccessibilityBridge.shared.getWindowFrame(windowID: pWID, ownerPID: pid) else {
                        return
                    }
                    let geom = self.geometry(for: side)
                    let gap = CGFloat(self.settings.windowGap)
                    let resolved = self.resolvedStageLayout(for: self.activeStage(for: side), side: side, geom: geom)
                    guard let expectedPinRect = resolved.pinnedWindowRect else { return }

                    let dw = abs(liveFrame.width - expectedPinRect.width)
                    let dh = abs(liveFrame.height - expectedPinRect.height)
                    guard dw > 3.5 || dh > 3.5 else { return }

                    if dh > 3.5 {
                        let clampedH = CrossStagePinLayout.clampedPinnedHeight(
                            liveFrame.height,
                            stageHeight: geom.stageWindowCGRect.height,
                            gap: gap
                        )
                        currentPin.reservedHeight = Double(clampedH)
                    }
                    if dw > 3.5 {
                        let leftDist = abs(liveFrame.minX - geom.stageWindowCGRect.minX)
                        let rightDist = abs(geom.stageWindowCGRect.maxX - liveFrame.maxX)
                        currentPin.horizontalAlignment = (leftDist <= rightDist) ? .leading : .trailing
                        currentPin.customWidth = CrossStagePinLayout.clampedPinnedCustomWidth(
                            liveFrame.width,
                            stageWidth: geom.stageWindowCGRect.width,
                            gap: gap
                        ).map(Double.init)
                    }

                    self.pinnedWindowsBySide[side] = currentPin
                    self.persistWorkspaceState()
                    self.layoutActiveStagesImmediately(animated: false)
                }
                return
            }
        }

        // B. Resolve matching staged slot in an active stage
        var matched: (stageID: UUID, slotID: UUID, wid: UInt32, side: StageSide)?
        for side in StageSide.allCases where settings.isSideEnabled(side) {
            guard let active = activeStage(for: side) else { continue }
            for slot in active.liveSlots where slot.ownerPID == pid {
                if let sWID = slot.runtimeWindowID, (windowID == nil || windowID == sWID) {
                    matched = (active.id, slot.id, sWID, side)
                    break
                }
            }
            if matched != nil { break }
        }

        guard let target = matched else { return }

        manualResizeSettleTasks[target.wid]?.cancel()
        manualResizeSettleTasks[target.wid] = Task { @MainActor [weak self] in
            // Wait until user releases the mouse button from resizing the window edge
            var safetyTicks = 0
            while NSEvent.pressedMouseButtons != 0 && safetyTicks < 120 {
                try? await Task.sleep(for: .milliseconds(45))
                guard !Task.isCancelled else { return }
                safetyTicks += 1
            }
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled, let self else { return }
            self.manualResizeSettleTasks.removeValue(forKey: target.wid)

            guard !self.dragMonitor.isDraggingWindow,
                  CFAbsoluteTimeGetCurrent() > self.programmaticSuppressUntil,
                  CFAbsoluteTimeGetCurrent() > self.fullScreenOrSpaceTransitionSuppressUntil,
                  !self.isViewingFullScreenSpace,
                  let sIdx = self.stages.firstIndex(where: { $0.id == target.stageID }),
                  self.activeStageIDBySide[target.side] == target.stageID,
                  self.stages[sIdx].slots.contains(where: { $0.id == target.slotID }) else {
                return
            }

            // Skip if window entered native or HTML5/WebView2 Fullscreen
            if AccessibilityBridge.shared.isWindowInFullScreen(windowID: target.wid, ownerPID: pid) {
                self.checkFullScreenTransitions(pid: pid, windowID: target.wid)
                return
            }

            guard let liveFrame = AccessibilityBridge.shared.getWindowFrame(windowID: target.wid, ownerPID: pid),
                  let currentRoot = self.stages[sIdx].layoutRoot else {
                return
            }

            let geom = self.geometry(for: target.side)
            let gap = CGFloat(self.settings.windowGap)
            let resolved = self.resolvedStageLayout(for: self.stages[sIdx], side: target.side, geom: geom)

            // Only reflow if the window's SIZE genuinely changed (never snap back a pure titlebar move!)
            if let expectedTile = resolved.stageTileFrames[target.slotID] {
                let dw = abs(liveFrame.width - expectedTile.width)
                let dh = abs(liveFrame.height - expectedTile.height)
                guard dw > 3.5 || dh > 3.5 else { return }
            }

            // Update split tree ratios based on whichever shared seam the user dragged
            let updatedRoot = currentRoot.adjustingForManualWindowResize(
                resizedSlotID: target.slotID,
                newWindowFrame: liveFrame,
                in: resolved.primaryRemainingStageRect,
                gap: gap
            )
            self.stages[sIdx].layoutRoot = updatedRoot
            self.persistWorkspaceState()

            // Re-layout all windows in the stage (adjusts sibling windows & clamps outer boundaries back into stage!)
            self.layoutActiveStagesImmediately(animated: false)
        }
    }

    /// Zero-AX-IPC `mouseUp` safety net (< 0.08ms total, runs ONCE on mouse release ONLY when a drag wasn't already
    /// matched by `DragSessionMonitor`): checks `cgWindowBounds` of active staged & pinned windows and detaches any window
    /// whose origin moved >= 14pt without resizing!
    private func verifyActiveStagedWindowsDidNotMoveOutOnMouseUp() {
        guard isSideStageActiveForCurrentDisplays,
              CFAbsoluteTimeGetCurrent() > programmaticSuppressUntil,
              CFAbsoluteTimeGetCurrent() > fullScreenOrSpaceTransitionSuppressUntil,
              !isViewingFullScreenSpace,
              activeTransitions.isEmpty else {
            return
        }

        var toDetach: [(stageID: UUID, slotID: UUID, wid: UInt32, pid: Int32)] = []
        var pinsToDetach: [(side: StageSide, wid: UInt32, pid: Int32)] = []

        for side in StageSide.allCases where settings.isSideEnabled(side) {
            let geom = geometry(for: side)
            let active = activeStage(for: side)
            let resolved = resolvedStageLayout(for: active, side: side, geom: geom)

            if let pin = activePinnedWindow(for: side),
               pin.isLiveActiveOnDesktop,
               let pWID = pin.slot.runtimeWindowID,
               let pPID = pin.slot.ownerPID,
               let expectedPin = resolved.pinnedWindowRect,
               let nowBounds = AccessibilityBridge.shared.cgWindowBounds(for: pWID) {
                let originMoveDist = hypot(nowBounds.minX - expectedPin.minX, nowBounds.minY - expectedPin.minY)
                let sizeDW = abs(nowBounds.width - expectedPin.width)
                let sizeDH = abs(nowBounds.height - expectedPin.height)
                if originMoveDist >= 14.0 && sizeDW <= 8.0 && sizeDH <= 8.0 {
                    pinsToDetach.append((side, pWID, pPID))
                }
            }

            guard let active, !active.liveSlots.isEmpty else { continue }
            for slot in active.liveSlots {
                guard let wid = slot.runtimeWindowID,
                      let pid = slot.ownerPID,
                      let expectedTile = resolved.stageTileFrames[slot.id],
                      let nowBounds = AccessibilityBridge.shared.cgWindowBounds(for: wid) else {
                    continue
                }
                let originMoveDist = hypot(nowBounds.minX - expectedTile.minX, nowBounds.minY - expectedTile.minY)
                let sizeDW = abs(nowBounds.width - expectedTile.width)
                let sizeDH = abs(nowBounds.height - expectedTile.height)
                if originMoveDist >= 14.0 && sizeDW <= 8.0 && sizeDH <= 8.0 {
                    toDetach.append((active.id, slot.id, wid, pid))
                }
            }
        }

        for pItem in pinsToDetach {
            handleDetachedPinnedWindow(side: pItem.side, windowID: pItem.wid, ownerPID: pItem.pid)
        }
        for item in toDetach {
            handleDetachedWindow(
                stageID: item.stageID,
                slotID: item.slotID,
                windowID: item.wid,
                ownerPID: item.pid
            )
        }
    }

    private func scheduleDebouncedFullScreenCheck(pid: Int32, windowID: UInt32?) {
        // Only schedule if `pid` actually owns a staged or cross-stage pinned slot!
        let ownsStaged = stages.contains(where: { $0.slots.contains(where: { $0.ownerPID == pid }) })
        let ownsPinned = pinnedWindowsBySide.values.contains(where: { $0.slot.ownerPID == pid })
        guard ownsStaged || ownsPinned else { return }
        fullScreenCheckTasks[pid]?.cancel()
        fullScreenCheckTasks[pid] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled, let self, !self.isSystemPoweringOff else { return }
            self.fullScreenCheckTasks.removeValue(forKey: pid)
            self.checkFullScreenTransitions(pid: pid, windowID: windowID)
        }
    }

    private func refreshAllFullScreenStates() {
        for (_, pin) in pinnedWindowsBySide {
            guard let pid = pin.slot.ownerPID, let slotWID = pin.slot.runtimeWindowID else { continue }
            let nowFS = AccessibilityBridge.shared.isWindowInFullScreen(windowID: slotWID, ownerPID: pid)
            if nowFS != pin.slot.inNativeFullScreen {
                checkFullScreenTransitions(pid: pid, windowID: slotWID)
                return
            }
        }
        for sIdx in stages.indices {
            for wIdx in stages[sIdx].slots.indices {
                let slot = stages[sIdx].slots[wIdx]
                guard let pid = slot.ownerPID, let slotWID = slot.runtimeWindowID else { continue }
                let nowFS = AccessibilityBridge.shared.isWindowInFullScreen(windowID: slotWID, ownerPID: pid)
                if nowFS != slot.inNativeFullScreen {
                    checkFullScreenTransitions(pid: pid, windowID: slotWID)
                    return
                }
            }
        }
    }

    private func checkFullScreenTransitions(pid: Int32, windowID: UInt32?) {
        var stageExitedFullScreen: Stage?
        var pinnedSideExitedFullScreen: StageSide?
        var anyEnteredFullScreen = false

        for side in StageSide.allCases {
            guard var pin = pinnedWindowsBySide[side],
                  pin.slot.ownerPID == pid,
                  let slotWID = pin.slot.runtimeWindowID,
                  (windowID == nil || windowID == slotWID) else { continue }
            let nowFS = AccessibilityBridge.shared.isWindowInFullScreen(windowID: slotWID, ownerPID: pid)
            if nowFS != pin.slot.inNativeFullScreen {
                pin.slot.inNativeFullScreen = nowFS
                pinnedWindowsBySide[side] = pin
                manualResizeSettleTasks[slotWID]?.cancel()
                manualResizeSettleTasks.removeValue(forKey: slotWID)
                fullScreenOrSpaceTransitionSuppressUntil = max(
                    fullScreenOrSpaceTransitionSuppressUntil,
                    CFAbsoluteTimeGetCurrent() + 1.50
                )
                markProgrammaticWindowMutation(duration: 1.20)
                if nowFS {
                    anyEnteredFullScreen = true
                    _ = SkyLightBridge.shared.setWindowParkedTransform(slotWID, parked: false)
                    _ = SkyLightBridge.shared.setWindowAlpha(slotWID, alpha: 1.0)
                } else {
                    pinnedSideExitedFullScreen = side
                }
            }
        }

        for sIdx in stages.indices {
            for wIdx in stages[sIdx].slots.indices {
                let slot = stages[sIdx].slots[wIdx]
                guard slot.ownerPID == pid,
                       let slotWID = slot.runtimeWindowID,
                       (windowID == nil || windowID == slotWID) else { continue }

                let nowFS = AccessibilityBridge.shared.isWindowInFullScreen(windowID: slotWID, ownerPID: pid)
                if nowFS != slot.inNativeFullScreen {
                    stages[sIdx].slots[wIdx].inNativeFullScreen = nowFS
                    manualResizeSettleTasks[slotWID]?.cancel()
                    manualResizeSettleTasks.removeValue(forKey: slotWID)
                    manualMoveDetachTasks[slotWID]?.cancel()
                    manualMoveDetachTasks.removeValue(forKey: slotWID)
                    fullScreenOrSpaceTransitionSuppressUntil = max(
                        fullScreenOrSpaceTransitionSuppressUntil,
                        CFAbsoluteTimeGetCurrent() + 1.50
                    )
                    markProgrammaticWindowMutation(duration: 1.20)

                    if nowFS {
                        anyEnteredFullScreen = true
                        _ = SkyLightBridge.shared.setWindowParkedTransform(slotWID, parked: false)
                        _ = SkyLightBridge.shared.setWindowAlpha(slotWID, alpha: 1.0)
                    } else if activeStageIDBySide[stages[sIdx].side] == stages[sIdx].id {
                        // ONLY relayout & focus the stage when EXITING Full Screen back to the Desktop Space!
                        stageExitedFullScreen = stages[sIdx]
                    }
                }
            }
        }

        if anyEnteredFullScreen || stageExitedFullScreen != nil || pinnedSideExitedFullScreen != nil {
            refreshViewingFullScreenSpaceCache()
        }

        if anyEnteredFullScreen {
            onPanelsNeedSync?()
        }

        if pinnedSideExitedFullScreen != nil {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(550))
                guard let self, !self.isSystemPoweringOff else { return }
                self.refreshViewingFullScreenSpaceCache()
                guard !self.isViewingFullScreenSpace else {
                    self.onPanelsNeedSync?()
                    return
                }
                self.layoutActiveStagesImmediately(animated: false)
            }
        }

        if let stage = stageExitedFullScreen {
            let stageID = stage.id
            Task { @MainActor [weak self] in
                // Wait for macOS's exit-fullscreen Space transition animation (~550ms) to finish returning to Desktop!
                try? await Task.sleep(for: .milliseconds(550))
                guard let self, !self.isSystemPoweringOff else { return }
                self.refreshViewingFullScreenSpaceCache()
                guard !self.isViewingFullScreenSpace,
                      let refreshedStage = self.stage(by: stageID),
                      self.activeStageIDBySide[refreshedStage.side] == stageID else {
                    self.onPanelsNeedSync?()
                    return
                }
                await self.applyStageLayoutWithSmoothCrossfade(stage: refreshedStage, newlyDroppedWindow: nil)
                self.onPanelsNeedSync?()
            }
        }
    }

    private func handleNewlyCreatedWindow(pid: Int32, windowID: UInt32?) {
        let matchedCount = reconcileLiveWindowsAndRestoreSlots(initialLaunch: false)
        if matchedCount > 0 {
            return
        }

        guard let app = NSRunningApplication(processIdentifier: pid),
              let bundleID = app.bundleIdentifier else { return }

        let allAppWins = AccessibilityBridge.shared.windowsForApp(
            app: app,
            includeBrowserURL: WindowFingerprint.knownBrowserBundleIDs.contains(bundleID)
        )
        var stagedWIDs = Set(stages.flatMap(\.slots).compactMap(\.runtimeWindowID))
        for pin in pinnedWindowsBySide.values {
            if let pWID = pin.slot.runtimeWindowID {
                stagedWIDs.insert(pWID)
            }
        }

        for win in allAppWins where !stagedWIDs.contains(win.windowID) && !knownUntrackedWindowIDs.contains(win.windowID) {
            knownUntrackedWindowIDs.insert(win.windowID)

            guard isSideStageActiveForCurrentDisplays,
                  WindowFingerprint.knownBrowserBundleIDs.contains(bundleID),
                  settings.newBrowserWindowBehavior != .openNormally else {
                continue
            }

            for side in StageSide.allCases where settings.isSideEnabled(side) {
                guard let active = activeStage(for: side),
                      active.slots.contains(where: { $0.fingerprint.bundleIdentifier == bundleID }) else {
                    continue
                }

                let fp = WindowFingerprint(
                    bundleIdentifier: bundleID,
                    appName: win.appName,
                    appBundlePath: win.appBundlePath,
                    windowTitle: win.title,
                    documentURL: win.documentURL,
                    browserMetadata: win.axDetectedURL.map { BrowserWindowMetadata(activeURL: $0, tabURLs: [$0]) },
                    windowOrdinalHint: win.windowOrdinal
                )
                let newSlot = WindowSlot(
                    runtimeWindowID: win.windowID,
                    ownerPID: pid,
                    preStageFrame: CodableRect(win.frame),
                    fingerprint: fp
                )

                switch settings.newBrowserWindowBehavior {
                case .openNormally:
                    break
                case .createNewStageWhenBrowserActive:
                    let newStage = Stage(
                        side: side,
                        slots: [newSlot],
                        layoutRoot: .leaf(slotID: newSlot.id)
                    )
                    stages.append(newStage)
                    activateStage(newStage.id)
                case .splitIntoActiveBrowserStage:
                    if let sIdx = stages.firstIndex(where: { $0.id == active.id }) {
                        stages[sIdx].slots.append(newSlot)
                        stages[sIdx].layoutRoot = (stages[sIdx].layoutRoot?.inserting(
                            slotID: newSlot.id,
                            operation: .splitStage(axis: .vertical, insertFirst: false)
                        )) ?? .leaf(slotID: newSlot.id)
                        let updated = stages[sIdx]
                        Task {
                            await applyStageLayoutWithSmoothCrossfade(stage: updated, newlyDroppedWindow: nil)
                        }
                    }
                }
                syncThumbnailMonitoring()
                persistWorkspaceState()
                onPanelsNeedSync?()
                break
            }
        }
    }

    private func scheduleClosedWindowReconciliation() {
        guard !isSystemPoweringOff else { return }
        pendingCloseReconcileTask?.cancel()
        pendingCloseReconcileTask = Task { @MainActor [weak self] in
            // Wait 450ms before pruning closed windows so when an app quits or the Mac restarts/logs out
            // (where windows destroy ~150ms before the app process exits), `appStillRunning` is accurately `false`
            // and stage slots are preserved for automatic re-linking on reopen!
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, let self, !self.isSystemPoweringOff else { return }
            self.reconcileClosedWindows()
        }
    }

    private func reconcileClosedWindows() {
        guard !isSystemPoweringOff else { return }
        let windowTable = AccessibilityBridge.shared.allWindowServerEntriesByID()
        guard !windowTable.isEmpty else { return }

        let runningBundleIDs = Set(
            NSWorkspace.shared.runningApplications
                .filter { !$0.isTerminated }
                .compactMap(\.bundleIdentifier)
        )

        var stagesNeedingReflow: [Stage] = []
        var deferredQuitCheckSlotIDs: [(stageID: UUID, slotID: UUID, bundleID: String)] = []
        var deferredQuitCheckPinnedSides: [(side: StageSide, slotID: UUID, bundleID: String)] = []

        for side in StageSide.allCases {
            guard var pin = pinnedWindowsBySide[side],
                  let pWID = pin.slot.runtimeWindowID else { continue }
            let ownerPID = pin.slot.ownerPID ?? 0
            guard AccessibilityBridge.shared.isWindowDefinitelyClosed(
                windowID: pWID,
                ownerPID: ownerPID,
                windowTable: windowTable
            ) else {
                continue
            }
            edgeTuckedWindowIDs.remove(pWID)
            let bundleID = pin.slot.fingerprint.bundleIdentifier
            let appStillRunning = runningBundleIDs.contains(bundleID)
            pin.slot.runtimeWindowID = nil
            pin.slot.ownerPID = nil
            pin.slot.inNativeFullScreen = false
            pinnedWindowsBySide[side] = pin
            if appStillRunning {
                deferredQuitCheckPinnedSides.append((side, pin.slot.id, bundleID))
            }
            if let active = activeStage(for: side) {
                stagesNeedingReflow.append(active)
            }
        }

        for sIdx in stages.indices {
            var changed = false

            for wIdx in stages[sIdx].slots.indices {
                guard let wid = stages[sIdx].slots[wIdx].runtimeWindowID else { continue }
                let ownerPID = stages[sIdx].slots[wIdx].ownerPID ?? 0

                // Query WindowServer's `.optionAll` table + guarded AX check:
                // NEVER treats a `Cmd+H` hidden inactive stage window or a busy app as closed!
                guard AccessibilityBridge.shared.isWindowDefinitelyClosed(
                    windowID: wid,
                    ownerPID: ownerPID,
                    windowTable: windowTable
                ) else {
                    continue
                }

                edgeTuckedWindowIDs.remove(wid)
                let bundleID = stages[sIdx].slots[wIdx].fingerprint.bundleIdentifier
                let appStillRunning = runningBundleIDs.contains(bundleID)

                // Always clear runtime binding first; for unpinned stages where the app still appears running,
                // verify 1.6s later whether the app was actually in the middle of quitting / Mac restart before
                // removing the slot, so stages NEVER lose their slots across app quits or Mac restarts!
                stages[sIdx].slots[wIdx].runtimeWindowID = nil
                stages[sIdx].slots[wIdx].ownerPID = nil
                stages[sIdx].slots[wIdx].inNativeFullScreen = false
                if !stages[sIdx].isPinned && appStillRunning {
                    deferredQuitCheckSlotIDs.append((stages[sIdx].id, stages[sIdx].slots[wIdx].id, bundleID))
                }
                changed = true
            }

            if changed && activeStageIDBySide[stages[sIdx].side] == stages[sIdx].id {
                stagesNeedingReflow.append(stages[sIdx])
            }
        }

        for stage in stagesNeedingReflow where !stage.liveSlots.isEmpty {
            Task {
                await applyStageLayoutWithSmoothCrossfade(stage: stage, newlyDroppedWindow: nil)
            }
        }

        if !deferredQuitCheckSlotIDs.isEmpty || !deferredQuitCheckPinnedSides.isEmpty {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(1600))
                guard let self, !self.isSystemPoweringOff else { return }
                let stillRunningBundles = Set(
                    NSWorkspace.shared.runningApplications
                        .filter { !$0.isTerminated }
                        .compactMap(\.bundleIdentifier)
                )
                var didPruneAny = false
                for pItem in deferredQuitCheckPinnedSides {
                    guard stillRunningBundles.contains(pItem.bundleID),
                          let currentPin = self.pinnedWindowsBySide[pItem.side],
                          currentPin.slot.id == pItem.slotID,
                          currentPin.slot.runtimeWindowID == nil else {
                        continue
                    }
                    self.captureEngine.removeSlotCache(slotID: pItem.slotID)
                    self.pinnedWindowsBySide.removeValue(forKey: pItem.side)
                    didPruneAny = true
                }
                for item in deferredQuitCheckSlotIDs {
                    // Only remove the slot if the app is STILL running 1.6s later (genuine Cmd+W window close)
                    // AND the slot wasn't already re-linked to a reopened window!
                    guard stillRunningBundles.contains(item.bundleID),
                          let sIdx = self.stages.firstIndex(where: { $0.id == item.stageID }),
                          !self.stages[sIdx].isPinned,
                          let wIdx = self.stages[sIdx].slots.firstIndex(where: { $0.id == item.slotID }),
                          self.stages[sIdx].slots[wIdx].runtimeWindowID == nil else {
                        continue
                    }
                    self.captureEngine.removeSlotCache(slotID: item.slotID)
                    self.stages[sIdx].slots.remove(at: wIdx)
                    self.stages[sIdx].sanitizeLayoutTree()
                    didPruneAny = true
                }
                if didPruneAny {
                    self.syncThumbnailMonitoring()
                    self.persistWorkspaceState()
                    self.onPanelsNeedSync?()
                }
            }
        }

        refreshMissingPinnedCount()
        syncThumbnailMonitoring()
        persistWorkspaceState()
        updateParkedRecoveryJournal()
        onPanelsNeedSync?()
    }

    // MARK: - Startup Re-Linking & Stranded Off-Screen Window Rescue

    /// Returns `true` if `frame` does not have a usable visible body and grabbable titlebar on ANY connected display.
    public static func isWindowStrandedOffScreen(_ frame: CGRect, visibleDisplayRects: [CGRect]? = nil) -> Bool {
        let screens: [CGRect] = visibleDisplayRects ?? NSScreen.screens.map {
            ScreenCoordinateConverter.appKitToCG($0.visibleFrame)
        }
        guard !screens.isEmpty else { return false }

        let minBodyW = min(100.0, max(40.0, frame.width * 0.25))
        let minBodyH = min(70.0, max(36.0, frame.height * 0.20))
        let titleStrip = CGRect(
            x: frame.minX,
            y: frame.minY,
            width: frame.width,
            height: min(36.0, frame.height)
        )
        let minTitleW = min(64.0, max(32.0, frame.width * 0.20))

        for vis in screens {
            let bodyInter = frame.intersection(vis)
            let titleInter = titleStrip.intersection(vis)
            if !bodyInter.isNull,
               bodyInter.width >= vis.width * 0.90,
               bodyInter.height >= vis.height * 0.90 {
                // Full-screen or maximized windows (even with `minY == 0` under the menu bar) are never off-screen!
                return false
            }
            if !bodyInter.isNull,
               bodyInter.width >= minBodyW,
               bodyInter.height >= minBodyH,
               !titleInter.isNull,
               titleInter.width >= minTitleW,
               titleInter.height >= 12.0 {
                return false
            }
        }
        return true
    }

    /// Ensures ZERO windows ever stay lost off-screen after Mac restarts, display unplugs, or crashes:
    /// - Staged windows are placed into their proper stage rect (and hidden natively in-place if inactive).
    /// - Unrecognized off-screen windows are centered cleanly on the primary display!
    public func rescueStrandedOffScreenWindows() {
        guard permissions.hasAccessibility else { return }
        let liveWindows = AccessibilityBridge.shared.enumerateStandardWindows(includeBrowserURLs: false)
        let screenVisibleRects = NSScreen.screens.map { ScreenCoordinateConverter.appKitToCG($0.visibleFrame) }
        guard !screenVisibleRects.isEmpty else { return }

        let primaryVis = primaryVisibleDisplayCGRect

        // Also sanitize any off-screen `preStageFrame` values persisted from older builds!
        var sanitizedAnyPreStage = false
        for sIdx in stages.indices {
            for wIdx in stages[sIdx].slots.indices {
                if let pre = stages[sIdx].slots[wIdx].preStageFrame?.cgRect,
                   Self.isWindowStrandedOffScreen(pre, visibleDisplayRects: screenVisibleRects) {
                    let w = min(max(480.0, pre.width), round(primaryVis.width * 0.78))
                    let h = min(max(360.0, pre.height), round(primaryVis.height * 0.78))
                    let cleanCentered = CGRect(
                        x: round(primaryVis.midX - w * 0.5),
                        y: round(primaryVis.midY - h * 0.5),
                        width: w,
                        height: h
                    )
                    stages[sIdx].slots[wIdx].preStageFrame = CodableRect(cleanCentered)
                    sanitizedAnyPreStage = true
                }
            }
        }
        if sanitizedAnyPreStage {
            persistWorkspaceState()
        }

        // Map currently staged & pinned window IDs
        var stagedLookup: [UInt32: (stage: Stage, slot: WindowSlot)] = [:]
        for stage in stages {
            for slot in stage.liveSlots {
                if let wid = slot.runtimeWindowID {
                    stagedLookup[wid] = (stage, slot)
                }
            }
        }
        var pinnedLookup: [UInt32: StageSide] = [:]
        for (side, pin) in pinnedWindowsBySide where pin.isLiveActiveOnDesktop {
            if let pWID = pin.slot.runtimeWindowID {
                pinnedLookup[pWID] = side
            }
        }

        markProgrammaticWindowMutation(duration: 0.35)
        for win in liveWindows where !win.isMinimized && !win.isFullScreen {
            // Skip windows intentionally edge-tucked for the multi-window-same-app active+inactive split case
            if edgeTuckedWindowIDs.contains(win.windowID) {
                continue
            }
            guard Self.isWindowStrandedOffScreen(win.frame, visibleDisplayRects: screenVisibleRects) else {
                continue
            }

            if let pinnedSide = pinnedLookup[win.windowID] {
                let geom = geometry(for: pinnedSide)
                let resolved = resolvedStageLayout(for: activeStage(for: pinnedSide), side: pinnedSide, geom: geom)
                let targetRect = resolved.pinnedWindowRect ?? geom.stageWindowCGRect
                unhideAndUnparkWindow(wid: win.windowID, pid: win.ownerPID)
                _ = AccessibilityBridge.shared.setWindowFrame(
                    windowID: win.windowID,
                    ownerPID: win.ownerPID,
                    frame: targetRect,
                    maxAllowedX: maxAllowedWindowX(for: pinnedSide, geom: geom)
                )
            } else if let (stage, slot) = stagedLookup[win.windowID] {
                let geom = geometry(for: stage.side)
                let resolved = resolvedStageLayout(for: stage, side: stage.side, geom: geom)
                let targetRect = resolved.stageTileFrames[slot.id] ?? resolved.primaryRemainingStageRect

                if settings.isSideEnabled(stage.side) && activeStageIDBySide[stage.side] == stage.id {
                    unhideAndUnparkWindow(wid: win.windowID, pid: win.ownerPID)
                    _ = AccessibilityBridge.shared.setWindowFrame(
                        windowID: win.windowID,
                        ownerPID: win.ownerPID,
                        frame: targetRect,
                        maxAllowedX: maxAllowedWindowX(for: stage.side, geom: geom)
                    )
                } else {
                    _ = SkyLightBridge.shared.setWindowParkedTransform(win.windowID, parked: false)
                    _ = SkyLightBridge.shared.setWindowAlpha(win.windowID, alpha: 1.0)
                    _ = AccessibilityBridge.shared.setWindowFrame(
                        windowID: win.windowID,
                        ownerPID: win.ownerPID,
                        frame: targetRect,
                        maxAllowedX: maxAllowedWindowX(for: stage.side, geom: geom)
                    )
                    parkStageWindows(stage)
                }
            } else {
                // Unrecognized off-screen window -> bring it right to the center of the primary screen!
                unhideAndUnparkWindow(wid: win.windowID, pid: win.ownerPID)
                let w = min(max(360.0, win.frame.width), round(primaryVis.width * 0.84))
                let h = min(max(240.0, win.frame.height), round(primaryVis.height * 0.84))
                let centeredRect = CGRect(
                    x: round(primaryVis.midX - w * 0.5),
                    y: round(primaryVis.midY - h * 0.5),
                    width: w,
                    height: h
                )
                _ = AccessibilityBridge.shared.setWindowFrame(
                    windowID: win.windowID,
                    ownerPID: win.ownerPID,
                    frame: centeredRect
                )
            }
        }
    }

    @discardableResult
    public func reconcileLiveWindowsAndRestoreSlots(initialLaunch: Bool) -> Int {
        let liveWindows = AccessibilityBridge.shared.enumerateStandardWindows(includeBrowserURLs: true)
        var alreadyBoundWIDs = Set(stages.flatMap(\.slots).compactMap(\.runtimeWindowID))
        for pin in pinnedWindowsBySide.values {
            if let pWID = pin.slot.runtimeWindowID {
                alreadyBoundWIDs.insert(pWID)
            }
        }

        if initialLaunch {
            for w in liveWindows {
                knownUntrackedWindowIDs.insert(w.windowID)
            }
        }

        struct WaitingSlotRef {
            let stageIndex: Int?
            let slotIndex: Int?
            let pinnedSide: StageSide?
            let slotID: UUID
            let isPinned: Bool
            let fingerprint: WindowFingerprint
        }

        var waiting: [WaitingSlotRef] = []
        for side in StageSide.allCases {
            if let pin = pinnedWindowsBySide[side], pin.slot.runtimeWindowID == nil {
                waiting.append(
                    WaitingSlotRef(
                        stageIndex: nil,
                        slotIndex: nil,
                        pinnedSide: side,
                        slotID: pin.slot.id,
                        isPinned: true,
                        fingerprint: pin.slot.fingerprint
                    )
                )
            }
        }
        for (sIdx, stage) in stages.enumerated() {
            for (wIdx, slot) in stage.slots.enumerated() where slot.runtimeWindowID == nil {
                waiting.append(
                    WaitingSlotRef(
                        stageIndex: sIdx,
                        slotIndex: wIdx,
                        pinnedSide: nil,
                        slotID: slot.id,
                        isPinned: stage.isPinned,
                        fingerprint: slot.fingerprint
                    )
                )
            }
        }

        guard !waiting.isEmpty else {
            refreshMissingPinnedCount()
            return 0
        }

        let unboundCandidates: [(id: UInt32, info: LiveWindowInfo, fp: WindowFingerprint)] = liveWindows
            .filter { !alreadyBoundWIDs.contains($0.windowID) }
            .map { info in
                let fp = WindowFingerprint(
                    bundleIdentifier: info.bundleIdentifier,
                    appName: info.appName,
                    appBundlePath: info.appBundlePath,
                    windowTitle: info.title,
                    documentURL: info.documentURL,
                    browserMetadata: info.axDetectedURL.map { BrowserWindowMetadata(activeURL: $0, tabURLs: [$0]) },
                    windowOrdinalHint: info.windowOrdinal
                )
                return (info.windowID, info, fp)
            }

        let pairings = WindowFingerprintMatcher.match(
            savedSlots: waiting.map { ($0.slotID, $0.fingerprint) },
            liveWindows: unboundCandidates.map { ($0.id, $0.fp) },
            minimumScore: 25.0
        )

        var affectedStageIDs = Set<UUID>()
        var affectedPinnedSides = Set<StageSide>()
        var newlyRestoredWIDsByStage: [UUID: Set<UInt32>] = [:]
        let candidateByWID = Dictionary(uniqueKeysWithValues: unboundCandidates.map { ($0.id, $0.info) })

        for pair in pairings {
            guard let waitRef = waiting.first(where: { $0.slotID == pair.slotID }),
                  let winInfo = candidateByWID[pair.windowID] else { continue }
            if let pSide = waitRef.pinnedSide, var pin = pinnedWindowsBySide[pSide] {
                pin.slot.runtimeWindowID = winInfo.windowID
                pin.slot.ownerPID = winInfo.ownerPID
                pinnedWindowsBySide[pSide] = pin
                affectedPinnedSides.insert(pSide)
                if let active = activeStage(for: pSide) {
                    affectedStageIDs.insert(active.id)
                }
            } else if let sIdx = waitRef.stageIndex, let wIdx = waitRef.slotIndex {
                stages[sIdx].slots[wIdx].runtimeWindowID = winInfo.windowID
                stages[sIdx].slots[wIdx].ownerPID = winInfo.ownerPID
                let stageID = stages[sIdx].id
                affectedStageIDs.insert(stageID)
                newlyRestoredWIDsByStage[stageID, default: []].insert(winInfo.windowID)
            }
        }

        if isSideStageActiveForCurrentDisplays {
            for pSide in affectedPinnedSides where settings.isSideEnabled(pSide) {
                layoutActiveStagesImmediately(animated: false)
            }

            // Layout active stages FIRST so `canHideApplicationInPlace` knows which apps belong to active stages!
            for stageID in affectedStageIDs {
                guard let stage = stage(by: stageID) else { continue }
                if activeStageIDBySide[stage.side] == stage.id && settings.isSideEnabled(stage.side) {
                    if initialLaunch {
                        layoutActiveStagesImmediately(animated: false)
                    } else {
                        let restoredWIDs = newlyRestoredWIDsByStage[stageID] ?? []
                        Task { @MainActor in
                            await self.animateRestoredStageWindowsFromSidebar(stage: stage, newlyRestoredWIDs: restoredWIDs)
                        }
                    }
                }
            }

            // Now place & hide inactive restored stages in-place (on-screen coordinates + native `app.hide()`)!
            for stageID in affectedStageIDs {
                guard let stage = stage(by: stageID) else { continue }
                let isActive = activeStageIDBySide[stage.side] == stage.id && settings.isSideEnabled(stage.side)
                if !isActive {
                    parkStageWindows(stage)
                }
            }
        }

        refreshMissingPinnedCount()
        if initialLaunch && missingPinnedStagesCount > 0 {
            switch settings.startupRestoreBehavior {
            case .autoRelaunchPinned:
                Task { await restoreAllMissingPinnedStages() }
            case .promptIfPinnedMissing:
                showStartupPinnedRestorePrompt = true
            case .manualOnly:
                break
            }
        }

        if !pairings.isEmpty {
            syncThumbnailMonitoring()
            persistWorkspaceState()
            updateParkedRecoveryJournal()
            onPanelsNeedSync?()
        }

        return pairings.count
    }

    /// Animates newly restored/launched app windows (such as Discord or Chrome) smoothly OUT from their Stage Card cell
    /// in the sidebar into their exact stage layout rect — parking the real window off-screen via `SLSSetWindowTransform`
    /// (`alpha = 1.0`) while it finishes its initial paint so its live GPU buffer is captured before zooming into place!
    private func animateRestoredStageWindowsFromSidebar(stage: Stage, newlyRestoredWIDs: Set<UInt32>) async {
        guard stage.layoutRoot != nil else { return }
        activeTransitionGeneration &+= 1
        let gen = activeTransitionGeneration
        markProgrammaticWindowMutation(duration: 0.80)
        suppressFocusActivation(duration: 0.85)

        let geom = geometry(for: stage.side)
        let maxX = maxAllowedWindowX(for: stage.side, geom: geom)
        let resolved = resolvedStageLayout(for: stage, side: stage.side, geom: geom)
        let fullTiles = resolved.stageTileFrames

        let focusSlot = preferredSlotForFocus(in: stage, preferredWindowID: newlyRestoredWIDs.first)
        if let focusSlot {
            recordLastFocusedSlot(stageID: stage.id, slotID: focusSlot.id)
        }
        let focusWID = focusSlot?.runtimeWindowID

        // Immediately park & size newly restored windows off-screen at `alpha = 1.0` so they paint invisibly!
        for slot in stage.liveSlots {
            guard let wid = slot.runtimeWindowID,
                  let pid = slot.ownerPID,
                  newlyRestoredWIDs.contains(wid),
                  let targetRect = fullTiles[slot.id] else { continue }
            _ = SkyLightBridge.shared.setWindowParkedTransform(wid, parked: true)
            let parkOrigin = geom.parkingOrigin(forWindowSize: targetRect.size)
            _ = AccessibilityBridge.shared.setWindowFrame(
                windowID: wid,
                ownerPID: pid,
                frame: CGRect(origin: parkOrigin, size: targetRect.size)
            )
        }

        // Give newly launched apps (like Discord / Electron) a brief beat to render into their GPU backing buffer
        try? await Task.sleep(for: .milliseconds(110))
        guard activeTransitionGeneration == gen else { return }

        var targetFrames: [(slot: WindowSlot, wid: UInt32, pid: Int32, rect: CGRect)] = []
        for slot in stage.liveSlots {
            guard let wid = slot.runtimeWindowID,
                  let pid = slot.ownerPID,
                  let targetRect = fullTiles[slot.id] else { continue }
            targetFrames.append((slot, wid, pid, targetRect))
        }

        let pinnedTarget: (wid: UInt32, pid: Int32, rect: CGRect)? = {
            guard let pin = activePinnedWindow(for: stage.side),
                  pin.isLiveActiveOnDesktop,
                  let pWID = pin.slot.runtimeWindowID,
                  let pPID = pin.slot.ownerPID,
                  let pRect = resolved.pinnedWindowRect else {
                return nil
            }
            return (pWID, pPID, pRect)
        }()

        guard !targetFrames.isEmpty || pinnedTarget != nil else { return }

        markProgrammaticWindowMutation(duration: 0.25)
        suppressFocusActivation(duration: 0.35)
        placeAndFocusIncomingImmediately(
            targetFrames,
            pinnedTarget: pinnedTarget,
            maxAllowedX: maxX,
            focusWID: focusWID
        )
        captureEngine.refreshAllWatchedNow()
    }

    private func refreshMissingPinnedCount() {
        missingPinnedStagesCount = stages.filter { $0.isPinned && !$0.missingSlots.isEmpty }.count
        if missingPinnedStagesCount == 0 {
            showStartupPinnedRestorePrompt = false
        }
    }

    // MARK: - Relaunching Pinned Stage Apps & Browser Windows

    public func restoreAllMissingPinnedStages() async {
        showStartupPinnedRestorePrompt = false
        let pinnedIDs = stages.filter { $0.isPinned && !$0.missingSlots.isEmpty }.map(\.id)
        for id in pinnedIDs {
            await restoreMissingWindows(in: id)
        }
    }

    public func restoreMissingWindows(in stageID: UUID) async {
        guard let stage = stage(by: stageID) else { return }
        let missing = stage.missingSlots
        guard !missing.isEmpty else { return }

        var launchedBundles = Set<String>()
        for slot in missing {
            let isSecondBrowserWin = slot.fingerprint.isBrowserWindow && launchedBundles.contains(slot.fingerprint.bundleIdentifier)
            launchedBundles.insert(slot.fingerprint.bundleIdentifier)
            _ = await BrowserInspector.launchSavedSlotApplication(
                slot.fingerprint,
                openBrowserTabsIfNeeded: slot.fingerprint.isBrowserWindow || isSecondBrowserWin
            )
        }

        for delay in [450, 800, 1200] {
            try? await Task.sleep(for: .milliseconds(delay))
            _ = reconcileLiveWindowsAndRestoreSlots(initialLaunch: false)
            if self.stage(by: stageID)?.missingSlots.isEmpty == true {
                break
            }
        }
    }

    // MARK: - Safety Shutdown & Emergency Reset

    public func unparkAllWindowsForShutdown() {
        deferredInactiveParkTask?.cancel()
        deferredInactiveParkTask = nil
        veiledWindowGeneration.removeAll()
        markProgrammaticWindowMutation(duration: 0.40)
        SkyLightBridge.shared.restoreAllWindowAlphasSync()

        for pid in Array(hiddenBySideStagePIDs) {
            AccessibilityBridge.shared.setApplicationHidden(pid: pid, hidden: false)
        }
        hiddenBySideStagePIDs.removeAll()

        for stage in stages {
            guard activeStageIDBySide[stage.side] != stage.id else { continue }
            let geom = geometry(for: stage.side)
            let tiles = stage.layoutRoot?.computeFrames(
                in: geom.stageWindowCGRect,
                gap: CGFloat(settings.windowGap),
                activeSlotFilter: Set(stage.liveSlots.map(\.id))
            ).tiles ?? [:]

            for (idx, slot) in stage.liveSlots.enumerated() {
                guard let wid = slot.runtimeWindowID, let pid = slot.ownerPID else { continue }
                AccessibilityBridge.shared.setApplicationHidden(pid: pid, hidden: false)
                if edgeTuckedWindowIDs.remove(wid) != nil {
                    if let tileRect = tiles[slot.id] {
                        _ = AccessibilityBridge.shared.setWindowFrame(windowID: wid, ownerPID: pid, frame: tileRect)
                    } else {
                        let restoreOrigin = CGPoint(
                            x: geom.stageWindowCGRect.minX + CGFloat(idx * 24),
                            y: geom.stageWindowCGRect.minY + CGFloat(idx * 24)
                        )
                        _ = AccessibilityBridge.shared.setWindowOrigin(windowID: wid, ownerPID: pid, origin: restoreOrigin)
                    }
                }
            }
        }
        edgeTuckedWindowIDs.removeAll()
        _ = SkyLightBridge.shared.loadAndClearParkedJournal()
    }

    public func emergencyResetAllWindowsToDesktop() {
        unparkAllWindowsForShutdown()
        rescueStrandedOffScreenWindows()
        for side in StageSide.allCases {
            if let pin = pinnedWindowsBySide[side], let pWID = pin.slot.runtimeWindowID, let pPID = pin.slot.ownerPID {
                unhideAndUnparkWindow(wid: pWID, pid: pPID)
            }
            if let active = activeStage(for: side) {
                for slot in active.liveSlots {
                    if let wid = slot.runtimeWindowID, let pid = slot.ownerPID {
                        unhideAndUnparkWindow(wid: wid, pid: pid)
                    }
                }
            }
        }
    }

    // MARK: - Persistence & Stream Sync Helpers

    public func syncThumbnailMonitoring() {
        guard isSideStageActiveForCurrentDisplays else {
            captureEngine.configureMonitoring(
                stages: [],
                activeStageIDs: [],
                mode: settings.thumbnailUpdateMode,
                thumbnailDisplayWidth: settings.maxConfiguredThumbnailWidth
            )
            return
        }
        let activeIDs = Set(
            StageSide.allCases
                .filter { settings.isSideEnabled($0) }
                .compactMap { activeStageIDBySide[$0] }
        )
        captureEngine.configureMonitoring(
            stages: stages,
            activeStageIDs: activeIDs,
            mode: settings.thumbnailUpdateMode,
            thumbnailDisplayWidth: settings.maxConfiguredThumbnailWidth
        )
    }

    public func persistWorkspaceState() {
        let state = PersistedWorkspaceState(
            stages: stages,
            activeLeftStageID: activeStageIDBySide[.left],
            activeRightStageID: activeStageIDBySide[.right],
            pinnedLeftWindow: pinnedWindowsBySide[.left],
            pinnedRightWindow: pinnedWindowsBySide[.right],
            settings: settings.payload
        )
        PersistenceStore.shared.scheduleSave(state)
    }

    public func persistWorkspaceStateImmediately() {
        let state = PersistedWorkspaceState(
            stages: stages,
            activeLeftStageID: activeStageIDBySide[.left],
            activeRightStageID: activeStageIDBySide[.right],
            pinnedLeftWindow: pinnedWindowsBySide[.left],
            pinnedRightWindow: pinnedWindowsBySide[.right],
            settings: settings.payload
        )
        PersistenceStore.shared.saveImmediately(state)
    }

    private func updateParkedRecoveryJournal() {
        var records: [SkyLightBridge.ParkedWindowRecord] = []
        for stage in stages where activeStageIDBySide[stage.side] != stage.id {
            let geom = geometry(for: stage.side)
            let tiles = resolvedStageLayout(for: stage, side: stage.side, geom: geom).stageTileFrames
            for slot in stage.liveSlots {
                guard let wid = slot.runtimeWindowID, let pid = slot.ownerPID else { continue }
                let isHiddenApp = hiddenBySideStagePIDs.contains(pid)
                let isTucked = edgeTuckedWindowIDs.contains(wid)
                if isHiddenApp || isTucked {
                    let restore = tiles[slot.id].map(CodableRect.init) ?? CodableRect(geom.stageWindowCGRect)
                    records.append(
                        .init(
                            windowID: wid,
                            ownerPID: pid,
                            restoreFrame: restore,
                            wasAppHidden: isHiddenApp
                        )
                    )
                }
            }
        }
        SkyLightBridge.shared.saveParkedJournal(records)
    }
}
