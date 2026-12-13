import AppKit
import Foundation

public actor BrowserInspector {
    public static let shared = BrowserInspector()

    public struct InspectedBrowserWindow: Sendable {
        public let title: String
        public let activeURL: String?
        public let tabURLs: [String]
    }

    private init() {}

    /// Builds rich `BrowserWindowMetadata` for a live browser window, combining zero-prompt AX URL detection
    /// with optional non-blocking AppleScript tab enumeration when supported.
    public func inspectMetadata(
        bundleIdentifier: String,
        windowTitle: String,
        axDetectedURL: String?,
        allowAppleEvents: Bool = true
    ) async -> BrowserWindowMetadata? {
        guard WindowFingerprint.knownBrowserBundleIDs.contains(bundleIdentifier) || axDetectedURL != nil else {
            return nil
        }

        if allowAppleEvents, let scripted = queryBrowserWindowsViaAppleScript(bundleID: bundleIdentifier) {
            let normTarget = WindowFingerprint.normalizeTitle(windowTitle)
            let matched = scripted.first { item in
                let normItem = WindowFingerprint.normalizeTitle(item.title)
                if !normTarget.isEmpty && !normItem.isEmpty {
                    return normItem == normTarget || normTarget.contains(normItem) || normItem.contains(normTarget)
                }
                if let axURL = axDetectedURL, let itemURL = item.activeURL {
                    return axURL == itemURL
                }
                return false
            }

            if let matched {
                return BrowserWindowMetadata(
                    activeURL: matched.activeURL ?? axDetectedURL,
                    tabURLs: Array(matched.tabURLs.prefix(25)),
                    profileHint: extractProfileHint(from: windowTitle)
                )
            }
        }

        if let axURL = axDetectedURL {
            return BrowserWindowMetadata(
                activeURL: axURL,
                tabURLs: [axURL],
                profileHint: extractProfileHint(from: windowTitle)
            )
        }

        return BrowserWindowMetadata(
            activeURL: nil,
            tabURLs: [],
            profileHint: extractProfileHint(from: windowTitle)
        )
    }

    /// Launches a missing application (and optionally opens saved browser URLs in a new browser window if needed).
    @MainActor
    public static func launchSavedSlotApplication(_ fingerprint: WindowFingerprint, openBrowserTabsIfNeeded: Bool = false) async -> Bool {
        let ws = NSWorkspace.shared
        let appURL: URL?
        if let path = fingerprint.appBundlePath, FileManager.default.fileExists(atPath: path) {
            appURL = URL(fileURLWithPath: path)
        } else {
            appURL = ws.urlForApplication(withBundleIdentifier: fingerprint.bundleIdentifier)
        }

        guard let resolvedAppURL = appURL else { return false }

        let isAlreadyRunning = ws.runningApplications.contains {
            $0.bundleIdentifier == fingerprint.bundleIdentifier && !$0.isTerminated
        }

        if openBrowserTabsIfNeeded,
           isAlreadyRunning,
           fingerprint.isBrowserWindow,
           let meta = fingerprint.browserMetadata {
            let urlsToOpen = !meta.tabURLs.isEmpty ? meta.tabURLs : (meta.activeURL.map { [$0] } ?? [])
            if !urlsToOpen.isEmpty {
                let openedViaScript = await BrowserInspector.shared.openNewBrowserWindow(
                    bundleID: fingerprint.bundleIdentifier,
                    urls: Array(urlsToOpen.prefix(8))
                )
                if openedViaScript {
                    return true
                }
                if let first = urlsToOpen.first, let url = URL(string: first) {
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = true
                    _ = try? await ws.open([url], withApplicationAt: resolvedAppURL, configuration: config)
                    return true
                }
            }
        }

        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        do {
            _ = try await ws.openApplication(at: resolvedAppURL, configuration: config)
            return true
        } catch {
            return false
        }
    }

    private func openNewBrowserWindow(bundleID: String, urls: [String]) -> Bool {
        guard let first = urls.first else { return false }
        let escapedFirst = escapeAppleScriptString(first)
        let extraTabs = urls.dropFirst().map(escapeAppleScriptString)

        let scriptSource: String?
        switch bundleID {
        case "com.apple.Safari", "com.apple.SafariTechnologyPreview":
            var lines = [
                "tell application id \"\(bundleID)\"",
                "  make new document with properties {URL:\"\(escapedFirst)\"}"
            ]
            for u in extraTabs {
                lines.append("  tell front window to make new tab with properties {URL:\"\(u)\"}")
            }
            lines.append("end tell")
            scriptSource = lines.joined(separator: "\n")

        case "com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac", "org.chromium.Chromium", "com.vivaldi.Vivaldi":
            var lines = [
                "tell application id \"\(bundleID)\"",
                "  set newWin to make new window",
                "  set URL of active tab of newWin to \"\(escapedFirst)\""
            ]
            for u in extraTabs {
                lines.append("  tell newWin to make new tab with properties {URL:\"\(u)\"}")
            }
            lines.append("end tell")
            scriptSource = lines.joined(separator: "\n")

        default:
            scriptSource = nil
        }

        guard let source = scriptSource, let script = NSAppleScript(source: source) else {
            return false
        }
        var err: NSDictionary?
        _ = script.executeAndReturnError(&err)
        return err == nil
    }

    private func queryBrowserWindowsViaAppleScript(bundleID: String) -> [InspectedBrowserWindow]? {
        let scriptSource: String?
        switch bundleID {
        case "com.apple.Safari", "com.apple.SafariTechnologyPreview":
            scriptSource = """
            set output to ""
            tell application id "\(bundleID)"
                repeat with w in windows
                    try
                        set wName to name of w
                        set cURL to URL of current tab of w
                        set tList to ""
                        repeat with t in tabs of w
                            set tURL to URL of t
                            if tURL is not missing value then
                                set tList to tList & tURL & "\\t"
                            end if
                        end repeat
                        set output to output & wName & "\\n" & cURL & "\\n" & tList & "\\n---WIN---\\n"
                    end try
                end repeat
            end tell
            return output
            """

        case "com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac", "org.chromium.Chromium", "com.vivaldi.Vivaldi":
            scriptSource = """
            set output to ""
            tell application id "\(bundleID)"
                repeat with w in windows
                    try
                        set wName to title of w
                        set cURL to URL of active tab of w
                        set tList to ""
                        repeat with t in tabs of w
                            set tURL to URL of t
                            if tURL is not missing value then
                                set tList to tList & tURL & "\\t"
                            end if
                        end repeat
                        set output to output & wName & "\\n" & cURL & "\\n" & tList & "\\n---WIN---\\n"
                    end try
                end repeat
            end tell
            return output
            """

        default:
            scriptSource = nil
        }

        guard let source = scriptSource, let script = NSAppleScript(source: source) else {
            return nil
        }
        var err: NSDictionary?
        let descriptor = script.executeAndReturnError(&err)
        guard err == nil, let raw = descriptor.stringValue, !raw.isEmpty else {
            return nil
        }

        var windows: [InspectedBrowserWindow] = []
        for block in raw.components(separatedBy: "\n---WIN---\n") {
            let lines = block.components(separatedBy: "\n")
            guard lines.count >= 2 else { continue }
            let title = lines[0]
            let active = lines[1].isEmpty ? nil : lines[1]
            let tabs = (lines.count >= 3 ? lines[2] : "")
                .components(separatedBy: "\t")
                .filter { !$0.isEmpty }
            windows.append(InspectedBrowserWindow(title: title, activeURL: active, tabURLs: tabs))
        }
        return windows
    }

    private func extractProfileHint(from title: String) -> String? {
        // Chrome/Edge/Brave often format as "Page Title - ProfileName - Google Chrome"
        let parts = title.components(separatedBy: " - ")
        if parts.count >= 3 {
            let candidate = parts[parts.count - 2].trimmingCharacters(in: .whitespacesAndNewlines)
            if !candidate.isEmpty && candidate.count < 32 {
                return candidate
            }
        }
        return nil
    }

    private func escapeAppleScriptString(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
