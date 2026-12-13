import AppKit
import SwiftUI

public struct StageBoundaryHandleView: View {
    public let side: StageSide
    @State private var isHovered: Bool = false
    @State private var isDragging: Bool = false

    private let coordinator = StageCoordinator.shared

    public init(side: StageSide) {
        self.side = side
    }

    public var body: some View {
        let active = isHovered || isDragging
        let isCenterSplit = coordinator.settings.isFullSplitScreenActive

        ZStack {
            // Subtle touchable hit target
            Color.white.opacity(0.002)

            if active {
                Rectangle()
                    .fill(Color.accentColor.opacity(0.28))
                    .frame(width: 2)
                    .frame(maxHeight: .infinity)
            }

            Capsule()
                .fill(active ? Color.accentColor : Color.white.opacity(0.20))
                .frame(width: active ? 5.5 : 3.0, height: active ? 88 : 44)
                .shadow(color: .black.opacity(active ? 0.34 : 0.14), radius: active ? 3 : 1, x: 0, y: 0)
                .animation(.spring(response: 0.20, dampingFraction: 0.82), value: active)

            InteractiveCursorArea(cursorKind: .horizontalSplit) { hovering in
                isHovered = hovering
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .help(isCenterSplit ? "Drag to adjust Left / Right Stage split balance" : "Drag to resize \(side.displayName) width")
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { _ in
                    isDragging = true
                    NSCursor.columnResize.set()
                    let cgPt = ScreenCoordinateConverter.appKitPointToCG(NSEvent.mouseLocation)
                    coordinator.handleStageBoundaryDrag(side: side, cursorCGX: cgPt.x, isEnded: false)
                }
                .onEnded { _ in
                    isDragging = false
                    let cgPt = ScreenCoordinateConverter.appKitPointToCG(NSEvent.mouseLocation)
                    coordinator.handleStageBoundaryDrag(side: side, cursorCGX: cgPt.x, isEnded: true)
                }
        )
    }
}

public struct SplitDividerHandleView: View {
    public let stageID: UUID
    public let divider: SplitDividerGeometry
    @State private var isHovered: Bool = false
    @State private var isDragging: Bool = false

    private let coordinator = StageCoordinator.shared

    public init(stageID: UUID, divider: SplitDividerGeometry) {
        self.stageID = stageID
        self.divider = divider
    }

    public var body: some View {
        let active = isHovered || isDragging
        let cursorKind: ResizeCursorKind = (divider.axis == .horizontal) ? .horizontalSplit : .verticalSplit

        ZStack {
            Color.white.opacity(0.002)

            if divider.axis == .horizontal {
                if active {
                    Rectangle()
                        .fill(Color.accentColor.opacity(0.32))
                        .frame(width: 2)
                        .frame(maxHeight: .infinity)
                }
                Capsule()
                    .fill(active ? Color.accentColor : Color.white.opacity(0.20))
                    .frame(width: active ? 5.0 : 2.5, height: active ? 72 : 36)
                    .shadow(color: .black.opacity(active ? 0.34 : 0.14), radius: active ? 3 : 1, x: 0, y: 0)
            } else {
                if active {
                    Rectangle()
                        .fill(Color.accentColor.opacity(0.32))
                        .frame(height: 2)
                        .frame(maxWidth: .infinity)
                }
                Capsule()
                    .fill(active ? Color.accentColor : Color.white.opacity(0.20))
                    .frame(width: active ? 72 : 36, height: active ? 5.0 : 2.5)
                    .shadow(color: .black.opacity(active ? 0.34 : 0.14), radius: active ? 3 : 1, x: 0, y: 0)
            }

            InteractiveCursorArea(cursorKind: cursorKind) { hovering in
                isHovered = hovering
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .animation(.spring(response: 0.18, dampingFraction: 0.82), value: active)
        .help("Drag to adjust split proportion")
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { _ in
                    isDragging = true
                    cursorKind.nsCursor.set()
                    let cgPt = ScreenCoordinateConverter.appKitPointToCG(NSEvent.mouseLocation)
                    coordinator.handleSplitDividerDrag(stageID: stageID, divider: divider, cursorCG: cgPt, isEnded: false)
                }
                .onEnded { _ in
                    isDragging = false
                    let cgPt = ScreenCoordinateConverter.appKitPointToCG(NSEvent.mouseLocation)
                    coordinator.handleSplitDividerDrag(stageID: stageID, divider: divider, cursorCG: cgPt, isEnded: true)
                }
        )
    }
}

public struct RailResizeHandleView: View {
    public let side: StageSide
    @State private var isHovered: Bool = false
    @State private var isDragging: Bool = false

    private let coordinator = StageCoordinator.shared

    public init(side: StageSide) {
        self.side = side
    }

    public var body: some View {
        let active = isHovered || isDragging

        ZStack {
            Color.white.opacity(0.002)

            if active {
                Rectangle()
                    .fill(Color.accentColor.opacity(0.28))
                    .frame(width: 2)
                    .frame(maxHeight: .infinity)
            }

            Capsule()
                .fill(active ? Color.accentColor : Color.white.opacity(0.22))
                .frame(width: active ? 4.5 : 3.0, height: active ? 56 : 38)
                .shadow(color: .black.opacity(active ? 0.34 : 0.14), radius: active ? 3 : 1, x: 0, y: 0)
                .animation(.spring(response: 0.18, dampingFraction: 0.82), value: active)

            InteractiveCursorArea(cursorKind: .horizontalSplit) { hovering in
                isHovered = hovering
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .help("Drag to resize \(side.displayName) thumbnail bar width")
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { _ in
                    isDragging = true
                    NSCursor.columnResize.set()
                    let cgPt = ScreenCoordinateConverter.appKitPointToCG(NSEvent.mouseLocation)
                    coordinator.handleThumbnailRailResizeDrag(side: side, cursorCGX: cgPt.x, isEnded: false)
                }
                .onEnded { _ in
                    isDragging = false
                    let cgPt = ScreenCoordinateConverter.appKitPointToCG(NSEvent.mouseLocation)
                    coordinator.handleThumbnailRailResizeDrag(side: side, cursorCGX: cgPt.x, isEnded: true)
                }
        )
    }
}

public struct PinnedDividerHandleView: View {
    public let divider: PinnedDividerGeometry
    @State private var isHovered: Bool = false
    @State private var isDragging: Bool = false

    private let coordinator = StageCoordinator.shared

    public init(divider: PinnedDividerGeometry) {
        self.divider = divider
    }

    public var body: some View {
        let active = isHovered || isDragging
        let isHorizontalMovement = (divider.axis == .horizontalWidth)
        let cursorKind: ResizeCursorKind = isHorizontalMovement ? .horizontalSplit : .verticalSplit

        ZStack {
            Color.white.opacity(0.002)

            if isHorizontalMovement {
                if active {
                    Rectangle()
                        .fill(Color.orange.opacity(0.35))
                        .frame(width: 2)
                        .frame(maxHeight: .infinity)
                }
                Capsule()
                    .fill(active ? Color.orange : Color.white.opacity(0.22))
                    .frame(width: active ? 5.0 : 2.5, height: active ? 68 : 34)
                    .shadow(color: .black.opacity(active ? 0.34 : 0.14), radius: active ? 3 : 1, x: 0, y: 0)
            } else {
                if active {
                    Rectangle()
                        .fill(Color.orange.opacity(0.35))
                        .frame(height: 2)
                        .frame(maxWidth: .infinity)
                }
                Capsule()
                    .fill(active ? Color.orange : Color.white.opacity(0.22))
                    .frame(width: active ? 76 : 38, height: active ? 5.0 : 2.5)
                    .shadow(color: .black.opacity(active ? 0.34 : 0.14), radius: active ? 3 : 1, x: 0, y: 0)
            }

            InteractiveCursorArea(cursorKind: cursorKind) { hovering in
                isHovered = hovering
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .animation(.spring(response: 0.18, dampingFraction: 0.82), value: active)
        .help(isHorizontalMovement
              ? "Drag horizontally to resize pinned window width across all stages"
              : "Drag vertically to resize pinned window height across all stages")
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { _ in
                    isDragging = true
                    cursorKind.nsCursor.set()
                    let cgPt = ScreenCoordinateConverter.appKitPointToCG(NSEvent.mouseLocation)
                    coordinator.handlePinnedDividerDrag(divider: divider, cursorCG: cgPt, isEnded: false)
                }
                .onEnded { _ in
                    isDragging = false
                    let cgPt = ScreenCoordinateConverter.appKitPointToCG(NSEvent.mouseLocation)
                    coordinator.handlePinnedDividerDrag(divider: divider, cursorCG: cgPt, isEnded: true)
                }
        )
    }
}
