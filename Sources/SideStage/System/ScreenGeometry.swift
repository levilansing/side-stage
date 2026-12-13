import AppKit
import CoreGraphics
import Darwin
import Foundation

// MARK: - Coordinate Conversion

public enum ScreenCoordinateConverter {
    /// Height of the primary display (`screens[0]`) which defines the global origin `(0, 0)` for both Cocoa and Quartz.
    public static func primaryScreenHeight(screensHeightOverride: CGFloat? = nil) -> CGFloat {
        if let override = screensHeightOverride {
            return override
        }
        return NSScreen.screens.first?.frame.height ?? 1080.0
    }

    /// Converts an AppKit bottom-left global rect into a CoreGraphics/AX top-left global rect.
    public static func appKitToCG(_ appKitRect: CGRect, primaryHeight: CGFloat? = nil) -> CGRect {
        let h = primaryScreenHeight(screensHeightOverride: primaryHeight)
        return CGRect(
            x: appKitRect.origin.x,
            y: h - appKitRect.origin.y - appKitRect.height,
            width: appKitRect.width,
            height: appKitRect.height
        )
    }

    /// Converts a CoreGraphics/AX top-left global rect into an AppKit bottom-left global rect.
    public static func cgToAppKit(_ cgRect: CGRect, primaryHeight: CGFloat? = nil) -> CGRect {
        let h = primaryScreenHeight(screensHeightOverride: primaryHeight)
        return CGRect(
            x: cgRect.origin.x,
            y: h - cgRect.origin.y - cgRect.height,
            width: cgRect.width,
            height: cgRect.height
        )
    }

    /// Converts an AppKit `NSEvent.mouseLocation` (bottom-left global) into a CoreGraphics top-left global point.
    public static func appKitPointToCG(_ appKitPoint: CGPoint, primaryHeight: CGFloat? = nil) -> CGPoint {
        let h = primaryScreenHeight(screensHeightOverride: primaryHeight)
        return CGPoint(x: appKitPoint.x, y: h - appKitPoint.y)
    }

    /// Converts a CoreGraphics top-left global point into an AppKit bottom-left global point.
    public static func cgPointToAppKit(_ cgPoint: CGPoint, primaryHeight: CGFloat? = nil) -> CGPoint {
        let h = primaryScreenHeight(screensHeightOverride: primaryHeight)
        return CGPoint(x: cgPoint.x, y: h - cgPoint.y)
    }

    /// Converts a global CG top-left rect into local top-left SwiftUI coordinates inside an overlay panel.
    public static func globalCGToOverlayLocal(_ globalCGRect: CGRect, overlayGlobalCGRect: CGRect) -> CGRect {
        CGRect(
            x: globalCGRect.origin.x - overlayGlobalCGRect.origin.x,
            y: globalCGRect.origin.y - overlayGlobalCGRect.origin.y,
            width: globalCGRect.width,
            height: globalCGRect.height
        )
    }
}

// MARK: - Stage & Rail Screen Regions

public struct StageSideGeometry: Equatable, Sendable {
    public static let peekContainerPadding: CGFloat = 8.0

    public let side: StageSide
    public let fullDisplayCGRect: CGRect
    public let visibleDisplayCGRect: CGRect
    public let railCGRect: CGRect
    public let hiddenRailCGRect: CGRect
    public let railResizeHandleCGRect: CGRect
    public let stageWindowCGRect: CGRect
    public let stageBoundaryHandleCGRect: CGRect
    public let edgePullSensorCGRect: CGRect
    public let isRailCollapsed: Bool
    public let isRailPeekingOverlay: Bool
    public let thumbnailCardWidth: CGFloat

    public var isRailCurrentlyVisible: Bool {
        !isRailCollapsed || isRailPeekingOverlay
    }

    public var stageAspectRatio: CGFloat {
        let raw = stageWindowCGRect.width / max(1.0, stageWindowCGRect.height)
        return min(2.2, max(0.32, raw))
    }

    /// Computes a safe off-workspace corner coordinate leaving 2x2 pt inside the display edge
    /// so apps keep rendering live incoming chat updates while SkyLight `alpha = 0.0` keeps them 100% invisible.
    public func parkingOrigin(forWindowSize size: CGSize) -> CGPoint {
        switch side {
        case .right:
            return CGPoint(
                x: fullDisplayCGRect.maxX - 2.0,
                y: fullDisplayCGRect.maxY - 2.0
            )
        case .left:
            return CGPoint(
                x: fullDisplayCGRect.minX - max(40.0, size.width) + 2.0,
                y: fullDisplayCGRect.maxY - 2.0
            )
        }
    }

    public static func compute(
        side: StageSide,
        fullDisplayCGRect: CGRect,
        visibleDisplayCGRect: CGRect,
        stageWidthFraction: Double,
        isCoupledSplitScreen: Bool = false,
        thumbnailWidth: Double,
        railLayoutMode: RailLayoutMode,
        isRailCollapsed: Bool,
        isRailPeekingOverlay: Bool = false,
        edgePullRevealProgress: CGFloat = 0.0,
        outerMargin: Double = 0.0,
        oppositeDockedRailWidth: CGFloat = 0.0
    ) -> StageSideGeometry {
        let thumbW = round(CGFloat(min(AppSettings.maxThumbnailWidth, max(AppSettings.minThumbnailWidth, thumbnailWidth))))
        let expandedCardW = thumbW + ThumbnailDeckLayout.cardInnerPadding * 2.0
        // When docked: 0pt outer padding (edge-to-edge).
        // When hidden & popped up on hover (`isRailCollapsed`): widen panel by `peekContainerPadding * 2`
        // so there is crisp horizontal padding around thumbnails while spanning 100% top-to-bottom!
        let extraPeekPad = isRailCollapsed ? Self.peekContainerPadding : 0.0
        let railW = expandedCardW + extraPeekPad * 2.0
        let margin = CGFloat(max(0.0, outerMargin))
        let oppRailClearance = max(0.0, oppositeDockedRailWidth)

        // Rail visibility: docked (!isRailCollapsed), peeking via screen-edge push (isRailPeekingOverlay), or mid-drag pull
        let effectiveReveal: CGFloat
        if !isRailCollapsed || isRailPeekingOverlay {
            effectiveReveal = 1.0
        } else {
            effectiveReveal = min(1.0, max(0.0, edgePullRevealProgress))
        }

        // Full top-to-bottom height in both docked and popover modes (zero vertical gap at top or bottom!)
        let railHeight = max(180.0, visibleDisplayCGRect.height)
        let railY = visibleDisplayCGRect.minY

        let dockedRailX: CGFloat
        let hiddenRailX: CGFloat
        switch side {
        case .right:
            dockedRailX = visibleDisplayCGRect.maxX - railW
            hiddenRailX = visibleDisplayCGRect.maxX + 6.0
        case .left:
            dockedRailX = visibleDisplayCGRect.minX
            hiddenRailX = visibleDisplayCGRect.minX - railW - 6.0
        }
        let currentRailX = hiddenRailX + (dockedRailX - hiddenRailX) * effectiveReveal
        let railRect = CGRect(x: round(currentRailX), y: round(railY), width: round(railW), height: round(railHeight))
        let tuckedRailRect = CGRect(x: round(hiddenRailX), y: round(railY), width: round(railW), height: round(railHeight))

        // Stage Window Area:
        // Note: When `isRailCollapsed == true` and `isRailPeekingOverlay == true`, `reserveRailSpace` stays FALSE
        // so touching the screen edge pops up the sidebar as a floating overlay WITHOUT resizing your stage windows!
        let reserveRailSpace = (railLayoutMode == .dockedBesideStage) && !isRailCollapsed

        let stageWindowY = round(visibleDisplayCGRect.minY + margin)
        let stageWindowHeight = max(220.0, round(visibleDisplayCGRect.height - margin * 2.0))

        let stageMinX: CGFloat
        let stageMaxX: CGFloat

        switch side {
        case .left:
            let outerLeft = reserveRailSpace ? (dockedRailX + railW) : (visibleDisplayCGRect.minX + margin)
            let maxAllowedRight = visibleDisplayCGRect.maxX - max(margin, oppRailClearance)
            let seamX = round(visibleDisplayCGRect.minX + visibleDisplayCGRect.width * CGFloat(stageWidthFraction))
            let rawInnerRight = isCoupledSplitScreen ? (seamX - floor(margin * 0.5)) : (seamX - margin)
            let innerRight = min(maxAllowedRight, rawInnerRight)
            stageMinX = round(outerLeft)
            stageMaxX = max(stageMinX + 220.0, round(innerRight))

        case .right:
            let outerRight = reserveRailSpace ? dockedRailX : (visibleDisplayCGRect.maxX - margin)
            let minAllowedLeft = visibleDisplayCGRect.minX + max(margin, oppRailClearance)
            // Use exact complementary pixel seam `(1.0 - stageWidthFraction)` so coupled Left & Right stages touch with 0px gap!
            let seamX = round(visibleDisplayCGRect.minX + visibleDisplayCGRect.width * CGFloat(1.0 - stageWidthFraction))
            let rawInnerLeft = isCoupledSplitScreen ? (seamX + ceil(margin * 0.5)) : (seamX + margin)
            let innerLeft = max(minAllowedLeft, rawInnerLeft)
            stageMaxX = round(outerRight)
            stageMinX = min(stageMaxX - 220.0, round(innerLeft))
        }

        let stageRect = CGRect(
            x: stageMinX,
            y: stageWindowY,
            width: max(220.0, stageMaxX - stageMinX),
            height: stageWindowHeight
        )

        // Stage Inner Boundary Resize Handle (12pt interactive strip on the stage's inner seam, clamped inside display
        // and clear of any opposite docked sidebar handle or far-edge pull strip so 100%-width stages stay draggable!)
        let handleW: CGFloat = 12.0
        let rawBoundaryX: CGFloat = (side == .right)
            ? (stageRect.minX - handleW * 0.5)
            : (stageRect.maxX - handleW * 0.5)
        let minBoundaryX: CGFloat = (side == .right && oppRailClearance > 0)
            ? (visibleDisplayCGRect.minX + oppRailClearance + 6.0)
            : (visibleDisplayCGRect.minX + 3.0)
        let maxBoundaryX: CGFloat = (side == .left && oppRailClearance > 0)
            ? (visibleDisplayCGRect.maxX - oppRailClearance - handleW - 6.0)
            : (visibleDisplayCGRect.maxX - handleW - 3.0)
        let boundaryX = min(max(minBoundaryX, rawBoundaryX), max(minBoundaryX, maxBoundaryX))
        let boundaryHandleRect = CGRect(
            x: round(boundaryX),
            y: stageRect.minY + 6.0,
            width: handleW,
            height: max(80.0, stageRect.height - 12.0)
        )

        // Thumbnail Sidebar Inner Resize Handle (12pt strip on the rail's inner seam, below the top control bar)
        let railHandleX: CGFloat = (side == .right)
            ? (railRect.minX - handleW * 0.5)
            : (railRect.maxX - handleW * 0.5)
        let railResizeRect = CGRect(
            x: round(railHandleX),
            y: railRect.minY + 34.0,
            width: handleW,
            height: max(80.0, railRect.height - 40.0)
        )

        // Far-Edge Pull Sensor (4pt strip right on the outermost screen edge)
        let sensorW: CGFloat = 4.0
        let sensorX: CGFloat = (side == .right)
            ? (fullDisplayCGRect.maxX - sensorW)
            : fullDisplayCGRect.minX
        let edgeSensorRect = CGRect(
            x: sensorX,
            y: visibleDisplayCGRect.minY + 28.0,
            width: sensorW,
            height: max(120.0, visibleDisplayCGRect.height - 56.0)
        )

        return StageSideGeometry(
            side: side,
            fullDisplayCGRect: fullDisplayCGRect,
            visibleDisplayCGRect: visibleDisplayCGRect,
            railCGRect: railRect,
            hiddenRailCGRect: tuckedRailRect,
            railResizeHandleCGRect: railResizeRect,
            stageWindowCGRect: stageRect,
            stageBoundaryHandleCGRect: boundaryHandleRect,
            edgePullSensorCGRect: edgeSensorRect,
            isRailCollapsed: isRailCollapsed,
            isRailPeekingOverlay: isRailPeekingOverlay,
            thumbnailCardWidth: expandedCardW
        )
    }
}

// MARK: - Per-Stage Centered Mini-Stage Drop Zone Geometry

public struct StageSideDropZoneGeometry: Equatable, Identifiable, Sendable {
    public static let cardWidth: CGFloat = 276.0
    public static let cardHeight: CGFloat = 314.0
    public static let squareCanvasSize: CGFloat = 252.0
    /// Generous transparent padding around the glass card so the radius-18 drop shadow is NEVER clipped by panel edges!
    public static let shadowBleedPadding: CGFloat = 48.0

    public let side: StageSide
    public let panelGlobalCGRect: CGRect
    public let cardCGRect: CGRect
    public let newStageButtonCGRect: CGRect
    public let squareCanvasCGRect: CGRect

    public var id: String { side.rawValue }

    /// Centers this side's drop box directly over `stageWindowCGRect` (clamped inside `visibleDisplayCGRect`).
    /// When both Left & Right stages are active and overlap such that their centers are closer than `cardWidth + 28pt`,
    /// separates the two drop cards symmetrically side-by-side so neither drop card occludes the other!
    public static func compute(
        side: StageSide,
        stageWindowCGRect: CGRect,
        visibleDisplayCGRect: CGRect,
        oppositeStageWindowCGRect: CGRect? = nil
    ) -> StageSideDropZoneGeometry {
        let bleed = shadowBleedPadding
        let minCardX = visibleDisplayCGRect.minX + 16.0
        let maxCardX = max(minCardX, visibleDisplayCGRect.maxX - cardWidth - 16.0)
        let minCardY = visibleDisplayCGRect.minY + 16.0
        let maxCardY = max(minCardY, visibleDisplayCGRect.maxY - cardHeight - 16.0)

        let resolvedCenterX: CGFloat
        if let oppRect = oppositeStageWindowCGRect {
            let leftRect = (side == .left) ? stageWindowCGRect : oppRect
            let rightRect = (side == .right) ? stageWindowCGRect : oppRect
            let minCenterSeparation = cardWidth + 28.0
            if rightRect.midX - leftRect.midX < minCenterSeparation {
                let rawSharedMidX = (leftRect.midX + rightRect.midX) * 0.5
                let minSharedMidX = visibleDisplayCGRect.minX + 16.0 + cardWidth * 0.5 + minCenterSeparation * 0.5
                let maxSharedMidX = max(minSharedMidX, visibleDisplayCGRect.maxX - 16.0 - cardWidth * 0.5 - minCenterSeparation * 0.5)
                let sharedMidX = min(maxSharedMidX, max(minSharedMidX, rawSharedMidX))
                resolvedCenterX = (side == .left)
                    ? (sharedMidX - minCenterSeparation * 0.5)
                    : (sharedMidX + minCenterSeparation * 0.5)
            } else {
                resolvedCenterX = stageWindowCGRect.midX
            }
        } else {
            resolvedCenterX = stageWindowCGRect.midX
        }

        let cardX = min(maxCardX, max(minCardX, round(resolvedCenterX - cardWidth * 0.5)))
        let cardY = min(maxCardY, max(minCardY, round(stageWindowCGRect.midY - cardHeight * 0.5)))
        let cardRect = CGRect(x: cardX, y: cardY, width: cardWidth, height: cardHeight)

        let panelRect = CGRect(
            x: cardRect.minX - bleed,
            y: cardRect.minY - bleed,
            width: cardWidth + bleed * 2.0,
            height: cardHeight + bleed * 2.0
        )

        let newBtnRect = CGRect(
            x: cardRect.maxX - 118.0,
            y: cardRect.minY + 12.0,
            width: 106.0,
            height: 28.0
        )

        let squareRect = CGRect(
            x: cardRect.minX + round((cardWidth - squareCanvasSize) * 0.5),
            y: cardRect.minY + 50.0,
            width: squareCanvasSize,
            height: squareCanvasSize
        )

        return StageSideDropZoneGeometry(
            side: side,
            panelGlobalCGRect: panelRect,
            cardCGRect: cardRect,
            newStageButtonCGRect: newBtnRect,
            squareCanvasCGRect: squareRect
        )
    }
}

// MARK: - Thumbnail Deck Stacking & Hover Fan Math (Edge-to-Edge Previews)

public struct ThumbnailCardPlacement: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let index: Int
    public let frame: CGRect
    public let previewSize: CGSize
    public let zIndex: Double
    public let isStackedOverflow: Bool
    public let stackDepthShadowOpacity: Double
}

public enum ThumbnailDeckLayout {
    public static let headerChromeHeight: CGFloat = 26.0
    public static let cardInnerPadding: CGFloat = 5.0 // Expanded glass wrapper around the current-size thumbnail!
    public static let naturalSpacing: CGFloat = 7.0
    /// Exponential decay factor for thumbnails beyond the immediate neighbor (`|i - k| >= 2`).
    public static let outerNeighborDecay: CGFloat = 0.60

    public static func effectiveTopChromeHeight(showHeaders: Bool) -> CGFloat {
        showHeaders ? headerChromeHeight : cardInnerPadding
    }

    /// Computes each thumbnail's mouse vertical range `[rangeStart, rangeEnd]` and `center` inside `availableHeight`
    /// when `count >= 2` thumbnails of height `cardHeight` overflow `availableHeight`.
    public static func mouseRanges(
        count: Int,
        availableHeight: CGFloat,
        cardHeight: CGFloat
    ) -> [(range: ClosedRange<CGFloat>, center: CGFloat)] {
        guard count > 0 else { return [] }
        let safeH = max(1.0, availableHeight)
        if count == 1 {
            return [(0.0...safeH, safeH * 0.5)]
        }

        let restStride = max(8.0, (safeH - cardHeight) / CGFloat(count - 1))
        var result: [(range: ClosedRange<CGFloat>, center: CGFloat)] = []
        result.reserveCapacity(count)

        for idx in 0..<count {
            let start = min(safeH, CGFloat(idx) * restStride)
            let end: CGFloat = (idx == count - 1)
                ? safeH
                : min(safeH, CGFloat(idx + 1) * restStride)
            let safeEnd = max(start + 1.0, end)
            result.append((start...safeEnd, (start + safeEnd) * 0.5))
        }
        return result
    }

    /// Evaluates the Dock-like pure-shift easing curve for a cursor at `hoverY` inside `range`:
    /// - In `[25%, 75%]` around `center` (`u in 0.25...0.75`): smoothly eases from `0.90` (`90%`) at `25%`/`75%`
    ///   up to `1.00` (`100%`) at `50%` (`center`) with zero slope at both `25%`, `50%`, and `75%`.
    /// - Outside `[25%, 75%]` (`u in 0.0..<0.25` and `u in 0.75...1.0`): smoothly falls off (`C^1` continuous) from `0.90` to `0.0`.
    public static func easingPushStrength(hoverY: CGFloat, range: ClosedRange<CGFloat>) -> CGFloat {
        let span = max(1.0, range.upperBound - range.lowerBound)
        let u = min(1.0, max(0.0, (hoverY - range.lowerBound) / span))
        if u >= 0.25 && u <= 0.75 {
            let centerDist = abs(u - 0.5) / 0.25 // 0.0 at 50% center, 1.0 at 25% & 75%
            let bell = 0.5 * (1.0 + cos(.pi * centerDist))
            return 0.90 + 0.10 * bell
        } else if u < 0.25 {
            let t = u / 0.25 // 0.0 at 0%, 1.0 at 25%
            return 0.90 * (0.5 - 0.5 * cos(.pi * t))
        } else {
            let t = (1.0 - u) / 0.25 // 1.0 at 75%, 0.0 at 100%
            return 0.90 * (0.5 - 0.5 * cos(.pi * t))
        }
    }

    private static func smoothMax(_ a: CGFloat, _ b: CGFloat, smoothness: CGFloat = 4.0) -> CGFloat {
        0.5 * (a + b + hypot(a - b, smoothness))
    }

    private static func smoothMin(_ a: CGFloat, _ b: CGFloat, smoothness: CGFloat = 4.0) -> CGFloat {
        0.5 * (a + b - hypot(a - b, smoothness))
    }

    public static func computePlacements(
        stageIDs: [UUID],
        availableSize: CGSize,
        cardWidth: CGFloat,
        stageAspectRatio: CGFloat,
        hoveredIndex: Int? = nil,
        hoverY: CGFloat? = nil,
        showHeaders: Bool = true
    ) -> (placements: [ThumbnailCardPlacement], totalContentHeight: CGFloat, isOverflowing: Bool) {
        guard !stageIDs.isEmpty else {
            return ([], 0, false)
        }

        let topChrome = effectiveTopChromeHeight(showHeaders: showHeaders)
        let clampedAspect = min(2.2, max(0.32, stageAspectRatio))
        let previewW = max(56.0, cardWidth - cardInnerPadding * 2.0)
        let idealPreviewH = round(previewW / clampedAspect)
        let maxSingleCardH = max(110.0, min(360.0, availableSize.height * 0.58))
        let cardH = min(maxSingleCardH, idealPreviewH + topChrome + cardInnerPadding)
        let actualPreviewH = max(48.0, cardH - topChrome - cardInnerPadding)
        let previewSize = CGSize(width: previewW, height: actualPreviewH)

        let count = stageIDs.count
        let naturalTotal = CGFloat(count) * cardH + CGFloat(max(0, count - 1)) * naturalSpacing
        let xOrigin = max(0.0, round((availableSize.width - cardWidth) * 0.5))

        if naturalTotal <= availableSize.height || count == 1 {
            let items = stageIDs.enumerated().map { idx, id in
                let y = CGFloat(idx) * (cardH + naturalSpacing)
                return ThumbnailCardPlacement(
                    id: id,
                    index: idx,
                    frame: CGRect(x: xOrigin, y: round(y), width: cardWidth, height: cardH),
                    previewSize: previewSize,
                    zIndex: Double(idx),
                    isStackedOverflow: false,
                    stackDepthShadowOpacity: 0.16
                )
            }
            return (items, naturalTotal, false)
        }

        // Overflow Deck Mode:
        // Base rest positions span `[0, availableSize.height - cardH]` evenly so every card's rest anchor
        // is 100% inside the visible deck height `[0, availableSize.height]`.
        let safeAvailH = max(cardH + 8.0, availableSize.height)
        let restStride = max(8.0, (safeAvailH - cardH) / CGFloat(max(1, count - 1)))
        let restY: [CGFloat] = (0..<count).map { idx in
            min(safeAvailH - cardH, max(0.0, CGFloat(idx) * restStride))
        }
        let ranges = mouseRanges(count: count, availableHeight: safeAvailH, cardHeight: cardH)

        // Support both continuous sub-pixel `hoverY` tracking and legacy `hoveredIndex` callers
        let resolvedHoverY: CGFloat? = {
            if let explicitY = hoverY {
                return min(safeAvailH, max(0.0, explicitY))
            }
            if let hIdx = hoveredIndex, hIdx >= 0 && hIdx < ranges.count {
                return ranges[hIdx].center
            }
            return nil
        }()

        func singleFocalPositions(focalIdx: Int, strength: CGFloat) -> [CGFloat] {
            var y = restY
            let fullClearStep = cardH + naturalSpacing
            let neededExtra = max(0.0, fullClearStep - restStride)
            let minPeek = min(14.0, restStride * 0.45)

            y[focalIdx] = restY[focalIdx]

            if focalIdx > 0 {
                let immediateAboveIdx = focalIdx - 1
                y[immediateAboveIdx] = restY[immediateAboveIdx] - neededExtra * strength
                if focalIdx >= 2 {
                    for idx in stride(from: focalIdx - 2, through: 0, by: -1) {
                        let dist = focalIdx - idx
                        let decayedShift = neededExtra * strength * pow(outerNeighborDecay, CGFloat(dist - 1))
                        let rawY = restY[idx] - decayedShift
                        y[idx] = smoothMin(rawY, y[idx + 1] - minPeek)
                    }
                }
            }

            if focalIdx < count - 1 {
                let immediateBelowIdx = focalIdx + 1
                y[immediateBelowIdx] = restY[immediateBelowIdx] + neededExtra * strength
                if focalIdx + 2 < count {
                    for idx in (focalIdx + 2)..<count {
                        let dist = idx - focalIdx
                        let decayedShift = neededExtra * strength * pow(outerNeighborDecay, CGFloat(dist - 1))
                        let rawY = restY[idx] + decayedShift
                        y[idx] = smoothMax(rawY, y[idx - 1] + minPeek)
                    }
                }
            }
            return y
        }

        var computedY = restY
        var activeFocalFloat: Double?

        if let cursorY = resolvedHoverY {
            var focalIdx = count - 1
            for idx in 0..<count {
                if cursorY <= ranges[idx].range.upperBound || idx == count - 1 {
                    focalIdx = idx
                    break
                }
            }

            let curRange = ranges[focalIdx].range
            let curSpan = max(1.0, curRange.upperBound - curRange.lowerBound)
            let u = min(1.0, max(0.0, (cursorY - curRange.lowerBound) / curSpan))

            if u >= 0.25 && u <= 0.75 {
                // Inside [25%, 75%] center band -> pure 90%..100%..90% push on `focalIdx`!
                let strength = easingPushStrength(hoverY: cursorY, range: curRange)
                computedY = singleFocalPositions(focalIdx: focalIdx, strength: strength)
                activeFocalFloat = Double(focalIdx)
            } else if u < 0.25 {
                if focalIdx == 0 {
                    // Top outer edge of first thumbnail: ease smoothly up to 90% at 25%
                    let t = u / 0.25
                    let strength = 0.45 + 0.45 * (0.5 - 0.5 * cos(.pi * t))
                    computedY = singleFocalPositions(focalIdx: 0, strength: strength)
                    activeFocalFloat = 0.0
                } else {
                    // Dock-style cross-blend across [75% of (focalIdx - 1) ... 25% of focalIdx]
                    let prevRange = ranges[focalIdx - 1].range
                    let prevP75 = prevRange.lowerBound + 0.75 * (prevRange.upperBound - prevRange.lowerBound)
                    let curP25 = curRange.lowerBound + 0.25 * curSpan
                    let t = min(1.0, max(0.0, (cursorY - prevP75) / max(1.0, curP25 - prevP75)))
                    let blend = 0.5 - 0.5 * cos(.pi * t)
                    let yPrev = singleFocalPositions(focalIdx: focalIdx - 1, strength: 0.90)
                    let yCur = singleFocalPositions(focalIdx: focalIdx, strength: 0.90)
                    computedY = (0..<count).map { i in yPrev[i] * (1.0 - blend) + yCur[i] * blend }
                    activeFocalFloat = Double(focalIdx - 1) + Double(blend)
                }
            } else {
                if focalIdx == count - 1 {
                    // Bottom outer edge of last thumbnail: ease smoothly from 90% at 75%
                    let t = (1.0 - u) / 0.25
                    let strength = 0.45 + 0.45 * (0.5 - 0.5 * cos(.pi * t))
                    computedY = singleFocalPositions(focalIdx: count - 1, strength: strength)
                    activeFocalFloat = Double(count - 1)
                } else {
                    // Dock-style cross-blend across [75% of focalIdx ... 25% of (focalIdx + 1)]
                    let nextRange = ranges[focalIdx + 1].range
                    let curP75 = curRange.lowerBound + 0.75 * curSpan
                    let nextP25 = nextRange.lowerBound + 0.25 * (nextRange.upperBound - nextRange.lowerBound)
                    let t = min(1.0, max(0.0, (cursorY - curP75) / max(1.0, nextP25 - curP75)))
                    let blend = 0.5 - 0.5 * cos(.pi * t)
                    let yCur = singleFocalPositions(focalIdx: focalIdx, strength: 0.90)
                    let yNext = singleFocalPositions(focalIdx: focalIdx + 1, strength: 0.90)
                    computedY = (0..<count).map { i in yCur[i] * (1.0 - blend) + yNext[i] * blend }
                    activeFocalFloat = Double(focalIdx) + Double(blend)
                }
            }
        }

        var placements: [ThumbnailCardPlacement] = []
        placements.reserveCapacity(count)

        for (idx, id) in stageIDs.enumerated() {
            // Preserve exact sub-pixel `CGFloat` y during hover so pixel-by-pixel mouse motion shifts cards smoothly!
            let finalY = (resolvedHoverY != nil) ? computedY[idx] : round(computedY[idx])
            let z: Double
            if let fPos = activeFocalFloat {
                z = 1000.0 - abs(Double(idx) - fPos) * 10.0
            } else {
                z = Double(idx)
            }
            placements.append(
                ThumbnailCardPlacement(
                    id: id,
                    index: idx,
                    frame: CGRect(x: xOrigin, y: finalY, width: cardWidth, height: cardH),
                    previewSize: previewSize,
                    zIndex: z,
                    isStackedOverflow: true,
                    stackDepthShadowOpacity: 0.28
                )
            )
        }

        let contentHeight = max(availableSize.height, (placements.last?.frame.maxY ?? availableSize.height))
        return (placements, contentHeight, true)
    }
}

// MARK: - Cross-Stage Pinned Window Split & L-Complement Layout Math

public struct CrossStageResolvedLayout: Equatable, Sendable {
    public let pinnedWindowRect: CGRect?
    public let pinnedDividers: [PinnedDividerGeometry]
    public let primaryRemainingStageRect: CGRect
    public let effectiveStageBoundaryHandleCGRect: CGRect
    public let stageTileFrames: [UUID: CGRect]
    public let stageSplitDividers: [SplitDividerGeometry]
}

public enum CrossStagePinLayout {
    public static let minPinnedHeight: CGFloat = 150.0
    public static let minRemainingStageHeight: CGFloat = 160.0
    public static let minPinnedCustomWidth: CGFloat = 220.0
    public static let minSidePocketWidth: CGFloat = 220.0
    public static let fullWidthSnapThreshold: CGFloat = 36.0

    /// Default height when pinning a window across all stages: `max(windowCurrentHeight, 0.5 * stageHeight)`,
    /// safely clamped so stage windows always retain usable space.
    public static func defaultPinnedHeight(
        windowHeight: CGFloat,
        stageHeight: CGFloat,
        isAlreadyFullStageWindow: Bool = false,
        gap: CGFloat = 0.0
    ) -> CGFloat {
        let halfStage = round(stageHeight * 0.5)
        let candidateWinH = isAlreadyFullStageWindow ? halfStage : windowHeight
        let raw = max(candidateWinH, halfStage)
        let minH = min(minPinnedHeight, round(stageHeight * 0.22))
        let maxReserve = max(minH, round(stageHeight - gap - max(180.0, stageHeight * 0.20)))
        return min(maxReserve, max(minH, round(raw)))
    }

    public static func clampedPinnedHeight(
        _ rawHeight: CGFloat,
        stageHeight: CGFloat,
        gap: CGFloat
    ) -> CGFloat {
        let minH = min(minPinnedHeight, round(stageHeight * 0.16))
        let maxH = max(minH, round(stageHeight - gap - max(minRemainingStageHeight, stageHeight * 0.16)))
        return min(maxH, max(minH, round(rawHeight)))
    }

    /// Returns `nil` when the pinned window spans the full stage width (`>= stageWidth - fullWidthSnapThreshold`),
    /// or the clamped custom width when narrowed horizontally so stage windows can wrap beside it.
    public static func clampedPinnedCustomWidth(
        _ rawWidth: CGFloat?,
        stageWidth: CGFloat,
        gap: CGFloat
    ) -> CGFloat? {
        guard let raw = rawWidth else { return nil }
        if raw >= stageWidth - fullWidthSnapThreshold {
            return nil
        }
        let minW = min(minPinnedCustomWidth, round(stageWidth * 0.24))
        let minPocket = min(minSidePocketWidth, round(stageWidth * 0.24))
        let maxW = stageWidth - gap - minPocket
        guard maxW > minW + 8.0 else {
            return nil
        }
        return min(round(maxW), max(minW, round(raw)))
    }

    /// Computes proposed `(pinnedRect, remainingStageRect)` for the live drag-to-top/bottom recommendation overlay.
    public static func computePreviewRects(
        edge: PinnedStageEdge,
        windowCurrentHeight: CGFloat,
        isAlreadyFullStageWindow: Bool,
        stageWindowCGRect: CGRect,
        gap: CGFloat
    ) -> (pinnedRect: CGRect, remainingStageRect: CGRect) {
        let pinH = defaultPinnedHeight(
            windowHeight: windowCurrentHeight,
            stageHeight: stageWindowCGRect.height,
            isAlreadyFullStageWindow: isAlreadyFullStageWindow,
            gap: gap
        )
        let remH = max(80.0, stageWindowCGRect.height - pinH - gap)
        switch edge {
        case .top:
            let pinRect = CGRect(
                x: stageWindowCGRect.minX,
                y: stageWindowCGRect.minY,
                width: stageWindowCGRect.width,
                height: pinH
            )
            let remRect = CGRect(
                x: stageWindowCGRect.minX,
                y: pinRect.maxY + gap,
                width: stageWindowCGRect.width,
                height: remH
            )
            return (pinRect, remRect)

        case .bottom:
            let remRect = CGRect(
                x: stageWindowCGRect.minX,
                y: stageWindowCGRect.minY,
                width: stageWindowCGRect.width,
                height: remH
            )
            let pinRect = CGRect(
                x: stageWindowCGRect.minX,
                y: stageWindowCGRect.maxY - pinH,
                width: stageWindowCGRect.width,
                height: pinH
            )
            return (pinRect, remRect)
        }
    }

    private static func prunedLayoutTree(
        _ node: StageLayoutNode,
        activeFilter: Set<UUID>?
    ) -> StageLayoutNode? {
        guard let filter = activeFilter else { return node }
        switch node {
        case .leaf(let slotID):
            return filter.contains(slotID) ? node : nil
        case .split(let id, let axis, let ratio, let first, let second):
            let f = prunedLayoutTree(first, activeFilter: filter)
            let s = prunedLayoutTree(second, activeFilter: filter)
            switch (f, s) {
            case (nil, nil): return nil
            case (let onlyF?, nil): return onlyF
            case (nil, let onlyS?): return onlyS
            case (let pf?, let ps?): return .split(id: id, axis: axis, ratio: ratio, first: pf, second: ps)
            }
        }
    }

    /// Resolves the pinned window rect, vertical + horizontal pinned seam dividers, and all stage window rects
    /// reorganized around the pinned window.
    public static func computeLayout(
        stageWindowCGRect: CGRect,
        defaultBoundaryHandleCGRect: CGRect,
        side: StageSide,
        pinned: CrossStagePinnedWindow?,
        gap: CGFloat,
        stage: Stage?,
        activeSlotFilter: Set<UUID>? = nil,
        requireLiveConnectedPin: Bool = true
    ) -> CrossStageResolvedLayout {
        let resolvedFilter = activeSlotFilter ?? stage.map { Set($0.liveSlots.map(\.id)) }

        guard let pin = pinned, (!requireLiveConnectedPin || pin.isLiveActiveOnDesktop) else {
            let (tiles, divs) = stage?.layoutRoot?.computeFrames(
                in: stageWindowCGRect,
                gap: gap,
                activeSlotFilter: resolvedFilter
            ) ?? ([:], [])
            return CrossStageResolvedLayout(
                pinnedWindowRect: nil,
                pinnedDividers: [],
                primaryRemainingStageRect: stageWindowCGRect,
                effectiveStageBoundaryHandleCGRect: defaultBoundaryHandleCGRect,
                stageTileFrames: tiles,
                stageSplitDividers: divs
            )
        }

        let B = stageWindowCGRect
        let pinH = clampedPinnedHeight(CGFloat(pin.reservedHeight), stageHeight: B.height, gap: gap)
        let customW = clampedPinnedCustomWidth(pin.customWidth.map { CGFloat($0) }, stageWidth: B.width, gap: gap)
        let pinW = customW ?? B.width

        let pinY: CGFloat = (pin.edge == .top) ? B.minY : (B.maxY - pinH)
        let pinX: CGFloat = {
            guard customW != nil else { return B.minX }
            switch pin.horizontalAlignment {
            case .leading: return B.minX
            case .trailing: return B.maxX - pinW
            }
        }()
        let pinnedRect = CGRect(x: round(pinX), y: round(pinY), width: round(pinW), height: round(pinH))

        let bandY: CGFloat = (pin.edge == .top) ? (pinnedRect.maxY + gap) : B.minY
        let bandH: CGFloat = max(80.0, B.height - pinH - gap)
        let horizontalBandRect = CGRect(x: B.minX, y: round(bandY), width: B.width, height: round(bandH))

        // Interactive Pinned Window Seam Dividers (Vertical height + Horizontal width!)
        let handleThickness: CGFloat = max(12.0, gap + 8.0)
        let hSeamCenterY: CGFloat = (pin.edge == .top)
            ? (pinnedRect.maxY + gap * 0.5)
            : (pinnedRect.minY - gap * 0.5)
        let vHeightDivider = PinnedDividerGeometry(
            side: side,
            axis: .verticalHeight,
            stageBounds: B,
            handleFrame: CGRect(
                x: pinnedRect.minX + 8.0,
                y: round(hSeamCenterY - handleThickness * 0.5),
                width: max(40.0, pinnedRect.width - 16.0),
                height: handleThickness
            )
        )

        let vSeamCenterX: CGFloat = {
            if customW != nil {
                return (pin.horizontalAlignment == .leading)
                    ? (pinnedRect.maxX + gap * 0.5)
                    : (pinnedRect.minX - gap * 0.5)
            } else {
                // When full-width, place the pinned window's horizontal resize handle on its inward stage edge!
                return (side == .right) ? pinnedRect.minX : pinnedRect.maxX
            }
        }()
        let hWidthDivider = PinnedDividerGeometry(
            side: side,
            axis: .horizontalWidth,
            stageBounds: B,
            handleFrame: CGRect(
                x: round(vSeamCenterX - handleThickness * 0.5),
                y: pinnedRect.minY + 10.0,
                width: handleThickness,
                height: max(40.0, pinnedRect.height - 20.0)
            )
        )

        // Trim `stageBoundaryHandleCGRect` away from `pinnedRect`'s inward edge when `pinnedRect` touches that edge
        // so dragging the pinned window's horizontal edge resizes ONLY the pinned window, while dragging the rest
        // of the stage boundary resizes the entire stage!
        let pinTouchesStageBoundary: Bool = {
            guard customW != nil else { return true }
            return (side == .right && pin.horizontalAlignment == .leading)
                || (side == .left && pin.horizontalAlignment == .trailing)
        }()
        let trimmedBoundaryRect: CGRect = {
            guard pinTouchesStageBoundary else { return defaultBoundaryHandleCGRect }
            return CGRect(
                x: defaultBoundaryHandleCGRect.minX,
                y: horizontalBandRect.minY + 6.0,
                width: defaultBoundaryHandleCGRect.width,
                height: max(60.0, horizontalBandRect.height - 12.0)
            )
        }()

        // Arrange `stage` windows around `pinnedRect`
        guard let stage, let rawRoot = stage.layoutRoot,
              let prunedRoot = prunedLayoutTree(rawRoot, activeFilter: resolvedFilter) else {
            let bestEmpty = bestSingleWindowRegion(
                stageBounds: B,
                pinnedRect: pinnedRect,
                horizontalBandRect: horizontalBandRect,
                customW: customW,
                alignment: pin.horizontalAlignment,
                gap: gap
            )
            return CrossStageResolvedLayout(
                pinnedWindowRect: pinnedRect,
                pinnedDividers: [vHeightDivider, hWidthDivider],
                primaryRemainingStageRect: bestEmpty,
                effectiveStageBoundaryHandleCGRect: trimmedBoundaryRect,
                stageTileFrames: [:],
                stageSplitDividers: []
            )
        }

        // Full-width pinned window -> stage windows tile cleanly in `horizontalBandRect`
        guard customW != nil else {
            let (tiles, divs) = prunedRoot.computeFrames(in: horizontalBandRect, gap: gap)
            return CrossStageResolvedLayout(
                pinnedWindowRect: pinnedRect,
                pinnedDividers: [vHeightDivider, hWidthDivider],
                primaryRemainingStageRect: horizontalBandRect,
                effectiveStageBoundaryHandleCGRect: trimmedBoundaryRect,
                stageTileFrames: tiles,
                stageSplitDividers: divs
            )
        }

        // Narrowed pinned window -> L-shaped workspace complement around `pinnedRect`!
        let pocketX: CGFloat = (pin.horizontalAlignment == .leading) ? (pinnedRect.maxX + gap) : B.minX
        let pocketW: CGFloat = max(80.0, B.width - pinW - gap)
        let besidePinPocket = CGRect(x: round(pocketX), y: pinnedRect.minY, width: round(pocketW), height: pinnedRect.height)
        let fullSideColumn = CGRect(x: round(pocketX), y: B.minY, width: round(pocketW), height: B.height)
        let aboveOrBelowPinPocket = CGRect(x: pinnedRect.minX, y: horizontalBandRect.minY, width: pinnedRect.width, height: horizontalBandRect.height)

        switch prunedRoot {
        case .leaf(let singleSlotID):
            let singleRect = (fullSideColumn.width * fullSideColumn.height > horizontalBandRect.width * horizontalBandRect.height)
                ? fullSideColumn
                : horizontalBandRect
            return CrossStageResolvedLayout(
                pinnedWindowRect: pinnedRect,
                pinnedDividers: [vHeightDivider, hWidthDivider],
                primaryRemainingStageRect: singleRect,
                effectiveStageBoundaryHandleCGRect: trimmedBoundaryRect,
                stageTileFrames: [singleSlotID: singleRect],
                stageSplitDividers: []
            )

        case .split(_, let splitAxis, _, let firstSub, let secondSub):
            let firstRegion: CGRect
            let secondRegion: CGRect

            switch splitAxis {
            case .vertical:
                // Partition 1: Full-Width Band + Beside-Pin Pocket (100% area coverage around pinned window!)
                if pin.edge == .bottom {
                    firstRegion = horizontalBandRect
                    secondRegion = besidePinPocket
                } else {
                    firstRegion = besidePinPocket
                    secondRegion = horizontalBandRect
                }

            case .horizontal:
                // Partition 2: Above/Below-Pin Pocket + Full-Height Side Column (100% area coverage!)
                if pin.horizontalAlignment == .leading {
                    firstRegion = aboveOrBelowPinPocket
                    secondRegion = fullSideColumn
                } else {
                    firstRegion = fullSideColumn
                    secondRegion = aboveOrBelowPinPocket
                }
            }

            let (tiles1, divs1) = firstSub.computeFrames(in: firstRegion, gap: gap)
            let (tiles2, divs2) = secondSub.computeFrames(in: secondRegion, gap: gap)
            var mergedTiles = tiles1
            for (k, v) in tiles2 {
                mergedTiles[k] = v
            }
            return CrossStageResolvedLayout(
                pinnedWindowRect: pinnedRect,
                pinnedDividers: [vHeightDivider, hWidthDivider],
                primaryRemainingStageRect: horizontalBandRect,
                effectiveStageBoundaryHandleCGRect: trimmedBoundaryRect,
                stageTileFrames: mergedTiles,
                stageSplitDividers: divs1 + divs2
            )
        }
    }

    private static func bestSingleWindowRegion(
        stageBounds: CGRect,
        pinnedRect: CGRect,
        horizontalBandRect: CGRect,
        customW: CGFloat?,
        alignment: PinnedHorizontalAlignment,
        gap: CGFloat
    ) -> CGRect {
        guard customW != nil else { return horizontalBandRect }
        let pocketX: CGFloat = (alignment == .leading) ? (pinnedRect.maxX + gap) : stageBounds.minX
        let pocketW: CGFloat = max(80.0, stageBounds.width - pinnedRect.width - gap)
        let fullSideColumn = CGRect(x: round(pocketX), y: stageBounds.minY, width: round(pocketW), height: stageBounds.height)
        return (fullSideColumn.width * fullSideColumn.height > horizontalBandRect.width * horizontalBandRect.height)
            ? fullSideColumn
            : horizontalBandRect
    }
}

// MARK: - Spatial Composer Hit Testing (Works inside Centered 252x252 Square!)

public enum ComposerSpatialHitTester {
    /// Determines the intuitive `LayoutDropOperation` when the user moves the cursor inside `stageBounds`
    /// (such as the centered 252x252 mini-stage square!).
    public static func inferDropOperation(
        cursorCGPoint: CGPoint,
        stageBounds: CGRect,
        existingStage: Stage,
        gap: CGFloat
    ) -> LayoutDropOperation {
        guard stageBounds.contains(cursorCGPoint) else {
            return .newStage
        }
        if existingStage.slots.isEmpty || existingStage.layoutRoot == nil {
            return .fillEmptyStage
        }

        let nx = (cursorCGPoint.x - stageBounds.minX) / max(1.0, stageBounds.width)
        let ny = (cursorCGPoint.y - stageBounds.minY) / max(1.0, stageBounds.height)

        // Outer 22% bands wrap the ENTIRE stage layout cleanly (Left, Right, Top, Bottom)
        let outerBand: CGFloat = 0.22
        if nx < outerBand {
            return .splitStage(axis: .horizontal, insertFirst: true)
        }
        if nx > (1.0 - outerBand) {
            return .splitStage(axis: .horizontal, insertFirst: false)
        }
        if ny < outerBand {
            return .splitStage(axis: .vertical, insertFirst: true)
        }
        if ny > (1.0 - outerBand) {
            return .splitStage(axis: .vertical, insertFirst: false)
        }

        // Single existing window: split cleanly into whichever half of the square the cursor leans toward!
        if existingStage.slots.count == 1 {
            let dx = nx - 0.5
            let dy = ny - 0.5
            if abs(dx) >= abs(dy) {
                return .splitStage(axis: .horizontal, insertFirst: dx < 0)
            } else {
                return .splitStage(axis: .vertical, insertFirst: dy < 0)
            }
        }

        // Multiple existing gray boxes: split whichever specific gray box is under the cursor!
        if let root = existingStage.layoutRoot {
            let (tiles, _) = root.computeFrames(in: stageBounds, gap: gap)
            for (slotID, tileRect) in tiles where tileRect.contains(cursorCGPoint) {
                let tx = (cursorCGPoint.x - tileRect.minX) / max(1.0, tileRect.width)
                let ty = (cursorCGPoint.y - tileRect.minY) / max(1.0, tileRect.height)
                let dx = tx - 0.5
                let dy = ty - 0.5
                if abs(dx) >= abs(dy) {
                    return .splitTile(targetSlotID: slotID, axis: .horizontal, insertFirst: dx < 0)
                } else {
                    return .splitTile(targetSlotID: slotID, axis: .vertical, insertFirst: dy < 0)
                }
            }
        }

        return .splitStage(axis: .vertical, insertFirst: false)
    }
}

// MARK: - Stable Monitor Identity & Disabled-Monitor Window Reorganization

public struct ConnectedMonitorDescriptor: Equatable, Identifiable, Sendable {
    public let displayID: String
    public let displayName: String
    public let isBuiltIn: Bool
    public let resolutionSummary: String
    public let cgDisplayID: CGDirectDisplayID
    public let visibleCGRect: CGRect
    public let fullCGRect: CGRect

    public var id: String { displayID }

    public init(
        displayID: String,
        displayName: String,
        isBuiltIn: Bool,
        resolutionSummary: String,
        cgDisplayID: CGDirectDisplayID,
        visibleCGRect: CGRect,
        fullCGRect: CGRect
    ) {
        self.displayID = displayID
        self.displayName = displayName
        self.isBuiltIn = isBuiltIn
        self.resolutionSummary = resolutionSummary
        self.cgDisplayID = cgDisplayID
        self.visibleCGRect = visibleCGRect
        self.fullCGRect = fullCGRect
    }
}

public enum MonitorDisplayIdentity {
    public static let builtInDisplayID = "builtin"
    public static let builtInFallbackName = "Built-in MacBook Display"

    /// Stable hardware identifier for a `CGDirectDisplayID` that persists across unplug/replug, clamshell open/close, and reboots.
    public static func stableID(
        isBuiltIn: Bool,
        vendorNumber: UInt32,
        modelNumber: UInt32,
        serialNumber: UInt32,
        localizedName: String
    ) -> String {
        if isBuiltIn {
            return builtInDisplayID
        }
        if vendorNumber != 0 || modelNumber != 0 || serialNumber != 0 {
            return "ext-\(vendorNumber)-\(modelNumber)-\(serialNumber)"
        }
        let cleaned = localizedName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "-")
        return cleaned.isEmpty ? "ext-unknown" : "ext-name-\(cleaned)"
    }

    @MainActor
    public static func descriptor(for screen: NSScreen) -> ConnectedMonitorDescriptor {
        let num = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
        let cgID = CGDirectDisplayID(num)
        let isBuiltIn = (cgID != 0) ? (CGDisplayIsBuiltin(cgID) != 0) : false
        let vendor = (cgID != 0) ? CGDisplayVendorNumber(cgID) : 0
        let model = (cgID != 0) ? CGDisplayModelNumber(cgID) : 0
        let serial = (cgID != 0) ? CGDisplaySerialNumber(cgID) : 0
        let name = screen.localizedName.isEmpty
            ? (isBuiltIn ? builtInFallbackName : "External Display")
            : screen.localizedName
        let id = stableID(
            isBuiltIn: isBuiltIn,
            vendorNumber: vendor,
            modelNumber: model,
            serialNumber: serial,
            localizedName: name
        )
        let res = "\(Int(round(screen.frame.width))) × \(Int(round(screen.frame.height)))"
        return ConnectedMonitorDescriptor(
            displayID: id,
            displayName: name,
            isBuiltIn: isBuiltIn,
            resolutionSummary: res,
            cgDisplayID: cgID,
            visibleCGRect: ScreenCoordinateConverter.appKitToCG(screen.visibleFrame),
            fullCGRect: ScreenCoordinateConverter.appKitToCG(screen.frame)
        )
    }

    @MainActor
    public static func connectedMonitors() -> [ConnectedMonitorDescriptor] {
        NSScreen.screens.map { descriptor(for: $0) }
    }

    /// Returns `true` when running on a MacBook laptop (so Settings can expose the Built-in display toggle even in clamshell mode!).
    public static func isMacBookHost() -> Bool {
        var size: Int = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return false }
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &buf, &size, nil, 0)
        let model = String(decoding: buf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return model.lowercased().contains("macbook")
    }
}

public enum MonitorSwitchWindowLayout {
    /// Computes the target CG frame for a staged/pinned window when switching to a monitor where SideStage is disabled.
    /// Returns `nil` when `behavior == .leaveAsIs` and the window is already visibly on-screen.
    public static func computeDisabledMonitorFrame(
        behavior: DisabledMonitorWindowBehavior,
        side: StageSide,
        visibleDisplayCGRect vis: CGRect,
        preStageFrame: CGRect?,
        currentFrame: CGRect?
    ) -> CGRect? {
        guard vis.width >= 200 && vis.height >= 160 else { return nil }

        switch behavior {
        case .fillScreen:
            // If we have a substantial pre-stage size that fits cleanly inside this screen without being tiny,
            // restore close to that size centered; otherwise fill the visible display cleanly.
            if let pre = preStageFrame,
               pre.width >= vis.width * 0.58,
               pre.height >= vis.height * 0.58,
               pre.width <= vis.width,
               pre.height <= vis.height {
                let w = round(pre.width)
                let h = round(pre.height)
                return CGRect(
                    x: round(vis.midX - w * 0.5),
                    y: round(vis.midY - h * 0.5),
                    width: w,
                    height: h
                )
            }
            return CGRect(
                x: round(vis.minX),
                y: round(vis.minY),
                width: round(vis.width),
                height: round(vis.height)
            )

        case .alignByStageSide:
            let maxW = round(vis.width * 0.90)
            let minW = round(vis.width * 0.72)
            let preferredW = preStageFrame?.width ?? currentFrame?.width ?? maxW
            let w = min(maxW, max(minW, round(preferredW)))
            let h = round(vis.height)
            let x: CGFloat = (side == .left) ? round(vis.minX) : round(vis.maxX - w)
            return CGRect(x: x, y: round(vis.minY), width: w, height: h)

        case .leaveAsIs:
            // Only intervene if the window is currently stranded outside `vis`
            if let cur = currentFrame {
                let inter = cur.intersection(vis)
                if !inter.isNull && inter.width >= min(120, cur.width * 0.3) && inter.height >= min(80, cur.height * 0.3) {
                    return nil
                }
            }
            let w = min(round(vis.width * 0.88), max(480, round(currentFrame?.width ?? vis.width * 0.88)))
            let h = min(round(vis.height * 0.88), max(360, round(currentFrame?.height ?? vis.height * 0.88)))
            return CGRect(
                x: round(vis.midX - w * 0.5),
                y: round(vis.midY - h * 0.5),
                width: w,
                height: h
            )
        }
    }
}
