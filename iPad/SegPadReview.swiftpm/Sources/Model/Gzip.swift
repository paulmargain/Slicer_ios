import Foundation
import Compression

/// Minimal gzip (RFC 1952) support on top of Apple's Compression framework.
/// `COMPRESSION_ZLIB` in Compression is raw DEFLATE (RFC 1951), so we parse and
/// write the gzip wrapper ourselves.
enum Gzip {
    enum GzipError: LocalizedError {
        case badHeader
        case corrupt
        case truncated
        case streamInit

        var errorDescription: String? {
            switch self {
            case .badHeader: return "The gzip header is invalid."
            case .corrupt: return "The compressed data is corrupt."
            case .truncated: return "The compressed file is truncated."
            case .streamInit: return "Could not start the decompressor."
            }
        }
    }

    static func isGzip(_ data: Data) -> Bool {
        guard data.count >= 18 else { return false }
        let s = data.startIndex
        return data[s] == 0x1f && data[s + 1] == 0x8b
    }

    // MARK: Decompression

    static func decompress(_ data: Data) throws -> Data {
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Data in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { throw GzipError.badHeader }
            let total = raw.count
            guard total >= 18 else { throw GzipError.truncated }
            // ISIZE of the last member: a good size hint for single-member files (< 4 GB).
            let isize = Int(UInt32(base[total - 4]) | UInt32(base[total - 3]) << 8
                            | UInt32(base[total - 2]) << 16 | UInt32(base[total - 1]) << 24)
            var output = Data()
            var pos = 0
            var member = 0
            while pos + 18 <= total, base[pos] == 0x1f, base[pos + 1] == 0x8b {
                let headerLength = try memberHeaderLength(base + pos, total - pos)
                pos += headerLength
                let (consumed, chunk) = try inflate(base + pos, total - pos,
                                                    sizeHint: member == 0 ? isize : 1 << 20)
                if member == 0 { output = chunk } else { output.append(chunk) }
                pos += consumed + 8 // CRC32 + ISIZE trailer
                member += 1
            }
            if member == 0 { throw GzipError.badHeader }
            return output
        }
    }

    private static func memberHeaderLength(_ p: UnsafePointer<UInt8>, _ count: Int) throws -> Int {
        guard count >= 10, p[2] == 8 else { throw GzipError.badHeader }
        let flags = p[3]
        var pos = 10
        if flags & 0x04 != 0 { // FEXTRA
            guard pos + 2 <= count else { throw GzipError.truncated }
            pos += 2 + (Int(p[pos]) | Int(p[pos + 1]) << 8)
        }
        if flags & 0x08 != 0 { // FNAME
            while pos < count && p[pos] != 0 { pos += 1 }
            pos += 1
        }
        if flags & 0x10 != 0 { // FCOMMENT
            while pos < count && p[pos] != 0 { pos += 1 }
            pos += 1
        }
        if flags & 0x02 != 0 { pos += 2 } // FHCRC
        guard pos < count else { throw GzipError.truncated }
        return pos
    }

    /// Inflates one raw DEFLATE stream. Returns bytes of input consumed and the output.
    private static func inflate(_ src: UnsafePointer<UInt8>, _ srcCount: Int, sizeHint: Int) throws -> (Int, Data) {
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw GzipError.streamInit
        }
        defer { compression_stream_destroy(stream) }

        var capacity = max(sizeHint, 64 * 1024) + 64
        guard var buffer = malloc(capacity)?.assumingMemoryBound(to: UInt8.self) else { throw GzipError.corrupt }
        var produced = 0
        stream.pointee.src_ptr = src
        stream.pointee.src_size = srcCount
        let finalize = Int32(bitPattern: COMPRESSION_STREAM_FINALIZE.rawValue)

        while true {
            stream.pointee.dst_ptr = buffer + produced
            stream.pointee.dst_size = capacity - produced
            let status = compression_stream_process(stream, finalize)
            let newProduced = capacity - stream.pointee.dst_size
            let progressed = newProduced != produced
            produced = newProduced
            if status == COMPRESSION_STATUS_END { break }
            if status == COMPRESSION_STATUS_ERROR { free(buffer); throw GzipError.corrupt }
            if stream.pointee.dst_size == 0 {
                capacity = capacity * 2
                guard let grown = realloc(buffer, capacity)?.assumingMemoryBound(to: UInt8.self) else {
                    free(buffer); throw GzipError.corrupt
                }
                buffer = grown
            } else if stream.pointee.src_size == 0 && !progressed {
                free(buffer); throw GzipError.truncated
            }
        }
        let consumed = srcCount - stream.pointee.src_size
        let data = Data(bytesNoCopy: buffer, count: produced, deallocator: .free)
        return (consumed, data)
    }

    // MARK: Compression

    static func compress(_ data: Data, level: Int = 6) throws -> Data {
        var out = Data([0x1f, 0x8b, 0x08, 0x00, 0, 0, 0, 0, 0x00, 0xff])
        let crc = CRC32.checksum(data)
        let deflated: Data = try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Data in
            let src = raw.bindMemory(to: UInt8.self).baseAddress ?? UnsafePointer(bitPattern: 1)!
            let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
            defer { stream.deallocate() }
            guard compression_stream_init(stream, COMPRESSION_STREAM_ENCODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
                throw GzipError.streamInit
            }
            defer { compression_stream_destroy(stream) }
            stream.pointee.src_ptr = src
            stream.pointee.src_size = raw.count
            let chunk = 1 << 20
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
            defer { buffer.deallocate() }
            var result = Data()
            let finalize = Int32(bitPattern: COMPRESSION_STREAM_FINALIZE.rawValue)
            while true {
                stream.pointee.dst_ptr = buffer
                stream.pointee.dst_size = chunk
                let status = compression_stream_process(stream, finalize)
                let n = chunk - stream.pointee.dst_size
                if n > 0 { result.append(buffer, count: n) }
                if status == COMPRESSION_STATUS_END { break }
                if status == COMPRESSION_STATUS_ERROR { throw GzipError.corrupt }
            }
            return result
        }
        out.append(deflated)
        var trailer = [UInt8](repeating: 0, count: 8)
        let size = UInt32(truncatingIfNeeded: data.count)
        for i in 0..<4 {
            trailer[i] = UInt8(truncatingIfNeeded: crc >> (8 * UInt32(i)))
            trailer[4 + i] = UInt8(truncatingIfNeeded: size >> (8 * UInt32(i)))
        }
        out.append(contentsOf: trailer)
        return out
    }
}

/// Table-driven CRC-32 (IEEE), slicing-by-4 for speed.
enum CRC32 {
    private static let tables: [[UInt32]] = {
        var t0 = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 { c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1) }
            t0[i] = c
        }
        var tables = [t0]
        for k in 1..<4 {
            var t = [UInt32](repeating: 0, count: 256)
            for i in 0..<256 {
                let prev = tables[k - 1][i]
                t[i] = (prev >> 8) ^ t0[Int(prev & 0xff)]
            }
            tables.append(t)
        }
        return tables
    }()

    static func checksum(_ data: Data) -> UInt32 {
        let flat = tables.flatMap { $0 }
        return flat.withUnsafeBufferPointer { tp -> UInt32 in
            let t = tp.baseAddress!
            return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> UInt32 in
                var crc: UInt32 = 0xFFFF_FFFF
                guard let p0 = raw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                var p = p0
                var n = raw.count
                while n >= 4 {
                    let w = crc ^ (UInt32(p[0]) | UInt32(p[1]) << 8 | UInt32(p[2]) << 16 | UInt32(p[3]) << 24)
                    crc = t[768 + Int(w & 0xff)] ^ t[512 + Int((w >> 8) & 0xff)]
                        ^ t[256 + Int((w >> 16) & 0xff)] ^ t[Int(w >> 24)]
                    p += 4
                    n -= 4
                }
                while n > 0 {
                    crc = t[Int((crc ^ UInt32(p[0])) & 0xff)] ^ (crc >> 8)
                    p += 1
                    n -= 1
                }
                return crc ^ 0xFFFF_FFFF
            }
        }
    }
}
