import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError

public struct LiveWindowInfo: Identifiable, Sendable {
    public let windowID: UInt32
    public let ownerPID: Int32
    public let bundleIdentifier: String
    public let appName: String
    public let appBundlePath: String?
    public let title: String
    public let documentURL: String?
    public let axDetectedURL: String?
    public let frame: CGRect
    public let isMinimized: Bool
    public let isFullScreen: Bool
    public let windowOrdinal: Int

    public var id: UInt32 { windowID }
}

@MainActor
public final class AccessibilityBridge {
    public static let shared = AccessibilityBridge()

    public enum WindowLifecycleEvent: Sendable {
        case windowCreated(pid: Int32, windowID: UInt32?)
        case windowDestroyed(pid: Int32)
        case windowGeometryOrFullScreenChanged(pid: Int32, windowID: UInt32?)
        case windowMoved(pid: Int32, windowID: UInt32?)
        case windowMiniaturizedChanged(pid: Int32, windowID: UInt32?, minimized: Bool)
        case windowTitleChanged(pid: Int32, windowID: UInt32?)
        case appLaunched(pid: Int32, bundleID: String)
        case appTerminated(pid: Int32, bundleID: String?)
        case appActivated(pid: Int32, focusedWindowID: UInt32?)
        case windowFocused(pid: Int32, windowID: UInt32)
    }

    public var onLifecycleEvent: ((WindowLifecycleEvent) -> Void)?

    /// Retained `AXUIElement` cache keyed by `CGWindowID` for O(1) manipulation.
    private var axElementByWindowID: [UInt32: AXUIElement] = [:]
    private var observersByPID: [Int32: AXObserver] = [:]
    private var workspaceTokens: [NSObjectProtocol] = []
    private var cachedRegularPIDs: Set<Int32> = []
    private let ownPID: Int32 = ProcessInfo.processInfo.processIdentifier

    private static let ignoredBundleIDs: Set<String> = [
        "com.apple.dock",
        "com.apple.WindowManager",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.Spotlight",
        "com.apple.systemuiserver",
        "com.apple.loginwindow",
        "com.levilansing.sidestage"
    ]

    private init() {}

    public var isTrusted: Bool {
        AXIsProcessTrusted()
    }

    public func promptForTrustIfNeeded() -> Bool {
        let promptKey = "AXTrustedCheckOptionPrompt" as CFString
        let options = [promptKey: kCFBooleanTrue as Any] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    // MARK: - Lifecycle Observation

    public func startObservingApps() {
        stopObservingApps()

        let ws = NSWorkspace.shared.notificationCenter
        let launchToken = ws.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            let bundleID = app.bundleIdentifier ?? ""
            let policy = app.activationPolicy
            Task { @MainActor [weak self] in
                guard let self else { return }
                if policy == .regular {
                    self.rebuildRegularPIDsCache()
                    self.attachObserverIfNeeded(for: pid, bundleID: bundleID)
                    self.onLifecycleEvent?(.appLaunched(pid: pid, bundleID: bundleID))
                }
            }
        }

        let termToken = ws.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            let bundleID = app.bundleIdentifier
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.cachedRegularPIDs.remove(pid)
                self.detachObserver(for: pid)
                self.onLifecycleEvent?(.appTerminated(pid: pid, bundleID: bundleID))
            }
        }

        let activateToken = ws.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            let bundleID = app.bundleIdentifier ?? ""
            let policy = app.activationPolicy
            Task { @MainActor [weak self] in
                guard let self, policy == .regular, pid != self.ownPID, !Self.ignoredBundleIDs.contains(bundleID) else {
                    return
                }
                let focusedWID = self.strictFocusedWindowID(for: pid)
                self.onLifecycleEvent?(.appActivated(pid: pid, focusedWindowID: focusedWID))

                // If the app's main thread was busy opening a file/URL right at activation (causing AX to time out
                // and return `nil`), re-probe once it settles 220ms later so external link/file opens always switch stages!
                if focusedWID == nil {
                    try? await Task.sleep(for: .milliseconds(220))
                    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
                    if let retryWID = self.strictFocusedWindowID(for: pid) {
                        self.onLifecycleEvent?(.appActivated(pid: pid, focusedWindowID: retryWID))
                    }
                }
            }
        }

        workspaceTokens = [launchToken, termToken, activateToken]
        rebuildRegularPIDsCache()
        refreshAllAppObservers()
    }

    public func rebuildRegularPIDsCache() {
        var pids = Set<Int32>()
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            let bundleID = app.bundleIdentifier ?? ""
            if app.processIdentifier != ownPID && !Self.ignoredBundleIDs.contains(bundleID) {
                pids.insert(app.processIdentifier)
            }
        }
        cachedRegularPIDs = pids
    }

    public func refreshAllAppObservers() {
        guard isTrusted else { return }
        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular,
                  app.processIdentifier != ownPID else { continue }
            let bundleID = app.bundleIdentifier ?? ""
            guard !Self.ignoredBundleIDs.contains(bundleID) else { continue }
            attachObserverIfNeeded(for: app.processIdentifier, bundleID: bundleID)
        }
    }

    public func stopObservingApps() {
        for token in workspaceTokens {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        workspaceTokens.removeAll()

        for (_, observer) in observersByPID {
            CFRunLoopRemoveSource(
                CFRunLoopGetMain(),
                AXObserverGetRunLoopSource(observer),
                .commonModes
            )
        }
        observersByPID.removeAll()
    }

    private func attachObserverIfNeeded(for pid: Int32, bundleID: String) {
        guard isTrusted, pid > 0, pid != ownPID, observersByPID[pid] == nil else { return }
        guard !Self.ignoredBundleIDs.contains(bundleID) else { return }

        var observer: AXObserver?
        let callback: AXObserverCallback = { _, element, notification, refcon in
            guard let refcon else { return }
            let rawPID = Int32(Int(bitPattern: refcon))
            var wid: CGWindowID = 0
            let hasWID = (_AXUIElementGetWindow(element, &wid) == .success && wid != 0)
            let resolvedWID: UInt32? = hasWID ? wid : nil
            let notifName = notification as String

            Task { @MainActor in
                let bridge = AccessibilityBridge.shared
                // Only query `kAXRoleAttribute` when `wid` is not yet cached (avoids AX IPC on repeated resize/title events!)
                if hasWID,
                   bridge.axElementByWindowID[wid] == nil,
                   notifName != (kAXUIElementDestroyedNotification as String),
                   bridge.copyString(element, attribute: kAXRoleAttribute as CFString) == (kAXWindowRole as String) {
                    bridge.axElementByWindowID[wid] = element
                }

                switch notifName {
                case kAXWindowCreatedNotification:
                    bridge.onLifecycleEvent?(.windowCreated(pid: rawPID, windowID: resolvedWID))
                case kAXUIElementDestroyedNotification:
                    // Ignore child UI element destruction (e.g. Safari/Chrome closing a popup, sheet, or tab element
                    // while opening a link) when the enclosing `CGWindowID` is still live on screen in WindowServer!
                    if let w = resolvedWID {
                        if let cachedWin = bridge.axElementByWindowID[w], CFEqual(cachedWin, element) {
                            bridge.axElementByWindowID.removeValue(forKey: w)
                        } else if !bridge.isWindowOnScreenOrAppHiddenInWindowServer(windowID: w, ownerPID: rawPID) {
                            bridge.axElementByWindowID.removeValue(forKey: w)
                        } else {
                            // Enclosing window is still on-screen in WindowServer -> child UI element only, ignore!
                            return
                        }
                    }
                    bridge.onLifecycleEvent?(.windowDestroyed(pid: rawPID))
                case kAXWindowMiniaturizedNotification:
                    bridge.onLifecycleEvent?(.windowMiniaturizedChanged(pid: rawPID, windowID: resolvedWID, minimized: true))
                case kAXWindowDeminiaturizedNotification:
                    bridge.onLifecycleEvent?(.windowMiniaturizedChanged(pid: rawPID, windowID: resolvedWID, minimized: false))
                case kAXWindowResizedNotification:
                    bridge.onLifecycleEvent?(.windowGeometryOrFullScreenChanged(pid: rawPID, windowID: resolvedWID))
                case kAXWindowMovedNotification:
                    bridge.onLifecycleEvent?(.windowMoved(pid: rawPID, windowID: resolvedWID))
                case kAXTitleChangedNotification:
                    bridge.onLifecycleEvent?(.windowTitleChanged(pid: rawPID, windowID: resolvedWID))
                case kAXFocusedWindowChangedNotification:
                    // Ignore focus changes emitted by non-frontmost background apps when windows unhide or raise!
                    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == rawPID else {
                        return
                    }
                    if let w = resolvedWID ?? bridge.strictFocusedWindowID(for: rawPID) {
                        bridge.onLifecycleEvent?(.windowFocused(pid: rawPID, windowID: w))
                    }
                case kAXMainWindowChangedNotification:
                    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == rawPID else {
                        return
                    }
                    // Never let `kAXMainWindowChanged` report a background main window when a different window/panel holds focus!
                    if let strictW = bridge.strictFocusedWindowID(for: rawPID) {
                        if resolvedWID == nil || resolvedWID == strictW {
                            bridge.onLifecycleEvent?(.windowFocused(pid: rawPID, windowID: strictW))
                        }
                    }
                default:
                    break
                }
            }
        }

        let err = AXObserverCreate(pid, callback, &observer)
        guard err == .success, let observer else { return }

        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.2)
        let refcon = UnsafeMutableRawPointer(bitPattern: Int(pid))

        // NOTE: Do NOT subscribe to `kAXWindowMovedNotification` here — macOS fires it at 120Hz on every pixel of
        // window dragging, which floods `@MainActor` with cross-process IPC! Window drags & detachments are handled
        // with zero AX IPC via `DragSessionMonitor` + a single `leftMouseUp` bounds check.
        let notifications: [CFString] = [
            kAXWindowCreatedNotification as CFString,
            kAXUIElementDestroyedNotification as CFString,
            kAXWindowMiniaturizedNotification as CFString,
            kAXWindowDeminiaturizedNotification as CFString,
            kAXWindowResizedNotification as CFString,
            kAXTitleChangedNotification as CFString,
            kAXFocusedWindowChangedNotification as CFString,
            kAXMainWindowChangedNotification as CFString
        ]
        for n in notifications {
            _ = AXObserverAddNotification(observer, appElement, n, refcon)
        }

        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        observersByPID[pid] = observer
    }

    private func detachObserver(for pid: Int32) {
        if let observer = observersByPID.removeValue(forKey: pid) {
            CFRunLoopRemoveSource(
                CFRunLoopGetMain(),
                AXObserverGetRunLoopSource(observer),
                .commonModes
            )
        }
    }

    // MARK: - Window Discovery & Inspection

    /// Enumerates all manageable user windows across running regular applications.
    public func enumerateStandardWindows(includeBrowserURLs: Bool = false) -> [LiveWindowInfo] {
        guard isTrusted else {
            return enumerateCGFallbackWindows()
        }

        var results: [LiveWindowInfo] = []
        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular,
                  app.processIdentifier != ownPID else { continue }
            let bundleID = app.bundleIdentifier ?? "pid.\(app.processIdentifier)"
            guard !Self.ignoredBundleIDs.contains(bundleID) else { continue }

            results.append(
                contentsOf: windowsForApp(
                    app: app,
                    includeBrowserURL: includeBrowserURLs && WindowFingerprint.knownBrowserBundleIDs.contains(bundleID)
                )
            )
        }
        return results
    }

    public func windowsForApp(app: NSRunningApplication, includeBrowserURL: Bool = false) -> [LiveWindowInfo] {
        guard isTrusted else { return [] }
        let pid = app.processIdentifier
        let bundleID = app.bundleIdentifier ?? "pid.\(pid)"
        let appName = app.localizedName ?? bundleID
        let bundlePath = app.bundleURL?.path

        let appElem = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElem, 0.35)

        var rawWindows: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElem, kAXWindowsAttribute as CFString, &rawWindows) == .success,
              let axWindows = rawWindows as? [AXUIElement] else {
            return []
        }

        var infos: [LiveWindowInfo] = []
        for (idx, winElem) in axWindows.enumerated() {
            AXUIElementSetMessagingTimeout(winElem, 0.20)

            let subrole = copyString(winElem, attribute: kAXSubroleAttribute as CFString) ?? ""
            let role = copyString(winElem, attribute: kAXRoleAttribute as CFString) ?? ""
            let isFullScreen = copyBool(winElem, attribute: "AXFullScreen" as CFString) ?? false

            guard role == (kAXWindowRole as String),
                  (subrole == (kAXStandardWindowSubrole as String) || isFullScreen) else {
                continue
            }

            var wid: CGWindowID = 0
            guard _AXUIElementGetWindow(winElem, &wid) == .success, wid != 0 else {
                continue
            }

            axElementByWindowID[wid] = winElem

            let resolvedFrame: CGRect?
            if let pos = copyPoint(winElem, attribute: kAXPositionAttribute as CFString),
               let size = copySize(winElem, attribute: kAXSizeAttribute as CFString) {
                resolvedFrame = CGRect(origin: pos, size: size)
            } else {
                resolvedFrame = cgWindowBounds(for: wid)
            }
            guard let frame = resolvedFrame, frame.width >= 80, frame.height >= 60 else {
                continue
            }

            let title = copyString(winElem, attribute: kAXTitleAttribute as CFString) ?? ""
            let docURL = copyString(winElem, attribute: kAXDocumentAttribute as CFString)
            let isMinimized = copyBool(winElem, attribute: kAXMinimizedAttribute as CFString) ?? false
            let detectedURL: String? = includeBrowserURL ? extractBrowserURLViaAX(from: winElem) : nil

            infos.append(
                LiveWindowInfo(
                    windowID: wid,
                    ownerPID: pid,
                    bundleIdentifier: bundleID,
                    appName: appName,
                    appBundlePath: bundlePath,
                    title: title,
                    documentURL: docURL,
                    axDetectedURL: detectedURL,
                    frame: frame,
                    isMinimized: isMinimized,
                    isFullScreen: isFullScreen,
                    windowOrdinal: idx
                )
            )
        }
        return infos
    }

    public func inspectWindow(windowID: UInt32, ownerPID: Int32, includeBrowserURL: Bool = true) -> LiveWindowInfo? {
        guard let app = NSRunningApplication(processIdentifier: ownerPID),
              app.activationPolicy == .regular else { return nil }
        let bundleID = app.bundleIdentifier ?? "pid.\(ownerPID)"
        guard !Self.ignoredBundleIDs.contains(bundleID) else { return nil }

        if isTrusted {
            let list = windowsForApp(
                app: app,
                includeBrowserURL: includeBrowserURL && WindowFingerprint.knownBrowserBundleIDs.contains(bundleID)
            )
            if let match = list.first(where: { $0.windowID == windowID }) {
                return match
            }
        }

        // Fallback via CGWindowList if AX isn't granted yet
        return enumerateCGFallbackWindows().first(where: { $0.windowID == windowID })
    }

    public func isWindowInFullScreen(windowID: UInt32, ownerPID: Int32) -> Bool {
        if isTrusted, let elem = resolveAXElement(windowID: windowID, ownerPID: ownerPID),
           copyBool(elem, attribute: "AXFullScreen" as CFString) == true {
            return true
        }
        // Also detect borderless HTML5 / WebView2 / Electron video full-screen (e.g. MS Teams full-screen video)
        // where the window expands to cover >= 97% of the full display frame including the menu bar (`minY <= screen.minY + 2`)!
        if let bounds = getWindowFrame(windowID: windowID, ownerPID: ownerPID) {
            for screen in NSScreen.screens {
                let fullCG = ScreenCoordinateConverter.appKitToCG(screen.frame)
                let inter = bounds.intersection(fullCG)
                if !inter.isNull,
                   inter.width >= fullCG.width * 0.97,
                   inter.height >= fullCG.height * 0.97,
                   abs(bounds.minY - fullCG.minY) <= 4.0 {
                    return true
                }
            }
        }
        return false
    }

    /// Returns `true` when the currently active Space on any display is a macOS Full-Screen Space or has an active
    /// full-screen video/app window covering the full display (including menu bar), so SideStage never yanks the user
    /// back to the Desktop Space or switches stages while watching full-screen content!
    public func isCurrentSpaceFullScreen(stagedFullScreenWIDs: Set<UInt32> = []) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        let hiddenPIDs = Set(
            NSWorkspace.shared.runningApplications
                .filter(\.isHidden)
                .map(\.processIdentifier)
        )
        let cgScreenRects = NSScreen.screens.map { ScreenCoordinateConverter.appKitToCG($0.frame) }

        for info in list {
            if let wid = info[kCGWindowNumber as String] as? UInt32, stagedFullScreenWIDs.contains(wid) {
                return true
            }
            let ownerName = info[kCGWindowOwnerName as String] as? String ?? ""
            let winName = info[kCGWindowName as String] as? String ?? ""
            if winName == "Fullscreen Backdrop" {
                return true
            }
            guard let pid = info[kCGWindowOwnerPID as String] as? Int32,
                  pid != ownPID,
                  !hiddenPIDs.contains(pid),
                  let layer = info[kCGWindowLayer as String] as? Int,
                  layer >= 0 && layer < 24,
                  ownerName != "AntiBurn OLED Guard",
                  ownerName != "Window Server",
                  ownerName != "Dock",
                  ownerName != "Wallpaper",
                  ownerName != "Control Center",
                  ownerName != "Notification Center",
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary else {
                continue
            }
            var winRect = CGRect.zero
            guard CGRectMakeWithDictionaryRepresentation(boundsDict, &winRect) else { continue }
            for screenRect in cgScreenRects {
                let inter = winRect.intersection(screenRect)
                guard !inter.isNull else { continue }
                if inter.width >= screenRect.width * 0.98 && inter.height >= screenRect.height * 0.98 {
                    return true
                }
                if inter.width >= screenRect.width * 0.98 &&
                   abs(winRect.minY - screenRect.minY) <= 2.0 &&
                   winRect.height >= 22.0 && winRect.height <= 90.0 &&
                   ownerName != "SystemUIServer" {
                    return true
                }
            }
        }
        return false
    }

    /// Queries ONLY `kAXFocusedWindowAttribute` (never falling back to `kAXMainWindowAttribute`), so floating panels,
    /// Teams Call PiPs, and screen-sharing toolbars never falsely report a parked background main window as focused!
    public func strictFocusedWindowID(for pid: Int32) -> UInt32? {
        guard isTrusted, pid > 0, pid != ownPID else { return nil }
        let appElem = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElem, 0.12)

        var winRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElem, kAXFocusedWindowAttribute as CFString, &winRef) == .success, let winRef {
            let winElem = winRef as! AXUIElement
            var wid: CGWindowID = 0
            if _AXUIElementGetWindow(winElem, &wid) == .success && wid != 0 {
                if copyString(winElem, attribute: kAXRoleAttribute as CFString) == (kAXWindowRole as String) {
                    axElementByWindowID[wid] = winElem
                }
                return wid
            }
        }
        return nil
    }

    public func focusedWindowID(for pid: Int32) -> UInt32? {
        if let strict = strictFocusedWindowID(for: pid) {
            return strict
        }
        guard isTrusted, pid > 0, pid != ownPID else { return nil }
        let appElem = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElem, 0.12)

        var winRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElem, kAXMainWindowAttribute as CFString, &winRef) == .success, let winRef {
            let winElem = winRef as! AXUIElement
            var wid: CGWindowID = 0
            if _AXUIElementGetWindow(winElem, &wid) == .success && wid != 0 {
                if copyString(winElem, attribute: kAXRoleAttribute as CFString) == (kAXWindowRole as String) {
                    axElementByWindowID[wid] = winElem
                }
                return wid
            }
        }
        return nil
    }

    public func frontmostFocusedWindow() -> (pid: Int32, windowID: UInt32?)? {
        guard let frontApp = NSWorkspace.shared.frontmostApplication else { return nil }
        let pid = frontApp.processIdentifier
        let bundleID = frontApp.bundleIdentifier ?? ""
        guard pid > 0, pid != ownPID, !Self.ignoredBundleIDs.contains(bundleID) else {
            return nil
        }
        return (pid, strictFocusedWindowID(for: pid))
    }

    /// Uses macOS's native application-level Hide (`Cmd+H` / `NSRunningApplication.hide()` + `kAXHiddenAttribute`)
    /// so windows remain 100% at their exact on-screen stage coordinates without ever moving off-screen!
    public func setApplicationHidden(pid: Int32, hidden: Bool) {
        guard pid > 0, pid != ownPID,
              let app = NSRunningApplication(processIdentifier: pid) else { return }
        // No-op if already in the desired hidden state so we never poke AppKit/Electron (`kAXHiddenAttribute`) unnecessarily!
        guard app.isHidden != hidden else { return }
        if hidden {
            _ = app.hide()
        } else {
            _ = app.unhide()
        }
        if isTrusted {
            let appElem = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appElem, 0.10)
            _ = AXUIElementSetAttributeValue(
                appElem,
                kAXHiddenAttribute as CFString,
                hidden ? kCFBooleanTrue : kCFBooleanFalse
            )
        }
    }

    public func isApplicationHidden(pid: Int32) -> Bool {
        if let app = NSRunningApplication(processIdentifier: pid) {
            return app.isHidden
        }
        return false
    }

    public func unminimizeWindowIfNeeded(windowID: UInt32, ownerPID: Int32) {
        setApplicationHidden(pid: ownerPID, hidden: false)
        guard isTrusted, let elem = resolveAXElement(windowID: windowID, ownerPID: ownerPID) else { return }
        AXUIElementSetMessagingTimeout(elem, 0.15)
        if copyBool(elem, attribute: kAXMinimizedAttribute as CFString) == true {
            _ = AXUIElementSetAttributeValue(elem, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
    }

    // MARK: - Window Positioning, Sizing & Focus

    @discardableResult
    public func setWindowFrame(
        windowID: UInt32,
        ownerPID: Int32,
        frame: CGRect,
        maxAllowedX: CGFloat? = nil
    ) -> Bool {
        guard isTrusted, let elem = resolveAXElement(windowID: windowID, ownerPID: ownerPID) else {
            return false
        }
        AXUIElementSetMessagingTimeout(elem, 0.20)

        if copyBool(elem, attribute: kAXMinimizedAttribute as CFString) == true {
            _ = AXUIElementSetAttributeValue(elem, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }

        var targetOrigin = frame.origin
        var targetSize = frame.size
        let currentPos = copyPoint(elem, attribute: kAXPositionAttribute as CFString)
        let currentSize = copySize(elem, attribute: kAXSizeAttribute as CFString)

        if let maxX = maxAllowedX, let curS = currentSize, targetOrigin.x + curS.width > maxX + 1.5, curS.width > targetSize.width + 1.5 {
            // Ensure current position check accounts for rail boundary if the app clamped to a native minWidth
            targetOrigin.x = min(targetOrigin.x, round(maxX - curS.width))
        }

        let needsMove: Bool
        if let curP = currentPos {
            needsMove = abs(curP.x - targetOrigin.x) > 1.0 || abs(curP.y - targetOrigin.y) > 1.0
        } else {
            needsMove = true
        }
        let needsResize: Bool
        if let cur = currentSize {
            needsResize = abs(cur.width - targetSize.width) > 1.5 || abs(cur.height - targetSize.height) > 1.5
        } else {
            needsResize = true
        }
        if !needsMove && !needsResize {
            return true
        }

        // Move Position FIRST (so unparking from screen corner never clamps Electron/Chromium window size and flashes white!),
        // and ONLY write `kAXSizeAttribute` when dimensions actually changed!
        var ok = !needsMove
        var desiredOrigin = frame.origin
        if needsMove, let posVal = AXValueCreate(.cgPoint, &desiredOrigin) {
            ok = (AXUIElementSetAttributeValue(elem, kAXPositionAttribute as CFString, posVal) == .success)
        }
        if needsResize, let sizeVal = AXValueCreate(.cgSize, &targetSize) {
            _ = AXUIElementSetAttributeValue(elem, kAXSizeAttribute as CFString, sizeVal)
            if let maxX = maxAllowedX,
               let actualSize = copySize(elem, attribute: kAXSizeAttribute as CFString),
               desiredOrigin.x + actualSize.width > maxX + 1.5 {
                desiredOrigin.x = round(maxX - actualSize.width)
            }
            if let posVal = AXValueCreate(.cgPoint, &desiredOrigin) {
                _ = AXUIElementSetAttributeValue(elem, kAXPositionAttribute as CFString, posVal)
            }
            ok = true
        } else if let maxX = maxAllowedX,
                  let actualSize = currentSize,
                  desiredOrigin.x + actualSize.width > maxX + 1.5 {
            desiredOrigin.x = round(maxX - actualSize.width)
            if let posVal = AXValueCreate(.cgPoint, &desiredOrigin) {
                _ = AXUIElementSetAttributeValue(elem, kAXPositionAttribute as CFString, posVal)
            }
        }
        return ok
    }

    /// Resolves cached `AXUIElement` handles on `@MainActor` so live interactive stage/split resize drags can execute
    /// `AXUIElementSetAttributeValue` completely off the main thread without blocking 120Hz cursor/divider tracking!
    public func prepareLiveResizeItems(
        _ targets: [(windowID: UInt32, ownerPID: Int32, frame: CGRect, maxAllowedX: CGFloat?)]
    ) -> [(elem: AXUIElement, frame: CGRect, maxAllowedX: CGFloat?)] {
        guard isTrusted else { return [] }
        var prepared: [(elem: AXUIElement, frame: CGRect, maxAllowedX: CGFloat?)] = []
        prepared.reserveCapacity(targets.count)
        for t in targets {
            if let cached = axElementByWindowID[t.windowID] {
                prepared.append((cached, t.frame, t.maxAllowedX))
            } else if let resolved = resolveAXElement(windowID: t.windowID, ownerPID: t.ownerPID) {
                prepared.append((resolved, t.frame, t.maxAllowedX))
            }
        }
        return prepared
    }

    nonisolated public static func applyPreparedWindowFramesOffMain(
        _ items: [(elem: AXUIElement, frame: CGRect, maxAllowedX: CGFloat?)]
    ) {
        for item in items {
            AXUIElementSetMessagingTimeout(item.elem, 0.07)
            var origin = item.frame.origin
            var size = item.frame.size
            if let posVal = AXValueCreate(.cgPoint, &origin) {
                _ = AXUIElementSetAttributeValue(item.elem, kAXPositionAttribute as CFString, posVal)
            }
            if let sizeVal = AXValueCreate(.cgSize, &size) {
                _ = AXUIElementSetAttributeValue(item.elem, kAXSizeAttribute as CFString, sizeVal)
            }
            if let maxX = item.maxAllowedX {
                var sizeRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(item.elem, kAXSizeAttribute as CFString, &sizeRef) == .success,
                   let sizeRef,
                   CFGetTypeID(sizeRef) == AXValueGetTypeID() {
                    var actualSize = CGSize.zero
                    if AXValueGetValue(sizeRef as! AXValue, .cgSize, &actualSize),
                       origin.x + actualSize.width > maxX + 1.5 {
                        origin.x = round(maxX - actualSize.width)
                    }
                }
            }
            if let posVal = AXValueCreate(.cgPoint, &origin) {
                _ = AXUIElementSetAttributeValue(item.elem, kAXPositionAttribute as CFString, posVal)
            }
        }
    }

    /// Moves a window without modifying its `AXSize` (zero layout reflow — ideal for fast stage parking/unparking!).
    @discardableResult
    public func setWindowOrigin(windowID: UInt32, ownerPID: Int32, origin: CGPoint) -> Bool {
        guard isTrusted, let elem = resolveAXElement(windowID: windowID, ownerPID: ownerPID) else {
            return false
        }
        AXUIElementSetMessagingTimeout(elem, 0.2)
        var pt = origin
        guard let posVal = AXValueCreate(.cgPoint, &pt) else { return false }
        return AXUIElementSetAttributeValue(elem, kAXPositionAttribute as CFString, posVal) == .success
    }

    public func getWindowFrame(windowID: UInt32, ownerPID: Int32) -> CGRect? {
        if isTrusted, let elem = resolveAXElement(windowID: windowID, ownerPID: ownerPID),
           let pos = copyPoint(elem, attribute: kAXPositionAttribute as CFString),
           let size = copySize(elem, attribute: kAXSizeAttribute as CFString) {
            return CGRect(origin: pos, size: size)
        }
        return cgWindowBounds(for: windowID)
    }

    /// Raises ONLY this specific window (`kAXRaiseAction`) and, when `makeKey == true`, switches WindowServer frontmost
    /// process & key window focus (`_SLPSSetFrontProcessWithOptions` with `kCPSUserGenerated = 0x200`) WITHOUT setting
    /// `kAXFrontmostAttribute = true` (which would bring ALL windows of a multi-window app like Safari or Teams forward!).
    public func raiseWindow(
        windowID: UInt32,
        ownerPID: Int32,
        makeKey: Bool = false,
        protectedStageWIDs: Set<UInt32> = []
    ) {
        _ = protectedStageWIDs
        setApplicationHidden(pid: ownerPID, hidden: false)
        var skyFocused = false
        if makeKey {
            skyFocused = SkyLightBridge.shared.focusWindowProcess(pid: ownerPID, windowID: windowID)
        }
        if isTrusted, let elem = resolveAXElement(windowID: windowID, ownerPID: ownerPID) {
            AXUIElementSetMessagingTimeout(elem, 0.12)
            _ = AXUIElementPerformAction(elem, kAXRaiseAction as CFString)
            if makeKey {
                _ = AXUIElementSetAttributeValue(elem, kAXMainAttribute as CFString, kCFBooleanTrue)
                _ = AXUIElementSetAttributeValue(elem, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                // Only fall back to `kAXFrontmostAttribute` if SkyLight per-window activation was unavailable!
                if !skyFocused {
                    let appElem = AXUIElementCreateApplication(ownerPID)
                    AXUIElementSetMessagingTimeout(appElem, 0.10)
                    _ = AXUIElementSetAttributeValue(appElem, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                }
            }
        }
    }

    // MARK: - Fast CGWindowList Helpers (Used during 120Hz Drag Tracking & Zero-Timeout Window Liveness Checks)

    /// Returns WindowServer's complete window table (`[.optionAll]` — which includes BOTH on-screen windows AND
    /// `Cmd+H` hidden app windows, unlike `[.optionIncludingWindow]` which omits `Cmd+H` hidden windows!).
    public func allWindowServerEntriesByID() -> [UInt32: [String: Any]] {
        guard let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return [:]
        }
        var map: [UInt32: [String: Any]] = [:]
        map.reserveCapacity(list.count)
        for entry in list {
            if let wid = entry[kCGWindowNumber as String] as? UInt32 {
                map[wid] = entry
            }
        }
        return map
    }

    public func isWindowCurrentlyOnScreen(windowID: UInt32) -> Bool {
        guard windowID != 0,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        return list.contains { ($0[kCGWindowNumber as String] as? UInt32) == windowID }
    }

    /// Returns the topmost on-screen `CGWindowID` from `candidateWIDs` in WindowServer's front-to-back order,
    /// used to order stage resize handles & split dividers immediately above the active stage's windows (and below any
    /// unstaged window higher in sort order!).
    public func topmostVisibleWindowID(in candidateWIDs: Set<UInt32>) -> UInt32? {
        guard !candidateWIDs.isEmpty,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for info in list {
            if let wid = info[kCGWindowNumber as String] as? UInt32, candidateWIDs.contains(wid) {
                let alpha = info[kCGWindowAlpha as String] as? Double ?? 1.0
                if alpha > 0.05 {
                    return wid
                }
            }
        }
        return nil
    }

    /// Returns `true` when another regular (`layer == 0`) app window sits higher in WindowServer's front-to-back
    /// z-order than `windowID` and overlaps `targetRect`, allowing screen-edge push to peek a docked Stage Rail
    /// over a foreground unstaged window without affecting unoccluded docked rails.
    public func isWindowOccludedByHigherNormalWindow(windowID: UInt32, targetRect: CGRect) -> Bool {
        guard windowID != 0,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        let checkRect = targetRect.insetBy(dx: 4.0, dy: 8.0)
        for info in list {
            let wid = info[kCGWindowNumber as String] as? UInt32 ?? 0
            if wid == windowID {
                return false
            }
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            guard layer == 0 else { continue }
            let ownerPID = info[kCGWindowOwnerPID as String] as? Int32 ?? 0
            guard ownerPID != ownPID else { continue }
            let alpha = info[kCGWindowAlpha as String] as? Double ?? 1.0
            guard alpha > 0.05 else { continue }
            if let bDict = info[kCGWindowBounds as String] as? NSDictionary,
               let rect = CGRect(dictionaryRepresentation: bDict),
               rect.intersects(checkRect) {
                return true
            }
        }
        return false
    }

    /// Returns `true` if `pid` currently has ANY visible window or floating overlay panel on screen (including
    /// MS Teams Call PiP, Screen-Sharing toolbar, or a second unstaged Safari/Teams window) that is NOT in `stagedWindowIDs`!
    public func hasAnyUnstagedVisibleWindowOnScreen(
        pid: Int32,
        stagedWindowIDs: Set<UInt32>,
        parkedWindowIDs: Set<UInt32> = []
    ) -> Bool {
        guard pid > 0, pid != ownPID,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        for entry in list {
            guard let entryPID = entry[kCGWindowOwnerPID as String] as? Int32,
                  entryPID == pid,
                  let layer = entry[kCGWindowLayer as String] as? Int,
                  layer >= 0,
                  let wid = entry[kCGWindowNumber as String] as? UInt32,
                  !stagedWindowIDs.contains(wid),
                  !parkedWindowIDs.contains(wid),
                  let bounds = entry[kCGWindowBounds as String] as? [String: Any],
                  let x = bounds["X"] as? Double,
                  let y = bounds["Y"] as? Double,
                  let w = bounds["Width"] as? Double,
                  let h = bounds["Height"] as? Double,
                  w >= 48, h >= 28,
                  x < 10000, y < 10000 else {
                continue
            }
            let alpha = entry[kCGWindowAlpha as String] as? Double ?? 1.0
            if alpha > 0.05 {
                return true
            }
        }
        return false
    }

    /// Returns `true` if `pid` currently has an active floating (`layer > 0`) call monitor, PiP, or screen-sharing bar on screen.
    public func hasFloatingOverlayWindowOnScreen(pid: Int32) -> Bool {
        guard pid > 0, pid != ownPID,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        for entry in list {
            guard let entryPID = entry[kCGWindowOwnerPID as String] as? Int32,
                  entryPID == pid,
                  let layer = entry[kCGWindowLayer as String] as? Int,
                  layer > 0 && layer < 24,
                  let bounds = entry[kCGWindowBounds as String] as? [String: Any],
                  let w = bounds["Width"] as? Double,
                  let h = bounds["Height"] as? Double,
                  w >= 48, h >= 28 else {
                continue
            }
            let alpha = entry[kCGWindowAlpha as String] as? Double ?? 1.0
            if alpha > 0.05 {
                return true
            }
        }
        return false
    }

    /// Hit-tests the topmost interactive window/panel at `cgPoint` across all layers (`layer >= 0`), including floating
    /// call bars / PiPs and Dock / Notification Center, so SideStage knows what the user actually clicked on!
    public func topmostVisibleWindowAt(
        cgPoint: CGPoint,
        excludingWindowIDs: Set<UInt32> = []
    ) -> (windowID: UInt32, ownerPID: Int32, ownerBundleID: String, layer: Int, bounds: CGRect)? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for entry in list {
            guard let layer = entry[kCGWindowLayer as String] as? Int,
                  layer >= 0 && layer < 24, // exclude menu bar & status indicators
                  let pid = entry[kCGWindowOwnerPID as String] as? Int32,
                  pid != ownPID,
                  let wid = entry[kCGWindowNumber as String] as? UInt32,
                  !excludingWindowIDs.contains(wid),
                  let alpha = entry[kCGWindowAlpha as String] as? Double, alpha > 0.05,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary else {
                continue
            }
            let ownerName = entry[kCGWindowOwnerName as String] as? String ?? ""
            if ownerName == "AntiBurn OLED Guard" || ownerName == "Window Server" {
                continue
            }
            var bounds = CGRect.zero
            guard CGRectMakeWithDictionaryRepresentation(boundsDict, &bounds),
                  bounds.width >= 40, bounds.height >= 24,
                  bounds.contains(cgPoint) else {
                continue
            }
            let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
            return (wid, pid, bundleID, layer, bounds)
        }
        return nil
    }

    /// Returns `true` iff `windowID` is currently unhidden and is the topmost visible standard (`layer == 0`)
    /// application window in `WindowServer` — ensuring focus-dimming tools (such as AntiBurn OLED Guard) see a direct
    /// window-to-window focus handoff before any outgoing stage window is veiled or hidden!
    public func isTopmostOnScreenStandardWindow(windowID: UInt32, ownerPID: Int32) -> Bool {
        guard windowID != 0 else { return false }
        if let app = NSRunningApplication(processIdentifier: ownerPID), app.isHidden {
            return false
        }
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        let hiddenPIDs = Set(
            NSWorkspace.shared.runningApplications
                .filter(\.isHidden)
                .map(\.processIdentifier)
        )
        for info in list {
            guard let pid = info[kCGWindowOwnerPID as String] as? Int32,
                  pid != ownPID,
                  !hiddenPIDs.contains(pid),
                  let layer = info[kCGWindowLayer as String] as? Int,
                  layer == 0,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let w = bounds["Width"] as? Double,
                  let h = bounds["Height"] as? Double,
                  w >= 220, h >= 160 else {
                continue
            }
            let ownerName = info[kCGWindowOwnerName as String] as? String ?? ""
            if ownerName == "AntiBurn OLED Guard" {
                continue
            }
            let alpha = info[kCGWindowAlpha as String] as? Double ?? 1.0
            guard alpha > 0.15 else { continue }
            let topWID = info[kCGWindowNumber as String] as? UInt32 ?? 0
            return topWID == windowID
        }
        return false
    }

    /// Kernel/WindowServer-backed liveness check (zero IPC to the target app's main thread!):
    /// Returns `true` if `windowID` is currently mapped on screen in `WindowServer` OR belongs to a `Cmd+H` hidden app.
    public func isWindowOnScreenOrAppHiddenInWindowServer(
        windowID: UInt32,
        ownerPID: Int32,
        windowTable: [UInt32: [String: Any]]? = nil
    ) -> Bool {
        guard windowID != 0 else { return false }
        let table = windowTable ?? allWindowServerEntriesByID()
        guard let entry = table[windowID] else {
            return false
        }
        let isOnScreen = (entry[kCGWindowIsOnscreen as String] as? Bool) == true
            || (entry[kCGWindowIsOnscreen as String] as? Int) == 1
        if isOnScreen {
            return true
        }
        if let app = NSRunningApplication(processIdentifier: ownerPID), !app.isTerminated, app.isHidden {
            return true
        }
        return false
    }

    /// Determines whether `windowID` has genuinely been closed — NEVER returning `true` when:
    /// - the app is `Cmd+H` hidden in-place by SideStage (`[.optionIncludingWindow]` omits hidden windows, so we MUST query `[.optionAll]`!), OR
    /// - the app's main thread is momentarily busy (e.g. opening a file/URL and timing out on Accessibility IPC).
    public func isWindowDefinitelyClosed(
        windowID: UInt32,
        ownerPID: Int32,
        windowTable: [UInt32: [String: Any]]? = nil
    ) -> Bool {
        guard windowID != 0 else { return true }
        guard let app = NSRunningApplication(processIdentifier: ownerPID), !app.isTerminated else {
            return true
        }

        // 1. Query WindowServer's COMPLETE `.optionAll` table (0.1ms, includes Cmd+H hidden windows & immune to app stalls):
        let table = windowTable ?? allWindowServerEntriesByID()
        if table.isEmpty {
            // Unexpected WindowServer failure -> never evict stages!
            return false
        }
        guard let entry = table[windowID] else {
            // Window ID no longer exists anywhere in WindowServer's `.optionAll` table -> genuinely destroyed!
            return true
        }

        let isOnScreen = (entry[kCGWindowIsOnscreen as String] as? Bool) == true
            || (entry[kCGWindowIsOnscreen as String] as? Int) == 1
        if isOnScreen || app.isHidden {
            // Window is actively mapped on screen OR its app is hidden in-place via Cmd+H (`app.hide()`) -> STILL OPEN!
            return false
        }

        // 2. Window exists in `.optionAll` with `onscreen == 0` while app is NOT hidden (minimized in Dock,
        //    on another Space, or ordered-out after Cmd+W). Confirm via AX ONLY if AX completes with `.success`!
        guard isTrusted else { return false }
        let appElem = AXUIElementCreateApplication(ownerPID)
        AXUIElementSetMessagingTimeout(appElem, 0.45)

        var rawWindows: CFTypeRef?
        let axErr = AXUIElementCopyAttributeValue(appElem, kAXWindowsAttribute as CFString, &rawWindows)
        guard axErr == .success, let axWindows = rawWindows as? [AXUIElement] else {
            // AX timed out or could not complete while app is busy -> assume window is STILL OPEN!
            return false
        }

        for w in axWindows {
            var wid: CGWindowID = 0
            if _AXUIElementGetWindow(w, &wid) == .success && wid == windowID {
                return false
            }
        }
        return true
    }

    public func cgWindowBounds(for windowID: UInt32) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(windowID)) as? [[String: Any]],
              let entry = list.first,
              let dict = entry[kCGWindowBounds as String] as? NSDictionary else {
            return nil
        }
        var rect = CGRect.zero
        return CGRectMakeWithDictionaryRepresentation(dict, &rect) ? rect : nil
    }

    /// Single-pass (< 0.08ms, ZERO AX IPC!) `CGWindowList` snapshot on `mouseDown`, returning both the topmost visible
    /// window/panel (for click-intent tracking) and all `layer == 0` standard candidate windows under `cgPoint`!
    public func snapshotWindowsUnderPoint(
        cgPoint: CGPoint,
        excludingWindowIDs: Set<UInt32> = []
    ) -> (
        topVisible: (windowID: UInt32, ownerPID: Int32, ownerBundleID: String, layer: Int, bounds: CGRect)?,
        standardCandidates: [(windowID: UInt32, ownerPID: Int32, bounds: CGRect)]
    ) {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return (nil, [])
        }
        if cachedRegularPIDs.isEmpty {
            rebuildRegularPIDsCache()
        }

        var topVisible: (windowID: UInt32, ownerPID: Int32, ownerBundleID: String, layer: Int, bounds: CGRect)?
        var standardCandidates: [(windowID: UInt32, ownerPID: Int32, bounds: CGRect)] = []

        for entry in list {
            guard let layer = entry[kCGWindowLayer as String] as? Int,
                  layer >= 0 && layer < 24,
                  let pid = entry[kCGWindowOwnerPID as String] as? Int32,
                  pid != ownPID,
                  let wid = entry[kCGWindowNumber as String] as? UInt32,
                  !excludingWindowIDs.contains(wid),
                  let alpha = entry[kCGWindowAlpha as String] as? Double, alpha > 0.05,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary else {
                continue
            }
            let ownerName = entry[kCGWindowOwnerName as String] as? String ?? ""
            if ownerName == "AntiBurn OLED Guard" || ownerName == "Window Server" {
                continue
            }

            var bounds = CGRect.zero
            guard CGRectMakeWithDictionaryRepresentation(boundsDict, &bounds),
                  bounds.contains(cgPoint) else {
                continue
            }

            if topVisible == nil, bounds.width >= 40, bounds.height >= 24 {
                let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
                topVisible = (wid, pid, bundleID, layer, bounds)
            }

            if layer == 0,
               alpha > 0.15,
               cachedRegularPIDs.contains(pid),
               bounds.width >= 100,
               bounds.height >= 70,
               standardCandidates.count < 6 {
                standardCandidates.append((wid, pid, bounds))
            }

            if topVisible != nil && standardCandidates.count >= 6 {
                break
            }
        }
        return (topVisible, standardCandidates)
    }

    /// Returns all candidate `layer == 0` regular app windows at `cgPoint` in front-to-back order (ZERO AX IPC!),
    /// so `DragSessionMonitor` locks onto whichever window under the cursor actually moves!
    public func standardWindowsAt(
        cgPoint: CGPoint,
        excludingWindowIDs: Set<UInt32> = []
    ) -> [(windowID: UInt32, ownerPID: Int32, bounds: CGRect)] {
        snapshotWindowsUnderPoint(cgPoint: cgPoint, excludingWindowIDs: excludingWindowIDs).standardCandidates
    }

    /// Ultra-fast zero-AX-IPC hit test for window drag initiation so `mouseDown` / `mouseDragged` never blocks WindowServer!
    public func topmostStandardWindowAt(cgPoint: CGPoint, excludingWindowIDs: Set<UInt32> = []) -> (windowID: UInt32, ownerPID: Int32, bounds: CGRect)? {
        standardWindowsAt(cgPoint: cgPoint, excludingWindowIDs: excludingWindowIDs).first
    }

    // MARK: - Private Helpers

    private func resolveAXElement(windowID: UInt32, ownerPID: Int32) -> AXUIElement? {
        if let cached = axElementByWindowID[windowID] {
            var checkWID: CGWindowID = 0
            if _AXUIElementGetWindow(cached, &checkWID) == .success,
               checkWID == windowID,
               copyString(cached, attribute: kAXRoleAttribute as CFString) == (kAXWindowRole as String) {
                return cached
            }
            axElementByWindowID.removeValue(forKey: windowID)
        }

        let appElem = AXUIElementCreateApplication(ownerPID)
        AXUIElementSetMessagingTimeout(appElem, 0.30)
        var rawWindows: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElem, kAXWindowsAttribute as CFString, &rawWindows) == .success,
              let axWindows = rawWindows as? [AXUIElement] else {
            return nil
        }

        for w in axWindows {
            var wid: CGWindowID = 0
            if _AXUIElementGetWindow(w, &wid) == .success && wid == windowID {
                axElementByWindowID[windowID] = w
                return w
            }
        }
        return nil
    }

    private func enumerateCGFallbackWindows() -> [LiveWindowInfo] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var appsByPID: [Int32: NSRunningApplication] = [:]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            appsByPID[app.processIdentifier] = app
        }

        var results: [LiveWindowInfo] = []
        var ordinalByPID: [Int32: Int] = [:]
        for entry in list {
            guard let layer = entry[kCGWindowLayer as String] as? Int, layer == 0,
                  let pid = entry[kCGWindowOwnerPID as String] as? Int32,
                  pid != ownPID,
                  let app = appsByPID[pid],
                  let wid = entry[kCGWindowNumber as String] as? UInt32,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary else {
                continue
            }
            let bundleID = app.bundleIdentifier ?? "pid.\(pid)"
            guard !Self.ignoredBundleIDs.contains(bundleID) else { continue }
            var rect = CGRect.zero
            guard CGRectMakeWithDictionaryRepresentation(boundsDict, &rect),
                  rect.width >= 100, rect.height >= 70 else { continue }
            let ord = ordinalByPID[pid, default: 0]
            ordinalByPID[pid] = ord + 1
            let title = entry[kCGWindowName as String] as? String ?? ""
            results.append(
                LiveWindowInfo(
                    windowID: wid,
                    ownerPID: pid,
                    bundleIdentifier: bundleID,
                    appName: app.localizedName ?? bundleID,
                    appBundlePath: app.bundleURL?.path,
                    title: title,
                    documentURL: nil,
                    axDetectedURL: nil,
                    frame: rect,
                    isMinimized: false,
                    isFullScreen: false,
                    windowOrdinal: ord
                )
            )
        }
        return results
    }

    /// Lightweight shallow Accessibility scan for a browser window's active URL without triggering AppleEvents dialogs!
    private func extractBrowserURLViaAX(from windowElem: AXUIElement, depth: Int = 0) -> String? {
        guard depth <= 4 else { return nil }
        AXUIElementSetMessagingTimeout(windowElem, 0.04)

        if let urlObj = copyURLString(windowElem, attribute: "AXURL" as CFString),
           urlObj.hasPrefix("http://") || urlObj.hasPrefix("https://") {
            return urlObj
        }
        if let doc = copyString(windowElem, attribute: kAXDocumentAttribute as CFString),
           doc.hasPrefix("http://") || doc.hasPrefix("https://") {
            return doc
        }

        let role = copyString(windowElem, attribute: kAXRoleAttribute as CFString) ?? ""
        if role == (kAXTextFieldRole as String) || role == "AXComboBox" {
            let desc = (copyString(windowElem, attribute: kAXDescriptionAttribute as CFString) ?? "").lowercased()
            if desc.contains("address") || desc.contains("url") || desc.contains("location") || desc.contains("smart search") {
                if let rawVal = copyString(windowElem, attribute: kAXValueAttribute as CFString)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !rawVal.isEmpty, !rawVal.contains(" ") {
                    if rawVal.hasPrefix("http://") || rawVal.hasPrefix("https://") {
                        return rawVal
                    } else if rawVal.contains(".") {
                        return "https://\(rawVal)"
                    }
                }
            }
        }

        var rawChildren: CFTypeRef?
        guard AXUIElementCopyAttributeValue(windowElem, kAXChildrenAttribute as CFString, &rawChildren) == .success,
              let children = rawChildren as? [AXUIElement] else {
            return nil
        }

        for child in children.prefix(16) {
            if let found = extractBrowserURLViaAX(from: child, depth: depth + 1) {
                return found
            }
        }
        return nil
    }

    private func copyString(_ element: AXUIElement, attribute: CFString) -> String? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &val) == .success else { return nil }
        return val as? String
    }

    private func copyURLString(_ element: AXUIElement, attribute: CFString) -> String? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &val) == .success, let val else { return nil }
        if let url = val as? URL { return url.absoluteString }
        return val as? String
    }

    private func copyBool(_ element: AXUIElement, attribute: CFString) -> Bool? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &val) == .success else { return nil }
        return val as? Bool
    }

    private func copyPoint(_ element: AXUIElement, attribute: CFString) -> CGPoint? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &val) == .success,
              let val,
              CFGetTypeID(val) == AXValueGetTypeID() else { return nil }
        let axVal = val as! AXValue
        var pt = CGPoint.zero
        return AXValueGetValue(axVal, .cgPoint, &pt) ? pt : nil
    }

    private func copySize(_ element: AXUIElement, attribute: CFString) -> CGSize? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &val) == .success,
              let val,
              CFGetTypeID(val) == AXValueGetTypeID() else { return nil }
        let axVal = val as! AXValue
        var sz = CGSize.zero
        return AXValueGetValue(axVal, .cgSize, &sz) ? sz : nil
    }
}
