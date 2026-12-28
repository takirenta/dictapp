import AppKit
import CoreGraphics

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
    let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let c1 = CGColor(red: 0.06, green: 0.10, blue: 0.20, alpha: 1)
    let c2 = CGColor(red: 0.11, green: 0.22, blue: 0.47, alpha: 1)
    let grad = CGGradient(colorsSpace: cs, colors: [c1, c2] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: s), end: CGPoint(x: s, y: 0), options: [])
    ctx.restoreGState()

    // glyph 辞 in a strong gothic face, optically centered
    let glyph = "辞"
    let fontSize = rect.height * 0.60
    let font = NSFont(name: "HiraginoSans-W6", size: fontSize)
        ?? NSFont(name: "HiraginoSans-W8", size: fontSize)
        ?? NSFont(name: "Hiragino Sans", size: fontSize)
        ?? NSFont.systemFont(ofSize: fontSize, weight: .heavy)
    let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: NSColor(white: 1, alpha: 0.97)
    ]
    let str = NSAttributedString(string: glyph, attributes: attrs)
    let textSize = str.size()

    let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsCtx
    let drawRect = CGRect(x: rect.midX - textSize.width / 2,
                          y: rect.midY - textSize.height / 2,
                          width: textSize.width, height: textSize.height)
    str.draw(in: drawRect)
    NSGraphicsContext.restoreGraphicsState()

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
