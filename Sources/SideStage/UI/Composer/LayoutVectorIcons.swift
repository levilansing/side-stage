import SwiftUI

// MARK: - Brand Vector Glyph (Menu Bar & Headers)

public struct StageBrandGlyph: View {
    public var size: CGFloat = 18
    public var isActive: Bool = true

    public init(size: CGFloat = 18, isActive: Bool = true) {
        self.size = size
        self.isActive = isActive
    }

    public var body: some View {
        Canvas { context, canvasSize in
            let w = canvasSize.width
            let h = canvasSize.height
            let strokeColor: Color = isActive ? .primary : .secondary

            // Main Stage Window Pane (Left 64%)
            let stageRect = CGRect(x: w * 0.08, y: h * 0.14, width: w * 0.56, height: h * 0.72)
            let stagePath = Path(roundedRect: stageRect, cornerRadius: w * 0.13)
            context.fill(stagePath, with: .color(strokeColor.opacity(0.18)))
            context.stroke(stagePath, with: .color(strokeColor), lineWidth: max(1.3, w * 0.085))

            // Subtle internal split bar inside main pane
            var splitLine = Path()
            splitLine.move(to: CGPoint(x: stageRect.minX + 2, y: stageRect.midY))
            splitLine.addLine(to: CGPoint(x: stageRect.maxX - 2, y: stageRect.midY))
            context.stroke(splitLine, with: .color(strokeColor.opacity(0.55)), lineWidth: max(1.0, w * 0.06))

            // Right-side stacked Stage Thumbnails (3 crisp mini cards)
            let railX = w * 0.72
            let thumbW = w * 0.20
            let thumbH = h * 0.19
            let ys: [CGFloat] = [h * 0.15, h * 0.405, h * 0.66]
            for (i, y) in ys.enumerated() {
                let r = CGRect(x: railX, y: y, width: thumbW, height: thumbH)
                let p = Path(roundedRect: r, cornerRadius: w * 0.05)
                context.fill(p, with: .color(strokeColor.opacity(i == 0 ? 0.92 : 0.42)))
            }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Crisp Vector Layout Diagram Icons

public struct LayoutOperationVectorIcon: View {
    public let operation: LayoutDropOperation
    public var isSelected: Bool = false
    public var size: CGSize = CGSize(width: 30, height: 22)

    public init(
        operation: LayoutDropOperation,
        isSelected: Bool = false,
        size: CGSize = CGSize(width: 30, height: 22)
    ) {
        self.operation = operation
        self.isSelected = isSelected
        self.size = size
    }

    public var body: some View {
        Canvas { context, s in
            let pad: CGFloat = 1.5
            let gap: CGFloat = 2.2
            let cr: CGFloat = 3.2
            let outer = CGRect(x: pad, y: pad, width: s.width - pad * 2, height: s.height - pad * 2)

            let accentFill: Color = isSelected ? .accentColor : .primary.opacity(0.85)
            let secondaryFill: Color = isSelected ? .primary.opacity(0.32) : .primary.opacity(0.22)
            let borderStroke: Color = isSelected ? .accentColor : .primary.opacity(0.55)

            func drawTile(_ rect: CGRect, highlighted: Bool) {
                let p = Path(roundedRect: rect, cornerRadius: cr)
                context.fill(p, with: .color(highlighted ? accentFill : secondaryFill))
                context.stroke(p, with: .color(highlighted ? borderStroke : .primary.opacity(0.28)), lineWidth: 1.0)
            }

            switch operation {
            case .newStage:
                let p = Path(roundedRect: outer, cornerRadius: cr + 1)
                context.fill(p, with: .color(accentFill.opacity(0.20)))
                context.stroke(
                    p,
                    with: .color(borderStroke),
                    style: StrokeStyle(lineWidth: 1.25, dash: [3, 2])
                )
                // Crisp '+' center glyph
                let cx = outer.midX
                let cy = outer.midY
                let arm: CGFloat = min(outer.width, outer.height) * 0.24
                var plus = Path()
                plus.move(to: CGPoint(x: cx - arm, y: cy))
                plus.addLine(to: CGPoint(x: cx + arm, y: cy))
                plus.move(to: CGPoint(x: cx, y: cy - arm))
                plus.addLine(to: CGPoint(x: cx, y: cy + arm))
                context.stroke(plus, with: .color(accentFill), style: StrokeStyle(lineWidth: 1.7, lineCap: .round))

            case .fillEmptyStage:
                drawTile(outer, highlighted: true)

            case .splitStage(let axis, let insertFirst), .splitTile(_, let axis, let insertFirst):
                switch axis {
                case .horizontal:
                    let halfW = (outer.width - gap) * 0.5
                    let leftR = CGRect(x: outer.minX, y: outer.minY, width: halfW, height: outer.height)
                    let rightR = CGRect(x: outer.minX + halfW + gap, y: outer.minY, width: halfW, height: outer.height)
                    drawTile(leftR, highlighted: insertFirst)
                    drawTile(rightR, highlighted: !insertFirst)

                case .vertical:
                    let halfH = (outer.height - gap) * 0.5
                    let topR = CGRect(x: outer.minX, y: outer.minY, width: outer.width, height: halfH)
                    let botR = CGRect(x: outer.minX, y: outer.minY + halfH + gap, width: outer.width, height: halfH)
                    drawTile(topR, highlighted: insertFirst)
                    drawTile(botR, highlighted: !insertFirst)
                }

            case .applyPreset(let preset):
                switch preset {
                case .sideBySide:
                    let halfW = (outer.width - gap) * 0.5
                    drawTile(CGRect(x: outer.minX, y: outer.minY, width: halfW, height: outer.height), highlighted: false)
                    drawTile(CGRect(x: outer.minX + halfW + gap, y: outer.minY, width: halfW, height: outer.height), highlighted: true)

                case .stacked:
                    let halfH = (outer.height - gap) * 0.5
                    drawTile(CGRect(x: outer.minX, y: outer.minY, width: outer.width, height: halfH), highlighted: false)
                    drawTile(CGRect(x: outer.minX, y: outer.minY + halfH + gap, width: outer.width, height: halfH), highlighted: true)

                case .mainLeftStackRight:
                    let leftW = (outer.width - gap) * 0.55
                    let rightW = outer.width - gap - leftW
                    let halfH = (outer.height - gap) * 0.5
                    drawTile(CGRect(x: outer.minX, y: outer.minY, width: leftW, height: outer.height), highlighted: false)
                    drawTile(CGRect(x: outer.minX + leftW + gap, y: outer.minY, width: rightW, height: halfH), highlighted: false)
                    drawTile(CGRect(x: outer.minX + leftW + gap, y: outer.minY + halfH + gap, width: rightW, height: halfH), highlighted: true)

                case .mainTopSplitBottom:
                    let topH = (outer.height - gap) * 0.55
                    let botH = outer.height - gap - topH
                    let halfW = (outer.width - gap) * 0.5
                    drawTile(CGRect(x: outer.minX, y: outer.minY, width: outer.width, height: topH), highlighted: false)
                    drawTile(CGRect(x: outer.minX, y: outer.minY + topH + gap, width: halfW, height: botH), highlighted: false)
                    drawTile(CGRect(x: outer.minX + halfW + gap, y: outer.minY + topH + gap, width: halfW, height: botH), highlighted: true)

                case .grid:
                    let halfW = (outer.width - gap) * 0.5
                    let halfH = (outer.height - gap) * 0.5
                    drawTile(CGRect(x: outer.minX, y: outer.minY, width: halfW, height: halfH), highlighted: false)
                    drawTile(CGRect(x: outer.minX + halfW + gap, y: outer.minY, width: halfW, height: halfH), highlighted: false)
                    drawTile(CGRect(x: outer.minX, y: outer.minY + halfH + gap, width: halfW, height: halfH), highlighted: false)
                    drawTile(CGRect(x: outer.minX + halfW + gap, y: outer.minY + halfH + gap, width: halfW, height: halfH), highlighted: true)
                }

            case .swapSlots:
                let halfW = (outer.width - gap) * 0.5
                drawTile(CGRect(x: outer.minX, y: outer.minY, width: halfW, height: outer.height), highlighted: true)
                drawTile(CGRect(x: outer.minX + halfW + gap, y: outer.minY, width: halfW, height: outer.height), highlighted: true)

            case .pinAcrossAllStages(let edge):
                let halfH = (outer.height - gap) * 0.5
                let topR = CGRect(x: outer.minX, y: outer.minY, width: outer.width, height: halfH)
                let botR = CGRect(x: outer.minX, y: outer.minY + halfH + gap, width: outer.width, height: halfH)
                drawTile(topR, highlighted: edge == .top)
                drawTile(botR, highlighted: edge == .bottom)
            }
        }
        .frame(width: size.width, height: size.height)
    }
}
