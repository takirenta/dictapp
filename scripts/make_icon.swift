import AppKit
import CoreGraphics

// Quirel app icon: warm paper squircle with an ink-navy "Q" drawn as a ring and a
// vermilion ribbon tail (bookmark). Flat, high-contrast, readable at 16–32 px.
func renderIcon(pixel: Int) -> Data? {
    let s = CGFloat(pixel)
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(data: nil, width: pixel, height: pixel, bitsPerComponent: 8,
                              bytesPerRow: 0, space: cs,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.clear(CGRect(x: 0, y: 0, width: s, height: s))

    // macOS icon grid: 824/1024 body, corner radius 185/824
    let inset = s * (100.0 / 1024.0)
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = rect.width * (185.0 / 824.0)
    let body = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    // Plate with a soft baked shadow, then a clean warm paper gradient
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.008), blur: s * 0.022,
                  color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.26))
    ctx.addPath(body)
    ctx.setFillColor(CGColor(red: 0.96, green: 0.94, blue: 0.90, alpha: 1))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(body)
    ctx.clip()
    let paperTop = CGColor(red: 1.0, green: 0.996, blue: 0.984, alpha: 1)     // #FFFEFB
    let paperBottom = CGColor(red: 0.941, green: 0.918, blue: 0.859, alpha: 1) // #F0EADB
    let grad = CGGradient(colorsSpace: cs, colors: [paperTop, paperBottom] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: s), end: CGPoint(x: 0, y: 0), options: [])
    ctx.restoreGState()

    // "Q": lighter ring + straight rounded tail (same stroke logic as type), optically centred
    let ink = CGColor(red: 0.086, green: 0.192, blue: 0.333, alpha: 1)      // #163155
    let ribbon = CGColor(red: 0.769, green: 0.204, blue: 0.122, alpha: 1)   // #C4341F
    let lineW = rect.width * 0.108
    let bowlR = rect.width * 0.235
    let cx = rect.midX - rect.width * 0.012
    let cy = rect.midY + rect.height * 0.014

    // Ring
    ctx.setStrokeColor(ink)
    ctx.setLineWidth(lineW)
    ctx.strokeEllipse(in: CGRect(x: cx - bowlR, y: cy - bowlR, width: bowlR * 2, height: bowlR * 2))

    // Tail: one clean diagonal capsule crossing the lower-right of the ring
    let tailW = lineW * 0.78
    let dir: CGFloat = -.pi / 4
    let ux = cos(dir), uy = sin(dir)
    // start near the inner rim (keep the counter open), end just past the outer rim
    let d0 = bowlR - lineW * 0.5 + tailW * 0.60
    let d1 = bowlR + lineW * 0.5 + rect.width * 0.052
    let p0 = CGPoint(x: cx + ux * d0, y: cy + uy * d0)
    let p1 = CGPoint(x: cx + ux * d1, y: cy + uy * d1)
    ctx.setStrokeColor(ribbon)
    ctx.setLineWidth(tailW)
    ctx.setLineCap(.round)
    ctx.move(to: p0)
    ctx.addLine(to: p1)
    ctx.strokePath()

    guard let cg = ctx.makeImage() else { return nil }
    let rep = NSBitmapImageRep(cgImage: cg)
    return rep.representation(using: .png, properties: [:])
}

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
let specs: [(String, Int)] = [
  ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32), ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
  ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256), ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
  ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024)
]
for (name, px) in specs {
    if let data = renderIcon(pixel: px) {
        try? data.write(to: URL(fileURLWithPath: outDir).appendingPathComponent(name))
    }
}
print("ok")
