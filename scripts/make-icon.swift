// Renders the MaxTerm app icon (1024×1024 PNG).
// Usage: swift scripts/make-icon.swift <output.png>
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.png"

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

// macOS icon grid: 824pt body centered in 1024 with a soft shadow.
let body = NSRect(x: 100, y: 100, width: 824, height: 824)
let radius: CGFloat = 185
let shape = NSBezierPath(roundedRect: body, xRadius: radius, yRadius: radius)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 36, color: color(0x000000, 0.45).cgColor)
color(0x1c1c1c).setFill()
shape.fill()
ctx.restoreGState()

// Background: deep graphite gradient with a faint blue glow from the top.
ctx.saveGState()
shape.addClip()
NSGradient(colors: [color(0x2b2f36), color(0x15171b)])!.draw(in: body, angle: -90)
NSGradient(colors: [color(0x007acc, 0.28), color(0x007acc, 0)])!
    .draw(fromCenter: NSPoint(x: 512, y: 900), radius: 0, toCenter: NSPoint(x: 512, y: 900), radius: 620, options: [])

// Window title strip with three dots.
let strip = NSRect(x: body.minX, y: body.maxY - 118, width: body.width, height: 118)
color(0xffffff, 0.06).setFill()
NSBezierPath(rect: strip).fill()
for (i, c) in [0xff5f57, 0xfebc2e, 0x28c840].enumerated() {
    color(UInt32(c)).setFill()
    NSBezierPath(ovalIn: NSRect(x: body.minX + 70 + CGFloat(i) * 62, y: strip.midY - 20, width: 40, height: 40)).fill()
}
ctx.restoreGState()

// Prompt chevron ">" in blue → cyan.
let chevron = NSBezierPath()
chevron.move(to: NSPoint(x: 268, y: 640))
chevron.line(to: NSPoint(x: 470, y: 488))
chevron.line(to: NSPoint(x: 268, y: 336))
chevron.lineWidth = 86
chevron.lineCapStyle = .round
chevron.lineJoinStyle = .round
ctx.saveGState()
ctx.addPath(chevron.cgPath)
ctx.setLineWidth(86); ctx.setLineCap(.round); ctx.setLineJoin(.round)
ctx.replacePathWithStrokedPath()
ctx.clip()
NSGradient(colors: [color(0x2fa8ff), color(0x3fe0d0)])!.draw(in: NSRect(x: 220, y: 290, width: 300, height: 400), angle: -45)
ctx.restoreGState()

// Block cursor in the app's caret orange.
let cursor = NSBezierPath(roundedRect: NSRect(x: 548, y: 300, width: 230, height: 84), xRadius: 22, yRadius: 22)
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 40, color: color(0xff9f0a, 0.55).cgColor)
color(0xff9f0a).setFill()
cursor.fill()
ctx.restoreGState()

// Thin inner border for definition on dark docks.
color(0xffffff, 0.10).setStroke()
let border = NSBezierPath(roundedRect: body.insetBy(dx: 2, dy: 2), xRadius: radius - 2, yRadius: radius - 2)
border.lineWidth = 4
border.stroke()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
