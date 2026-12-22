// Draws the app's icon, a play button with a plaster on it, at every size macOS wants.
//
//   swift app/bundle/draw-icon.swift FOLDER.iconset
import AppKit

let folder = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func color(_ hex: Int) -> NSColor {
    NSColor(srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: 1)
}

func shadow(_ blur: Double, _ offset: Double, _ alpha: Double, scale: Double) {
    let shadow = NSShadow()
    // Shadows ignore the drawing's scale.
    shadow.shadowBlurRadius = blur * scale
    shadow.shadowOffset = NSSize(width: 0, height: -offset * scale)
    shadow.shadowColor = .black.withAlphaComponent(alpha)
    shadow.set()
}

/// On a canvas of 1024 by 1024, with the margin that macOS icons have.
func draw(scale: Double) {
    let plate = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGraphicsContext.saveGraphicsState()
    shadow(24, 10, 0.3, scale: scale)
    color(0x2B6FE0).setFill()
    plate.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: color(0x4FA3FF), ending: color(0x2450C8))!.draw(in: plate, angle: -90)

    // A triangle with round corners.
    let play = NSBezierPath()
    play.move(to: NSPoint(x: 392, y: 512))
    play.appendArc(from: NSPoint(x: 392, y: 772), to: NSPoint(x: 760, y: 512), radius: 58)
    play.appendArc(from: NSPoint(x: 760, y: 512), to: NSPoint(x: 392, y: 252), radius: 58)
    play.appendArc(from: NSPoint(x: 392, y: 252), to: NSPoint(x: 392, y: 512), radius: 58)
    play.close()
    NSGraphicsContext.saveGraphicsState()
    shadow(26, 12, 0.25, scale: scale)
    NSColor.white.setFill()
    play.fill()
    NSGraphicsContext.restoreGraphicsState()

    // The plaster.
    NSGraphicsContext.saveGraphicsState()
    let turn = NSAffineTransform()
    turn.translateX(by: 560, yBy: 470)
    turn.rotate(byDegrees: 38)
    turn.concat()
    let strip = NSBezierPath(roundedRect: NSRect(x: -235, y: -74, width: 470, height: 148), xRadius: 74, yRadius: 74)
    NSGraphicsContext.saveGraphicsState()
    shadow(18, 8, 0.35, scale: scale)
    color(0xF2B27A).setFill()
    strip.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: color(0xF8C796), ending: color(0xEDA468))!.draw(in: strip, angle: -90)
    color(0xFDE6CC).setFill()
    NSBezierPath(roundedRect: NSRect(x: -80, y: -74, width: 160, height: 148), xRadius: 14, yRadius: 14).fill()
    color(0xD98F55).setFill()
    for x in [-36.0, 0, 36] {
        for y in [-32.0, 0, 32] { NSBezierPath(ovalIn: NSRect(x: x - 8, y: y - 8, width: 16, height: 16)).fill() }
    }
    NSGraphicsContext.restoreGraphicsState()
}

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        let fit = NSAffineTransform()
        fit.scale(by: Double(pixels) / 1024)
        fit.concat()
        draw(scale: Double(pixels) / 1024)
        NSGraphicsContext.current = nil
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try rep.representation(using: .png, properties: [:])!.write(to: folder.appending(path: name))
    }
}
