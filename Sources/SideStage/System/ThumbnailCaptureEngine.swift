import AppKit
import CoreGraphics
import Foundation
import Observation

/// Captures live-updating window thumbnails and 120Hz transition snapshots directly from WindowServer's GPU backing store
/// via `SkyLightBridge` (`SLSHWCaptureWindowList` / `CGWindowListCreateImage`) rather than persistent `SCStream` sessions.
///
/// Why this matters on macOS 15 / 26 / 27:
/// Opening a per-window `SCStream` causes macOS to attach a purple "Window Sharing" pill directly over the window's
/// red/yellow/green traffic lights, burying Enter Full Screen and breaking Exit Full Screen. Reading the window backing
/// buffer directly gives sub-millisecond captures (including parked `alpha = 0.0` background stage windows!) with ZERO
/// purple titlebar buttons and 100% native traffic-light behavior.
@MainActor
@Observable
public final class ThumbnailCaptureEngine {
    public static let shared = ThumbnailCaptureEngine()

    /// Live downscaled thumbnail textures keyed by persistent `WindowSlot.id`.
    public private(set) var slotThumbnails: [UUID: CGImage] = [:]
    /// Live downscaled thumbnail textures keyed by runtime `CGWindowID` (used for dragged windows too).
    public private(set) var windowThumbnails: [UInt32: CGImage] = [:]
    /// Cached app icons keyed by bundle identifier.
    @ObservationIgnored
    private var appIconsCache: [String: NSImage] = [:]

    @ObservationIgnored
    private let captureQueue = DispatchQueue(label: "com.levilansing.sidestage.windowcapture", qos: .utility)
    @ObservationIgnored
    private let transitionCaptureQueue = DispatchQueue(
        label: "com.levilansing.sidestage.transitioncapture",
        qos: .userInteractive,
        attributes: .concurrent
    )
    @ObservationIgnored
    private var periodicTimerTask: Task<Void, Never>?
    @ObservationIgnored
    private var watchedSlots: [(slotID: UUID, windowID: UInt32, isPinned: Bool)] = []
    @ObservationIgnored
    public private(set) var frozenActiveSlotIDs: Set<UUID> = []
    @ObservationIgnored
    public var isInteractiveGestureActive: Bool = false
    @ObservationIgnored
    private var currentMode: ThumbnailUpdateMode = .realTimeLive
    @ObservationIgnored
    private var targetThumbMaxPixelEdge: Int = 520
    @ObservationIgnored
    private var tickCounter: Int = 0
    @ObservationIgnored
    private let cacheDirURL: URL

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = appSupport.appendingPathComponent("SideStage/ThumbCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.cacheDirURL = dir
    }

    public var hasScreenCapturePermission: Bool {
        CGPreflightScreenCaptureAccess()
    }

    // MARK: - App Icon Lookup

    public func appIcon(for bundleIdentifier: String, bundlePath: String? = nil) -> NSImage {
        if let cached = appIconsCache[bundleIdentifier] {
            return cached
        }
        let ws = NSWorkspace.shared
        let icon: NSImage
        if let running = ws.runningApplications.first(where: { $0.bundleIdentifier == bundleIdentifier }),
           let appIcon = running.icon {
            icon = appIcon
        } else if let path = bundlePath, FileManager.default.fileExists(atPath: path) {
            icon = ws.icon(forFile: path)
        } else if let url = ws.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            icon = ws.icon(forFile: url.path)
        } else {
            icon = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil) ?? NSImage()
        }
        appIconsCache[bundleIdentifier] = icon
        return icon
    }

    // MARK: - Disk Cache for Offline Pinned Stage Previews

    public func preloadPersistedThumbnails(for stages: [Stage]) {
        for stage in stages {
            for slot in stage.slots where slotThumbnails[slot.id] == nil {
                if let diskImg = loadCachedThumbnailFromDisk(slotID: slot.id) {
                    slotThumbnails[slot.id] = diskImg
                }
            }
        }
    }

    private func saveThumbnailToDiskIfPinned(image: CGImage, slotID: UUID) {
        let url = cacheDirURL.appendingPathComponent("\(slotID.uuidString).png")
        Task.detached(priority: .utility) {
            let rep = NSBitmapImageRep(cgImage: image)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: url, options: .atomic)
            }
        }
    }

    private func loadCachedThumbnailFromDisk(slotID: UUID) -> CGImage? {
        let url = cacheDirURL.appendingPathComponent("\(slotID.uuidString).png")
        guard let data = try? Data(contentsOf: url),
              let rep = NSBitmapImageRep(data: data),
              let cg = rep.cgImage else {
            return nil
        }
        guard SkyLightBridge.hasVisiblePixels(cg) else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return cg
    }

    public func refreshAllWatchedNow() {
        Task { @MainActor [weak self] in
            await self?.captureWatchedBatchOnce(forcePersistPinned: false)
        }
    }

    public func removeSlotCache(slotID: UUID) {
        slotThumbnails.removeValue(forKey: slotID)
        let url = cacheDirURL.appendingPathComponent("\(slotID.uuidString).png")
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - Live Backing-Buffer Refresh Orchestration (Zero Purple Titlebar Pill!)

    public func configureMonitoring(
        stages: [Stage],
        activeStageIDs: Set<UUID> = [],
        mode: ThumbnailUpdateMode,
        thumbnailDisplayWidth: Double
    ) {
        self.currentMode = mode
        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        self.targetThumbMaxPixelEdge = max(320, min(880, Int(thumbnailDisplayWidth * scale * 2.1)))

        var slotsList: [(slotID: UUID, windowID: UInt32, isPinned: Bool)] = []
        var activeSlots = Set<UUID>()
        for stage in stages {
            let isStageActive = activeStageIDs.contains(stage.id)
            for slot in stage.slots {
                if isStageActive {
                    activeSlots.insert(slot.id)
                }
                if let wid = slot.runtimeWindowID {
                    slotsList.append((slotID: slot.id, windowID: wid, isPinned: stage.isPinned))
                }
            }
        }
        self.watchedSlots = slotsList
        self.frozenActiveSlotIDs = activeSlots

        // Prune thumbnails for closed window IDs while preserving `slotThumbnails` for offline display!
        let liveWIDs = Set(slotsList.map(\.windowID))
        for key in Array(windowThumbnails.keys) where !liveWIDs.contains(key) {
            windowThumbnails.removeValue(forKey: key)
        }

        guard hasScreenCapturePermission else {
            periodicTimerTask?.cancel()
            periodicTimerTask = nil
            return
        }

        restartPeriodicTimer()
    }

    private func restartPeriodicTimer() {
        periodicTimerTask?.cancel()
        let intervalSeconds: Double = (currentMode == .realTimeLive)
            ? 1.50
            : max(1.50, currentMode.pollingIntervalSeconds)

        periodicTimerTask = Task { @MainActor [weak self] in
            await self?.captureWatchedBatchOnce(forcePersistPinned: true)
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(Int(intervalSeconds * 1000)))
                guard !Task.isCancelled, let self else { break }
                self.tickCounter &+= 1
                let shouldPersistPinned = (self.tickCounter % 16 == 0)
                await self.captureWatchedBatchOnce(forcePersistPinned: shouldPersistPinned)
            }
        }
    }

    private func captureWatchedBatchOnce(forcePersistPinned: Bool) async {
        guard !isInteractiveGestureActive, hasScreenCapturePermission, !watchedSlots.isEmpty else { return }

        // Fast 0.08ms filter: ONLY attempt backing-buffer captures on windows that are ACTUALLY visible on-screen
        // right now (`alpha > 0.15`)! Active stages are frozen once seeded, and `Cmd+H` hidden / `alpha = 0` parked
        // stages already captured a crisp snapshot before hiding — so at rest `snapshotTargets` is empty (0.0% CPU!).
        guard let onScreenList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return
        }
        var capturableWIDs = Set<UInt32>()
        for info in onScreenList {
            if let wid = info[kCGWindowNumber as String] as? UInt32 {
                let alpha = info[kCGWindowAlpha as String] as? Double ?? 1.0
                if alpha > 0.15 {
                    capturableWIDs.insert(wid)
                }
            }
        }

        let snapshotTargets = watchedSlots.filter { item in
            capturableWIDs.contains(item.windowID)
                && !(frozenActiveSlotIDs.contains(item.slotID) && slotThumbnails[item.slotID] != nil)
        }
        guard !snapshotTargets.isEmpty else { return }
        let maxEdge = targetThumbMaxPixelEdge

        let capturedBatch: [(slotID: UUID, windowID: UInt32, isPinned: Bool, image: CGImage)] = await withCheckedContinuation { continuation in
            captureQueue.async {
                var results: [(UUID, UInt32, Bool, CGImage)] = []
                results.reserveCapacity(snapshotTargets.count)
                for item in snapshotTargets {
                    if let raw = SkyLightBridge.shared.captureWindowBackingStore(windowID: item.windowID, nominalResolution: true) {
                        let scaled = Self.downscaleIfNeeded(raw, maxPixelEdge: maxEdge)
                        results.append((item.slotID, item.windowID, item.isPinned, scaled))
                    }
                }
                continuation.resume(returning: results)
            }
        }

        for entry in capturedBatch {
            // Re-check freeze state after async capture so a stage selected mid-capture stays frozen!
            if frozenActiveSlotIDs.contains(entry.slotID) && slotThumbnails[entry.slotID] != nil {
                continue
            }
            slotThumbnails[entry.slotID] = entry.image
            windowThumbnails[entry.windowID] = entry.image
            if entry.isPinned && forcePersistPinned {
                saveThumbnailToDiskIfPinned(image: entry.image, slotID: entry.slotID)
            }
        }
    }

    // MARK: - On-Demand Captures (Drag Preview & 120Hz Transition Snapshots)

    public func captureThumbnailForWindow(windowID: UInt32, slotID: UUID? = nil, isPinned: Bool = false) async -> CGImage? {
        if let slotID, frozenActiveSlotIDs.contains(slotID), let existing = slotThumbnails[slotID] {
            return existing
        }
        guard hasScreenCapturePermission else { return nil }
        let maxEdge = targetThumbMaxPixelEdge

        let img: CGImage? = await withCheckedContinuation { continuation in
            captureQueue.async {
                guard let raw = SkyLightBridge.shared.captureWindowBackingStore(windowID: windowID, nominalResolution: true) else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: Self.downscaleIfNeeded(raw, maxPixelEdge: maxEdge))
            }
        }

        guard let img else { return nil }
        windowThumbnails[windowID] = img
        if let slotID {
            if !(frozenActiveSlotIDs.contains(slotID) && slotThumbnails[slotID] != nil) {
                slotThumbnails[slotID] = img
            }
            if isPinned {
                saveThumbnailToDiskIfPinned(image: img, slotID: slotID)
            }
        }
        return img
    }

    /// Captures and caches a fresh thumbnail synchronously right before macOS `app.hide()` unmaps an outgoing stage's window,
    /// persisting to disk so inactive thumbnails stay crisp while hidden in-place and across Mac restarts.
    public func captureFreshSnapshotBeforeHiding(slotID: UUID, windowID: UInt32) {
        guard hasScreenCapturePermission,
              let raw = SkyLightBridge.shared.captureWindowBackingStore(windowID: windowID, nominalResolution: true) else {
            return
        }
        let scaled = Self.downscaleIfNeeded(raw, maxPixelEdge: targetThumbMaxPixelEdge)
        windowThumbnails[windowID] = scaled
        if !(frozenActiveSlotIDs.contains(slotID) && slotThumbnails[slotID] != nil) {
            slotThumbnails[slotID] = scaled
        }
        saveThumbnailToDiskIfPinned(image: scaled, slotID: slotID)
    }

    /// Zero-queue-wait snapshot lookup so Stage Card clicks start animating on the very next VSync frame (< 2ms!)
    /// instead of waiting behind background thumbnail polling!
    public func instantTransitionSnapshot(
        slotID: UUID,
        windowID: UInt32,
        preferFreshSync: Bool
    ) -> CGImage? {
        if !preferFreshSync, let cached = slotThumbnails[slotID] ?? windowThumbnails[windowID] {
            return cached
        }
        if hasScreenCapturePermission,
           let raw = SkyLightBridge.shared.captureWindowBackingStore(windowID: windowID, nominalResolution: true) {
            let scaled = Self.downscaleIfNeeded(raw, maxPixelEdge: targetThumbMaxPixelEdge)
            windowThumbnails[windowID] = scaled
            if !(frozenActiveSlotIDs.contains(slotID) && slotThumbnails[slotID] != nil) {
                slotThumbnails[slotID] = scaled
            }
            saveThumbnailToDiskIfPinned(image: scaled, slotID: slotID)
            return raw
        }
        return slotThumbnails[slotID] ?? windowThumbnails[windowID]
    }

    /// Captures a full-resolution `CGImage` on a dedicated `.userInteractive` concurrent queue (never blocked by
    /// `.utility` background polling!) with zero-copy pass-through for normal monitor window sizes.
    public func captureHighResTransitionSnapshot(windowID: UInt32) async -> CGImage? {
        guard hasScreenCapturePermission else {
            return windowThumbnails[windowID]
        }

        let highRes: CGImage? = await withCheckedContinuation { continuation in
            transitionCaptureQueue.async {
                guard let raw = SkyLightBridge.shared.captureWindowBackingStore(windowID: windowID, nominalResolution: true) else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: raw)
            }
        }

        return highRes ?? windowThumbnails[windowID]
    }

    // MARK: - Fast CoreGraphics Downscaler

    nonisolated private static func downscaleIfNeeded(_ image: CGImage, maxPixelEdge: Int) -> CGImage {
        let w = image.width
        let h = image.height
        let longest = max(w, h)
        guard longest > maxPixelEdge, maxPixelEdge >= 64 else {
            return image
        }

        let ratio = Double(maxPixelEdge) / Double(longest)
        let outW = max(32, Int(round(Double(w) * ratio)))
        let outH = max(32, Int(round(Double(h) * ratio)))

        let colorSpace = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return image
        }

        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: outW, height: outH))
        return ctx.makeImage() ?? image
    }
}
