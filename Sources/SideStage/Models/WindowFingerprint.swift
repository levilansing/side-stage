import Foundation

public struct BrowserWindowMetadata: Codable, Equatable, Hashable, Sendable {
    public var activeURL: String?
    public var domainHost: String?
    public var tabURLs: [String]
    public var profileHint: String?

    public init(
        activeURL: String? = nil,
        domainHost: String? = nil,
        tabURLs: [String] = [],
        profileHint: String? = nil
    ) {
        self.activeURL = activeURL
        if let domainHost {
            self.domainHost = domainHost
        } else if let activeURL, let host = URL(string: activeURL)?.host {
            self.domainHost = host.lowercased()
        } else {
            self.domainHost = nil
        }
        self.tabURLs = tabURLs
        self.profileHint = profileHint
    }
}

public struct WindowFingerprint: Codable, Equatable, Hashable, Sendable {
    public var bundleIdentifier: String
    public var appName: String
    public var appBundlePath: String?
    public var windowTitle: String
    public var documentURL: String?
    public var browserMetadata: BrowserWindowMetadata?
    public var windowOrdinalHint: Int

    public static let knownBrowserBundleIDs: Set<String> = [
        "com.apple.Safari",
        "com.apple.SafariTechnologyPreview",
        "com.google.Chrome",
        "com.google.Chrome.canary",
        "company.thebrowser.Browser",       // Arc
        "company.thebrowser.dia",           // Dia
        "com.brave.Browser",
        "com.microsoft.edgemac",
        "com.vivaldi.Vivaldi",
        "org.chromium.Chromium",
        "org.mozilla.firefox",
        "org.mozilla.nightly",
        "com.kagi.kagimacOS",               // Orion
        "app.zen-browser.zen"
    ]

    public var isBrowserWindow: Bool {
        Self.knownBrowserBundleIDs.contains(bundleIdentifier) || browserMetadata != nil
    }

    public init(
        bundleIdentifier: String,
        appName: String,
        appBundlePath: String? = nil,
        windowTitle: String,
        documentURL: String? = nil,
        browserMetadata: BrowserWindowMetadata? = nil,
        windowOrdinalHint: Int = 0
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.appBundlePath = appBundlePath
        self.windowTitle = windowTitle
        self.documentURL = documentURL
        self.browserMetadata = browserMetadata
        self.windowOrdinalHint = windowOrdinalHint
    }

    /// Normalizes dynamic prefixes/suffixes (unread badges, audio indicators, browser app names)
    /// so windows remain recognizable across restarts and incoming messages.
    public static func normalizeTitle(_ raw: String, appName: String = "") -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return "" }

        // Strip leading unread counters like "(4) " or "[2] " or "• "
        let leadingBadgePattern = #"^(?:[\(\[\{]\d+\+?[\)\]\}]\s*|[•●🔊🔈]\s*)+"#
        if let range = text.range(of: leadingBadgePattern, options: .regularExpression) {
            text.removeSubrange(range)
        }

        // Strip common trailing browser / app suffixes
        let suffixes = [
            " - Google Chrome",
            " — Google Chrome",
            " - Brave",
            " - Microsoft Edge",
            " — Mozilla Firefox",
            " - Safari",
            " — Safari",
            " - Arc",
            appName.isEmpty ? "" : " - \(appName)",
            appName.isEmpty ? "" : " — \(appName)"
        ].filter { !$0.isEmpty }

        for suffix in suffixes where text.hasSuffix(suffix) {
            text = String(text.dropLast(suffix.count))
            break
        }

        // Strip Chrome/Edge tab count annotations like "- High MemoryUsage" or "and 5 more pages"
        let morePagesPattern = #"\s+and\s+\d+\s+more\s+pages?.*$"#
        if let range = text.range(of: morePagesPattern, options: [.regularExpression, .caseInsensitive]) {
            text.removeSubrange(range)
        }

        return text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public var normalizedTitle: String {
        Self.normalizeTitle(windowTitle, appName: appName)
    }

    /// Computes a rich similarity score between a persisted `WindowFingerprint` and a newly observed live `WindowFingerprint`.
    /// Returns `0` if bundle identifiers do not match.
    public func similarityScore(to live: WindowFingerprint) -> Double {
        guard bundleIdentifier == live.bundleIdentifier else { return 0 }

        var score: Double = 25.0 // Base match for identical app bundle ID

        // 1. Document URL match (IDEs, Preview, Finder, Pages, PDF viewers)
        if let savedDoc = documentURL, !savedDoc.isEmpty,
           let liveDoc = live.documentURL, !liveDoc.isEmpty {
            if savedDoc == liveDoc {
                score += 95.0
            } else if URL(string: savedDoc)?.lastPathComponent == URL(string: liveDoc)?.lastPathComponent {
                score += 45.0
            }
        }

        // 2. Deep Browser URL & Tab Set Matching
        if let savedBrowser = browserMetadata, let liveBrowser = live.browserMetadata {
            if let sURL = savedBrowser.activeURL, !sURL.isEmpty,
               let lURL = liveBrowser.activeURL, !lURL.isEmpty {
                if Self.canonicalURL(sURL) == Self.canonicalURL(lURL) {
                    score += 110.0
                } else if savedBrowser.domainHost != nil && savedBrowser.domainHost == liveBrowser.domainHost {
                    score += 48.0
                }
            }

            if !savedBrowser.tabURLs.isEmpty && !liveBrowser.tabURLs.isEmpty {
                let sSet = Set(savedBrowser.tabURLs.map(Self.canonicalURL))
                let lSet = Set(liveBrowser.tabURLs.map(Self.canonicalURL))
                let intersection = sSet.intersection(lSet).count
                let union = max(1, sSet.union(lSet).count)
                let jaccard = Double(intersection) / Double(union)
                score += jaccard * 85.0
            }

            if let sProfile = savedBrowser.profileHint,
               let lProfile = liveBrowser.profileHint,
               !sProfile.isEmpty, sProfile == lProfile {
                score += 20.0
            }
        }

        // 3. Window Title Token Overlap & Exact Normalized Match
        let sNorm = normalizedTitle
        let lNorm = live.normalizedTitle
        if !sNorm.isEmpty && !lNorm.isEmpty {
            if sNorm == lNorm {
                score += 70.0
            } else if sNorm.contains(lNorm) || lNorm.contains(sNorm) {
                score += 42.0
            } else {
                let sTokens = Set(sNorm.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
                let lTokens = Set(lNorm.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
                if !sTokens.isEmpty && !lTokens.isEmpty {
                    let overlap = Double(sTokens.intersection(lTokens).count) / Double(max(sTokens.count, lTokens.count))
                    score += overlap * 45.0
                }
            }
        }

        // 4. Window ordinal tie-breaker (when multiple untitled / identical windows open in deterministic order)
        if windowOrdinalHint == live.windowOrdinalHint {
            score += 8.0
        } else {
            let diff = abs(windowOrdinalHint - live.windowOrdinalHint)
            score += max(0.0, 5.0 - Double(diff) * 2.0)
        }

        return score
    }

    private static func canonicalURL(_ raw: String) -> String {
        guard var comps = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return raw.lowercased()
        }
        comps.fragment = nil
        var result = (comps.string ?? raw).lowercased()
        if result.hasSuffix("/") && result.count > 8 {
            result.removeLast()
        }
        return result
    }
}

// MARK: - Bipartite Best-Match Resolver

public enum WindowFingerprintMatcher {
    public struct Pairing<SlotID: Hashable & Sendable, WinID: Hashable & Sendable>: Equatable, Sendable {
        public let slotID: SlotID
        public let windowID: WinID
        public let score: Double
    }

    private struct Candidate {
        let slotIndex: Int
        let winIndex: Int
        let score: Double
    }

    /// Pairs saved waiting slots to live candidate windows maximizing score without duplicate assignments.
    public static func match<SlotID: Hashable & Sendable, WinID: Hashable & Sendable>(
        savedSlots: [(id: SlotID, fingerprint: WindowFingerprint)],
        liveWindows: [(id: WinID, fingerprint: WindowFingerprint)],
        minimumScore: Double = 25.0
    ) -> [Pairing<SlotID, WinID>] {
        var candidates: [Candidate] = []
        for (sIdx, slot) in savedSlots.enumerated() {
            for (wIdx, win) in liveWindows.enumerated() {
                let score = slot.fingerprint.similarityScore(to: win.fingerprint)
                if score >= minimumScore {
                    candidates.append(Candidate(slotIndex: sIdx, winIndex: wIdx, score: score))
                }
            }
        }

        // Greedy descending score assignment (exact for strongly differentiated scores and fast O(N*M log(NM)))
        candidates.sort { lhs, rhs in
            if abs(lhs.score - rhs.score) > 0.001 {
                return lhs.score > rhs.score
            }
            return lhs.slotIndex < rhs.slotIndex
        }

        var usedSlots = Set<Int>()
        var usedWins = Set<Int>()
        var pairings: [Pairing<SlotID, WinID>] = []

        for c in candidates {
            guard !usedSlots.contains(c.slotIndex), !usedWins.contains(c.winIndex) else { continue }
            usedSlots.insert(c.slotIndex)
            usedWins.insert(c.winIndex)
            pairings.append(
                Pairing(
                    slotID: savedSlots[c.slotIndex].id,
                    windowID: liveWindows[c.winIndex].id,
                    score: c.score
                )
            )
        }

        return pairings
    }
}
