import Foundation
import Accelerate
import simd

/// A scalar 3D image loaded from NIfTI, kept as Float32 in i-fastest order
/// (index = i + nx * (j + ny * k)), exactly like the file.
final class ImageVolume: @unchecked Sendable {
    let name: String
    let header: NiftiHeader
    let dims: SIMD3<Int>
    let spacing: SIMD3<Double>
    let ijkToRAS: simd_double4x4
    let axes: VolumeAxes
    let voxels: [Float]
    let minValue: Float
    let maxValue: Float
    /// Robust (0.5 – 99.5 percentile) window, used as the default contrast.
    let autoWindow: Float
    let autoLevel: Float
    let isProbablyCT: Bool

    var count: Int { dims.x * dims.y * dims.z }

    init(name: String, header: NiftiHeader, voxels: [Float]) {
        self.name = name
        self.header = header
        self.dims = SIMD3(header.nx, header.ny, header.nz)
        self.spacing = header.spacing
        self.ijkToRAS = header.ijkToRAS
        self.axes = VolumeAxes(ijkToRAS: header.ijkToRAS)
        self.voxels = voxels

        var mn: Float = 0, mx: Float = 0
        voxels.withUnsafeBufferPointer { p in
            vDSP_minv(p.baseAddress!, 1, &mn, vDSP_Length(p.count))
            vDSP_maxv(p.baseAddress!, 1, &mx, vDSP_Length(p.count))
        }
        minValue = mn
        maxValue = mx

        let (lo, hi) = ImageVolume.percentiles(voxels, min: mn, max: mx, low: 0.005, high: 0.995)
        autoWindow = max(hi - lo, 1e-3)
        autoLevel = (hi + lo) / 2
        isProbablyCT = mn <= -900 && mx >= 300 && mx <= 40000
    }

    @inline(__always) func index(_ i: Int, _ j: Int, _ k: Int) -> Int {
        i + dims.x * (j + dims.y * k)
    }

    /// Approximate percentiles from a histogram of (at most ~2M) sampled voxels.
    static func percentiles(_ v: [Float], min mn: Float, max mx: Float, low: Double, high: Double) -> (Float, Float) {
        guard mx > mn else { return (mn, mn + 1) }
        let bins = 4096
        var hist = [Int](repeating: 0, count: bins)
        let step = max(1, v.count / 2_000_000)
        let scale = Float(bins - 1) / (mx - mn)
        var sampled = 0
        v.withUnsafeBufferPointer { p in
            hist.withUnsafeMutableBufferPointer { h in
                var i = 0
                while i < p.count {
                    h[Int((p[i] - mn) * scale)] += 1
                    sampled += 1
                    i += step
                }
            }
        }
        func value(at fraction: Double) -> Float {
            let target = Int(Double(sampled) * fraction)
            var acc = 0
            for b in 0..<bins {
                acc += hist[b]
                if acc > target { return mn + Float(b) / scale }
            }
            return mx
        }
        var lo = value(at: low)
        var hi = value(at: high)
        if hi <= lo { lo = mn; hi = mx }
        return (lo, hi)
    }
}

/// Which voxel axis (and direction) is closest to each patient axis R, A, S.
/// Like most clinical viewers we show the closest anatomical plane of the
/// voxel grid, so slices stay pixel-exact for editing.
struct VolumeAxes {
    /// voxelAxis[w] = voxel axis (0 = i, 1 = j, 2 = k) best aligned with world axis w (0 = R, 1 = A, 2 = S).
    var voxelAxis = [0, 1, 2]
    /// sign[w] = +1 if increasing that voxel index moves toward +w (Right, Anterior, Superior).
    var sign = [1, 1, 1]

    init(ijkToRAS m: simd_double4x4) {
        let cols = [m.columns.0, m.columns.1, m.columns.2].map { SIMD3<Double>($0.x, $0.y, $0.z) }
        var usedV = Set<Int>(), usedW = Set<Int>()
        for _ in 0..<3 {
            var best = (v: -1, w: -1, value: -1.0)
            for v in 0..<3 where !usedV.contains(v) {
                let n = simd_length(cols[v])
                for w in 0..<3 where !usedW.contains(w) {
                    let a = n > 0 ? abs(cols[v][w]) / n : 0
                    if a > best.value { best = (v, w, a) }
                }
            }
            usedV.insert(best.v)
            usedW.insert(best.w)
            voxelAxis[best.w] = best.v
            sign[best.w] = cols[best.v][best.w] >= 0 ? 1 : -1
        }
    }
}
