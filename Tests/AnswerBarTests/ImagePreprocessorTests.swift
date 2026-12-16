import AnswerBarKit
import AppKit
import ImageIO
import Testing
@testable import AnswerBar

@Suite("Image preprocessing")
struct ImagePreprocessorTests {
    /// A white "screenshot" with large black text lines, drawn top to bottom.
    private func screenshot(width: Int = 3000, height: Int = 2000, lines: [String]) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 90),
                                                         .foregroundColor: NSColor.black]
        for (index, line) in lines.enumerated() {
            (line as NSString).draw(at: NSPoint(x: 120, y: CGFloat(height) - 400 - CGFloat(index) * 180),
                                    withAttributes: attributes)
        }
        NSGraphicsContext.restoreGraphicsState()
        return try #require(context.makeImage())
    }

    private func options(maxEdge: Int = 1600, ocr: Bool = true, redact: Bool = false,
                         mask: CGFloat = 0) -> ImagePreprocessor.Options {
        .init(maxEdge: maxEdge, runOCR: ocr, redactPersonalData: redact, maskTopPoints: mask, scale: 2)
    }

    @Test func downscalesToTheModeLimitAndNeverUpscales() throws {
        let prepared = try ImagePreprocessor().prepare(try screenshot(lines: ["Question 1"]),
                                                       options: options(ocr: false))
        #expect(prepared.image.pixelWidth == 1600)
        #expect(prepared.image.pixelHeight == 1067)
        #expect(prepared.image.mimeType == "image/jpeg")

        let small = try ImagePreprocessor().prepare(try screenshot(width: 800, height: 600, lines: []),
                                                    options: options(maxEdge: 2400, ocr: false))
        #expect(small.image.pixelWidth == 800)
        #expect(small.image.pixelHeight == 600)
    }

    @Test func jpegCarriesNoMetadata() throws {
        let prepared = try ImagePreprocessor().prepare(try screenshot(lines: ["Metadata check"]),
                                                       options: options(ocr: false))
        let data = prepared.image.data
        #expect(data.prefix(2) == Data([0xFF, 0xD8]))
        let markers = Self.segmentMarkers(data)
        let metadataMarkers: Set<UInt8> = Set([0xE1] + Array(0xE3...0xEF) + [0xFE])
        #expect(markers.allSatisfy { !metadataMarkers.contains($0) },
                "markers: \(markers.map { String(format: "%02X", $0) })")
        #expect(markers.last == 0xDA)
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        #expect(CGImageSourceCreateImageAtIndex(source, 0, nil)?.width == 1600, "the stripped JPEG still decodes")
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyExifDictionary] == nil)
        #expect(properties[kCGImagePropertyGPSDictionary] == nil)
        #expect(properties[kCGImagePropertyTIFFDictionary] == nil)
        #expect(properties[kCGImagePropertyIPTCDictionary] == nil)
    }

    /// JPEG segment markers before the scan (SOS).
    static func segmentMarkers(_ data: Data) -> [UInt8] {
        let bytes = [UInt8](data)
        var markers: [UInt8] = []
        var index = 2
        while index + 3 < bytes.count, bytes[index] == 0xFF {
            let marker = bytes[index + 1]
            markers.append(marker)
            if marker == 0xDA { break }
            index += 2 + (Int(bytes[index + 2]) << 8 | Int(bytes[index + 3]))
        }
        return markers
    }

    @Test func recognizesTextInReadingOrder() throws {
        let prepared = try ImagePreprocessor().prepare(
            try screenshot(lines: ["5. Which planet is largest?", "A) Mars", "B) Jupiter"]), options: options())
        let text = try #require(prepared.ocrText)
        let question = try #require(text.range(of: "largest"))
        let jupiter = try #require(text.range(of: "Jupiter"))
        #expect(question.lowerBound < jupiter.lowerBound)
    }

    @Test func redactsPersonalDataFromTextAndPixels() throws {
        let prepared = try ImagePreprocessor().prepare(
            try screenshot(lines: ["Student: jan.novak@example.cz", "1. What is 7 x 8?"]),
            options: options(redact: true))
        #expect(prepared.redactionCount >= 1)
        let text = try #require(prepared.ocrText)
        #expect(!text.contains("example.cz"))
        #expect(text.contains("[redacted]"))
    }

    @Test func dropsTextUnderTheMaskedMenuBar() throws {
        // Masking the top 300 pt (600 px at 2×) removes the first line (drawn ~400 px from the top).
        let image = try screenshot(lines: ["MENUBAR SECRET", "", "", "", "Visible question text"])
        let prepared = try ImagePreprocessor().prepare(image, options: options(mask: 300))
        let text = try #require(prepared.ocrText)
        #expect(!text.contains("SECRET"))
        #expect(text.contains("Visible"))
    }
}

@Suite("JPEG metadata stripping")
struct JPEGMetadataStripperTests {
    private func segment(_ marker: UInt8, _ payload: [UInt8]) -> [UInt8] {
        let length = payload.count + 2
        return [0xFF, marker, UInt8(length >> 8), UInt8(length & 0xFF)] + payload
    }

    @Test func dropsExifXMPIPTCAndCommentsButKeepsJFIFAndICC() throws {
        let jfif = segment(0xE0, Array("JFIF\0".utf8) + [1, 1, 0, 0, 1, 0, 1, 0, 0])
        let exif = segment(0xE1, Array("Exif\0\0".utf8) + [0x4D, 0x4D, 0, 42])
        let icc = segment(0xE2, Array("ICC_PROFILE\0".utf8) + [1, 1])
        let otherAPP2 = segment(0xE2, Array("MPF\0".utf8))
        let iptc = segment(0xED, Array("Photoshop 3.0\0".utf8))
        let comment = segment(0xFE, Array("Captured on Ondřej's Mac".utf8))
        let table = segment(0xDB, [0] + Array(repeating: 1, count: 64))
        let scan = segment(0xDA, [1, 1, 0, 0, 63, 0]) + [0x12, 0x34, 0xFF, 0x00, 0x56] + [0xFF, 0xD9]
        let input = [0xFF, 0xD8] + jfif + exif + icc + otherAPP2 + iptc + comment + table + scan
        let output = try #require(JPEGMetadataStripper.strip(Data(input)))
        #expect([UInt8](output) == [0xFF, 0xD8] + jfif + icc + table + scan)
    }

    @Test func failsClosedOnMalformedInput() {
        #expect(JPEGMetadataStripper.strip(Data([0x89, 0x50, 0x4E, 0x47])) == nil) // PNG signature
        #expect(JPEGMetadataStripper.strip(Data([0xFF, 0xD8, 0xFF, 0xE1, 0x00, 0x40, 0x00])) == nil) // truncated
        #expect(JPEGMetadataStripper.strip(Data([0xFF, 0xD8, 0xFF, 0xD9])) == nil) // no scan
    }
}
