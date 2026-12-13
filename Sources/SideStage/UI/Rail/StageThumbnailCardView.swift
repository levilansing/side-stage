import AppKit
import QuartzCore
import SwiftUI

public struct StageThumbnailCardView: View {
    public let stage: Stage
    public let isActive: Bool
    public let focusedSlotID: UUID?
    public let isDropTargeted: Bool
    public let isReordering: Bool
    public let previewSize: CGSize
    public let isStackedOverflow: Bool
    public let showHeader: Bool
    public let onSelect: (UUID?) -> Void
    public let onTogglePin: () -> Void
    public let onDissolve: () -> Void
    public let onApplyPreset: (StageLayoutPreset) -> Void
    public let onRestoreMissing: () -> Void
    public let onRename: (String?) -> Void
    public let onHeaderDragChanged: (CGPoint, CGPoint) -> Void
    public let onHeaderDragEnded: () -> Void

    @State private var isHovered: Bool = false
    @State private var hoveredSlotID: UUID? = nil
    @State private var lastHoverPointInPreview: CGPoint? = nil
    @State private var showingRenamePopover: Bool = false
    @State private var draftName: String = ""
    @State private var didTriggerPress: Bool = false
    @State private var isHeaderReorderDragging: Bool = false

    private let captureEngine = ThumbnailCaptureEngine.shared

    private var currentTileFrames: [UUID: CGRect] {
        let bounds = CGRect(origin: .zero, size: previewSize)
        return stage.layoutRoot?.computeFrames(in: bounds, gap: 1.0).tiles
            ?? Dictionary(uniqueKeysWithValues: stage.slots.map { ($0.id, bounds) })
    }

    public var body: some View {
        let cardShape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        let previewShape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let innerPad = ThumbnailDeckLayout.cardInnerPadding
        let frames = currentTileFrames

        VStack(spacing: 0) {
            if showHeader {
                headerBar
                    .frame(height: ThumbnailDeckLayout.headerChromeHeight)
            }

            ZStack(alignment: .topTrailing) {
                compositeStagePreview(tileFrames: frames)
                    .frame(width: previewSize.width, height: previewSize.height)
                    .coordinateSpace(name: "CardPreviewSpace")
                    .clipShape(previewShape)
                    .overlay {
                        previewShape
                            .strokeBorder(.white.opacity(isActive ? 0.16 : 0.08), lineWidth: 0.5)
                    }
                    .onContinuousHover(coordinateSpace: .named("CardPreviewSpace")) { phase in
                        switch phase {
                        case .active(let pt):
                            lastHoverPointInPreview = pt
                            let hit = resolveSlotID(at: pt, in: frames)
                            if hoveredSlotID != hit {
                                hoveredSlotID = hit
                            }
                        case .ended:
                            lastHoverPointInPreview = nil
                            if hoveredSlotID != nil {
                                hoveredSlotID = nil
                            }
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: showHeader ? .named("CardPreviewSpace") : .named("RailDeckSpace"))
                            .onChanged { value in
                                let isRightOrCtrl = (NSEvent.pressedMouseButtons & 2) != 0
                                    || NSEvent.modifierFlags.contains(.control)
                                guard !isRightOrCtrl else { return }

                                if showHeader {
                                    guard !didTriggerPress else { return }
                                    didTriggerPress = true
                                    let clickedSlot = resolveSlotID(at: value.startLocation, in: frames) ?? hoveredSlotID
                                    onSelect(clickedSlot)
                                } else {
                                    let dy = abs(value.location.y - value.startLocation.y)
                                    let dx = abs(value.location.x - value.startLocation.x)
                                    if isHeaderReorderDragging || dy >= 5.0 || dx >= 10.0 {
                                        if !isHeaderReorderDragging {
                                            isHeaderReorderDragging = true
                                            NSCursor.closedHand.set()
                                        }
                                        onHeaderDragChanged(value.startLocation, value.location)
                                    }
                                }
                            }
                            .onEnded { _ in
                                let isRightOrCtrl = (NSEvent.pressedMouseButtons & 2) != 0
                                    || NSEvent.modifierFlags.contains(.control)
                                if showHeader {
                                    didTriggerPress = false
                                } else {
                                    if isHeaderReorderDragging {
                                        isHeaderReorderDragging = false
                                        NSCursor.arrow.set()
                                        onHeaderDragEnded()
                                    } else if !isRightOrCtrl {
                                        let clickedSlot = lastHoverPointInPreview.flatMap { resolveSlotID(at: $0, in: frames) }
                                            ?? hoveredSlotID
                                        onSelect(clickedSlot)
                                    }
                                }
                            }
                    )

                if !showHeader {
                    hoverThumbnailControlsOverlay
                }
            }
            .padding(.top, showHeader ? 0 : innerPad)
            .padding(.horizontal, innerPad)
            .padding(.bottom, innerPad)
        }
        .background {
            // 100% genuine behind-window Gaussian frosted blur on ALL cards (even mostly-transparent idle cards!),
            // with smooth adaptive frost tint scaling from mostly-transparent -> semi-solid -> mostly-solid:
            ZStack {
                PureFrostedBackdropView()

                Color(nsColor: .windowBackgroundColor)
                    .opacity(glassSurfaceFrostOpacity)

                if isDropTargeted {
                    Color.accentColor.opacity(0.24)
                }
            }
            .animation(.easeOut(duration: 0.14), value: isActive)
            .animation(.easeOut(duration: 0.12), value: isHovered)
        }
        .clipShape(cardShape)
        .overlay {
            cardShape
                .strokeBorder(
                    borderGradient,
                    lineWidth: isDropTargeted ? 1.8 : (isActive ? 1.0 : (isHovered ? 0.85 : 0.6))
                )
                .animation(.easeOut(duration: 0.14), value: isActive)
                .animation(.easeOut(duration: 0.12), value: isHovered)
        }
        .shadow(
            color: .black.opacity(isReordering ? 0.42 : (isActive ? 0.24 : (isStackedOverflow ? 0.28 : (isHovered ? 0.18 : 0.08)))),
            radius: isReordering ? 16 : (isActive ? 10 : (isHovered ? 8 : 4)),
            x: 0,
            y: isReordering ? 6 : (isActive ? 3 : 2)
        )
        .scaleEffect(isReordering ? 1.025 : 1.0)
        .animation(.easeOut(duration: 0.14), value: isReordering)
        .contentShape(cardShape)
        .onHover { hovering in
            isHovered = hovering
            if !hovering && hoveredSlotID != nil {
                hoveredSlotID = nil
            }
        }
        .contextMenu {
            Button {
                onTogglePin()
            } label: {
                Label(stage.isPinned ? "Unpin Stage" : "Pin Stage Permanently", systemImage: stage.isPinned ? "pin.slash" : "pin.fill")
            }

            Button {
                draftName = stage.customName ?? ""
                showingRenamePopover = true
            } label: {
                Label("Rename Stage…", systemImage: "pencil")
            }

            if !stage.missingSlots.isEmpty {
                Divider()
                Button {
                    onRestoreMissing()
                } label: {
                    Label("Launch & Restore Missing Apps", systemImage: "arrow.clockwise.circle")
                }
            }

            if stage.slots.count >= 2 {
                Divider()
                Menu("Stage Layout") {
                    ForEach(StageLayoutPreset.allCases) { preset in
                        Button(preset.title) {
                            onApplyPreset(preset)
                        }
                    }
                }
            }

            Divider()
            Button(role: .destructive) {
                onDissolve()
            } label: {
                Label(stage.isEmpty ? "Close Stage" : "Close Stage (Keep Apps Open)", systemImage: "xmark.circle")
            }
        }
        .popover(isPresented: $showingRenamePopover, arrowEdge: stage.side == .right ? .leading : .trailing) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Stage Name")
                    .font(.headline)
                TextField("Automatic (\(stage.displayTitle))", text: $draftName)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                    .onSubmit {
                        onRename(draftName)
                        showingRenamePopover = false
                    }
                HStack {
                    Button("Reset") {
                        onRename(nil)
                        showingRenamePopover = false
                    }
                    Spacer()
                    Button("Save") {
                        onRename(draftName)
                        showingRenamePopover = false
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(12)
        }
        .onChange(of: showingRenamePopover) { _, isPresented in
            StageCoordinator.shared.onSetRailPopoverKeyable?(stage.side, isPresented)
        }
    }

    private func resolveSlotID(at point: CGPoint, in tileFrames: [UUID: CGRect]) -> UUID? {
        for slot in stage.slots {
            if let rect = tileFrames[slot.id], rect.insetBy(dx: -1.0, dy: -1.0).contains(point) {
                return slot.id
            }
        }
        return stage.slots.first?.id
    }

    // MARK: - Header Bar (Ordered App Icons Across Left + Title + Pin/Close)

    private var headerBar: some View {
        let titleOpacity: Double = isActive ? 1.0 : (isHovered ? 0.90 : 0.62)
        let controlOpacity: Double = isActive ? (isHovered ? 0.95 : 0.80) : (isHovered ? 0.82 : 0.48)
        let headerIconOpacity: Double = (isActive || isHovered) ? 1.0 : 0.80
        let visibleHeaderSlots = Array(stage.slots.prefix(4))

        return HStack(spacing: 4) {
            HStack(spacing: 4) {
                if !visibleHeaderSlots.isEmpty {
                    HStack(spacing: visibleHeaderSlots.count > 2 ? 1.5 : 2.5) {
                        ForEach(visibleHeaderSlots) { slot in
                            let icon = captureEngine.appIcon(
                                for: slot.fingerprint.bundleIdentifier,
                                bundlePath: slot.fingerprint.appBundlePath
                            )
                            Image(nsImage: icon)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: 13, height: 13)
                                .opacity(slot.isLiveConnected ? headerIconOpacity : headerIconOpacity * 0.6)
                        }
                    }
                }

                Text(stage.displayTitle)
                    .font(.system(size: 10.5, weight: isActive ? .semibold : .medium))
                    .foregroundStyle(.primary.opacity(titleOpacity))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 2)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .help("Click to select stage · Drag up or down to reorder")
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("RailDeckSpace"))
                    .onChanged { value in
                        let isRightOrCtrl = (NSEvent.pressedMouseButtons & 2) != 0
                            || NSEvent.modifierFlags.contains(.control)
                        guard !isRightOrCtrl else { return }

                        let dy = abs(value.location.y - value.startLocation.y)
                        let dx = abs(value.location.x - value.startLocation.x)
                        if isHeaderReorderDragging || dy >= 4.0 || dx >= 8.0 {
                            if !isHeaderReorderDragging {
                                isHeaderReorderDragging = true
                                NSCursor.closedHand.set()
                            }
                            onHeaderDragChanged(value.startLocation, value.location)
                        }
                    }
                    .onEnded { _ in
                        let isRightOrCtrl = (NSEvent.pressedMouseButtons & 2) != 0
                            || NSEvent.modifierFlags.contains(.control)
                        if isHeaderReorderDragging {
                            isHeaderReorderDragging = false
                            NSCursor.arrow.set()
                            onHeaderDragEnded()
                        } else if !isRightOrCtrl {
                            onSelect(nil)
                        }
                    }
            )

            // Always show Pin button (even on default/first stage!)
            Button {
                onTogglePin()
            } label: {
                Image(systemName: stage.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(stage.isPinned ? Color.orange : Color.primary.opacity(controlOpacity))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(stage.isPinned ? "Unpin Stage" : "Pin Stage (persists across restarts)")

            // Always show Close button (even on the very first stage!)
            Button {
                onDissolve()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.primary.opacity(controlOpacity))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(stage.isEmpty ? "Close Empty Stage" : "Close Stage (unparks windows)")
        }
        .padding(.horizontal, 7)
        .animation(.easeOut(duration: 0.12), value: isActive)
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }

    // MARK: - Headerless Hover-Only Pin & Close (`x`) Overlay Over Thumbnail

    private var hoverThumbnailControlsOverlay: some View {
        let showControls = isHovered && !isReordering

        return HStack(spacing: 4) {
            Button {
                onTogglePin()
            } label: {
                Image(systemName: stage.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(stage.isPinned ? Color.orange : Color.white.opacity(0.95))
                    .frame(width: 20, height: 20)
                    .background(Color.black.opacity(0.62), in: Circle())
                    .overlay {
                        Circle()
                            .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.6)
                    }
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(stage.isPinned ? "Unpin Stage" : "Pin Stage (persists across restarts)")

            Button {
                onDissolve()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.95))
                    .frame(width: 20, height: 20)
                    .background(Color.black.opacity(0.62), in: Circle())
                    .overlay {
                        Circle()
                            .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.6)
                    }
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(stage.isEmpty ? "Close Empty Stage" : "Close Stage (unparks windows)")
        }
        .padding(5)
        .shadow(color: .black.opacity(0.38), radius: 4, x: 0, y: 1)
        .opacity(showControls ? 1.0 : 0.0)
        .allowsHitTesting(showControls)
        .animation(.easeOut(duration: 0.12), value: showControls)
    }

    // MARK: - Live / Active-Blurred Multi-Window Composite Preview

    @ViewBuilder
    private func compositeStagePreview(tileFrames: [UUID: CGRect]) -> some View {
        ZStack(alignment: .topLeading) {
            if stage.isEmpty {
                ZStack {
                    Color.primary.opacity(0.05)
                    VStack(spacing: 4) {
                        Image(systemName: "rectangle.dashed")
                            .font(.system(size: 16, weight: .light))
                            .foregroundStyle(.secondary)
                        Text("Empty Stage")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Color.black.opacity(0.20)

                ForEach(stage.slots) { slot in
                    if let rect = tileFrames[slot.id] {
                        slotTilePreview(slot: slot, size: rect.size)
                            .frame(width: max(12, rect.width), height: max(12, rect.height))
                            .clipped()
                            .overlay {
                                Rectangle()
                                    .strokeBorder(.white.opacity(0.14), lineWidth: 0.5)
                            }
                            .offset(x: rect.minX, y: rect.minY)
                    }
                }

                if !stage.missingSlots.isEmpty {
                    VStack {
                        Spacer()
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 8.5, weight: .bold))
                            Text("Restore")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 5)
                    }
                    .frame(width: previewSize.width, height: previewSize.height)
                }
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func slotTilePreview(slot: WindowSlot, size: CGSize) -> some View {
        let liveOrCachedImage = captureEngine.slotThumbnails[slot.id]
            ?? slot.runtimeWindowID.flatMap { captureEngine.windowThumbnails[$0] }
        let icon = captureEngine.appIcon(
            for: slot.fingerprint.bundleIdentifier,
            bundlePath: slot.fingerprint.appBundlePath
        )

        let isMultiWindow = stage.slots.count > 1
        let isTileHovered = (hoveredSlotID == slot.id)
        let isSiblingHovered = (isMultiWindow && hoveredSlotID != nil && hoveredSlotID != slot.id)
        let isFocusedTile = (isActive && focusedSlotID == slot.id)
        let isUnfocusedActiveTile = (isActive && hoveredSlotID == nil && focusedSlotID != slot.id)
        let showCenteredIcon = isActive || isTileHovered
        let centeredIconSide = min(38.0, max(20.0, min(size.width, size.height) * 0.36))

        ZStack(alignment: .center) {
            if let cgImg = liveOrCachedImage {
                Image(decorative: cgImg, scale: 1.0, orientation: .up)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: size.width, height: size.height)
                    .scaleEffect(isActive ? 1.05 : 1.0)
                    .blur(radius: isActive ? 11.0 : 0.0, opaque: true)
                    .opacity(slot.isLiveConnected ? 1.0 : 0.55)
                    .animation(.easeInOut(duration: 0.24), value: isActive)
            } else {
                ZStack {
                    LinearGradient(
                        colors: [Color.primary.opacity(0.12), Color.primary.opacity(0.05)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    if !showCenteredIcon {
                        VStack(spacing: 3) {
                            Image(nsImage: icon)
                                .resizable()
                                .frame(width: min(26, size.width * 0.42), height: min(26, size.width * 0.42))
                            if size.height > 48 {
                                Text(slot.fingerprint.windowTitle.isEmpty ? slot.fingerprint.appName : slot.fingerprint.windowTitle)
                                    .font(.system(size: 8.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.center)
                                    .padding(.horizontal, 4)
                            }
                        }
                    }
                }
                .frame(width: size.width, height: size.height)
            }

            // Soft contrast veil when active & blurred so centered app icons pop cleanly on white pages too
            Color.black
                .opacity(isActive ? 0.12 : 0.0)
                .animation(.easeInOut(duration: 0.24), value: isActive)

            // Dim non-focused windows in an active stage (or non-hovered siblings during hover) so it is always
            // crystal-clear which split/stage window currently holds live focus!
            Color.black
                .opacity(isSiblingHovered ? 0.50 : (isUnfocusedActiveTile ? 0.54 : 0.0))
                .animation(.easeOut(duration: 0.14), value: isSiblingHovered)
                .animation(.easeOut(duration: 0.16), value: isUnfocusedActiveTile)

            // Highlight the hovered split/window tile OR the currently focused tile in an active multi-window stage
            if isTileHovered {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.white.opacity(0.08))
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.85), lineWidth: 1.4)
                    .padding(0.75)
            } else if isMultiWindow && isFocusedTile {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.white.opacity(0.04))
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.58), lineWidth: 1.15)
                    .padding(0.75)
            }

            // Centered App Icon: shown over EVERY window when stage is active, OR on the hovered window tile!
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: centeredIconSide, height: centeredIconSide)
                .shadow(color: .black.opacity(0.42), radius: 6, x: 0, y: 2)
                .scaleEffect(isTileHovered ? 1.08 : (showCenteredIcon ? 1.0 : 0.80))
                .opacity(showCenteredIcon ? (isUnfocusedActiveTile ? 0.58 : 1.0) : 0.0)
                .animation(.easeInOut(duration: 0.20), value: showCenteredIcon)
                .animation(.easeOut(duration: 0.14), value: isUnfocusedActiveTile)
                .animation(.easeOut(duration: 0.12), value: isTileHovered)
        }
        .frame(width: size.width, height: size.height)
    }

    private var glassSurfaceFrostOpacity: Double {
        if isActive {
            return isHovered ? 0.86 : 0.80
        }
        if isHovered {
            return 0.46
        }
        return 0.14
    }

    private var borderGradient: LinearGradient {
        if isDropTargeted {
            return LinearGradient(
                colors: [Color.accentColor, Color.cyan.opacity(0.95)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        if isActive {
            return LinearGradient(
                colors: [Color.white.opacity(0.62), Color.primary.opacity(0.16)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        if isHovered {
            return LinearGradient(
                colors: [Color.white.opacity(0.38), Color.white.opacity(0.16)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        return LinearGradient(
            colors: [Color.white.opacity(0.22), Color.white.opacity(0.08)],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

/// Pure behind-window Gaussian frosted glass blur (`CABackdropLayer` kept at `opacity = 1.0` with AppKit's
/// opaque `fill`/`tone` layers zeroed out!) so even mostly-transparent unselected cards genuinely blur the background!
struct PureFrostedBackdropView: NSViewRepresentable {
    func makeNSView(context: Context) -> PureFrostedBackdropNSView {
        let vfx = PureFrostedBackdropNSView()
        vfx.wantsLayer = true
        vfx.material = .popover
        vfx.blendingMode = .behindWindow
        vfx.state = .active
        return vfx
    }

    func updateNSView(_ nsView: PureFrostedBackdropNSView, context: Context) {
        if nsView.state != .active {
            nsView.state = .active
        }
        nsView.stripInternalPaintKeepBackdropBlur()
    }
}

final class PureFrostedBackdropNSView: NSVisualEffectView {
    override func layout() {
        super.layout()
        stripInternalPaintKeepBackdropBlur()
    }

    override func updateLayer() {
        super.updateLayer()
        stripInternalPaintKeepBackdropBlur()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        DispatchQueue.main.async { [weak self] in
            self?.stripInternalPaintKeepBackdropBlur()
        }
    }

    func stripInternalPaintKeepBackdropBlur() {
        guard let rootSublayers = self.layer?.sublayers else { return }
        for variant in rootSublayers {
            variant.opacity = 1.0
            for sub in variant.sublayers ?? [] {
                let className = String(describing: type(of: sub))
                if className.contains("Backdrop") || sub.name == "backdrop" {
                    sub.opacity = 1.0
                } else {
                    sub.opacity = 0.0
                }
            }
        }
    }
}
