// Draws the app icon: an Old San Juan door standing ajar, its slats laid out like a page of script,
// in the flat colours and hand-cut edges of Puerto Rican silkscreen posters.
// Small sizes get fewer, thicker shapes. Usage: swift make-icon.swift out.iconset
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func rgb(_ hex: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}
let coral = rgb(0xF0603F), bone = rgb(0xFBF0D9), sun = rgb(0xF7B21B), blue = rgb(0x17448F)
let red = rgb(0xD92B1F), sea = rgb(0x0C7C8C), deepSea = rgb(0x085863)

// A fixed sequence, so the icon comes out the same on every build.
var seed: UInt64 = 5
func wobble() -> CGFloat {
    seed = seed &* 6364136223846793005 &+ 1442695040888963407
    return CGFloat(seed >> 40) / CGFloat(1 << 24) * 2 - 1
}

/// Fills a path as if it had been cut by hand: points along the edge are nudged slightly.
func cut(_ path: NSBezierPath, _ color: NSColor, _ amount: CGFloat = 3) {
    let step = max(9, min(24, (path.bounds.width + path.bounds.height) / 11))
    let flat = path.flattened, edge = NSBezierPath()
    var last = NSPoint.zero, start = NSPoint.zero, carry: CGFloat = 0
    func line(to end: NSPoint) {
        let length = hypot(end.x - last.x, end.y - last.y)
        guard length > 0.01 else { return }
        var t = step - carry
        while t < length {
            edge.line(to: NSPoint(x: last.x + (end.x - last.x) * t / length + wobble() * amount,
                                  y: last.y + (end.y - last.y) * t / length + wobble() * amount))
            t += step
        }
        carry = length - (t - step)
        if length > 40 { edge.line(to: end); carry = 0 } // keep real corners sharp
        last = end
    }
    for i in 0..<flat.elementCount {
        var p = [NSPoint](repeating: .zero, count: 3)
        switch flat.element(at: i, associatedPoints: &p) {
        case .moveTo: edge.move(to: p[0]); last = p[0]; start = p[0]; carry = 0
        case .lineTo: line(to: p[0])
        case .closePath: line(to: start); edge.close()
        default: break
        }
    }
    color.setFill()
    edge.fill()
}

func shape(_ points: [(CGFloat, CGFloat)]) -> NSBezierPath {
    let path = NSBezierPath()
    path.move(to: NSPoint(x: points[0].0, y: points[0].1))
    for p in points.dropFirst() { path.line(to: NSPoint(x: p.0, y: p.1)) }
    path.close()
    return path
}

func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSBezierPath {
    shape([(x, y), (x + w, y), (x + w, y + h), (x, y + h)])
}

/// A slice of the fanlight, from `inner` to `outer`, between two angles.
func ray(_ inner: CGFloat, _ outer: CGFloat, _ from: CGFloat, _ to: CGFloat) -> NSBezierPath {
    let path = NSBezierPath(), c = NSPoint(x: 512, y: 612)
    path.appendArc(withCenter: c, radius: outer, startAngle: from, endAngle: to)
    if inner > 0 { path.appendArc(withCenter: c, radius: inner, startAngle: to, endAngle: from, clockwise: true) }
    path.close()
    return path
}

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let t = NSAffineTransform()
    t.scale(by: CGFloat(px) / 1024)
    t.concat()
    seed = 5
    let small = px <= 32, rough: CGFloat = small ? 0 : 3

    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    coral.setFill()
    tile.fill()
    tile.addClip()

    // Plaster surround
    let frame = NSBezierPath()
    frame.move(to: NSPoint(x: 256, y: 60))
    frame.line(to: NSPoint(x: 256, y: 606))
    frame.appendArc(withCenter: NSPoint(x: 512, y: 606), radius: 256, startAngle: 180, endAngle: 0, clockwise: true)
    frame.line(to: NSPoint(x: 768, y: 60))
    frame.close()
    cut(frame, bone, rough)

    // Sunburst window
    cut(ray(0, 198, 0, 180), blue, rough)
    let rays = small ? 3 : 5, slice = 180 / CGFloat(rays)
    for i in 0..<rays {
        cut(ray(76, small ? 198 : 180, (CGFloat(i) + 0.13) * slice, (CGFloat(i) + 0.87) * slice), sun, rough * 0.6)
    }
    cut(ray(0, small ? 70 : 56, 0, 180), red, rough * 0.6)

    // Light from the room, the door laid out as a script, and the second leaf swung open
    cut(box(314, 60, 396, 524), sun, rough)
    cut(box(314, 60, 250, 524), sea, rough)
    if small {
        cut(box(350, 436, 150, 72), sun, 0)
        cut(box(350, 284, 178, 72), bone, 0)
    } else {
        cut(box(348, 510, 124, 36), sun, 2)                                        // scene heading
        cut(box(348, 446, 182, 34), bone, 2); cut(box(348, 382, 160, 34), bone, 2) // action
        cut(box(396, 306, 86, 34), bone, 2)                                        // character
        cut(box(376, 242, 126, 34), bone, 2); cut(box(376, 178, 100, 34), bone, 2) // dialogue
    }
    cut(shape([(710, 60), (710, 584), (640, 544), (640, 60)]), deepSea, rough)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: out.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: out.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
