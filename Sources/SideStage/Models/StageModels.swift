import Foundation
import CoreGraphics

// MARK: - Codable Geometry Wrappers

public struct CodableRect: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(_ rect: CGRect) {
        self.x = rect.origin.x
        self.y = rect.origin.y
        self.width = rect.size.width
        self.height = rect.size.height
    }

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}

// MARK: - Stage Side & Split Axis

public enum StageSide: String, Codable, CaseIterable, Identifiable, Sendable {
    case left
    case right

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .left: return "Left Stage"
        case .right: return "Right Stage"
        }
    }

    public var shortName: String {
        switch self {
        case .left: return "Left"
        case .right: return "Right"
        }
    }

    /// Direction inward toward screen center (+1 from left edge, -1 from right edge)
    public var inwardHorizontalSign: CGFloat {
        switch self {
        case .left: return 1.0
        case .right: return -1.0
        }
    }
}

public enum SplitAxis: String, Codable, CaseIterable, Sendable {
    /// Left | Right columns
    case horizontal
    /// Top / Bottom rows
    case vertical
}

// MARK: - Layout Presets & Drop Operations

public enum StageLayoutPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case sideBySide
    case stacked
    case mainLeftStackRight
    case mainTopSplitBottom
    case grid

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .sideBySide: return "Side by Side"
        case .stacked: return "Stack Vertically"
        case .mainLeftStackRight: return "Focus + Stack"
        case .mainTopSplitBottom: return "Top + Columns"
        case .grid: return "Balanced Grid"
        }
    }
}

public enum PinnedStageEdge: String, Codable, CaseIterable, Hashable, Sendable {
    case top
    case bottom

    public var displayName: String {
        switch self {
        case .top: return "Top"
        case .bottom: return "Bottom"
        }
    }
}

public enum PinnedHorizontalAlignment: String, Codable, CaseIterable, Hashable, Sendable {
    case leading
    case trailing
}

public enum PinnedResizeAxis: String, Codable, CaseIterable, Hashable, Sendable {
    /// Resizes the pinned window's reserved height (`top` or `bottom` seam)
    case verticalHeight
    /// Resizes the pinned window's horizontal width (`leading` or `trailing` seam)
    case horizontalWidth
}

public struct PinnedDividerGeometry: Identifiable, Equatable, Sendable {
    public let side: StageSide
    public let axis: PinnedResizeAxis
    public let stageBounds: CGRect
    public let handleFrame: CGRect

    public var id: String { "\(side.rawValue)-\(axis.rawValue)" }

    public init(
        side: StageSide,
        axis: PinnedResizeAxis,
        stageBounds: CGRect,
        handleFrame: CGRect
    ) {
        self.side = side
        self.axis = axis
        self.stageBounds = stageBounds
        self.handleFrame = handleFrame
    }
}

public enum LayoutDropOperation: Equatable, Hashable, Sendable {
    case newStage
    case fillEmptyStage
    case splitStage(axis: SplitAxis, insertFirst: Bool)
    case splitTile(targetSlotID: UUID, axis: SplitAxis, insertFirst: Bool)
    case applyPreset(StageLayoutPreset)
    case swapSlots(targetSlotID: UUID)
    case pinAcrossAllStages(edge: PinnedStageEdge)

    public var label: String {
        switch self {
        case .newStage:
            return "Create New Stage"
        case .fillEmptyStage:
            return "Fill Empty Stage"
        case .splitStage(let axis, let insertFirst):
            switch (axis, insertFirst) {
            case (.horizontal, true): return "Dock Left Half"
            case (.horizontal, false): return "Dock Right Half"
            case (.vertical, true): return "Stack Top Half"
            case (.vertical, false): return "Stack Bottom Half"
            }
        case .splitTile(_, let axis, let insertFirst):
            switch (axis, insertFirst) {
            case (.horizontal, true): return "Split Tile Left"
            case (.horizontal, false): return "Split Tile Right"
            case (.vertical, true): return "Split Tile Top"
            case (.vertical, false): return "Split Tile Bottom"
            }
        case .applyPreset(let preset):
            return preset.title
        case .swapSlots:
            return "Swap Positions"
        case .pinAcrossAllStages(let edge):
            return "Pin Across All Stages (\(edge.displayName))"
        }
    }
}

// MARK: - Split Divider Geometry

public struct SplitDividerGeometry: Identifiable, Equatable, Sendable {
    public let splitID: UUID
    public let axis: SplitAxis
    public let currentRatio: Double
    public let containerBounds: CGRect
    public let handleFrame: CGRect

    public var id: UUID { splitID }

    public init(
        splitID: UUID,
        axis: SplitAxis,
        currentRatio: Double,
        containerBounds: CGRect,
        handleFrame: CGRect
    ) {
        self.splitID = splitID
        self.axis = axis
        self.currentRatio = currentRatio
        self.containerBounds = containerBounds
        self.handleFrame = handleFrame
    }
}

// MARK: - Recursive Binary Split Tree

public indirect enum StageLayoutNode: Codable, Equatable, Hashable, Sendable {
    case leaf(slotID: UUID)
    case split(
        id: UUID,
        axis: SplitAxis,
        ratio: Double,
        first: StageLayoutNode,
        second: StageLayoutNode
    )

    public static let minRatio: Double = 0.18
    public static let maxRatio: Double = 0.82

    public static func clampedRatio(_ value: Double) -> Double {
        min(maxRatio, max(minRatio, value))
    }

    public var allSlotIDs: [UUID] {
        switch self {
        case .leaf(let id):
            return [id]
        case .split(_, _, _, let first, let second):
            return first.allSlotIDs + second.allSlotIDs
        }
    }

    public func contains(slotID: UUID) -> Bool {
        switch self {
        case .leaf(let id):
            return id == slotID
        case .split(_, _, _, let first, let second):
            return first.contains(slotID: slotID) || second.contains(slotID: slotID)
        }
    }

    public func removing(slotID: UUID) -> StageLayoutNode? {
        switch self {
        case .leaf(let id):
            return id == slotID ? nil : self
        case .split(let id, let axis, let ratio, let first, let second):
            let newFirst = first.removing(slotID: slotID)
            let newSecond = second.removing(slotID: slotID)
            switch (newFirst, newSecond) {
            case (nil, nil):
                return nil
            case (let f?, nil):
                return f
            case (nil, let s?):
                return s
            case (let f?, let s?):
                return .split(id: id, axis: axis, ratio: ratio, first: f, second: s)
            }
        }
    }

    public func swapping(_ a: UUID, _ b: UUID) -> StageLayoutNode {
        guard a != b else { return self }
        switch self {
        case .leaf(let id):
            if id == a { return .leaf(slotID: b) }
            if id == b { return .leaf(slotID: a) }
            return self
        case .split(let id, let axis, let ratio, let first, let second):
            return .split(
                id: id,
                axis: axis,
                ratio: ratio,
                first: first.swapping(a, b),
                second: second.swapping(a, b)
            )
        }
    }

    public func updatingRatio(splitID: UUID, newRatio: Double) -> StageLayoutNode {
        let clamped = Self.clampedRatio(newRatio)
        switch self {
        case .leaf:
            return self
        case .split(let id, let axis, let ratio, let first, let second):
            if id == splitID {
                return .split(id: id, axis: axis, ratio: clamped, first: first, second: second)
            }
            return .split(
                id: id,
                axis: axis,
                ratio: ratio,
                first: first.updatingRatio(splitID: splitID, newRatio: clamped),
                second: second.updatingRatio(splitID: splitID, newRatio: clamped)
            )
        }
    }

    public func inserting(slotID: UUID, operation: LayoutDropOperation) -> StageLayoutNode {
        // If already in tree, remove old occurrence before re-inserting (unless swapping)
        if case .swapSlots(let targetID) = operation, contains(slotID: slotID) {
            return swapping(slotID, targetID)
        }

        let baseTree: StageLayoutNode? = contains(slotID: slotID) ? removing(slotID: slotID) : self
        guard let cleanBase = baseTree else {
            return .leaf(slotID: slotID)
        }

        switch operation {
        case .newStage, .fillEmptyStage:
            return .split(
                id: UUID(),
                axis: .horizontal,
                ratio: 0.5,
                first: cleanBase,
                second: .leaf(slotID: slotID)
            )

        case .splitStage(let axis, let insertFirst):
            let newLeaf = StageLayoutNode.leaf(slotID: slotID)
            // When wrapping 2+ existing windows, make the newly dropped window the primary Focus window (56%)!
            let multiExisting = cleanBase.allSlotIDs.count >= 2
            let splitRatio: Double = multiExisting ? (insertFirst ? 0.56 : 0.44) : 0.50
            return .split(
                id: UUID(),
                axis: axis,
                ratio: splitRatio,
                first: insertFirst ? newLeaf : cleanBase,
                second: insertFirst ? cleanBase : newLeaf
            )

        case .splitTile(let targetSlotID, let axis, let insertFirst):
            return cleanBase.splittingLeaf(
                targetSlotID: targetSlotID,
                newSlotID: slotID,
                axis: axis,
                insertFirst: insertFirst
            )

        case .applyPreset(let preset):
            // Put the newly dropped window FIRST so Focus presets make it the biggest main window!
            let orderedIDs = [slotID] + cleanBase.allSlotIDs
            return Self.buildPreset(preset, slotIDs: orderedIDs) ?? cleanBase

        case .swapSlots(let targetSlotID):
            return cleanBase.splittingLeaf(
                targetSlotID: targetSlotID,
                newSlotID: slotID,
                axis: .vertical,
                insertFirst: false
            )

        case .pinAcrossAllStages(let edge):
            let newLeaf = StageLayoutNode.leaf(slotID: slotID)
            let first = (edge == .top)
            return .split(
                id: UUID(),
                axis: .vertical,
                ratio: 0.5,
                first: first ? newLeaf : cleanBase,
                second: first ? cleanBase : newLeaf
            )
        }
    }

    private func splittingLeaf(
        targetSlotID: UUID,
        newSlotID: UUID,
        axis: SplitAxis,
        insertFirst: Bool
    ) -> StageLayoutNode {
        switch self {
        case .leaf(let id):
            guard id == targetSlotID else { return self }
            let newLeaf = StageLayoutNode.leaf(slotID: newSlotID)
            return .split(
                id: UUID(),
                axis: axis,
                ratio: 0.5,
                first: insertFirst ? newLeaf : self,
                second: insertFirst ? self : newLeaf
            )
        case .split(let id, let splitAxis, let ratio, let first, let second):
            if first.contains(slotID: targetSlotID) {
                return .split(
                    id: id,
                    axis: splitAxis,
                    ratio: ratio,
                    first: first.splittingLeaf(
                        targetSlotID: targetSlotID,
                        newSlotID: newSlotID,
                        axis: axis,
                        insertFirst: insertFirst
                    ),
                    second: second
                )
            } else if second.contains(slotID: targetSlotID) {
                return .split(
                    id: id,
                    axis: splitAxis,
                    ratio: ratio,
                    first: first,
                    second: second.splittingLeaf(
                        targetSlotID: targetSlotID,
                        newSlotID: newSlotID,
                        axis: axis,
                        insertFirst: insertFirst
                    )
                )
            } else {
                // Fallback if targetSlotID wasn't found
                return .split(
                    id: UUID(),
                    axis: axis,
                    ratio: 0.5,
                    first: insertFirst ? .leaf(slotID: newSlotID) : self,
                    second: insertFirst ? self : .leaf(slotID: newSlotID)
                )
            }
        }
    }

    public static func buildPreset(_ preset: StageLayoutPreset, slotIDs: [UUID]) -> StageLayoutNode? {
        guard !slotIDs.isEmpty else { return nil }
        if slotIDs.count == 1 {
            return .leaf(slotID: slotIDs[0])
        }

        switch preset {
        case .sideBySide:
            return buildChain(slotIDs: slotIDs, axis: .horizontal)

        case .stacked:
            return buildChain(slotIDs: slotIDs, axis: .vertical)

        case .mainLeftStackRight:
            let first = StageLayoutNode.leaf(slotID: slotIDs[0])
            guard let rest = buildChain(slotIDs: Array(slotIDs.dropFirst()), axis: .vertical) else {
                return first
            }
            return .split(id: UUID(), axis: .horizontal, ratio: 0.56, first: first, second: rest)

        case .mainTopSplitBottom:
            let first = StageLayoutNode.leaf(slotID: slotIDs[0])
            guard let rest = buildChain(slotIDs: Array(slotIDs.dropFirst()), axis: .horizontal) else {
                return first
            }
            return .split(id: UUID(), axis: .vertical, ratio: 0.56, first: first, second: rest)

        case .grid:
            return buildBalancedGrid(slotIDs: slotIDs, depth: 0)
        }
    }

    private static func buildChain(slotIDs: [UUID], axis: SplitAxis) -> StageLayoutNode? {
        guard let head = slotIDs.first else { return nil }
        if slotIDs.count == 1 {
            return .leaf(slotID: head)
        }
        let ratio = 1.0 / Double(slotIDs.count)
        guard let tail = buildChain(slotIDs: Array(slotIDs.dropFirst()), axis: axis) else {
            return .leaf(slotID: head)
        }
        return .split(
            id: UUID(),
            axis: axis,
            ratio: clampedRatio(ratio),
            first: .leaf(slotID: head),
            second: tail
        )
    }

    private static func buildBalancedGrid(slotIDs: [UUID], depth: Int) -> StageLayoutNode? {
        guard !slotIDs.isEmpty else { return nil }
        if slotIDs.count == 1 {
            return .leaf(slotID: slotIDs[0])
        }
        if slotIDs.count == 4 && depth == 0 {
            let topRow = StageLayoutNode.split(
                id: UUID(),
                axis: .horizontal,
                ratio: 0.5,
                first: .leaf(slotID: slotIDs[0]),
                second: .leaf(slotID: slotIDs[1])
            )
            let bottomRow = StageLayoutNode.split(
                id: UUID(),
                axis: .horizontal,
                ratio: 0.5,
                first: .leaf(slotID: slotIDs[2]),
                second: .leaf(slotID: slotIDs[3])
            )
            return .split(id: UUID(), axis: .vertical, ratio: 0.5, first: topRow, second: bottomRow)
        }
        let mid = slotIDs.count / 2
        let axis: SplitAxis = (depth % 2 == 0) ? .horizontal : .vertical
        let leftSlice = Array(slotIDs[..<mid])
        let rightSlice = Array(slotIDs[mid...])
        let ratio = Double(leftSlice.count) / Double(slotIDs.count)
        guard let first = buildBalancedGrid(slotIDs: leftSlice, depth: depth + 1),
              let second = buildBalancedGrid(slotIDs: rightSlice, depth: depth + 1) else {
            return .leaf(slotID: slotIDs[0])
        }
        return .split(id: UUID(), axis: axis, ratio: clampedRatio(ratio), first: first, second: second)
    }

    /// Computes exact tile rects (in top-left CG screen coordinates or normalized 0..1 coordinates)
    /// and interactive divider handle geometries.
    public func computeFrames(
        in bounds: CGRect,
        gap: CGFloat,
        activeSlotFilter: Set<UUID>? = nil
    ) -> (tiles: [UUID: CGRect], dividers: [SplitDividerGeometry]) {
        let effectiveNode: StageLayoutNode?
        if let filter = activeSlotFilter {
            var pruned: StageLayoutNode? = self
            for id in allSlotIDs where !filter.contains(id) {
                pruned = pruned?.removing(slotID: id)
            }
            effectiveNode = pruned
        } else {
            effectiveNode = self
        }

        guard let root = effectiveNode else {
            return ([:], [])
        }

        var tiles: [UUID: CGRect] = [:]
        var dividers: [SplitDividerGeometry] = []
        root.layoutRecursive(in: bounds, gap: gap, tiles: &tiles, dividers: &dividers)
        return (tiles, dividers)
    }

    private func layoutRecursive(
        in bounds: CGRect,
        gap: CGFloat,
        tiles: inout [UUID: CGRect],
        dividers: inout [SplitDividerGeometry]
    ) {
        switch self {
        case .leaf(let slotID):
            tiles[slotID] = bounds

        case .split(let splitID, let axis, let ratio, let first, let second):
            let clamped = CGFloat(Self.clampedRatio(ratio))
            let handleThickness = max(12.0, gap + 8.0)

            let isNormalized = (bounds.width <= 4.0 && bounds.height <= 4.0)

            switch axis {
            case .horizontal:
                let usableWidth = max(isNormalized ? 0.0001 : 2.0, bounds.width - gap)
                let firstWidth = isNormalized ? (usableWidth * clamped) : round(usableWidth * clamped)
                let secondWidth = max(isNormalized ? 0.0001 : 1.0, usableWidth - firstWidth)
                let firstRect = CGRect(
                    x: bounds.minX,
                    y: bounds.minY,
                    width: firstWidth,
                    height: bounds.height
                )
                let secondRect = CGRect(
                    x: bounds.minX + firstWidth + gap,
                    y: bounds.minY,
                    width: secondWidth,
                    height: bounds.height
                )
                let seamX = bounds.minX + firstWidth + gap * 0.5
                let handleRect = CGRect(
                    x: isNormalized ? (seamX - handleThickness * 0.5) : round(seamX - handleThickness * 0.5),
                    y: bounds.minY + (isNormalized ? 0 : 4),
                    width: handleThickness,
                    height: max(isNormalized ? 0.0001 : 12.0, bounds.height - (isNormalized ? 0 : 8))
                )
                dividers.append(
                    SplitDividerGeometry(
                        splitID: splitID,
                        axis: .horizontal,
                        currentRatio: Double(clamped),
                        containerBounds: bounds,
                        handleFrame: handleRect
                    )
                )
                first.layoutRecursive(in: firstRect, gap: gap, tiles: &tiles, dividers: &dividers)
                second.layoutRecursive(in: secondRect, gap: gap, tiles: &tiles, dividers: &dividers)

            case .vertical:
                let usableHeight = max(isNormalized ? 0.0001 : 2.0, bounds.height - gap)
                let firstHeight = isNormalized ? (usableHeight * clamped) : round(usableHeight * clamped)
                let secondHeight = max(isNormalized ? 0.0001 : 1.0, usableHeight - firstHeight)
                let firstRect = CGRect(
                    x: bounds.minX,
                    y: bounds.minY,
                    width: bounds.width,
                    height: firstHeight
                )
                let secondRect = CGRect(
                    x: bounds.minX,
                    y: bounds.minY + firstHeight + gap,
                    width: bounds.width,
                    height: secondHeight
                )
                let seamY = bounds.minY + firstHeight + gap * 0.5
                let handleRect = CGRect(
                    x: bounds.minX + (isNormalized ? 0 : 4),
                    y: isNormalized ? (seamY - handleThickness * 0.5) : round(seamY - handleThickness * 0.5),
                    width: max(isNormalized ? 0.0001 : 12.0, bounds.width - (isNormalized ? 0 : 8)),
                    height: handleThickness
                )
                dividers.append(
                    SplitDividerGeometry(
                        splitID: splitID,
                        axis: .vertical,
                        currentRatio: Double(clamped),
                        containerBounds: bounds,
                        handleFrame: handleRect
                    )
                )
                first.layoutRecursive(in: firstRect, gap: gap, tiles: &tiles, dividers: &dividers)
                second.layoutRecursive(in: secondRect, gap: gap, tiles: &tiles, dividers: &dividers)
            }
        }
    }

    /// Recalculates internal split ratios when the user manually resizes a staged window via its native macOS window border,
    /// so sibling windows automatically adjust to fill the remaining space while outer stage boundaries stay respected.
    public func adjustingForManualWindowResize(
        resizedSlotID: UUID,
        newWindowFrame: CGRect,
        in bounds: CGRect,
        gap: CGFloat
    ) -> StageLayoutNode {
        switch self {
        case .leaf:
            return self

        case .split(let splitID, let axis, let ratio, let first, let second):
            let currentClamped = CGFloat(Self.clampedRatio(ratio))
            var updatedRatio = Double(currentClamped)

            switch axis {
            case .horizontal:
                let usableWidth = max(40.0, bounds.width - gap)
                let oldFirstW = round(usableWidth * currentClamped)
                let oldSeamLeft = bounds.minX + oldFirstW
                let oldSeamRight = oldSeamLeft + gap

                if first.contains(slotID: resizedSlotID) {
                    if abs(newWindowFrame.maxX - oldSeamLeft) > 4.0 {
                        let raw = Double((newWindowFrame.maxX - bounds.minX) / usableWidth)
                        updatedRatio = Self.clampedRatio(raw)
                    } else if abs(newWindowFrame.width - oldFirstW) > 4.0 && abs(newWindowFrame.minX - bounds.minX) <= 8.0 {
                        let raw = Double(newWindowFrame.width / usableWidth)
                        updatedRatio = Self.clampedRatio(raw)
                    }
                } else if second.contains(slotID: resizedSlotID) {
                    if abs(newWindowFrame.minX - oldSeamRight) > 4.0 {
                        let raw = Double((newWindowFrame.minX - gap - bounds.minX) / usableWidth)
                        updatedRatio = Self.clampedRatio(raw)
                    } else if abs(newWindowFrame.width - (usableWidth - oldFirstW)) > 4.0 && abs(newWindowFrame.maxX - bounds.maxX) <= 8.0 {
                        let raw = Double((usableWidth - newWindowFrame.width) / usableWidth)
                        updatedRatio = Self.clampedRatio(raw)
                    }
                }

                let newFirstW = round(usableWidth * CGFloat(updatedRatio))
                let firstRect = CGRect(x: bounds.minX, y: bounds.minY, width: newFirstW, height: bounds.height)
                let secondRect = CGRect(x: bounds.minX + newFirstW + gap, y: bounds.minY, width: max(20.0, usableWidth - newFirstW), height: bounds.height)

                return .split(
                    id: splitID,
                    axis: .horizontal,
                    ratio: updatedRatio,
                    first: first.adjustingForManualWindowResize(resizedSlotID: resizedSlotID, newWindowFrame: newWindowFrame, in: firstRect, gap: gap),
                    second: second.adjustingForManualWindowResize(resizedSlotID: resizedSlotID, newWindowFrame: newWindowFrame, in: secondRect, gap: gap)
                )

            case .vertical:
                let usableHeight = max(40.0, bounds.height - gap)
                let oldFirstH = round(usableHeight * currentClamped)
                let oldSeamTop = bounds.minY + oldFirstH
                let oldSeamBottom = oldSeamTop + gap

                if first.contains(slotID: resizedSlotID) {
                    if abs(newWindowFrame.maxY - oldSeamTop) > 4.0 {
                        let raw = Double((newWindowFrame.maxY - bounds.minY) / usableHeight)
                        updatedRatio = Self.clampedRatio(raw)
                    } else if abs(newWindowFrame.height - oldFirstH) > 4.0 && abs(newWindowFrame.minY - bounds.minY) <= 8.0 {
                        let raw = Double(newWindowFrame.height / usableHeight)
                        updatedRatio = Self.clampedRatio(raw)
                    }
                } else if second.contains(slotID: resizedSlotID) {
                    if abs(newWindowFrame.minY - oldSeamBottom) > 4.0 {
                        let raw = Double((newWindowFrame.minY - gap - bounds.minY) / usableHeight)
                        updatedRatio = Self.clampedRatio(raw)
                    } else if abs(newWindowFrame.height - (usableHeight - oldFirstH)) > 4.0 && abs(newWindowFrame.maxY - bounds.maxY) <= 8.0 {
                        let raw = Double((usableHeight - newWindowFrame.height) / usableHeight)
                        updatedRatio = Self.clampedRatio(raw)
                    }
                }

                let newFirstH = round(usableHeight * CGFloat(updatedRatio))
                let firstRect = CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: newFirstH)
                let secondRect = CGRect(x: bounds.minX, y: bounds.minY + newFirstH + gap, width: bounds.width, height: max(20.0, usableHeight - newFirstH))

                return .split(
                    id: splitID,
                    axis: .vertical,
                    ratio: updatedRatio,
                    first: first.adjustingForManualWindowResize(resizedSlotID: resizedSlotID, newWindowFrame: newWindowFrame, in: firstRect, gap: gap),
                    second: second.adjustingForManualWindowResize(resizedSlotID: resizedSlotID, newWindowFrame: newWindowFrame, in: secondRect, gap: gap)
                )
            }
        }
    }
}

// MARK: - Window Slot & Stage Model

public struct WindowSlot: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var runtimeWindowID: UInt32?
    public var ownerPID: Int32?
    public var inNativeFullScreen: Bool
    public var preStageFrame: CodableRect?
    public var fingerprint: WindowFingerprint

    public init(
        id: UUID = UUID(),
        runtimeWindowID: UInt32? = nil,
        ownerPID: Int32? = nil,
        inNativeFullScreen: Bool = false,
        preStageFrame: CodableRect? = nil,
        fingerprint: WindowFingerprint
    ) {
        self.id = id
        self.runtimeWindowID = runtimeWindowID
        self.ownerPID = ownerPID
        self.inNativeFullScreen = inNativeFullScreen
        self.preStageFrame = preStageFrame
        self.fingerprint = fingerprint
    }

    public var isLiveConnected: Bool {
        runtimeWindowID != nil && ownerPID != nil
    }
}

public struct CrossStagePinnedWindow: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var side: StageSide
    public var edge: PinnedStageEdge
    public var slot: WindowSlot
    /// Reserved vertical height in points (`max(windowCurrentHeight, 0.5 * stageHeight)` initially).
    public var reservedHeight: Double
    /// Optional horizontal width in points (`nil` = full stage width; set when resized horizontally).
    public var customWidth: Double?
    /// Horizontal anchor within the stage when `customWidth` is narrower than the stage width.
    public var horizontalAlignment: PinnedHorizontalAlignment

    public init(
        id: UUID = UUID(),
        side: StageSide,
        edge: PinnedStageEdge,
        slot: WindowSlot,
        reservedHeight: Double,
        customWidth: Double? = nil,
        horizontalAlignment: PinnedHorizontalAlignment = .trailing
    ) {
        self.id = id
        self.side = side
        self.edge = edge
        self.slot = slot
        self.reservedHeight = reservedHeight
        self.customWidth = customWidth
        self.horizontalAlignment = horizontalAlignment
    }

    public var isLiveActiveOnDesktop: Bool {
        slot.isLiveConnected && !slot.inNativeFullScreen
    }
}

public struct Stage: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var customName: String?
    public var side: StageSide
    public var displayID: String
    public var isPinned: Bool
    public var slots: [WindowSlot]
    public var layoutRoot: StageLayoutNode?
    public var lastFocusedSlotID: UUID?
    public var createdAt: Date
    public var lastActivatedAt: Date

    public init(
        id: UUID = UUID(),
        customName: String? = nil,
        side: StageSide,
        displayID: String = "primary",
        isPinned: Bool = false,
        slots: [WindowSlot] = [],
        layoutRoot: StageLayoutNode? = nil,
        lastFocusedSlotID: UUID? = nil,
        createdAt: Date = Date(),
        lastActivatedAt: Date = Date()
    ) {
        self.id = id
        self.customName = customName
        self.side = side
        self.displayID = displayID
        self.isPinned = isPinned
        self.slots = slots
        self.layoutRoot = layoutRoot
        self.lastFocusedSlotID = lastFocusedSlotID
        self.createdAt = createdAt
        self.lastActivatedAt = lastActivatedAt
    }

    public var isEmpty: Bool {
        slots.isEmpty
    }

    public var liveSlots: [WindowSlot] {
        slots.filter { $0.isLiveConnected && !$0.inNativeFullScreen }
    }

    public var missingSlots: [WindowSlot] {
        slots.filter { !$0.isLiveConnected }
    }

    public var displayTitle: String {
        if let customName, !customName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return customName
        }
        if slots.isEmpty {
            return "Empty Stage"
        }
        var seen: [String] = []
        for slot in slots {
            let name = slot.fingerprint.appName
            if !seen.contains(name) {
                seen.append(name)
            }
        }
        return seen.prefix(3).joined(separator: " · ")
    }

    public var subtitleSummary: String {
        if slots.isEmpty {
            return "Ready for windows"
        }
        if slots.count == 1 {
            let title = slots[0].fingerprint.windowTitle
            return title.isEmpty ? slots[0].fingerprint.appName : title
        }
        let missing = missingSlots.count
        if missing > 0 {
            return "\(slots.count - missing)/\(slots.count) open · Click to restore"
        }
        return "\(slots.count) windows tiled"
    }

    /// Synchronizes `layoutRoot` so every slot in `slots` has a leaf and no stale leaves remain.
    public mutating func sanitizeLayoutTree() {
        let validIDs = Set(slots.map(\.id))
        if let focused = lastFocusedSlotID, !validIDs.contains(focused) {
            lastFocusedSlotID = slots.first?.id
        }
        if validIDs.isEmpty {
            layoutRoot = nil
            return
        }
        var root = layoutRoot
        if let existing = root {
            for leafID in existing.allSlotIDs where !validIDs.contains(leafID) {
                root = root?.removing(slotID: leafID)
            }
        }
        for slot in slots {
            if let existing = root {
                if !existing.contains(slotID: slot.id) {
                    root = existing.inserting(slotID: slot.id, operation: .splitStage(axis: .vertical, insertFirst: false))
                }
            } else {
                root = .leaf(slotID: slot.id)
            }
        }
        layoutRoot = root
    }
}
