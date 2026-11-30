// Temporary stand-in for an alternate app icon whose art (design/icons/out/mac/<id>-1024.png) is not
// rendered yet: a tinted rounded tile with the `>_` prompt and the icon's id.
// Usage: swift make-placeholder-icon.swift <out.png> <id> [size]
import AppKit

let args = CommandLine.arguments
guard args.count >= 3 else { print("usage: make-placeholder-icon <out.png> <id> [size]"); exit(2) }
let out = args[1], id = args[2]
let size = args.count > 3 ? Int(args[3]) ?? 512 : 512
guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                 bytesPerRow: 0, bitsPerPixel: 0) else { exit(1) }
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let s = CGFloat(size)
// A stable hue per id.
let hue = CGFloat(id.unicodeScalars.reduce(UInt32(7)) { ($0 &* 31 &+ $1.value) % 360 }) / 360
let body = NSRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8)
let shape = NSBezierPath(roundedRect: body, xRadius: s * 0.18, yRadius: s * 0.18)
NSGradient(starting: NSColor(hue: hue, saturation: 0.55, brightness: 0.85, alpha: 1),
           ending: NSColor(hue: hue, saturation: 0.75, brightness: 0.45, alpha: 1))!.draw(in: shape, angle: -90)
NSColor.white.setStroke()
let chevron = NSBezierPath()
chevron.lineWidth = s * 0.06
chevron.lineCapStyle = .round
chevron.lineJoinStyle = .round
chevron.move(to: NSPoint(x: s * 0.27, y: s * 0.64))
chevron.line(to: NSPoint(x: s * 0.42, y: s * 0.53))
chevron.line(to: NSPoint(x: s * 0.27, y: s * 0.42))
chevron.stroke()
NSColor.white.setFill()
NSBezierPath(roundedRect: NSRect(x: s * 0.48, y: s * 0.39, width: s * 0.24, height: s * 0.06),
             xRadius: s * 0.03, yRadius: s * 0.03).fill()
let label = NSAttributedString(string: id, attributes: [
    .font: NSFont.systemFont(ofSize: s * 0.075, weight: .semibold),
    .foregroundColor: NSColor.white.withAlphaComponent(0.85),
])
let ls = label.size()
label.draw(at: NSPoint(x: (s - ls.width) / 2, y: s * 0.18))
NSGraphicsContext.restoreGraphicsState()
guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
try png.write(to: URL(fileURLWithPath: out))
