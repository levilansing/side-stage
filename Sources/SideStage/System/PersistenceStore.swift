import Foundation
import ServiceManagement

public struct PersistedWorkspaceState: Codable, Sendable {
    public var stages: [Stage]
    public var activeLeftStageID: UUID?
    public var activeRightStageID: UUID?
    public var pinnedLeftWindow: CrossStagePinnedWindow?
    public var pinnedRightWindow: CrossStagePinnedWindow?
    public var settings: PersistedSettingsPayload

    public init(
        stages: [Stage] = [],
        activeLeftStageID: UUID? = nil,
        activeRightStageID: UUID? = nil,
        pinnedLeftWindow: CrossStagePinnedWindow? = nil,
        pinnedRightWindow: CrossStagePinnedWindow? = nil,
        settings: PersistedSettingsPayload = PersistedSettingsPayload()
    ) {
        self.stages = stages
        self.activeLeftStageID = activeLeftStageID
        self.activeRightStageID = activeRightStageID
        self.pinnedLeftWindow = pinnedLeftWindow
        self.pinnedRightWindow = pinnedRightWindow
        self.settings = settings
    }

    enum CodingKeys: String, CodingKey {
        case stages
        case activeLeftStageID
        case activeRightStageID
        case pinnedLeftWindow
        case pinnedRightWindow
        case settings
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        stages = try c.decodeIfPresent([Stage].self, forKey: .stages) ?? []
        activeLeftStageID = try c.decodeIfPresent(UUID.self, forKey: .activeLeftStageID)
        activeRightStageID = try c.decodeIfPresent(UUID.self, forKey: .activeRightStageID)
        pinnedLeftWindow = try c.decodeIfPresent(CrossStagePinnedWindow.self, forKey: .pinnedLeftWindow)
        pinnedRightWindow = try c.decodeIfPresent(CrossStagePinnedWindow.self, forKey: .pinnedRightWindow)
        settings = try c.decodeIfPresent(PersistedSettingsPayload.self, forKey: .settings) ?? PersistedSettingsPayload()
    }
}

@MainActor
public final class PersistenceStore {
    public static let shared = PersistenceStore()

    public let supportDirectoryURL: URL
    public let stateFileURL: URL
    private var debounceSaveTask: Task<Void, Never>?

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = appSupport.appendingPathComponent("SideStage", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.supportDirectoryURL = dir
        self.stateFileURL = dir.appendingPathComponent("workspace-state.json")
    }

    public func loadState() -> PersistedWorkspaceState? {
        guard let data = try? Data(contentsOf: stateFileURL) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var decoded = try? decoder.decode(PersistedWorkspaceState.self, from: data) else {
            return nil
        }
        // Clear stale runtime window IDs / PIDs on fresh process boot so re-matching binds live windows cleanly
        for i in decoded.stages.indices {
            for j in decoded.stages[i].slots.indices {
                decoded.stages[i].slots[j].runtimeWindowID = nil
                decoded.stages[i].slots[j].ownerPID = nil
                decoded.stages[i].slots[j].inNativeFullScreen = false
            }
            decoded.stages[i].sanitizeLayoutTree()
        }
        if decoded.pinnedLeftWindow != nil {
            decoded.pinnedLeftWindow?.slot.runtimeWindowID = nil
            decoded.pinnedLeftWindow?.slot.ownerPID = nil
            decoded.pinnedLeftWindow?.slot.inNativeFullScreen = false
        }
        if decoded.pinnedRightWindow != nil {
            decoded.pinnedRightWindow?.slot.runtimeWindowID = nil
            decoded.pinnedRightWindow?.slot.ownerPID = nil
            decoded.pinnedRightWindow?.slot.inNativeFullScreen = false
        }
        return decoded
    }

    public func scheduleSave(_ state: PersistedWorkspaceState) {
        debounceSaveTask?.cancel()
        debounceSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            self.saveImmediately(state)
        }
    }

    public func saveImmediately(_ state: PersistedWorkspaceState) {
        debounceSaveTask?.cancel()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(state) else { return }
        try? data.write(to: stateFileURL, options: .atomic)
    }

    // MARK: - Launch at Login Management

    private var launchAgentURL: URL {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        return home.appendingPathComponent("Library/LaunchAgents/com.levilansing.sidestage.plist")
    }

    public func syncLaunchAtLogin(enabled: Bool) {
        // 1. Native SMAppService registration when running from a proper .app bundle
        if Bundle.main.bundleURL.pathExtension == "app" {
            let service = SMAppService.mainApp
            do {
                if enabled {
                    if service.status != .enabled {
                        try service.register()
                    }
                    // Remove fallback plist if SMAppService succeeded
                    try? FileManager.default.removeItem(at: launchAgentURL)
                    return
                } else {
                    if service.status == .enabled {
                        try service.unregister()
                    }
                }
            } catch {
                // Fall through to LaunchAgent plist fallback (e.g. when running outside /Applications)
            }
        }

        // 2. LaunchAgent fallback so Launch at Login works even when run from build/SideStage.app
        if enabled {
            guard let execPath = Bundle.main.executablePath else { return }
            let agentsDir = launchAgentURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: agentsDir, withIntermediateDirectories: true)
            let plistDict: [String: Any] = [
                "Label": "com.levilansing.sidestage",
                "ProgramArguments": [execPath],
                "RunAtLoad": true,
                "KeepAlive": false,
                "ProcessType": "Interactive"
            ]
            if let plistData = try? PropertyListSerialization.data(fromPropertyList: plistDict, format: .xml, options: 0) {
                try? plistData.write(to: launchAgentURL, options: .atomic)
            }
        } else {
            try? FileManager.default.removeItem(at: launchAgentURL)
        }
    }
}
