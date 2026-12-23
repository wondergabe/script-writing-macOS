// Draws the app icon: a screenplay page on a night-blue tile. Usage: swift make-icon.swift out.iconset
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let t = NSAffineTransform()
    t.scale(by: CGFloat(px) / 1024)
    t.concat()
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSColor(red: 0.09, green: 0.15, blue: 0.27, alpha: 1).setFill()
    tile.fill()
    tile.addClip()
    NSColor(red: 0.98, green: 0.97, blue: 0.94, alpha: 1).setFill()
    NSBezierPath(roundedRect: NSRect(x: 252, y: 40, width: 520, height: 740), xRadius: 18, yRadius: 18).fill()
    func bar(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ c: NSColor) {
        c.setFill()
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: 30), xRadius: 6, yRadius: 6).fill()
    }
    let ink = NSColor(red: 0.20, green: 0.24, blue: 0.32, alpha: 1)
    bar(312, 678, 330, NSColor(red: 0.90, green: 0.36, blue: 0.22, alpha: 1)) // scene heading
    bar(312, 588, 400, ink); bar(312, 536, 300, ink)                          // action
    bar(450, 440, 130, ink)                                                   // character
    bar(382, 388, 260, ink); bar(382, 336, 200, ink)                          // dialogue
    bar(312, 240, 400, ink); bar(312, 188, 360, ink)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: out.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: out.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
