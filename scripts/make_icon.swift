import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let colorSpace = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                          bytesPerRow: 0, space: colorSpace,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
    fatalError("cannot create context")
}

// Vertical azure gradient
let top = CGColor(red: 0.10, green: 0.45, blue: 0.95, alpha: 1)
let bottom = CGColor(red: 0.0, green: 0.24, blue: 0.63, alpha: 1)
if let grad = CGGradient(colorsSpace: colorSpace, colors: [top, bottom] as CFArray, locations: [0, 1]) {
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: size), end: CGPoint(x: 0, y: 0), options: [])
}

// Border
ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
ctx.setLineWidth(10)
let border = CGPath(roundedRect: CGRect(x: 60, y: 60, width: size - 120, height: size - 120),
                    cornerWidth: 180, cornerHeight: 180, transform: nil)
ctx.addPath(border)
ctx.strokePath()

// Server-rack glyph: two stacked units with indicator dots and vent lines.
let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
ctx.setFillColor(white)
ctx.setStrokeColor(white)

func unit(y: CGFloat) {
    let rect = CGRect(x: 232, y: y, width: 560, height: 200)
    let path = CGPath(roundedRect: rect, cornerWidth: 36, cornerHeight: 36, transform: nil)
    ctx.setLineWidth(26)
    ctx.addPath(path)
    ctx.strokePath()
    // indicator dots
    for i in 0..<2 {
        let dot = CGRect(x: 292 + CGFloat(i) * 72, y: y + 78, width: 44, height: 44)
        ctx.fillEllipse(in: dot)
    }
    // vent lines
    ctx.setLineWidth(20)
    for i in 0..<3 {
        let ly = y + 62 + CGFloat(i) * 38
        ctx.move(to: CGPoint(x: 470, y: ly))
        ctx.addLine(to: CGPoint(x: 720, y: ly))
        ctx.strokePath()
    }
}
unit(y: 545)
unit(y: 275)

guard let image = ctx.makeImage() else { fatalError("cannot make image") }
let outPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-1024.png"
let url = URL(fileURLWithPath: outPath)
guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
    fatalError("cannot create destination")
}
CGImageDestinationAddImage(dest, image, nil)
if !CGImageDestinationFinalize(dest) { fatalError("cannot write png") }
print("icon written to \(outPath)")
