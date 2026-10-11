// Renders the app icon: a glass sidebar of workspace cards beside BSP-tiled windows.
// Usage: swift scripts/make-icon.swift   (writes Support/AppIcon.icns)
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let canvas: CGFloat = 1024
/// Shadow offsets and blur are in device pixels, unaffected by the context's transform.
var deviceScale: CGFloat = 1

/// A drop shadow below the shape, given in 1024-grid points.
func shadow(_ ctx: CGContext, down: CGFloat, blur: CGFloat, _ shade: CGColor) {
    ctx.setShadow(offset: CGSize(width: 0, height: -down * deviceScale), blur: blur * deviceScale, color: shade)
}

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// macOS icon body: a superellipse ("squircle") on the 1024 grid, 824 pt wide.
func squircle(_ rect: CGRect, exponent n: CGFloat = 5) -> CGPath {
    let path = CGMutablePath()
    let a = rect.width / 2, b = rect.height / 2, c = CGPoint(x: rect.midX, y: rect.midY)
    let steps = 720
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
        let ct = cos(t), st = sin(t)
        let x = c.x + a * (ct >= 0 ? 1 : -1) * pow(abs(ct), 2 / n)
        let y = c.y + b * (st >= 0 ? 1 : -1) * pow(abs(st), 2 / n)
        i == 0 ? path.move(to: CGPoint(x: x, y: y)) : path.addLine(to: CGPoint(x: x, y: y))
    }
    path.closeSubpath()
    return path
}

func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func linear(_ ctx: CGContext, _ colors: [CGColor], from: CGPoint, to: CGPoint) {
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil)!
    ctx.drawLinearGradient(gradient, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

func radial(_ ctx: CGContext, _ colors: [CGColor], center: CGPoint, radius: CGFloat) {
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil)!
    ctx.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
}

/// A frosted pane: translucent fill, top highlight, hairline edge.
func glass(_ ctx: CGContext, _ path: CGPath, fill: CGFloat, edge: CGFloat) {
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let box = path.boundingBox
    linear(ctx, [color(0xFFFFFF, fill + 0.08), color(0xFFFFFF, fill)], from: CGPoint(x: box.midX, y: box.minY),
           to: CGPoint(x: box.midX, y: box.maxY))
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(path)
    ctx.setStrokeColor(color(0xFFFFFF, edge))
    ctx.setLineWidth(3)
    ctx.strokePath()
    ctx.restoreGState()
}

/// An app window tile with a title bar strip; `lights` adds the traffic lights of the focused window.
func window(_ ctx: CGContext, _ rect: CGRect, radius: CGFloat, tint: UInt32, lights: Bool, scale: CGFloat = 1) {
    let path = rounded(rect, radius)
    ctx.saveGState()
    shadow(ctx, down: 10 * scale, blur: 26 * scale, color(0x050A1E, 0.35))
    ctx.addPath(path)
    ctx.setFillColor(color(0xFFFFFF))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    linear(ctx, [color(0xFFFFFF), color(tint)], from: CGPoint(x: rect.midX, y: rect.minY), to: CGPoint(x: rect.midX, y: rect.maxY))
    let bar = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: 46 * scale)
    ctx.setFillColor(color(0xFFFFFF, 0.75))
    ctx.fill(bar)
    ctx.setFillColor(color(0x1B2A4E, 0.08))
    ctx.fill(CGRect(x: rect.minX, y: bar.maxY - 2 * scale, width: rect.width, height: 2 * scale))
    // Content lines.
    let inset = 30 * scale
    var y = bar.maxY + 36 * scale
    let widths: [CGFloat] = [0.58, 0.82, 0.66, 0.74, 0.46]
    for (i, share) in widths.enumerated() where y + 16 * scale < rect.maxY - 30 * scale {
        ctx.addPath(rounded(CGRect(x: rect.minX + inset, y: y, width: (rect.width - 2 * inset) * share, height: 16 * scale), 8 * scale))
        ctx.setFillColor(color(0x1B2A4E, i == 0 ? 0.24 : 0.10))
        ctx.fillPath()
        y += 44 * scale
    }
    ctx.restoreGState()

    if lights {
        let colors: [UInt32] = [0xFF5F57, 0xFEBC2E, 0x28C840]
        for (n, hex) in colors.enumerated() {
            let d = 16 * scale
            ctx.setFillColor(color(hex))
            ctx.fillEllipse(in: CGRect(x: rect.minX + 22 * scale + CGFloat(n) * 26 * scale, y: bar.midY - d / 2, width: d, height: d))
        }
    }
}

func draw(_ ctx: CGContext) {
    // Work top-down in the 1024 grid.
    ctx.translateBy(x: 0, y: canvas)
    ctx.scaleBy(x: 1, y: -1)

    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = squircle(body)

    // Drop shadow of the body.
    ctx.saveGState()
    shadow(ctx, down: 14, blur: 30, color(0x000000, 0.32))
    ctx.addPath(shape)
    ctx.setFillColor(color(0x13204A))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    // Wallpaper: deep blue with a bright sky glow top-left and a warm dusk glow bottom-right.
    linear(ctx, [color(0x2C5BD8), color(0x162B6E), color(0x0D1638)], from: CGPoint(x: 160, y: 120), to: CGPoint(x: 880, y: 920))
    radial(ctx, [color(0x7FC4FF, 0.75), color(0x7FC4FF, 0)], center: CGPoint(x: 230, y: 170), radius: 560)
    radial(ctx, [color(0xFF9E7A, 0.42), color(0xFF9E7A, 0)], center: CGPoint(x: 900, y: 930), radius: 520)

    let pad: CGFloat = 70
    let inner = body.insetBy(dx: pad, dy: pad + 6)
    let gap: CGFloat = 22

    // Sidebar.
    let sidebarWidth: CGFloat = 176
    let sidebar = CGRect(x: inner.minX, y: inner.minY, width: sidebarWidth, height: inner.height)
    glass(ctx, rounded(sidebar, 44), fill: 0.16, edge: 0.42)

    let cardInset: CGFloat = 18
    let cardWidth = sidebar.width - 2 * cardInset
    let cardHeight: CGFloat = 132
    for n in 0..<4 {
        let card = CGRect(x: sidebar.minX + cardInset, y: sidebar.minY + cardInset + 6 + CGFloat(n) * (cardHeight + 26),
                          width: cardWidth, height: cardHeight)
        guard card.maxY < sidebar.maxY - cardInset else { break }
        let active = n == 0
        ctx.addPath(rounded(card, 22))
        ctx.setFillColor(color(0xFFFFFF, active ? 0.30 : 0.14))
        ctx.fillPath()
        // Miniature layouts: BSP on the active card, a single window or a split elsewhere.
        let m = card.insetBy(dx: 14, dy: 14)
        let tiles: [CGRect]
        switch n {
        case 0:
            let half = (m.width - 8) / 2
            tiles = [CGRect(x: m.minX, y: m.minY, width: half, height: m.height),
                     CGRect(x: m.minX + half + 8, y: m.minY, width: half, height: (m.height - 8) / 2),
                     CGRect(x: m.minX + half + 8, y: m.minY + (m.height + 8) / 2, width: half, height: (m.height - 8) / 2)]
        case 1:
            tiles = [m.insetBy(dx: 10, dy: 6)]
        default:
            let half = (m.width - 8) / 2
            tiles = [CGRect(x: m.minX, y: m.minY, width: half, height: m.height),
                     CGRect(x: m.minX + half + 8, y: m.minY, width: half, height: m.height)]
        }
        for tile in tiles {
            ctx.addPath(rounded(tile, 7))
            ctx.setFillColor(color(0xFFFFFF, active ? 0.92 : 0.55))
            ctx.fillPath()
        }
        if active {
            ctx.addPath(rounded(card.insetBy(dx: -7, dy: -7), 29))
            ctx.setStrokeColor(color(0x5AB2FF))
            ctx.setLineWidth(7)
            ctx.strokePath()
        }
    }

    // BSP window area: one large window, two stacked on the right.
    let area = CGRect(x: sidebar.maxX + gap, y: inner.minY, width: inner.maxX - sidebar.maxX - gap, height: inner.height)
    let leftWidth = (area.width - gap) * 0.54
    let rightWidth = area.width - gap - leftWidth
    let topHeight = (area.height - gap) * 0.5
    window(ctx, CGRect(x: area.minX, y: area.minY, width: leftWidth, height: area.height), radius: 40, tint: 0xE4EEFF, lights: true)
    window(ctx, CGRect(x: area.minX + leftWidth + gap, y: area.minY, width: rightWidth, height: topHeight),
           radius: 36, tint: 0xDDF4F4, lights: false)
    window(ctx, CGRect(x: area.minX + leftWidth + gap, y: area.minY + topHeight + gap, width: rightWidth, height: area.height - topHeight - gap),
           radius: 36, tint: 0xFBE6E0, lights: false)

    // Specular rim along the top of the body.
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    linear(ctx, [color(0xFFFFFF, 0.22), color(0xFFFFFF, 0)], from: CGPoint(x: 512, y: 100), to: CGPoint(x: 512, y: 300))
    ctx.restoreGState()
    ctx.addPath(shape)
    ctx.setStrokeColor(color(0xFFFFFF, 0.18))
    ctx.setLineWidth(2)
    ctx.strokePath()
}

func render(size: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    deviceScale = CGFloat(size) / canvas
    ctx.scaleBy(x: CGFloat(size) / canvas, y: CGFloat(size) / canvas)
    draw(ctx)
    return ctx.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) {
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
}

// Run from the repository root.
let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset", isDirectory: true)
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    writePNG(render(size: base), to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    writePNG(render(size: base * 2), to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
writePNG(render(size: 1024), to: root.appendingPathComponent("Support/AppIcon-1024.png"))

let output = root.appendingPathComponent("Support/AppIcon.icns")
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try iconutil.run()
iconutil.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
print(iconutil.terminationStatus == 0 ? "Wrote \(output.path)" : "iconutil failed")
