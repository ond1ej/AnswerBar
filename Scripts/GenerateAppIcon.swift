// Generates the AnswerBar app icon PNGs into the asset catalog.
// Usage: swift Scripts/GenerateAppIcon.swift AnswerBar/Resources/Assets.xcassets/AppIcon.appiconset
import AppKit

let outputDirectory = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")

func drawIcon(pixels: Int) -> Data {
    let size = CGFloat(pixels)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    // macOS icon grid: 824/1024 body with a soft shadow.
    let inset = size * 100 / 1024
    let body = CGRect(x: inset, y: inset * 1.15, width: size - inset * 2, height: size - inset * 2)
    let radius = body.width * 0.225
    let path = CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -size * 0.012), blur: size * 0.03,
                  color: CGColor(gray: 0, alpha: 0.35))
    ctx.addPath(path)
    ctx.setFillColor(CGColor(srgbRed: 0.15, green: 0.35, blue: 0.85, alpha: 1))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                              colors: [CGColor(srgbRed: 0.27, green: 0.56, blue: 0.98, alpha: 1),
                                       CGColor(srgbRed: 0.12, green: 0.28, blue: 0.72, alpha: 1)] as CFArray,
                              locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: body.midX, y: body.maxY),
                           end: CGPoint(x: body.midX, y: body.minY), options: [])

    // A menu bar strip across the upper part of the icon.
    let barHeight = body.height * 0.2
    let bar = CGRect(x: body.minX, y: body.maxY - body.height * 0.36, width: body.width, height: barHeight)
    ctx.setFillColor(CGColor(gray: 1, alpha: 0.95))
    ctx.fill(bar)

    let ink = NSColor(srgbRed: 0.10, green: 0.16, blue: 0.30, alpha: 1)
    let fontSize = barHeight * 0.62
    let numberAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: fontSize, weight: .bold), .foregroundColor: ink
    ]
    let number = "5." as NSString
    let numberSize = number.size(withAttributes: numberAttributes)
    let circleDiameter = barHeight * 0.74
    let totalWidth = numberSize.width + circleDiameter * 0.25 + circleDiameter
    var x = bar.midX - totalWidth / 2
    number.draw(at: NSPoint(x: x, y: bar.midY - numberSize.height / 2), withAttributes: numberAttributes)
    x += numberSize.width + circleDiameter * 0.25
    let circle = CGRect(x: x, y: bar.midY - circleDiameter / 2, width: circleDiameter, height: circleDiameter)
    ctx.setStrokeColor(ink.cgColor)
    ctx.setLineWidth(max(1, barHeight * 0.07))
    ctx.strokeEllipse(in: circle.insetBy(dx: barHeight * 0.035, dy: barHeight * 0.035))
    let letterAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: circleDiameter * 0.58, weight: .bold), .foregroundColor: ink
    ]
    let letter = "E" as NSString
    let letterSize = letter.size(withAttributes: letterAttributes)
    letter.draw(at: NSPoint(x: circle.midX - letterSize.width / 2, y: circle.midY - letterSize.height / 2),
                withAttributes: letterAttributes)

    // Answer option lines below, one highlighted.
    let lineHeight = body.height * 0.065
    let lineX = body.minX + body.width * 0.18
    for i in 0..<3 {
        let y = bar.minY - body.height * 0.14 - CGFloat(i) * body.height * 0.13
        let dot = CGRect(x: lineX, y: y, width: lineHeight, height: lineHeight)
        ctx.setFillColor(CGColor(gray: 1, alpha: i == 1 ? 1 : 0.55))
        if i == 1 { ctx.fillEllipse(in: dot) } else {
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.7))
            ctx.setLineWidth(max(1, lineHeight * 0.14))
            ctx.strokeEllipse(in: dot.insetBy(dx: lineHeight * 0.07, dy: lineHeight * 0.07))
        }
        let line = CGRect(x: lineX + lineHeight * 1.6, y: y + lineHeight * 0.2,
                          width: body.width * (i == 1 ? 0.5 : 0.42), height: lineHeight * 0.6)
        let linePath = CGPath(roundedRect: line, cornerWidth: line.height / 2, cornerHeight: line.height / 2, transform: nil)
        ctx.addPath(linePath)
        ctx.setFillColor(CGColor(gray: 1, alpha: i == 1 ? 0.95 : 0.5))
        ctx.fillPath()
    }
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let specs: [(points: Int, scale: Int)] = [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)]
var images: [[String: String]] = []
for spec in specs {
    let pixels = spec.points * spec.scale
    let name = "icon_\(spec.points)x\(spec.points)\(spec.scale == 2 ? "@2x" : "").png"
    try! drawIcon(pixels: pixels).write(to: outputDirectory.appendingPathComponent(name))
    images.append(["idiom": "mac", "size": "\(spec.points)x\(spec.points)", "scale": "\(spec.scale)x", "filename": name])
}
let contents: [String: Any] = ["images": images, "info": ["version": 1, "author": "xcode"]]
let json = try! JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
try! json.write(to: outputDirectory.appendingPathComponent("Contents.json"))
print("Wrote \(specs.count) icon images to \(outputDirectory.path)")
