import Foundation
import simd

struct Segment: Identifiable, Equatable {
    let id = UUID()
    var name: String
    var color: SIMD3<Float>
    var visible = true
    /// Internal voxel value in the label map (1...255).
    let label: UInt8
    /// Value written to the NIfTI file (kept from the loaded file when possible).
    var fileValue: Int
}

enum SegmentPalette {
    /// A distinct, colour-blind-friendly-ish palette.
    static let colors: [SIMD3<Float>] = [
        SIMD3(0.95, 0.45, 0.35), SIMD3(0.35, 0.70, 0.95), SIMD3(0.55, 0.85, 0.40),
        SIMD3(0.98, 0.80, 0.25), SIMD3(0.75, 0.50, 0.95), SIMD3(0.30, 0.85, 0.80),
        SIMD3(0.98, 0.55, 0.75), SIMD3(0.85, 0.65, 0.40), SIMD3(0.55, 0.60, 0.98),
        SIMD3(0.70, 0.95, 0.65), SIMD3(0.95, 0.30, 0.55), SIMD3(0.40, 0.55, 0.45)
    ]

    static func color(_ n: Int) -> SIMD3<Float> { colors[(max(n, 1) - 1) % colors.count] }
}

/// Voxel-wise segmentation on the volume's grid. Same memory order as the volume.
final class LabelMap: @unchecked Sendable {
    let dims: SIMD3<Int>
    var data: [UInt8]
    /// Inclusive voxel box that changed since the GPU copy was last updated.
    private(set) var dirtyLo: SIMD3<Int>?
    private(set) var dirtyHi = SIMD3<Int>(0, 0, 0)

    init(dims: SIMD3<Int>, data: [UInt8]? = nil) {
        self.dims = dims
        self.data = data ?? [UInt8](repeating: 0, count: dims.x * dims.y * dims.z)
        markAllDirty()
    }

    func markDirty(lo: SIMD3<Int>, hi: SIMD3<Int>) {
        if let l = dirtyLo {
            dirtyLo = pointwiseMin(l, lo)
            dirtyHi = pointwiseMax(dirtyHi, hi)
        } else {
            dirtyLo = lo
            dirtyHi = hi
        }
    }

    /// Copies one slice along `axis` (0 = i, 1 = j, 2 = k) from a map of the same size.
    func copySlice(_ s: Int, axis: Int, from other: LabelMap) {
        guard other.dims == dims, s >= 0, s < dims[axis] else { return }
        var lo = SIMD3<Int>.zero, hi = dims &- 1
        lo[axis] = s; hi[axis] = s
        data.withUnsafeMutableBufferPointer { d in
            other.data.withUnsafeBufferPointer { o in
                for k in lo.z...hi.z {
                    for j in lo.y...hi.y {
                        let row = dims.x * (j + dims.y * k)
                        for i in lo.x...hi.x { d[row + i] = o[row + i] }
                    }
                }
            }
        }
        markDirty(lo: lo, hi: hi)
    }

    func markAllDirty() { markDirty(lo: .zero, hi: dims &- 1) }

    func takeDirtyRegion() -> (SIMD3<Int>, SIMD3<Int>)? {
        guard let lo = dirtyLo else { return nil }
        dirtyLo = nil
        return (lo, dirtyHi)
    }
}

/// One undoable edit: the voxels it changed with their old and new values.
struct EditRecord {
    var indices: [Int32] = []
    var oldValues: [UInt8] = []
    var newValues: [UInt8] = []
    var lo = SIMD3<Int>(repeating: Int.max)
    var hi = SIMD3<Int>(repeating: Int.min)

    var isEmpty: Bool { indices.isEmpty }
    var byteCost: Int { indices.count * 6 }

    @inline(__always) mutating func record(_ index: Int, old: UInt8, new: UInt8) {
        indices.append(Int32(truncatingIfNeeded: index))
        oldValues.append(old)
        newValues.append(new)
    }

    @inline(__always) mutating func include(_ p: SIMD3<Int>) {
        lo = pointwiseMin(lo, p)
        hi = pointwiseMax(hi, p)
    }

    mutating func include(lo l: SIMD3<Int>, hi h: SIMD3<Int>) {
        lo = pointwiseMin(lo, l)
        hi = pointwiseMax(hi, h)
    }

    func apply(to map: LabelMap, undo: Bool) {
        let values = undo ? oldValues : newValues
        map.data.withUnsafeMutableBufferPointer { d in
            indices.withUnsafeBufferPointer { idx in
                values.withUnsafeBufferPointer { v in
                    for n in 0..<idx.count { d[Int(idx[n])] = v[n] }
                }
            }
        }
        if !isEmpty { map.markDirty(lo: lo, hi: hi) }
    }
}
