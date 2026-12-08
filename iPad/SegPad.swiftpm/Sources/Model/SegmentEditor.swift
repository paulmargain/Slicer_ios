import Foundation
import CoreGraphics

/// Rules shared by every effect (like Slicer's "Masking" section).
struct EditRules {
    var label: UInt8
    var erase: Bool
    /// When painting, may voxels already owned by another segment be taken over?
    var overwriteOthers: Bool
    /// Only voxels whose intensity is inside this range are editable.
    var intensityRange: ClosedRange<Float>?
}

/// Voxel-level editing operations. All of them record what they change so they can be undone.
/// The hot loops use unsafe buffers so they stay fast even in Debug builds.
enum SegmentEditor {

    @inline(__always)
    static func edit(_ idx: Int, _ labels: UnsafeMutablePointer<UInt8>, _ intensities: UnsafePointer<Float>,
                     _ rules: EditRules, _ rec: inout EditRecord) -> Bool {
        let cur = labels[idx]
        let new: UInt8
        if rules.erase {
            guard cur == rules.label else { return false }
            new = 0
        } else {
            guard cur != rules.label else { return false }
            if cur != 0 && !rules.overwriteOthers { return false }
            if let r = rules.intensityRange, !r.contains(intensities[idx]) { return false }
            new = rules.label
        }
        labels[idx] = new
        rec.record(idx, old: cur, new: new)
        return true
    }

    /// Stamps a disc (or a sphere when `sphere` is on) centred at plane point `c`.
    static func stamp(center c: CGPoint, radiusMM: Double, slice: Int, sphere: Bool,
                      mapping m: SliceMapping, volume: ImageVolume, labels map: LabelMap,
                      rules: EditRules, record rec: inout EditRecord) {
        let r = max(radiusMM, 0.01)
        let rn = sphere ? Int(floor(r / m.spacingN)) : 0
        var changedAny = false
        var minB = Int.max, maxB = Int.min, minA = Int.max, maxA = Int.min, minS = Int.max, maxS = Int.min
        volume.voxels.withUnsafeBufferPointer { vox in
            map.data.withUnsafeMutableBufferPointer { lab in
                let L = lab.baseAddress!, V = vox.baseAddress!
                for dn in -rn...rn {
                    let s = slice + dn
                    guard s >= 0 && s < m.depth else { continue }
                    let off = Double(dn) * m.spacingN
                    let rr2 = r * r - off * off
                    guard rr2 >= 0 else { continue }
                    let rr = rr2.squareRoot()
                    let ra = max(rr / m.spacingH, 1e-6), rb = max(rr / m.spacingV, 1e-6)
                    let a0 = max(0, Int(floor(c.x - ra))), a1 = min(m.width - 1, Int(floor(c.x + ra)))
                    let b0 = max(0, Int(floor(c.y - rb))), b1 = min(m.height - 1, Int(floor(c.y + rb)))
                    let ca = Int(floor(c.x)), cb = Int(floor(c.y))
                    guard a0 <= a1, b0 <= b1 else { continue }
                    for b in b0...b1 {
                        let db = (Double(b) + 0.5 - c.y) / rb
                        let db2 = db * db
                        for a in a0...a1 {
                            let da = (Double(a) + 0.5 - c.x) / ra
                            guard da * da + db2 <= 1 || (a == ca && b == cb && dn == 0) else { continue }
                            let idx = m.voxelIndex(a: a, b: b, slice: s)
                            if edit(idx, L, V, rules, &rec) {
                                changedAny = true
                                minA = min(minA, a); maxA = max(maxA, a)
                                minB = min(minB, b); maxB = max(maxB, b)
                                minS = min(minS, s); maxS = max(maxS, s)
                            }
                        }
                    }
                }
            }
        }
        if changedAny {
            let p0 = m.voxel(a: minA, b: minB, slice: minS), p1 = m.voxel(a: maxA, b: maxB, slice: maxS)
            let lo = pointwiseMin(p0, p1), hi = pointwiseMax(p0, p1)
            rec.include(lo: lo, hi: hi)
            map.markDirty(lo: lo, hi: hi)
        }
    }

    /// Stamps along the segment p0 → p1 so fast strokes leave no gaps.
    static func stroke(from p0: CGPoint, r0: Double, to p1: CGPoint, r1: Double, slice: Int, sphere: Bool,
                       mapping m: SliceMapping, volume: ImageVolume, labels: LabelMap,
                       rules: EditRules, record rec: inout EditRecord) {
        let dx = Double(p1.x - p0.x) * m.spacingH, dy = Double(p1.y - p0.y) * m.spacingV
        let dist = (dx * dx + dy * dy).squareRoot()
        let step = max(min(r0, r1) * 0.35, min(m.spacingH, m.spacingV) * 0.5)
        let n = max(1, Int(ceil(dist / step)))
        for i in 1...n {
            let t = Double(i) / Double(n)
            let p = CGPoint(x: p0.x + (p1.x - p0.x) * t, y: p0.y + (p1.y - p0.y) * t)
            stamp(center: p, radiusMM: r0 + (r1 - r0) * t, slice: slice, sphere: sphere,
                  mapping: m, volume: volume, labels: labels, rules: rules, record: &rec)
        }
    }

    /// Fills a closed polygon (plane coordinates) on one slice — the "Draw" effect.
    static func fillPolygon(_ pts: [CGPoint], slice: Int, mapping m: SliceMapping, volume: ImageVolume,
                            labels map: LabelMap, rules: EditRules, record rec: inout EditRecord) {
        guard pts.count >= 3 else { return }
        let ys = pts.map { $0.y }
        let b0 = max(0, Int(floor(ys.min()!))), b1 = min(m.height - 1, Int(ceil(ys.max()!)))
        guard b0 <= b1 else { return }
        var changed = false
        var minA = Int.max, maxA = Int.min, minB = Int.max, maxB = Int.min
        volume.voxels.withUnsafeBufferPointer { vox in
            map.data.withUnsafeMutableBufferPointer { lab in
                let L = lab.baseAddress!, V = vox.baseAddress!
                var xs = [Double]()
                for b in b0...b1 {
                    let y = Double(b) + 0.5
                    xs.removeAll(keepingCapacity: true)
                    var j = pts.count - 1
                    for i in 0..<pts.count {
                        let yi = Double(pts[i].y), yj = Double(pts[j].y)
                        if (yi > y) != (yj > y) {
                            let xi = Double(pts[i].x), xj = Double(pts[j].x)
                            xs.append(xi + (y - yi) / (yj - yi) * (xj - xi))
                        }
                        j = i
                    }
                    xs.sort()
                    var k = 0
                    while k + 1 < xs.count {
                        let aStart = max(0, Int(ceil(xs[k] - 0.5)))
                        let aEnd = min(m.width - 1, Int(floor(xs[k + 1] - 0.5)))
                        if aStart <= aEnd {
                            for a in aStart...aEnd {
                                if edit(m.voxelIndex(a: a, b: b, slice: slice), L, V, rules, &rec) {
                                    changed = true
                                    minA = min(minA, a); maxA = max(maxA, a); minB = min(minB, b); maxB = max(maxB, b)
                                }
                            }
                        }
                        k += 2
                    }
                }
            }
        }
        if changed {
            let p0 = m.voxel(a: minA, b: minB, slice: slice), p1 = m.voxel(a: maxA, b: maxB, slice: slice)
            let lo = pointwiseMin(p0, p1), hi = pointwiseMax(p0, p1)
            rec.include(lo: lo, hi: hi)
            map.markDirty(lo: lo, hi: hi)
        }
    }

    /// Flood fill from a seed voxel over connected voxels within `range`
    /// (6-connected; limited to the current slice unless `in3D`).
    static func floodFill(seed: SIMD3<Int>, range: ClosedRange<Float>, in3D: Bool, sliceAxis: Int,
                          volume: ImageVolume, labels map: LabelMap, rules: EditRules,
                          record rec: inout EditRecord, maxVoxels: Int = 30_000_000) {
        let d = volume.dims
        var lo = SIMD3<Int>(0, 0, 0), hi = d &- 1
        if !in3D { lo[sliceAxis] = seed[sliceAxis]; hi[sliceAxis] = seed[sliceAxis] }
        guard volume.voxels.indices.contains(volume.index(seed.x, seed.y, seed.z)) else { return }
        var rules = rules
        rules.intensityRange = nil  // the fill range is the mask
        var visited = [Bool](repeating: false, count: volume.count)
        var stack = [Int]()
        stack.reserveCapacity(1 << 16)
        let sx = 1, sy = d.x, sz = d.x * d.y
        var minB = seed, maxB = seed
        var filled = 0
        volume.voxels.withUnsafeBufferPointer { vox in
            map.data.withUnsafeMutableBufferPointer { lab in
                visited.withUnsafeMutableBufferPointer { vis in
                    let L = lab.baseAddress!, V = vox.baseAddress!
                    let s0 = volume.index(seed.x, seed.y, seed.z)
                    stack.append(s0)
                    vis[s0] = true
                    while let idx = stack.popLast() {
                        let v = V[idx]
                        guard range.contains(v) else { continue }
                        let cur = L[idx]
                        // Painting stops at other segments unless overwrite is on.
                        if !rules.erase && cur != 0 && cur != rules.label && !rules.overwriteOthers { continue }
                        if rules.erase && cur != rules.label { continue }
                        _ = edit(idx, L, V, rules, &rec)
                        filled += 1
                        if filled > maxVoxels { break }
                        let k = idx / sz, rem = idx - k * sz, j = rem / sy, i = rem - j * sy
                        if i < minB.x { minB.x = i }; if i > maxB.x { maxB.x = i }
                        if j < minB.y { minB.y = j }; if j > maxB.y { maxB.y = j }
                        if k < minB.z { minB.z = k }; if k > maxB.z { maxB.z = k }
                        @inline(__always) func push(_ n: Int) {
                            if !vis[n] { vis[n] = true; stack.append(n) }
                        }
                        if i > lo.x { push(idx - sx) }
                        if i < hi.x { push(idx + sx) }
                        if j > lo.y { push(idx - sy) }
                        if j < hi.y { push(idx + sy) }
                        if k > lo.z { push(idx - sz) }
                        if k < hi.z { push(idx + sz) }
                    }
                }
            }
        }
        rec.include(lo: minB, hi: maxB)
        map.markDirty(lo: minB, hi: maxB)
    }

    /// Threshold effect: the segment becomes exactly the voxels inside `range`
    /// (respecting the overwrite rule for voxels owned by other segments).
    static func threshold(range: ClosedRange<Float>, volume: ImageVolume, labels map: LabelMap,
                          rules: EditRules, record rec: inout EditRecord) {
        let label = rules.label
        volume.voxels.withUnsafeBufferPointer { vox in
            map.data.withUnsafeMutableBufferPointer { lab in
                let L = lab.baseAddress!, V = vox.baseAddress!
                let lo = range.lowerBound, hi = range.upperBound
                for idx in 0..<vox.count {
                    let v = V[idx]
                    let cur = L[idx]
                    let inside = v >= lo && v <= hi
                    if inside {
                        if cur == label || (cur != 0 && !rules.overwriteOthers) { continue }
                        L[idx] = label
                        rec.record(idx, old: cur, new: label)
                    } else if cur == label {
                        L[idx] = 0
                        rec.record(idx, old: cur, new: 0)
                    }
                }
            }
        }
        if !rec.isEmpty {
            rec.include(lo: .zero, hi: volume.dims &- 1)
            map.markAllDirty()
        }
    }

    /// Removes every voxel of `label`.
    static func clear(label: UInt8, labels map: LabelMap, record rec: inout EditRecord) {
        map.data.withUnsafeMutableBufferPointer { lab in
            for idx in 0..<lab.count where lab[idx] == label {
                lab[idx] = 0
                rec.record(idx, old: label, new: 0)
            }
        }
        if !rec.isEmpty {
            rec.include(lo: .zero, hi: map.dims &- 1)
            map.markAllDirty()
        }
    }

    /// Keeps only the largest 6-connected island of `label` (cleans up threshold results).
    /// Uses one byte of scratch per voxel so it also fits on 3 GB iPads.
    static func keepLargestIsland(label: UInt8, labels map: LabelMap, record rec: inout EditRecord) {
        let d = map.dims
        let count = d.x * d.y * d.z
        let sy = d.x, sz = d.x * d.y
        // 0 = not visited, 1 = visited, 2 = part of the largest island.
        var mark = [UInt8](repeating: 0, count: count)
        map.data.withUnsafeMutableBufferPointer { lab in
            mark.withUnsafeMutableBufferPointer { mk in
                var stack = [Int32]()
                /// Floods the island containing `start`, setting `value`; returns its size.
                func flood(_ start: Int, _ value: UInt8) -> Int {
                    var size = 0
                    mk[start] = value
                    stack.append(Int32(start))
                    while let top = stack.popLast() {
                        let idx = Int(top)
                        size += 1
                        let k = idx / sz, rem = idx - k * sz, j = rem / sy, i = rem - j * sy
                        @inline(__always) func visit(_ n: Int) {
                            if lab[n] == label && mk[n] != value { mk[n] = value; stack.append(Int32(n)) }
                        }
                        if i > 0 { visit(idx - 1) }
                        if i < d.x - 1 { visit(idx + 1) }
                        if j > 0 { visit(idx - sy) }
                        if j < d.y - 1 { visit(idx + sy) }
                        if k > 0 { visit(idx - sz) }
                        if k < d.z - 1 { visit(idx + sz) }
                    }
                    return size
                }
                var bestSeed = -1, bestSize = 0
                for start in 0..<count where lab[start] == label && mk[start] == 0 {
                    let size = flood(start, 1)
                    if size > bestSize { bestSize = size; bestSeed = start }
                }
                guard bestSeed >= 0 else { return }
                _ = flood(bestSeed, 2)
                for idx in 0..<count where lab[idx] == label && mk[idx] != 2 {
                    lab[idx] = 0
                    rec.record(idx, old: label, new: 0)
                }
            }
        }
        if !rec.isEmpty {
            rec.include(lo: .zero, hi: d &- 1)
            map.markAllDirty()
        }
    }
}
