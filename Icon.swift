import AppKit

let source = NSImage(contentsOfFile: "Assets/Doodle.png")!
let folder = URL(fileURLWithPath: ".build/AppIcon.iconset", isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let n = size * scale
    // Explicit pixel dimensions keep the iconset independent of display scaling.
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.current?.imageInterpolation = .high
    let edge = CGFloat(n)
    let frame = NSRect(x: 0, y: 0, width: edge, height: edge).insetBy(dx: edge * 0.07, dy: edge * 0.07)
    NSBezierPath(roundedRect: frame, xRadius: edge * 0.19, yRadius: edge * 0.19).addClip()
    source.draw(in: frame)
    NSGraphicsContext.restoreGraphicsState()
    let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
    try bitmap.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name))
  }
}
