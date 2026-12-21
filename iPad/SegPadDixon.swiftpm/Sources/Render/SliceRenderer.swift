import Foundation
import Metal
import MetalKit
import Accelerate
import simd

/// Uniforms shared with the fragment shader. Every member is 16 bytes so the
/// Swift and Metal layouts are identical.
struct SliceFragmentUniforms {
    var origin: SIMD4<Float>     // 3D texture coordinate at uv = (0, 0)
    var axisU: SIMD4<Float>      // texture coordinate change for uv.x: 0 → 1
    var axisV: SIMD4<Float>      // texture coordinate change for uv.y: 0 → 1
    var window: SIMD4<Float>     // low, high (normalised intensity), fill opacity, outline on
    var thresh: SIMD4<Float>     // low, high (normalised), preview on, linear interpolation on
    var threshColor: SIMD4<Float>
    var dims: SIMD4<Int32>
    var stepU: SIMD4<Int32>      // voxel step toward screen right
    var stepV: SIMD4<Int32>      // voxel step toward screen bottom
    // Second image of the same orientation, resampled onto this slice.
    var origin2: SIMD4<Float>
    var axisU2: SIMD4<Float>
    var axisV2: SIMD4<Float>
    var window2: SIMD4<Float>    // low, high (normalised), weight of the second image, unused
}

/// GPU side of the viewer: one 3D texture for the image (half float,
/// normalised to 0…1), one for the labels (uint8), and a 256-entry colour table.
/// Every slice view samples the same textures, so scrolling never re-uploads data.
@MainActor
final class SliceRenderer {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private(set) var volumeTexture: MTLTexture?
    private(set) var labelTexture: MTLTexture?
    private let colorBuffer: MTLBuffer
    private(set) var normMin: Float = 0
    private(set) var normScale: Float = 1

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let colors = device.makeBuffer(length: 256 * MemoryLayout<SIMD4<Float>>.stride, options: .storageModeShared)
        else { return nil }
        self.device = device
        self.queue = queue
        self.colorBuffer = colors
        do {
            let library = try device.makeLibrary(source: SliceRenderer.shaderSource, options: nil)
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = library.makeFunction(name: "sliceVertex")
            desc.fragmentFunction = library.makeFunction(name: "sliceFragment")
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            pipeline = try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            print("Metal pipeline error: \(error)")
            return nil
        }
    }

    func normalized(_ v: Float) -> Float { (v - normMin) * normScale }

    // MARK: Uploads

    func load(volume: ImageVolume) throws {
        let d = volume.dims
        let desc = MTLTextureDescriptor()
        desc.textureType = .type3D
        desc.pixelFormat = .r16Float
        desc.width = d.x; desc.height = d.y; desc.depth = d.z
        desc.usage = .shaderRead
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else {
            throw RendererError.textureAllocation
        }
        normMin = volume.minValue
        normScale = volume.maxValue > volume.minValue ? 1 / (volume.maxValue - volume.minValue) : 1

        // Convert slice by slice: Float32 → normalised → Float16, all with Accelerate.
        let sliceCount = d.x * d.y
        var normalised = [Float](repeating: 0, count: sliceCount)
        var half = [UInt16](repeating: 0, count: sliceCount)
        var scale = normScale
        var offset = -normMin * normScale
        volume.voxels.withUnsafeBufferPointer { src in
            normalised.withUnsafeMutableBufferPointer { nb in
                half.withUnsafeMutableBufferPointer { hb in
                    for k in 0..<d.z {
                        vDSP_vsmsa(src.baseAddress! + k * sliceCount, 1, &scale, &offset,
                                   nb.baseAddress!, 1, vDSP_Length(sliceCount))
                        var s = vImage_Buffer(data: UnsafeMutableRawPointer(nb.baseAddress!),
                                              height: vImagePixelCount(d.y), width: vImagePixelCount(d.x),
                                              rowBytes: d.x * MemoryLayout<Float>.stride)
                        var t = vImage_Buffer(data: UnsafeMutableRawPointer(hb.baseAddress!),
                                              height: vImagePixelCount(d.y), width: vImagePixelCount(d.x),
                                              rowBytes: d.x * MemoryLayout<UInt16>.stride)
                        vImageConvert_PlanarFtoPlanar16F(&s, &t, vImage_Flags(kvImageNoFlags))
                        tex.replace(region: MTLRegionMake3D(0, 0, k, d.x, d.y, 1), mipmapLevel: 0, slice: 0,
                                    withBytes: hb.baseAddress!, bytesPerRow: d.x * 2, bytesPerImage: sliceCount * 2)
                    }
                }
            }
        }
        volumeTexture = tex

        let ldesc = MTLTextureDescriptor()
        ldesc.textureType = .type3D
        ldesc.pixelFormat = .r8Uint
        ldesc.width = d.x; ldesc.height = d.y; ldesc.depth = d.z
        ldesc.usage = .shaderRead
        ldesc.storageMode = .shared
        guard let ltex = device.makeTexture(descriptor: ldesc) else {
            throw RendererError.textureAllocation
        }
        labelTexture = ltex
    }

    /// Copies the changed box of the label map to the GPU.
    func syncLabels(_ map: LabelMap) {
        guard let tex = labelTexture, let region = map.takeDirtyRegion() else { return }
        let (lo, hi) = region
        let d = map.dims
        let size = hi &- lo &+ 1
        guard size.x > 0, size.y > 0, size.z > 0 else { return }
        map.data.withUnsafeBufferPointer { p in
            let start = p.baseAddress! + (lo.x + d.x * (lo.y + d.y * lo.z))
            tex.replace(region: MTLRegionMake3D(lo.x, lo.y, lo.z, size.x, size.y, size.z),
                        mipmapLevel: 0, slice: 0, withBytes: start,
                        bytesPerRow: d.x, bytesPerImage: d.x * d.y)
        }
    }

    func updateColors(_ segments: [Segment]) {
        let p = colorBuffer.contents().bindMemory(to: SIMD4<Float>.self, capacity: 256)
        for i in 0..<256 { p[i] = .zero }
        for s in segments {
            p[Int(s.label)] = SIMD4(s.color.x, s.color.y, s.color.z, s.visible ? 1 : 0)
        }
    }

    // MARK: Drawing

    struct DrawParams {
        var mapping: SliceMapping
        var slice: Int
        var imageRect: CGRect
        var windowLow: Float
        var windowHigh: Float
        var fillOpacity: Float
        var outline: Bool
        var linear: Bool
        var threshold: ClosedRange<Float>?
        var overlay: Overlay?
    }

    /// Another series faded over this one, interpolated at the same patient position.
    struct Overlay {
        var renderer: SliceRenderer
        /// Texture coordinates of the other volume at the slice's top left, and their change across and down it.
        var origin: SIMD3<Double>
        var axisU: SIMD3<Double>
        var axisV: SIMD3<Double>
        var windowLow: Float
        var windowHigh: Float
        /// 0 = only this pane's image, 1 = only the other series.
        var weight: Float
    }

    func draw(in view: MTKView, _ p: DrawParams) {
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let cmd = queue.makeCommandBuffer(),
              let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        defer {
            enc.endEncoding()
            cmd.present(drawable)
            cmd.commit()
        }
        guard let vol = volumeTexture, let lab = labelTexture, p.imageRect.width > 0 else { return }

        let b = view.bounds.size
        func ndc(_ x: CGFloat, _ y: CGFloat) -> SIMD2<Float> {
            SIMD2(Float(x / b.width * 2 - 1), Float(1 - y / b.height * 2))
        }
        let r = p.imageRect
        let tl = ndc(r.minX, r.minY), tr = ndc(r.maxX, r.minY), bl = ndc(r.minX, r.maxY), br = ndc(r.maxX, r.maxY)
        var verts: [SIMD4<Float>] = [
            SIMD4(tl.x, tl.y, 0, 0), SIMD4(tr.x, tr.y, 1, 0),
            SIMD4(bl.x, bl.y, 0, 1), SIMD4(br.x, br.y, 1, 1)
        ]

        let m = p.mapping
        var origin = SIMD4<Float>(0, 0, 0, 0), axisU = SIMD4<Float>(0, 0, 0, 0), axisV = SIMD4<Float>(0, 0, 0, 0)
        origin[m.hAxis] = m.hFlip ? 1 : 0
        axisU[m.hAxis] = m.hFlip ? -1 : 1
        origin[m.vAxis] = m.vFlip ? 1 : 0
        axisV[m.vAxis] = m.vFlip ? -1 : 1
        origin[m.nAxis] = (Float(p.slice) + 0.5) / Float(max(m.depth, 1))
        var stepU = SIMD4<Int32>(0, 0, 0, 0), stepV = SIMD4<Int32>(0, 0, 0, 0)
        stepU[m.hAxis] = m.hFlip ? -1 : 1
        stepV[m.vAxis] = m.vFlip ? -1 : 1

        let th = p.threshold
        let ov = p.overlay
        func v4(_ v: SIMD3<Double>?) -> SIMD4<Float> { v.map { SIMD4(Float($0.x), Float($0.y), Float($0.z), 0) } ?? .zero }
        var u = SliceFragmentUniforms(
            origin: origin, axisU: axisU, axisV: axisV,
            window: SIMD4(normalized(p.windowLow), normalized(p.windowHigh), p.fillOpacity, p.outline ? 1 : 0),
            thresh: SIMD4(th.map { normalized($0.lowerBound) } ?? 0, th.map { normalized($0.upperBound) } ?? 0,
                          th == nil ? 0 : 1, p.linear ? 1 : 0),
            threshColor: SIMD4(0.2, 0.85, 1.0, 0.45),
            dims: SIMD4(Int32(vol.width), Int32(vol.height), Int32(vol.depth), 0),
            stepU: stepU, stepV: stepV,
            origin2: v4(ov?.origin), axisU2: v4(ov?.axisU), axisV2: v4(ov?.axisV),
            window2: ov.map { SIMD4($0.renderer.normalized($0.windowLow), $0.renderer.normalized($0.windowHigh), $0.weight, 0) }
                ?? .zero)

        enc.setRenderPipelineState(pipeline)
        enc.setVertexBytes(&verts, length: MemoryLayout<SIMD4<Float>>.stride * 4, index: 0)
        enc.setFragmentBytes(&u, length: MemoryLayout<SliceFragmentUniforms>.stride, index: 0)
        enc.setFragmentBuffer(colorBuffer, offset: 0, index: 1)
        enc.setFragmentTexture(vol, index: 0)
        enc.setFragmentTexture(lab, index: 1)
        enc.setFragmentTexture(ov?.renderer.volumeTexture ?? vol, index: 2)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    enum RendererError: LocalizedError {
        case textureAllocation
        var errorDescription: String? { "Not enough GPU memory for this volume." }
    }

    static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VOut {
        float4 position [[position]];
        float2 uv;
    };

    struct SliceFragmentUniforms {
        float4 origin;
        float4 axisU;
        float4 axisV;
        float4 window;
        float4 thresh;
        float4 threshColor;
        int4 dims;
        int4 stepU;
        int4 stepV;
        float4 origin2;
        float4 axisU2;
        float4 axisV2;
        float4 window2;
    };

    vertex VOut sliceVertex(uint vid [[vertex_id]], constant float4 *verts [[buffer(0)]]) {
        VOut o;
        float4 v = verts[vid];
        o.position = float4(v.xy, 0.0, 1.0);
        o.uv = v.zw;
        return o;
    }

    fragment float4 sliceFragment(VOut in [[stage_in]],
                                  constant SliceFragmentUniforms &u [[buffer(0)]],
                                  constant float4 *colors [[buffer(1)]],
                                  texture3d<float> vol [[texture(0)]],
                                  texture3d<uint> lab [[texture(1)]],
                                  texture3d<float> vol2 [[texture(2)]]) {
        constexpr sampler nearestS(filter::nearest, address::clamp_to_edge);
        constexpr sampler linearS(filter::linear, address::clamp_to_edge);
        float3 tc = u.origin.xyz + in.uv.x * u.axisU.xyz + in.uv.y * u.axisV.xyz;
        float v = (u.thresh.w > 0.5) ? vol.sample(linearS, tc).r : vol.sample(nearestS, tc).r;
        float g = saturate((v - u.window.x) / max(u.window.y - u.window.x, 1e-6f));
        if (u.window2.z > 0.0) {
            float3 t2 = u.origin2.xyz + in.uv.x * u.axisU2.xyz + in.uv.y * u.axisV2.xyz;
            // Outside the other series' field of view, keep this image.
            if (all(t2 >= 0.0) && all(t2 <= 1.0)) {
                float v2 = vol2.sample(linearS, t2).r;
                float g2 = saturate((v2 - u.window2.x) / max(u.window2.y - u.window2.x, 1e-6f));
                g = mix(g, g2, u.window2.z);
            }
        }
        float3 rgb = float3(g);

        if (u.thresh.z > 0.5 && v >= u.thresh.x && v <= u.thresh.y) {
            rgb = mix(rgb, u.threshColor.rgb, u.threshColor.a);
        }

        int3 dims = u.dims.xyz;
        int3 ic = clamp(int3(floor(tc * float3(dims))), int3(0), dims - 1);
        uint l = lab.read(uint3(ic)).r;
        if (l > 0u) {
            float4 c = colors[l];
            float a = c.a * u.window.z;
            if (u.window.w > 0.5 && c.a > 0.0) {
                uint l1 = lab.read(uint3(clamp(ic + u.stepU.xyz, int3(0), dims - 1))).r;
                uint l2 = lab.read(uint3(clamp(ic - u.stepU.xyz, int3(0), dims - 1))).r;
                uint l3 = lab.read(uint3(clamp(ic + u.stepV.xyz, int3(0), dims - 1))).r;
                uint l4 = lab.read(uint3(clamp(ic - u.stepV.xyz, int3(0), dims - 1))).r;
                if (l1 != l || l2 != l || l3 != l || l4 != l) {
                    a = saturate(c.a * 0.95f);
                }
            }
            rgb = mix(rgb, c.rgb, a);
        }
        return float4(rgb, 1.0);
    }
    """
}
