import Foundation
import Accelerate
import simd

enum NiftiError: LocalizedError {
    case tooSmall
    case notNifti
    case separateImageFile
    case unsupportedDatatype(Int)
    case truncated
    case badDimensions
    case tooManyLabels(Int)
    case geometryMismatch(String)

    var errorDescription: String? {
        switch self {
        case .tooSmall: return "The file is too small to be a NIfTI image."
        case .notNifti: return "This is not a NIfTI file (.nii or .nii.gz)."
        case .separateImageFile: return "Two-file NIfTI (.hdr/.img) is not supported. Please use .nii or .nii.gz."
        case .unsupportedDatatype(let d): return "Unsupported NIfTI data type (\(d))."
        case .truncated: return "The NIfTI file is truncated."
        case .badDimensions: return "The NIfTI image has invalid dimensions."
        case .tooManyLabels(let n): return "The segmentation has \(n) different labels; at most 255 are supported."
        case .geometryMismatch(let s): return s
        }
    }
}

enum NiftiDatatype: Int {
    case uint8 = 2, int16 = 4, int32 = 8, float32 = 16, float64 = 64
    case int8 = 256, uint16 = 512, uint32 = 768, int64 = 1024, uint64 = 1280

    var byteSize: Int {
        switch self {
        case .uint8, .int8: return 1
        case .int16, .uint16: return 2
        case .int32, .uint32, .float32: return 4
        case .float64, .int64, .uint64: return 8
        }
    }

    var isFloatingPoint: Bool { self == .float32 || self == .float64 }
}

/// The parts of a NIfTI-1 / NIfTI-2 header that matter for reading and for
/// writing a segmentation on exactly the same voxel grid.
struct NiftiHeader {
    var version = 1
    var dim = [Int](repeating: 1, count: 8)
    var pixdim = [Double](repeating: 1, count: 8)
    var datatype = 2
    var bitpix = 8
    var voxOffset = 352
    var sclSlope = 1.0
    var sclInter = 0.0
    var calMin = 0.0
    var calMax = 0.0
    var dimInfo: UInt8 = 0
    var xyztUnits = 2  // mm
    var intentCode = 0
    var qformCode = 0
    var sformCode = 0
    var quatern = SIMD3<Double>(0, 0, 0)  // b, c, d
    var qoffset = SIMD3<Double>(0, 0, 0)
    var srowX = [Double](repeating: 0, count: 4)
    var srowY = [Double](repeating: 0, count: 4)
    var srowZ = [Double](repeating: 0, count: 4)
    var descrip = ""

    var nx: Int { max(dim[1], 1) }
    var ny: Int { dim[0] >= 2 ? max(dim[2], 1) : 1 }
    var nz: Int { dim[0] >= 3 ? max(dim[3], 1) : 1 }
    var voxelCount: Int { nx * ny * nz }

    var spacing: SIMD3<Double> {
        func s(_ v: Double) -> Double { (v.isFinite && abs(v) > 1e-9) ? abs(v) : 1 }
        return SIMD3(s(pixdim[1]), s(pixdim[2]), s(pixdim[3]))
    }

    /// Voxel (i, j, k) to world RAS (mm), following the NIfTI-1 rules.
    /// sform is preferred when present (same choice as nibabel), then qform, then pixdim only.
    var ijkToRAS: simd_double4x4 {
        if sformCode > 0 {
            return simd_double4x4(rows: [
                SIMD4(srowX[0], srowX[1], srowX[2], srowX[3]),
                SIMD4(srowY[0], srowY[1], srowY[2], srowY[3]),
                SIMD4(srowZ[0], srowZ[1], srowZ[2], srowZ[3]),
                SIMD4(0, 0, 0, 1)
            ])
        }
        if qformCode > 0 {
            return quaternionMatrix()
        }
        // ANALYZE-style fallback (method 1 in nifti1.h).
        let sp = spacing
        return simd_double4x4(rows: [
            SIMD4(sp.x, 0, 0, 0),
            SIMD4(0, sp.y, 0, 0),
            SIMD4(0, 0, sp.z, 0),
            SIMD4(0, 0, 0, 1)
        ])
    }

    private func quaternionMatrix() -> simd_double4x4 {
        var b = quatern.x, c = quatern.y, d = quatern.z
        var a = 1.0 - (b * b + c * c + d * d)
        if a < 1e-7 {
            a = 1.0 / sqrt(b * b + c * c + d * d)
            b *= a; c *= a; d *= a
            a = 0
        } else {
            a = sqrt(a)
        }
        let sp = spacing
        let xd = sp.x, yd = sp.y
        let qfac: Double = pixdim[0] < 0 ? -1 : 1
        let zd = sp.z * qfac
        return simd_double4x4(rows: [
            SIMD4((a * a + b * b - c * c - d * d) * xd, 2 * (b * c - a * d) * yd, 2 * (b * d + a * c) * zd, qoffset.x),
            SIMD4(2 * (b * c + a * d) * xd, (a * a + c * c - b * b - d * d) * yd, 2 * (c * d - a * b) * zd, qoffset.y),
            SIMD4(2 * (b * d - a * c) * xd, 2 * (c * d + a * b) * yd, (a * a + d * d - c * c - b * b) * zd, qoffset.z),
            SIMD4(0, 0, 0, 1)
        ])
    }
}

private struct ByteReader {
    let base: UnsafeRawPointer
    let swap: Bool

    func i16(_ o: Int) -> Int {
        let v = base.loadUnaligned(fromByteOffset: o, as: Int16.self)
        return Int(swap ? v.byteSwapped : v)
    }
    func i32(_ o: Int) -> Int {
        let v = base.loadUnaligned(fromByteOffset: o, as: Int32.self)
        return Int(swap ? v.byteSwapped : v)
    }
    func i64(_ o: Int) -> Int {
        let v = base.loadUnaligned(fromByteOffset: o, as: Int64.self)
        return Int(swap ? v.byteSwapped : v)
    }
    func f32(_ o: Int) -> Double {
        let v = base.loadUnaligned(fromByteOffset: o, as: UInt32.self)
        return Double(Float(bitPattern: swap ? v.byteSwapped : v))
    }
    func f64(_ o: Int) -> Double {
        let v = base.loadUnaligned(fromByteOffset: o, as: UInt64.self)
        return Double(bitPattern: swap ? v.byteSwapped : v)
    }
    func u8(_ o: Int) -> UInt8 { base.load(fromByteOffset: o, as: UInt8.self) }
    func string(_ o: Int, _ n: Int) -> String {
        var bytes = [UInt8]()
        for i in 0..<n {
            let c = u8(o + i)
            if c == 0 { break }
            bytes.append(c)
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

enum NIfTI {
    /// Parses `.nii` or `.nii.gz` bytes into a header and the uncompressed file bytes.
    static func read(_ fileData: Data) throws -> (NiftiHeader, Data) {
        let data = Gzip.isGzip(fileData) ? try Gzip.decompress(fileData) : fileData
        let header = try parseHeader(data)
        return (header, data)
    }

    static func parseHeader(_ data: Data) throws -> NiftiHeader {
        guard data.count >= 348 else { throw NiftiError.tooSmall }
        return try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> NiftiHeader in
            let base = raw.baseAddress!
            let size = base.loadUnaligned(as: Int32.self)
            if size == 348 || size.byteSwapped == 348 {
                return try parseV1(ByteReader(base: base, swap: size != 348))
            }
            if size == 540 || size.byteSwapped == 540 {
                guard raw.count >= 540 else { throw NiftiError.tooSmall }
                return try parseV2(ByteReader(base: base, swap: size != 540))
            }
            throw NiftiError.notNifti
        }
    }

    private static func parseV1(_ r: ByteReader) throws -> NiftiHeader {
        var h = NiftiHeader()
        h.version = 1
        let magic = r.string(344, 4)
        if magic == "ni1" { throw NiftiError.separateImageFile }
        let isNifti = magic == "n+1"
        h.dimInfo = r.u8(39)
        h.dim = (0..<8).map { r.i16(40 + 2 * $0) }
        h.intentCode = r.i16(68)
        h.datatype = r.i16(70)
        h.bitpix = r.i16(72)
        h.pixdim = (0..<8).map { r.f32(76 + 4 * $0) }
        h.voxOffset = Int(r.f32(108))
        h.sclSlope = r.f32(112)
        h.sclInter = r.f32(116)
        h.xyztUnits = Int(r.u8(123))
        h.calMax = r.f32(124)
        h.calMin = r.f32(128)
        h.descrip = r.string(148, 80)
        if isNifti {
            h.qformCode = r.i16(252)
            h.sformCode = r.i16(254)
            h.quatern = SIMD3(r.f32(256), r.f32(260), r.f32(264))
            h.qoffset = SIMD3(r.f32(268), r.f32(272), r.f32(276))
            h.srowX = (0..<4).map { r.f32(280 + 4 * $0) }
            h.srowY = (0..<4).map { r.f32(296 + 4 * $0) }
            h.srowZ = (0..<4).map { r.f32(312 + 4 * $0) }
        } else {
            // Plain ANALYZE 7.5 header: no orientation information.
            h.sclSlope = 1
            h.sclInter = 0
        }
        if h.voxOffset < 348 { h.voxOffset = 352 }
        try validate(h)
        return h
    }

    private static func parseV2(_ r: ByteReader) throws -> NiftiHeader {
        var h = NiftiHeader()
        h.version = 2
        h.datatype = r.i16(12)
        h.bitpix = r.i16(14)
        h.dim = (0..<8).map { r.i64(16 + 8 * $0) }
        h.pixdim = (0..<8).map { r.f64(104 + 8 * $0) }
        h.voxOffset = r.i64(168)
        h.sclSlope = r.f64(176)
        h.sclInter = r.f64(184)
        h.calMax = r.f64(192)
        h.calMin = r.f64(200)
        h.descrip = r.string(240, 80)
        h.qformCode = r.i32(344)
        h.sformCode = r.i32(348)
        h.quatern = SIMD3(r.f64(352), r.f64(360), r.f64(368))
        h.qoffset = SIMD3(r.f64(376), r.f64(384), r.f64(392))
        h.srowX = (0..<4).map { r.f64(400 + 8 * $0) }
        h.srowY = (0..<4).map { r.f64(432 + 8 * $0) }
        h.srowZ = (0..<4).map { r.f64(464 + 8 * $0) }
        h.xyztUnits = r.i32(500)
        h.intentCode = r.i32(504)
        h.dimInfo = r.u8(524)
        if h.voxOffset < 540 { h.voxOffset = 544 }
        try validate(h)
        return h
    }

    private static func validate(_ h: NiftiHeader) throws {
        guard h.dim[0] >= 1, h.dim[0] <= 7 else { throw NiftiError.badDimensions }
        for i in 1...min(3, h.dim[0]) where h.dim[i] < 1 { throw NiftiError.badDimensions }
        guard NiftiDatatype(rawValue: h.datatype) != nil else { throw NiftiError.unsupportedDatatype(h.datatype) }
    }

    /// Reads the first 3D volume as Float32, applying scl_slope/scl_inter.
    /// Non-finite values are replaced with 0.
    static func voxelsAsFloat(_ data: Data, header h: NiftiHeader) throws -> [Float] {
        guard let type = NiftiDatatype(rawValue: h.datatype) else { throw NiftiError.unsupportedDatatype(h.datatype) }
        let count = h.voxelCount
        let byteCount = count * type.byteSize
        guard h.voxOffset >= 0, h.voxOffset + byteCount <= data.count else { throw NiftiError.truncated }
        let swap = data.withUnsafeBytes { raw -> Bool in
            let s = raw.loadUnaligned(as: Int32.self)
            return s != 348 && s != 540
        }

        var out = [Float](repeating: 0, count: count)
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let src = raw.baseAddress! + h.voxOffset
            let aligned = Int(bitPattern: src) % type.byteSize == 0
            if aligned && !swap {
                convert(src, type: type, count: count, into: &out)
            } else {
                // Copy to an aligned scratch buffer (and fix endianness) first.
                let scratch = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 16)
                defer { scratch.deallocate() }
                scratch.copyMemory(from: src, byteCount: byteCount)
                if swap { byteSwap(scratch, elementSize: type.byteSize, count: count) }
                convert(UnsafeRawPointer(scratch), type: type, count: count, into: &out)
            }
        }

        if type.isFloatingPoint {
            out.withUnsafeMutableBufferPointer { p in
                for i in 0..<p.count where !p[i].isFinite { p[i] = 0 }
            }
        }
        let slope = h.sclSlope, inter = h.sclInter
        if slope.isFinite && slope != 0 && !(slope == 1 && (inter == 0 || !inter.isFinite)) {
            var s = Float(slope)
            var b = Float(inter.isFinite ? inter : 0)
            out.withUnsafeMutableBufferPointer { p in
                vDSP_vsmsa(p.baseAddress!, 1, &s, &b, p.baseAddress!, 1, vDSP_Length(count))
            }
        } else if inter.isFinite && inter != 0 && slope == 1 {
            var b = Float(inter)
            out.withUnsafeMutableBufferPointer { p in
                vDSP_vsadd(p.baseAddress!, 1, &b, p.baseAddress!, 1, vDSP_Length(count))
            }
        }
        return out
    }

    private static func byteSwap(_ p: UnsafeMutableRawPointer, elementSize: Int, count: Int) {
        switch elementSize {
        case 2:
            let q = p.assumingMemoryBound(to: UInt16.self)
            for i in 0..<count { q[i] = q[i].byteSwapped }
        case 4:
            let q = p.assumingMemoryBound(to: UInt32.self)
            for i in 0..<count { q[i] = q[i].byteSwapped }
        case 8:
            let q = p.assumingMemoryBound(to: UInt64.self)
            for i in 0..<count { q[i] = q[i].byteSwapped }
        default:
            break
        }
    }

    private static func convert(_ src: UnsafeRawPointer, type: NiftiDatatype, count: Int, into out: inout [Float]) {
        let n = vDSP_Length(count)
        out.withUnsafeMutableBufferPointer { dst in
            let d = dst.baseAddress!
            switch type {
            case .uint8: vDSP_vfltu8(src.assumingMemoryBound(to: UInt8.self), 1, d, 1, n)
            case .int8: vDSP_vflt8(src.assumingMemoryBound(to: Int8.self), 1, d, 1, n)
            case .int16: vDSP_vflt16(src.assumingMemoryBound(to: Int16.self), 1, d, 1, n)
            case .uint16: vDSP_vfltu16(src.assumingMemoryBound(to: UInt16.self), 1, d, 1, n)
            case .int32: vDSP_vflt32(src.assumingMemoryBound(to: Int32.self), 1, d, 1, n)
            case .uint32: vDSP_vfltu32(src.assumingMemoryBound(to: UInt32.self), 1, d, 1, n)
            case .float32: d.update(from: src.assumingMemoryBound(to: Float.self), count: count)
            case .float64: vDSP_vdpsp(src.assumingMemoryBound(to: Double.self), 1, d, 1, n)
            case .int64:
                let s = src.assumingMemoryBound(to: Int64.self)
                for i in 0..<count { d[i] = Float(s[i]) }
            case .uint64:
                let s = src.assumingMemoryBound(to: UInt64.self)
                for i in 0..<count { d[i] = Float(s[i]) }
            }
        }
    }

    // MARK: Writing

    /// Builds a NIfTI-1 file holding `payload` (already in `datatype`) on the
    /// same voxel grid and with the same orientation as `reference`.
    static func makeFile(reference ref: NiftiHeader, datatype: NiftiDatatype, payload: Data,
                         calMax: Double, description: String) -> Data {
        var header = [UInt8](repeating: 0, count: 352)
        header.withUnsafeMutableBytes { p in
            func i16(_ o: Int, _ v: Int) { p.storeBytes(of: Int16(clamping: v), toByteOffset: o, as: Int16.self) }
            func i32(_ o: Int, _ v: Int) { p.storeBytes(of: Int32(clamping: v), toByteOffset: o, as: Int32.self) }
            func f32(_ o: Int, _ v: Double) { p.storeBytes(of: Float(v), toByteOffset: o, as: Float.self) }

            i32(0, 348)
            p[38] = UInt8(ascii: "r")  // "regular"
            p[39] = ref.dimInfo
            let dims = [3, ref.nx, ref.ny, ref.nz, 1, 1, 1, 1]
            for i in 0..<8 { i16(40 + 2 * i, dims[i]) }
            i16(68, 0)  // intent_code
            i16(70, datatype.rawValue)
            i16(72, datatype.byteSize * 8)
            var pix = ref.pixdim
            if pix[0] != -1 && pix[0] != 1 { pix[0] = 1 }
            for i in 0..<8 { f32(76 + 4 * i, i <= 3 ? pix[i] : 0) }
            f32(108, 352)  // vox_offset
            f32(112, 1)    // scl_slope
            f32(116, 0)    // scl_inter
            p[123] = UInt8(clamping: ref.xyztUnits & 0x07)  // spatial units only
            f32(124, calMax)
            f32(128, 0)
            let desc = Array(description.utf8.prefix(79))
            for (i, c) in desc.enumerated() { p[148 + i] = c }
            i16(252, ref.qformCode)
            i16(254, ref.sformCode)
            f32(256, ref.quatern.x); f32(260, ref.quatern.y); f32(264, ref.quatern.z)
            f32(268, ref.qoffset.x); f32(272, ref.qoffset.y); f32(276, ref.qoffset.z)
            for i in 0..<4 {
                f32(280 + 4 * i, ref.srowX[i])
                f32(296 + 4 * i, ref.srowY[i])
                f32(312 + 4 * i, ref.srowZ[i])
            }
            p[344] = UInt8(ascii: "n"); p[345] = UInt8(ascii: "+"); p[346] = UInt8(ascii: "1"); p[347] = 0
            // Bytes 348..351: extension flag = 0.
        }
        var file = Data(header)
        file.append(payload)
        return file
    }
}
