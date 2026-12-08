import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum Tool: String, CaseIterable, Identifiable {
    case paint, draw, erase, fill, threshold

    var id: String { rawValue }

    var title: String {
        switch self {
        case .paint: return "Paint"
        case .draw: return "Draw"
        case .erase: return "Erase"
        case .fill: return "Fill"
        case .threshold: return "Threshold"
        }
    }

    var systemImage: String {
        switch self {
        case .paint: return "paintbrush.pointed.fill"
        case .draw: return "lasso"
        case .erase: return "eraser.fill"
        case .fill: return "drop.fill"
        case .threshold: return "slider.horizontal.below.square.filled.and.square"
        }
    }

    var hint: String {
        switch self {
        case .paint: return "Pencil paints. Press harder for a bigger brush."
        case .draw: return "Trace an outline with the Pencil; lifting fills it."
        case .erase: return "Pencil erases the selected segment."
        case .fill: return "Tap with the Pencil to fill a connected region of similar intensity."
        case .threshold: return "Pick a range, then Apply. The Pencil paints only inside the range."
        }
    }
}

enum ViewLayout: String, CaseIterable, Identifiable {
    case onePlusTwo, threeColumns, single

    var id: String { rawValue }

    var title: String {
        switch self {
        case .onePlusTwo: return "1 + 2"
        case .threeColumns: return "3 side by side"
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

struct WindowPreset: Identifiable, Hashable {
    var id: String { name }
    var name: String
    var window: Float
    var level: Float

    static let ct: [WindowPreset] = [
        WindowPreset(name: "Soft tissue", window: 400, level: 40),
        WindowPreset(name: "Abdomen", window: 350, level: 50),
        WindowPreset(name: "Liver", window: 160, level: 60),
        WindowPreset(name: "Brain", window: 80, level: 40),
        WindowPreset(name: "Lung", window: 1500, level: -600),
        WindowPreset(name: "Bone", window: 1800, level: 400)
    ]
}

/// Everything the app shows and edits. SwiftUI observes the simple values;
/// the slice views read the rest directly when they draw.
@MainActor
@Observable
final class AppState {
    // Data
    private(set) var volume: ImageVolume?
    var segments: [Segment] = []
    var selectedSegmentID: Segment.ID?
    @ObservationIgnored private(set) var labelMap: LabelMap?

    // Display
    var windowWidth: Float = 400
    var windowLevel: Float = 40
    var cursor = SIMD3<Int>(0, 0, 0)
    var layout: ViewLayout = .onePlusTwo
    var primary: SliceOrientation = .axial
    var maximized: SliceOrientation?
    var showCrosshair = true
    var smoothImage = true
    var showOutline = true
    var fillOpacity: Float = 0.45
    var showPanel = true
    var isAdjustingWindow = false

    // Tools
    private(set) var tool: Tool = .paint
    @ObservationIgnored private var previousTool: Tool = .paint
    var brushRadiusMM: Double = 4
    var pressureSizing = true
    var sphereBrush = false
    var overwriteOthers = true
    var useRangeAsMask = false
    var thresholdLow: Float = 0
    var thresholdHigh: Float = 1
    var fillTolerance: Double = 0.12
    var fill3D = false
    var fingerDraws = false

    // Status
    var isBusy = false
    var busyMessage = ""
    var errorMessage: String?
    var toast: String?
    private(set) var isDirty = false
    private(set) var undoCount = 0
    private(set) var redoCount = 0
    var recents: [RecentItem] = RecentStore.load()
    private(set) var segmentationURL: URL?
    @ObservationIgnored private var volumeURL: URL?

    // Export
    var showExporter = false
    var exportDocument: NiftiExportDocument?
    var exportFilename = "segmentation.nii.gz"

    // Rendering
    let renderer: SliceRenderer? = SliceRenderer()
    @ObservationIgnored private(set) var mappings: [SliceOrientation: SliceMapping] = [:]
    @ObservationIgnored private var viewports: [SliceOrientation: Viewport] =
        Dictionary(uniqueKeysWithValues: SliceOrientation.allCases.map { ($0, Viewport()) })
    private let views = NSHashTable<SliceMTKView>.weakObjects()
    @ObservationIgnored private var colorsDirty = true

    // Editing
    @ObservationIgnored private var undoStack: [EditRecord] = []
    @ObservationIgnored private var redoStack: [EditRecord] = []
    @ObservationIgnored private var stroke: StrokeState?
    @ObservationIgnored private var lastPencilTap = Date.distantPast
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    private struct StrokeState {
        var orientation: SliceOrientation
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
    var hasVolume: Bool { volume != nil }
    var canUndo: Bool { undoCount > 0 }
    var canRedo: Bool { redoCount > 0 }

    // MARK: - Views & rendering

    func register(_ view: SliceMTKView) { views.add(view) }

    func invalidate() {
        for v in views.allObjects { v.setNeedsDisplay() }
    }

    func mapping(for o: SliceOrientation) -> SliceMapping? { mappings[o] }
    func viewport(for o: SliceOrientation) -> Viewport { viewports[o]! }

    func render(_ view: SliceMTKView) {
        guard let r = renderer, let m = mappings[view.orientation] else { return }
        if let lm = labelMap { r.syncLabels(lm) }
        if colorsDirty { r.updateColors(segments); colorsDirty = false }
        let rect = viewports[view.orientation]!.imageRect(in: view.bounds.size, mapping: m)
        let thresholdPreview: ClosedRange<Float>? =
            (tool == .threshold || (useRangeAsMask && tool != .erase)) ? min(thresholdLow, thresholdHigh)...max(thresholdLow, thresholdHigh) : nil
        r.draw(in: view, .init(mapping: m, slice: clampedSlice(m), imageRect: rect,
                               windowLow: windowLevel - windowWidth / 2, windowHigh: windowLevel + windowWidth / 2,
                               fillOpacity: fillOpacity, outline: showOutline, linear: smoothImage,
                               threshold: thresholdPreview))
    }

    private func clampedSlice(_ m: SliceMapping) -> Int { min(max(cursor[m.nAxis], 0), m.depth - 1) }

    func slice(for o: SliceOrientation) -> Int {
        guard let m = mappings[o] else { return 0 }
        return clampedSlice(m)
    }

    /// Slice number shown to the user, counting from the inferior/posterior/right side.
    func displaySlice(for o: SliceOrientation) -> (Int, Int) {
        guard let m = mappings[o] else { return (0, 0) }
        let s = clampedSlice(m)
        return (m.nSign > 0 ? s + 1 : m.depth - s, m.depth)
    }

    func colorsChanged() {
        colorsDirty = true
        invalidate()
    }

    // MARK: - Navigation

    /// Positive steps move toward Superior / Anterior / Left-to-Right (+ world direction).
    func scroll(_ o: SliceOrientation, by steps: Int) {
        guard let m = mappings[o], steps != 0 else { return }
        var c = cursor
        c[m.nAxis] = min(max(c[m.nAxis] + steps * m.nSign, 0), m.depth - 1)
        if c != cursor { cursor = c; invalidate() }
    }

    /// Jumps to a fraction (0 = first, 1 = last) of the slice range, in display order.
    func jump(_ o: SliceOrientation, toFraction f: Double) {
        guard let m = mappings[o] else { return }
        let n = Int((min(max(f, 0), 1) * Double(m.depth - 1)).rounded())
        var c = cursor
        c[m.nAxis] = m.nSign > 0 ? n : m.depth - 1 - n
        if c != cursor { cursor = c; invalidate() }
    }

    func setCursor(_ o: SliceOrientation, plane p: CGPoint) {
        guard let m = mappings[o] else { return }
        let a = min(max(Int(floor(p.x)), 0), m.width - 1), b = min(max(Int(floor(p.y)), 0), m.height - 1)
        cursor = m.voxel(a: a, b: b, slice: clampedSlice(m))
        invalidate()
    }

    func setWindow(width: Float, level: Float) {
        windowWidth = max(width, 1e-3)
        windowLevel = level
        invalidate()
    }

    func applyPreset(_ p: WindowPreset) { setWindow(width: p.window, level: p.level) }

    func autoWindow() {
        guard let v = volume else { return }
        setWindow(width: v.autoWindow, level: v.autoLevel)
    }

    func fullRangeWindow() {
        guard let v = volume else { return }
        setWindow(width: v.maxValue - v.minValue, level: (v.maxValue + v.minValue) / 2)
    }

    var windowSensitivity: Float {
        guard let v = volume else { return 1 }
        return max(v.maxValue - v.minValue, 1) / 900
    }

    func toggleMaximize(_ o: SliceOrientation) {
        withAnimation(.snappy(duration: 0.25)) {
            maximized = (maximized == o) ? nil : o
        }
    }

    func resetViews() {
        for v in viewports.values { v.reset() }
        invalidate()
    }

    // MARK: - Loading

    func open(urls: [URL]) {
        guard !urls.isEmpty else { return }
        let (volumeURL, segURL) = Loader.splitVolumeAndSegmentation(urls)
        load(volumeURL: volumeURL, segmentationURL: segURL)
    }

    func load(volumeURL: URL, segmentationURL segURL: URL?, saveTo: URL? = nil, caseName: String? = nil) {
        runBusy("Opening \(volumeURL.lastPathComponent)…") {
            let volume = try await Task.detached(priority: .userInitiated) {
                try Loader.loadVolume(volumeURL)
            }.value
            var seg: LoadedSegmentation?
            if let segURL {
                seg = try await Task.detached(priority: .userInitiated) {
                    try Loader.loadSegmentation(segURL, for: volume)
                }.value
            }
            try self.install(volume: volume, url: volumeURL)
            if let seg { self.install(segmentation: seg) }
            if let saveTo {
                self.segmentationURL = saveTo
                self.currentCase = caseName
            } else {
                self.addRecent(volumeURL: volumeURL, segmentationURL: segURL)
            }
        }
    }

    // MARK: - Cases (On My iPad › SegPad)

    var cases: [CaseItem] = []
    /// Name of the case being edited, when opened from the case list.
    private(set) var currentCase: String?

    func refreshCases() { cases = CaseLibrary.scan() }

    func openCase(_ c: CaseItem) {
        load(volumeURL: c.imageURL, segmentationURL: c.segmentationToLoad, saveTo: c.correctedURL, caseName: c.name)
    }

    var nextCase: CaseItem? {
        guard let cur = currentCase, let i = cases.firstIndex(where: { $0.name == cur }) else { return nil }
        return cases[(i + 1)...].first { !$0.isCorrected } ?? cases[(i + 1)...].first
    }

    /// Saves, then opens the next case. One tap per case.
    func saveAndNext() {
        guard save() else { return }
        refreshCases()
        if let n = nextCase { openCase(n) } else { closeVolume(); showToast("All cases done") }
    }

    /// Back to the case list.
    func backToCases() { closeVolume() }

    func openSegmentation(url: URL) {
        guard let volume else { open(urls: [url]); return }
        runBusy("Opening \(url.lastPathComponent)…") {
            let seg = try await Task.detached(priority: .userInitiated) {
                try Loader.loadSegmentation(url, for: volume)
            }.value
            self.install(segmentation: seg)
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
        load(volumeURL: v, segmentationURL: item.segmentationBookmark.flatMap(RecentStore.resolve))
    }

    func closeVolume() {
        volume = nil
        labelMap = nil
        segments = []
        selectedSegmentID = nil
        mappings = [:]
        undoStack = []; redoStack = []
        undoCount = 0; redoCount = 0
        isDirty = false
        segmentationURL = nil
        volumeURL = nil
        currentCase = nil
        refreshCases()
    }

    private func install(volume v: ImageVolume, url: URL) throws {
        currentCase = nil
        guard let r = renderer else {
            throw NiftiError.geometryMismatch("Metal is not available on this device.")
        }
        try r.load(volume: v)
        volume = v
        volumeURL = url
        mappings = Dictionary(uniqueKeysWithValues: SliceOrientation.allCases.map { ($0, SliceMapping(orientation: $0, volume: v)) })
        cursor = v.dims / 2
        for vp in viewports.values { vp.reset() }
        setWindow(width: v.autoWindow, level: v.autoLevel)
        let range = Self.defaultThreshold(v)
        thresholdLow = range.lowerBound
        thresholdHigh = range.upperBound
        labelMap = LabelMap(dims: v.dims)
        segments = []
        segmentationURL = nil
        addSegment()
        undoStack = []; redoStack = []
        undoCount = 0; redoCount = 0
        isDirty = false
        colorsDirty = true
        invalidate()
    }

    private func install(segmentation s: LoadedSegmentation) {
        guard let v = volume else { return }
        labelMap = LabelMap(dims: v.dims, data: s.labels)
        segments = s.segments.map { item in
            Segment(name: "Segment \(item.fileValue)", color: SegmentPalette.color(Int(item.label)),
                    label: item.label, fileValue: item.fileValue)
        }
        if segments.isEmpty { addSegment() }
        selectedSegmentID = segments.first?.id
        segmentationURL = s.url
        undoStack = []; redoStack = []
        undoCount = 0; redoCount = 0
        isDirty = false
        colorsDirty = true
        if let w = s.warning { showToast(w) }
        invalidate()
    }

    private static func defaultThreshold(_ v: ImageVolume) -> ClosedRange<Float> {
        if v.isProbablyCT { return 150...3000 }
        let lo = v.autoLevel, hi = v.autoLevel + v.autoWindow / 2
        return lo...max(hi, lo + 1)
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
        let s = Segment(name: "Segment \(segments.count + 1)", color: SegmentPalette.color(segments.count + 1),
                        label: label, fileValue: fileValue)
        segments.append(s)
        selectedSegmentID = s.id
        colorsChanged()
    }

    func deleteSegment(_ id: Segment.ID) {
        guard let idx = segments.firstIndex(where: { $0.id == id }), let lm = labelMap else { return }
        let label = segments[idx].label
        var rec = EditRecord()
        SegmentEditor.clear(label: label, labels: lm, record: &rec)
        segments.remove(at: idx)
        // Old undo steps may refer to this label: they can no longer be undone safely.
        undoStack = []; redoStack = []
        undoCount = 0; redoCount = 0
        if segments.isEmpty { addSegment() }
        if selectedSegmentID == id { selectedSegmentID = segments.first?.id }
        isDirty = true
        colorsChanged()
    }

    func toggleVisibility(_ id: Segment.ID) {
        guard let i = segments.firstIndex(where: { $0.id == id }) else { return }
        segments[i].visible.toggle()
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
        let range: ClosedRange<Float>? = (tool == .threshold || useRangeAsMask)
            ? min(thresholdLow, thresholdHigh)...max(thresholdLow, thresholdHigh) : nil
        return EditRules(label: seg.label, erase: tool == .erase, overwriteOthers: overwriteOthers,
                         intensityRange: tool == .erase ? nil : range)
    }

    /// Brush radius for a given Pencil force (0…1, or nil for no pressure).
    func radius(force: CGFloat?) -> Double {
        guard pressureSizing, let f = force else { return brushRadiusMM }
        return brushRadiusMM * (0.25 + 0.75 * Double(min(max(f, 0), 1)))
    }

    func beginStroke(_ o: SliceOrientation, at p: CGPoint, force: CGFloat?) {
        guard let m = mappings[o], let v = volume, let lm = labelMap, let rules = currentRules(for: tool) else {
            if selectedSegment == nil { showToast("Add a segment first") }
            return
        }
        var s = StrokeState(orientation: o, mapping: m, slice: clampedSlice(m), tool: tool, rules: rules,
                            last: p, lastRadius: radius(force: force))
        switch tool {
        case .paint, .erase, .threshold:
            SegmentEditor.stamp(center: p, radiusMM: s.lastRadius, slice: s.slice, sphere: sphereBrush,
                                mapping: m, volume: v, labels: lm, rules: rules, record: &s.record)
        case .draw:
            s.lasso = [p]
        case .fill:
            let a = Int(floor(p.x)), b = Int(floor(p.y))
            guard a >= 0, b >= 0, a < m.width, b < m.height else { return }
            let seed = m.voxel(a: a, b: b, slice: s.slice)
            let range: ClosedRange<Float>
            if useRangeAsMask {
                range = min(thresholdLow, thresholdHigh)...max(thresholdLow, thresholdHigh)
            } else {
                let center = v.voxels[v.index(seed.x, seed.y, seed.z)]
                let tol = Float(fillTolerance) * windowWidth
                range = (center - tol)...(center + tol)
            }
            SegmentEditor.floodFill(seed: seed, range: range, in3D: fill3D, sliceAxis: m.nAxis,
                                    volume: v, labels: lm, rules: rules, record: &s.record)
        }
        stroke = s
        invalidate()
    }

    func continueStroke(at p: CGPoint, force: CGFloat?) {
        guard var s = stroke, let v = volume, let lm = labelMap else { return }
        switch s.tool {
        case .paint, .erase, .threshold:
            let r = radius(force: force)
            SegmentEditor.stroke(from: s.last, r0: s.lastRadius, to: p, r1: r, slice: s.slice, sphere: sphereBrush,
                                 mapping: s.mapping, volume: v, labels: lm, rules: s.rules, record: &s.record)
            s.lastRadius = r
            invalidate()
        case .draw:
            if let last = s.lasso.last, hypot(last.x - p.x, last.y - p.y) < 0.25 { return }
            s.lasso.append(p)
        case .fill:
            break
        }
        s.last = p
        stroke = s
    }

    /// The outline being drawn with the Draw tool, in plane coordinates.
    var lassoPoints: [CGPoint] { stroke?.lasso ?? [] }
    var lassoOrientation: SliceOrientation? { stroke?.tool == .draw ? stroke?.orientation : nil }

    func endStroke() {
        guard var s = stroke, let v = volume, let lm = labelMap else { stroke = nil; return }
        if s.tool == .draw {
            SegmentEditor.fillPolygon(s.lasso, slice: s.slice, mapping: s.mapping, volume: v,
                                      labels: lm, rules: s.rules, record: &s.record)
        }
        stroke = nil
        commit(s.record)
    }

    func cancelStroke() {
        guard let s = stroke, let lm = labelMap else { stroke = nil; return }
        s.record.apply(to: lm, undo: true)
        stroke = nil
        invalidate()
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

    // MARK: - Whole-volume effects

    func applyThreshold() {
        guard let v = volume, let lm = labelMap, let rules = currentRules(for: .paint) else { return }
        let range = min(thresholdLow, thresholdHigh)...max(thresholdLow, thresholdHigh)
        var rec = EditRecord()
        SegmentEditor.threshold(range: range, volume: v, labels: lm, rules: rules, record: &rec)
        commit(rec)
    }

    func keepLargestIsland() {
        guard let lm = labelMap, let seg = selectedSegment else { return }
        var rec = EditRecord()
        SegmentEditor.keepLargestIsland(label: seg.label, labels: lm, record: &rec)
        commit(rec)
        if rec.isEmpty { showToast("Already a single island") }
    }

    func clearSelectedSegment() {
        guard let lm = labelMap, let seg = selectedSegment else { return }
        var rec = EditRecord()
        SegmentEditor.clear(label: seg.label, labels: lm, record: &rec)
        commit(rec)
    }

    func useCursorIntensityForThreshold() {
        guard let v = volume else { return }
        let c = v.voxels[v.index(cursor.x, cursor.y, cursor.z)]
        let half = max(windowWidth * 0.1, 1e-3)
        thresholdLow = c - half
        thresholdHigh = c + half
        invalidate()
    }

    // MARK: - Undo

    private func commit(_ rec: EditRecord) {
        invalidate()
        guard !rec.isEmpty else { return }
        undoStack.append(rec)
        redoStack.removeAll()
        // Keep undo memory bounded (scaled to the device's RAM).
        var total = undoStack.reduce(0) { $0 + $1.byteCost }
        while total > MemoryBudget.undoBytes && undoStack.count > 1 {
            total -= undoStack.removeFirst().byteCost
        }
        undoCount = undoStack.count
        redoCount = 0
        isDirty = true
    }

    func undo() {
        guard let lm = labelMap, let rec = undoStack.popLast() else { return }
        rec.apply(to: lm, undo: true)
        redoStack.append(rec)
        undoCount = undoStack.count; redoCount = redoStack.count
        isDirty = true
        invalidate()
    }

    func redo() {
        guard let lm = labelMap, let rec = redoStack.popLast() else { return }
        rec.apply(to: lm, undo: false)
        undoStack.append(rec)
        undoCount = undoStack.count; redoCount = redoStack.count
        isDirty = true
        invalidate()
    }

    // MARK: - Saving

    var suggestedFilename: String {
        if let u = segmentationURL { return u.lastPathComponent }
        return "\(volume?.name ?? "image")_seg.nii.gz"
    }

    /// Saves over the segmentation file that was opened (or last saved); otherwise asks where to save.
    @discardableResult
    func save() -> Bool {
        guard let url = segmentationURL else { saveAs(); return false }
        guard let data = makeFileData(gzip: url.lastPathComponent.lowercased().hasSuffix(".gz")) else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Loader.writeData(data, to: url)
            isDirty = false
            showToast(currentCase != nil ? "Saved to corrected/\(url.lastPathComponent)" : "Saved \(url.lastPathComponent)")
            return true
        } catch {
            if currentCase != nil {
                errorMessage = "Could not save: \(error.localizedDescription)"
                return false
            }
            // The original location may be read-only: fall back to "Save As".
            saveAs()
            return false
        }
    }

    func saveAs() {
        let name = suggestedFilename
        guard let data = makeFileData(gzip: name.lowercased().hasSuffix(".gz")) else { return }
        exportFilename = name
        exportDocument = NiftiExportDocument(data: data)
        showExporter = true
    }

    func exportFinished(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            segmentationURL = url
            isDirty = false
            showToast("Saved \(url.lastPathComponent)")
            if let v = volumeURL { addRecent(volumeURL: v, segmentationURL: url) }
        case .failure(let error):
            if (error as? CocoaError)?.code != .userCancelled { errorMessage = error.localizedDescription }
        }
        exportDocument = nil
    }

    private func makeFileData(gzip: Bool) -> Data? {
        guard let v = volume, let lm = labelMap else { return nil }
        do {
            return try Loader.segmentationFile(labels: lm, segments: segments, volume: v, gzip: gzip)
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }
}
