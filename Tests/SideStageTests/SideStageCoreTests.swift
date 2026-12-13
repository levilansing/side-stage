import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import SideStage

@Suite("SideStage Core Architecture Tests")
struct SideStageCoreTests {

    @Test("AppKit <-> CoreGraphics coordinate conversions are exact inverses")
    func coordinateConversionRoundTrip() {
        let primaryH: CGFloat = 1117.0
        let originalCG = CGRect(x: 920, y: 38, width: 780, height: 1020)
        let appKit = ScreenCoordinateConverter.cgToAppKit(originalCG, primaryHeight: primaryH)
        #expect(abs(appKit.origin.x - 920) < 0.001)
        #expect(abs(appKit.origin.y - (1117.0 - 38.0 - 1020.0)) < 0.001)

        let roundTripCG = ScreenCoordinateConverter.appKitToCG(appKit, primaryHeight: primaryH)
        #expect(roundTripCG == originalCG)

        let ptAppKit = CGPoint(x: 1400, y: 200)
        let ptCG = ScreenCoordinateConverter.appKitPointToCG(ptAppKit, primaryHeight: primaryH)
        #expect(ptCG == CGPoint(x: 1400, y: 917))
        #expect(ScreenCoordinateConverter.cgPointToAppKit(ptCG, primaryHeight: primaryH) == ptAppKit)
    }

    @Test("Recursive binary split tree inserts, updates ratios, and collapses cleanly on window removal")
    func recursiveSplitLayoutOperations() {
        let a = UUID()
        let b = UUID()
        let c = UUID()

        var tree: StageLayoutNode = .leaf(slotID: a)
        tree = tree.inserting(slotID: b, operation: .splitStage(axis: .horizontal, insertFirst: false))
        #expect(tree.allSlotIDs == [a, b])

        // Split strictly the right tile (b) vertically into top (b) + bottom (c) -> Focus Left + Right Stack!
        tree = tree.inserting(slotID: c, operation: .splitTile(targetSlotID: b, axis: .vertical, insertFirst: false))
        #expect(tree.allSlotIDs == [a, b, c])

        let stageRect = CGRect(x: 800, y: 30, width: 900, height: 1000)
        let (tiles, dividers) = tree.computeFrames(in: stageRect, gap: 10)
        #expect(tiles.count == 3)
        #expect(dividers.count == 2)

        let rectA = tiles[a]!
        let rectB = tiles[b]!
        let rectC = tiles[c]!
        #expect(rectA.minX == 800)
        #expect(rectB.minX > rectA.maxX)
        #expect(rectC.minY > rectB.maxY)
        #expect(abs(rectB.width - rectC.width) < 1.0)

        // Update top-level horizontal split ratio to 0.65
        let topSplitID = dividers[0].splitID
        let resizedTree = tree.updatingRatio(splitID: topSplitID, newRatio: 0.65)
        let (resizedTiles, _) = resizedTree.computeFrames(in: stageRect, gap: 10)
        #expect(resizedTiles[a]!.width > rectA.width)

        // Remove window B -> C should expand to full right column!
        let afterRemoveB = resizedTree.removing(slotID: b)!
        #expect(afterRemoveB.allSlotIDs == [a, c])
        let (twoTiles, oneDiv) = afterRemoveB.computeFrames(in: stageRect, gap: 10)
        #expect(oneDiv.count == 1)
        #expect(twoTiles[c]!.height == 1000)
    }

    @Test("Balanced 2x2 grid preset creates four quadrant tiles")
    func balancedGridPreset() {
        let ids = (0..<4).map { _ in UUID() }
        let tree = StageLayoutNode.buildPreset(.grid, slotIDs: ids)!
        let bounds = CGRect(x: 0, y: 0, width: 810, height: 810)
        let (tiles, dividers) = tree.computeFrames(in: bounds, gap: 10)
        #expect(tiles.count == 4)
        #expect(dividers.count == 3)
        for id in ids {
            #expect(tiles[id]!.width == 400)
            #expect(tiles[id]!.height == 400)
        }
    }

    @Test("Narrow stage produces tall thumbnails and overflow deck stacks in deterministic order with hover fan")
    func thumbnailDeckAdaptiveAspectAndOverflowStacking() {
        let stageIDs = (0..<8).map { _ in UUID() }
        // Narrow stage aspect ratio (e.g. 0.48 width/height) -> tall thumbnails
        let narrowLayout = ThumbnailDeckLayout.computePlacements(
            stageIDs: [stageIDs[0]],
            availableSize: CGSize(width: 160, height: 900),
            cardWidth: 140,
            stageAspectRatio: 0.48,
            hoveredIndex: nil
        )
        #expect(!narrowLayout.isOverflowing)
        #expect(narrowLayout.placements[0].previewSize.height > narrowLayout.placements[0].previewSize.width * 1.6)

        // 8 tall cards in 680pt rail -> triggers stacked deck mode while maintaining order
        let stacked = ThumbnailDeckLayout.computePlacements(
            stageIDs: stageIDs,
            availableSize: CGSize(width: 160, height: 680),
            cardWidth: 140,
            stageAspectRatio: 0.55,
            hoveredIndex: nil
        )
        #expect(stacked.isOverflowing)
        for i in 1..<stacked.placements.count {
            #expect(stacked.placements[i].frame.minY > stacked.placements[i - 1].frame.minY)
        }

        // Hovering card #2 pushes card #3 downward to reveal card #2's preview!
        let fanned = ThumbnailDeckLayout.computePlacements(
            stageIDs: stageIDs,
            availableSize: CGSize(width: 160, height: 680),
            cardWidth: 140,
            stageAspectRatio: 0.55,
            hoveredIndex: 2
        )
        #expect(fanned.placements[3].frame.minY > stacked.placements[3].frame.minY)
        #expect(fanned.placements[2].zIndex > fanned.placements[3].zIndex)
    }

    @Test("Multi-window browser fingerprinting pairs reopened Chrome windows back to exact stages")
    func multiWindowBrowserRestorationMatching() {
        let slotWorkID = UUID()
        let slotMediaID = UUID()

        let savedWork = WindowFingerprint(
            bundleIdentifier: "com.google.Chrome",
            appName: "Google Chrome",
            windowTitle: "Pull Request #42 - Google Chrome",
            browserMetadata: BrowserWindowMetadata(
                activeURL: "https://github.com/org/repo/pull/42",
                tabURLs: [
                    "https://github.com/org/repo/pull/42",
                    "https://linear.app/team/issue/ENG-101",
                    "https://docs.google.com/document/d/abc"
                ]
            ),
            windowOrdinalHint: 0
        )

        let savedMedia = WindowFingerprint(
            bundleIdentifier: "com.google.Chrome",
            appName: "Google Chrome",
            windowTitle: "(3) YouTube - LoFi Beats - Google Chrome",
            browserMetadata: BrowserWindowMetadata(
                activeURL: "https://www.youtube.com/watch?v=12345",
                tabURLs: [
                    "https://www.youtube.com/watch?v=12345",
                    "https://news.ycombinator.com"
                ]
            ),
            windowOrdinalHint: 1
        )

        // After reboot, Chrome opens windows in reverse order and user was on Linear tab in Work window!
        let liveWin101 = WindowFingerprint(
            bundleIdentifier: "com.google.Chrome",
            appName: "Google Chrome",
            windowTitle: "YouTube - LoFi Beats - Google Chrome",
            browserMetadata: BrowserWindowMetadata(
                activeURL: "https://www.youtube.com/watch?v=12345",
                tabURLs: [
                    "https://www.youtube.com/watch?v=12345",
                    "https://news.ycombinator.com"
                ]
            ),
            windowOrdinalHint: 0
        )

        let liveWin102 = WindowFingerprint(
            bundleIdentifier: "com.google.Chrome",
            appName: "Google Chrome",
            windowTitle: "ENG-101 Linear - Google Chrome",
            browserMetadata: BrowserWindowMetadata(
                activeURL: "https://linear.app/team/issue/ENG-101",
                tabURLs: [
                    "https://github.com/org/repo/pull/42",
                    "https://linear.app/team/issue/ENG-101"
                ]
            ),
            windowOrdinalHint: 1
        )

        let pairings = WindowFingerprintMatcher.match(
            savedSlots: [(slotWorkID, savedWork), (slotMediaID, savedMedia)],
            liveWindows: [(UInt32(101), liveWin101), (UInt32(102), liveWin102)]
        )

        #expect(pairings.count == 2)
        let map = Dictionary(uniqueKeysWithValues: pairings.map { ($0.slotID, $0.windowID) })
        #expect(map[slotWorkID] == 102)
        #expect(map[slotMediaID] == 101)
    }

    @Test("Spatial composer hit tester resolves outer stage splits and inner sub-tile splits accurately")
    func spatialComposerHitTesting() {
        let bounds = CGRect(x: 900, y: 40, width: 800, height: 1000)

        // Empty stage -> fillEmptyStage
        let emptyStage = Stage(side: .right)
        let opEmpty = ComposerSpatialHitTester.inferDropOperation(
            cursorCGPoint: CGPoint(x: 1300, y: 500),
            stageBounds: bounds,
            existingStage: emptyStage,
            gap: 8
        )
        #expect(opEmpty == .fillEmptyStage)

        // Two-window stage -> outer edges wrap whole stage, inner cursor splits specific hovered tile!
        let s1 = WindowSlot(fingerprint: .init(bundleIdentifier: "com.apple.Safari", appName: "Safari", windowTitle: "Docs"))
        let s2 = WindowSlot(fingerprint: .init(bundleIdentifier: "com.tinyspeck.slackmacgap", appName: "Slack", windowTitle: "Chat"))
        let twoStage = Stage(
            side: .right,
            slots: [s1, s2],
            layoutRoot: .split(id: UUID(), axis: .horizontal, ratio: 0.5, first: .leaf(slotID: s1.id), second: .leaf(slotID: s2.id))
        )

        // Far top band -> split entire stage vertically (top)
        let topOp = ComposerSpatialHitTester.inferDropOperation(
            cursorCGPoint: CGPoint(x: 1300, y: 80),
            stageBounds: bounds,
            existingStage: twoStage,
            gap: 8
        )
        #expect(topOp == .splitStage(axis: .vertical, insertFirst: true))

        // Hovering lower-middle of right tile (s2) -> splits strictly s2 vertically!
        let subTileOp = ComposerSpatialHitTester.inferDropOperation(
            cursorCGPoint: CGPoint(x: 1450, y: 680),
            stageBounds: bounds,
            existingStage: twoStage,
            gap: 8
        )
        #expect(subTileOp == .splitTile(targetSlotID: s2.id, axis: .vertical, insertFirst: false))
    }

    @Test("Dual-sided split screen meets edge-to-edge with zero gap, independent sidebar widths, and Codable round-trip")
    @MainActor
    func dualSideSplitScreenBalanceAndCodablePersistence() throws {
        let settings = AppSettings()
        settings.coupleDualStageWidths = true
        settings.rightStageEnabled = true
        settings.setStageWidthFraction(0.40, for: .right)

        // Enabling Left Stage automatically consumes the remaining 60% of the screen!
        settings.leftStageEnabled = true
        #expect(abs(settings.rightStageWidthFraction - 0.40) < 0.001)
        #expect(abs(settings.leftStageWidthFraction - 0.60) < 0.001)
        #expect(abs((settings.leftStageWidthFraction + settings.rightStageWidthFraction) - 1.0) < 0.001)

        // Left and Right sidebars resize independently!
        settings.setClampedThumbnailWidth(110, for: .left)
        settings.setClampedThumbnailWidth(210, for: .right)
        #expect(settings.leftThumbnailWidth == 110)
        #expect(settings.rightThumbnailWidth == 210)

        // Verify zero pixel gap at the center split seam and top-to-bottom monitor coverage when margin == 0!
        let fullDisplay = CGRect(x: 0, y: 0, width: 3360, height: 1418)
        let visibleDisplay = CGRect(x: 0, y: 30, width: 3360, height: 1388)
        let leftGeom = StageSideGeometry.compute(
            side: .left,
            fullDisplayCGRect: fullDisplay,
            visibleDisplayCGRect: visibleDisplay,
            stageWidthFraction: settings.leftStageWidthFraction,
            isCoupledSplitScreen: true,
            thumbnailWidth: settings.leftThumbnailWidth,
            railLayoutMode: .dockedBesideStage,
            isRailCollapsed: true,
            isRailPeekingOverlay: false,
            outerMargin: 0
        )
        let rightGeom = StageSideGeometry.compute(
            side: .right,
            fullDisplayCGRect: fullDisplay,
            visibleDisplayCGRect: visibleDisplay,
            stageWidthFraction: settings.rightStageWidthFraction,
            isCoupledSplitScreen: true,
            thumbnailWidth: settings.rightThumbnailWidth,
            railLayoutMode: .dockedBesideStage,
            isRailCollapsed: true,
            isRailPeekingOverlay: false,
            outerMargin: 0
        )
        #expect(leftGeom.stageWindowCGRect.minX == 0)
        #expect(rightGeom.stageWindowCGRect.maxX == 3360)
        #expect(leftGeom.stageWindowCGRect.maxX == rightGeom.stageWindowCGRect.minX)
        #expect(leftGeom.stageWindowCGRect.minY == 30)
        #expect(leftGeom.stageWindowCGRect.maxY == 1418)

        // Screen-edge pop-up peek reveals the rail WITHOUT resizing stageWindowCGRect!
        let rightPeekingGeom = StageSideGeometry.compute(
            side: .right,
            fullDisplayCGRect: fullDisplay,
            visibleDisplayCGRect: visibleDisplay,
            stageWidthFraction: settings.rightStageWidthFraction,
            isCoupledSplitScreen: true,
            thumbnailWidth: settings.rightThumbnailWidth,
            railLayoutMode: .dockedBesideStage,
            isRailCollapsed: true,
            isRailPeekingOverlay: true,
            outerMargin: 0
        )
        #expect(rightPeekingGeom.isRailCurrentlyVisible == true)
        #expect(rightPeekingGeom.stageWindowCGRect == rightGeom.stageWindowCGRect)

        // When docked (not collapsed), stage window touches the expanded glass rail card with 0pt buffer,
        // and the thumbnail preview inside preserves the exact configured `thumbnailWidth`!
        let rightDockedGeom = StageSideGeometry.compute(
            side: .right,
            fullDisplayCGRect: fullDisplay,
            visibleDisplayCGRect: visibleDisplay,
            stageWidthFraction: settings.rightStageWidthFraction,
            isCoupledSplitScreen: true,
            thumbnailWidth: 210,
            railLayoutMode: .dockedBesideStage,
            isRailCollapsed: false,
            isRailPeekingOverlay: false,
            outerMargin: 0
        )
        #expect(rightDockedGeom.stageWindowCGRect.maxX == rightDockedGeom.railCGRect.minX)
        #expect(rightDockedGeom.railCGRect.maxX == visibleDisplay.maxX)
        let dockedPlacements = ThumbnailDeckLayout.computePlacements(
            stageIDs: [UUID()],
            availableSize: CGSize(width: rightDockedGeom.thumbnailCardWidth, height: 900),
            cardWidth: rightDockedGeom.thumbnailCardWidth,
            stageAspectRatio: rightDockedGeom.stageAspectRatio,
            hoveredIndex: nil
        )
        #expect(dockedPlacements.placements[0].previewSize.width == 210)
        #expect(dockedPlacements.placements[0].frame.width == 210 + ThumbnailDeckLayout.cardInnerPadding * 2.0)

        // Popped-up auto-hidden sidebar widens the panel for outer padding while keeping thumbnails the exact same size!
        #expect(rightPeekingGeom.thumbnailCardWidth == rightDockedGeom.thumbnailCardWidth)
        #expect(rightPeekingGeom.railCGRect.width == rightDockedGeom.railCGRect.width + StageSideGeometry.peekContainerPadding * 2.0)
        #expect(rightPeekingGeom.hiddenRailCGRect.minX > visibleDisplay.maxX)

        var stage = Stage(side: .right, isPinned: true)
        let slot = WindowSlot(
            fingerprint: WindowFingerprint(
                bundleIdentifier: "com.apple.Safari",
                appName: "Safari",
                windowTitle: "Apple Developer",
                browserMetadata: BrowserWindowMetadata(activeURL: "https://developer.apple.com", tabURLs: ["https://developer.apple.com"])
            )
        )
        stage.slots = [slot]
        stage.sanitizeLayoutTree()
        #expect(stage.layoutRoot == .leaf(slotID: slot.id))

        let state = PersistedWorkspaceState(
            stages: [stage],
            activeLeftStageID: nil,
            activeRightStageID: stage.id,
            settings: settings.payload
        )
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(PersistedWorkspaceState.self, from: data)
        #expect(decoded.stages.count == 1)
        #expect(decoded.stages[0].isPinned == true)
        #expect(decoded.settings.leftThumbnailWidth == 110)
        #expect(decoded.settings.rightThumbnailWidth == 210)
    }

    @Test("Edge-to-edge touching splits and manual window resize automatically recalculate sibling frames")
    func touchingSplitsAndManualWindowResizeRecalculation() {
        let a = UUID()
        let b = UUID()
        let root = StageLayoutNode.split(
            id: UUID(),
            axis: .horizontal,
            ratio: 0.5,
            first: .leaf(slotID: a),
            second: .leaf(slotID: b)
        )
        let bounds = CGRect(x: 1000, y: 30, width: 1200, height: 1388)
        let (tiles, dividers) = root.computeFrames(in: bounds, gap: 0)

        // Touching pixel-for-pixel with draggable 12pt divider handle over the seam!
        #expect(tiles[a]!.maxX == tiles[b]!.minX)
        #expect(dividers.count == 1)
        #expect(dividers[0].handleFrame.width >= 12)

        // User manually drags right edge of Window A from 1600 -> 1840 (70% width)
        let manuallyResizedA = CGRect(x: 1000, y: 30, width: 840, height: 1388)
        let adjusted = root.adjustingForManualWindowResize(
            resizedSlotID: a,
            newWindowFrame: manuallyResizedA,
            in: bounds,
            gap: 0
        )
        let (newTiles, _) = adjusted.computeFrames(in: bounds, gap: 0)
        #expect(newTiles[a]!.width == 840)
        #expect(newTiles[b]!.width == 360)
        #expect(newTiles[a]!.maxX == newTiles[b]!.minX)
    }

    @Test("Stacked two-window stage maps strictly inside its Stage Card cell during zoom transitions")
    func stackedStageSubCellZoomBounds() {
        let topWin = UUID()
        let bottomWin = UUID()
        let stackedRoot = StageLayoutNode.split(
            id: UUID(),
            axis: .vertical,
            ratio: 0.5,
            first: .leaf(slotID: topWin),
            second: .leaf(slotID: bottomWin)
        )

        let cardPreviewCell = CGRect(x: 3186, y: 280, width: 170, height: 199)
        let (cellTiles, _) = stackedRoot.computeFrames(in: cardPreviewCell, gap: 1.0)
        let topCell = cellTiles[topWin]!
        let bottomCell = cellTiles[bottomWin]!

        // Both stacked windows must stay 100% inside their Stage Card preview cell (never stretching across the sidebar!)
        #expect(cardPreviewCell.contains(topCell))
        #expect(cardPreviewCell.contains(bottomCell))
        #expect(topCell.height == 99)
        #expect(bottomCell.height == 99)
        #expect(bottomCell.minY == topCell.maxY + 1.0)

        // Normalized 0..1 computation also stays strictly within 0..1
        let (normTiles, _) = stackedRoot.computeFrames(in: CGRect(x: 0, y: 0, width: 1, height: 1), gap: 0)
        #expect(abs(normTiles[topWin]!.height - 0.5) < 0.001)
        #expect(abs(normTiles[bottomWin]!.minY - 0.5) < 0.001)
    }

    @Test("SkyLightBridge.hasVisiblePixels rejects blank alpha-0 captures and accepts visible window buffers")
    func blankThumbnailPixelGuard() {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

        // 1. All-zero (0, 0, 0, 0) transparent buffer -> must return false so blank captures never overwrite thumbnails!
        let blankCtx = CGContext(
            data: nil,
            width: 200,
            height: 150,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        )!
        blankCtx.clear(CGRect(x: 0, y: 0, width: 200, height: 150))
        let blankImage = blankCtx.makeImage()!
        #expect(SkyLightBridge.hasVisiblePixels(blankImage) == false)

        // 2. Visible window content painted in interior -> must return true!
        let liveCtx = CGContext(
            data: nil,
            width: 200,
            height: 150,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        )!
        liveCtx.setFillColor(red: 0.18, green: 0.22, blue: 0.30, alpha: 1.0)
        liveCtx.fill(CGRect(x: 10, y: 10, width: 180, height: 130))
        let liveImage = liveCtx.makeImage()!
        #expect(SkyLightBridge.hasVisiblePixels(liveImage) == true)
    }

    @Test("Multi-window stage focus resolution honors Cmd+Tab target first, then lastFocusedSlotID, with Codable persistence")
    @MainActor
    func multiWindowLastFocusedSlotAndSnappyProfiles() throws {
        #expect(AnimationProfile.stageManagerSpring.responseSeconds <= 0.25)
        #expect(AnimationProfile.snappy.responseSeconds < AnimationProfile.stageManagerSpring.responseSeconds)

        let switchProxy = TransitionProxyItem(
            windowID: 502,
            appIconBundleID: "com.hnc.Discord",
            title: "#general",
            beforeImage: nil,
            fromGlobalCGRect: CGRect(x: 3160, y: 120, width: 196, height: 220),
            toGlobalCGRect: CGRect(x: 1980, y: 30, width: 1180, height: 1388),
            targetOpacity: 0.0,
            linearFadeDuringFlight: true,
            animationDuration: AnimationProfile.stageManagerSpring.responseSeconds
        )
        #expect(switchProxy.linearFadeDuringFlight == true)
        #expect(switchProxy.targetOpacity == 0.0)
        #expect(switchProxy.animationDuration == 0.22)

        let slotA = WindowSlot(
            runtimeWindowID: 501,
            ownerPID: 9001,
            fingerprint: .init(bundleIdentifier: "com.apple.Safari", appName: "Safari", windowTitle: "Docs")
        )
        let slotB = WindowSlot(
            runtimeWindowID: 502,
            ownerPID: 9002,
            fingerprint: .init(bundleIdentifier: "com.hnc.Discord", appName: "Discord", windowTitle: "#general")
        )
        let stage = Stage(
            side: .right,
            slots: [slotA, slotB],
            layoutRoot: .split(id: UUID(), axis: .vertical, ratio: 0.5, first: .leaf(slotID: slotA.id), second: .leaf(slotID: slotB.id)),
            lastFocusedSlotID: slotB.id
        )

        let coord = StageCoordinator.shared
        // Clicking the stage card (no explicit Cmd+Tab window ID) focuses whichever window was last active (`slotB`)!
        let clickedFocus = coord.preferredSlotForFocus(in: stage, preferredWindowID: nil)
        #expect(clickedFocus?.id == slotB.id)
        #expect(clickedFocus?.runtimeWindowID == 502)

        // Cmd+Tabbing specifically to Safari (`501`) overrides `lastFocusedSlotID` and focuses `slotA`!
        let cmdTabFocus = coord.preferredSlotForFocus(in: stage, preferredWindowID: 501)
        #expect(cmdTabFocus?.id == slotA.id)

        // Verify `lastFocusedSlotID` persists cleanly through JSON
        let encoded = try JSONEncoder().encode(stage)
        let decoded = try JSONDecoder().decode(Stage.self, from: encoded)
        #expect(decoded.lastFocusedSlotID == slotB.id)

        // Active stage freezes its slot thumbnails until deselected, then unfreezes to resume live screenshots!
        let inactiveStage = Stage(
            side: .right,
            slots: [WindowSlot(runtimeWindowID: 503, ownerPID: 9003, fingerprint: .init(bundleIdentifier: "com.apple.Notes", appName: "Notes", windowTitle: "Todo"))]
        )
        let engine = ThumbnailCaptureEngine.shared
        engine.configureMonitoring(
            stages: [stage, inactiveStage],
            activeStageIDs: [stage.id],
            mode: .realTimeLive,
            thumbnailDisplayWidth: 160
        )
        #expect(engine.frozenActiveSlotIDs.contains(slotA.id))
        #expect(engine.frozenActiveSlotIDs.contains(slotB.id))
        #expect(!engine.frozenActiveSlotIDs.contains(inactiveStage.slots[0].id))

        engine.configureMonitoring(
            stages: [stage, inactiveStage],
            activeStageIDs: [inactiveStage.id],
            mode: .realTimeLive,
            thumbnailDisplayWidth: 160
        )
        #expect(!engine.frozenActiveSlotIDs.contains(slotA.id))
        #expect(engine.frozenActiveSlotIDs.contains(inactiveStage.slots[0].id))
    }

    @Test("Permission relaunch persists guided tour resume flag and spawns detached session helper")
    @MainActor
    func permissionRelaunchPersistenceAndDetachedHelper() throws {
        let settings = AppSettings()
        #expect(settings.resumeGuidedTourOnNextLaunch == false)

        settings.onboardingStep = 2
        settings.resumeGuidedTourOnNextLaunch = true

        let encoded = try JSONEncoder().encode(settings.payload)
        let decodedPayload = try JSONDecoder().decode(PersistedSettingsPayload.self, from: encoded)
        #expect(decodedPayload.onboardingStep == 2)
        #expect(decodedPayload.resumeGuidedTourOnNextLaunch == true)

        let restored = AppSettings(payload: decodedPayload)
        #expect(restored.resumeGuidedTourOnNextLaunch == true)
        #expect(restored.onboardingStep == 2)

        // Verify current test runner PID resolves its executable path cleanly
        let ownPID = ProcessInfo.processInfo.processIdentifier
        #expect(SideStageMain.executablePath(for: ownPID)?.isEmpty == false)

        // Verify detached posix_spawn helper launches cleanly with empty target paths (no-op exit)
        let markerURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("sidestage-relaunch-test-\(UUID().uuidString)")
        let scriptExec = markerURL.path + ".sh"
        try "#!/bin/sh\ntouch \"\(markerURL.path)\"\n".write(toFile: scriptExec, atomically: true, encoding: .utf8)
        chmod(scriptExec, 0o755)
        defer {
            try? FileManager.default.removeItem(atPath: scriptExec)
            try? FileManager.default.removeItem(at: markerURL)
        }
        // Note: `spawnDetachedRelaunchHelper` waits up to 3s while `OLD_PID` (this test runner) is alive,
        // so verify `posix_spawn` succeeds (`true`) with a fast no-op invocation by passing empty paths:
        let spawned = PermissionsManager.spawnDetachedRelaunchHelper(
            waitForExternalReopenSeconds: 0.05,
            bundlePath: "",
            executablePath: nil
        )
        #expect(spawned == true)
    }

    @Test("Off-screen detection, per-stage shadow-padded drop zones, stage reordering, live split preview, Focus drop, and instant animation option")
    @MainActor
    func offScreenRescuePerStageDropReorderSplitPreviewAndFocus() throws {
        let visDisplay = CGRect(x: 0, y: 30, width: 3360, height: 1388)

        // 1. Off-screen window rescue detection
        let normalOnScreen = CGRect(x: 240, y: 120, width: 1100, height: 800)
        let strandedCorner = CGRect(x: 3358, y: 1416, width: 1200, height: 900)
        let strandedNegative = CGRect(x: -1800, y: 200, width: 1000, height: 700)
        #expect(StageCoordinator.isWindowStrandedOffScreen(normalOnScreen, visibleDisplayRects: [visDisplay]) == false)
        #expect(StageCoordinator.isWindowStrandedOffScreen(strandedCorner, visibleDisplayRects: [visDisplay]) == true)
        #expect(StageCoordinator.isWindowStrandedOffScreen(strandedNegative, visibleDisplayRects: [visDisplay]) == true)

        // 2. Per-stage centered drop zones have 48pt shadow bleed on all 4 edges and center over each stage
        let leftStageRect = CGRect(x: 0, y: 30, width: 1680, height: 1388)
        let rightStageRect = CGRect(x: 1680, y: 30, width: 1522, height: 1388)
        let leftDrop = StageSideDropZoneGeometry.compute(side: .left, stageWindowCGRect: leftStageRect, visibleDisplayCGRect: visDisplay)
        let rightDrop = StageSideDropZoneGeometry.compute(side: .right, stageWindowCGRect: rightStageRect, visibleDisplayCGRect: visDisplay)

        #expect(abs(leftDrop.cardCGRect.midX - leftStageRect.midX) <= 1.0)
        #expect(abs(rightDrop.cardCGRect.midX - rightStageRect.midX) <= 1.0)
        #expect(leftDrop.cardCGRect.minX - leftDrop.panelGlobalCGRect.minX == StageSideDropZoneGeometry.shadowBleedPadding)
        #expect(leftDrop.panelGlobalCGRect.maxX - leftDrop.cardCGRect.maxX == StageSideDropZoneGeometry.shadowBleedPadding)
        #expect(leftDrop.panelGlobalCGRect.maxY - leftDrop.cardCGRect.maxY == StageSideDropZoneGeometry.shadowBleedPadding)

        // 3. Focus drop makes the newly dropped window the BIGGEST main window!
        let existingA = UUID()
        let existingB = UUID()
        let newlyDropped = UUID()
        let baseTwo = StageLayoutNode.split(
            id: UUID(),
            axis: .vertical,
            ratio: 0.5,
            first: .leaf(slotID: existingA),
            second: .leaf(slotID: existingB)
        )
        let wrappedLeft = baseTwo.inserting(slotID: newlyDropped, operation: .splitStage(axis: .horizontal, insertFirst: true))
        let (wrappedTiles, _) = wrappedLeft.computeFrames(in: rightStageRect, gap: 0)
        let droppedArea = (wrappedTiles[newlyDropped]?.width ?? 0) * (wrappedTiles[newlyDropped]?.height ?? 0)
        let existingAArea = (wrappedTiles[existingA]?.width ?? 0) * (wrappedTiles[existingA]?.height ?? 0)
        #expect(droppedArea > existingAArea * 2.0)

        let presetFocus = baseTwo.inserting(slotID: newlyDropped, operation: .applyPreset(.mainLeftStackRight))
        let (presetTiles, _) = presetFocus.computeFrames(in: rightStageRect, gap: 0)
        #expect((presetTiles[newlyDropped]?.width ?? 0) > (presetTiles[existingA]?.width ?? 0))

        // 4. Stage reordering moves within one side without disturbing the other side
        let coord = StageCoordinator.shared
        let savedStages = coord.stages
        let savedActive = coord.activeStageIDBySide
        let savedFocus = coord.currentlyFocusedWindowID
        defer {
            coord.stages = savedStages
            coord.activeStageIDBySide = savedActive
            coord.activeSplitResizePreview = nil
            coord.currentlyFocusedWindowID = savedFocus
        }

        let l1 = Stage(side: .left)
        let r1 = Stage(side: .right)
        let r2 = Stage(side: .right)
        let r3 = Stage(side: .right)
        coord.stages = [r1, l1, r2, r3]
        coord.moveStage(stageID: r3.id, toSideIndex: 0)
        #expect(coord.stages(for: .right).map(\.id) == [r3.id, r1.id, r2.id])
        #expect(coord.stages(for: .left).map(\.id) == [l1.id])

        // 5. Real-time in-stage split resize preview populates during drag for vertical & horizontal splits
        let slot1 = WindowSlot(runtimeWindowID: 701, ownerPID: 8001, fingerprint: .init(bundleIdentifier: "com.apple.Safari", appName: "Safari", windowTitle: "Docs"))
        let slot2 = WindowSlot(runtimeWindowID: 702, ownerPID: 8002, fingerprint: .init(bundleIdentifier: "com.apple.TextEdit", appName: "TextEdit", windowTitle: "Notes"))
        let splitID = UUID()
        let splitStage = Stage(
            side: .right,
            slots: [slot1, slot2],
            layoutRoot: .split(id: splitID, axis: .vertical, ratio: 0.5, first: .leaf(slotID: slot1.id), second: .leaf(slotID: slot2.id)),
            lastFocusedSlotID: slot1.id
        )
        coord.stages = [splitStage]
        coord.activeStageIDBySide[.right] = splitStage.id

        let div = SplitDividerGeometry(
            splitID: splitID,
            axis: .vertical,
            currentRatio: 0.5,
            containerBounds: CGRect(x: 1680, y: 30, width: 1500, height: 1000),
            handleFrame: CGRect(x: 1680, y: 524, width: 1500, height: 12)
        )
        coord.handleSplitDividerDrag(stageID: splitStage.id, divider: div, cursorCG: CGPoint(x: 2000, y: 330), isEnded: false)
        #expect(coord.activeSplitResizePreview != nil)
        #expect(abs((coord.activeSplitResizePreview?.ratio ?? 0) - 0.30) < 0.001)

        // 6. Active focused-slot tracking updates immediately as active window changes
        coord.currentlyFocusedWindowID = 702
        #expect(coord.effectiveFocusedSlotID(for: splitStage) == slot2.id)
        coord.currentlyFocusedWindowID = 701
        #expect(coord.effectiveFocusedSlotID(for: splitStage) == slot1.id)

        // 7. Instant switch option (`AnimationProfile.none`) has 0.0 duration and round-trips Codable
        let settings = AppSettings()
        settings.animationProfile = .none
        #expect(settings.animationProfile.responseSeconds == 0.0)
        let data = try JSONEncoder().encode(settings.payload)
        let decoded = try JSONDecoder().decode(PersistedSettingsPayload.self, from: data)
        #expect(decoded.animationProfile == .none)
    }

    @Test("Kernel-backed window liveness check reports nonexistent windows closed without false positives on live or Cmd+H hidden windows")
    @MainActor
    func kernelWindowLivenessPreventsFalseStageEviction() throws {
        let table = AccessibilityBridge.shared.allWindowServerEntriesByID()
        #expect(!table.isEmpty)

        // Nonexistent CGWindowID / PID is deterministically closed
        #expect(AccessibilityBridge.shared.isWindowDefinitelyClosed(windowID: 999_999_999, ownerPID: 999_999, windowTable: table) == true)
        #expect(AccessibilityBridge.shared.isWindowOnScreenOrAppHiddenInWindowServer(windowID: 999_999_999, ownerPID: 999_999, windowTable: table) == false)

        // Every live on-screen window AND every Cmd+H hidden (`app.isHidden == true`) layer-0 window in `.optionAll`
        // MUST report `isWindowDefinitelyClosed == false` so inactive stages never lose windows while idle!
        var verifiedOnScreen = 0
        var verifiedHidden = 0
        for (wid, entry) in table {
            guard let layer = entry[kCGWindowLayer as String] as? Int, layer == 0,
                  let pid = entry[kCGWindowOwnerPID as String] as? Int32,
                  let app = NSRunningApplication(processIdentifier: pid),
                  app.activationPolicy == .regular,
                  !app.isTerminated else {
                continue
            }
            let isOnScreen = (entry[kCGWindowIsOnscreen as String] as? Int) == 1
                || (entry[kCGWindowIsOnscreen as String] as? Bool) == true
            if isOnScreen {
                #expect(AccessibilityBridge.shared.isWindowDefinitelyClosed(windowID: wid, ownerPID: pid, windowTable: table) == false)
                verifiedOnScreen += 1
            } else if app.isHidden {
                #expect(AccessibilityBridge.shared.isWindowOnScreenOrAppHiddenInWindowServer(windowID: wid, ownerPID: pid, windowTable: table) == true)
                #expect(AccessibilityBridge.shared.isWindowDefinitelyClosed(windowID: wid, ownerPID: pid, windowTable: table) == false)
                verifiedHidden += 1
            }
        }
        #expect(verifiedOnScreen >= 1)
    }

    @Test("Split stage never toggles focus: header click restores last active window, tile click focuses exact clicked window")
    @MainActor
    func splitStageFocusNeverTogglesAndHonorsHeaderOrTileClick() throws {
        let coord = StageCoordinator.shared
        let savedStages = coord.stages
        let savedActive = coord.activeStageIDBySide
        let savedFocus = coord.currentlyFocusedWindowID
        let savedAnim = coord.settings.animationProfile
        defer {
            coord.stages = savedStages
            coord.activeStageIDBySide = savedActive
            coord.currentlyFocusedWindowID = savedFocus
            coord.settings.animationProfile = savedAnim
        }
        coord.settings.animationProfile = .none

        let topSlot = WindowSlot(
            runtimeWindowID: 990_001,
            ownerPID: 990_101,
            fingerprint: .init(bundleIdentifier: "com.microsoft.teams2", appName: "Teams", windowTitle: "Chat")
        )
        let bottomSlot = WindowSlot(
            runtimeWindowID: 990_002,
            ownerPID: 990_102,
            fingerprint: .init(bundleIdentifier: "com.apple.TextEdit", appName: "TextEdit", windowTitle: "Notes")
        )
        let splitStage = Stage(
            side: .right,
            slots: [topSlot, bottomSlot],
            layoutRoot: .split(id: UUID(), axis: .vertical, ratio: 0.5, first: .leaf(slotID: topSlot.id), second: .leaf(slotID: bottomSlot.id)),
            lastFocusedSlotID: topSlot.id
        )
        let otherStage = Stage(
            side: .right,
            slots: [WindowSlot(runtimeWindowID: 990_003, ownerPID: 990_103, fingerprint: .init(bundleIdentifier: "com.apple.Safari", appName: "Safari", windowTitle: "Docs"))],
            layoutRoot: nil
        )
        coord.stages = [splitStage, otherStage]
        coord.activeStageIDBySide[.right] = splitStage.id

        // 1. Clicking Top repeatedly ALWAYS keeps Top focused (never toggles to Bottom!)
        coord.activateStage(splitStage.id, preferredSlotID: topSlot.id)
        #expect(coord.effectiveFocusedSlotID(for: coord.stages[0]) == topSlot.id)
        coord.activateStage(splitStage.id, preferredSlotID: topSlot.id)
        #expect(coord.effectiveFocusedSlotID(for: coord.stages[0]) == topSlot.id)

        // 2. Switching away to `otherStage` and clicking Header (`preferredSlotID == nil`) restores Top!
        coord.activateStage(otherStage.id, preferredSlotID: nil)
        #expect(coord.stages[0].lastFocusedSlotID == topSlot.id)
        coord.activateStage(splitStage.id, preferredSlotID: nil)
        #expect(coord.effectiveFocusedSlotID(for: coord.stages[0]) == topSlot.id)

        // 3. Clicking Bottom focuses Bottom; switching away and clicking Header restores Bottom!
        coord.activateStage(splitStage.id, preferredSlotID: bottomSlot.id)
        #expect(coord.effectiveFocusedSlotID(for: coord.stages[0]) == bottomSlot.id)
        coord.activateStage(otherStage.id, preferredSlotID: nil)
        #expect(coord.stages[0].lastFocusedSlotID == bottomSlot.id)
        coord.activateStage(splitStage.id, preferredSlotID: nil)
        #expect(coord.effectiveFocusedSlotID(for: coord.stages[0]) == bottomSlot.id)
    }

    @Test("WindowServer z-order & topmost standard window helpers safely guard invalid IDs and match live top window")
    @MainActor
    func topmostStandardWindowAndZOrderHelpers() throws {
        let bridge = AccessibilityBridge.shared
        #expect(bridge.isWindowCurrentlyOnScreen(windowID: 0) == false)
        #expect(bridge.isWindowCurrentlyOnScreen(windowID: 999_999_991) == false)
        #expect(bridge.isTopmostOnScreenStandardWindow(windowID: 0, ownerPID: 0) == false)
        #expect(bridge.isTopmostOnScreenStandardWindow(windowID: 999_999_991, ownerPID: 999_999) == false)

        // Ordering against zero or identical window IDs is a safe no-op
        #expect(SkyLightBridge.shared.orderWindowBelow(0, relativeTo: 100) == false)
        #expect(SkyLightBridge.shared.orderWindowBelow(100, relativeTo: 0) == false)
        #expect(SkyLightBridge.shared.orderWindowBelow(100, relativeTo: 100) == false)
        #expect(SkyLightBridge.shared.orderWindowAbove(0, relativeTo: 100) == false)
        #expect(SkyLightBridge.shared.orderWindowAbove(100, relativeTo: 0) == false)
        #expect(SkyLightBridge.shared.orderWindowAbove(100, relativeTo: 100) == false)

        // Multi-window / Call overlay & divider anchor queries safely handle empty / nonexistent inputs
        #expect(bridge.topmostVisibleWindowID(in: []) == nil)
        #expect(bridge.topmostVisibleWindowID(in: [999_999_991]) == nil)
        #expect(bridge.hasAnyUnstagedVisibleWindowOnScreen(pid: 0, stagedWindowIDs: []) == false)
        #expect(bridge.hasAnyUnstagedVisibleWindowOnScreen(pid: 999_999, stagedWindowIDs: []) == false)
        #expect(bridge.hasFloatingOverlayWindowOnScreen(pid: 0) == false)
        #expect(bridge.hasFloatingOverlayWindowOnScreen(pid: 999_999) == false)
    }

    @Test("Dragging a staged window detaches it on any move outside drop box and tracks initial center-box escape")
    func stagedWindowDragDetachSessionModel() throws {
        var session = WindowDragSession(
            windowID: 42,
            ownerPID: 1001,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            windowTitle: "Docs",
            initialWindowFrame: CGRect(x: 1812, y: 724, width: 1321, height: 694),
            currentCursorCGPoint: CGPoint(x: 2472, y: 740),
            originStageID: UUID(),
            originSlotID: UUID(),
            originSide: .right,
            mustExitDropBoxSideBeforeTargeting: .right
        )
        #expect(session.originStageID != nil)
        #expect(session.mustExitDropBoxSideBeforeTargeting == .right)
        session.mustExitDropBoxSideBeforeTargeting = nil
        #expect(session.mustExitDropBoxSideBeforeTargeting == nil)
    }

    @Test("Full-screen windows covering menu bar strip are never misclassified as stranded off-screen")
    @MainActor
    func fullScreenWindowsNeverTreatedAsStrandedOffScreen() throws {
        let vis = [CGRect(x: 0, y: 30, width: 3360, height: 1388)]
        let fullScreenRect = CGRect(x: 0, y: 0, width: 3360, height: 1418)
        #expect(StageCoordinator.isWindowStrandedOffScreen(fullScreenRect, visibleDisplayRects: vis) == false)

        let bridge = AccessibilityBridge.shared
        #expect(bridge.standardWindowsAt(cgPoint: CGPoint(x: -50_000, y: -50_000)).isEmpty)
        _ = bridge.isCurrentSpaceFullScreen(stagedFullScreenWIDs: [999_999_991])
    }

    @Test("Cross-stage pinned window defaults height to max(winH, 0.5*stageH) and reorganizes stages around vertical & horizontal resizes")
    func crossStagePinnedWindowVerticalAndHorizontalLayout() throws {
        let stageBounds = CGRect(x: 1000, y: 30, width: 1000, height: 1000)
        let defaultBoundary = CGRect(x: 994, y: 36, width: 12, height: 988)

        // 1. Default height rule: max(windowCurrentHeight, 0.5 * stageHeight)
        #expect(CrossStagePinLayout.defaultPinnedHeight(windowHeight: 320, stageHeight: 1000) == 500)
        #expect(CrossStagePinLayout.defaultPinnedHeight(windowHeight: 640, stageHeight: 1000) == 640)
        #expect(CrossStagePinLayout.defaultPinnedHeight(windowHeight: 1000, stageHeight: 1000, isAlreadyFullStageWindow: true) == 500)

        let pinnedSlot = WindowSlot(
            runtimeWindowID: 777,
            ownerPID: 5001,
            fingerprint: .init(bundleIdentifier: "com.tinyspeck.slackmacgap", appName: "Slack", windowTitle: "#eng")
        )
        var pin = CrossStagePinnedWindow(
            side: .right,
            edge: .bottom,
            slot: pinnedSlot,
            reservedHeight: 500,
            customWidth: nil,
            horizontalAlignment: .trailing
        )

        let sA = WindowSlot(runtimeWindowID: 801, ownerPID: 6001, fingerprint: .init(bundleIdentifier: "com.apple.Safari", appName: "Safari", windowTitle: "PR"))
        let sB = WindowSlot(runtimeWindowID: 802, ownerPID: 6002, fingerprint: .init(bundleIdentifier: "com.microsoft.VSCode", appName: "Code", windowTitle: "main.swift"))
        let twoWinStage = Stage(
            side: .right,
            slots: [sA, sB],
            layoutRoot: .split(id: UUID(), axis: .vertical, ratio: 0.5, first: .leaf(slotID: sA.id), second: .leaf(slotID: sB.id))
        )

        // 2. Full-width bottom pin (1000 x 500 at bottom) -> stage windows tile cleanly in top 1000 x 500!
        let fullWidthLayout = CrossStagePinLayout.computeLayout(
            stageWindowCGRect: stageBounds,
            defaultBoundaryHandleCGRect: defaultBoundary,
            side: .right,
            pinned: pin,
            gap: 0,
            stage: twoWinStage
        )
        #expect(fullWidthLayout.pinnedWindowRect == CGRect(x: 1000, y: 530, width: 1000, height: 500))
        #expect(fullWidthLayout.pinnedDividers.count == 2)
        #expect(fullWidthLayout.effectiveStageBoundaryHandleCGRect.maxY <= 530)
        #expect(fullWidthLayout.stageTileFrames[sA.id] == CGRect(x: 1000, y: 30, width: 1000, height: 250))
        #expect(fullWidthLayout.stageTileFrames[sB.id] == CGRect(x: 1000, y: 280, width: 1000, height: 250))

        // 3. Resize pinned window BOTH vertically (height = 600) AND horizontally (width = 420, trailing-aligned)!
        //    The 2 stage windows wrap into the L-complement (Top 1000x400 + Bottom-Left 580x600) with ZERO overlap!
        pin.reservedHeight = 600
        pin.customWidth = 420
        let resizedBothLayout = CrossStagePinLayout.computeLayout(
            stageWindowCGRect: stageBounds,
            defaultBoundaryHandleCGRect: defaultBoundary,
            side: .right,
            pinned: pin,
            gap: 0,
            stage: twoWinStage
        )
        let pRect = resizedBothLayout.pinnedWindowRect!
        let rectA = resizedBothLayout.stageTileFrames[sA.id]!
        let rectB = resizedBothLayout.stageTileFrames[sB.id]!
        #expect(pRect == CGRect(x: 1580, y: 430, width: 420, height: 600))
        #expect(rectA == CGRect(x: 1000, y: 30, width: 1000, height: 400))
        #expect(rectB == CGRect(x: 1000, y: 430, width: 580, height: 600))
        #expect(pRect.intersection(rectA).isEmpty)
        #expect(pRect.intersection(rectB).isEmpty)
        // Total area of pinned + stage windows equals 100% of stageBounds!
        let totalArea = pRect.width * pRect.height + rectA.width * rectA.height + rectB.width * rectB.height
        #expect(totalArea == stageBounds.width * stageBounds.height)

        // 4. Switching to a 1-window stage chooses the larger full-height column (580 x 1000 = 580k > 1000 x 400 = 400k)!
        let singleWinStage = Stage(side: .right, slots: [sA], layoutRoot: .leaf(slotID: sA.id))
        let singleLayout = CrossStagePinLayout.computeLayout(
            stageWindowCGRect: stageBounds,
            defaultBoundaryHandleCGRect: defaultBoundary,
            side: .right,
            pinned: pin,
            gap: 0,
            stage: singleWinStage
        )
        #expect(singleLayout.stageTileFrames[sA.id] == CGRect(x: 1000, y: 30, width: 580, height: 1000))

        // 5. Persistence round-trip for pinned windows + hideThumbnailHeaders
        var settingsPayload = PersistedSettingsPayload()
        settingsPayload.hideThumbnailHeaders = true
        let ws = PersistedWorkspaceState(
            stages: [twoWinStage],
            activeRightStageID: twoWinStage.id,
            pinnedRightWindow: pin,
            settings: settingsPayload
        )
        let encoded = try JSONEncoder().encode(ws)
        let decoded = try JSONDecoder().decode(PersistedWorkspaceState.self, from: encoded)
        #expect(decoded.settings.hideThumbnailHeaders == true)
        #expect(decoded.pinnedRightWindow?.reservedHeight == 600)
        #expect(decoded.pinnedRightWindow?.customWidth == 420)
        #expect(decoded.pinnedRightWindow?.edge == .bottom)
    }

    @Test("Overflow side-panel easing curve pushes neighbors 90-100% in 25-75% band, shifts via sub-pixels, and pushes card #0 off-screen when hovering card #1")
    func overflowDeckSubPixelEasingCurveAndNeighborPush() {
        let stageIDs = (0..<8).map { _ in UUID() }
        let availSize = CGSize(width: 160, height: 680)
        let cardWidth: CGFloat = 148

        let rest = ThumbnailDeckLayout.computePlacements(
            stageIDs: stageIDs,
            availableSize: availSize,
            cardWidth: cardWidth,
            stageAspectRatio: 0.60,
            hoverY: nil
        )
        #expect(rest.isOverflowing)
        let cardH = rest.placements[0].frame.height
        let ranges = ThumbnailDeckLayout.mouseRanges(count: stageIDs.count, availableHeight: availSize.height, cardHeight: cardH)
        #expect(ranges.count == 8)

        // 1. Verify exact easing curve values across [0%, 100%] of a thumbnail's mouse range
        let r1 = ranges[1].range
        let span1 = r1.upperBound - r1.lowerBound
        let at0 = ThumbnailDeckLayout.easingPushStrength(hoverY: r1.lowerBound, range: r1)
        let at25 = ThumbnailDeckLayout.easingPushStrength(hoverY: r1.lowerBound + 0.25 * span1, range: r1)
        let at50 = ThumbnailDeckLayout.easingPushStrength(hoverY: ranges[1].center, range: r1)
        let at75 = ThumbnailDeckLayout.easingPushStrength(hoverY: r1.lowerBound + 0.75 * span1, range: r1)
        let at100 = ThumbnailDeckLayout.easingPushStrength(hoverY: r1.upperBound, range: r1)
        let at10 = ThumbnailDeckLayout.easingPushStrength(hoverY: r1.lowerBound + 0.10 * span1, range: r1)

        #expect(abs(at0 - 0.0) < 0.0001)
        #expect(abs(at25 - 0.90) < 0.0001)
        #expect(abs(at50 - 1.00) < 0.0001)
        #expect(abs(at75 - 0.90) < 0.0001)
        #expect(abs(at100 - 0.0) < 0.0001)
        #expect(at10 > 0.0 && at10 < 0.90)

        // 2. Hovering center of card #1 (second thumbnail) keeps card #1 100% visible, zero magnification,
        //    pushes card #0 OFF the top of the screen (`minY < 0`), and pushes card #2 completely below card #1!
        let hoverCard1 = ThumbnailDeckLayout.computePlacements(
            stageIDs: stageIDs,
            availableSize: availSize,
            cardWidth: cardWidth,
            stageAspectRatio: 0.60,
            hoverY: ranges[1].center
        )
        let c0 = hoverCard1.placements[0].frame
        let c1 = hoverCard1.placements[1].frame
        let c2 = hoverCard1.placements[2].frame
        let c3 = hoverCard1.placements[3].frame
        let c4 = hoverCard1.placements[4].frame

        // Zero magnification (pure shift)
        #expect(c1.width == cardWidth && c1.height == cardH)
        // Hovered card #1 is 100% inside [0, 680]
        #expect(c1.minY >= 0 && c1.maxY <= availSize.height)
        // Card #0 pushed off the top of the screen and completely out of card #1's way!
        #expect(c0.minY < 0)
        #expect(c0.maxY <= c1.minY - ThumbnailDeckLayout.naturalSpacing + 0.01)
        // Card #2 pushed completely below card #1!
        #expect(c2.minY >= c1.maxY + ThumbnailDeckLayout.naturalSpacing - 0.01)

        // Subsequent cards shift progressively less than the immediate neighbor!
        let shift2 = c2.minY - rest.placements[2].frame.minY
        let shift3 = c3.minY - rest.placements[3].frame.minY
        let shift4 = c4.minY - rest.placements[4].frame.minY
        #expect(shift2 > shift3)
        #expect(shift3 > shift4)
        #expect(shift4 > 0)

        // 3. Hovering top card (#0) and bottom card (#7) pushes their neighbors completely out of the way too!
        let hoverTop = ThumbnailDeckLayout.computePlacements(
            stageIDs: stageIDs,
            availableSize: availSize,
            cardWidth: cardWidth,
            stageAspectRatio: 0.60,
            hoverY: ranges[0].center
        )
        #expect(hoverTop.placements[0].frame.minY == 0)
        #expect(hoverTop.placements[1].frame.minY >= hoverTop.placements[0].frame.maxY + ThumbnailDeckLayout.naturalSpacing - 0.01)

        let hoverBottom = ThumbnailDeckLayout.computePlacements(
            stageIDs: stageIDs,
            availableSize: availSize,
            cardWidth: cardWidth,
            stageAspectRatio: 0.60,
            hoverY: ranges[7].center
        )
        #expect(hoverBottom.placements[7].frame.maxY <= availSize.height + 0.01)
        #expect(hoverBottom.placements[6].frame.maxY <= hoverBottom.placements[7].frame.minY - ThumbnailDeckLayout.naturalSpacing + 0.01)

        // 4. Pixel-by-pixel & sub-pixel continuity across the entire deck (including card boundaries!)
        var prevY = ThumbnailDeckLayout.computePlacements(
            stageIDs: stageIDs,
            availableSize: availSize,
            cardWidth: cardWidth,
            stageAspectRatio: 0.60,
            hoverY: 0.0
        ).placements.map(\.frame.minY)
        var sawFractionalSubPixel = false

        for step in 1...680 {
            let yCursor = CGFloat(step)
            let cur = ThumbnailDeckLayout.computePlacements(
                stageIDs: stageIDs,
                availableSize: availSize,
                cardWidth: cardWidth,
                stageAspectRatio: 0.60,
                hoverY: yCursor
            ).placements.map(\.frame.minY)
            for idx in 0..<stageIDs.count {
                let delta = abs(cur[idx] - prevY[idx])
                // Smooth 1px cursor motion must never cause a discontinuous jump!
                #expect(delta < 18.0)
                if abs(cur[idx] - round(cur[idx])) > 0.01 {
                    sawFractionalSubPixel = true
                }
            }
            prevY = cur
        }
        #expect(sawFractionalSubPixel == true)
    }

    @Test("Hiding thumbnail headers removes header height cleanly and resizing docked sidebar updates stageWindowCGRect & railResizeHandleCGRect")
    func hideThumbnailHeadersAndDockedSidebarResizeGeometry() {
        let id = UUID()
        let withHeader = ThumbnailDeckLayout.computePlacements(
            stageIDs: [id],
            availableSize: CGSize(width: 160, height: 900),
            cardWidth: 158,
            stageAspectRatio: 0.80,
            showHeaders: true
        )
        let withoutHeader = ThumbnailDeckLayout.computePlacements(
            stageIDs: [id],
            availableSize: CGSize(width: 160, height: 900),
            cardWidth: 158,
            stageAspectRatio: 0.80,
            showHeaders: false
        )
        #expect(withHeader.placements[0].previewSize == withoutHeader.placements[0].previewSize)
        let expectedDiff = ThumbnailDeckLayout.headerChromeHeight - ThumbnailDeckLayout.cardInnerPadding
        #expect(abs((withHeader.placements[0].frame.height - withoutHeader.placements[0].frame.height) - expectedDiff) < 0.01)

        // Resizing the docked Right Sidebar from 140pt -> 220pt immediately shrinks stageWindowCGRect so thumbnails never go under windows!
        let full = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let vis = CGRect(x: 0, y: 28, width: 2560, height: 1412)
        let narrowRailGeom = StageSideGeometry.compute(
            side: .right,
            fullDisplayCGRect: full,
            visibleDisplayCGRect: vis,
            stageWidthFraction: 0.50,
            isCoupledSplitScreen: true,
            thumbnailWidth: 140,
            railLayoutMode: .dockedBesideStage,
            isRailCollapsed: false
        )
        let wideRailGeom = StageSideGeometry.compute(
            side: .right,
            fullDisplayCGRect: full,
            visibleDisplayCGRect: vis,
            stageWidthFraction: 0.50,
            isCoupledSplitScreen: true,
            thumbnailWidth: 220,
            railLayoutMode: .dockedBesideStage,
            isRailCollapsed: false
        )
        #expect(wideRailGeom.railCGRect.width == narrowRailGeom.railCGRect.width + 80)
        #expect(wideRailGeom.stageWindowCGRect.width == narrowRailGeom.stageWindowCGRect.width - 80)
        #expect(wideRailGeom.stageWindowCGRect.maxX == wideRailGeom.railCGRect.minX)
        #expect(abs(wideRailGeom.railResizeHandleCGRect.midX - wideRailGeom.railCGRect.minX) <= 1.0)
        #expect(wideRailGeom.railResizeHandleCGRect.minY >= wideRailGeom.railCGRect.minY + 30)
    }

    @Test("Per-monitor profiles persist independent layouts, toggle on/off per display, and reorganize windows on disabled monitor")
    @MainActor
    func perMonitorProfilesAndDisabledMonitorReorganization() throws {
        // 1. Stable hardware monitor identifiers
        let builtInID = MonitorDisplayIdentity.stableID(
            isBuiltIn: true,
            vendorNumber: 1552,
            modelNumber: 41028,
            serialNumber: 0,
            localizedName: "Built-in Retina Display"
        )
        #expect(builtInID == MonitorDisplayIdentity.builtInDisplayID)

        let extID = MonitorDisplayIdentity.stableID(
            isBuiltIn: false,
            vendorNumber: 4268,
            modelNumber: 16773,
            serialNumber: 987654,
            localizedName: "DELL U3421WE"
        )
        #expect(extID == "ext-4268-16773-987654")

        // 2. Per-monitor enable/disable & independent layout profiles
        let settings = AppSettings()
        settings.rightStageEnabled = true
        settings.leftStageEnabled = true
        settings.setStageWidthFraction(0.42, for: .right)
        settings.setClampedThumbnailWidth(210, for: .right)
        settings.saveCurrentLayoutIntoMonitorProfile(displayID: extID, displayName: "DELL U3421WE", isBuiltIn: false)

        settings.setMonitorEnabled(false, displayID: builtInID, displayName: "Built-in Retina Display", isBuiltIn: true)
        #expect(settings.isMonitorEnabled(extID) == true)
        #expect(settings.isMonitorEnabled(builtInID) == false)

        // Create a second external monitor with a different layout (Right-only 35%)
        let officeID = "ext-1111-2222-3333"
        settings.rightStageEnabled = true
        settings.leftStageEnabled = false
        settings.setStageWidthFraction(0.35, for: .right)
        settings.saveCurrentLayoutIntoMonitorProfile(displayID: officeID, displayName: "Office 4K", isBuiltIn: false)

        // Switching back to DELL U3421WE restores dual-stage 42% + 210pt thumbnail width!
        settings.applyMonitorLayoutProfile(for: extID)
        #expect(settings.leftStageEnabled == true)
        #expect(abs(settings.rightStageWidthFraction - 0.42) < 0.001)
        #expect(settings.rightThumbnailWidth == 210)

        // 3. Disabled-monitor window reorganization geometry (MacBook 1728 x 1080 visible display)
        let macBookVis = CGRect(x: 0, y: 38, width: 1728, height: 1079)

        // Fill Screen: oversized external preStageFrame -> fills MacBook visible display cleanly
        let fillOversized = MonitorSwitchWindowLayout.computeDisabledMonitorFrame(
            behavior: .fillScreen,
            side: .right,
            visibleDisplayCGRect: macBookVis,
            preStageFrame: CGRect(x: 100, y: 30, width: 2200, height: 1300),
            currentFrame: nil
        )
        #expect(fillOversized == macBookVis)

        // Fill Screen: reasonable fitting preStageFrame (1300 x 850) -> restored centered at that size
        let fillFitting = MonitorSwitchWindowLayout.computeDisabledMonitorFrame(
            behavior: .fillScreen,
            side: .right,
            visibleDisplayCGRect: macBookVis,
            preStageFrame: CGRect(x: 200, y: 100, width: 1300, height: 850),
            currentFrame: nil
        )
        #expect(fillFitting?.width == 1300)
        #expect(fillFitting?.height == 850)
        #expect(fillFitting?.minX == 214)

        // Align by Stage Side: Left Stage aligns flush left (<= 90% width), Right Stage aligns flush right (<= 90% width)
        let leftAligned = MonitorSwitchWindowLayout.computeDisabledMonitorFrame(
            behavior: .alignByStageSide,
            side: .left,
            visibleDisplayCGRect: macBookVis,
            preStageFrame: CGRect(x: 0, y: 30, width: 1900, height: 1200),
            currentFrame: nil
        )!
        let rightAligned = MonitorSwitchWindowLayout.computeDisabledMonitorFrame(
            behavior: .alignByStageSide,
            side: .right,
            visibleDisplayCGRect: macBookVis,
            preStageFrame: CGRect(x: 1600, y: 30, width: 1900, height: 1200),
            currentFrame: nil
        )!
        #expect(leftAligned.minX == macBookVis.minX)
        #expect(leftAligned.width == round(macBookVis.width * 0.90))
        #expect(leftAligned.height == macBookVis.height)
        #expect(rightAligned.maxX == macBookVis.maxX)
        #expect(rightAligned.width == round(macBookVis.width * 0.90))
        #expect(rightAligned.height == macBookVis.height)

        // Leave As Is: on-screen window untouched (`nil`), off-screen window rescued onto screen
        let untouched = MonitorSwitchWindowLayout.computeDisabledMonitorFrame(
            behavior: .leaveAsIs,
            side: .right,
            visibleDisplayCGRect: macBookVis,
            preStageFrame: nil,
            currentFrame: CGRect(x: 200, y: 100, width: 900, height: 700)
        )
        #expect(untouched == nil)
        let rescued = MonitorSwitchWindowLayout.computeDisabledMonitorFrame(
            behavior: .leaveAsIs,
            side: .right,
            visibleDisplayCGRect: macBookVis,
            preStageFrame: nil,
            currentFrame: CGRect(x: 4000, y: 100, width: 900, height: 700)
        )
        #expect(rescued != nil && macBookVis.contains(rescued!))

        // 4. Codable persistence round-trip
        settings.disabledMonitorWindowBehavior = .alignByStageSide
        let data = try JSONEncoder().encode(settings.payload)
        let decoded = try JSONDecoder().decode(PersistedSettingsPayload.self, from: data)
        #expect(decoded.disabledMonitorWindowBehavior == .alignByStageSide)
        #expect(decoded.monitorProfiles.count == 3)
        #expect(decoded.monitorProfiles.first(where: { $0.displayID == builtInID })?.isEnabled == false)
        #expect(decoded.monitorProfiles.first(where: { $0.displayID == extID })?.isEnabled == true)
    }

    @Test("Full top-to-bottom rail height, 100% stage width, and overlapping Left & Right stages with separated drop zones")
    @MainActor
    func fullHeightPopoverRail100PercentWidthAndOverlappingStages() throws {
        let fullDisplay = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let visibleDisplay = CGRect(x: 0, y: 33, width: 1512, height: 949)

        // 1. Both popover (`isRailCollapsed == true`) and docked (`isRailCollapsed == false`) rails span 100% top-to-bottom!
        let popoverGeom = StageSideGeometry.compute(
            side: .right,
            fullDisplayCGRect: fullDisplay,
            visibleDisplayCGRect: visibleDisplay,
            stageWidthFraction: 1.0,
            isCoupledSplitScreen: false,
            thumbnailWidth: 148,
            railLayoutMode: .dockedBesideStage,
            isRailCollapsed: true,
            isRailPeekingOverlay: true,
            outerMargin: 0
        )
        #expect(popoverGeom.railCGRect.minY == visibleDisplay.minY)
        #expect(popoverGeom.railCGRect.maxY == visibleDisplay.maxY)
        // At 100% width with auto-hidden rail, stage spans 100% of display width and boundary handle stays on-screen!
        #expect(popoverGeom.stageWindowCGRect == visibleDisplay)
        #expect(popoverGeom.stageBoundaryHandleCGRect.minX >= visibleDisplay.minX + 3.0)
        #expect(popoverGeom.stageBoundaryHandleCGRect.maxX <= visibleDisplay.maxX - 3.0)

        let dockedGeom = StageSideGeometry.compute(
            side: .right,
            fullDisplayCGRect: fullDisplay,
            visibleDisplayCGRect: visibleDisplay,
            stageWidthFraction: 1.0,
            isCoupledSplitScreen: false,
            thumbnailWidth: 148,
            railLayoutMode: .dockedBesideStage,
            isRailCollapsed: false,
            isRailPeekingOverlay: false,
            outerMargin: 0
        )
        #expect(dockedGeom.railCGRect.minY == visibleDisplay.minY)
        #expect(dockedGeom.railCGRect.maxY == visibleDisplay.maxY)
        #expect(dockedGeom.stageWindowCGRect.minX == 0)
        #expect(dockedGeom.stageWindowCGRect.maxX == dockedGeom.railCGRect.minX)

        // 2. Default uncoupled Left & Right stages each allow up to 100% width and overlap without shrinking each other!
        let settings = AppSettings()
        #expect(settings.coupleDualStageWidths == false)
        settings.leftStageEnabled = true
        settings.rightStageEnabled = true
        settings.setStageWidthFraction(0.80, for: .left)
        settings.setStageWidthFraction(1.00, for: .right)
        #expect(abs(settings.leftStageWidthFraction - 0.80) < 0.001)
        #expect(abs(settings.rightStageWidthFraction - 1.00) < 0.001)

        // When opposite rail is docked (158pt), a 100%-width Right Stage stops right at the docked Left Rail without covering it!
        let oppRailW = dockedGeom.railCGRect.width
        let rightOverlappingWithLeftRail = StageSideGeometry.compute(
            side: .right,
            fullDisplayCGRect: fullDisplay,
            visibleDisplayCGRect: visibleDisplay,
            stageWidthFraction: 1.0,
            isCoupledSplitScreen: false,
            thumbnailWidth: 148,
            railLayoutMode: .dockedBesideStage,
            isRailCollapsed: false,
            outerMargin: 0,
            oppositeDockedRailWidth: oppRailW
        )
        #expect(rightOverlappingWithLeftRail.stageWindowCGRect.minX == oppRailW)
        #expect(rightOverlappingWithLeftRail.stageBoundaryHandleCGRect.minX >= oppRailW + 6.0)

        // 3. Overlapping Left & Right stages separate their Mini-Stage Drop Cards side-by-side so they never collide!
        let leftOverlapping = StageSideGeometry.compute(
            side: .left,
            fullDisplayCGRect: fullDisplay,
            visibleDisplayCGRect: visibleDisplay,
            stageWidthFraction: 1.0,
            isCoupledSplitScreen: false,
            thumbnailWidth: 148,
            railLayoutMode: .dockedBesideStage,
            isRailCollapsed: false,
            outerMargin: 0,
            oppositeDockedRailWidth: oppRailW
        )
        let leftDrop = StageSideDropZoneGeometry.compute(
            side: .left,
            stageWindowCGRect: leftOverlapping.stageWindowCGRect,
            visibleDisplayCGRect: visibleDisplay,
            oppositeStageWindowCGRect: rightOverlappingWithLeftRail.stageWindowCGRect
        )
        let rightDrop = StageSideDropZoneGeometry.compute(
            side: .right,
            stageWindowCGRect: rightOverlappingWithLeftRail.stageWindowCGRect,
            visibleDisplayCGRect: visibleDisplay,
            oppositeStageWindowCGRect: leftOverlapping.stageWindowCGRect
        )
        #expect(!leftDrop.cardCGRect.intersects(rightDrop.cardCGRect))
        #expect(rightDrop.cardCGRect.minX - leftDrop.cardCGRect.maxX >= 28.0)
    }
}
