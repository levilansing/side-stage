import SwiftUI

public struct TransitionProxyOverlayView: View {
    private let coordinator = StageCoordinator.shared
    private let captureEngine = ThumbnailCaptureEngine.shared

    public init() {}

    public var body: some View {
        let overlayGlobalCG = coordinator.primaryVisibleDisplayCGRect

        ZStack(alignment: .topLeading) {
            Color.clear

            // 1. 120Hz GPU-Transform Stage-Switch Ease-Out + Linear Fade & Browser Crossfade Virtual Windows
            ForEach(coordinator.activeTransitions) { item in
                TransitionProxyItemView(item: item, overlayGlobalCG: overlayGlobalCG)
            }

            // 2. Live Stage Width / Split-Screen Resize Preview Outline & Readout Pill
            if let badge = coordinator.liveResizeStatusBadge {
                let isSplitBoth = coordinator.settings.isFullSplitScreenActive

                ForEach(StageSide.allCases) { side in
                    let matchesSide = isSplitBoth
                        ? coordinator.settings.isSideEnabled(side)
                        : (coordinator.settings.isSideEnabled(side) && badge.hasPrefix(side.displayName))

                    if matchesSide {
                        let geom = coordinator.geometry(for: side)
                        let localStage = ScreenCoordinateConverter.globalCGToOverlayLocal(
                            geom.stageWindowCGRect,
                            overlayGlobalCGRect: overlayGlobalCG
                        )

                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.accentColor.opacity(0.07))
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.accentColor.opacity(0.80), style: StrokeStyle(lineWidth: 2, dash: [8, 5]))

                            if !isSplitBoth {
                                Text(badge)
                                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 8)
                                    .background(Color.accentColor.opacity(0.18), in: Capsule())
                                    .glassEffect(.regular, in: Capsule())
                            }
                        }
                        .frame(width: localStage.width, height: localStage.height)
                        .offset(x: localStage.minX, y: localStage.minY)
                    }
                }

                if isSplitBoth {
                    let rightGeom = coordinator.geometry(for: .right)
                    let seamLocalX = rightGeom.stageWindowCGRect.minX - overlayGlobalCG.minX
                    let seamLocalY = rightGeom.stageWindowCGRect.midY - overlayGlobalCG.minY
                    Text(badge)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(Color.accentColor.opacity(0.24), in: Capsule())
                        .glassEffect(.regular, in: Capsule())
                        .position(x: seamLocalX, y: seamLocalY)
                }
            }

            // 3. Real-Time Dotted Line & Split Preview When Resizing In-Stage Horizontal or Vertical Splits!
            if let splitPreview = coordinator.activeSplitResizePreview {
                SplitResizeDottedPreviewOverlay(
                    splitPreview: splitPreview,
                    overlayGlobalCG: overlayGlobalCG
                )
            }

            // 4. Real-Time Dotted Preview When Resizing a Cross-Stage Pinned Window (Vertically or Horizontally)!
            if let pinnedPreview = coordinator.activePinnedResizePreview {
                PinnedResizeDottedPreviewOverlay(
                    pinnedPreview: pinnedPreview,
                    overlayGlobalCG: overlayGlobalCG
                )
            }

            // 5. Live Recommendation Split Overlay When Mashing a Dragged Window Against Top/Bottom of a Stage Area!
            if coordinator.dragMonitor.isDraggingWindow,
               let target = coordinator.dragMonitor.composerTarget,
               case .pinAcrossAllStages(let edge) = target.operation {
                PinAcrossAllStagesDropRecommendationOverlay(
                    side: target.side,
                    edge: edge,
                    overlayGlobalCG: overlayGlobalCG
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct PinAcrossAllStagesDropRecommendationOverlay: View {
    let side: StageSide
    let edge: PinnedStageEdge
    let overlayGlobalCG: CGRect

    private let coordinator = StageCoordinator.shared
    private let captureEngine = ThumbnailCaptureEngine.shared

    var body: some View {
        let geom = coordinator.geometry(for: side)
        let initFrame = coordinator.dragMonitor.draggedInitialWindowFrame
        let wasFullStage = (coordinator.dragMonitor.draggedOriginStageID != nil
            && abs(initFrame.height - geom.stageWindowCGRect.height) <= 14.0)
        let (pinGlobal, remGlobal) = CrossStagePinLayout.computePreviewRects(
            edge: edge,
            windowCurrentHeight: initFrame.height,
            isAlreadyFullStageWindow: wasFullStage,
            stageWindowCGRect: geom.stageWindowCGRect,
            gap: max(4.0, CGFloat(coordinator.settings.windowGap))
        )
        let pinLocal = ScreenCoordinateConverter.globalCGToOverlayLocal(pinGlobal, overlayGlobalCGRect: overlayGlobalCG)
        let remLocal = ScreenCoordinateConverter.globalCGToOverlayLocal(remGlobal, overlayGlobalCGRect: overlayGlobalCG)
        let appIcon = captureEngine.appIcon(for: coordinator.dragMonitor.draggedBundleID)
        let appName = coordinator.dragMonitor.draggedAppName

        ZStack(alignment: .topLeading) {
            // Remaining Stage Split Area (reserved for each stage's windows as you switch stages)
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.06))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            Color.white.opacity(0.45),
                            style: StrokeStyle(lineWidth: 1.6, dash: [8, 6])
                        )
                }
                .overlay {
                    HStack(spacing: 6) {
                        Image(systemName: "squares.below.rectangle")
                            .font(.system(size: 12, weight: .semibold))
                        Text("All \(side.displayName) Windows Reorganize Here")
                            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .glassEffect(.regular, in: Capsule())
                }
                .frame(width: max(40, remLocal.width), height: max(40, remLocal.height))
                .offset(x: remLocal.minX, y: remLocal.minY)

            // Proposed Cross-Stage Pinned Split Area (`max(windowHeight, 1/2 stageHeight)`)
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.orange.opacity(0.24), Color.accentColor.opacity(0.18)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            Color.orange.opacity(0.92),
                            style: StrokeStyle(lineWidth: 2.5, dash: [9, 5])
                        )
                }
                .overlay {
                    VStack(spacing: 8) {
                        HStack(spacing: 8) {
                            Image(nsImage: appIcon)
                                .resizable()
                                .frame(width: 26, height: 26)
                            Image(systemName: "pin.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.orange)
                            Text("Pin \(appName) Across All Stages (\(edge.displayName))")
                                .font(.system(size: 14, weight: .bold, design: .rounded))
                        }
                        Text("Release to reserve split across all stages · Stays visible on stage switch · Resize vertically or horizontally anytime")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(color: .black.opacity(0.28), radius: 12, x: 0, y: 4)
                    .padding(16)
                }
                .frame(width: max(40, pinLocal.width), height: max(40, pinLocal.height))
                .offset(x: pinLocal.minX, y: pinLocal.minY)
        }
    }
}

private struct PinnedResizeDottedPreviewOverlay: View {
    let pinnedPreview: PinnedResizePreviewState
    let overlayGlobalCG: CGRect

    var body: some View {
        let pinLocal = ScreenCoordinateConverter.globalCGToOverlayLocal(
            pinnedPreview.pinnedRect,
            overlayGlobalCGRect: overlayGlobalCG
        )
        let remLocal = ScreenCoordinateConverter.globalCGToOverlayLocal(
            pinnedPreview.remainingRect,
            overlayGlobalCGRect: overlayGlobalCG
        )

        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.accentColor.opacity(0.05))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(
                            Color.accentColor.opacity(0.45),
                            style: StrokeStyle(lineWidth: 1.5, dash: [7, 5])
                        )
                }
                .frame(width: max(20, remLocal.width), height: max(20, remLocal.height))
                .offset(x: remLocal.minX, y: remLocal.minY)

            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.orange.opacity(0.10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(
                            Color.orange.opacity(0.88),
                            style: StrokeStyle(lineWidth: 2.2, dash: [6, 5])
                        )
                }
                .frame(width: max(20, pinLocal.width), height: max(20, pinLocal.height))
                .offset(x: pinLocal.minX, y: pinLocal.minY)

            Text(pinnedPreview.label)
                .font(.system(size: 12.5, weight: .bold, design: .rounded).monospacedDigit())
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.28), in: Capsule())
                .glassEffect(.regular, in: Capsule())
                .shadow(color: .black.opacity(0.28), radius: 8, x: 0, y: 3)
                .position(x: pinLocal.midX, y: pinLocal.midY)
        }
    }
}

private struct SplitResizeDottedPreviewOverlay: View {
    let splitPreview: SplitResizePreviewState
    let overlayGlobalCG: CGRect

    var body: some View {
        let localContainer = ScreenCoordinateConverter.globalCGToOverlayLocal(
            splitPreview.containerBounds,
            overlayGlobalCGRect: overlayGlobalCG
        )
        let r = CGFloat(splitPreview.ratio)
        let firstPct = Int(round(splitPreview.ratio * 100))
        let secondPct = 100 - firstPct

        let firstRect: CGRect = {
            switch splitPreview.axis {
            case .horizontal:
                let w = round(localContainer.width * r)
                return CGRect(x: localContainer.minX, y: localContainer.minY, width: w, height: localContainer.height)
            case .vertical:
                let h = round(localContainer.height * r)
                return CGRect(x: localContainer.minX, y: localContainer.minY, width: localContainer.width, height: h)
            }
        }()

        let secondRect: CGRect = {
            switch splitPreview.axis {
            case .horizontal:
                return CGRect(
                    x: firstRect.maxX,
                    y: localContainer.minY,
                    width: max(10, localContainer.maxX - firstRect.maxX),
                    height: localContainer.height
                )
            case .vertical:
                return CGRect(
                    x: localContainer.minX,
                    y: firstRect.maxY,
                    width: localContainer.width,
                    height: max(10, localContainer.maxY - firstRect.maxY)
                )
            }
        }()

        let lineStart: CGPoint = (splitPreview.axis == .horizontal)
            ? CGPoint(x: firstRect.maxX, y: localContainer.minY)
            : CGPoint(x: localContainer.minX, y: firstRect.maxY)
        let lineEnd: CGPoint = (splitPreview.axis == .horizontal)
            ? CGPoint(x: firstRect.maxX, y: localContainer.maxY)
            : CGPoint(x: localContainer.maxX, y: firstRect.maxY)
        let pillCenter = CGPoint(
            x: (lineStart.x + lineEnd.x) * 0.5,
            y: (lineStart.y + lineEnd.y) * 0.5
        )

        ZStack(alignment: .topLeading) {
            ForEach([0, 1], id: \.self) { idx in
                let pane = (idx == 0) ? firstRect : secondRect
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.accentColor.opacity(0.06))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(
                                Color.accentColor.opacity(0.55),
                                style: StrokeStyle(lineWidth: 1.5, dash: [7, 5])
                            )
                    }
                    .frame(width: pane.width, height: pane.height)
                    .offset(x: pane.minX, y: pane.minY)
            }

            // High-visibility dotted separation line showing exact new split position!
            Path { path in
                path.move(to: lineStart)
                path.addLine(to: lineEnd)
            }
            .stroke(
                Color.black.opacity(0.45),
                style: StrokeStyle(lineWidth: 4.5, lineCap: .round)
            )

            Path { path in
                path.move(to: lineStart)
                path.addLine(to: lineEnd)
            }
            .stroke(
                Color.white,
                style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [5, 6])
            )

            Text("\(firstPct)%  ·  \(secondPct)%")
                .font(.system(size: 12.5, weight: .bold, design: .rounded).monospacedDigit())
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.28), in: Capsule())
                .glassEffect(.regular, in: Capsule())
                .shadow(color: .black.opacity(0.28), radius: 8, x: 0, y: 3)
                .position(x: pillCenter.x, y: pillCenter.y)
        }
    }
}

private struct TransitionProxyItemView: View {
    let item: TransitionProxyItem
    let overlayGlobalCG: CGRect
    private let captureEngine = ThumbnailCaptureEngine.shared

    var body: some View {
        let fromLocal = ScreenCoordinateConverter.globalCGToOverlayLocal(
            item.fromGlobalCGRect,
            overlayGlobalCGRect: overlayGlobalCG
        )
        let toLocal = ScreenCoordinateConverter.globalCGToOverlayLocal(
            item.toGlobalCGRect,
            overlayGlobalCGRect: overlayGlobalCG
        )

        // Render once at full high-res size and animate pure GPU `scaleEffect` + `offset`
        // so CoreAnimation interpolates at locked 120Hz without per-frame SwiftUI layout passes!
        let baseWidth = max(24.0, max(fromLocal.width, toLocal.width))
        let baseHeight = max(24.0, max(fromLocal.height, toLocal.height))
        let currentLocal = item.animateToTarget ? toLocal : fromLocal
        let scaleX = max(0.01, currentLocal.width / baseWidth)
        let scaleY = max(0.01, currentLocal.height / baseHeight)

        virtualWindowProxyCard(size: CGSize(width: baseWidth, height: baseHeight))
            .frame(width: baseWidth, height: baseHeight)
            // Flatten into a single GPU layer BEFORE applying `.opacity` so dark windows (e.g. Discord)
            // never bleed through to any backing layer during the linear fade!
            .compositingGroup()
            .opacity(item.fadeOutProxy ? 0.0 : (item.animateToTarget ? item.targetOpacity : 1.0))
            .animation(
                item.linearFadeDuringFlight
                    ? .linear(duration: item.animationDuration)
                    : .easeOut(duration: 0.065),
                value: item.fadeOutProxy
            )
            .scaleEffect(x: scaleX, y: scaleY, anchor: .topLeading)
            .offset(x: currentLocal.minX, y: currentLocal.minY)
            // Fast Ease-Out (`easeOutQuint`): launches immediately off the sidebar icon at peak velocity
            // and smoothly slows down into full view as the linear opacity fade reaches 0.0!
            .animation(
                .timingCurve(0.22, 1.0, 0.36, 1.0, duration: item.animationDuration),
                value: item.animateToTarget
            )
    }

    @ViewBuilder
    private func virtualWindowProxyCard(size: CGSize) -> some View {
        let winShape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let hasCapturedPixels = (item.beforeImage != nil || item.afterImage != nil)

        ZStack(alignment: .topLeading) {
            if !hasCapturedPixels {
                // Dark neutral smoked ghost fallback ONLY when no window backing store exists yet
                // (never bright white `.windowBackgroundColor`, which flashed white behind dark apps like Discord!)
                let icon = captureEngine.appIcon(for: item.appIconBundleID)
                ZStack {
                    LinearGradient(
                        colors: [
                            Color(white: 0.16, opacity: 0.94),
                            Color(white: 0.11, opacity: 0.94)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    VStack(spacing: 12) {
                        Image(nsImage: icon)
                            .resizable()
                            .frame(width: min(84, size.width * 0.22), height: min(84, size.width * 0.22))
                            .shadow(color: .black.opacity(0.35), radius: 8, x: 0, y: 4)
                        if !item.title.isEmpty {
                            Text(item.title)
                                .font(.system(size: 15, weight: .semibold, design: .rounded))
                                .foregroundStyle(.white.opacity(0.90))
                                .lineLimit(1)
                                .padding(.horizontal, 24)
                        }
                    }
                }
                .frame(width: size.width, height: size.height)
            }

            if let before = item.beforeImage {
                Image(decorative: before, scale: 1.0, orientation: .up)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: size.width, height: size.height)
                    .opacity(item.showAfterImage && item.afterImage != nil ? 0.0 : 1.0)
            }

            if let after = item.afterImage {
                Image(decorative: after, scale: 1.0, orientation: .up)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: size.width, height: size.height)
                    .opacity(item.showAfterImage ? 1.0 : 0.0)
            }
        }
        .clipShape(winShape)
        .overlay {
            winShape.strokeBorder(.white.opacity(0.09), lineWidth: 0.75)
        }
        .shadow(color: .black.opacity(0.22), radius: 14, x: 0, y: 6)
    }
}
