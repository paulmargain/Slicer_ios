import Foundation

/// The anatomical plane a series was acquired in, read from its file name.
enum SeriesPlane: String, Codable, CaseIterable, Comparable {
    /// In display order: the first plane of a case gets the large view.
    case sagittal, axial, coronal

    var orientation: SliceOrientation {
        switch self {
        case .axial: return .axial
        case .coronal: return .coronal
        case .sagittal: return .sagittal
        }
    }

    static func < (a: SeriesPlane, b: SeriesPlane) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }

    /// Matches one "_"-separated token of a file name, such as "Axial", "AX", "COR" or "Sagittal".
    static func match(token t: String) -> SeriesPlane? {
        let l = t.lowercased()
        if ["ax", "axi", "tra", "trans"].contains(l) || l.contains("axial") || l.contains("transvers") { return .axial }
        if ["cor", "coro"].contains(l) || l.contains("coronal") { return .coronal }
        if ["sag", "sagit"].contains(l) || l.contains("sagittal") { return .sagittal }
        return nil
    }
}

/// A prediction and its version: 1 for pred/, N for pred_vN/.
struct PredictionFile: Hashable {
    let version: Int
    let url: URL
}

/// One image series of a case, with its prediction and the corrected files SegPad writes.
struct SeriesItem: Identifiable, Hashable {
    var id: String { name }
    /// File name without extension and without nnU-Net's "_0000" suffix.
    let name: String
    let plane: SeriesPlane?
    let imageURL: URL
    /// All predictions of this series, oldest first. The newest is corrected, the others are for checking only.
    let predictions: [PredictionFile]
    var predictionURL: URL? { predictions.last?.url }
    var earlierPredictions: [PredictionFile] { Array(predictions.dropLast()) }
    /// corrected/<name>.nii.gz: the full label map, written on every Validate.
    let correctedURL: URL
    /// corrected/<name>.json: which slices were validated.
    var progressURL: URL { correctedURL.deletingLastPathComponent().appendingPathComponent(name + ".json") }
    var isCorrected: Bool
    var validatedCount: Int

    /// Such as "v2": written to the progress file, so a correction made on an earlier version is recognised later.
    var predictionVersion: String { "v\(predictions.last?.version ?? 1)" }
}

/// One case to correct: up to three series (axial, coronal, sagittal) of the same knee and visit.
struct CaseItem: Identifiable, Hashable {
    var id: String { name }
    let name: String
    var series: [SeriesItem]
    /// Set when the case was left with "Next case".
    var isDone: Bool
    /// An image of the case was tagged as unusable. Such a case counts as done.
    var isUnusable = false
    /// Folder of the first series' prediction inside pred/ (such as "1_Large_gaps"), or nil when there is none.
    var group: String?

    /// "1_Large_gaps" → "1 Large gaps"; cases without a folder come last.
    static func groupTitle(_ g: String?) -> String { g?.replacingOccurrences(of: "_", with: " ") ?? "No group" }

    var validatedCount: Int { series.reduce(0) { $0 + $1.validatedCount } }
    var doneURL: URL { CaseLibrary.correctedFolder.appendingPathComponent(name + ".case.json") }
}

/// Which slices of a series were checked, saved next to the corrected label map.
/// Slice numbers are 0-based voxel indices along `sliceAxis` (0 = i, 1 = j, 2 = k) of the NIfTI file.
struct SeriesProgress: Codable {
    var series: String
    var plane: String
    var sliceAxis: Int
    var sliceCount: Int
    var validatedSlices: [Int]
    var editedSlices: [Int]
    /// The image itself is too bad to segment: leave the whole series out. Missing = usable.
    var unusable: Bool?
    /// Prediction that the untouched slices come from. Files written before versions existed have none (= v1).
    var base: String?
    var updated: Date
}

struct CaseStatus: Codable {
    var caseName: String
    var done: Bool
    var updated: Date
}

/// Finds cases in the app's own folder (On My iPad › SegPad Review).
/// Layout (nnU-Net style names are matched automatically):
///   images/<series>_0000.nii.gz or images/<series>.nii.gz   the images (any number of planes per case)
///   pred/<series>.nii.gz                                    the prediction to correct (optional)
///   pred/1_Large_gaps/<series>.nii.gz                       same, with the case list sorted by subfolder
///   pred_v2/, pred_v3/, …                                   newer predictions: the newest is corrected, the
///                                                           earlier ones can still be shown for checking
///   corrected/<series>.nii.gz + .json                       written by SegPad
///   labels.json                                             optional segment names (nnU-Net dataset.json works)
/// Series of the same case share the part of the name before the plane word,
/// e.g. MB00030_V7_L_20160809_Water_Axial_FSEfw_s4 → case MB00030_V7_L_20160809.
enum CaseLibrary {
    static var root: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    /// cth/cthmap.bin and cth/<series>/: geometry.bin, maps.json and the maps of the other visits.
    static var thicknessFolder: URL { root.appendingPathComponent("cth", isDirectory: true) }
    static var correctedFolder: URL { root.appendingPathComponent("corrected", isDirectory: true) }

    private static let predictionFolders = ["pred", "preds", "prediction", "predictions", "labels", "labelsTr", "seg", "segmentations"]
    /// "pred_v2" → 2. Nil for any other folder; pred/ is version 1.
    private static func newerVersion(folder: String) -> Int? {
        guard folder.hasPrefix("pred_v"), let n = Int(folder.dropFirst(6)), n > 1 else { return nil }
        return n
    }
    private static let skipFolders = Set(["corrected"]).union(predictionFolders)
    /// Contrast words dropped from the end of a case name ("..._Water_Axial_..." → "...").
    private static let contrastWords: Set<String> = ["water", "fat", "inphase", "outphase", "in", "out", "wat", "hr", "pd", "t1", "t2", "fs", "stir", "dixon"]

    static func isNifti(_ u: URL) -> Bool {
        let n = u.lastPathComponent.lowercased()
        return n.hasSuffix(".nii") || n.hasSuffix(".nii.gz")
    }

    /// Series key: file name without extension and without nnU-Net's "_0000" channel suffix.
    static func key(_ u: URL, isImage: Bool) -> String {
        var n = Loader.displayName(u)
        if isImage, let r = n.range(of: #"_\d{4}$"#, options: .regularExpression) { n.removeSubrange(r) }
        return n
    }

    /// Case name and plane of a series name.
    static func caseKey(series n: String) -> (name: String, plane: SeriesPlane?) {
        let tokens = n.split(separator: "_").map(String.init)
        for (i, t) in tokens.enumerated() where i > 0 {
            guard let p = SeriesPlane.match(token: t) else { continue }
            var pre = Array(tokens[..<i])
            while pre.count > 1, let last = pre.last, contrastWords.contains(last.lowercased()) { pre.removeLast() }
            return (pre.joined(separator: "_"), p)
        }
        return (n, nil)
    }

    private static func niftiFiles(in dir: URL) -> [URL] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey],
                                                      options: [.skipsHiddenFiles]) else { return [] }
        return items.filter(isNifti)
    }

    private static func subfolders(of dir: URL) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey],
                                                                  options: [.skipsHiddenFiles])) ?? []
        return items.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }

    static func loadProgress(_ url: URL) -> SeriesProgress? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(SeriesProgress.self, from: d)
    }

    static func saveProgress(_ p: SeriesProgress, to url: URL) throws {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try enc.encode(p).write(to: url, options: .atomic)
    }

    static func setDone(_ c: CaseItem, _ done: Bool) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(at: correctedFolder, withIntermediateDirectories: true)
        try? enc.encode(CaseStatus(caseName: c.name, done: done, updated: Date())).write(to: c.doneURL, options: .atomic)
    }

    private static func isDone(_ url: URL) -> Bool {
        guard let d = try? Data(contentsOf: url) else { return false }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode(CaseStatus.self, from: d))?.done ?? false
    }

    /// Segment names: labels.json in the app folder, either {"1": "femur os", …} or an nnU-Net dataset.json.
    static func labelNames() -> [(value: Int, name: String)] {
        guard let d = try? Data(contentsOf: root.appendingPathComponent("labels.json")),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [] }
        var out: [(Int, String)] = []
        if let labels = obj["labels"] as? [String: Any] {
            for (name, v) in labels {
                guard let n = (v as? Int) ?? (v as? [Int])?.first else { continue }
                let lower = name.lowercased()
                if n == 0 || lower == "background" || lower == "ignore" { continue }
                out.append((n, name))
            }
        } else {
            for (k, v) in obj {
                if let n = Int(k), n != 0, let name = v as? String { out.append((n, name)) }
            }
        }
        return out.sorted { $0.0 < $1.0 }
    }

    static func scan() -> [CaseItem] {
        let fm = FileManager.default
        let root = self.root
        try? fm.createDirectory(at: correctedFolder, withIntermediateDirectories: true)

        // Predictions: every NIfTI in a prediction-like folder.
        var predictions: [String: URL] = [:]
        for folder in subfolders(of: root) where predictionFolders.contains(folder.lastPathComponent.lowercased())
            || predictionFolders.contains(folder.lastPathComponent) {
            for f in niftiFiles(in: folder) { predictions[key(f, isImage: false)] = f }
            for sub in subfolders(of: folder) {
                for f in niftiFiles(in: sub) { predictions[key(f, isImage: false)] = f }
            }
        }
        // Newer predictions, by series and version.
        var newer: [String: [Int: URL]] = [:]
        for folder in subfolders(of: root) {
            guard let version = newerVersion(folder: folder.lastPathComponent) else { continue }
            for dir in [folder] + subfolders(of: folder) {
                for f in niftiFiles(in: dir) { newer[key(f, isImage: false), default: [:]][version] = f }
            }
        }
        var corrected: Set<String> = []
        for f in niftiFiles(in: correctedFolder) { corrected.insert(key(f, isImage: false)) }

        // Images: NIfTI files at the top level and in any other folder (and one level below).
        var images: [URL] = niftiFiles(in: root)
        for folder in subfolders(of: root) where !skipFolders.contains(folder.lastPathComponent)
            && !skipFolders.contains(folder.lastPathComponent.lowercased())
            && newerVersion(folder: folder.lastPathComponent) == nil {
            images += niftiFiles(in: folder)
            for sub in subfolders(of: folder) { images += niftiFiles(in: sub) }
        }

        var seen = Set<String>()
        var byCase: [String: [SeriesItem]] = [:]
        for img in images {
            let k = key(img, isImage: true)
            // A top-level file that is itself a prediction is not a case.
            if predictions[k] == img || seen.contains(k) { continue }
            seen.insert(k)
            let ext = img.lastPathComponent.lowercased().hasSuffix(".gz") ? ".nii.gz" : ".nii"
            let (caseName, plane) = caseKey(series: k)
            var versions = newer[k] ?? [:]
            versions[1] = predictions[k]
            var item = SeriesItem(name: k, plane: plane, imageURL: img,
                                  predictions: versions.sorted { $0.key < $1.key }.map { PredictionFile(version: $0.key, url: $0.value) },
                                  correctedURL: correctedFolder.appendingPathComponent(k + ext),
                                  isCorrected: corrected.contains(k), validatedCount: 0)
            item.validatedCount = loadProgress(item.progressURL)?.validatedSlices.count ?? 0
            byCase[caseName, default: []].append(item)
        }

        return byCase.map { name, series in
            let sorted = series.sorted {
                switch ($0.plane, $1.plane) {
                case let (a?, b?) where a != b: return a < b
                case (_?, nil): return true
                case (nil, _?): return false
                default: return $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }
            }
            var c = CaseItem(name: name, series: sorted, isDone: false)
            c.isUnusable = sorted.contains { loadProgress($0.progressURL)?.unusable == true }
            c.isDone = isDone(c.doneURL) || c.isUnusable
            // The groups are those of pred/, also when newer predictions have none.
            if let folder = sorted.lazy.compactMap({ $0.predictions.first { $0.version == 1 }?.url }).first?.deletingLastPathComponent().lastPathComponent,
               !predictionFolders.contains(folder), !predictionFolders.contains(folder.lowercased()) { c.group = folder }
            return c
        }
        .sorted {
            if $0.group != $1.group {
                guard let a = $0.group else { return false }
                guard let b = $1.group else { return true }
                return a.localizedStandardCompare(b) == .orderedAscending
            }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}
