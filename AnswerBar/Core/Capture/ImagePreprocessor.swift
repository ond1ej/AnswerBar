import AnswerBarKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// The image and text that may be sent to an AI provider for one capture.
nonisolated struct PreparedCapture: Sendable {
    var image: ImagePayload
    var ocrText: String?
    var redactionCount: Int
}

/// Turns a captured display image into a privacy-conscious upload:
/// optional on-device OCR (Czech + English), optional masking of personal data and the
/// menu bar, downscaling to the performance mode's size, and JPEG encoding without metadata.
/// Everything happens in memory.
nonisolated struct ImagePreprocessor: Sendable {
    struct Options: Sendable {
        var maxEdge: Int
        var runOCR: Bool
        var redactPersonalData: Bool
        /// Height of the menu bar in points to blank out (0 = keep).
        var maskTopPoints: CGFloat
        var scale: CGFloat
        var jpegQuality: CGFloat = 0.85
    }

    enum Failure: LocalizedError {
        case encodingFailed
        var errorDescription: String? { "The screenshot could not be prepared for analysis." }
    }

    func prepare(_ image: CGImage, options: Options) throws -> PreparedCapture {
        var ocrText: String?
        var redactRects: [CGRect] = [] // normalized, origin bottom-left (Vision convention)
        var redactions = 0

        if options.runOCR || options.redactPersonalData {
            var lines = try recognizeText(in: image)
            if options.maskTopPoints > 0 {
                // Drop text from the masked menu bar strip (it includes AnswerBar's own answers).
                let maskedFraction = options.maskTopPoints * options.scale / CGFloat(image.height)
                lines.removeAll { $0.box.midY > 1 - maskedFraction }
            }
            if options.redactPersonalData {
                for line in lines {
                    for range in PrivacyRedactor.sensitiveRanges(in: line.text) {
                        // Fail closed: if Vision cannot place the match, mask the whole line.
                        let box = (try? line.candidate.boundingBox(for: range)?.boundingBox) ?? line.box
                        redactRects.append(box)
                        redactions += 1
                    }
                }
            }
            if options.runOCR {
                let joined = lines.map(\.text).joined(separator: "\n")
                ocrText = options.redactPersonalData ? PrivacyRedactor.redact(joined).text : joined
            }
        }

        // Output size: never upscale; cap the longest edge.
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let factor = min(1, CGFloat(options.maxEdge) / max(width, height))
        let outW = max(1, Int((width * factor).rounded()))
        let outH = max(1, Int((height * factor).rounded()))

        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw Failure.encodingFailed
        }
        context.interpolationQuality = .high
        let outRect = CGRect(x: 0, y: 0, width: outW, height: outH)
        context.draw(image, in: outRect)

        context.setFillColor(CGColor(gray: 0, alpha: 1))
        for box in redactRects {
            let r = CGRect(x: box.minX * CGFloat(outW), y: box.minY * CGFloat(outH),
                           width: box.width * CGFloat(outW), height: box.height * CGFloat(outH))
            context.fill(r.insetBy(dx: -2, dy: -2))
        }
        if options.maskTopPoints > 0 {
            let maskHeight = options.maskTopPoints * options.scale * factor
            // CGContext origin is bottom-left: the menu bar is the top strip.
            context.setFillColor(CGColor(gray: 0.5, alpha: 1))
            context.fill(CGRect(x: 0, y: CGFloat(outH) - maskHeight, width: CGFloat(outW), height: maskHeight))
        }

        guard let output = context.makeImage() else { throw Failure.encodingFailed }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw Failure.encodingFailed
        }
        let properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: options.jpegQuality]
        CGImageDestinationAddImage(destination, output, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Failure.encodingFailed }
        // ImageIO still writes Exif and IPTC segments; drop every metadata segment (fails closed).
        guard let clean = JPEGMetadataStripper.strip(data as Data) else { throw Failure.encodingFailed }

        return PreparedCapture(image: ImagePayload(data: clean, mimeType: "image/jpeg",
                                                   pixelWidth: outW, pixelHeight: outH),
                               ocrText: ocrText, redactionCount: redactions)
    }

    struct RecognizedLine {
        let text: String
        let candidate: VNRecognizedText
        let box: CGRect
    }

    /// Accurate Vision OCR in reading order (top to bottom, then left to right).
    func recognizeText(in image: CGImage) throws -> [RecognizedLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["cs-CZ", "en-US"]
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let lines = (request.results ?? []).compactMap { observation -> RecognizedLine? in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            return RecognizedLine(text: candidate.string, candidate: candidate, box: observation.boundingBox)
        }
        return lines.sorted { a, b in
            // Same visual row when vertical centers are within half a line height.
            if abs(a.box.midY - b.box.midY) < min(a.box.height, b.box.height) / 2 {
                return a.box.minX < b.box.minX
            }
            return a.box.midY > b.box.midY
        }
    }
}
