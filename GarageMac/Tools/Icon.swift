import AppKit

let folder = URL(fileURLWithPath: "build/Garage.iconset")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let n = size * scale
    let b = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: b)
    let c = NSGraphicsContext.current!.cgContext
    c.scaleBy(x: CGFloat(n) / 1024, y: CGFloat(n) / 1024)
    let tile = NSBezierPath(
      roundedRect: NSRect(x: 90, y: 90, width: 844, height: 844), xRadius: 188, yRadius: 188)
    #if GARAGE_DEV
    NSGradient(
      starting: NSColor(srgbRed: 0.18, green: 0.11, blue: 0.48, alpha: 1),
      ending: NSColor(srgbRed: 0.52, green: 0.32, blue: 0.92, alpha: 1))!.draw(in: tile, angle: 75)
    #else
    NSGradient(
      starting: NSColor(srgbRed: 0.04, green: 0.25, blue: 0.25, alpha: 1),
      ending: NSColor(srgbRed: 0.12, green: 0.58, blue: 0.46, alpha: 1))!.draw(in: tile, angle: 75)
    #endif
    func stroke(_ points: [CGPoint], _ width: CGFloat, _ color: NSColor) {
      c.setLineWidth(width)
      c.setLineCap(.round)
      c.setLineJoin(.round)
      c.setStrokeColor(color.cgColor)
      c.addLines(between: points)
      c.strokePath()
    }
    stroke(
      [
        .init(x: 245, y: 283), .init(x: 245, y: 606), .init(x: 512, y: 755), .init(x: 779, y: 606),
        .init(x: 779, y: 283),
      ], 64, .white)
    for y in [531, 425, 319] {
      stroke(
        [.init(x: 374, y: y), .init(x: 650, y: y)], 51,
        NSColor(srgbRed: 0.68, green: 0.98, blue: 0.78, alpha: 1))
    }
    NSGraphicsContext.current = nil
    try b.representation(using: .png, properties: [:])!.write(
      to: folder.appendingPathComponent("icon_\(size)x\(size)\(scale == 2 ? "@2x":"").png"))
  }
}
func chunk(_ code: String, _ data: Data) -> Data {
  var length = UInt32(data.count + 8).bigEndian
  return Data(code.utf8) + Data(bytes: &length, count: 4) + data
}
var items = Data()
for (name, id) in [
  ("16x16", "icp4"), ("16x16@2x", "ic11"), ("32x32", "icp5"), ("32x32@2x", "ic12"),
  ("128x128", "ic07"), ("128x128@2x", "ic13"), ("256x256", "ic08"), ("256x256@2x", "ic14"),
  ("512x512", "ic09"), ("512x512@2x", "ic10"),
] {
  items += chunk(id, try Data(contentsOf: folder.appendingPathComponent("icon_\(name).png")))
}
try chunk("icns", items).write(
  to: URL(fileURLWithPath: CommandLine.arguments[1]))
