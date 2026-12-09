#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate-icon.swift <output.iconset>\n", stderr)
    exit(1)
}

let iconsetURL = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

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
    ("icon_512x512@2x.png", 1024),
]

func renderIcon(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixels,
        pixelsHigh: pixels,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    let s = CGFloat(pixels)
    let inset = s * 0.08
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = rect.width * 0.225

    // Background squircle with purple-indigo gradient
    let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()

    let colors = [
        CGColor(red: 0.49, green: 0.23, blue: 0.93, alpha: 1.0),
        CGColor(red: 0.30, green: 0.26, blue: 0.88, alpha: 1.0),
    ] as CFArray
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(
        gradient,
        start: CGPoint(x: rect.minX, y: rect.maxY),
        end: CGPoint(x: rect.maxX, y: rect.minY),
        options: []
    )

    // Subtle inner window frame silhouette
    let frameInset = s * 0.20
    let winRect = CGRect(x: frameInset, y: frameInset, width: s - frameInset * 2, height: s - frameInset * 2)
    let winPath = CGPath(roundedRect: winRect, cornerWidth: s * 0.06, cornerHeight: s * 0.06, transform: nil)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.14))
    ctx.addPath(winPath)
    ctx.fillPath()
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.28))
    ctx.setLineWidth(max(1.0, s * 0.015))
    ctx.addPath(winPath)
    ctx.strokePath()
    ctx.restoreGState()

    // Crisp diagonal expand arrows (top-left <-> bottom-right)
    ctx.saveGState()
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.98))
    ctx.setLineWidth(max(1.5, s * 0.068))
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    let p1 = CGPoint(x: s * 0.31, y: s * 0.69) // top-left in CG coords
    let p2 = CGPoint(x: s * 0.69, y: s * 0.31) // bottom-right in CG coords
    let head = s * 0.17

    // Main diagonal shaft
    ctx.move(to: p1)
    ctx.addLine(to: p2)

    // Top-left arrowhead
    ctx.move(to: CGPoint(x: p1.x + head, y: p1.y))
    ctx.addLine(to: p1)
    ctx.addLine(to: CGPoint(x: p1.x, y: p1.y - head))

    // Bottom-right arrowhead
    ctx.move(to: CGPoint(x: p2.x - head, y: p2.y))
    ctx.addLine(to: p2)
    ctx.addLine(to: CGPoint(x: p2.x, y: p2.y + head))

    ctx.strokePath()
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for spec in specs {
    let data = renderIcon(pixels: spec.pixels)
    try data.write(to: iconsetURL.appendingPathComponent(spec.name))
}
