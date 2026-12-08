import Foundation
import CoreGraphics
import SwiftUI

enum SliceOrientation: Int, CaseIterable, Identifiable, Hashable {
    case axial, sagittal, coronal

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .axial: return "Axial"
        case .sagittal: return "Sagittal"
        case .coronal: return "Coronal"
        }
    }

    var tint: Color {
        switch self {
        case .axial: return Color(red: 0.93, green: 0.42, blue: 0.38)
        case .sagittal: return Color(red: 0.95, green: 0.80, blue: 0.35)
        case .coronal: return Color(red: 0.45, green: 0.80, blue: 0.48)
        }
    }

    /// World axis (0 = R, 1 = A, 2 = S) and direction shown toward screen right.
    /// Radiological convention: patient right on screen left; anterior on the left in sagittal.
    var screenRight: (axis: Int, dir: Int) {
        switch self {
        case .axial, .coronal: return (0, -1)
        case .sagittal: return (1, -1)
        }
    }

    /// World axis and direction shown toward screen bottom.
    var screenDown: (axis: Int, dir: Int) {
        switch self {
        case .axial: return (1, -1)
        case .sagittal, .coronal: return (2, -1)
        }
    }

    var normalAxis: Int {
        switch self {
        case .axial: return 2
        case .sagittal: return 0
        case .coronal: return 1
        }
    }

    /// Letters at the left, right, top and bottom edges.
    var edgeLabels: (left: String, right: String, top: String, bottom: String) {
        switch self {
        case .axial: return ("R", "L", "A", "P")
        case .coronal: return ("R", "L", "S", "I")
        case .sagittal: return ("A", "P", "S", "I")
        }
    }
}

/// Maps a screen-aligned slice plane to voxel indices.
/// Plane coordinates (a, b) run left→right and top→bottom in voxel units:
/// a ∈ [0, width), b ∈ [0, height).
struct SliceMapping {
    let orientation: SliceOrientation
    let hAxis: Int, vAxis: Int, nAxis: Int
    let hFlip: Bool, vFlip: Bool
    /// +1 if increasing the voxel index along nAxis moves toward the + world direction of the normal.
    let nSign: Int
    let width: Int, height: Int, depth: Int
    let spacingH: Double, spacingV: Double, spacingN: Double
    let strideH: Int, strideV: Int, strideN: Int

    init(orientation o: SliceOrientation, volume: ImageVolume) {
        orientation = o
        let axes = volume.axes
        let r = o.screenRight, d = o.screenDown
        hAxis = axes.voxelAxis[r.axis]
        hFlip = axes.sign[r.axis] != r.dir
        vAxis = axes.voxelAxis[d.axis]
        vFlip = axes.sign[d.axis] != d.dir
        nAxis = axes.voxelAxis[o.normalAxis]
        nSign = axes.sign[o.normalAxis]
        let dims = volume.dims
        width = dims[hAxis]; height = dims[vAxis]; depth = dims[nAxis]
        spacingH = volume.spacing[hAxis]; spacingV = volume.spacing[vAxis]; spacingN = volume.spacing[nAxis]
        let strides = SIMD3(1, dims.x, dims.x * dims.y)
        strideH = strides[hAxis]; strideV = strides[vAxis]; strideN = strides[nAxis]
    }

    /// Physical size of the slice in mm.
    var physicalSize: CGSize { CGSize(width: Double(width) * spacingH, height: Double(height) * spacingV) }

    @inline(__always) func voxelIndex(a: Int, b: Int, slice: Int) -> Int {
        let h = hFlip ? width - 1 - a : a
        let v = vFlip ? height - 1 - b : b
        return h * strideH + v * strideV + slice * strideN
    }

    func voxel(a: Int, b: Int, slice: Int) -> SIMD3<Int> {
        var p = SIMD3<Int>(0, 0, 0)
        p[hAxis] = hFlip ? width - 1 - a : a
        p[vAxis] = vFlip ? height - 1 - b : b
        p[nAxis] = slice
        return p
    }

    /// Plane position of the center of a voxel.
    func plane(of voxel: SIMD3<Int>) -> CGPoint {
        let h = voxel[hAxis], v = voxel[vAxis]
        let a = hFlip ? width - 1 - h : h
        let b = vFlip ? height - 1 - v : v
        return CGPoint(x: Double(a) + 0.5, y: Double(b) + 0.5)
    }
}

/// Zoom and pan of one slice view. A reference type on purpose: gestures
/// mutate it at display rate without involving SwiftUI.
final class Viewport {
    var zoom: CGFloat = 1
    var pan: CGPoint = .zero

    func reset() { zoom = 1; pan = .zero }

    /// Where the slice image sits in the view (points).
    func imageRect(in bounds: CGSize, mapping m: SliceMapping) -> CGRect {
        let phys = m.physicalSize
        guard phys.width > 0, phys.height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        let base = min(bounds.width / phys.width, bounds.height / phys.height)
        let s = base * zoom
        let size = CGSize(width: phys.width * s, height: phys.height * s)
        return CGRect(x: bounds.width / 2 + pan.x - size.width / 2,
                      y: bounds.height / 2 + pan.y - size.height / 2,
                      width: size.width, height: size.height)
    }
}
