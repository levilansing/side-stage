import CoreFoundation
import CoreGraphics
import Foundation

/// Safe, crash-resilient dynamic bridge to SkyLight compositor window transform, alpha, capture, and cursor APIs.
/// Uses public APIs everywhere possible and only uses SkyLight to:
/// 1. Park inactive stage windows 100% off-screen via `SLSSetWindowTransform` while keeping `alpha = 1.0` so live
///    window thumbnails update continuously with zero purple macOS Window Sharing pills.
/// 2. Veil real windows (`alpha = 0.0`) strictly during ~190ms Virtual Window Zoom / Crossfade flights so browser
///    reflow jitter is never visible while the target window already holds active focus at `targetRect`.
/// 3. Allow floating resize divider handles to display resize cursors (`SetsCursorInBackground`) without stealing app focus.
public final class SkyLightBridge: @unchecked Sendable {
    public static let shared = SkyLightBridge()

    private typealias MainConnFn = @convention(c) () -> Int32
    private typealias GetAlphaFn = @convention(c) (Int32, UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetAlphaFn = @convention(c) (Int32, UInt32, Float) -> Int32
    private typealias SetTransformFn = @convention(c) (Int32, UInt32, CGAffineTransform) -> Int32
    private typealias OrderWindowFn = @convention(c) (Int32, UInt32, Int32, UInt32) -> Int32
    private typealias SetConnPropFn = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
    private typealias HWCaptureWindowListFn = @convention(c) (Int32, UnsafePointer<UInt32>, Int, UInt32) -> Unmanaged<CFArray>?
    private typealias CGWindowListCreateImageFn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    private typealias GetProcessForPIDFn = @convention(c) (Int32, UnsafeMutablePointer<UInt32>) -> Int32
    private typealias SetFrontProcessWithOptionsFn = @convention(c) (UnsafePointer<UInt32>, UInt32, UInt32) -> Int32
    private typealias PostEventRecordToFn = @convention(c) (UnsafePointer<UInt32>, UnsafeMutablePointer<UInt8>) -> Int32

    private let handle: UnsafeMutableRawPointer?
    private let cgHandle: UnsafeMutableRawPointer?
    private let appServicesHandle: UnsafeMutableRawPointer?
    private let mainConnFn: MainConnFn?
    private let getAlphaFn: GetAlphaFn?
    private let setAlphaFn: SetAlphaFn?
    private let setTransformFn: SetTransformFn?
    private let orderWindowFn: OrderWindowFn?
    private let setConnPropFn: SetConnPropFn?
    private let hwCaptureWindowListFn: HWCaptureWindowListFn?
    private let cgWindowListCreateImageFn: CGWindowListCreateImageFn?
    private let getProcessForPIDFn: GetProcessForPIDFn?
    private let setFrontProcessFn: SetFrontProcessWithOptionsFn?
    private let postEventRecordFn: PostEventRecordToFn?

    private let lock = NSLock()
    private var modifiedWindows: Set<UInt32> = []
    private var transformedWindows: Set<UInt32> = []
    private let recoveryURL: URL

    public var isAvailable: Bool {
        mainConnFn != nil && setAlphaFn != nil
    }

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = appSupport.appendingPathComponent("SideStage", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.recoveryURL = dir.appendingPathComponent("window-vault-recovery.json")

        let h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        self.handle = h
        if let h {
            self.mainConnFn = dlsym(h, "SLSMainConnectionID").map { unsafeBitCast($0, to: MainConnFn.self) }
            self.getAlphaFn = dlsym(h, "SLSGetWindowAlpha").map { unsafeBitCast($0, to: GetAlphaFn.self) }
            self.setAlphaFn = dlsym(h, "SLSSetWindowAlpha").map { unsafeBitCast($0, to: SetAlphaFn.self) }
            self.setTransformFn = dlsym(h, "SLSSetWindowTransform").map { unsafeBitCast($0, to: SetTransformFn.self) }
            self.orderWindowFn = dlsym(h, "SLSOrderWindow").map { unsafeBitCast($0, to: OrderWindowFn.self) }
            self.setConnPropFn = dlsym(h, "SLSSetConnectionProperty").map { unsafeBitCast($0, to: SetConnPropFn.self) }
            self.hwCaptureWindowListFn = dlsym(h, "SLSHWCaptureWindowList").map { unsafeBitCast($0, to: HWCaptureWindowListFn.self) }
            self.setFrontProcessFn = dlsym(h, "_SLPSSetFrontProcessWithOptions").map { unsafeBitCast($0, to: SetFrontProcessWithOptionsFn.self) }
            self.postEventRecordFn = dlsym(h, "SLPSPostEventRecordTo").map { unsafeBitCast($0, to: PostEventRecordToFn.self) }
        } else {
            self.mainConnFn = nil
            self.getAlphaFn = nil
            self.setAlphaFn = nil
            self.setTransformFn = nil
            self.orderWindowFn = nil
            self.setConnPropFn = nil
            self.hwCaptureWindowListFn = nil
            self.setFrontProcessFn = nil
            self.postEventRecordFn = nil
        }

        let ash = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY)
        self.appServicesHandle = ash
        if let ash, let sym = dlsym(ash, "GetProcessForPID") {
            self.getProcessForPIDFn = unsafeBitCast(sym, to: GetProcessForPIDFn.self)
        } else if let h, let sym = dlsym(h, "GetProcessForPID") {
            self.getProcessForPIDFn = unsafeBitCast(sym, to: GetProcessForPIDFn.self)
        } else {
            self.getProcessForPIDFn = nil
        }

        let cgh = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY)
        self.cgHandle = cgh
        if let cgh {
            self.cgWindowListCreateImageFn = dlsym(cgh, "CGWindowListCreateImage").map {
                unsafeBitCast($0, to: CGWindowListCreateImageFn.self)
            }
        } else {
            self.cgWindowListCreateImageFn = nil
        }
    }

    /// Captures a window's GPU backing buffer directly from WindowServer WITHOUT creating a ScreenCaptureKit `SCStream` —
    /// completely avoiding macOS's purple Window Sharing titlebar pill while fast-rejecting `Cmd+H` hidden or `alpha = 0`
    /// windows in < 0.04ms so macOS 27's ScreenCaptureKit proxy never stalls on a timed semaphore!
    public func captureWindowBackingStore(windowID: UInt32, nominalResolution: Bool) -> CGImage? {
        guard windowID != 0 else { return nil }

        // Fast 0.04ms shared-memory precheck: `[.optionIncludingWindow]` omits `Cmd+H` hidden windows and reports `alpha`.
        // Skipping hidden / veiled (`alpha <= 0.15`) windows avoids macOS 27's ~110ms `ScreenCaptureKit` proxy timeout!
        guard let infoList = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(windowID)) as? [[String: Any]],
              let entry = infoList.first else {
            return nil
        }
        let alpha = entry[kCGWindowAlpha as String] as? Double ?? 1.0
        guard alpha > 0.15 else { return nil }

        // 1. Primary path: CoreGraphics per-window backing buffer (`kCGWindowListOptionIncludingWindow = 8`).
        if let cgWindowListCreateImageFn {
            // 1 = kCGWindowImageBoundsIgnoreFraming, 16 = kCGWindowImageNominalResolution, 8 = kCGWindowImageBestResolution
            let imgOpts: UInt32 = nominalResolution ? (1 | 16) : (1 | 8)
            if let img = cgWindowListCreateImageFn(.null, 8, windowID, imgOpts)?.takeRetainedValue(),
               Self.hasVisiblePixels(img) {
                return img
            }
            return nil
        }

        // 2. Fallback path ONLY if `CGWindowListCreateImage` symbol was unavailable
        if let mainConnFn, let hwCaptureWindowListFn {
            let cid = mainConnFn()
            var wid = windowID
            let options: UInt32 = nominalResolution ? (0x8000 | 0x0200) : (0x8000 | 0x0100)
            if let cfArr = hwCaptureWindowListFn(cid, &wid, 1, options)?.takeRetainedValue() as NSArray?,
               let first = cfArr.firstObject,
               CFGetTypeID(first as CFTypeRef) == CGImage.typeID {
                let img = first as! CGImage
                if Self.hasVisiblePixels(img) {
                    return img
                }
            }
        }

        return nil
    }

    /// Sub-microsecond check verifying a captured `CGImage` isn't a 100%-transparent `(0,0,0,0)` buffer
    /// (which WindowServer returns if a window is captured mid-flight while `SLSSetWindowAlpha == 0.0`).
    public static func hasVisiblePixels(_ image: CGImage) -> Bool {
        let w = image.width
        let h = image.height
        guard w >= 16, h >= 16 else { return false }

        let alphaInfo = image.alphaInfo
        if alphaInfo == .none || alphaInfo == .noneSkipFirst || alphaInfo == .noneSkipLast {
            return true
        }
        guard image.bitsPerPixel == 32,
              let dp = image.dataProvider,
              let cfData = dp.data,
              let ptr = CFDataGetBytePtr(cfData) else {
            return true
        }

        let totalBytes = CFDataGetLength(cfData)
        let bpr = image.bytesPerRow
        guard bpr >= w * 4, totalBytes >= bpr * h else { return false }

        let isLittleEndian = (image.bitmapInfo.rawValue & CGBitmapInfo.byteOrderMask.rawValue) == CGBitmapInfo.byteOrder32Little.rawValue
        let alphaFirst = (alphaInfo == .premultipliedFirst || alphaInfo == .first)
        let alphaOffset: Int
        if isLittleEndian {
            alphaOffset = alphaFirst ? 3 : 0
        } else {
            alphaOffset = alphaFirst ? 0 : 3
        }

        let fractions: [Double] = [0.18, 0.34, 0.50, 0.66, 0.82]
        for fy in fractions {
            let y = min(h - 1, max(0, Int(Double(h) * fy)))
            let rowStart = y * bpr
            for fx in fractions {
                let x = min(w - 1, max(0, Int(Double(w) * fx)))
                let idx = rowStart + x * 4 + alphaOffset
                if idx < totalBytes && ptr[idx] > 8 {
                    return true
                }
            }
        }
        return false
    }

    /// Allows our non-activating floating divider & sidebar resize panels to show resize cursors even when another app is active.
    public func enableBackgroundCursorSetting() {
        guard let mainConnFn, let setConnPropFn else { return }
        let cid = mainConnFn()
        _ = setConnPropFn(cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }

    /// Directly focuses a specific window & process in WindowServer (`_SLPSSetFrontProcessWithOptions` + `SLPSPostEventRecordTo`),
    /// bypassing macOS 14–27's cooperative-activation block when clicking a Stage Card from our non-activating sidebar panel!
    @discardableResult
    public func focusWindowProcess(pid: Int32, windowID: UInt32) -> Bool {
        guard pid > 0, windowID != 0,
              let getProcessForPIDFn,
              let setFrontProcessFn else {
            return false
        }
        var psn: [UInt32] = [0, 0]
        guard getProcessForPIDFn(pid, &psn) == 0 else { return false }

        // 0x200 = kCPSUserGenerated (activates only this process + specific window without stealing SideStage focus first!)
        let err = setFrontProcessFn(psn, windowID, 0x200)
        if let postEventRecordFn {
            for eventByte: UInt8 in [0x01, 0x02] {
                var record = [UInt8](repeating: 0, count: 0xf8)
                record[0x04] = 0xf8
                record[0x08] = eventByte
                record[0x3a] = 0x10
                var wid = windowID
                withUnsafeBytes(of: &wid) { raw in
                    for i in 0..<4 {
                        record[0x3c + i] = raw[i]
                    }
                }
                for i in 0x20..<0x30 {
                    record[i] = 0xff
                }
                _ = postEventRecordFn(psn, &record)
            }
        }
        return err == 0
    }

    /// Parks or unparks an inactive multi-window stage window in WindowServer's compositor transform matrix (`+15000, +15000`)
    /// AND sets `alpha = 0.0` while parked so `CGWindowListCopyWindowInfo` consumers (such as AntiBurn OLED Guard) never
    /// mistake a parked inactive window (e.g. Teams Chat) for the focused window (e.g. an active Teams Call / Screen Share)!
    @discardableResult
    public func setWindowParkedTransform(_ windowID: UInt32, parked: Bool) -> Bool {
        guard windowID != 0, let mainConnFn else { return false }
        _ = setWindowAlpha(windowID, alpha: parked ? 0.0 : 1.0)
        guard let setTransformFn else { return false }
        let cid = mainConnFn()
        let matrix = parked
            ? CGAffineTransform(translationX: -15000, y: -15000)
            : CGAffineTransform.identity
        let err = setTransformFn(cid, windowID, matrix)
        if err == 0 {
            lock.lock()
            if parked {
                transformedWindows.insert(windowID)
            } else {
                transformedWindows.remove(windowID)
            }
            lock.unlock()
            return true
        }
        return false
    }

    @discardableResult
    public func orderWindowAbove(_ windowID: UInt32, relativeTo belowWID: UInt32) -> Bool {
        guard windowID != 0, belowWID != 0, windowID != belowWID,
              let mainConnFn,
              let orderWindowFn else { return false }
        let cid = mainConnFn()
        // +1 = kCGSOrderAbove: places `windowID` directly above `belowWID` in WindowServer without changing app focus
        return orderWindowFn(cid, windowID, 1, belowWID) == 0
    }

    @discardableResult
    public func orderWindowBelow(_ windowID: UInt32, relativeTo aboveWID: UInt32) -> Bool {
        guard windowID != 0, aboveWID != 0, windowID != aboveWID,
              let mainConnFn,
              let orderWindowFn else { return false }
        let cid = mainConnFn()
        // -1 = kCGSOrderBelow: places `windowID` directly beneath `aboveWID` in WindowServer without changing app focus
        return orderWindowFn(cid, windowID, -1, aboveWID) == 0
    }

    @discardableResult
    public func setWindowAlpha(_ windowID: UInt32, alpha: Float) -> Bool {
        guard windowID != 0,
              let mainConnFn,
              let setAlphaFn else { return false }
        let cid = mainConnFn()
        let clamped = min(1.0, max(0.0, alpha))
        let err = setAlphaFn(cid, windowID, clamped)
        if err == 0 {
            lock.lock()
            if clamped < 0.999 {
                modifiedWindows.insert(windowID)
            } else {
                modifiedWindows.remove(windowID)
            }
            lock.unlock()
            return true
        }
        return false
    }

    public func getWindowAlpha(_ windowID: UInt32) -> Float? {
        guard windowID != 0,
              let mainConnFn,
              let getAlphaFn else { return nil }
        let cid = mainConnFn()
        var value: Float = 1.0
        let err = getAlphaFn(cid, windowID, &value)
        return err == 0 ? value : nil
    }

    /// Synchronously restores alpha = 1.0 and identity transform on all modified windows (safe for `atexit` / signal handlers).
    public func restoreAllWindowAlphasSync() {
        guard let mainConnFn else { return }
        let cid = mainConnFn()
        lock.lock()
        let alphaIDs = Array(modifiedWindows)
        let transformIDs = Array(transformedWindows)
        modifiedWindows.removeAll()
        transformedWindows.removeAll()
        lock.unlock()

        if let setAlphaFn {
            for wid in alphaIDs {
                _ = setAlphaFn(cid, wid, 1.0)
            }
        }
        if let setTransformFn {
            for wid in transformIDs {
                _ = setTransformFn(cid, wid, .identity)
            }
        }
    }

    // MARK: - Crash Recovery Journal for Parked Windows

    public struct ParkedWindowRecord: Codable, Sendable {
        public let windowID: UInt32
        public let ownerPID: Int32
        public let restoreFrame: CodableRect
        public var wasAppHidden: Bool = false

        public init(windowID: UInt32, ownerPID: Int32, restoreFrame: CodableRect, wasAppHidden: Bool = false) {
            self.windowID = windowID
            self.ownerPID = ownerPID
            self.restoreFrame = restoreFrame
            self.wasAppHidden = wasAppHidden
        }

        enum CodingKeys: String, CodingKey {
            case windowID
            case ownerPID
            case restoreFrame
            case wasAppHidden
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            windowID = try c.decode(UInt32.self, forKey: .windowID)
            ownerPID = try c.decode(Int32.self, forKey: .ownerPID)
            restoreFrame = try c.decode(CodableRect.self, forKey: .restoreFrame)
            wasAppHidden = try c.decodeIfPresent(Bool.self, forKey: .wasAppHidden) ?? false
        }
    }

    public func saveParkedJournal(_ records: [ParkedWindowRecord]) {
        do {
            let data = try JSONEncoder().encode(records)
            try data.write(to: recoveryURL, options: .atomic)
        } catch {
            // Non-fatal
        }
    }

    public func loadAndClearParkedJournal() -> [ParkedWindowRecord] {
        guard let data = try? Data(contentsOf: recoveryURL),
              let records = try? JSONDecoder().decode([ParkedWindowRecord].self, from: data) else {
            return []
        }
        try? FileManager.default.removeItem(at: recoveryURL)
        return records
    }
}
