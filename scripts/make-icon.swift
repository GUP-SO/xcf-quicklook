#!/usr/bin/env swift
// Draws the XCF Quick Look app icon with CoreGraphics/AppKit and writes the
// AppIcon.appiconset (PNGs + Contents.json). Deterministic; no external assets.
// Usage: swift scripts/make-icon.swift App/Assets.xcassets/AppIcon.appiconset
import AppKit
import CoreGraphics

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: make-icon.swift <appiconset dir>\n".utf8))
    exit(2)
}
let outDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor {
    CGColor(colorSpace: space, components: [r, g, b, a])!
}

/// Draws the icon on a 1024-unit canvas scaled to `px` pixels.
func render(px: Int) -> Data {
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)

    // Body: 824 pt rounded square centred in the 1024 canvas.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let bodyPath = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)

    // Soft drop shadow under the body.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0, 0, 0, 0.30))
    ctx.setFillColor(color(0.93, 0.94, 0.96))
    ctx.addPath(bodyPath); ctx.fillPath()
    ctx.restoreGState()

    // Canvas-coloured background (light gradient), clipped to the body.
    ctx.saveGState()
    ctx.addPath(bodyPath); ctx.clip()
    let bg = CGGradient(colorsSpace: space,
                        colors: [color(0.97, 0.97, 0.98), color(0.84, 0.86, 0.90)] as CFArray,
                        locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    // Three offset translucent layers: orange (back), teal, slate (front).
    let layers: [(CGColor, CGColor, CGRect)] = [
        (color(0.96, 0.52, 0.12, 0.92), color(0.70, 0.33, 0.04, 1), CGRect(x: 205, y: 440, width: 470, height: 360)),
        (color(0.10, 0.65, 0.65, 0.88), color(0.04, 0.40, 0.42, 1), CGRect(x: 285, y: 380, width: 470, height: 360)),
        (color(0.27, 0.34, 0.46, 0.92), color(0.13, 0.17, 0.26, 1), CGRect(x: 365, y: 320, width: 470, height: 360)),
    ]
    for (fill, stroke, rect) in layers {
        let p = CGPath(roundedRect: rect, cornerWidth: 38, cornerHeight: 38, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 16, color: color(0, 0, 0, 0.25))
        ctx.setFillColor(fill)
        ctx.addPath(p); ctx.fillPath()
        ctx.restoreGState()
        ctx.setStrokeColor(stroke)
        ctx.setLineWidth(8)
        ctx.addPath(p); ctx.strokePath()
    }

    // "XCF" in the system bold font, centred in the lower-left area of the stack.
    let gc = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = gc
    let font = NSFont.systemFont(ofSize: 250, weight: .heavy)
    let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: NSColor(srgbRed: 0.10, green: 0.13, blue: 0.20, alpha: 1),
        .kern: 6,
    ]
    let text = NSAttributedString(string: "XCF", attributes: attrs)
    let size = text.size()
    // Plate behind text for contrast on overlapping layers.
    let plate = CGRect(x: 512 - size.width / 2 - 36, y: 160, width: size.width + 72, height: size.height * 0.80)
    ctx.setFillColor(color(1, 1, 1, 0.88))
    ctx.addPath(CGPath(roundedRect: plate, cornerWidth: 50, cornerHeight: 50, transform: nil)); ctx.fillPath()
    text.draw(at: CGPoint(x: 512 - size.width / 2, y: plate.midY - size.height / 2 + 4))
    NSGraphicsContext.restoreGraphicsState()
    ctx.restoreGState()

    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

for px in [16, 32, 64, 128, 256, 512, 1024] {
    try render(px: px).write(to: outDir.appendingPathComponent("icon_\(px).png"))
}

// (point size, scale) -> pixel file
let slots: [(Int, Int)] = [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)]
let images = slots.map { (pt, scale) in
    "    { \"filename\" : \"icon_\(pt * scale).png\", \"idiom\" : \"mac\", \"scale\" : \"\(scale)x\", \"size\" : \"\(pt)x\(pt)\" }"
}.joined(separator: ",\n")
let json = "{\n  \"images\" : [\n\(images)\n  ],\n  \"info\" : { \"author\" : \"xcode\", \"version\" : 1 }\n}\n"
try json.write(to: outDir.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
