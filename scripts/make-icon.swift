// Regenerates app/Resources/AppIcon.icns: swiftc scripts/make-icon.swift -o /tmp/mkicon && /tmp/mkicon /tmp/AppIcon.iconset && iconutil -c icns /tmp/AppIcon.iconset -o app/Resources/AppIcon.icns
import AppKit
let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
for (px, name) in [(16,"16x16"),(32,"16x16@2x"),(32,"32x32"),(64,"32x32@2x"),(128,"128x128"),(256,"128x128@2x"),(256,"256x256"),(512,"256x256@2x"),(512,"512x512"),(1024,"512x512@2x")] {
  let s = CGFloat(px)
  let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  let inset = s * 0.1
  let rect = NSRect(x: inset, y: inset, width: s - 2*inset, height: s - 2*inset)
  let path = NSBezierPath(roundedRect: rect, xRadius: s*0.18, yRadius: s*0.18)
  NSGradient(starting: NSColor(calibratedRed: 0.16, green: 0.20, blue: 0.32, alpha: 1), ending: NSColor(calibratedRed: 0.06, green: 0.08, blue: 0.14, alpha: 1))!.draw(in: path, angle: -90)
  let cfg = NSImage.SymbolConfiguration(pointSize: s*0.42, weight: .regular).applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
  if let img = NSImage(systemSymbolName: "display", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
    let sz = img.size
    img.draw(in: NSRect(x: (s-sz.width)/2, y: (s-sz.height)/2 + s*0.02, width: sz.width, height: sz.height))
  }
  if let moon = NSImage(systemSymbolName: "moon.fill", accessibilityDescription: nil)?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: s*0.16, weight: .regular).applying(NSImage.SymbolConfiguration(paletteColors: [NSColor(calibratedRed: 0.75, green: 0.8, blue: 1, alpha: 1)]))) {
    let sz = moon.size
    moon.draw(in: NSRect(x: (s-sz.width)/2, y: s*0.47, width: sz.width, height: sz.height))
  }
  NSGraphicsContext.restoreGraphicsState()
  try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
