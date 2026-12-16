import AnswerBarKit
import AppKit
import ImageIO
import UniformTypeIdentifiers

/// A small generated image with a random code. A model that reads the code back proves
/// that image input really works for the chosen model.
enum ConnectionProbe {
    static func makeImage() -> (image: ImagePayload?, code: String) {
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        let code = String((0..<5).map { _ in alphabet.randomElement()! })
        let width = 360, height = 120
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            return (nil, code)
        }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let graphics = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 64, weight: .bold),
            .foregroundColor: NSColor.black
        ]
        let size = (code as NSString).size(withAttributes: attributes)
        (code as NSString).draw(at: NSPoint(x: (CGFloat(width) - size.width) / 2, y: (CGFloat(height) - size.height) / 2),
                                withAttributes: attributes)
        NSGraphicsContext.restoreGraphicsState()
        guard let image = context.makeImage() else { return (nil, code) }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return (nil, code)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return (nil, code) }
        return (ImagePayload(data: data as Data, mimeType: "image/png", pixelWidth: width, pixelHeight: height), code)
    }
}
