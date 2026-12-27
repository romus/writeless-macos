import Foundation

/// Unpacks a single-member gzip file. Foundation inflates raw deflate data but
/// does not know the gzip wrapper around it.
///
/// The trailing CRC is not checked: callers verify a SHA-256 of the whole file.
public enum Gzip {
    public enum Failure: Error, Equatable {
        case notGzip
    }

    private static let trailerLength = 8

    public static func unpack(_ data: Data) throws -> Data {
        let body = try deflateRange(in: data)
        return try (data.subdata(in: body) as NSData).decompressed(using: .zlib) as Data
    }

    /// RFC 1952: ten fixed bytes, then the optional fields the flags announce.
    private static func deflateRange(in data: Data) throws -> Range<Data.Index> {
        let bytes = [UInt8](data.prefix(4096))
        guard bytes.count > 10, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 8 else {
            throw Failure.notGzip
        }
        let flags = bytes[3]
        var offset = 10

        if flags & 0x04 != 0 {
            guard offset + 2 <= bytes.count else { throw Failure.notGzip }
            offset += 2 + Int(bytes[offset]) + Int(bytes[offset + 1]) << 8
        }
        // File name, then comment, both zero-terminated.
        for flag: UInt8 in [0x08, 0x10] where flags & flag != 0 {
            guard offset < bytes.count, let end = bytes[offset...].firstIndex(of: 0) else {
                throw Failure.notGzip
            }
            offset = end + 1
        }
        if flags & 0x02 != 0 { offset += 2 }

        guard offset + trailerLength < data.count else { throw Failure.notGzip }
        return (data.startIndex + offset)..<(data.endIndex - trailerLength)
    }
}
