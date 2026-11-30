// Draws the wmux Remote app icon (1024×1024 PNG): a dark rounded square with an amber prompt.
// Usage: swift make-icon.swift <out.png>
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
let size = 1024
guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                 bytesPerRow: 0, bitsPerPixel: 0) else { exit(1) }
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

let s = CGFloat(size)
// macOS icon grid: ~824 px body centred in 1024.
let body = NSRect(x: 100, y: 100, width: s - 200, height: s - 200)
let shape = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)
NSGraphicsContext.current?.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
shadow.shadowBlurRadius = 24
shadow.shadowOffset = NSSize(width: 0, height: -10)
shadow.set()
NSGradient(starting: NSColor(red: 0.16, green: 0.16, blue: 0.19, alpha: 1),
           ending: NSColor(red: 0.07, green: 0.07, blue: 0.09, alpha: 1))!.draw(in: shape, angle: -90)
NSGraphicsContext.current?.restoreGraphicsState()

NSColor(white: 1, alpha: 0.08).setStroke()
shape.lineWidth = 6
shape.stroke()

// Window dots.
let dots: [NSColor] = [NSColor(red: 0.91, green: 0.36, blue: 0.33, alpha: 1),
                       NSColor(red: 0.91, green: 0.64, blue: 0.24, alpha: 1),
                       NSColor(red: 0.45, green: 0.75, blue: 0.45, alpha: 1)]
for (i, c) in dots.enumerated() {
    c.setFill()
    NSBezierPath(ovalIn: NSRect(x: 190 + CGFloat(i) * 70, y: s - 250, width: 44, height: 44)).fill()
}

// Prompt chevron + cursor.
let amber = NSColor(red: 0.91, green: 0.64, blue: 0.24, alpha: 1)
amber.setStroke()
let chevron = NSBezierPath()
chevron.lineWidth = 64
chevron.lineCapStyle = .round
chevron.lineJoinStyle = .round
chevron.move(to: NSPoint(x: 260, y: 640))
chevron.line(to: NSPoint(x: 430, y: 500))
chevron.line(to: NSPoint(x: 260, y: 360))
chevron.stroke()
amber.setFill()
NSBezierPath(roundedRect: NSRect(x: 490, y: 330, width: 260, height: 64), xRadius: 32, yRadius: 32).fill()

// "Remote" signal arcs, top right.
NSColor(red: 0.43, green: 0.61, blue: 0.77, alpha: 1).setStroke()
for (i, r) in [70.0, 130.0].enumerated() {
    let arc = NSBezierPath()
    arc.lineWidth = 34 - CGFloat(i) * 4
    arc.lineCapStyle = .round
    arc.appendArc(withCenter: NSPoint(x: 700, y: 560), radius: CGFloat(r), startAngle: 10, endAngle: 80)
    arc.stroke()
}
NSColor(red: 0.43, green: 0.61, blue: 0.77, alpha: 1).setFill()
NSBezierPath(ovalIn: NSRect(x: 683, y: 543, width: 34, height: 34)).fill()

NSGraphicsContext.restoreGraphicsState()
guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
try png.write(to: URL(fileURLWithPath: out))
