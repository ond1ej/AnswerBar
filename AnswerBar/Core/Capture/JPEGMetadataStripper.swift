import Foundation

/// Removes metadata segments from a baseline JPEG before it leaves the Mac.
///
/// ImageIO writes APP1 (Exif) and APP13 (IPTC/Photoshop) segments even when no metadata is
/// requested. This keeps only what decoding needs: SOI, APP0 (JFIF), APP2 `ICC_PROFILE`
/// (colour), quantization/Huffman tables, frame and scan headers, and the entropy-coded data.
/// It fails closed: anything it cannot parse returns nil and the image is not sent.
nonisolated enum JPEGMetadataStripper {
    private static let iccIdentifier = Array("ICC_PROFILE\0".utf8)

    static func strip(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return nil }
        var output: [UInt8] = [0xFF, 0xD8]
        output.reserveCapacity(bytes.count)
        var index = 2
        while index + 1 < bytes.count {
            guard bytes[index] == 0xFF else { return nil }
            let marker = bytes[index + 1]
            if marker == 0xFF { index += 1; continue } // fill byte
            // Markers without a length field.
            if marker == 0x01 || (0xD0...0xD7).contains(marker) {
                output += [0xFF, marker]
                index += 2
                continue
            }
            if marker == 0xD9 { // EOI before any scan: nothing to decode
                return nil
            }
            guard index + 3 < bytes.count else { return nil }
            let length = Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
            guard length >= 2, index + 2 + length <= bytes.count else { return nil }
            let segment = bytes[index..<(index + 2 + length)]
            if marker == 0xDA { // start of scan: the rest is image data up to and including EOI
                output += bytes[index...]
                return Data(output)
            }
            if keep(marker: marker, payload: bytes[(index + 4)..<(index + 2 + length)]) {
                output += segment
            }
            index += 2 + length
        }
        return nil
    }

    private static func keep(marker: UInt8, payload: ArraySlice<UInt8>) -> Bool {
        switch marker {
        case 0xE0: // APP0: JFIF header
            return true
        case 0xE2: // APP2: keep only the ICC colour profile
            return payload.starts(with: iccIdentifier)
        case 0xE1, 0xE3...0xEF, 0xFE: // other APPn (Exif, XMP, IPTC, maker notes…) and comments
            return false
        default: // tables, frame headers, restart interval…
            return true
        }
    }
}
