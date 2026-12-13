import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import Observation
import ScreenCaptureKit

@MainActor
@Observable
public final class PermissionsManager {
    public static let shared = PermissionsManager()

    public private(set) var hasAccessibility: Bool = false
    public private(set) var hasScreenRecording: Bool = false
    public let hadAccessibilityAtLaunch: Bool
    public let hadScreenRecordingAtLaunch: Bool
    public private(set) var didInteractWithPermissionsInThisSession: Bool = false
    public private(set) var isRelaunchInProgress: Bool = false
    public var onPermissionsUpdated: (() -> Void)?

    @ObservationIgnored
    private var monitorTask: Task<Void, Never>?

    private init() {
        let initialAX = AXIsProcessTrusted()
        let initialSC = CGPreflightScreenCaptureAccess()
        self.hadAccessibilityAtLaunch = initialAX
        self.hadScreenRecordingAtLaunch = initialSC
        self.hasAccessibility = initialAX
        self.hasScreenRecording = initialSC
    }

    public var hadAllPermissionsAtLaunch: Bool {
        hadAccessibilityAtLaunch && hadScreenRecordingAtLaunch
    }

    public var didPermissionsChangeSinceLaunch: Bool {
        AXIsProcessTrusted() != hadAccessibilityAtLaunch
            || CGPreflightScreenCaptureAccess() != hadScreenRecordingAtLaunch
    }

    public var allCorePermissionsGranted: Bool {
        hasAccessibility && hasScreenRecording
    }

    public func refresh() {
        let newAX = AXIsProcessTrusted()
        let newSC = CGPreflightScreenCaptureAccess()
        let changed = (newAX != hasAccessibility) || (newSC != hasScreenRecording)
        hasAccessibility = newAX
        hasScreenRecording = newSC
        if changed {
            onPermissionsUpdated?()
        }
    }

    public func startMonitoring() {
        monitorTask?.cancel()
        monitorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                self.refresh()
                let delayMs = self.allCorePermissionsGranted ? 4000 : 500
                try? await Task.sleep(for: .milliseconds(delayMs))
            }
        }
    }

    public func requestAccessibility() {
        didInteractWithPermissionsInThisSession = true
        _ = AccessibilityBridge.shared.promptForTrustIfNeeded()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    public func requestScreenRecording() {
        didInteractWithPermissionsInThisSession = true
        StageCoordinator.shared.settings.resumeGuidedTourOnNextLaunch = true
        StageCoordinator.shared.persistWorkspaceStateImmediately()
        _ = CGRequestScreenCaptureAccess()
        // Querying SCShareableContent ensures macOS registers SideStage in the Screen Recording list immediately
        Task {
            _ = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            await MainActor.run {
                self.refresh()
            }
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    public func revealAppBundleInFinder() {
        didInteractWithPermissionsInThisSession = true
        let targetURL = Bundle.main.bundleURL
        NSWorkspace.shared.activateFileViewerSelecting([targetURL])
    }

    public func relaunchApplication() {
        guard !isRelaunchInProgress else { return }
        isRelaunchInProgress = true

        let settings = StageCoordinator.shared.settings
        settings.onboardingStep = max(2, settings.onboardingStep)
        settings.resumeGuidedTourOnNextLaunch = true

        if let delegate = AppDelegate.shared {
            delegate.performShutdownCleanupOnce()
        } else {
            StageCoordinator.shared.persistWorkspaceStateImmediately()
            StageCoordinator.shared.unparkAllWindowsForShutdown()
            SkyLightBridge.shared.restoreAllWindowAlphasSync()
        }

        let bundleURL = Bundle.main.bundleURL
        let bundlePath = bundleURL.pathExtension == "app" ? bundleURL.path : ""
        let execPath = Bundle.main.executablePath

        _ = Self.spawnDetachedRelaunchHelper(
            waitForExternalReopenSeconds: 0.18,
            bundlePath: bundlePath,
            executablePath: execPath
        )

        NSApplication.shared.terminate(nil)
        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 0.35) {
            Darwin._exit(0)
        }
    }

    /// Spawns an isolated session (`POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT`) relaunch watchdog
    /// that holds zero file descriptors from the dying process, waits until this PID has exited, and
    /// launches a fresh `SideStage` instance if macOS hasn't already started one.
    nonisolated public static func spawnDetachedRelaunchHelper(
        waitForExternalReopenSeconds: Double,
        bundlePath: String,
        executablePath: String?
    ) -> Bool {
        let ownPID = String(ProcessInfo.processInfo.processIdentifier)
        let execPath = executablePath ?? ""
        let waitStr = String(format: "%.2f", max(0.05, waitForExternalReopenSeconds))

        let script = """
        trap '' HUP TERM INT
        OLD_PID="$1"
        APP_PATH="$2"
        EXEC_PATH="$3"
        WAIT_SECS="$4"

        i=0
        while kill -0 "$OLD_PID" 2>/dev/null && [ "$i" -lt 60 ]; do
            sleep 0.05
            i=$((i + 1))
        done

        sleep "$WAIT_SECS"

        is_new_running() {
            for pid in $(/usr/bin/pgrep -x "SideStage" 2>/dev/null); do
                if [ "$pid" != "$OLD_PID" ]; then
                    return 0
                fi
            done
            return 1
        }

        if is_new_running; then
            exit 0
        fi

        if [ -n "$APP_PATH" ] && [ -d "$APP_PATH" ]; then
            /usr/bin/open -n "$APP_PATH" >/dev/null 2>&1 || true
            sleep 0.65
            if is_new_running; then
                exit 0
            fi
            /usr/bin/open -a "$APP_PATH" >/dev/null 2>&1 || true
            sleep 0.65
            if is_new_running; then
                exit 0
            fi
        fi

        if [ -n "$EXEC_PATH" ] && [ -x "$EXEC_PATH" ]; then
            "$EXEC_PATH" >/dev/null 2>&1 &
        fi
        """

        let args = ["/bin/sh", "-c", script, "sidestage-relaunch", ownPID, bundlePath, execPath, waitStr]

        var attr: posix_spawnattr_t? = nil
        guard posix_spawnattr_init(&attr) == 0 else { return false }
        defer { _ = posix_spawnattr_destroy(&attr) }

        let spawnFlags = Int16(truncatingIfNeeded: POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT)
        _ = posix_spawnattr_setflags(&attr, spawnFlags)

        var fileActions: posix_spawn_file_actions_t? = nil
        guard posix_spawn_file_actions_init(&fileActions) == 0 else { return false }
        defer { _ = posix_spawn_file_actions_destroy(&fileActions) }

        _ = posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        _ = posix_spawn_file_actions_addopen(&fileActions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        _ = posix_spawn_file_actions_addopen(&fileActions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)

        let cArgs: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) } + [nil]
        defer {
            for ptr in cArgs where ptr != nil {
                free(ptr)
            }
        }

        let envPairs = ProcessInfo.processInfo.environment.map { "\($0.key)=\($0.value)" }
        let cEnv: [UnsafeMutablePointer<CChar>?] = envPairs.map { strdup($0) } + [nil]
        defer {
            for ptr in cEnv where ptr != nil {
                free(ptr)
            }
        }

        var childPID: pid_t = 0
        let rc = cArgs.withUnsafeBufferPointer { argvBuf in
            cEnv.withUnsafeBufferPointer { envBuf in
                posix_spawn(&childPID, "/bin/sh", &fileActions, &attr, argvBuf.baseAddress, envBuf.baseAddress)
            }
        }
        return rc == 0 && childPID > 0
    }
}
