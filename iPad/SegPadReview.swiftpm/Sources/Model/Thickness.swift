import Foundation
import simd

// Cartilage thickness map of the mask on screen, computed on the iPad.
//
// The registration of the reference knee to this knee is done beforehand on the cluster and stored per case
// (cth/<series>/geometry.bin). The rest is repeated here after every correction, as in cth_pipeline_ray8.py:
// project the reference on the bone, cast 8 mm rays to find the covered vertices, measure the distance to the outer
// cartilage surface, and spread the values on the 202 x 80 map with a fixed sparse matrix (cth/cthmap.bin).
// Between the 3 mm slices the shapes are interpolated through their signed distances.

/// Fixed step from vertex values to map pixels, the same for every knee.
final class MapMatrix: @unchecked Sendable {
    static let shared: MapMatrix? = MapMatrix(url: CaseLibrary.thicknessFolder.appendingPathComponent("cthmap.bin"))

    struct Pixel { var row: Int, col: Int, bone: Int, start: Int, count: Int }
    let rows: Int, cols: Int
    let pixels: [Pixel]
    let indices: [Int32]
    let weights: [Float]
    /// Per bone (patella, femur, tibia): vertices inside the cartilage area of the reference.
    let valid: [[UInt8]]

    init?(url: URL) {
        guard let d = try? Data(contentsOf: url), d.count > 32 else { return nil }
        let r = BinaryReader(d)
        guard r.int() == 0x43544831 else { return nil }
        rows = r.int(); cols = r.int()
        let n = r.int(), nv = [r.int(), r.int(), r.int()], total = r.int()
        guard n > 0, total > 0, d.count == 32 + 16 * n + 8 * total + nv.reduce(0, +) else { return nil }
        var px: [Pixel] = [], start = 0
        for _ in 0..<n {
            let p = Pixel(row: r.int(), col: r.int(), bone: r.int(), start: start, count: r.int())
            start += p.count
            px.append(p)
        }
        pixels = px
        indices = r.array(total)
        weights = r.array(total)
        valid = nv.map { r.array($0) }
    }
}

private final class BinaryReader {
    let d: Data
    var at = 0
    init(_ d: Data) { self.d = d }
    func int() -> Int { let v: [Int32] = array(1); return Int(v[0]) }
    func array<T>(_ n: Int) -> [T] {
        let size = n * MemoryLayout<T>.stride
        let out = [T](unsafeUninitializedCapacity: n) { b, c in
            d.copyBytes(to: UnsafeMutableRawBufferPointer(b), from: (d.startIndex + at)..<(d.startIndex + at + size))
            c = n
        }
        at += size
        return out
    }
}

struct ThicknessMap: Sendable {
    let rows: Int, cols: Int
    /// mm, NaN outside the map. Row by row.
    var values: [Float]
    /// Voxel position (i, j, k) that each pixel shows; NaN outside. Empty for maps read from a file.
    var voxels: [SIMD3<Float>] = []

    /// Mean of patella, femur and tibia (rows 0..<32, 32..<152, 152..<202).
    var means: [Float] {
        [0..<32, 32..<152, 152..<202].map { r in
            let v = values[(r.lowerBound * cols)..<(r.upperBound * cols)].filter { $0.isFinite }
            return v.isEmpty ? .nan : v.reduce(0, +) / Float(v.count)
        }
    }

    /// A 2D float array written by numpy.
    static func npy(_ url: URL) -> ThicknessMap? {
        guard let d = try? Data(contentsOf: url), d.count > 12, d[0] == 0x93 else { return nil }
        let long = d[6] >= 2
        let n = long ? Int(d[8]) | Int(d[9]) << 8 | Int(d[10]) << 16 | Int(d[11]) << 24 : Int(d[8]) | Int(d[9]) << 8
        let start = (long ? 12 : 10) + n
        guard start <= d.count, let h = String(data: d[(long ? 12 : 10)..<start], encoding: .ascii), h.contains("False"),
              let r = h.range(of: #"\(\d+, \d+\)"#, options: .regularExpression) else { return nil }
        let shape = h[r].dropFirst().dropLast().split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        let reader = BinaryReader(d)
        reader.at = start
        let count = shape[0] * shape[1]
        if h.contains("<f8"), d.count == start + 8 * count {
            let v: [Double] = reader.array(count)
            return ThicknessMap(rows: shape[0], cols: shape[1], values: v.map(Float.init))
        }
        guard h.contains("<f4"), d.count == start + 4 * count else { return nil }
        return ThicknessMap(rows: shape[0], cols: shape[1], values: reader.array(count))
    }

    var npyData: Data {
        var h = "{'descr': '<f4', 'fortran_order': False, 'shape': (\(rows), \(cols)), }"
        h += String(repeating: " ", count: 63 - (10 + h.count) % 64) + "\n"
        var d = Data([0x93, 0x4E, 0x55, 0x4D, 0x50, 0x59, 1, 0, UInt8(h.count & 255), UInt8(h.count >> 8)])
        d.append(h.data(using: .ascii)!)
        values.withUnsafeBytes { d.append(contentsOf: $0) }
        return d
    }
}

/// Signed distances (mm, positive inside) of one structure in every slice, on a crop of the slice.
private struct SliceDistances {
    let x0: Int, y0: Int, w: Int, h: Int, depth: Int
    let sp: SIMD3<Float>
    /// nil where the structure is absent.
    var slices: [[Float]?]

    /// Distance at a position in mm (voxel index x spacing).
    @inline(__always) func sample(_ p: SIMD3<Float>) -> Float {
        let z = p.z / sp.z, k = Int(floor(z)), f = z - Float(k)
        let x = p.x / sp.x - Float(x0), y = p.y / sp.y - Float(y0)
        let a = plane(k, x, y), b = plane(k + 1, x, y)
        if let a { return b.map { a + f * ($0 - a) } ?? a - f * sp.z }
        return b.map { $0 - (1 - f) * sp.z } ?? -20
    }

    @inline(__always) private func plane(_ k: Int, _ x: Float, _ y: Float) -> Float? {
        guard k >= 0, k < depth, slices[k] != nil else { return nil }
        let cx = min(max(x, 0), Float(w) - 1.001), cy = min(max(y, 0), Float(h) - 1.001)
        let i = Int(cx), j = Int(cy), u = cx - Float(i), v = cy - Float(j), n = i + w * j
        return slices[k]!.withUnsafeBufferPointer { s in
            (1 - v) * ((1 - u) * s[n] + u * s[n + 1]) + v * ((1 - u) * s[n + w] + u * s[n + w + 1])
        } - (abs(x - cx) * sp.x + abs(y - cy) * sp.y)
    }

    @inline(__always) func gradient(_ p: SIMD3<Float>) -> SIMD3<Float> {
        let e: Float = 0.3, z: Float = 0.75
        return SIMD3((sample(p + SIMD3(e, 0, 0)) - sample(p - SIMD3(e, 0, 0))) / (2 * e),
                     (sample(p + SIMD3(0, e, 0)) - sample(p - SIMD3(0, e, 0))) / (2 * e),
                     (sample(p + SIMD3(0, 0, z)) - sample(p - SIMD3(0, 0, z))) / (2 * z))
    }

    /// Exact in-plane distance transform (Felzenszwalb) of a mask; the edge lies halfway between pixel centres.
    static func signed(_ m: [Bool], w: Int, h: Int, sx: Float, sy: Float) -> [Float]? {
        guard m.contains(true) else { return nil }
        let a = squared(m, false, w, h, sx, sy), b = squared(m, true, w, h, sx, sy), half = 0.25 * (sx + sy)
        return (0..<m.count).map { m[$0] ? min(sqrt(a[$0]), 30) - half : half - min(sqrt(b[$0]), 30) }
    }

    /// Squared distance of every pixel to the nearest one with value `target`.
    private static func squared(_ m: [Bool], _ target: Bool, _ w: Int, _ h: Int, _ sx: Float, _ sy: Float) -> [Float] {
        let far: Float = 1e6
        var d = m.map { $0 == target ? Float(0) : far }
        let n = max(w, h)
        var f = [Float](repeating: 0, count: n), z = [Float](repeating: 0, count: n + 1), v = [Int](repeating: 0, count: n)
        func line(_ start: Int, _ step: Int, _ count: Int, _ s: Float) {
            for i in 0..<count { f[i] = d[start + i * step] }
            let s2 = s * s
            var k = 0
            v[0] = 0; z[0] = -.infinity; z[1] = .infinity
            for q in 1..<max(count, 1) {
                func cut() -> Float { ((f[q] - f[v[k]]) / s2 + Float(q * q - v[k] * v[k])) / Float(2 * (q - v[k])) }
                var c = cut()
                while c <= z[k] { k -= 1; c = cut() }
                k += 1
                v[k] = q; z[k] = c; z[k + 1] = .infinity
            }
            k = 0
            for q in 0..<count {
                while z[k + 1] < Float(q) { k += 1 }
                let e = Float(q - v[k])
                d[start + q * step] = e * e * s2 + f[v[k]]
            }
        }
        for x in 0..<w { line(x, w, h, sy) }
        for y in 0..<h { line(y * w, 1, w, sx) }
        return d
    }
}

/// The reference knee registered to one case, and the thickness of any mask on that case's grid.
final class ThicknessCalculator: @unchecked Sendable {
    private struct Bone {
        let label: UInt8, cartilage: UInt8
        /// Registered reference vertices in mm (voxel index x spacing), and triangles.
        let points: [SIMD3<Float>]
        let triangles: [SIMD3<Int32>]
    }

    private let matrix: MapMatrix
    private let bones: [Bone]
    private let dims: SIMD3<Int>
    private let sp: SIMD3<Float>
    /// -1 when the voxel axes are left-handed, which turns the triangles inside out.
    private let hand: Float
    private let lock = NSLock()
    private var last: [UInt8] = []
    private var crop = (x0: 0, y0: 0, w: 0, h: 0)
    private var boneDistances: [SliceDistances] = [], cartDistances: [SliceDistances] = []

    init?(url: URL, volume: ImageVolume) {
        guard let matrix = MapMatrix.shared, let d = try? Data(contentsOf: url) else { return nil }
        self.matrix = matrix
        dims = volume.dims
        sp = SIMD3<Float>(volume.spacing)
        // The slices must be along k, as in every sagittal MOST file.
        guard sp.z > sp.x, sp.z > sp.y else { return nil }
        let inv = volume.ijkToRAS.inverse
        hand = simd_determinant(volume.ijkToRAS) < 0 ? -1 : 1
        let r = BinaryReader(d)
        guard d.count > 28, r.int() == 0x43544731 else { return nil }
        let n = (0..<3).map { _ in (r.int(), r.int()) }
        guard d.count == 28 + 12 * n.reduce(0, { $0 + $1.0 + $1.1 }), zip(n, matrix.valid).allSatisfy({ $0.0 == $1.count }) else { return nil }
        var out: [Bone] = []
        for (b, labels) in [(5, 6), (1, 2), (3, 4)].enumerated() {
            let p: [Float] = r.array(3 * n[b].0), t: [Int32] = r.array(3 * n[b].1)
            let pts = (0..<n[b].0).map { i -> SIMD3<Float> in
                let v = inv * SIMD4(Double(p[3 * i]), Double(p[3 * i + 1]), Double(p[3 * i + 2]), 1)
                return SIMD3(Float(v.x), Float(v.y), Float(v.z)) * SIMD3<Float>(volume.spacing)
            }
            out.append(Bone(label: UInt8(labels.0), cartilage: UInt8(labels.1), points: pts,
                            triangles: (0..<n[b].1).map { SIMD3(t[3 * $0], t[3 * $0 + 1], t[3 * $0 + 2]) }))
        }
        bones = out
    }

    // MARK: Distances

    private static func parallel(_ n: Int, _ body: @escaping (Int) -> Void) { DispatchQueue.concurrentPerform(iterations: n, execute: body) }

    /// Mask of some labels in one slice of the crop. Bone specks under 20 mm2 are left out.
    private func mask(_ labels: [UInt8], _ k: Int, _ value: UInt8, clean: Bool) -> [Bool] {
        let c = crop, base = k * dims.x * dims.y
        var m = [Bool](repeating: false, count: c.w * c.h)
        for y in 0..<c.h { for x in 0..<c.w where labels[base + (y + c.y0) * dims.x + x + c.x0] == value { m[y * c.w + x] = true } }
        guard clean else { return m }
        var seen = [Bool](repeating: false, count: m.count), stack: [Int] = []
        for s in 0..<m.count where m[s] && !seen[s] {
            stack = [s]; seen[s] = true
            var part = [s]
            while let p = stack.popLast() {
                let x = p % c.w
                for q in [x > 0 ? p - 1 : -1, x < c.w - 1 ? p + 1 : -1, p - c.w, p + c.w] where q >= 0 && q < m.count && m[q] && !seen[q] {
                    seen[q] = true; stack.append(q); part.append(q)
                }
            }
            if Float(part.count) * sp.x * sp.y < 20 { for p in part { m[p] = false } }
        }
        return m
    }

    private func update(_ labels: [UInt8]) {
        let n = dims.x * dims.y
        var changed = Array(0..<dims.z)
        if last.count == labels.count {
            changed = changed.filter { k in
                last.withUnsafeBytes { a in labels.withUnsafeBytes { b in memcmp(a.baseAddress! + k * n, b.baseAddress! + k * n, n) != 0 } }
            }
        } else {
            var lo = SIMD2(Int.max, Int.max), hi = SIMD2(-1, -1)
            for k in 0..<dims.z { for y in 0..<dims.y { for x in 0..<dims.x where labels[k * n + y * dims.x + x] != 0 {
                lo = pointwiseMin(lo, SIMD2(x, y)); hi = pointwiseMax(hi, SIMD2(x, y))
            } } }
            guard hi.x >= 0 else { return }
            let x0 = max(lo.x - 30, 0), y0 = max(lo.y - 30, 0)
            crop = (x0, y0, min(hi.x + 31, dims.x) - x0, min(hi.y + 31, dims.y) - y0)
            let empty = SliceDistances(x0: x0, y0: y0, w: crop.w, h: crop.h, depth: dims.z, sp: sp, slices: Array(repeating: nil, count: dims.z))
            boneDistances = [empty, empty, empty]; cartDistances = boneDistances
        }
        last = labels
        let jobs = changed.flatMap { k in (0..<6).map { (k, $0) } }
        var out = [[Float]?](repeating: nil, count: jobs.count)
        out.withUnsafeMutableBufferPointer { o in
            nonisolated(unsafe) let o = o
            Self.parallel(jobs.count) { j in
                let (k, s) = jobs[j], b = self.bones[s / 2]
                o[j] = SliceDistances.signed(self.mask(labels, k, s % 2 == 0 ? b.label : b.cartilage, clean: s % 2 == 0),
                                             w: self.crop.w, h: self.crop.h, sx: self.sp.x, sy: self.sp.y)
            }
        }
        for (j, (k, s)) in jobs.enumerated() {
            if s % 2 == 0 { boneDistances[s / 2].slices[k] = out[j] } else { cartDistances[s / 2].slices[k] = out[j] }
        }
    }

    /// Points of the cartilage surface more than 0.5 mm away from the bone, about 0.3 mm (in plane) x 0.6 mm apart.
    private func outerSurface(_ bone: SliceDistances, _ cart: SliceDistances) -> [SIMD3<Float>] {
        let w = crop.w, h = crop.h, sub = 5, s = sp
        var parts = [[SIMD3<Float>]](repeating: [], count: dims.z + 1)
        parts.withUnsafeMutableBufferPointer { o in
            nonisolated(unsafe) let o = o
            Self.parallel(dims.z + 1) { n in
                let k = n - 1
                let a = k >= 0 ? cart.slices[k] : nil, b = k + 1 < self.dims.z ? cart.slices[k + 1] : nil
                guard a != nil || b != nil else { return }
                func level(_ t: Float) -> [Float] {
                    if let a, let b { return (0..<(w * h)).map { a[$0] + t * (b[$0] - a[$0]) } }
                    if let a { return a.map { $0 - t * s.z } }
                    return b!.map { $0 - (1 - t) * s.z }
                }
                var pts: [SIMD3<Float>] = []
                func add(_ x: Float, _ y: Float, _ z: Float) {
                    let p = SIMD3(x + Float(self.crop.x0), y + Float(self.crop.y0), z) * s
                    if bone.sample(p) < -0.5 { pts.append(p) }
                }
                var cur = level(0)
                for q in 0..<sub {
                    let t = Float(q) / Float(sub), z = Float(k) + t, next = level(t + 1 / Float(sub))
                    for y in 0..<(h - 1) { for x in 0..<(w - 1) {
                        let i = y * w + x, v = cur[i]
                        if abs(v) > 1.5 { continue }
                        let r = cur[i + 1], d = cur[i + w], u = next[i]
                        if (v > 0) != (r > 0) { add(Float(x) + v / (v - r), Float(y), z) }
                        if (v > 0) != (d > 0) { add(Float(x), Float(y) + v / (v - d), z) }
                        if (v > 0) != (u > 0) { add(Float(x), Float(y), z + v / (v - u) / Float(sub)) }
                    } }
                    cur = next
                }
                o[n] = pts
            }
        }
        return parts.flatMap { $0 }
    }

    /// Nearest-point search on a 1.5 mm grid.
    private struct PointGrid {
        let cell: Float = 1.5
        var lo = SIMD3<Float>(0, 0, 0), n = SIMD3<Int>(1, 1, 1)
        var start: [Int32] = [0, 0], points: [SIMD3<Float>] = []

        init(_ p: [SIMD3<Float>]) {
            guard let f = p.first else { return }
            var a = f, b = f
            for q in p { a = simd_min(a, q); b = simd_max(b, q) }
            lo = a
            n = SIMD3(Int((b.x - a.x) / cell) + 1, Int((b.y - a.y) / cell) + 1, Int((b.z - a.z) / cell) + 1)
            var count = [Int32](repeating: 0, count: n.x * n.y * n.z + 1)
            let id = p.map { q -> Int in
                let c = (q - a) / cell
                return Int(c.x) + n.x * (Int(c.y) + n.y * Int(c.z))
            }
            for i in id { count[i + 1] += 1 }
            for i in 1..<count.count { count[i] += count[i - 1] }
            start = count
            points = p
            for (q, i) in zip(p, id) { points[Int(count[i])] = q; count[i] += 1 }
        }

        func distance(_ p: SIMD3<Float>, limit: Float) -> Float {
            guard !points.isEmpty else { return .infinity }
            let c = (p - lo) / cell, x = Int(floor(c.x)), y = Int(floor(c.y)), z = Int(floor(c.z))
            var best = limit * limit
            for r in 0...(Int(limit / cell) + 1) {
                if r > 0, Float(r - 1) * cell * Float(r - 1) * cell > best { break }
                for k in max(z - r, 0)...max(min(z + r, n.z - 1), max(z - r, 0)) where k < n.z && abs(k - z) <= r {
                    for j in max(y - r, 0)...max(min(y + r, n.y - 1), max(y - r, 0)) where j < n.y && abs(j - y) <= r {
                        let shell = abs(k - z) == r || abs(j - y) == r
                        for i in stride(from: x - r, through: x + r, by: shell || r == 0 ? 1 : 2 * r) where i >= 0 && i < n.x {
                            let m = i + n.x * (j + n.y * k)
                            for q in Int(start[m])..<Int(start[m + 1]) { best = min(best, simd_length_squared(points[q] - p)) }
                        }
                    }
                }
            }
            return sqrt(best)
        }
    }

    // MARK: Map

    /// Thickness map of a label map (internal labels 1-6 = femur, femoral cartilage, tibia, tibial cartilage, patella, patellar cartilage).
    func map(_ labels: [UInt8]) -> ThicknessMap {
        lock.lock(); defer { lock.unlock() }
        update(labels)
        var value: [[Float]] = [], position: [[SIMD3<Float>]] = []
        for (b, bone) in bones.enumerated() {
            let (v, p) = boneDistances.isEmpty ? ([Float](repeating: 0, count: bone.points.count), bone.points)
                : thickness(bone, boneDistances[b], cartDistances[b], valid: matrix.valid[b])
            value.append(v); position.append(p)
        }
        var out = ThicknessMap(rows: matrix.rows, cols: matrix.cols, values: Array(repeating: .nan, count: matrix.rows * matrix.cols),
                               voxels: Array(repeating: SIMD3(repeating: .nan), count: matrix.rows * matrix.cols))
        for px in matrix.pixels {
            var s: Float = 0, q = SIMD3<Float>(0, 0, 0)
            for n in px.start..<(px.start + px.count) {
                let i = Int(matrix.indices[n]), w = matrix.weights[n]
                s += w * value[px.bone][i]
                q += w * position[px.bone][i]
            }
            out.values[px.row * matrix.cols + px.col] = max(s, 0)
            out.voxels[px.row * matrix.cols + px.col] = q / sp
        }
        return out
    }

    private func thickness(_ b: Bone, _ bone: SliceDistances, _ cart: SliceDistances, valid: [UInt8]) -> ([Float], [SIMD3<Float>]) {
        let nV = b.points.count, nT = b.triangles.count, chunk = 2048
        // Reference vertices on the bone surface of this mask.
        var proj = b.points
        proj.withUnsafeMutableBufferPointer { o in
            nonisolated(unsafe) let o = o
            Self.parallel((nV + chunk - 1) / chunk) { c in
                for i in (c * chunk)..<min((c + 1) * chunk, nV) {
                    var q = b.points[i]
                    for _ in 0..<5 {
                        let f = bone.sample(q)
                        if abs(f) < 0.02 || f < -12 { break }
                        let g = bone.gradient(q)
                        var d = f * g / max(simd_length_squared(g), 0.25)
                        let l = simd_length(d)
                        if l > 2 { d *= 2 / l }
                        q -= d
                    }
                    o[i] = simd_distance(q, b.points[i]) < 6 ? q : b.points[i]
                }
            }
        }
        // Rays from the triangle centres: which vertices are covered by cartilage.
        var hit = [Bool](repeating: false, count: nT)
        hit.withUnsafeMutableBufferPointer { o in
            nonisolated(unsafe) let o = o
            let proj = proj
            Self.parallel((nT + chunk - 1) / chunk) { c in
                for i in (c * chunk)..<min((c + 1) * chunk, nT) {
                    let t = b.triangles[i], p0 = proj[Int(t.x)], p1 = proj[Int(t.y)], p2 = proj[Int(t.z)]
                    if valid[Int(t.x)] == 0, valid[Int(t.y)] == 0, valid[Int(t.z)] == 0 { continue }
                    let n = simd_cross(p1 - p0, p2 - p0), l = simd_length(n)
                    if l < 1e-9 { continue }
                    let dir = n * (self.hand / l), mid = (p0 + p1 + p2) / 3
                    var before = cart.sample(mid), s: Float = 0
                    while s < 8 {
                        let step = max(0.25, min(abs(before) * 0.5, 1))
                        s += step
                        let p = mid + dir * min(s, 8), now = cart.sample(p)
                        if (now > 0) != (before > 0), bone.sample(p) < -0.5 { o[i] = true; break }
                        before = now
                    }
                }
            }
        }
        var covered = [Bool](repeating: false, count: nV)
        for i in 0..<nT where hit[i] { let t = b.triangles[i]; covered[Int(t.x)] = true; covered[Int(t.y)] = true; covered[Int(t.z)] = true }
        let grid = PointGrid(outerSurface(bone, cart))
        var out = [Float](repeating: 0, count: nV)
        out.withUnsafeMutableBufferPointer { o in
            nonisolated(unsafe) let o = o
            let proj = proj, covered = covered
            Self.parallel((nV + chunk - 1) / chunk) { c in
                for i in (c * chunk)..<min((c + 1) * chunk, nV) where covered[i] && valid[i] != 0 { o[i] = grid.distance(proj[i], limit: 9) }
            }
        }
        return (out, proj)
    }
}
