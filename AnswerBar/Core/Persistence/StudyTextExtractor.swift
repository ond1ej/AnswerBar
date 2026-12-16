import AppKit
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

/// Extracts plain text from study materials, locally. Scanned PDFs and images use Vision OCR.
nonisolated enum StudyTextExtractor {
    static let maxFileBytes = 60 * 1024 * 1024
    static let maxCharacters = 3_000_000

    static let supportedTypes: [UTType] = [
        .pdf, .plainText, .utf8PlainText, .text, .rtf, .png, .jpeg, .tiff, .heic, .image,
        UTType(filenameExtension: "md") ?? .plainText,
        UTType("org.openxmlformats.wordprocessingml.document") ?? .data
    ]

    enum Kind: String, Codable, Sendable {
        case pdf, text, markdown, docx, rtf, image

        var displayName: String {
            switch self {
            case .pdf: "PDF"
            case .text: "Text"
            case .markdown: "Markdown"
            case .docx: "Word"
            case .rtf: "Rich Text"
            case .image: "Image"
            }
        }
    }

    enum Failure: LocalizedError {
        case unsupported(String)
        case tooLarge
        case unreadable(String)
        case empty

        var errorDescription: String? {
            switch self {
            case .unsupported(let ext): "Unsupported file type “\(ext)”."
            case .tooLarge: "The file is larger than 60 MB."
            case .unreadable(let reason): "The file could not be read: \(reason)"
            case .empty: "No text was found in the file."
            }
        }
    }

    static func kind(for url: URL) -> Kind? {
        switch url.pathExtension.lowercased() {
        case "pdf": .pdf
        case "txt", "text": .text
        case "md", "markdown": .markdown
        case "docx": .docx
        case "rtf": .rtf
        case "png", "jpg", "jpeg", "heic", "tif", "tiff", "gif", "bmp", "webp": .image
        default: nil
        }
    }

    /// Extracts text. Must be called while the security-scoped resource is being accessed.
    @concurrent
    static func extract(from url: URL) async throws -> (kind: Kind, text: String) {
        guard let kind = kind(for: url) else { throw Failure.unsupported(url.pathExtension) }
        // An unknown size is not a small size: refuse the file rather than read it unbounded.
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
            throw Failure.unreadable("its size could not be determined")
        }
        guard size <= maxFileBytes else { throw Failure.tooLarge }

        let text: String
        switch kind {
        case .pdf: text = try pdfText(url)
        case .text, .markdown: text = try plainText(url)
        case .docx: text = try attributedText(url, type: .officeOpenXML)
        case .rtf: text = try attributedText(url, type: .rtf)
        case .image: text = try imageText(url)
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw Failure.empty }
        return (kind, String(trimmed.prefix(maxCharacters)))
    }

    static func plainText(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        let encodings: [String.Encoding] = [.utf8, .windowsCP1250, .isoLatin2, .macOSRoman]
        for encoding in encodings {
            if let s = String(data: data, encoding: encoding) { return s }
        }
        throw Failure.unreadable("unknown text encoding")
    }

    static func attributedText(_ url: URL, type: NSAttributedString.DocumentType) throws -> String {
        do {
            return try NSAttributedString(url: url, options: [.documentType: type], documentAttributes: nil).string
        } catch {
            throw Failure.unreadable(error.localizedDescription)
        }
    }

    static func pdfText(_ url: URL) throws -> String {
        guard let document = PDFDocument(url: url) else { throw Failure.unreadable("invalid PDF") }
        if document.isLocked { throw Failure.unreadable("the PDF is password protected") }
        var pages: [String] = []
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            let embedded = page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if embedded.count >= 40 {
                pages.append(embedded)
            } else if let image = render(page) {
                // Scanned page: fall back to OCR.
                pages.append((try? ocr(image)) ?? embedded)
            }
            if pages.reduce(0, { $0 + $1.count }) > maxCharacters { break }
        }
        return pages.joined(separator: "\n\n")
    }

    static func imageText(_ url: URL) throws -> String {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw Failure.unreadable("invalid image")
        }
        return try ocr(image)
    }

    private static func render(_ page: PDFPage) -> CGImage? {
        let bounds = page.bounds(for: .mediaBox)
        let scale: CGFloat = 2
        let width = Int(bounds.width * scale), height = Int(bounds.height * scale)
        guard width > 0, height > 0, width < 10_000, height < 10_000,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: context)
        return context.makeImage()
    }

    static func ocr(_ image: CGImage) throws -> String {
        let lines = try ImagePreprocessor().recognizeText(in: image)
        return lines.map(\.text).joined(separator: "\n")
    }
}
