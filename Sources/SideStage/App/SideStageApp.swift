import AppKit
import Darwin

@main
@MainActor
public enum SideStageMain {
    public static func main() {
        let app = NSApplication.shared
        terminateExistingInstancesIfNeeded()

        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }

    nonisolated private static func pidFileURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = appSupport.appendingPathComponent("SideStage", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("sidestage.pid")
    }

    nonisolated public static func executablePath(for pid: pid_t) -> String? {
        guard pid > 1, Darwin.kill(pid, 0) == 0 else { return nil }
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let len = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        guard len > 0 else { return nil }
        let bytes = pathBuffer.prefix(Int(len)).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    nonisolated public static func isSideStageProcess(_ pid: pid_t) -> Bool {
        guard let path = executablePath(for: pid) else { return false }
        return URL(fileURLWithPath: path).lastPathComponent == "SideStage"
    }

    nonisolated public static func hasOtherRunningSideStageInstances() -> Bool {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let pidURL = pidFileURL()
        if let raw = try? String(contentsOf: pidURL, encoding: .utf8),
           let recordedPID = pid_t(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
           recordedPID != ownPID,
           isSideStageProcess(recordedPID) {
            return true
        }

        let estimatedCount = max(256, Int(proc_listallpids(nil, 0)) + 64)
        var pids = [pid_t](repeating: 0, count: estimatedCount)
        let byteSize = Int32(pids.count * MemoryLayout<pid_t>.stride)
        let actualBytes = pids.withUnsafeMutableBufferPointer { buf -> Int32 in
            guard let base = buf.baseAddress else { return 0 }
            return proc_listallpids(base, byteSize)
        }
        guard actualBytes > 0 else { return false }
        let count = min(pids.count, Int(actualBytes) / MemoryLayout<pid_t>.stride)
        for i in 0..<count {
            let pid = pids[i]
            if pid > 1, pid != ownPID, isSideStageProcess(pid) {
                return true
            }
        }
        return false
    }

    private static func terminateExistingInstancesIfNeeded() {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        var targetPIDs = Set<pid_t>()

        for running in NSWorkspace.shared.runningApplications where running.processIdentifier != ownPID {
            if running.bundleIdentifier == "com.levilansing.sidestage"
                || running.executableURL?.lastPathComponent == "SideStage" {
                targetPIDs.insert(running.processIdentifier)
            }
        }

        let pidURL = pidFileURL()
        if let raw = try? String(contentsOf: pidURL, encoding: .utf8),
           let recordedPID = pid_t(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
           recordedPID != ownPID,
           isSideStageProcess(recordedPID) {
            targetPIDs.insert(recordedPID)
        }

        // Claim pid file before signaling older instances so their SIGTERM handler knows a replacement is already live
        try? "\(ownPID)\n".write(to: pidURL, atomically: true, encoding: .utf8)

        if !targetPIDs.isEmpty {
            for pid in targetPIDs {
                _ = Darwin.kill(pid, SIGTERM)
            }

            let deadline = Date().addingTimeInterval(0.45)
            while Date() < deadline && targetPIDs.contains(where: { Darwin.kill($0, 0) == 0 }) {
                Thread.sleep(forTimeInterval: 0.04)
            }

            for pid in targetPIDs where Darwin.kill(pid, 0) == 0 {
                _ = Darwin.kill(pid, SIGKILL)
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
    }
}
