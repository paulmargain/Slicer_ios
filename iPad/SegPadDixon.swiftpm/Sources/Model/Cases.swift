import Foundation

/// The anatomical plane a series was acquired in, read from its file name.
enum SeriesPlane: String, Codable, CaseIterable, Comparable {
    case axial, coronal, sagittal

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
    /// Only the Dixon series is segmented and validated; the others are shown for reference.
    let isDixon: Bool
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

    var title: String {
        if isDixon { return "Dixon sagittal" }
        return plane?.rawValue.capitalized ?? name
    }

    /// Such as "v3": written to the progress file, so a correction made on an earlier version is recognised later.
    var predictionVersion: String { "v\(predictions.last?.version ?? 1)" }
}

/// One knee to correct: the Dixon series plus the axial, coronal and sagittal series of the same visit.
struct CaseItem: Identifiable, Hashable {
    var id: String { name }
    let name: String
    var series: [SeriesItem]
    /// Set when the case was left with "Next case".
    var isDone: Bool
    /// Folder of the prediction inside pred/ (such as "KL_2"), or nil when there is none.
    var group: String?

    /// "KL_2" → "KL 2"; cases without a KL folder come last.
    static func groupTitle(_ g: String?) -> String { g?.replacingOccurrences(of: "_", with: " ") ?? "No KL folder" }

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
    /// Prediction that the untouched slices come from. Files written before v2 existed have none (= v1).
    var base: String?
    var updated: Date
}

struct CaseStatus: Codable {
    var caseName: String
    var done: Bool
    var updated: Date
}

/// Finds cases in the app's own folder (On My iPad › SegPad Dixon).
/// Layout (nnU-Net style names are matched automatically):
///   images/<case>_3_POINT_DIXON_0000.nii.gz                 the Dixon image to segment (sagittal)
///   context/<case>_AXIAL_…, _SAG_…, _HR_COR_….nii.gz        other series of the same knee, view only
///   pred/<series>.nii.gz                                    the prediction to correct (optional)
///   pred_v2/, pred_v3/, …                                   newer predictions: the newest is corrected, the
///                                                           earlier ones can still be shown for checking
///   corrected/<series>.nii.gz + .json                       written by SegPad
///   labels.json                                             optional segment names (nnU-Net dataset.json works)
/// Series of the same case share the part of the name before the plane or Dixon words,
/// e.g. MB00065_V0_R_3_POINT_DIXON and MB00065_V0_R_HR_COR_STIR → case MB00065_V0_R.
enum CaseLibrary {
    static var root: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    static var correctedFolder: URL { root.appendingPathComponent("corrected", isDirectory: true) }

    private static let predictionFolders = ["pred", "preds", "prediction", "predictions", "labels", "labelsTr", "seg", "segmentations"]
    private static let skipFolders = Set(["corrected"]).union(predictionFolders)
    /// "pred_v3" → 3. Nil for any other folder; pred/ is version 1.
    static func newerVersion(folder: String) -> Int? {
        guard folder.hasPrefix("pred_v"), let n = Int(folder.dropFirst(6)), n > 1 else { return nil }
        return n
    }
    /// Contrast words dropped from the end of a case name ("..._Water_Axial_..." → "...").
    private static let contrastWords: Set<String> = ["water", "fat", "inphase", "outphase", "in", "out", "wat", "hr", "pd", "t1", "t2", "fs", "stir", "dixon", "3", "point"]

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

    /// "DIXON", or "DIXONa" as dcm2niix names some of them.
    private static func isDixonToken(_ t: String) -> Bool { t.lowercased().hasPrefix("dixon") }

    /// Case name and plane of a series name. Dixon series are always corrected in the sagittal plane.
    static func caseKey(series n: String) -> (name: String, plane: SeriesPlane?, isDixon: Bool) {
        let tokens = n.split(separator: "_").map(String.init)
        let dixon = tokens.contains(where: isDixonToken)
        for (i, t) in tokens.enumerated() where i > 0 {
            guard let p = dixon ? (isDixonToken(t) ? .sagittal : nil) : SeriesPlane.match(token: t) else { continue }
            var pre = Array(tokens[..<i])
            while pre.count > 1, let last = pre.last, contrastWords.contains(last.lowercased()) { pre.removeLast() }
            return (pre.joined(separator: "_"), p, dixon)
        }
        return (n, nil, false)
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
        for folder in subfolders(of: root) where newerVersion(folder: folder.lastPathComponent) == nil
            && !skipFolders.contains(folder.lastPathComponent)
            && !skipFolders.contains(folder.lastPathComponent.lowercased()) {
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
            let (caseName, plane, isDixon) = caseKey(series: k)
            var versions = newer[k] ?? [:]
            versions[1] = predictions[k]
            var item = SeriesItem(name: k, plane: plane, isDixon: isDixon, imageURL: img,
                                  predictions: versions.sorted { $0.key < $1.key }.map { PredictionFile(version: $0.key, url: $0.value) },
                                  correctedURL: correctedFolder.appendingPathComponent(k + ext),
                                  isCorrected: corrected.contains(k), validatedCount: 0)
            if isDixon { item.validatedCount = loadProgress(item.progressURL)?.validatedSlices.count ?? 0 }
            byCase[caseName, default: []].append(item)
        }

        // A knee without a Dixon has nothing to correct.
        return byCase.filter { $0.value.contains(where: \.isDixon) }.map { name, series in
            let sorted = series.sorted {
                if $0.isDixon != $1.isDixon { return $0.isDixon }
                switch ($0.plane, $1.plane) {
                case let (a?, b?) where a != b: return a < b
                case (_?, nil): return true
                case (nil, _?): return false
                default: return $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }
            }
            var c = CaseItem(name: name, series: sorted, isDone: false)
            c.isDone = isDone(c.doneURL)
            // The KL folders are those of pred/, also when newer predictions have none.
            if let dixon = sorted.first(where: \.isDixon),
               let folder = dixon.predictions.first?.url.deletingLastPathComponent().lastPathComponent,
               newerVersion(folder: folder) == nil, !predictionFolders.contains(folder) { c.group = folder }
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
