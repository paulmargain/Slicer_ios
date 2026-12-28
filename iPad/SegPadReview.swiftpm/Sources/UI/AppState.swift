import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum Tool: String, CaseIterable, Identifiable {
    case paint, draw, erase, fill

    var id: String { rawValue }

    var title: String {
        switch self {
        case .paint: return "Paint"
        case .draw: return "Draw"
        case .erase: return "Erase"
        case .fill: return "Fill"
        }
    }

    var systemImage: String {
        switch self {
        case .paint: return "paintbrush.pointed.fill"
        case .draw: return "lasso"
        case .erase: return "eraser.fill"
        case .fill: return "drop.fill"
        }
    }

    var hint: String {
        switch self {
        case .paint: return "Pencil paints. Press harder for a bigger brush."
        case .draw: return "Trace an outline with the Pencil; lifting fills it."
        case .erase: return "Pencil erases the selected segment."
        case .fill: return "Tap with the Pencil to fill a connected region of similar intensity on this slice."
        }
    }
}

enum ViewLayout: String, CaseIterable, Identifiable {
    case onePlusTwo, threeColumns, single

    var id: String { rawValue }

    var title: String {
        switch self {
        case .onePlusTwo: return "1 large + 2 small"
        case .threeColumns: return "All side by side"
        case .single: return "Single view"
        }
    }

    var systemImage: String {
        switch self {
        case .onePlusTwo: return "rectangle.split.1x2"
        case .threeColumns: return "rectangle.split.3x1"
        case .single: return "rectangle"
        }
    }
}

/// One image series on screen (for example the axial acquisition of a case), with its own
/// label map, GPU textures, slice position, contrast and validated slices.
@MainActor
@Observable
final class SeriesPane: Identifiable {
    let id: Int
    let item: SeriesItem?
    @ObservationIgnored let volume: ImageVolume
    @ObservationIgnored let labelMap: LabelMap
    /// Untouched earlier predictions by version, shown instead of `labelMap` while checking. Never edited or saved.
    @ObservationIgnored var earlierMaps: [Int: LabelMap] = [:]
    /// Earlier prediction on screen (view only), or nil for the one being corrected. Every case opens on nil.
    var shownVersion: Int?
    var showsEarlier: Bool { shownVersion != nil }
    var currentVersion: String { item?.predictionVersion ?? "v1" }
    var displayedMap: LabelMap { shownVersion.flatMap { earlierMaps[$0] } ?? labelMap }
    @ObservationIgnored let renderer: SliceRenderer
    @ObservationIgnored let mapping: SliceMapping
    @ObservationIgnored let viewport = Viewport()
    let orientation: SliceOrientation

    var slice: Int
    var windowWidth: Float
    var windowLevel: Float
    /// Slice indices (voxel index along mapping.nAxis) checked by the user.
    var validated: Set<Int> = []
    /// Slices changed with the Pencil since the case was opened, or in an earlier session.
    var edited: Set<Int> = []
    var isDirty = false
    /// The image is too bad to segment (saved in corrected/<series>.json).
    var unusable = false
    /// Thickness maps, for cases with a cth/<series>/ folder.
    @ObservationIgnored var maps: CaseMaps?
    /// Where Save writes the label map (corrected/… for cases).
    var saveURL: URL?

    init(id: Int, item: SeriesItem?, volume: ImageVolume, labelMap: LabelMap, renderer: SliceRenderer,
         orientation: SliceOrientation) {
        self.id = id
        self.item = item
        self.volume = volume
        self.labelMap = labelMap
        self.renderer = renderer
        self.orientation = orientation
        self.mapping = SliceMapping(orientation: orientation, volume: volume)
        self.slice = mapping.depth / 2
        self.windowWidth = volume.autoWindow
        self.windowLevel = volume.autoLevel
    }

    var title: String { item?.plane?.rawValue.capitalized ?? orientation.title }
    var tint: Color { orientation.tint }
    var depth: Int { mapping.depth }
    var isValidated: Bool { validated.contains(slice) }

    /// Slice number shown to the user (1-based, counting from the inferior/posterior/right side).
    func displayNumber(_ s: Int) -> Int { mapping.nSign > 0 ? s + 1 : mapping.depth - s }
    var displaySlice: (Int, Int) { (displayNumber(slice), mapping.depth) }
    /// Display position (0…1) of a slice index, for marks on the scrubber.
    func displayFraction(_ s: Int) -> Double {
        mapping.depth > 1 ? Double(displayNumber(s) - 1) / Double(mapping.depth - 1) : 0
    }

    var progress: SeriesProgress {
        SeriesProgress(series: item?.name ?? volume.name, plane: (item?.plane?.rawValue ?? orientation.title.lowercased()),
                       sliceAxis: mapping.nAxis, sliceCount: mapping.depth,
                       validatedSlices: validated.sorted(), editedSlices: edited.sorted(),
                       unusable: unusable ? true : nil,
                       base: item?.predictionVersion, updated: Date())
    }
}

/// Everything the app shows and edits. SwiftUI observes the simple values;
/// the slice views read the rest directly when they draw.
@MainActor
@Observable
final class AppState {
    // Data
    private(set) var panes: [SeriesPane] = []
    var segments: [Segment] = []
    var selectedSegmentID: Segment.ID?

    // Display
    var layout: ViewLayout = .onePlusTwo
    /// Index of the large pane (and the one keyboard shortcuts and side-panel actions act on).
    var primary = 0
    var maximized: Int?
    var showCrosshair = true
    var showReferenceLines = true
    var smoothImage = true
    var showOutline = true
    var fillOpacity: Float = 0.45
    var showPanel = true
    var showMaps = true
    var adjustingWindowPane: Int?
    /// Linked position (world RAS, mm) set by a finger tap; every pane jumps to it.
    @ObservationIgnored private(set) var worldCursor: SIMD3<Double>? { didSet { mapCursor = mapPixel(of: worldCursor) } }
    /// The linked position on the thickness map (column, row), when it is close to the bone surface.
    private(set) var mapCursor: CGPoint?

    // Tools
    private(set) var tool: Tool = .paint
    @ObservationIgnored private var previousTool: Tool = .paint
    var brushRadiusMM: Double = 2
    var pressureSizing = true
    var overwriteOthers = true
    var fillTolerance: Double = 0.12

    // Status
    var isBusy = false
    var busyMessage = ""
    var errorMessage: String?
    var toast: String?
    private(set) var undoCount = 0
    private(set) var redoCount = 0
    var recents: [RecentItem] = RecentStore.load()
    @ObservationIgnored private var volumeURL: URL?

    // Export (single files opened from Files)
    var showExporter = false
    var exportDocument: NiftiExportDocument?
    var exportFilename = "segmentation.nii.gz"

    // Rendering: one renderer (textures) per pane, created once and reused.
    @ObservationIgnored private var renderers: [SliceRenderer] = []
    private let views = NSHashTable<SliceMTKView>.weakObjects()
    @ObservationIgnored private var colorsDirty: Set<Int> = []

    // Editing
    private struct UndoStep {
        var pane: Int
        var slice: Int?
        var record: EditRecord
    }
    @ObservationIgnored private var undoStack: [UndoStep] = []
    @ObservationIgnored private var redoStack: [UndoStep] = []
    @ObservationIgnored private var stroke: StrokeState?
    @ObservationIgnored private var lastPencilTap = Date.distantPast
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    private struct StrokeState {
        var pane: Int
        var mapping: SliceMapping
        var slice: Int
        var tool: Tool
        var rules: EditRules
        var last: CGPoint
        var lastRadius: Double
        var record = EditRecord()
        var lasso: [CGPoint] = []
    }

    var selectedSegment: Segment? { segments.first { $0.id == selectedSegmentID } }
    var hasVolume: Bool { !panes.isEmpty }
    var canUndo: Bool { undoCount > 0 }
    var canRedo: Bool { redoCount > 0 }
    var isDirty: Bool { panes.contains { $0.isDirty } }
    var primaryPane: SeriesPane? { panes.indices.contains(primary) ? panes[primary] : panes.first }

    func pane(_ i: Int) -> SeriesPane? { panes.indices.contains(i) ? panes[i] : nil }

    // MARK: - Views & rendering

    func register(_ view: SliceMTKView) { views.add(view) }

    func invalidate() {
        for v in views.allObjects { v.setNeedsDisplay() }
    }

    func invalidate(pane i: Int) {
        for v in views.allObjects where v.paneIndex == i { v.setNeedsDisplay() }
    }

    func render(_ view: SliceMTKView) {
        guard let p = pane(view.paneIndex) else { return }
        let r = p.renderer
        r.syncLabels(p.displayedMap)
        if colorsDirty.contains(p.id) { r.updateColors(segments); colorsDirty.remove(p.id) }
        let rect = p.viewport.imageRect(in: view.bounds.size, mapping: p.mapping)
        r.draw(in: view, .init(mapping: p.mapping, slice: min(max(p.slice, 0), p.depth - 1), imageRect: rect,
                               windowLow: p.windowLevel - p.windowWidth / 2, windowHigh: p.windowLevel + p.windowWidth / 2,
                               fillOpacity: fillOpacity, outline: showOutline, linear: smoothImage, threshold: nil))
    }

    func colorsChanged() {
        colorsDirty = Set(panes.map(\.id))
        invalidate()
    }

    // MARK: - Navigation

    /// Shows an earlier prediction for checking, or the segmentation being corrected (nil).
    func show(_ i: Int, version: Int?) {
        guard let p = pane(i), p.shownVersion != version else { return }
        if let version, p.earlierMaps[version] == nil { return }
        endStroke()
        p.shownVersion = version
        p.displayedMap.markAllDirty()
        invalidate(pane: i)
    }

    /// Steps from the newest version to the oldest and back.
    func showNextVersion(_ i: Int) {
        guard let p = pane(i) else { return }
        let older = p.earlierMaps.keys.filter { $0 < p.shownVersion ?? .max }
        show(i, version: older.max())
    }

    /// Positive steps move toward Superior / Anterior / Left (+ world direction).
    func scroll(_ i: Int, by steps: Int) {
        guard let p = pane(i), steps != 0 else { return }
        let s = min(max(p.slice + steps * p.mapping.nSign, 0), p.depth - 1)
        if s != p.slice { p.slice = s; invalidate() }
    }

    /// Jumps to a fraction (0 = first, 1 = last) of the slice range, in display order.
    func jump(_ i: Int, toFraction f: Double) {
        guard let p = pane(i) else { return }
        let n = Int((min(max(f, 0), 1) * Double(p.depth - 1)).rounded())
        let s = p.mapping.nSign > 0 ? n : p.depth - 1 - n
        if s != p.slice { p.slice = s; invalidate() }
    }

    func goTo(_ i: Int, slice s: Int) {
        guard let p = pane(i) else { return }
        p.slice = min(max(s, 0), p.depth - 1)
        invalidate()
    }

    /// Steps to the previous/next validated slice of a pane.
    func jumpToValidated(_ i: Int, forward: Bool) {
        guard let p = pane(i), !p.validated.isEmpty else { return }
        let order = p.validated.sorted { p.displayNumber($0) < p.displayNumber($1) }
        let cur = p.displayNumber(p.slice)
        let next = forward ? order.first { p.displayNumber($0) > cur } ?? order.first
                           : order.last { p.displayNumber($0) < cur } ?? order.last
        if let n = next { goTo(i, slice: n) }
    }

    /// Finger tap: every pane moves to the slice through this point.
    func setCursor(_ i: Int, plane q: CGPoint) {
        guard let p = pane(i) else { return }
        let w = p.volume.world(p.mapping.voxelPoint(a: Double(q.x), b: Double(q.y), slice: Double(p.slice)))
        worldCursor = w
        for other in panes where other.id != i {
            let (_, s) = other.mapping.planePoint(voxel: other.volume.voxel(world: w))
            let k = Int(s.rounded())
            if k >= 0 && k < other.depth { other.slice = k }
        }
        invalidate()
    }

    /// Where the linked cursor falls in a pane (plane coordinates), if it is near that pane's slice.
    func cursorPoint(in i: Int) -> CGPoint? {
        guard let w = worldCursor, let p = pane(i) else { return nil }
        let (pt, s) = p.mapping.planePoint(voxel: p.volume.voxel(world: w))
        return abs(s - Double(p.slice)) <= 1.5 ? pt : nil
    }

    /// The line where another pane's current slice cuts this pane's slice, in plane coordinates.
    func referenceLine(in i: Int, from j: Int) -> (CGPoint, CGPoint)? {
        guard let p = pane(i), let o = pane(j), i != j else { return nil }
        let m = p.mapping
        func f(_ a: Double, _ b: Double) -> Double {
            let w = p.volume.world(m.voxelPoint(a: a, b: b, slice: Double(p.slice)))
            return o.mapping.planePoint(voxel: o.volume.voxel(world: w)).slice - Double(o.slice)
        }
        let W = Double(m.width), H = Double(m.height)
        let f00 = f(0, 0), fa = f(1, 0) - f00, fb = f(0, 1) - f00
        guard abs(fa) > 1e-9 || abs(fb) > 1e-9 else { return nil }
        // Intersections of f00 + fa*a + fb*b = 0 with the four edges of the slice.
        var pts: [CGPoint] = []
        if abs(fb) > 1e-9 {
            for a in [0.0, W] {
                let b = -(f00 + fa * a) / fb
                if b >= 0 && b <= H { pts.append(CGPoint(x: a, y: b)) }
            }
        }
        if abs(fa) > 1e-9 {
            for b in [0.0, H] {
                let a = -(f00 + fb * b) / fa
                if a >= 0 && a <= W { pts.append(CGPoint(x: a, y: b)) }
            }
        }
        guard pts.count >= 2 else { return nil }
        var best = (pts[0], pts[1]), dist = -1.0
        for x in 0..<pts.count {
            for y in (x + 1)..<pts.count {
                let d = hypot(pts[x].x - pts[y].x, pts[x].y - pts[y].y)
                if d > dist { dist = d; best = (pts[x], pts[y]) }
            }
        }
        return dist > 0.5 ? best : nil
    }

    // MARK: - Thickness map

    /// Recomputes the map of the mask being corrected. Calls during a computation are merged into one more run.
    func updateMap(_ p: SeriesPane) {
        guard let maps = p.maps else { return }
        if maps.isComputing { maps.pending = true; return }
        maps.isComputing = true
        let labels = p.labelMap.data, c = maps.calculator
        Task {
            maps.live = await Task.detached(priority: .userInitiated) { c.map(labels) }.value
            maps.isComputing = false
            if maps.pending { maps.pending = false; updateMap(p) }
        }
    }

    private func loadMaps(_ p: SeriesPane) {
        guard let item = p.item, let maps = CaseMaps(series: item.name, volume: p.volume) else { return }
        p.maps = maps
        updateMap(p)
        for (version, m) in p.earlierMaps {
            let labels = m.data, c = maps.calculator
            Task { maps.earlier[version] = await Task.detached(priority: .userInitiated) { c.map(labels) }.value }
        }
    }

    /// A touch on the map: the MRI goes to the slice of that point, with the cursor on it.
    func pickOnMap(_ i: Int, col: Int, row: Int) {
        guard let p = pane(i), let m = p.maps?.map(version: p.shownVersion), col >= 0, row >= 0, col < m.cols, row < m.rows else { return }
        let v = m.voxels[row * m.cols + col]
        guard v.x.isFinite else { return }
        worldCursor = p.volume.world(SIMD3<Double>(v))
        goTo(i, slice: Int(v[p.mapping.nAxis].rounded()))
    }

    private func mapPixel(of world: SIMD3<Double>?) -> CGPoint? {
        guard let world, let p = primaryPane, let m = p.maps?.map(version: p.shownVersion) else { return nil }
        let q = SIMD3<Float>(p.volume.voxel(world: world)), sp = SIMD3<Float>(p.volume.spacing)
        var best: Float = 6 * 6, at: Int?
        for i in m.voxels.indices {
            let d = (m.voxels[i] - q) * sp, l = (d * d).sum()
            if l < best { best = l; at = i }
        }
        return at.map { CGPoint(x: $0 % m.cols, y: $0 / m.cols) }
    }

    func setWindow(_ i: Int, width: Float, level: Float) {
        guard let p = pane(i) else { return }
        p.windowWidth = max(width, 1e-3)
        p.windowLevel = level
        invalidate(pane: i)
    }

    func autoWindow(_ i: Int) {
        guard let p = pane(i) else { return }
        setWindow(i, width: p.volume.autoWindow, level: p.volume.autoLevel)
    }

    func fullRangeWindow(_ i: Int) {
        guard let p = pane(i) else { return }
        let v = p.volume
        setWindow(i, width: v.maxValue - v.minValue, level: (v.maxValue + v.minValue) / 2)
    }

    func windowSensitivity(_ i: Int) -> Float {
        guard let v = pane(i)?.volume else { return 1 }
        return max(v.maxValue - v.minValue, 1) / 900
    }

    func toggleMaximize(_ i: Int) {
        withAnimation(.snappy(duration: 0.25)) {
            maximized = (maximized == i) ? nil : i
        }
    }

    func makePrimary(_ i: Int) {
        withAnimation(.snappy(duration: 0.25)) {
            if maximized != nil { maximized = nil } else { primary = i }
        }
    }

    func resetViews() {
        for p in panes { p.viewport.reset() }
        invalidate()
    }

    // MARK: - Loading

    private func renderer(_ i: Int) throws -> SliceRenderer {
        while renderers.count <= i {
            guard let r = SliceRenderer() else {
                throw NiftiError.geometryMismatch("Metal is not available on this device.")
            }
            renderers.append(r)
        }
        return renderers[i]
    }

    /// A single image (and optional segmentation) picked in Files.
    func open(urls: [URL]) {
        guard !urls.isEmpty else { return }
        let (volumeURL, segURL) = Loader.splitVolumeAndSegmentation(urls)
        runBusy("Opening \(volumeURL.lastPathComponent)…") {
            let pane = try await self.loadPane(index: 0, item: nil, imageURL: volumeURL, segmentationURL: segURL)
            self.install([pane], caseItem: nil)
            pane.pane.saveURL = segURL
            self.volumeURL = volumeURL
            self.addRecent(volumeURL: volumeURL, segmentationURL: segURL)
        }
    }

    /// A pane and the label maps read for it, before they share one list of segments.
    private struct LoadedPane {
        var pane: SeriesPane
        var segmentation: LoadedSegmentation?
        /// A correction made on an earlier version: only its validated and edited slices are kept, on top of `segmentation`.
        var earlier: LoadedSegmentation?
        var earlierProgress: SeriesProgress?
        var predictions: [Int: LoadedSegmentation] = [:]
    }

    private func loadPane(index: Int, item: SeriesItem?, imageURL: URL, segmentationURL: URL?) async throws -> LoadedPane {
        let volume = try await Task.detached(priority: .userInitiated) {
            try Loader.loadVolume(imageURL)
        }.value
        func labels(_ url: URL?) async throws -> LoadedSegmentation? {
            guard let url else { return nil }
            return try await Task.detached(priority: .userInitiated) {
                try Loader.loadSegmentation(url, for: volume)
            }.value
        }
        var segURL = segmentationURL, earlierURL: URL?
        let progress = item.flatMap { CaseLibrary.loadProgress($0.progressURL) }
        if let item, item.isCorrected {
            // Without a progress file there is no telling which slices were corrected: keep the whole file.
            if let progress, (progress.base ?? "v1") != item.predictionVersion, item.predictionURL != nil {
                earlierURL = item.correctedURL
            } else {
                segURL = item.correctedURL
            }
        }
        let seg = try await labels(segURL)
        let earlier = try await labels(earlierURL)
        var predictions: [Int: LoadedSegmentation] = [:]
        for p in item?.earlierPredictions ?? [] { predictions[p.version] = try await labels(p.url) }
        let r = try renderer(index)
        try r.load(volume: volume)
        let lm = LabelMap(dims: volume.dims, data: seg?.labels)
        let o = SliceMapping.nativeOrientation(of: volume, hint: item?.plane?.orientation)
        let pane = SeriesPane(id: index, item: item, volume: volume, labelMap: lm, renderer: r, orientation: o)
        pane.unusable = progress?.unusable == true
        if let prog = progress, prog.sliceAxis == pane.mapping.nAxis {
            pane.validated = Set(prog.validatedSlices.filter { $0 >= 0 && $0 < pane.depth })
            pane.edited = Set(prog.editedSlices.filter { $0 >= 0 && $0 < pane.depth })
        }
        return LoadedPane(pane: pane, segmentation: seg, earlier: earlier,
                          earlierProgress: earlier == nil ? nil : progress, predictions: predictions)
    }

    /// Puts loaded panes on screen with one shared list of segments.
    private func install(_ loaded: [LoadedPane], caseItem: CaseItem?) {
        let newPanes = loaded.map(\.pane)
        panes = []
        // Segments: names from labels.json, then any other value found in the files.
        var segs: [Segment] = []
        func ensure(_ fileValue: Int, name: String? = nil) -> UInt8? {
            if let s = segs.first(where: { $0.fileValue == fileValue }) { return s.label }
            let used = Set(segs.map(\.label))
            let label: UInt8
            if (1...255).contains(fileValue), !used.contains(UInt8(fileValue)) {
                label = UInt8(fileValue)
            } else if let free = (1...255).lazy.map({ UInt8($0) }).first(where: { !used.contains($0) }) {
                label = free
            } else { return nil }
            segs.append(Segment(name: name ?? "Segment \(fileValue)", color: SegmentPalette.color(Int(label)),
                                label: label, fileValue: fileValue))
            return label
        }
        for (v, n) in CaseLibrary.labelNames() { _ = ensure(v, name: n) }
        // Maps a file's internal labels to the shared ones.
        func toShared(_ map: LabelMap, _ seg: LoadedSegmentation) {
            var lut = [UInt8](repeating: 0, count: 256)
            var identity = true
            for s in seg.segments {
                let g = ensure(s.fileValue) ?? 0
                lut[Int(s.label)] = g
                if g != s.label { identity = false }
            }
            if !identity {
                map.data.withUnsafeMutableBufferPointer { d in
                    for k in 0..<d.count where d[k] != 0 { d[k] = lut[Int(d[k])] }
                }
                map.markAllDirty()
            }
        }
        for l in loaded {
            let p = l.pane
            if let seg = l.segmentation {
                toShared(p.labelMap, seg)
                if let w = seg.warning { showToast(w) }
            }
            if let e = l.earlier, let prog = l.earlierProgress, (0...2).contains(prog.sliceAxis) {
                let map = LabelMap(dims: p.volume.dims, data: e.labels)
                toShared(map, e)
                for s in Set(prog.validatedSlices + prog.editedSlices) { p.labelMap.copySlice(s, axis: prog.sliceAxis, from: map) }
            }
            for (version, v) in l.predictions {
                let map = LabelMap(dims: p.volume.dims, data: v.labels)
                toShared(map, v)
                p.earlierMaps[version] = map
            }
        }
        if segs.isEmpty { _ = ensure(1) }
        segs.sort { $0.fileValue < $1.fileValue }
        segments = segs
        selectedSegmentID = segs.first?.id
        undoStack = []; redoStack = []
        undoCount = 0; redoCount = 0
        stroke = nil
        worldCursor = nil
        panes = newPanes
        primary = 0
        maximized = nil
        layout = newPanes.count > 1 ? .onePlusTwo : .single
        currentCase = caseItem
        for p in newPanes { loadMaps(p) }
        colorsChanged()
    }

    // MARK: - Cases (On My iPad › SegPad Review)

    var cases: [CaseItem] = []
    /// Group chosen in the case list ("" = cases without one, nil = all). Next/previous case stay inside it.
    var groupFilter: String?

    var filteredCases: [CaseItem] {
        guard let g = groupFilter else { return cases }
        return cases.filter { ($0.group ?? "") == g }
    }
    /// The case being edited, when opened from the case list.
    private(set) var currentCase: CaseItem?

    func refreshCases() { cases = CaseLibrary.scan() }

    func openCase(_ c: CaseItem) {
        guard !c.series.isEmpty else { return }
        // Free the previous case's memory first (matters on 3 GB iPads).
        panes = []
        runBusy("Opening \(c.name)…") {
            // One series per plane (the first one found), at most three.
            var picked: [SeriesItem] = []
            for s in c.series where picked.count < 3 {
                if s.plane == nil || !picked.contains(where: { $0.plane == s.plane }) { picked.append(s) }
            }
            var loaded: [LoadedPane] = []
            for (i, s) in picked.enumerated() {
                self.busyMessage = "Opening \(s.plane?.rawValue ?? s.name)…"
                let p = try await self.loadPane(index: i, item: s, imageURL: s.imageURL, segmentationURL: s.predictionURL)
                p.pane.saveURL = s.correctedURL
                loaded.append(p)
            }
            self.install(loaded, caseItem: c)
        }
    }

    var nextCase: CaseItem? {
        let cases = filteredCases
        guard let cur = currentCase, let i = cases.firstIndex(where: { $0.name == cur.name }) else { return nil }
        return cases[(i + 1)...].first { !$0.isDone } ?? cases[(i + 1)...].first
    }

    var previousCase: CaseItem? {
        let cases = filteredCases
        guard let cur = currentCase, let i = cases.firstIndex(where: { $0.name == cur.name }), i > 0 else { return nil }
        return cases[i - 1]
    }

    /// Saves every series, marks the case done, then opens the next case.
    func finishAndNext() {
        guard let c = currentCase, saveAll(force: true) else { return }
        CaseLibrary.setDone(c, true)
        refreshCases()
        if let n = nextCase { openCase(n) } else { closeVolume(); showToast(groupFilter == nil ? "End of the case list" : "End of this group") }
    }

    func openPrevious() {
        guard let p = previousCase, saveAll(force: false) else { return }
        refreshCases()
        openCase(p)
    }

    /// Back to the case list (saves first, so nothing is lost).
    func backToCases() {
        if currentCase != nil { guard saveAll(force: false) else { return } }
        closeVolume()
    }

    func openSegmentation(url: URL) {
        guard let p = panes.first, panes.count == 1 else { open(urls: [url]); return }
        let volume = p.volume
        runBusy("Opening \(url.lastPathComponent)…") {
            let seg = try await Task.detached(priority: .userInitiated) {
                try Loader.loadSegmentation(url, for: volume)
            }.value
            p.labelMap.data = seg.labels
            p.labelMap.markAllDirty()
            self.install([LoadedPane(pane: p, segmentation: seg)], caseItem: nil)
            p.saveURL = url
            p.isDirty = false
            if let vURL = self.volumeURL { self.addRecent(volumeURL: vURL, segmentationURL: url) }
        }
    }

    func openRecent(_ item: RecentItem) {
        guard let v = RecentStore.resolve(item.volumeBookmark) else {
            errorMessage = "That file is no longer available. Please open it again from Files."
            recents.removeAll { $0.id == item.id }
            RecentStore.save(recents)
            return
        }
        open(urls: [v] + (item.segmentationBookmark.flatMap(RecentStore.resolve).map { [$0] } ?? []))
    }

    func closeVolume() {
        panes = []
        segments = []
        selectedSegmentID = nil
        undoStack = []; redoStack = []
        undoCount = 0; redoCount = 0
        stroke = nil
        volumeURL = nil
        currentCase = nil
        worldCursor = nil
        refreshCases()
    }

    private func addRecent(volumeURL: URL, segmentationURL: URL?) {
        guard let vb = RecentStore.bookmark(volumeURL) else { return }
        let item = RecentItem(name: volumeURL.lastPathComponent, volumeBookmark: vb,
                              segmentationBookmark: segmentationURL.flatMap(RecentStore.bookmark),
                              segmentationName: segmentationURL?.lastPathComponent, date: Date())
        recents.removeAll { $0.name == item.name }
        recents.insert(item, at: 0)
        RecentStore.save(recents)
    }

    private func runBusy(_ message: String, _ work: @escaping @MainActor () async throws -> Void) {
        isBusy = true
        busyMessage = message
        Task {
            do { try await work() } catch { self.errorMessage = error.localizedDescription }
            self.isBusy = false
        }
    }

    func showToast(_ text: String) {
        toast = text
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(2.5))
            if !Task.isCancelled { self.toast = nil }
        }
    }

    // MARK: - Segments

    func addSegment() {
        let used = Set(segments.map { $0.label })
        guard let label = (1...255).lazy.map({ UInt8($0) }).first(where: { !used.contains($0) }) else {
            errorMessage = "A segmentation can hold at most 255 segments."
            return
        }
        let fileValue = (segments.map { $0.fileValue }.max() ?? 0) + 1
        let s = Segment(name: "Segment \(fileValue)", color: SegmentPalette.color(Int(label)),
                        label: label, fileValue: fileValue)
        segments.append(s)
        selectedSegmentID = s.id
        colorsChanged()
    }

    func toggleVisibility(_ id: Segment.ID) {
        guard let i = segments.firstIndex(where: { $0.id == id }) else { return }
        segments[i].visible.toggle()
        colorsChanged()
    }

    func setAllVisible(_ visible: Bool) {
        for i in segments.indices { segments[i].visible = visible }
        colorsChanged()
    }

    func setColor(_ id: Segment.ID, _ color: Color) {
        guard let i = segments.firstIndex(where: { $0.id == id }) else { return }
        let c = UIColor(color)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        segments[i].color = SIMD3(Float(r), Float(g), Float(b))
        colorsChanged()
    }

    func selectSegment(offset: Int) {
        guard !segments.isEmpty else { return }
        let i = segments.firstIndex { $0.id == selectedSegmentID } ?? 0
        selectedSegmentID = segments[(i + offset + segments.count) % segments.count].id
    }

    // MARK: - Editing with the Pencil

    private func currentRules(for tool: Tool) -> EditRules? {
        guard let seg = selectedSegment else { return nil }
        return EditRules(label: seg.label, erase: tool == .erase, overwriteOthers: overwriteOthers, intensityRange: nil)
    }

    /// Brush radius for a given Pencil force (0…1, or nil for no pressure).
    func radius(force: CGFloat?) -> Double {
        guard pressureSizing, let f = force else { return brushRadiusMM }
        return brushRadiusMM * (0.25 + 0.75 * Double(min(max(f, 0), 1)))
    }

    func beginStroke(_ i: Int, at q: CGPoint, force: CGFloat?) {
        if let p = pane(i), let v = p.shownVersion { showToast("v\(v) is for checking only: switch to \(p.currentVersion) to edit"); return }
        guard let p = pane(i), let rules = currentRules(for: tool) else {
            if selectedSegment == nil { showToast("Pick a segment first") }
            return
        }
        let m = p.mapping, v = p.volume, lm = p.labelMap
        var s = StrokeState(pane: i, mapping: m, slice: min(max(p.slice, 0), p.depth - 1), tool: tool, rules: rules,
                            last: q, lastRadius: radius(force: force))
        switch tool {
        case .paint, .erase:
            SegmentEditor.stamp(center: q, radiusMM: s.lastRadius, slice: s.slice, sphere: false,
                                mapping: m, volume: v, labels: lm, rules: rules, record: &s.record)
        case .draw:
            s.lasso = [q]
        case .fill:
            let a = Int(floor(q.x)), b = Int(floor(q.y))
            guard a >= 0, b >= 0, a < m.width, b < m.height else { return }
            let seed = m.voxel(a: a, b: b, slice: s.slice)
            let center = v.voxels[v.index(seed.x, seed.y, seed.z)]
            let tol = Float(fillTolerance) * p.windowWidth
            SegmentEditor.floodFill(seed: seed, range: (center - tol)...(center + tol), in3D: false, sliceAxis: m.nAxis,
                                    volume: v, labels: lm, rules: rules, record: &s.record)
        }
        stroke = s
        invalidate(pane: i)
    }

    func continueStroke(at q: CGPoint, force: CGFloat?) {
        guard var s = stroke, let p = pane(s.pane) else { return }
        switch s.tool {
        case .paint, .erase:
            let r = radius(force: force)
            SegmentEditor.stroke(from: s.last, r0: s.lastRadius, to: q, r1: r, slice: s.slice, sphere: false,
                                 mapping: s.mapping, volume: p.volume, labels: p.labelMap, rules: s.rules, record: &s.record)
            s.lastRadius = r
            invalidate(pane: s.pane)
        case .draw:
            if let last = s.lasso.last, hypot(last.x - q.x, last.y - q.y) < 0.25 { return }
            s.lasso.append(q)
        case .fill:
            break
        }
        s.last = q
        stroke = s
    }

    /// The outline being drawn with the Draw tool, in plane coordinates.
    var lassoPoints: [CGPoint] { stroke?.lasso ?? [] }
    var lassoPane: Int? { stroke?.tool == .draw ? stroke?.pane : nil }

    func endStroke() {
        guard var s = stroke, let p = pane(s.pane) else { stroke = nil; return }
        if s.tool == .draw {
            SegmentEditor.fillPolygon(s.lasso, slice: s.slice, mapping: s.mapping, volume: p.volume,
                                      labels: p.labelMap, rules: s.rules, record: &s.record)
        }
        stroke = nil
        commit(UndoStep(pane: s.pane, slice: s.slice, record: s.record))
    }

    func cancelStroke() {
        guard let s = stroke, let p = pane(s.pane) else { stroke = nil; return }
        s.record.apply(to: p.labelMap, undo: true)
        stroke = nil
        invalidate(pane: s.pane)
    }

    func select(tool newTool: Tool) {
        guard newTool != tool else { return }
        if tool != .erase { previousTool = tool }
        tool = newTool
        invalidate()
    }

    /// Apple Pencil double tap: toggle between the eraser and the previous tool.
    func pencilDoubleTap() {
        guard Date().timeIntervalSince(lastPencilTap) > 0.25 else { return }
        lastPencilTap = Date()
        select(tool: tool == .erase ? previousTool : .erase)
        showToast(tool.title)
    }

    // MARK: - Validating slices

    /// Marks the pane's current slice as checked (or unmarks it) and saves the series right away.
    func toggleValidated(_ i: Int) {
        guard let p = pane(i) else { return }
        if let v = p.shownVersion { showToast("v\(v) is for checking only: switch to \(p.currentVersion) to validate"); return }
        let n = p.displaySlice.0
        if p.validated.contains(p.slice) {
            p.validated.remove(p.slice)
            p.isDirty = true
            if save(pane: p) { showToast("\(p.title) slice \(n): validation removed") }
        } else {
            p.validated.insert(p.slice)
            p.isDirty = true
            if save(pane: p) {
                showToast("\(p.title) slice \(n) validated · \(p.validated.count) in this series")
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
        }
    }

    /// Tags the image as too bad to segment (or removes the tag) and saves it right away.
    func toggleUnusable(_ i: Int) {
        guard let p = pane(i), let item = p.item else { return }
        p.unusable.toggle()
        // Unsaved edits go with it; otherwise only the progress file is written.
        if p.isDirty {
            guard save(pane: p) else { p.unusable.toggle(); return }
        } else {
            do { try CaseLibrary.saveProgress(p.progress, to: item.progressURL) } catch {
                p.unusable.toggle()
                errorMessage = "Could not save the tag: \(error.localizedDescription)"
                return
            }
        }
        showToast(p.unusable ? "Image tagged as unusable" : "Unusable tag removed")
        UINotificationFeedbackGenerator().notificationOccurred(p.unusable ? .warning : .success)
    }

    // MARK: - Undo

    private func commit(_ step: UndoStep) {
        invalidate(pane: step.pane)
        guard !step.record.isEmpty, let p = pane(step.pane) else { return }
        undoStack.append(step)
        redoStack.removeAll()
        // Keep undo memory bounded (scaled to the device's RAM).
        var total = undoStack.reduce(0) { $0 + $1.record.byteCost }
        while total > MemoryBudget.undoBytes && undoStack.count > 1 {
            total -= undoStack.removeFirst().record.byteCost
        }
        undoCount = undoStack.count
        redoCount = 0
        if let s = step.slice { p.edited.insert(s) }
        p.isDirty = true
        updateMap(p)
    }

    func undo() {
        guard let step = undoStack.popLast(), let p = pane(step.pane) else { return }
        show(p.id, version: nil)
        step.record.apply(to: p.labelMap, undo: true)
        redoStack.append(step)
        undoCount = undoStack.count; redoCount = redoStack.count
        p.isDirty = true
        if let s = step.slice, p.slice != s { p.slice = s }
        invalidate()
        updateMap(p)
    }

    func redo() {
        guard let step = redoStack.popLast(), let p = pane(step.pane) else { return }
        show(p.id, version: nil)
        step.record.apply(to: p.labelMap, undo: false)
        undoStack.append(step)
        undoCount = undoStack.count; redoCount = redoStack.count
        p.isDirty = true
        if let s = step.slice, p.slice != s { p.slice = s }
        invalidate()
        updateMap(p)
    }

    // MARK: - Saving

    var suggestedFilename: String {
        if let u = panes.first?.saveURL { return u.lastPathComponent }
        return "\(panes.first?.volume.name ?? "image")_seg.nii.gz"
    }

    /// Writes one series: the label map and, for cases, the list of validated slices.
    @discardableResult
    private func save(pane p: SeriesPane) -> Bool {
        guard let url = p.saveURL else { saveAs(); return false }
        guard let data = makeFileData(p, gzip: url.lastPathComponent.lowercased().hasSuffix(".gz")) else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Loader.writeData(data, to: url)
            if let item = p.item { try CaseLibrary.saveProgress(p.progress, to: item.progressURL) }
            if let c = p.maps?.calculator {
                // corrected/<series>_CTh_map.npy, always from the mask that was just written.
                let labels = p.labelMap.data
                let to = url.deletingLastPathComponent().appendingPathComponent(Loader.displayName(url) + "_CTh_map.npy")
                Task.detached(priority: .utility) { try? c.map(labels).npyData.write(to: to, options: .atomic) }
            }
            p.isDirty = false
            return true
        } catch {
            // A file opened from Files may be read-only: fall back to "Save As".
            if p.item == nil { saveAs(); return false }
            errorMessage = "Could not save \(url.lastPathComponent): \(error.localizedDescription)"
            return false
        }
    }

    /// Saves every series that changed (or all of them with `force`). Returns false if a save failed.
    @discardableResult
    func saveAll(force: Bool) -> Bool {
        var ok = true
        for p in panes where force || p.isDirty {
            if p.saveURL == nil { saveAs(); return false }
            ok = save(pane: p) && ok
        }
        return ok
    }

    func save() {
        if saveAll(force: false) {
            showToast(currentCase != nil ? "Saved to corrected/" : "Saved \(suggestedFilename)")
        }
    }

    func saveAs() {
        guard let p = panes.first else { return }
        let name = suggestedFilename
        guard let data = makeFileData(p, gzip: name.lowercased().hasSuffix(".gz")) else { return }
        exportFilename = name
        exportDocument = NiftiExportDocument(data: data)
        showExporter = true
    }

    func exportFinished(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            panes.first?.saveURL = url
            panes.first?.isDirty = false
            showToast("Saved \(url.lastPathComponent)")
            if let v = volumeURL { addRecent(volumeURL: v, segmentationURL: url) }
        case .failure(let error):
            if (error as? CocoaError)?.code != .userCancelled { errorMessage = error.localizedDescription }
        }
        exportDocument = nil
    }

    private func makeFileData(_ p: SeriesPane, gzip: Bool) -> Data? {
        do {
            return try Loader.segmentationFile(labels: p.labelMap, segments: segments, volume: p.volume, gzip: gzip)
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }
}
