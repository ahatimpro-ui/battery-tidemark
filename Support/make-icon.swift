// Draws Battery Tidemark's app icon (a battery whose charge levels off) into an .iconset folder.
import AppKit

let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
  let s = CGFloat(px)
  let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  let inset = s * 0.09
  let tile = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
  let bg = NSBezierPath(roundedRect: tile, xRadius: s * 0.2, yRadius: s * 0.2)
  NSGradient(colors: [NSColor(red: 0.07, green: 0.16, blue: 0.20, alpha: 1), NSColor(red: 0.05, green: 0.33, blue: 0.33, alpha: 1)])!
    .draw(in: bg, angle: 90)

  // Battery body
  let body = NSRect(x: s * 0.24, y: s * 0.34, width: s * 0.46, height: s * 0.32)
  let outline = NSBezierPath(roundedRect: body, xRadius: s * 0.06, yRadius: s * 0.06)
  outline.lineWidth = s * 0.03
  NSColor(white: 1, alpha: 0.92).setStroke(); outline.stroke()
  NSColor(white: 1, alpha: 0.92).setFill()
  NSBezierPath(roundedRect: NSRect(x: body.maxX + s * 0.025, y: s * 0.45, width: s * 0.035, height: s * 0.10), xRadius: s * 0.015, yRadius: s * 0.015).fill()

  // Charge level: a rising curve that flattens into a plateau at ~80%
  let inner = body.insetBy(dx: s * 0.045, dy: s * 0.045)
  let fill = NSBezierPath()
  fill.move(to: NSPoint(x: inner.minX, y: inner.minY))
  fill.line(to: NSPoint(x: inner.minX, y: inner.minY + inner.height * 0.25))
  fill.curve(to: NSPoint(x: inner.minX + inner.width * 0.55, y: inner.maxY - inner.height * 0.08),
             controlPoint1: NSPoint(x: inner.minX + inner.width * 0.25, y: inner.minY + inner.height * 0.45),
             controlPoint2: NSPoint(x: inner.minX + inner.width * 0.35, y: inner.maxY - inner.height * 0.08))
  fill.line(to: NSPoint(x: inner.maxX, y: inner.maxY - inner.height * 0.08))
  fill.line(to: NSPoint(x: inner.maxX, y: inner.minY))
  fill.close()
  NSGraphicsContext.saveGraphicsState()
  NSBezierPath(roundedRect: inner, xRadius: s * 0.025, yRadius: s * 0.025).addClip()
  NSGradient(colors: [NSColor(red: 0.30, green: 0.85, blue: 0.55, alpha: 1), NSColor(red: 0.55, green: 0.95, blue: 0.70, alpha: 1)])!
    .draw(in: fill, angle: 90)
  NSGraphicsContext.restoreGraphicsState()
  NSGraphicsContext.restoreGraphicsState()
  return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
                   ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
  try! draw(px).write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
