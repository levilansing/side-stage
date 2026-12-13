import Foundation
import Observation

public enum RailLayoutMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case dockedBesideStage
    case floatingOverlay

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .dockedBesideStage: return "Docked Beside Stage (Preserves Scrollbars)"
        case .floatingOverlay: return "Floating Glass Overlay (Full Edge-to-Edge Windows)"
        }
    }
}

public enum ThumbnailUpdateMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case realTimeLive
    case fastInterval
    case balancedInterval
    case ecoInterval

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .realTimeLive: return "Real-Time Live (Event-Driven)"
        case .fastInterval: return "Fast (Every 0.5s)"
        case .balancedInterval: return "Balanced (Every 1.5s)"
        case .ecoInterval: return "Eco (Every 4.0s)"
        }
    }

    public var pollingIntervalSeconds: TimeInterval {
        switch self {
        case .realTimeLive: return 0.8
        case .fastInterval: return 0.5
        case .balancedInterval: return 1.5
        case .ecoInterval: return 4.0
        }
    }
}

public enum AnimationProfile: String, Codable, CaseIterable, Identifiable, Sendable {
    case stageManagerSpring
    case fluidGlass
    case snappy
    case none

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .stageManagerSpring: return "Ease-Out + Fade (Default)"
        case .fluidGlass: return "Smooth Ease-Out + Fade"
        case .snappy: return "Ultra-Fast Ease-Out + Fade"
        case .none: return "None (Instant Switch — No Window Animation)"
        }
    }

    public var responseSeconds: Double {
        switch self {
        case .stageManagerSpring: return 0.22
        case .fluidGlass: return 0.28
        case .snappy: return 0.15
        case .none: return 0.0
        }
    }

    public var dampingFraction: Double {
        switch self {
        case .stageManagerSpring: return 0.86
        case .fluidGlass: return 0.89
        case .snappy: return 0.91
        case .none: return 1.0
        }
    }
}

public enum NewBrowserWindowBehavior: String, Codable, CaseIterable, Identifiable, Sendable {
    case openNormally
    case createNewStageWhenBrowserActive
    case splitIntoActiveBrowserStage

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .openNormally:
            return "Open Normally (Free-Floating)"
        case .createNewStageWhenBrowserActive:
            return "Add as New Stage (When Browser Stage Active)"
        case .splitIntoActiveBrowserStage:
            return "Split into Current Stage (When Browser Stage Active)"
        }
    }
}

public enum StartupRestoreBehavior: String, Codable, CaseIterable, Identifiable, Sendable {
    case promptIfPinnedMissing
    case autoRelaunchPinned
    case manualOnly

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .promptIfPinnedMissing:
            return "Offer One-Click Restore Banner"
        case .autoRelaunchPinned:
            return "Automatically Relaunch Pinned Apps"
        case .manualOnly:
            return "Restore Automatically Only as Apps Open"
        }
    }
}

public enum DisabledMonitorWindowBehavior: String, Codable, CaseIterable, Identifiable, Sendable {
    case fillScreen
    case alignByStageSide
    case leaveAsIs

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .fillScreen:
            return "Fill Screen (Restore Previous Size or Maximize)"
        case .alignByStageSide:
            return "Align by Stage Side (Left/Right, Up to 90% Width)"
        case .leaveAsIs:
            return "Only Unpark Windows (Keep Current Sizes)"
        }
    }

    public var summary: String {
        switch self {
        case .fillScreen:
            return "Unhides all staged windows and fills the display (or restores their pre-stage size if it fills most of the screen), unmanaged by SideStage."
        case .alignByStageSide:
            return "Unhides all staged windows, aligns former Left Stage windows to the left edge and former Right Stage windows to the right edge at up to 90% width."
        case .leaveAsIs:
            return "Unhides all staged windows and rescues any off-screen windows without resizing them."
        }
    }
}

public struct MonitorDisplayProfile: Codable, Equatable, Identifiable, Sendable {
    public var displayID: String
    public var displayName: String
    public var isBuiltIn: Bool
    public var isEnabled: Bool
    public var rightStageEnabled: Bool
    public var leftStageEnabled: Bool
    public var coupleDualStageWidths: Bool
    public var rightStageWidthFraction: Double
    public var leftStageWidthFraction: Double
    public var rightRailCollapsed: Bool
    public var leftRailCollapsed: Bool
    public var rightThumbnailWidth: Double
    public var leftThumbnailWidth: Double

    public var id: String { displayID }

    public init(
        displayID: String,
        displayName: String,
        isBuiltIn: Bool,
        isEnabled: Bool = true,
        rightStageEnabled: Bool = true,
        leftStageEnabled: Bool = false,
        coupleDualStageWidths: Bool = false,
        rightStageWidthFraction: Double = 0.50,
        leftStageWidthFraction: Double = 0.50,
        rightRailCollapsed: Bool = false,
        leftRailCollapsed: Bool = false,
        rightThumbnailWidth: Double = 148.0,
        leftThumbnailWidth: Double = 148.0
    ) {
        self.displayID = displayID
        self.displayName = displayName
        self.isBuiltIn = isBuiltIn
        self.isEnabled = isEnabled
        self.rightStageEnabled = rightStageEnabled
        self.leftStageEnabled = leftStageEnabled
        self.coupleDualStageWidths = coupleDualStageWidths
        self.rightStageWidthFraction = rightStageWidthFraction
        self.leftStageWidthFraction = leftStageWidthFraction
        self.rightRailCollapsed = rightRailCollapsed
        self.leftRailCollapsed = leftRailCollapsed
        self.rightThumbnailWidth = rightThumbnailWidth
        self.leftThumbnailWidth = leftThumbnailWidth
    }
}

public struct PersistedSettingsPayload: Codable, Equatable, Sendable {
    public var settingsSchemaVersion: Int = 3
    public var rightStageEnabled: Bool = true
    public var leftStageEnabled: Bool = false
    public var coupleDualStageWidths: Bool = false
    public var rightStageWidthFraction: Double = 0.50
    public var leftStageWidthFraction: Double = 0.50
    public var rightRailCollapsed: Bool = false
    public var leftRailCollapsed: Bool = false
    public var edgePushPopUpEnabled: Bool = true
    public var rightThumbnailWidth: Double = 148.0
    public var leftThumbnailWidth: Double = 148.0
    /// Legacy v1 single width (used for automatic migration if present)
    public var thumbnailWidth: Double? = nil
    public var hideThumbnailHeaders: Bool = false
    public var railLayoutMode: RailLayoutMode = .dockedBesideStage
    public var windowGap: Double = 0.0
    public var stageOuterMargin: Double = 0.0
    public var thumbnailUpdateMode: ThumbnailUpdateMode = .realTimeLive
    public var animationProfile: AnimationProfile = .stageManagerSpring
    public var browserSmoothCrossfade: Bool = true
    public var shrinkWindowDuringStageHover: Bool = false
    public var newBrowserWindowBehavior: NewBrowserWindowBehavior = .openNormally
    public var launchAtLogin: Bool = true
    public var startupRestoreBehavior: StartupRestoreBehavior = .promptIfPinnedMissing
    public var hasCompletedOnboarding: Bool = false
    public var onboardingStep: Int = 0
    public var resumeGuidedTourOnNextLaunch: Bool = false
    public var showDockIconAlways: Bool = false
    public var disabledMonitorWindowBehavior: DisabledMonitorWindowBehavior = .fillScreen
    public var monitorProfiles: [MonitorDisplayProfile] = []

    public init() {}

    enum CodingKeys: String, CodingKey {
        case settingsSchemaVersion
        case rightStageEnabled
        case leftStageEnabled
        case coupleDualStageWidths
        case rightStageWidthFraction
        case leftStageWidthFraction
        case rightRailCollapsed
        case leftRailCollapsed
        case edgePushPopUpEnabled
        case rightThumbnailWidth
        case leftThumbnailWidth
        case thumbnailWidth
        case hideThumbnailHeaders
        case railLayoutMode
        case windowGap
        case stageOuterMargin
        case thumbnailUpdateMode
        case animationProfile
        case browserSmoothCrossfade
        case shrinkWindowDuringStageHover
        case newBrowserWindowBehavior
        case launchAtLogin
        case startupRestoreBehavior
        case hasCompletedOnboarding
        case onboardingStep
        case resumeGuidedTourOnNextLaunch
        case showDockIconAlways
        case disabledMonitorWindowBehavior
        case monitorProfiles
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let version = try c.decodeIfPresent(Int.self, forKey: .settingsSchemaVersion) ?? 1
        settingsSchemaVersion = 3
        rightStageEnabled = try c.decodeIfPresent(Bool.self, forKey: .rightStageEnabled) ?? true
        leftStageEnabled = try c.decodeIfPresent(Bool.self, forKey: .leftStageEnabled) ?? false
        let decodedCouple = try c.decodeIfPresent(Bool.self, forKey: .coupleDualStageWidths) ?? false
        // Migrate v1/v2 single-side workspaces to uncoupled independent widths so enabling a second stage allows overlap up to 100%!
        if version < 3 && !(leftStageEnabled && rightStageEnabled) {
            coupleDualStageWidths = false
        } else {
            coupleDualStageWidths = decodedCouple
        }
        rightStageWidthFraction = try c.decodeIfPresent(Double.self, forKey: .rightStageWidthFraction) ?? 0.50
        let rawLeft = try c.decodeIfPresent(Double.self, forKey: .leftStageWidthFraction) ?? 0.50
        if version < 2 && leftStageEnabled && rightStageEnabled && coupleDualStageWidths {
            leftStageWidthFraction = max(0.18, min(0.82, 1.0 - rightStageWidthFraction))
        } else {
            leftStageWidthFraction = rawLeft
        }
        rightRailCollapsed = try c.decodeIfPresent(Bool.self, forKey: .rightRailCollapsed) ?? false
        leftRailCollapsed = try c.decodeIfPresent(Bool.self, forKey: .leftRailCollapsed) ?? false
        edgePushPopUpEnabled = try c.decodeIfPresent(Bool.self, forKey: .edgePushPopUpEnabled) ?? true

        let legacyThumb = try c.decodeIfPresent(Double.self, forKey: .thumbnailWidth)
        rightThumbnailWidth = try c.decodeIfPresent(Double.self, forKey: .rightThumbnailWidth) ?? legacyThumb ?? 148.0
        leftThumbnailWidth = try c.decodeIfPresent(Double.self, forKey: .leftThumbnailWidth) ?? legacyThumb ?? 148.0
        thumbnailWidth = nil
        hideThumbnailHeaders = try c.decodeIfPresent(Bool.self, forKey: .hideThumbnailHeaders) ?? false

        railLayoutMode = try c.decodeIfPresent(RailLayoutMode.self, forKey: .railLayoutMode) ?? .dockedBesideStage
        if version < 2 {
            // Migrate v1 defaults (8pt) to edge-to-edge 0pt!
            windowGap = 0.0
            stageOuterMargin = 0.0
        } else {
            windowGap = try c.decodeIfPresent(Double.self, forKey: .windowGap) ?? 0.0
            stageOuterMargin = try c.decodeIfPresent(Double.self, forKey: .stageOuterMargin) ?? 0.0
        }
        thumbnailUpdateMode = try c.decodeIfPresent(ThumbnailUpdateMode.self, forKey: .thumbnailUpdateMode) ?? .realTimeLive
        animationProfile = try c.decodeIfPresent(AnimationProfile.self, forKey: .animationProfile) ?? .stageManagerSpring
        browserSmoothCrossfade = try c.decodeIfPresent(Bool.self, forKey: .browserSmoothCrossfade) ?? true
        shrinkWindowDuringStageHover = try c.decodeIfPresent(Bool.self, forKey: .shrinkWindowDuringStageHover) ?? false
        newBrowserWindowBehavior = try c.decodeIfPresent(NewBrowserWindowBehavior.self, forKey: .newBrowserWindowBehavior) ?? .openNormally
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? true
        startupRestoreBehavior = try c.decodeIfPresent(StartupRestoreBehavior.self, forKey: .startupRestoreBehavior) ?? .promptIfPinnedMissing
        hasCompletedOnboarding = try c.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding) ?? false
        onboardingStep = try c.decodeIfPresent(Int.self, forKey: .onboardingStep) ?? 0
        resumeGuidedTourOnNextLaunch = try c.decodeIfPresent(Bool.self, forKey: .resumeGuidedTourOnNextLaunch) ?? false
        showDockIconAlways = try c.decodeIfPresent(Bool.self, forKey: .showDockIconAlways) ?? false
        disabledMonitorWindowBehavior = try c.decodeIfPresent(DisabledMonitorWindowBehavior.self, forKey: .disabledMonitorWindowBehavior) ?? .fillScreen
        var loadedProfiles = try c.decodeIfPresent([MonitorDisplayProfile].self, forKey: .monitorProfiles) ?? []
        if version < 3 {
            for idx in loadedProfiles.indices where !(loadedProfiles[idx].leftStageEnabled && loadedProfiles[idx].rightStageEnabled) {
                loadedProfiles[idx].coupleDualStageWidths = false
            }
        }
        monitorProfiles = loadedProfiles
    }
}

@MainActor
@Observable
public final class AppSettings {
    nonisolated public static let minStageWidthFraction: Double = 0.18
    nonisolated public static let maxStageWidthFraction: Double = 1.00
    nonisolated public static let maxCoupledSplitStageWidthFraction: Double = 1.0 - minStageWidthFraction
    nonisolated public static let minThumbnailWidth: Double = 88.0
    nonisolated public static let maxThumbnailWidth: Double = 260.0

    public var onChanged: (() -> Void)?
    private var isLoading = false

    public var rightStageEnabled: Bool = true {
        didSet {
            if !isLoading && rightStageEnabled && leftStageEnabled && coupleDualStageWidths {
                rightStageWidthFraction = Self.clampCoupledSplitFraction(rightStageWidthFraction)
                leftStageWidthFraction = Self.clampCoupledSplitFraction(1.0 - rightStageWidthFraction)
            }
            notifyChanged()
        }
    }

    public var leftStageEnabled: Bool = false {
        didSet {
            if !isLoading && leftStageEnabled && rightStageEnabled && coupleDualStageWidths {
                rightStageWidthFraction = Self.clampCoupledSplitFraction(rightStageWidthFraction)
                leftStageWidthFraction = Self.clampCoupledSplitFraction(1.0 - rightStageWidthFraction)
            }
            notifyChanged()
        }
    }

    public var coupleDualStageWidths: Bool = false {
        didSet {
            if !isLoading && coupleDualStageWidths && leftStageEnabled && rightStageEnabled {
                rightStageWidthFraction = Self.clampCoupledSplitFraction(rightStageWidthFraction)
                leftStageWidthFraction = Self.clampCoupledSplitFraction(1.0 - rightStageWidthFraction)
            }
            notifyChanged()
        }
    }

    public var rightStageWidthFraction: Double = 0.50 { didSet { notifyChanged() } }
    public var leftStageWidthFraction: Double = 0.50 { didSet { notifyChanged() } }
    public var rightRailCollapsed: Bool = false { didSet { notifyChanged() } }
    public var leftRailCollapsed: Bool = false { didSet { notifyChanged() } }
    public var edgePushPopUpEnabled: Bool = true { didSet { notifyChanged() } }
    public var rightThumbnailWidth: Double = 148.0 { didSet { notifyChanged() } }
    public var leftThumbnailWidth: Double = 148.0 { didSet { notifyChanged() } }
    public var hideThumbnailHeaders: Bool = false { didSet { notifyChanged() } }
    public var railLayoutMode: RailLayoutMode = .dockedBesideStage { didSet { notifyChanged() } }
    public var windowGap: Double = 0.0 { didSet { notifyChanged() } }
    public var stageOuterMargin: Double = 0.0 { didSet { notifyChanged() } }
    public var thumbnailUpdateMode: ThumbnailUpdateMode = .realTimeLive { didSet { notifyChanged() } }
    public var animationProfile: AnimationProfile = .stageManagerSpring { didSet { notifyChanged() } }
    public var browserSmoothCrossfade: Bool = true { didSet { notifyChanged() } }
    public var shrinkWindowDuringStageHover: Bool = false { didSet { notifyChanged() } }
    public var newBrowserWindowBehavior: NewBrowserWindowBehavior = .openNormally { didSet { notifyChanged() } }
    public var launchAtLogin: Bool = true { didSet { notifyChanged() } }
    public var startupRestoreBehavior: StartupRestoreBehavior = .promptIfPinnedMissing { didSet { notifyChanged() } }
    public var hasCompletedOnboarding: Bool = false { didSet { notifyChanged() } }
    public var onboardingStep: Int = 0 { didSet { notifyChanged() } }
    public var resumeGuidedTourOnNextLaunch: Bool = false { didSet { notifyChanged() } }
    public var showDockIconAlways: Bool = false { didSet { notifyChanged() } }
    public var disabledMonitorWindowBehavior: DisabledMonitorWindowBehavior = .fillScreen { didSet { notifyChanged() } }
    public var monitorProfiles: [MonitorDisplayProfile] = [] { didSet { notifyChanged() } }
    public var railHighlightPulseCount: Int = 0

    public init(payload: PersistedSettingsPayload = PersistedSettingsPayload()) {
        apply(payload: payload)
    }

    nonisolated public static func clampFraction(_ raw: Double) -> Double {
        min(maxStageWidthFraction, max(minStageWidthFraction, raw))
    }

    nonisolated public static func clampCoupledSplitFraction(_ raw: Double) -> Double {
        min(maxCoupledSplitStageWidthFraction, max(minStageWidthFraction, raw))
    }

    public var isFullSplitScreenActive: Bool {
        leftStageEnabled && rightStageEnabled && coupleDualStageWidths
    }

    public func isSideEnabled(_ side: StageSide) -> Bool {
        switch side {
        case .left: return leftStageEnabled
        case .right: return rightStageEnabled
        }
    }

    public func setSideEnabled(_ side: StageSide, _ enabled: Bool) {
        switch side {
        case .left: leftStageEnabled = enabled
        case .right: rightStageEnabled = enabled
        }
    }

    public func stageWidthFraction(for side: StageSide) -> Double {
        switch side {
        case .left: return leftStageWidthFraction
        case .right: return rightStageWidthFraction
        }
    }

    public func setStageWidthFraction(_ raw: Double, for side: StageSide) {
        let prevLoading = isLoading
        isLoading = true
        if leftStageEnabled && rightStageEnabled && coupleDualStageWidths {
            let clamped = Self.clampCoupledSplitFraction(raw)
            switch side {
            case .left:
                leftStageWidthFraction = clamped
                rightStageWidthFraction = Self.clampCoupledSplitFraction(1.0 - clamped)
            case .right:
                rightStageWidthFraction = clamped
                leftStageWidthFraction = Self.clampCoupledSplitFraction(1.0 - clamped)
            }
        } else {
            let clamped = Self.clampFraction(raw)
            switch side {
            case .left:
                leftStageWidthFraction = clamped
            case .right:
                rightStageWidthFraction = clamped
            }
        }
        isLoading = prevLoading
        notifyChanged()
    }

    public func isRailCollapsed(for side: StageSide) -> Bool {
        switch side {
        case .left: return leftRailCollapsed
        case .right: return rightRailCollapsed
        }
    }

    public func setRailCollapsed(_ collapsed: Bool, for side: StageSide) {
        switch side {
        case .left: leftRailCollapsed = collapsed
        case .right: rightRailCollapsed = collapsed
        }
    }

    public func thumbnailWidth(for side: StageSide) -> Double {
        switch side {
        case .left: return leftThumbnailWidth
        case .right: return rightThumbnailWidth
        }
    }

    public var maxConfiguredThumbnailWidth: Double {
        max(leftThumbnailWidth, rightThumbnailWidth)
    }

    public func setClampedThumbnailWidth(_ raw: Double, for side: StageSide) {
        let clamped = min(Self.maxThumbnailWidth, max(Self.minThumbnailWidth, raw))
        switch side {
        case .left: leftThumbnailWidth = clamped
        case .right: rightThumbnailWidth = clamped
        }
    }

    // MARK: - Per-Monitor Display Profiles

    public func monitorProfile(for displayID: String) -> MonitorDisplayProfile? {
        monitorProfiles.first { $0.displayID == displayID }
    }

    public func isMonitorEnabled(_ displayID: String) -> Bool {
        monitorProfile(for: displayID)?.isEnabled ?? true
    }

    @discardableResult
    public func ensureMonitorProfile(
        displayID: String,
        displayName: String,
        isBuiltIn: Bool,
        defaultEnabled: Bool = true
    ) -> MonitorDisplayProfile {
        if let idx = monitorProfiles.firstIndex(where: { $0.displayID == displayID }) {
            if monitorProfiles[idx].displayName != displayName && !displayName.isEmpty {
                monitorProfiles[idx].displayName = displayName
            }
            return monitorProfiles[idx]
        }
        let created = MonitorDisplayProfile(
            displayID: displayID,
            displayName: displayName,
            isBuiltIn: isBuiltIn,
            isEnabled: defaultEnabled,
            rightStageEnabled: rightStageEnabled,
            leftStageEnabled: leftStageEnabled,
            coupleDualStageWidths: coupleDualStageWidths,
            rightStageWidthFraction: rightStageWidthFraction,
            leftStageWidthFraction: leftStageWidthFraction,
            rightRailCollapsed: rightRailCollapsed,
            leftRailCollapsed: leftRailCollapsed,
            rightThumbnailWidth: rightThumbnailWidth,
            leftThumbnailWidth: leftThumbnailWidth
        )
        monitorProfiles.append(created)
        return created
    }

    public func setMonitorEnabled(
        _ enabled: Bool,
        displayID: String,
        displayName: String,
        isBuiltIn: Bool
    ) {
        if let idx = monitorProfiles.firstIndex(where: { $0.displayID == displayID }) {
            monitorProfiles[idx].isEnabled = enabled
            if !displayName.isEmpty {
                monitorProfiles[idx].displayName = displayName
            }
        } else {
            _ = ensureMonitorProfile(
                displayID: displayID,
                displayName: displayName,
                isBuiltIn: isBuiltIn,
                defaultEnabled: enabled
            )
        }
    }

    public func saveCurrentLayoutIntoMonitorProfile(
        displayID: String,
        displayName: String,
        isBuiltIn: Bool
    ) {
        let prevLoading = isLoading
        isLoading = true
        defer { isLoading = prevLoading }
        if let idx = monitorProfiles.firstIndex(where: { $0.displayID == displayID }) {
            monitorProfiles[idx].displayName = displayName.isEmpty ? monitorProfiles[idx].displayName : displayName
            monitorProfiles[idx].rightStageEnabled = rightStageEnabled
            monitorProfiles[idx].leftStageEnabled = leftStageEnabled
            monitorProfiles[idx].coupleDualStageWidths = coupleDualStageWidths
            monitorProfiles[idx].rightStageWidthFraction = rightStageWidthFraction
            monitorProfiles[idx].leftStageWidthFraction = leftStageWidthFraction
            monitorProfiles[idx].rightRailCollapsed = rightRailCollapsed
            monitorProfiles[idx].leftRailCollapsed = leftRailCollapsed
            monitorProfiles[idx].rightThumbnailWidth = rightThumbnailWidth
            monitorProfiles[idx].leftThumbnailWidth = leftThumbnailWidth
        } else {
            monitorProfiles.append(
                MonitorDisplayProfile(
                    displayID: displayID,
                    displayName: displayName,
                    isBuiltIn: isBuiltIn,
                    isEnabled: true,
                    rightStageEnabled: rightStageEnabled,
                    leftStageEnabled: leftStageEnabled,
                    coupleDualStageWidths: coupleDualStageWidths,
                    rightStageWidthFraction: rightStageWidthFraction,
                    leftStageWidthFraction: leftStageWidthFraction,
                    rightRailCollapsed: rightRailCollapsed,
                    leftRailCollapsed: leftRailCollapsed,
                    rightThumbnailWidth: rightThumbnailWidth,
                    leftThumbnailWidth: leftThumbnailWidth
                )
            )
        }
    }

    public func applyMonitorLayoutProfile(for displayID: String) {
        guard let profile = monitorProfile(for: displayID) else { return }
        let prevLoading = isLoading
        isLoading = true
        rightStageEnabled = profile.rightStageEnabled
        leftStageEnabled = profile.leftStageEnabled
        coupleDualStageWidths = profile.coupleDualStageWidths
        if profile.leftStageEnabled && profile.rightStageEnabled && profile.coupleDualStageWidths {
            rightStageWidthFraction = Self.clampCoupledSplitFraction(profile.rightStageWidthFraction)
            leftStageWidthFraction = Self.clampCoupledSplitFraction(1.0 - rightStageWidthFraction)
        } else {
            rightStageWidthFraction = Self.clampFraction(profile.rightStageWidthFraction)
            leftStageWidthFraction = Self.clampFraction(profile.leftStageWidthFraction)
        }
        rightRailCollapsed = profile.rightRailCollapsed
        leftRailCollapsed = profile.leftRailCollapsed
        rightThumbnailWidth = min(Self.maxThumbnailWidth, max(Self.minThumbnailWidth, profile.rightThumbnailWidth))
        leftThumbnailWidth = min(Self.maxThumbnailWidth, max(Self.minThumbnailWidth, profile.leftThumbnailWidth))
        isLoading = prevLoading
        notifyChanged()
    }

    public func apply(payload p: PersistedSettingsPayload) {
        isLoading = true
        defer { isLoading = false }
        rightStageEnabled = p.rightStageEnabled
        leftStageEnabled = p.leftStageEnabled
        coupleDualStageWidths = p.coupleDualStageWidths
        if p.leftStageEnabled && p.rightStageEnabled && p.coupleDualStageWidths {
            rightStageWidthFraction = Self.clampCoupledSplitFraction(p.rightStageWidthFraction)
            leftStageWidthFraction = Self.clampCoupledSplitFraction(1.0 - rightStageWidthFraction)
        } else {
            rightStageWidthFraction = Self.clampFraction(p.rightStageWidthFraction)
            leftStageWidthFraction = Self.clampFraction(p.leftStageWidthFraction)
        }
        rightRailCollapsed = p.rightRailCollapsed
        leftRailCollapsed = p.leftRailCollapsed
        edgePushPopUpEnabled = p.edgePushPopUpEnabled
        rightThumbnailWidth = min(Self.maxThumbnailWidth, max(Self.minThumbnailWidth, p.rightThumbnailWidth))
        leftThumbnailWidth = min(Self.maxThumbnailWidth, max(Self.minThumbnailWidth, p.leftThumbnailWidth))
        hideThumbnailHeaders = p.hideThumbnailHeaders
        railLayoutMode = p.railLayoutMode
        windowGap = min(24.0, max(0.0, p.windowGap))
        stageOuterMargin = min(24.0, max(0.0, p.stageOuterMargin))
        thumbnailUpdateMode = p.thumbnailUpdateMode
        animationProfile = p.animationProfile
        browserSmoothCrossfade = p.browserSmoothCrossfade
        shrinkWindowDuringStageHover = p.shrinkWindowDuringStageHover
        newBrowserWindowBehavior = p.newBrowserWindowBehavior
        launchAtLogin = p.launchAtLogin
        startupRestoreBehavior = p.startupRestoreBehavior
        hasCompletedOnboarding = p.hasCompletedOnboarding
        onboardingStep = p.onboardingStep
        resumeGuidedTourOnNextLaunch = p.resumeGuidedTourOnNextLaunch
        showDockIconAlways = p.showDockIconAlways
        disabledMonitorWindowBehavior = p.disabledMonitorWindowBehavior
        monitorProfiles = p.monitorProfiles
    }

    public var payload: PersistedSettingsPayload {
        var p = PersistedSettingsPayload()
        p.settingsSchemaVersion = 3
        p.rightStageEnabled = rightStageEnabled
        p.leftStageEnabled = leftStageEnabled
        p.coupleDualStageWidths = coupleDualStageWidths
        p.rightStageWidthFraction = rightStageWidthFraction
        p.leftStageWidthFraction = leftStageWidthFraction
        p.rightRailCollapsed = rightRailCollapsed
        p.leftRailCollapsed = leftRailCollapsed
        p.edgePushPopUpEnabled = edgePushPopUpEnabled
        p.rightThumbnailWidth = rightThumbnailWidth
        p.leftThumbnailWidth = leftThumbnailWidth
        p.hideThumbnailHeaders = hideThumbnailHeaders
        p.railLayoutMode = railLayoutMode
        p.windowGap = windowGap
        p.stageOuterMargin = stageOuterMargin
        p.thumbnailUpdateMode = thumbnailUpdateMode
        p.animationProfile = animationProfile
        p.browserSmoothCrossfade = browserSmoothCrossfade
        p.shrinkWindowDuringStageHover = shrinkWindowDuringStageHover
        p.newBrowserWindowBehavior = newBrowserWindowBehavior
        p.launchAtLogin = launchAtLogin
        p.startupRestoreBehavior = startupRestoreBehavior
        p.hasCompletedOnboarding = hasCompletedOnboarding
        p.onboardingStep = onboardingStep
        p.resumeGuidedTourOnNextLaunch = resumeGuidedTourOnNextLaunch
        p.showDockIconAlways = showDockIconAlways
        p.disabledMonitorWindowBehavior = disabledMonitorWindowBehavior
        p.monitorProfiles = monitorProfiles
        return p
    }

    private func notifyChanged() {
        guard !isLoading else { return }
        onChanged?()
    }
}
