// Renders the app icon: the hold-⌥ overview, a beam of light on the selected workspace card, and
// the menu bar marks below it.
// Usage: swift scripts/make-icon.swift   (writes Support/AppIcon.icns)
import AppKit
import CoreGraphics
import CoreImage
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

/// A soft-edged copy of whatever `paint` draws, blurred by `radius` 1024-grid points.
func blurred(_ ctx: CGContext, radius: CGFloat, _ paint: (CGContext) -> Void) {
    let size = Int(canvas * deviceScale)
    let layer = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    layer.scaleBy(x: deviceScale, y: deviceScale)
    layer.translateBy(x: 0, y: canvas)
    layer.scaleBy(x: 1, y: -1)
    paint(layer)
    let input = CIImage(cgImage: layer.makeImage()!)
    let blur = input.clampedToExtent().applyingGaussianBlur(sigma: Double(radius * deviceScale)).cropped(to: input.extent)
    let output = CIContext().createCGImage(blur, from: input.extent)!
    // The image is drawn in device space, below the grid transform.
    ctx.saveGState()
    ctx.concatenate(ctx.ctm.inverted())
    ctx.draw(output, in: CGRect(x: 0, y: 0, width: size, height: size))
    ctx.restoreGState()
}

/// A workspace card: its desktop and the windows on it, in `tiles` shares of the card.
func card(_ ctx: CGContext, _ rect: CGRect, tiles: [CGRect], wallpaper: (UInt32, UInt32), dim: CGFloat) {
    let radius = rect.width * 0.07
    let path = rounded(rect, radius)
    ctx.saveGState()
    shadow(ctx, down: rect.width * 0.03, blur: rect.width * 0.08, color(0x000000, 0.55))
    ctx.addPath(path)
    ctx.setFillColor(color(wallpaper.1))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    linear(ctx, [color(wallpaper.0), color(wallpaper.1)], from: CGPoint(x: rect.minX, y: rect.minY), to: CGPoint(x: rect.maxX, y: rect.maxY))
    let inset = rect.width * 0.045
    let area = rect.insetBy(dx: inset, dy: inset)
    for tile in tiles {
        let frame = CGRect(x: area.minX + tile.minX * area.width, y: area.minY + tile.minY * area.height,
                           width: tile.width * area.width, height: tile.height * area.height)
        let r = rect.width * 0.03
        ctx.saveGState()
        shadow(ctx, down: rect.width * 0.008, blur: rect.width * 0.03, color(0x000000, 0.3))
        ctx.addPath(rounded(frame, r))
        ctx.setFillColor(color(0xF7F8FB))
        ctx.fillPath()
        ctx.restoreGState()
        // Title bar and a few lines of content.
        ctx.saveGState()
        ctx.addPath(rounded(frame, r))
        ctx.clip()
        let bar = frame.height * 0.16
        ctx.setFillColor(color(0xE6E9F0))
        ctx.fill(CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: bar))
        let line = frame.width * 0.06
        var y = frame.minY + bar + line * 1.4
        for (i, share) in [0.62, 0.84, 0.5, 0.72].enumerated() where y + line < frame.maxY - line {
            ctx.addPath(rounded(CGRect(x: frame.minX + line * 1.4, y: y, width: (frame.width - line * 2.8) * share, height: line * 0.7), line * 0.35))
            ctx.setFillColor(color(0x1B2A4E, i == 0 ? 0.28 : 0.12))
            ctx.fillPath()
            y += line * 1.9
        }
        ctx.restoreGState()
    }
    if dim > 0 {
        ctx.setFillColor(color(0x05060C, dim))
        ctx.fill(rect)
    }
    ctx.restoreGState()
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
    ctx.setFillColor(color(0x0E1020))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    // The darkened desktop behind the overview.
    linear(ctx, [color(0x1C2140), color(0x0C0E1C), color(0x07080F)], from: CGPoint(x: 512, y: 100), to: CGPoint(x: 512, y: 924))
    radial(ctx, [color(0x3A4A8C, 0.45), color(0x3A4A8C, 0)], center: CGPoint(x: 512, y: 520), radius: 470)

    let accent: UInt32 = 0x4F8BFF
    let selected = CGRect(x: 302, y: 418, width: 420, height: 272)
    let left = CGRect(x: 150, y: 466, width: 270, height: 176)
    let right = CGRect(x: 604, y: 466, width: 270, height: 176)

    // The beam, narrow at the top and wide where it lands, and the floor light below the card.
    blurred(ctx, radius: 14) { layer in
        let beam = CGMutablePath()
        beam.move(to: CGPoint(x: 452, y: 60))
        beam.addLine(to: CGPoint(x: 572, y: 60))
        beam.addLine(to: CGPoint(x: selected.maxX + 26, y: selected.minY + 120))
        beam.addLine(to: CGPoint(x: selected.minX - 26, y: selected.minY + 120))
        beam.closeSubpath()
        layer.addPath(beam)
        layer.clip()
        linear(layer, [color(0xFFF5E1, 0.0), color(0xFFF5E1, 0.16), color(0xFFF5E1, 0.5)],
               from: CGPoint(x: 512, y: 60), to: CGPoint(x: 512, y: selected.minY + 120))
    }
    blurred(ctx, radius: 22) { layer in
        layer.setFillColor(color(accent, 0.55))
        layer.fillEllipse(in: CGRect(x: selected.minX + 10, y: selected.maxY + 18, width: selected.width - 20, height: 64))
    }

    // Neighbouring workspaces, dimmed, behind the selected one.
    card(ctx, left, tiles: [CGRect(x: 0.1, y: 0.06, width: 0.8, height: 0.88)], wallpaper: (0x7A5BC7, 0x2E2366), dim: 0.38)
    card(ctx, right, tiles: [CGRect(x: 0, y: 0, width: 0.49, height: 1), CGRect(x: 0.51, y: 0, width: 0.49, height: 1)],
         wallpaper: (0x2FA88A, 0x13423F), dim: 0.38)

    // The selected workspace, tiled, with its glow and colored edge.
    blurred(ctx, radius: 26) { layer in
        layer.addPath(rounded(selected.insetBy(dx: -6, dy: -6), 36))
        layer.setFillColor(color(accent, 0.75))
        layer.fillPath()
    }
    card(ctx, selected, tiles: [CGRect(x: 0, y: 0, width: 0.54, height: 1), CGRect(x: 0.56, y: 0, width: 0.44, height: 0.48),
                                 CGRect(x: 0.56, y: 0.52, width: 0.44, height: 0.48)],
         wallpaper: (0x5C8DF0, 0x1E3C8F), dim: 0)
    ctx.addPath(rounded(selected.insetBy(dx: -3, dy: -3), 32))
    ctx.setStrokeColor(color(accent))
    ctx.setLineWidth(9)
    ctx.strokePath()

    // The menu bar marks: the current workspace a glowing pill, the others dots, an empty one a ring.
    let marks: [(hex: UInt32, width: CGFloat)] = [(0xFF6B9A, 34), (accent, 104), (0xFFB547, 34), (0x3DD68C, 34), (0xA48BFF, 34)]
    let current = 1, empty = marks.count - 1
    let spacing: CGFloat = 24
    let total = marks.map(\.width).reduce(0, +) + spacing * CGFloat(marks.count - 1)
    var x = 512 - total / 2
    for (i, mark) in marks.enumerated() {
        let rect = CGRect(x: x, y: 789, width: mark.width, height: 34)
        if i == current {
            blurred(ctx, radius: 14) { layer in
                layer.addPath(rounded(rect.insetBy(dx: -4, dy: -4), 21))
                layer.setFillColor(color(mark.hex, 0.9))
                layer.fillPath()
            }
        }
        if i == empty {
            ctx.addPath(rounded(rect.insetBy(dx: 3, dy: 3), 14))
            ctx.setStrokeColor(color(mark.hex, 0.85))
            ctx.setLineWidth(6)
            ctx.strokePath()
        } else {
            ctx.addPath(rounded(rect, 17))
            ctx.setFillColor(color(mark.hex, i == current ? 1 : 0.85))
            ctx.fillPath()
        }
        x += mark.width + spacing
    }

    // Specular rim along the top of the body.
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    linear(ctx, [color(0xFFFFFF, 0.14), color(0xFFFFFF, 0)], from: CGPoint(x: 512, y: 100), to: CGPoint(x: 512, y: 300))
    ctx.restoreGState()
    ctx.addPath(shape)
    ctx.setStrokeColor(color(0xFFFFFF, 0.16))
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
