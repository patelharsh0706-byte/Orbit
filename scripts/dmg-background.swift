// Draws the DMG window background: an arrow from Orbit to Applications and a one-line hint.
// Usage: swift dmg-background.swift <out.png> <scale>
// Layout must match scripts/make-dmg.sh: 640x400 window, icons centred at (170, 180) and (470, 180).
import AppKit

let out = CommandLine.arguments[1]
let scale = Double(CommandLine.arguments[2]) ?? 1
let size = CGSize(width: 640, height: 400)

let ctx = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8,
                    bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
// Draw in points with y going down, like Finder's icon positions.
ctx.translateBy(x: 0, y: size.height * scale)
ctx.scaleBy(x: scale, y: -scale)

func rgb(_ hex: Int, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

// Warm off-white, with a faint orange glow behind the icons.
ctx.setFillColor(rgb(0xfbf8f5))
ctx.fill(CGRect(origin: .zero, size: size))
let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                      colors: [rgb(0xfdeee3), rgb(0xfdeee3, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 320, y: 180), startRadius: 0,
                       endCenter: CGPoint(x: 320, y: 180), endRadius: 300, options: [])

// Arrow between the two icons.
let y = 180.0
ctx.setStrokeColor(rgb(0xe8590c))
ctx.setLineWidth(6)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)
ctx.move(to: CGPoint(x: 262, y: y))
ctx.addLine(to: CGPoint(x: 376, y: y))
ctx.strokePath()
ctx.move(to: CGPoint(x: 356, y: y - 18))
ctx.addLine(to: CGPoint(x: 378, y: y))
ctx.addLine(to: CGPoint(x: 356, y: y + 18))
ctx.strokePath()

// Hint under the icons.
NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
let style = NSMutableParagraphStyle()
style.alignment = .center
let hint = "Drag Orbit into Applications" as NSString
hint.draw(in: CGRect(x: 0, y: 300, width: size.width, height: 30), withAttributes: [
    .font: NSFont.systemFont(ofSize: 17, weight: .medium),
    .foregroundColor: NSColor(srgbRed: 0.35, green: 0.33, blue: 0.31, alpha: 1),
    .paragraphStyle: style,
])

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
rep.size = size
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
