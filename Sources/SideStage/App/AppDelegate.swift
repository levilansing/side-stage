import AppKit
import Darwin
import SwiftUI

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    public private(set) static weak var shared: AppDelegate?

    public let panelController = OverlayPanelController()

    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private var sigIntSource: DispatchSourceSignal?
    private var sigTermSource: DispatchSourceSignal?
    private var isExplicitUserQuit = false
    private var hasPerformedShutdownCleanup = false
    private var hasArmedExternalRelaunchHelper = false
    private let signalQueue = DispatchQueue(label: "com.levilansing.sidestage.signals", qos: .userInteractive)

    public override init() {
        super.init()
        Self.shared = self
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        installTerminationSafetyHandlers()

        panelController.onRequestOpenSettings = { [weak self] in
            self?.showSettingsWindow()
        }
        panelController.onRequestOpenGuidedTour = { [weak self] in
            self?.showOnboardingWindow()
        }

        StageCoordinator.shared.bootstrap()
        setupMenuBarStatusItem()
        panelController.start()

        let settings = StageCoordinator.shared.settings
        let shouldResumeTour = settings.resumeGuidedTourOnNextLaunch
        let needsTour = !PermissionsManager.shared.allCorePermissionsGranted
            || !settings.hasCompletedOnboarding
            || shouldResumeTour

        if needsTour {
            if !PermissionsManager.shared.allCorePermissionsGranted {
                // Remember to reopen Guided Tour onto Step 3 if macOS restarts SideStage after granting permissions
                settings.resumeGuidedTourOnNextLaunch = true
                StageCoordinator.shared.persistWorkspaceState()
            } else if shouldResumeTour {
                settings.resumeGuidedTourOnNextLaunch = false
                StageCoordinator.shared.persistWorkspaceState()
            }
            showOnboardingWindow()
        } else {
            refreshActivationPolicy()
            // Re-affirm panel visibility after policy transition
            DispatchQueue.main.async { [weak self] in
                self?.panelController.syncAllPanels()
            }
        }
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !PermissionsManager.shared.allCorePermissionsGranted || !StageCoordinator.shared.settings.hasCompletedOnboarding {
            showOnboardingWindow()
        } else {
            StageCoordinator.shared.pulseHighlightRail()
            showSettingsWindow()
        }
        return true
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let currentEvent = NSAppleEventManager.shared().currentAppleEvent
        if currentEvent == nil && !PermissionsManager.shared.isRelaunchInProgress {
            // In-process Quit (e.g. menu bar Quit or Cmd+Q)
            isExplicitUserQuit = true
        }

        if shouldArmRelaunchWatchdogForExternalTermination(appleEvent: currentEvent) {
            armExternalQuitAndReopenWatchdogIfNeeded()
        }
        return .terminateNow
    }

    public func applicationWillTerminate(_ notification: Notification) {
        performShutdownCleanupOnce()
    }

    public func performShutdownCleanupOnce() {
        guard !hasPerformedShutdownCleanup else { return }
        hasPerformedShutdownCleanup = true
        StageCoordinator.shared.persistWorkspaceStateImmediately()
        StageCoordinator.shared.unparkAllWindowsForShutdown()
        SkyLightBridge.shared.restoreAllWindowAlphasSync()
    }

    // MARK: - Window Presentation & Dynamic Dock Policy

    public func showOnboardingWindow() {
        NSApp.setActivationPolicy(.regular)

        if let existing = onboardingWindow {
            existing.center()
            existing.level = .floating
            existing.makeKeyAndOrderFront(nil)
            existing.orderFrontRegardless()
            NSApp.activate()
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "SideStage — Guided Setup & Tour"
        window.minSize = NSSize(width: 660, height: 500)
        window.level = .floating
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.delegate = self

        let hosting = NSHostingView(
            rootView: OnboardingWindowView { [weak self, weak window] in
                window?.close()
                self?.refreshActivationPolicy()
            }
        )
        hosting.sizingOptions = [.minSize]
        window.contentView = hosting
        window.setContentSize(NSSize(width: 720, height: 600))
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        NSApp.activate()
        self.onboardingWindow = window
    }

    public func showSettingsWindow() {
        NSApp.setActivationPolicy(.regular)

        if let existing = settingsWindow {
            existing.makeKeyAndOrderFront(nil)
            existing.orderFrontRegardless()
            NSApp.activate()
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "SideStage Settings"
        window.minSize = NSSize(width: 720, height: 480)
        window.isReleasedWhenClosed = false
        window.delegate = self
        let hosting = NSHostingView(
            rootView: SettingsView(onOpenGuidedTour: { [weak self] in
                self?.showOnboardingWindow()
            })
        )
        hosting.sizingOptions = [.minSize]
        window.contentView = hosting
        window.setContentSize(NSSize(width: 780, height: 560))
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        NSApp.activate()
        self.settingsWindow = window
    }

    public func windowWillClose(_ notification: Notification) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.refreshActivationPolicy()
        }
    }

    private func refreshActivationPolicy() {
        let tourVisible = onboardingWindow?.isVisible == true
        let settingsVisible = settingsWindow?.isVisible == true
        let wantRegular = tourVisible || settingsVisible || StageCoordinator.shared.settings.showDockIconAlways

        let desired: NSApplication.ActivationPolicy = wantRegular ? .regular : .accessory
        if NSApp.activationPolicy() != desired {
            NSApp.setActivationPolicy(desired)
            // Changing activation policy in AppKit can hide floating panels unless re-ordered front
            DispatchQueue.main.async { [weak self] in
                self?.panelController.syncAllPanels()
            }
        }
    }

    // MARK: - Native AppKit Status Bar Menu

    private func setupMenuBarStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusItemIcon(item)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        self.statusItem = item

        // Keep menu bar icon badge updated if permissions or active display state change
        let existingHook = PermissionsManager.shared.onPermissionsUpdated
        PermissionsManager.shared.onPermissionsUpdated = { [weak self] in
            existingHook?()
            if let self, let item = self.statusItem {
                self.updateStatusItemIcon(item)
            }
        }
        StageCoordinator.shared.onMonitorActiveStateChanged = { [weak self] in
            if let self, let item = self.statusItem {
                self.updateStatusItemIcon(item)
            }
        }
    }

    private func updateStatusItemIcon(_ item: NSStatusItem) {
        guard let button = item.button else { return }
        let ok = PermissionsManager.shared.allCorePermissionsGranted
        let activeOnDisplay = StageCoordinator.shared.isSideStageActiveForCurrentDisplays
        let symbol: String
        if !ok {
            symbol = "exclamationmark.triangle"
        } else if activeOnDisplay {
            symbol = "sidebar.squares.right"
        } else {
            symbol = "sidebar.squares.right"
        }
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "SideStage")
        button.image?.isTemplate = true
        button.alphaValue = (!ok || activeOnDisplay) ? 1.0 : 0.45
        if !ok {
            button.toolTip = "SideStage — Permissions Needed"
        } else if activeOnDisplay {
            button.toolTip = "SideStage Window Manager"
        } else {
            button.toolTip = "SideStage — Paused on Current Display"
        }
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let coordinator = StageCoordinator.shared
        let settings = coordinator.settings
        let permissions = PermissionsManager.shared

        let headerTitle = coordinator.isSideStageActiveForCurrentDisplays
            ? "SideStage — Virtual Stage Manager"
            : "SideStage — Paused on Current Display"
        let header = NSMenuItem(title: headerTitle, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        // Per-Monitor Quick Toggles
        let monitors = MonitorDisplayIdentity.connectedMonitors()
        if !monitors.isEmpty {
            menu.addItem(.separator())
            for mon in monitors {
                let enabled = settings.isMonitorEnabled(mon.displayID)
                let monItem = NSMenuItem(
                    title: "Enable on \(mon.displayName)",
                    action: #selector(menuToggleMonitorEnabled(_:)),
                    keyEquivalent: ""
                )
                monItem.target = self
                monItem.state = enabled ? .on : .off
                monItem.representedObject = mon
                menu.addItem(monItem)
            }
        }

        if !permissions.allCorePermissionsGranted {
            let permItem = NSMenuItem(
                title: "⚠️ Complete Permissions Setup…",
                action: #selector(menuOpenGuidedTour),
                keyEquivalent: ""
            )
            permItem.target = self
            menu.addItem(permItem)
        }

        let spotlightItem = NSMenuItem(
            title: "Spotlight Stage Rail on Screen",
            action: #selector(menuSpotlightRail),
            keyEquivalent: ""
        )
        spotlightItem.target = self
        menu.addItem(spotlightItem)

        menu.addItem(.separator())

        // Right Stage Controls
        let rightToggle = NSMenuItem(
            title: "Enable Right Stage",
            action: #selector(menuToggleRightStage),
            keyEquivalent: ""
        )
        rightToggle.target = self
        rightToggle.state = settings.rightStageEnabled ? .on : .off
        menu.addItem(rightToggle)

        if settings.rightStageEnabled {
            let hideRight = NSMenuItem(
                title: settings.rightRailCollapsed ? "Show Right Thumbnails" : "Hide Right Thumbnails",
                action: #selector(menuToggleRightRail),
                keyEquivalent: ""
            )
            hideRight.target = self
            menu.addItem(hideRight)

            let newRight = NSMenuItem(
                title: "New Empty Right Stage",
                action: #selector(menuNewRightStage),
                keyEquivalent: ""
            )
            newRight.target = self
            menu.addItem(newRight)
        }

        menu.addItem(.separator())

        // Left Stage Controls
        let leftToggle = NSMenuItem(
            title: "Enable Left Stage",
            action: #selector(menuToggleLeftStage),
            keyEquivalent: ""
        )
        leftToggle.target = self
        leftToggle.state = settings.leftStageEnabled ? .on : .off
        menu.addItem(leftToggle)

        if settings.leftStageEnabled {
            let hideLeft = NSMenuItem(
                title: settings.leftRailCollapsed ? "Show Left Thumbnails" : "Hide Left Thumbnails",
                action: #selector(menuToggleLeftRail),
                keyEquivalent: ""
            )
            hideLeft.target = self
            menu.addItem(hideLeft)

            let newLeft = NSMenuItem(
                title: "New Empty Left Stage",
                action: #selector(menuNewLeftStage),
                keyEquivalent: ""
            )
            newLeft.target = self
            menu.addItem(newLeft)
        }

        menu.addItem(.separator())

        let restorePinned = NSMenuItem(
            title: "Restore All Pinned Stages",
            action: #selector(menuRestorePinned),
            keyEquivalent: ""
        )
        restorePinned.target = self
        menu.addItem(restorePinned)

        let rescueOffScreen = NSMenuItem(
            title: "Rescue Off-Screen Windows",
            action: #selector(menuRescueOffScreen),
            keyEquivalent: ""
        )
        rescueOffScreen.target = self
        menu.addItem(rescueOffScreen)

        let unparkAll = NSMenuItem(
            title: "Unpark All Inactive Windows",
            action: #selector(menuUnparkAll),
            keyEquivalent: ""
        )
        unparkAll.target = self
        menu.addItem(unparkAll)

        menu.addItem(.separator())

        let tourItem = NSMenuItem(
            title: "Guided Tour & Permissions Setup…",
            action: #selector(menuOpenGuidedTour),
            keyEquivalent: ""
        )
        tourItem.target = self
        menu.addItem(tourItem)

        let settingsItem = NSMenuItem(
            title: "SideStage Settings…",
            action: #selector(menuOpenSettings),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit SideStage",
            action: #selector(menuQuit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc private func menuOpenGuidedTour() { showOnboardingWindow() }
    @objc private func menuOpenSettings() { showSettingsWindow() }
    @objc private func menuSpotlightRail() { StageCoordinator.shared.pulseHighlightRail() }

    @objc private func menuToggleMonitorEnabled(_ sender: NSMenuItem) {
        guard let mon = sender.representedObject as? ConnectedMonitorDescriptor else { return }
        let next = !StageCoordinator.shared.settings.isMonitorEnabled(mon.displayID)
        StageCoordinator.shared.setSideStageEnabled(
            next,
            forDisplayID: mon.displayID,
            displayName: mon.displayName,
            isBuiltIn: mon.isBuiltIn
        )
    }

    @objc private func menuToggleRightStage() {
        StageCoordinator.shared.settings.rightStageEnabled.toggle()
        StageCoordinator.shared.layoutActiveStagesImmediately(animated: true)
    }

    @objc private func menuToggleRightRail() {
        StageCoordinator.shared.settings.rightRailCollapsed.toggle()
        StageCoordinator.shared.layoutActiveStagesImmediately(animated: true)
    }

    @objc private func menuNewRightStage() {
        _ = StageCoordinator.shared.createEmptyStage(on: .right, activate: true)
    }

    @objc private func menuToggleLeftStage() {
        let next = !StageCoordinator.shared.settings.leftStageEnabled
        StageCoordinator.shared.settings.leftStageEnabled = next
        if next && StageCoordinator.shared.stages(for: .left).isEmpty {
            _ = StageCoordinator.shared.createEmptyStage(on: .left, activate: true)
        }
        StageCoordinator.shared.layoutActiveStagesImmediately(animated: true)
    }

    @objc private func menuToggleLeftRail() {
        StageCoordinator.shared.settings.leftRailCollapsed.toggle()
        StageCoordinator.shared.layoutActiveStagesImmediately(animated: true)
    }

    @objc private func menuNewLeftStage() {
        _ = StageCoordinator.shared.createEmptyStage(on: .left, activate: true)
    }

    @objc private func menuRestorePinned() {
        Task { await StageCoordinator.shared.restoreAllMissingPinnedStages() }
    }

    @objc private func menuRescueOffScreen() {
        _ = StageCoordinator.shared.reconcileLiveWindowsAndRestoreSlots(initialLaunch: false)
        StageCoordinator.shared.rescueStrandedOffScreenWindows()
    }

    @objc private func menuUnparkAll() {
        StageCoordinator.shared.emergencyResetAllWindowsToDesktop()
    }

    @objc private func menuQuit() {
        isExplicitUserQuit = true
        StageCoordinator.shared.settings.resumeGuidedTourOnNextLaunch = false
        NSApplication.shared.terminate(nil)
    }

    // MARK: - macOS "Quit & Reopen" Watchdog & Crash Safety

    private static let aeQuitReasonKeyword: AEKeyword = 0x7768_793F // 'why?' (kAEQuitReason)
    private static let aeSenderPIDKeyword: AEKeyword = 0x7370_6964  // 'spid' (keySenderPIDAttr)
    private static let systemShutdownReasons: Set<DescType> = [
        0x6C6F_676F, // 'logo' kAELogOut
        0x726C_676F, // 'rlgo' kAEReallyLogOut
        0x7272_7374, // 'rrst' kAEShowRestartDialog
        0x7273_6864, // 'rshd' kAEShowShutdownDialog
        0x7265_7374, // 'rest' kAERestart
        0x7368_7574  // 'shut' kAEShutDown
    ]

    private func shouldArmRelaunchWatchdogForExternalTermination(appleEvent: NSAppleEventDescriptor?) -> Bool {
        guard !isExplicitUserQuit,
              !PermissionsManager.shared.isRelaunchInProgress,
              !hasArmedExternalRelaunchHelper,
              !SideStageMain.hasOtherRunningSideStageInstances() else {
            return false
        }

        if let event = appleEvent {
            if let reasonDesc = event.attributeDescriptor(forKeyword: Self.aeQuitReasonKeyword),
               Self.systemShutdownReasons.contains(reasonDesc.typeCodeValue) {
                return false
            }

            if let pidDesc = event.attributeDescriptor(forKeyword: Self.aeSenderPIDKeyword) {
                let senderPID = pid_t(pidDesc.int32Value)
                if Self.isSystemPermissionsOrLaunchServicesProcess(senderPID) {
                    return true
                }
            }
        }

        let permissions = PermissionsManager.shared
        return onboardingWindow?.isVisible == true
            || !permissions.hadAllPermissionsAtLaunch
            || permissions.didInteractWithPermissionsInThisSession
            || permissions.didPermissionsChangeSinceLaunch
    }

    private static func isSystemPermissionsOrLaunchServicesProcess(_ pid: pid_t) -> Bool {
        guard pid > 1 else { return false }
        if let app = NSRunningApplication(processIdentifier: pid),
           let bundleID = app.bundleIdentifier?.lowercased() {
            if bundleID == "com.apple.systempreferences"
                || bundleID.hasPrefix("com.apple.settings.")
                || bundleID.hasPrefix("com.apple.systempreferences.")
                || bundleID == "com.apple.coreservices.uiagent" {
                return true
            }
        }
        if let path = SideStageMain.executablePath(for: pid)?.lowercased() {
            return path.contains("securityprivacy")
                || path.contains("privacysecurity")
                || path.contains("system settings")
                || path.hasSuffix("/tccd")
                || path.contains("universalaccessauthwarn")
                || path.contains("coreservicesuiagent")
        }
        return false
    }

    private func armExternalQuitAndReopenWatchdogIfNeeded() {
        guard !hasArmedExternalRelaunchHelper else { return }
        hasArmedExternalRelaunchHelper = true

        let settings = StageCoordinator.shared.settings
        if onboardingWindow?.isVisible == true || !settings.hasCompletedOnboarding {
            settings.onboardingStep = max(2, settings.onboardingStep)
            settings.resumeGuidedTourOnNextLaunch = true
        }

        performShutdownCleanupOnce()

        let bundleURL = Bundle.main.bundleURL
        let bundlePath = bundleURL.pathExtension == "app" ? bundleURL.path : ""
        let execPath = Bundle.main.executablePath

        // Give macOS's own "Quit & Reopen" 0.75s to launch SideStage first; if CoreServicesUIAgent
        // drops the reopen with procNotFound (-600), the detached helper brings SideStage right back up.
        _ = PermissionsManager.spawnDetachedRelaunchHelper(
            waitForExternalReopenSeconds: 0.75,
            bundlePath: bundlePath,
            executablePath: execPath
        )
    }

    private func installTerminationSafetyHandlers() {
        atexit {
            SkyLightBridge.shared.restoreAllWindowAlphasSync()
        }

        let handleSignal: @Sendable () -> Void = { [weak self] in
            SkyLightBridge.shared.restoreAllWindowAlphasSync()
            DispatchQueue.main.async {
                if let self {
                    if self.shouldArmRelaunchWatchdogForExternalTermination(appleEvent: nil) {
                        self.armExternalQuitAndReopenWatchdogIfNeeded()
                    } else {
                        self.performShutdownCleanupOnce()
                    }
                } else {
                    StageCoordinator.shared.persistWorkspaceStateImmediately()
                    StageCoordinator.shared.unparkAllWindowsForShutdown()
                }
                _exit(0)
            }
            Thread.sleep(forTimeInterval: 0.25)
            _exit(0)
        }

        signal(SIGINT, SIG_IGN)
        let intSrc = DispatchSource.makeSignalSource(signal: SIGINT, queue: signalQueue)
        intSrc.setEventHandler(handler: handleSignal)
        intSrc.resume()
        self.sigIntSource = intSrc

        signal(SIGTERM, SIG_IGN)
        let termSrc = DispatchSource.makeSignalSource(signal: SIGTERM, queue: signalQueue)
        termSrc.setEventHandler(handler: handleSignal)
        termSrc.resume()
        self.sigTermSource = termSrc
    }
}
