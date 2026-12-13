import AppKit
import CoreGraphics
import Foundation

func drawAppIcon(size: Int) -> NSBitmapImageRep? {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.current = nsCtx
    let ctx = nsCtx.cgContext

    let s = CGFloat(size)
    let pad = s * 0.085
    let bodyRect = CGRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let cornerRadius = bodyRect.width * 0.225

    // 1. Deep Ocean-Sapphire Glass Base Squircle
    let basePath = CGPath(roundedRect: bodyRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
    ctx.saveGState()
    ctx.addPath(basePath)
    ctx.clip()

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bgColors = [
        CGColor(red: 0.07, green: 0.13, blue: 0.28, alpha: 1.0),
        CGColor(red: 0.11, green: 0.27, blue: 0.56, alpha: 1.0),
        CGColor(red: 0.16, green: 0.48, blue: 0.78, alpha: 1.0)
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.55, 1.0]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: bodyRect.minX, y: bodyRect.minY),
            end: CGPoint(x: bodyRect.maxX, y: bodyRect.maxY),
            options: []
        )
    }

    // Specular Top-Left Glass Bloom
    let glowColors = [
        CGColor(red: 0.55, green: 0.85, blue: 1.0, alpha: 0.45),
        CGColor(red: 0.55, green: 0.85, blue: 1.0, alpha: 0.0)
    ] as CFArray
    if let radial = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
        ctx.drawRadialGradient(
            radial,
            startCenter: CGPoint(x: bodyRect.minX + bodyRect.width * 0.28, y: bodyRect.maxY - bodyRect.height * 0.2),
            startRadius: 0,
            endCenter: CGPoint(x: bodyRect.minX + bodyRect.width * 0.28, y: bodyRect.maxY - bodyRect.height * 0.2),
            endRadius: bodyRect.width * 0.72,
            options: []
        )
    }

    // 2. Main Tiled Stage Panes (Left / Center)
    let innerX = bodyRect.minX + bodyRect.width * 0.11
    let innerY = bodyRect.minY + bodyRect.height * 0.14
    let stageW = bodyRect.width * 0.53
    let stageH = bodyRect.height * 0.72
    let gap = bodyRect.width * 0.035
    let halfH = (stageH - gap) * 0.5
    let tileCR = bodyRect.width * 0.055

    let topTile = CGRect(x: innerX, y: innerY + halfH + gap, width: stageW, height: halfH)
    let botTile = CGRect(x: innerX, y: innerY, width: stageW, height: halfH)

    for (idx, r) in [topTile, botTile].enumerated() {
        let p = CGPath(roundedRect: r, cornerWidth: tileCR, cornerHeight: tileCR, transform: nil)
        ctx.addPath(p)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: idx == 0 ? 0.88 : 0.62))
        ctx.fillPath()
    }

    // 3. Cascading Right-Side Stage Thumbnail Cards
    let railX = innerX + stageW + bodyRect.width * 0.055
    let cardW = bodyRect.width * 0.195
    let cardH = bodyRect.height * 0.205
    let cardCR = bodyRect.width * 0.042
    let ys: [CGFloat] = [
        innerY + stageH - cardH,
        innerY + (stageH - cardH) * 0.5,
        innerY
    ]
    let alphas: [CGFloat] = [0.96, 0.65, 0.42]

    for (y, alpha) in zip(ys, alphas) {
        let r = CGRect(x: railX, y: y, width: cardW, height: cardH)
        let p = CGPath(roundedRect: r, cornerWidth: cardCR, cornerHeight: cardCR, transform: nil)
        ctx.addPath(p)
        ctx.setFillColor(CGColor(red: 0.88, green: 0.96, blue: 1.0, alpha: alpha))
        ctx.fillPath()
    }

    ctx.restoreGState()

    // Outer Glass Rim Highlight
    ctx.addPath(basePath)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.42))
    ctx.setLineWidth(max(1.0, s * 0.012))
    ctx.strokePath()

    return rep
}

let args = CommandLine.arguments
guard args.count >= 2 else {
    fputs("Usage: generate_icon.swift <output.icns>\n", stderr)
    exit(1)
}

let outputICNS = URL(fileURLWithPath: args[1])
let iconsetDir = outputICNS.deletingLastPathComponent().appendingPathComponent("AppIcon.iconset", isDirectory: true)
try? FileManager.default.removeItem(at: iconsetDir)
try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)

let specs: [(name: String, pixels: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for spec in specs {
    if let rep = drawAppIcon(size: spec.pixels),
       let png = rep.representation(using: .png, properties: [:]) {
        try png.write(to: iconsetDir.appendingPathComponent(spec.name))
    }
}

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconsetDir.path, "-o", outputICNS.path]
try proc.run()
proc.waitUntilExit()
try? FileManager.default.removeItem(at: iconsetDir)
exit(proc.terminationStatus)
