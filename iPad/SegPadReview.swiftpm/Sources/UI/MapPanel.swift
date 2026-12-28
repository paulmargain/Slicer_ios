import SwiftUI

/// Maps of one case: the mask on screen (computed on the iPad) and the other visits (from the cluster).
@MainActor
@Observable
final class CaseMaps {
    struct Reference: Identifiable {
        let id: String
        let title: String
        let map: ThicknessMap
    }
    /// cth/<series>/info.json, written with the automatic correction. Slices are 0-based voxel indices.
    struct Info: Codable {
        var changed_slices: [Int]?
        var bright_bone_slices: [Int]?
        var note: String?
    }

    @ObservationIgnored let calculator: ThicknessCalculator
    let references: [Reference]
    let info: Info
    /// Map of the mask being corrected.
    var live: ThicknessMap?
    /// Maps of the earlier predictions, by version.
    var earlier: [Int: ThicknessMap] = [:]
    var isComputing = false
    /// Top of the colour range, one for the whole case.
    var top: Float = 4
    @ObservationIgnored var pending = false

    init?(series: String, volume: ImageVolume) {
        let dir = CaseLibrary.thicknessFolder.appendingPathComponent(series, isDirectory: true)
        guard let c = ThicknessCalculator(url: dir.appendingPathComponent("geometry.bin"), volume: volume) else { return nil }
        calculator = c
        info = (try? Data(contentsOf: dir.appendingPathComponent("info.json"))).flatMap { try? JSONDecoder().decode(Info.self, from: $0) } ?? Info()
        // visits/V2_R_20070522_s3.npy → "V2 2007"
        let files = ((try? FileManager.default.contentsOfDirectory(at: dir.appendingPathComponent("visits"), includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "npy" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        var refs: [Reference] = []
        for f in files {
            guard let m = ThicknessMap.npy(f), m.rows == 202, m.cols == 80 else { continue }
            let n = f.deletingPathExtension().lastPathComponent, t = n.split(separator: "_")
            var title = t.count > 2 ? "\(t[0]) \(t[2].prefix(4))" : n
            if refs.contains(where: { $0.title == title }), let s = t.last { title += " \(s)" }
            refs.append(Reference(id: n, title: title, map: m))
        }
        references = refs
        let v = refs.flatMap { $0.map.values.filter(\.isFinite) }.sorted()
        if !v.isEmpty { top = max(v[Int(Double(v.count - 1) * 0.995)], 1) }
    }

    func map(version: Int?) -> ThicknessMap? { version.map { earlier[$0] } ?? live }
}

enum MapColors {
    /// Inverted jet: red = thin, blue = thick.
    static func jetReversed(_ t: Float) -> SIMD3<Float> {
        let x = 1 - min(max(t, 0), 1)
        func f(_ c: Float) -> Float { min(max(1.5 - abs(4 * x - c), 0), 1) }
        return SIMD3(f(3), f(2), f(1))
    }
    /// Red (thinner) – white – blue (thicker), as in the maps, t in -1...1.
    static func difference(_ t: Float) -> SIMD3<Float> {
        let a = min(abs(t), 1)
        return t > 0 ? SIMD3(1 - 0.9 * a, 1 - 0.65 * a, 1 - 0.25 * a) : SIMD3(1 - 0.25 * a, 1 - 0.85 * a, 1 - 0.85 * a)
    }

    static func image(_ m: ThicknessMap, _ color: (Float) -> SIMD3<Float>) -> CGImage? {
        var px = [UInt8](repeating: 0, count: m.rows * m.cols * 4)
        for i in 0..<(m.rows * m.cols) where m.values[i].isFinite {
            let c = color(m.values[i])
            px[4 * i] = UInt8(c.x * 255); px[4 * i + 1] = UInt8(c.y * 255); px[4 * i + 2] = UInt8(c.z * 255); px[4 * i + 3] = 255
        }
        guard let p = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: m.cols, height: m.rows, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4 * m.cols,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: p, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// Thickness map of the mask next to the map of another visit, with the current MRI slice drawn on both.
struct MapPanel: View {
    @Bindable var state: AppState
    let pane: SeriesPane
    let maps: CaseMaps
    @State private var compareID: String?
    @State private var showDifference = false

    /// The other visits, then the earlier predictions of this visit.
    private var choices: [(id: String, title: String, map: ThicknessMap)] {
        maps.references.map { ($0.id, $0.title, $0.map) }
            + maps.earlier.sorted { $0.key < $1.key }.map { ("v\($0.key)", $0.key == 1 ? "This scan, model (v1)" : "This scan, v\($0.key)", $0.value) }
    }

    var body: some View {
        let shown = maps.map(version: pane.shownVersion)
        let other = choices.first { $0.id == compareID } ?? choices.first
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Text("Cartilage thickness").font(.subheadline.weight(.semibold))
                if maps.isComputing { ProgressView().controlSize(.small) }
                Spacer()
                Toggle("Difference", isOn: $showDifference).toggleStyle(.button).font(.caption).disabled(other == nil)
            }
            .frame(height: 34)
            HStack(alignment: .top, spacing: 10) {
                VStack(spacing: 4) {
                    Text(pane.shownVersion.map { "This mask (v\($0))" } ?? "This mask, live").font(.caption.weight(.semibold)).frame(height: 26)
                    MapImage(state: state, pane: pane, geometry: shown, map: shown, color: color)
                }
                VStack(spacing: 4) {
                    Menu {
                        ForEach(choices, id: \.id) { c in Button(c.title) { compareID = c.id } }
                    } label: {
                        HStack(spacing: 4) { Text(other?.title ?? "No other map"); Image(systemName: "chevron.up.chevron.down") }
                            .font(.caption.weight(.semibold))
                    }
                    .frame(height: 26)
                    MapImage(state: state, pane: pane, geometry: shown,
                             map: showDifference ? difference(shown, other?.map) : other?.map,
                             color: showDifference ? { MapColors.difference($0 / 1.5) } : color)
                }
            }
            legend
            means(shown, other)
            if let note = noteText { Text(note).font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
        }
        .padding(10)
        .background(Color(white: 0.09))
    }

    private func color(_ v: Float) -> SIMD3<Float> { MapColors.jetReversed(v / maps.top) }

    /// This mask minus the other map.
    private func difference(_ a: ThicknessMap?, _ b: ThicknessMap?) -> ThicknessMap? {
        guard var out = a, let b else { return nil }
        for i in out.values.indices { out.values[i] -= b.values[i] }
        return out
    }

    private var legend: some View {
        HStack(spacing: 8) {
            Text("0")
            LinearGradient(colors: stride(from: Float(0), through: 1, by: 0.1).map { t in
                let c = MapColors.jetReversed(t); return Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z)) },
                           startPoint: .leading, endPoint: .trailing).frame(height: 8).clipShape(Capsule())
            Text(String(format: "%.1f mm", maps.top))
            if showDifference {
                Text("−1.5")
                LinearGradient(colors: stride(from: Float(-1), through: 1, by: 0.2).map { t in
                    let c = MapColors.difference(t); return Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z)) },
                               startPoint: .leading, endPoint: .trailing).frame(height: 8).clipShape(Capsule())
                Text("+1.5")
            }
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
    }

    private func means(_ a: ThicknessMap?, _ b: (id: String, title: String, map: ThicknessMap)?) -> some View {
        let names = ["Patella", "Femur", "Tibia"], u = a?.means, v = b?.map.means
        func text(_ x: Float?) -> String { x.map { $0.isFinite ? String(format: "%.2f", $0) : "–" } ?? "–" }
        return Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 2) {
            GridRow { Text("Mean, mm").gridColumnAlignment(.leading); Text("This"); Text("Other"); Text("Diff.") }.foregroundStyle(.secondary)
            ForEach(0..<3, id: \.self) { i in
                GridRow {
                    Text(names[i]); Text(text(u?[i])); Text(text(v?[i]))
                    Text(u.flatMap { p in v.map { String(format: "%+.2f", p[i] - $0[i]) } } ?? "–")
                }
            }
        }
        .font(.caption.monospacedDigit())
    }

    private var noteText: String? {
        var t: [String] = []
        if let b = maps.info.bright_bone_slices, !b.isEmpty {
            t.append("No fat suppression in slices \(ranges(b)).")
        }
        if let c = maps.info.changed_slices, !c.isEmpty { t.append("Changed automatically: slices \(ranges(c)) (purple marks).") }
        if let n = maps.info.note { t.append(n) }
        return t.isEmpty ? nil : t.joined(separator: " ")
    }

    private func ranges(_ s: [Int]) -> String {
        var out: [(Int, Int)] = []
        for n in s.map(pane.displayNumber).sorted() {
            if let l = out.last, n == l.1 + 1 { out[out.count - 1].1 = n } else { out.append((n, n)) }
        }
        return out.map { $0.0 == $0.1 ? "\($0.0)" : "\($0.0)–\($0.1)" }.joined(separator: ", ")
    }
}

/// One map. Touching it moves the MRI to the slice of that point.
private struct MapImage: View {
    @Bindable var state: AppState
    let pane: SeriesPane
    /// Map that knows the MRI position of every pixel.
    let geometry: ThicknessMap?
    let map: ThicknessMap?
    let color: (Float) -> SIMD3<Float>

    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width / 80, geo.size.height / 202)
            let rect = CGRect(x: (geo.size.width - 80 * s) / 2, y: 0, width: 80 * s, height: 202 * s)
            let slice = pane.slice, cursor = state.mapCursor
            Canvas { ctx, _ in
                if let map, let image = MapColors.image(map, color) {
                    ctx.draw(Image(decorative: image, scale: 1).interpolation(.medium), in: rect)
                }
                if let geometry {
                    let line = sliceLine(geometry, slice: Float(slice)).applying(CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: s, y: s))
                    ctx.stroke(line, with: .color(.black.opacity(0.8)), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    ctx.stroke(line, with: .color(.white), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                }
                if let c = cursor {
                    let p = CGPoint(x: rect.minX + (c.x + 0.5) * s, y: rect.minY + (c.y + 0.5) * s)
                    let dot = Path(ellipseIn: CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12))
                    ctx.stroke(dot, with: .color(.black), lineWidth: 4)
                    ctx.stroke(dot, with: .color(.yellow), lineWidth: 2)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                state.pickOnMap(pane.id, col: Int(floor((g.location.x - rect.minX) / s)), row: Int(floor((g.location.y - rect.minY) / s)))
            })
        }
        .accessibilityLabel("Thickness map")
    }

    /// Where the MRI slice crosses the map, in map pixels.
    private func sliceLine(_ m: ThicknessMap, slice: Float) -> Path {
        var path = Path()
        guard m.voxels.count == m.rows * m.cols else { return path }
        let axis = pane.mapping.nAxis, w = m.cols
        let corner = [(0, 0), (1, 0), (1, 1), (0, 1)]
        for y in 0..<(m.rows - 1) where y != 31 && y != 151 {
            for x in 0..<(w - 1) {
                let v = corner.map { m.voxels[(y + $0.1) * w + x + $0.0][axis] - slice }
                guard v.allSatisfy(\.isFinite), v.contains(where: { $0 > 0 }), v.contains(where: { $0 <= 0 }) else { continue }
                var p: [CGPoint] = []
                for e in 0..<4 {
                    let a = v[e], b = v[(e + 1) % 4]
                    if (a > 0) == (b > 0) { continue }
                    let t = CGFloat(a / (a - b)), c = corner[e], d = corner[(e + 1) % 4]
                    p.append(CGPoint(x: CGFloat(x) + 0.5 + CGFloat(c.0) + t * CGFloat(d.0 - c.0),
                                     y: CGFloat(y) + 0.5 + CGFloat(c.1) + t * CGFloat(d.1 - c.1)))
                }
                for i in stride(from: 0, to: p.count - 1, by: 2) { path.move(to: p[i]); path.addLine(to: p[i + 1]) }
            }
        }
        return path
    }
}
