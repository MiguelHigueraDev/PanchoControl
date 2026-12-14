import Compression
import Foundation

enum ZipError: LocalizedError {
    case invalidArchive
    case unsupportedCompression(UInt16)
    case decompressionFailed

    var errorDescription: String? {
        switch self {
        case .invalidArchive:
            return "El archivo KMZ/ZIP no es válido o está corrupto."
        case .unsupportedCompression(let method):
            return "Método de compresión ZIP no soportado (\(method))."
        case .decompressionFailed:
            return "Error al descomprimir el contenido del KMZ."
        }
    }
}

/// Pure-Swift ZIP reader for extracting `.kml` and `.wpml` files from `.kmz` archives
/// using Apple's native `Compression` framework (no external dependencies).
enum ZipReader {
    struct Entry: Sendable {
        let path: String
        let data: Data
    }

    /// Extracts all entries from a ZIP/KMZ `Data` buffer.
    static func extractAll(from archive: Data) throws -> [Entry] {
        let bytes = [UInt8](archive)
        guard let eocdOffset = findEOCD(in: bytes) else {
            throw ZipError.invalidArchive
        }

        let entryCount = Int(readU16(bytes, eocdOffset + 10))
        let cdOffset = Int(readU32(bytes, eocdOffset + 16))
        guard cdOffset >= 0, cdOffset <= bytes.count else {
            throw ZipError.invalidArchive
        }

        var entries = [Entry]()
        var cursor = cdOffset

        for _ in 0..<entryCount {
            guard cursor + 46 <= bytes.count, readU32(bytes, cursor) == 0x0201_4B50 else {
                throw ZipError.invalidArchive
            }
            let method = readU16(bytes, cursor + 10)
            let compressedSize = Int(readU32(bytes, cursor + 20))
            let uncompressedSize = Int(readU32(bytes, cursor + 24))
            let nameLen = Int(readU16(bytes, cursor + 28))
            let extraLen = Int(readU16(bytes, cursor + 30))
            let commentLen = Int(readU16(bytes, cursor + 32))
            let localHeaderOffset = Int(readU32(bytes, cursor + 42))

            guard cursor + 46 + nameLen <= bytes.count else {
                throw ZipError.invalidArchive
            }
            let nameData = Data(bytes[(cursor + 46)..<(cursor + 46 + nameLen)])
            let path = String(data: nameData, encoding: .utf8) ?? ""
            cursor += 46 + nameLen + extraLen + commentLen

            // Skip directories
            if path.hasSuffix("/") { continue }

            guard localHeaderOffset + 30 <= bytes.count,
                  readU32(bytes, localHeaderOffset) == 0x0403_4B50 else {
                throw ZipError.invalidArchive
            }
            let localNameLen = Int(readU16(bytes, localHeaderOffset + 26))
            let localExtraLen = Int(readU16(bytes, localHeaderOffset + 28))
            let dataStart = localHeaderOffset + 30 + localNameLen + localExtraLen
            let dataEnd = dataStart + compressedSize
            guard dataEnd <= bytes.count else {
                throw ZipError.invalidArchive
            }

            let compressedSlice = Data(bytes[dataStart..<dataEnd])
            let fileData: Data
            switch method {
            case 0: // Stored (uncompressed)
                fileData = compressedSlice
            case 8: // Deflate (raw RFC 1951)
                fileData = try inflateRaw(compressedSlice, expectedSize: uncompressedSize)
            default:
                throw ZipError.unsupportedCompression(method)
            }
            entries.append(Entry(path: path, data: fileData))
        }

        return entries
    }

    private static func findEOCD(in bytes: [UInt8]) -> Int? {
        guard bytes.count >= 22 else { return nil }
        let minOffset = max(0, bytes.count - 65_557)
        var i = bytes.count - 22
        while i >= minOffset {
            if bytes[i] == 0x50, bytes[i + 1] == 0x4B, bytes[i + 2] == 0x05, bytes[i + 3] == 0x06 {
                return i
            }
            i -= 1
        }
        return nil
    }

    private static func inflateRaw(_ compressed: Data, expectedSize: Int) throws -> Data {
        if compressed.isEmpty { return Data() }
        let capacity = max(expectedSize, 4096)
        var dst = Data(count: capacity)
        let decodedSize = dst.withUnsafeMutableBytes { dstBuf in
            compressed.withUnsafeBytes { srcBuf -> Int in
                guard let dstPtr = dstBuf.bindMemory(to: UInt8.self).baseAddress,
                      let srcPtr = srcBuf.bindMemory(to: UInt8.self).baseAddress else {
                    return 0
                }
                return compression_decode_buffer(
                    dstPtr,
                    capacity,
                    srcPtr,
                    compressed.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard decodedSize > 0 else {
            throw ZipError.decompressionFailed
        }
        dst.count = decodedSize
        return dst
    }

    private static func readU16(_ b: [UInt8], _ o: Int) -> UInt16 {
        UInt16(b[o]) | (UInt16(b[o + 1]) << 8)
    }

    private static func readU32(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o])
            | (UInt32(b[o + 1]) << 8)
            | (UInt32(b[o + 2]) << 16)
            | (UInt32(b[o + 3]) << 24)
    }
}

/// Pure-Swift standard ZIP writer (Stored + IEEE CRC-32) for lossless `.kmz` packaging,
/// compatible with DJI Fly, DJI Pilot 2, Google Earth, macOS Archive Utility, and `ZipReader`.
enum ZipWriter {
    static func createArchive(entries: [ZipReader.Entry]) -> Data {
        var out = Data()
        var centralDirectory = Data()

        for entry in entries {
            let nameBytes = [UInt8](entry.path.utf8)
            let dataBytes = [UInt8](entry.data)
            let crc = crc32(dataBytes)
            let size = UInt32(dataBytes.count)
            let localHeaderOffset = UInt32(out.count)

            // Local file header
            appendU32(&out, 0x0403_4B50)
            appendU16(&out, 20) // version needed (2.0)
            appendU16(&out, 0)  // general purpose bit flag
            appendU16(&out, 0)  // compression method: stored
            appendU16(&out, 0)  // mod time
            appendU16(&out, 0)  // mod date
            appendU32(&out, crc)
            appendU32(&out, size)
            appendU32(&out, size)
            appendU16(&out, UInt16(nameBytes.count))
            appendU16(&out, 0)  // extra field length
            out.append(contentsOf: nameBytes)
            out.append(contentsOf: dataBytes)

            // Central directory header
            appendU32(&centralDirectory, 0x0201_4B50)
            appendU16(&centralDirectory, 20) // version made by
            appendU16(&centralDirectory, 20) // version needed
            appendU16(&centralDirectory, 0)  // flags
            appendU16(&centralDirectory, 0)  // method: stored
            appendU16(&centralDirectory, 0)  // mod time
            appendU16(&centralDirectory, 0)  // mod date
            appendU32(&centralDirectory, crc)
            appendU32(&centralDirectory, size)
            appendU32(&centralDirectory, size)
            appendU16(&centralDirectory, UInt16(nameBytes.count))
            appendU16(&centralDirectory, 0)  // extra len
            appendU16(&centralDirectory, 0)  // comment len
            appendU16(&centralDirectory, 0)  // disk number start
            appendU16(&centralDirectory, 0)  // internal file attributes
            appendU32(&centralDirectory, 0)  // external file attributes
            appendU32(&centralDirectory, localHeaderOffset)
            centralDirectory.append(contentsOf: nameBytes)
        }

        let cdOffset = UInt32(out.count)
        let cdSize = UInt32(centralDirectory.count)
        out.append(centralDirectory)

        // End of central directory record
        appendU32(&out, 0x0605_4B50)
        appendU16(&out, 0) // disk number
        appendU16(&out, 0) // cd start disk
        appendU16(&out, UInt16(entries.count))
        appendU16(&out, UInt16(entries.count))
        appendU32(&out, cdSize)
        appendU32(&out, cdOffset)
        appendU16(&out, 0) // comment length
        return out
    }

    private static let crc32Table: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 {
                if (c & 1) != 0 {
                    c = 0xEDB8_8320 ^ (c >> 1)
                } else {
                    c >>= 1
                }
            }
            return c
        }
    }()

    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for b in bytes {
            let idx = Int((crc ^ UInt32(b)) & 0xFF)
            crc = crc32Table[idx] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }

    private static func appendU16(_ data: inout Data, _ value: UInt16) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
    }

    private static func appendU32(_ data: inout Data, _ value: UInt32) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }
}
