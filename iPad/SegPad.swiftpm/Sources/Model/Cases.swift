import Foundation

/// One image to correct, found in the app's own folder (On My iPad › SegPad).
/// Layout (nnU-Net style names are matched automatically):
///   images/<case>_0000.nii.gz   the image
///   pred/<case>.nii.gz          the prediction to correct (optional)
///   corrected/<case>.nii.gz     written by Save; reopened instead of the prediction next time
struct CaseItem: Identifiable, Hashable {
    var id: String { name }
    let name: String
    let imageURL: URL
    let predictionURL: URL?
    let correctedURL: URL
    var isCorrected: Bool

    /// What to load as the segmentation: the saved correction if there is one, else the prediction.
    var segmentationToLoad: URL? { isCorrected ? correctedURL : predictionURL }
}

enum CaseLibrary {
    static var root: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    static var correctedFolder: URL { root.appendingPathComponent("corrected", isDirectory: true) }

    private static let predictionFolders = ["pred", "preds", "prediction", "predictions", "labels", "labelsTr", "seg", "segmentations"]
    private static let skipFolders = Set(["corrected"]).union(predictionFolders)

    static func isNifti(_ u: URL) -> Bool {
        let n = u.lastPathComponent.lowercased()
        return n.hasSuffix(".nii") || n.hasSuffix(".nii.gz")
    }

    /// Case key: file name without extension and without nnU-Net's "_0000" channel suffix.
    static func key(_ u: URL, isImage: Bool) -> String {
        var n = Loader.displayName(u)
        if isImage, let r = n.range(of: #"_\d{4}$"#, options: .regularExpression) { n.removeSubrange(r) }
        return n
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

    static func scan() -> [CaseItem] {
        let fm = FileManager.default
        let root = self.root
        try? fm.createDirectory(at: correctedFolder, withIntermediateDirectories: true)

        // Predictions: every NIfTI in a prediction-like folder.
        var predictions: [String: URL] = [:]
        for folder in subfolders(of: root) where predictionFolders.contains(folder.lastPathComponent.lowercased())
            || predictionFolders.contains(folder.lastPathComponent) {
            for f in niftiFiles(in: folder) { predictions[key(f, isImage: false)] = f }
        }
        var corrected: Set<String> = []
        for f in niftiFiles(in: correctedFolder) { corrected.insert(key(f, isImage: false)) }

        // Images: NIfTI files at the top level and in any other folder.
        var images: [URL] = niftiFiles(in: root)
        for folder in subfolders(of: root) where !skipFolders.contains(folder.lastPathComponent)
            && !skipFolders.contains(folder.lastPathComponent.lowercased()) {
            images += niftiFiles(in: folder)
        }

        var seen = Set<String>()
        var result: [CaseItem] = []
        for img in images {
            let k = key(img, isImage: true)
            // A top-level file that is itself a prediction is not a case.
            if predictions[k] == img || seen.contains(k) { continue }
            seen.insert(k)
            let ext = img.lastPathComponent.lowercased().hasSuffix(".gz") ? ".nii.gz" : ".nii"
            result.append(CaseItem(name: k, imageURL: img, predictionURL: predictions[k],
                                   correctedURL: correctedFolder.appendingPathComponent(k + ext),
                                   isCorrected: corrected.contains(k)))
        }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
