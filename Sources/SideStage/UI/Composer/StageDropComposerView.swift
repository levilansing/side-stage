import AppKit
import SwiftUI

/// Per-Stage Centered Square Mini-Stage Drop Zone:
/// Centered directly over its respective stage (`Left Stage` or `Right Stage`) with generous shadow bleed padding
/// so the drop shadow never clips, and zero text/button clutter — drag inside the square to align or onto `+ New Stage`.
public struct StageDropComposerOverlayView: View {
    public let side: StageSide

    private let coordinator = StageCoordinator.shared
    private let captureEngine = ThumbnailCaptureEngine.shared

    public init(side: StageSide) {
        self.side = side
    }

    public var body: some View {
        let dropGeom = coordinator.dropZoneGeometry(for: side)
        let bleed = StageSideDropZoneGeometry.shadowBleedPadding
        let target = coordinator.dragMonitor.composerTarget

        ZStack(alignment: .topLeading) {
            Color.clear

            if coordinator.dragMonitor.isDraggingWindow {
                squareStageDropCard(dropGeom: dropGeom, currentTarget: target)
                    .frame(width: dropGeom.cardCGRect.width, height: dropGeom.cardCGRect.height)
                    .offset(x: bleed, y: bleed)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Clean Minimalist Stage Square Drop Card

    private func squareStageDropCard(
        dropGeom: StageSideDropZoneGeometry,
        currentTarget: ComposerHoverTarget?
    ) -> some View {
        let isSideTargeted = (currentTarget?.side == side)
        let effectiveStage: Stage? = {
            if let t = currentTarget, t.side == side, let explicitID = t.targetStageID {
                return coordinator.stage(by: explicitID)
            }
            return coordinator.activeStage(for: side)
        }()

        let isNewStageSelected = isSideTargeted && (currentTarget?.operation == .newStage || currentTarget?.targetStageID == nil)
        let cardShape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let canvasSize = StageSideDropZoneGeometry.squareCanvasSize

        let previewTiles = computeSquarePreviewTiles(
            targetStage: effectiveStage,
            currentTarget: isSideTargeted ? currentTarget : nil,
            squareSize: CGSize(width: canvasSize, height: canvasSize)
        )

        return ZStack(alignment: .topLeading) {
            // Frosted Liquid Glass Card Shell (with 48pt panel bleed around all sides so shadow never clips!)
            cardShape
                .fill(isSideTargeted ? Color.accentColor.opacity(0.12) : Color.clear)
                .glassEffect(.regular, in: cardShape)
                .overlay {
                    cardShape
                        .strokeBorder(
                            isSideTargeted ? Color.accentColor : Color.white.opacity(0.32),
                            lineWidth: isSideTargeted ? 2.0 : 1.0
                        )
                }
                .shadow(color: .black.opacity(0.30), radius: 18, x: 0, y: 8)

            // 1. Clean Header Row: Stage Side Name + "+ New Stage" Drop Pill
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: side == .left ? "sidebar.left" : "sidebar.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(isSideTargeted ? Color.accentColor : .secondary)
                    Text(side.displayName)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                }

                Spacer()

                // "+ New Stage" Target Pill (geometry matches `dropGeom.newStageButtonCGRect`)
                HStack(spacing: 4) {
                    Image(systemName: "plus.square.on.square")
                        .font(.system(size: 10.5, weight: .bold))
                    Text("New Stage")
                        .font(.system(size: 11, weight: .semibold))
                }
                .frame(width: 106, height: 28)
                .background(
                    isNewStageSelected ? Color.accentColor : Color.primary.opacity(0.10),
                    in: Capsule()
                )
                .foregroundStyle(isNewStageSelected ? Color.white : Color.primary)
                .overlay {
                    Capsule()
                        .strokeBorder(isNewStageSelected ? Color.white.opacity(0.5) : Color.white.opacity(0.20), lineWidth: 0.9)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            .offset(x: 0, y: 12)

            // 2. The 252 × 252 Square Mini-Stage Layout Canvas!
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.black.opacity(0.24))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(
                                isSideTargeted && !isNewStageSelected
                                    ? Color.accentColor.opacity(0.75)
                                    : Color.white.opacity(0.16),
                                lineWidth: 1.2
                            )
                    }

                ForEach(previewTiles) { tile in
                    miniSquareBoxView(tile: tile)
                        .frame(width: max(24, tile.rect.width), height: max(24, tile.rect.height))
                        .offset(x: tile.rect.minX, y: tile.rect.minY)
                        .animation(.spring(response: 0.22, dampingFraction: 0.84), value: tile.rect)
                }

                if !isSideTargeted && previewTiles.isEmpty {
                    Image(systemName: "plus")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(.secondary.opacity(0.55))
                        .frame(width: canvasSize, height: canvasSize)
                }
            }
            .frame(width: canvasSize, height: canvasSize)
            .offset(x: round((dropGeom.cardCGRect.width - canvasSize) * 0.5), y: 50)
        }
    }

    // MARK: - Square Layout Boxes Computation (Gray Existing Windows + Highlighted Dragged Window!)

    private struct SquarePreviewTile: Identifiable {
        let id: UUID
        let appName: String
        let bundleID: String
        let isDraggedWindow: Bool
        let rect: CGRect
    }

    private func computeSquarePreviewTiles(
        targetStage: Stage?,
        currentTarget: ComposerHoverTarget?,
        squareSize: CGSize
    ) -> [SquarePreviewTile] {
        let insetCanvas = CGRect(origin: .zero, size: squareSize).insetBy(dx: 8, dy: 8)
        let draggedPreviewID = coordinator.dragMonitor.draggedOriginSlotID
            ?? UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let originSlotID = coordinator.dragMonitor.draggedOriginSlotID
        let originStageID = coordinator.dragMonitor.draggedOriginStageID

        if let currentTarget, currentTarget.operation == .newStage {
            return [
                SquarePreviewTile(
                    id: draggedPreviewID,
                    appName: coordinator.dragMonitor.draggedAppName,
                    bundleID: coordinator.dragMonitor.draggedBundleID,
                    isDraggedWindow: true,
                    rect: insetCanvas
                )
            ]
        }

        let existingSlots = (targetStage?.slots ?? []).filter { slot in
            !(targetStage?.id == originStageID && slot.id == originSlotID)
        }

        if existingSlots.isEmpty {
            guard currentTarget != nil else { return [] }
            return [
                SquarePreviewTile(
                    id: draggedPreviewID,
                    appName: coordinator.dragMonitor.draggedAppName,
                    bundleID: coordinator.dragMonitor.draggedBundleID,
                    isDraggedWindow: true,
                    rect: insetCanvas
                )
            ]
        }

        var baseTree: StageLayoutNode? = targetStage?.layoutRoot
        if targetStage?.id == originStageID, let orig = originSlotID {
            baseTree = baseTree?.removing(slotID: orig)
        }
        let cleanBase = baseTree ?? .leaf(slotID: existingSlots[0].id)

        let treeToRender: StageLayoutNode
        if let currentTarget {
            treeToRender = cleanBase.inserting(slotID: draggedPreviewID, operation: currentTarget.operation)
        } else {
            treeToRender = cleanBase
        }

        let (frames, _) = treeToRender.computeFrames(in: insetCanvas, gap: 6.0)
        var result: [SquarePreviewTile] = []

        for slot in existingSlots {
            if let r = frames[slot.id] {
                result.append(
                    SquarePreviewTile(
                        id: slot.id,
                        appName: slot.fingerprint.appName,
                        bundleID: slot.fingerprint.bundleIdentifier,
                        isDraggedWindow: false,
                        rect: r
                    )
                )
            }
        }

        if currentTarget != nil, let r = frames[draggedPreviewID] {
            result.append(
                SquarePreviewTile(
                    id: draggedPreviewID,
                    appName: coordinator.dragMonitor.draggedAppName,
                    bundleID: coordinator.dragMonitor.draggedBundleID,
                    isDraggedWindow: true,
                    rect: r
                )
            )
        }

        return result
    }

    private func miniSquareBoxView(tile: SquarePreviewTile) -> some View {
        let boxShape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let icon = captureEngine.appIcon(for: tile.bundleID)

        return ZStack {
            if tile.isDraggedWindow {
                boxShape
                    .fill(
                        LinearGradient(
                            colors: [Color.accentColor.opacity(0.45), Color.cyan.opacity(0.28)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                boxShape
                    .strokeBorder(Color.accentColor, lineWidth: 2.2)
            } else {
                boxShape
                    .fill(Color(white: 0.42).opacity(0.48))
                boxShape
                    .strokeBorder(Color.white.opacity(0.24), lineWidth: 1.0)
            }

            VStack(spacing: 4) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: min(26, tile.rect.width * 0.34), height: min(26, tile.rect.height * 0.34))
                    .opacity(tile.isDraggedWindow ? 1.0 : 0.85)

                if tile.rect.height >= 54 && tile.rect.width >= 54 {
                    Text(tile.appName)
                        .font(.system(size: 10.5, weight: tile.isDraggedWindow ? .bold : .semibold))
                        .foregroundStyle(tile.isDraggedWindow ? .primary : .secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                }
            }
        }
        .shadow(
            color: tile.isDraggedWindow ? Color.accentColor.opacity(0.35) : .black.opacity(0.18),
            radius: tile.isDraggedWindow ? 10 : 4,
            x: 0,
            y: 2
        )
    }
}
