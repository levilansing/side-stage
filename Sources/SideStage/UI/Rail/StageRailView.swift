import AppKit
import SwiftUI

public struct StageRailView: View {
    public let side: StageSide
    public let onOpenSettings: () -> Void
    public let onOpenGuidedTour: () -> Void

    @State private var hoverDeckY: CGFloat? = nil
    @State private var isHoveringResizeGrip: Bool = false
    @State private var isDraggingResizeGrip: Bool = false
    @State private var isSpotlightPulsing: Bool = false
    @State private var reorderingStageID: UUID? = nil
    @State private var reorderGrabOffsetInCardY: CGFloat = 0.0
    @State private var reorderLiveMinY: CGFloat = 0.0

    private let coordinator = StageCoordinator.shared
    private let captureEngine = ThumbnailCaptureEngine.shared

    public init(
        side: StageSide,
        onOpenSettings: @escaping () -> Void,
        onOpenGuidedTour: @escaping () -> Void = {}
    ) {
        self.side = side
        self.onOpenSettings = onOpenSettings
        self.onOpenGuidedTour = onOpenGuidedTour
    }

    public var body: some View {
        let geom = coordinator.geometry(for: side)
        let sideStages = coordinator.stages(for: side)
        let activeID = coordinator.activeStageIDBySide[side]
        let dragTarget = coordinator.dragMonitor.composerTarget
        let isDragging = coordinator.dragMonitor.isDraggingWindow
        let showHeaders = !coordinator.settings.hideThumbnailHeaders
        let activePinned = coordinator.activePinnedWindow(for: side)
        let isHoveringSidebarNew = (dragTarget?.side == side && dragTarget?.operation == .newStage && dragTarget?.isHoveringSidebarNewStage == true)
        let isPopoverDrawer = geom.isRailCollapsed
            || geom.isRailPeekingOverlay
            || coordinator.settings.railLayoutMode == .floatingOverlay
            || isSpotlightPulsing
            || (coordinator.dragMonitor.activeEdgePull?.side == side)

        ZStack(alignment: side == .right ? .leading : .trailing) {
            VStack(spacing: 6) {
                topControlRow(geom: geom, isHoveringSidebarNew: isHoveringSidebarNew)
                    .padding(.horizontal, 4)

                if let pin = activePinned {
                    crossStagePinnedBanner(pin: pin)
                        .padding(.horizontal, 4)
                }

                if !coordinator.permissions.allCorePermissionsGranted {
                    elevatedPermissionsWarningCard
                        .padding(.horizontal, 4)
                }

                if coordinator.showStartupPinnedRestorePrompt && side == .right {
                    startupPinnedRestoreBanner
                        .padding(.horizontal, 4)
                }

                // Live "+ New Stage" Preview Card when dragging a window onto the sidebar!
                if isDragging && (isHoveringSidebarNew || sideStages.isEmpty) {
                    sidebarNewStageDropPreviewCard(
                        cardWidth: geom.thumbnailCardWidth,
                        aspectRatio: geom.stageAspectRatio,
                        isHighlighted: isHoveringSidebarNew
                    )
                }

                if sideStages.isEmpty && !isDragging {
                    emptyRailPlaceholder(cardWidth: geom.thumbnailCardWidth)
                } else {
                    GeometryReader { deckGeo in
                        let effectiveHoverY: CGFloat? = (reorderingStageID == nil && !isDragging) ? hoverDeckY : nil
                        let layout = ThumbnailDeckLayout.computePlacements(
                            stageIDs: sideStages.map(\.id),
                            availableSize: deckGeo.size,
                            cardWidth: geom.thumbnailCardWidth,
                            stageAspectRatio: geom.stageAspectRatio,
                            hoverY: effectiveHoverY,
                            showHeaders: showHeaders
                        )
                        let placementByID = Dictionary(uniqueKeysWithValues: layout.placements.map { ($0.id, $0) })

                        ZStack(alignment: .topLeading) {
                            Color.clear

                            ForEach(sideStages) { stage in
                                if let placement = placementByID[stage.id] {
                                    let isTargeted = (dragTarget?.side == side && dragTarget?.targetStageID == stage.id)
                                    let isBeingReordered = (reorderingStageID == stage.id)
                                    let effectiveMinY = isBeingReordered ? reorderLiveMinY : placement.frame.minY

                                    StageThumbnailCardView(
                                        stage: stage,
                                        isActive: activeID == stage.id,
                                        focusedSlotID: coordinator.effectiveFocusedSlotID(for: stage),
                                        isDropTargeted: isTargeted,
                                        isReordering: isBeingReordered,
                                        previewSize: placement.previewSize,
                                        isStackedOverflow: placement.isStackedOverflow,
                                        showHeader: showHeaders,
                                        onSelect: { clickedSlotID in
                                            coordinator.activateStage(stage.id, preferredSlotID: clickedSlotID)
                                        },
                                        onTogglePin: {
                                            coordinator.togglePin(stageID: stage.id)
                                        },
                                        onDissolve: {
                                            coordinator.dissolveStage(stageID: stage.id)
                                        },
                                        onApplyPreset: { preset in
                                            coordinator.applyLayoutPreset(stageID: stage.id, preset: preset)
                                        },
                                        onRestoreMissing: {
                                            Task { await coordinator.restoreMissingWindows(in: stage.id) }
                                        },
                                        onRename: { newName in
                                            coordinator.renameStage(stageID: stage.id, newName: newName)
                                        },
                                        onHeaderDragChanged: { startInDeck, currentInDeck in
                                            handleCardHeaderReorderDrag(
                                                stageID: stage.id,
                                                cardPlacement: placement,
                                                allPlacements: layout.placements,
                                                deckHeight: deckGeo.size.height,
                                                startInDeck: startInDeck,
                                                currentInDeck: currentInDeck
                                            )
                                        },
                                        onHeaderDragEnded: {
                                            finishCardHeaderReorderDrag()
                                        }
                                    )
                                    .frame(width: placement.frame.width, height: placement.frame.height)
                                    .offset(x: placement.frame.minX, y: effectiveMinY)
                                    .zIndex(isBeingReordered ? 2000.0 : placement.zIndex)
                                }
                            }
                        }
                        .coordinateSpace(name: "RailDeckSpace")
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .mask {
                            Rectangle()
                                .padding(.horizontal, -16)
                        }
                        .onContinuousHover(coordinateSpace: .named("RailDeckSpace")) { phase in
                            switch phase {
                            case .active(let pt):
                                guard layout.isOverflowing, reorderingStageID == nil, !isDragging else {
                                    if hoverDeckY != nil {
                                        hoverDeckY = nil
                                    }
                                    return
                                }
                                if hoverDeckY == nil {
                                    withAnimation(.easeOut(duration: 0.16)) {
                                        hoverDeckY = pt.y
                                    }
                                } else {
                                    hoverDeckY = pt.y
                                }
                            case .ended:
                                if hoverDeckY != nil {
                                    withAnimation(.easeOut(duration: 0.18)) {
                                        hoverDeckY = nil
                                    }
                                }
                            }
                        }
                        .onGeometryChange(for: CGRect.self) { proxy in
                            proxy.frame(in: .named("RailWindowSpace"))
                        } action: { deckFrameInRail in
                            syncAllCardRects(
                                stageIDs: sideStages.map(\.id),
                                deckSize: deckGeo.size,
                                cardWidth: geom.thumbnailCardWidth,
                                stageAspectRatio: geom.stageAspectRatio,
                                showHeaders: showHeaders,
                                deckOriginInRail: deckFrameInRail.origin,
                                railGlobalCG: geom.railCGRect
                            )
                        }
                        .onChange(of: sideStages.map(\.id)) { _, newStageIDs in
                            let deckOrigin = deckGeo.frame(in: .named("RailWindowSpace")).origin
                            syncAllCardRects(
                                stageIDs: newStageIDs,
                                deckSize: deckGeo.size,
                                cardWidth: geom.thumbnailCardWidth,
                                stageAspectRatio: geom.stageAspectRatio,
                                showHeaders: showHeaders,
                                deckOriginInRail: deckOrigin,
                                railGlobalCG: geom.railCGRect
                            )
                        }
                        .onChange(of: showHeaders) { _, nextShowHeaders in
                            let deckOrigin = deckGeo.frame(in: .named("RailWindowSpace")).origin
                            syncAllCardRects(
                                stageIDs: sideStages.map(\.id),
                                deckSize: deckGeo.size,
                                cardWidth: geom.thumbnailCardWidth,
                                stageAspectRatio: geom.stageAspectRatio,
                                showHeaders: nextShowHeaders,
                                deckOriginInRail: deckOrigin,
                                railGlobalCG: geom.railCGRect
                            )
                        }
                        .onChange(of: geom.railCGRect) { _, newRailCG in
                            let deckOrigin = deckGeo.frame(in: .named("RailWindowSpace")).origin
                            syncAllCardRects(
                                stageIDs: sideStages.map(\.id),
                                deckSize: deckGeo.size,
                                cardWidth: geom.thumbnailCardWidth,
                                stageAspectRatio: geom.stageAspectRatio,
                                showHeaders: showHeaders,
                                deckOriginInRail: deckOrigin,
                                railGlobalCG: newRailCG
                            )
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, geom.isRailCollapsed ? StageSideGeometry.peekContainerPadding : 0)
            .padding(.top, isPopoverDrawer ? 6 : 2)
            .padding(.bottom, isPopoverDrawer ? 6 : 0)
            .background {
                // Full top-to-bottom native frosted-glass popover surface (casts native macOS WindowServer drop shadow via `panel.hasShadow`)!
                if isPopoverDrawer {
                    ZStack(alignment: side == .right ? .leading : .trailing) {
                        PopoverDrawerBackdropView()
                        Color(nsColor: .windowBackgroundColor)
                            .opacity(0.16)
                        if isSpotlightPulsing {
                            Color.cyan.opacity(0.22)
                        }
                        if isSpotlightPulsing {
                            Rectangle()
                                .strokeBorder(Color.cyan, lineWidth: 2.4)
                        } else {
                            Rectangle()
                                .fill(Color.white.opacity(0.26))
                                .frame(width: 1.0)
                                .frame(maxHeight: .infinity)
                        }
                    }
                }
            }
            .onChange(of: coordinator.settings.railHighlightPulseCount) { _, _ in
                withAnimation(.easeInOut(duration: 0.25)) {
                    isSpotlightPulsing = true
                }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(1600))
                    withAnimation(.easeOut(duration: 0.4)) {
                        isSpotlightPulsing = false
                    }
                }
            }

            // Independent Left / Right Sidebar Width Resize Grip with native resize crosshair cursor!
            thumbnailSizeResizeGrip
        }
        .coordinateSpace(name: "RailWindowSpace")
    }

    private func handleCardHeaderReorderDrag(
        stageID: UUID,
        cardPlacement: ThumbnailCardPlacement,
        allPlacements: [ThumbnailCardPlacement],
        deckHeight: CGFloat,
        startInDeck: CGPoint,
        currentInDeck: CGPoint
    ) {
        if reorderingStageID != stageID {
            reorderingStageID = stageID
            hoverDeckY = nil
            reorderGrabOffsetInCardY = max(2.0, min(cardPlacement.frame.height - 2.0, startInDeck.y - cardPlacement.frame.minY))
        }

        let maxMinY = max(0.0, deckHeight - cardPlacement.frame.height)
        let clampedMinY = min(maxMinY, max(0.0, currentInDeck.y - reorderGrabOffsetInCardY))
        reorderLiveMinY = clampedMinY

        guard allPlacements.count > 1 else { return }
        let draggedMidY = clampedMinY + cardPlacement.frame.height * 0.5
        if let closest = allPlacements.min(by: { abs($0.frame.midY - draggedMidY) < abs($1.frame.midY - draggedMidY) }),
           closest.index != cardPlacement.index {
            withAnimation(.spring(response: 0.20, dampingFraction: 0.86)) {
                coordinator.moveStage(stageID: stageID, toSideIndex: closest.index)
            }
        }
    }

    private func finishCardHeaderReorderDrag() {
        withAnimation(.spring(response: 0.20, dampingFraction: 0.86)) {
            reorderingStageID = nil
        }
        coordinator.persistWorkspaceState()
    }

    private func syncAllCardRects(
        stageIDs: [UUID],
        deckSize: CGSize,
        cardWidth: CGFloat,
        stageAspectRatio: CGFloat,
        showHeaders: Bool,
        deckOriginInRail: CGPoint,
        railGlobalCG: CGRect
    ) {
        let restLayout = ThumbnailDeckLayout.computePlacements(
            stageIDs: stageIDs,
            availableSize: deckSize,
            cardWidth: cardWidth,
            stageAspectRatio: stageAspectRatio,
            hoverY: nil,
            showHeaders: showHeaders
        )
        for placement in restLayout.placements {
            let frameInRail = CGRect(
                x: deckOriginInRail.x + placement.frame.minX,
                y: deckOriginInRail.y + placement.frame.minY,
                width: placement.frame.width,
                height: placement.frame.height
            )
            recordExactCardRects(
                stageID: placement.id,
                railGlobalCG: railGlobalCG,
                frameInRail: frameInRail,
                showHeaders: showHeaders
            )
        }
    }

    private func recordExactCardRects(
        stageID: UUID,
        railGlobalCG: CGRect,
        frameInRail: CGRect,
        showHeaders: Bool
    ) {
        let cardGlobal = CGRect(
            x: railGlobalCG.minX + frameInRail.minX,
            y: railGlobalCG.minY + frameInRail.minY,
            width: frameInRail.width,
            height: frameInRail.height
        )
        let topChrome = ThumbnailDeckLayout.effectiveTopChromeHeight(showHeaders: showHeaders)
        let innerPad = ThumbnailDeckLayout.cardInnerPadding
        let previewGlobal = CGRect(
            x: cardGlobal.minX + innerPad,
            y: cardGlobal.minY + topChrome,
            width: max(20, cardGlobal.width - innerPad * 2.0),
            height: max(20, cardGlobal.height - topChrome - innerPad)
        )
        coordinator.railCardGlobalCGRects[stageID] = (side, cardGlobal, previewGlobal)
    }

    // MARK: - Cross-Stage Pinned Window Indicator & 1-Click Unpin

    private func crossStagePinnedBanner(pin: CrossStagePinnedWindow) -> some View {
        let icon = captureEngine.appIcon(
            for: pin.slot.fingerprint.bundleIdentifier,
            bundlePath: pin.slot.fingerprint.appBundlePath
        )
        let isFocused = (pin.slot.runtimeWindowID != nil && coordinator.currentlyFocusedWindowID == pin.slot.runtimeWindowID)

        return HStack(spacing: 5) {
            Button {
                coordinator.focusPinnedWindow(for: side)
            } label: {
                HStack(spacing: 5) {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 14, height: 14)

                    VStack(alignment: .leading, spacing: 0.5) {
                        HStack(spacing: 3) {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(.orange)
                            Text(pin.slot.fingerprint.appName)
                                .font(.system(size: 10, weight: .semibold))
                                .lineLimit(1)
                        }
                        Text("All Stages · \(pin.edge.displayName)")
                            .font(.system(size: 8.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Pinned across all stages on \(side.displayName) · Click to focus")

            Button {
                coordinator.unpinCrossStageWindow(for: side)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Unpin window from all stages")
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .glassEffect(
            isFocused ? .regular.tint(.orange.opacity(0.24)).interactive() : .regular.interactive(),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isFocused ? Color.orange.opacity(0.75) : Color.orange.opacity(0.38), lineWidth: 0.9)
        }
    }

    // MARK: - Compact Top Control Row

    private func topControlRow(geom: StageSideGeometry, isHoveringSidebarNew: Bool) -> some View {
        HStack(spacing: 4) {
            Button {
                _ = coordinator.createEmptyStage(on: side, activate: true)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "plus")
                        .font(.system(size: 10.5, weight: .bold))
                    if geom.thumbnailCardWidth >= 116 {
                        Text("New")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            }
            .buttonStyle(.plain)
            .background(
                isHoveringSidebarNew ? Color.accentColor.opacity(0.35) : Color.clear,
                in: Capsule()
            )
            .glassEffect(.regular, in: Capsule())
            .help("Create New Empty Stage (or drop a window onto the sidebar)")

            Spacer(minLength: 2)

            Button {
                onOpenSettings()
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 10.5, weight: .medium))
                    .frame(width: 23, height: 23)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular, in: Circle())
            .help("SideStage Settings")

            if geom.isRailPeekingOverlay {
                // Currently popped up via screen-edge touch -> offer 1-click Dock Out!
                Button {
                    coordinator.dragMonitor.dismissEdgePeek()
                    coordinator.settings.setRailCollapsed(false, for: side)
                } label: {
                    Image(systemName: side == .right ? "sidebar.right" : "sidebar.left")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 23, height: 23)
                }
                .buttonStyle(.plain)
                .background(Color.accentColor.opacity(0.18), in: Circle())
                .glassEffect(.regular, in: Circle())
                .help("Keep Sidebar Docked Out")
            } else {
                Button {
                    coordinator.settings.setRailCollapsed(true, for: side)
                } label: {
                    Image(systemName: side == .right ? "chevron.compact.right" : "chevron.compact.left")
                        .font(.system(size: 11.5, weight: .bold))
                        .frame(width: 23, height: 23)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular, in: Circle())
                .help("Auto-Hide Sidebar (Touch screen edge to pop up, or drag inward from edge to dock)")
            }
        }
        .frame(height: 25)
    }

    // MARK: - Live "+ New Stage" Sidebar Drop Preview Card

    private func sidebarNewStageDropPreviewCard(
        cardWidth: CGFloat,
        aspectRatio: CGFloat,
        isHighlighted: Bool
    ) -> some View {
        let previewH = min(170, max(68, round(cardWidth / max(0.4, aspectRatio))))
        let draggedImg = coordinator.dragMonitor.draggedWindowID.flatMap { captureEngine.windowThumbnails[$0] }
        let icon = captureEngine.appIcon(for: coordinator.dragMonitor.draggedBundleID)
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

        return VStack(spacing: 0) {
            HStack(spacing: 4) {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(isHighlighted ? Color.accentColor : .secondary)
                Text(isHighlighted ? "Release for New Stage" : "Drop Here → New Stage")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isHighlighted ? .primary : .secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(height: 22)

            ZStack {
                if isHighlighted, let cgImg = draggedImg {
                    Image(decorative: cgImg, scale: 1.0, orientation: .up)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: cardWidth, height: previewH)
                } else {
                    Color.accentColor.opacity(isHighlighted ? 0.22 : 0.08)
                    VStack(spacing: 4) {
                        Image(nsImage: icon)
                            .resizable()
                            .frame(width: 24, height: 24)
                        Text(coordinator.dragMonitor.draggedAppName)
                            .font(.system(size: 9.5, weight: .semibold))
                            .lineLimit(1)
                    }
                }
            }
            .frame(width: cardWidth, height: previewH)
        }
        .background(isHighlighted ? Color.accentColor.opacity(0.28) : Color.clear)
        .clipShape(shape)
        .glassEffect(.regular, in: shape)
        .overlay {
            shape.strokeBorder(
                isHighlighted ? Color.accentColor : Color.accentColor.opacity(0.45),
                style: StrokeStyle(lineWidth: isHighlighted ? 2.0 : 1.2, dash: isHighlighted ? [] : [5, 3])
            )
        }
    }

    private func emptyRailPlaceholder(cardWidth: CGFloat) -> some View {
        VStack(spacing: 8) {
            Spacer()
            VStack(spacing: 6) {
                Image(systemName: "squares.below.rectangle")
                    .font(.system(size: 18, weight: .light))
                    .foregroundStyle(.secondary)
                Text("No Stages")
                    .font(.system(size: 11, weight: .semibold))
                Text("Drag a window here or click + New")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("+ New Stage") {
                    _ = coordinator.createEmptyStage(on: side, activate: true)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .padding(.top, 2)
            }
            .padding(10)
            .frame(width: cardWidth)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            Spacer()
        }
    }

    // MARK: - Elevated Permissions Alert & Pinned Restore Banner

    private var elevatedPermissionsWarningCard: some View {
        let missingAX = !coordinator.permissions.hasAccessibility
        let missingSC = !coordinator.permissions.hasScreenRecording
        let labelText: String = {
            if missingAX && missingSC { return "Grant Permissions" }
            if missingAX { return "Grant Accessibility" }
            return "Grant Screen Rec."
        }()

        return Button {
            onOpenGuidedTour()
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                    Text(labelText)
                        .font(.system(size: 10.5, weight: .bold))
                        .lineLimit(1)
                }
                Text(missingAX ? "Needed to snap windows" : "Needed for live previews")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(.orange.opacity(0.28)).interactive(), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(.orange.opacity(0.75), lineWidth: 1.1)
        }
    }

    private var startupPinnedRestoreBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: "pin.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                Text("\(coordinator.missingPinnedStagesCount) Pinned Stage\(coordinator.missingPinnedStagesCount == 1 ? "" : "s")")
                    .font(.system(size: 10.5, weight: .semibold))
                Spacer()
                Button {
                    coordinator.showStartupPinnedRestorePrompt = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .bold))
                }
                .buttonStyle(.plain)
            }

            Button {
                Task { await coordinator.restoreAllMissingPinnedStages() }
            } label: {
                Text("Restore Apps")
                    .font(.system(size: 10.5, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(8)
        .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Independent Sidebar Width Resize Grip (Proper Crosshair Cursor!)

    private var thumbnailSizeResizeGrip: some View {
        let active = isHoveringResizeGrip || isDraggingResizeGrip

        return ZStack {
            Color.white.opacity(0.002)
            Capsule()
                .fill(active ? Color.accentColor : Color.white.opacity(0.22))
                .frame(width: active ? 4.5 : 3.0, height: active ? 56 : 38)
                .shadow(color: .black.opacity(0.35), radius: 3, x: 0, y: 1)
                .animation(.spring(response: 0.18, dampingFraction: 0.82), value: active)

            InteractiveCursorArea(cursorKind: .horizontalSplit) { hovering in
                isHoveringResizeGrip = hovering
            }
        }
        .frame(width: 10)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .help("Drag to resize \(side.displayName) sidebar width independently")
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { _ in
                    isDraggingResizeGrip = true
                    NSCursor.columnResize.set()
                    let mouseCG = ScreenCoordinateConverter.appKitPointToCG(NSEvent.mouseLocation)
                    coordinator.handleThumbnailRailResizeDrag(side: side, cursorCGX: mouseCG.x, isEnded: false)
                }
                .onEnded { _ in
                    isDraggingResizeGrip = false
                    let mouseCG = ScreenCoordinateConverter.appKitPointToCG(NSEvent.mouseLocation)
                    coordinator.handleThumbnailRailResizeDrag(side: side, cursorCGX: mouseCG.x, isEnded: true)
                }
        )
    }
}

/// Native full-height popover frosted glass (`NSVisualEffectView` `.popover` + `.behindWindow`) that spans top-to-bottom
/// and provides an opaque shadow silhouette to WindowServer when `FloatingGlassPanel.hasShadow == true`.
private struct PopoverDrawerBackdropView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let vfx = NSVisualEffectView()
        vfx.wantsLayer = true
        vfx.material = .popover
        vfx.blendingMode = .behindWindow
        vfx.state = .active
        return vfx
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        if nsView.state != .active {
            nsView.state = .active
        }
    }
}
