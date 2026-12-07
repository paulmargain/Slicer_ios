import Foundation
import SwiftUI
import UniformTypeIdentifiers
import Accelerate
import os

/// Keeps big volumes from getting the app killed on iPads with less RAM
/// (e.g. 3 GB on iPad 8th generation), where iOS allows an app ~1.4 GB.
enum MemoryBudget {
    /// Steady-state bytes per voxel: Float32 image + Float16 GPU copy + label map + GPU labels,
    /// plus headroom for editing scratch and undo.
    static let bytesPerVoxel = 4 + 2 + 1 + 1 + 2

    static var available: Int {
        let a = Int(os_proc_available_memory())
        // 0 means unknown (e.g. simulator): fall back to half of physical memory.
        return a > 0 ? a : Int(ProcessInfo.processInfo.physicalMemory / 2)
    }

    static var isLowMemoryDevice: Bool { ProcessInfo.processInfo.physicalMemory < 5_000_000_000 }

    /// Undo history limit: ~8% of RAM (≈240 MB on 3 GB, 300 MB cap on bigger iPads).
    static var undoBytes: Int { min(300_000_000, Int(ProcessInfo.processInfo.physicalMemory / 12)) }

    static func check(voxelCount: Int) throws {
        let needed = voxelCount * bytesPerVoxel
        if needed > Int(Double(available) * 0.9) {
            let mb = { (b: Int) in "\(b / 1_000_000) MB" }
            throw NiftiError.geometryMismatch(
                "This image needs about \(mb(needed)) of memory, but this iPad only has \(mb(available)) free for the app. "
                + "Please use a cropped or downsampled image.")
        }
    }
}

struct LoadedSegmentation: @unchecked Sendable {
    var labels: [UInt8]
    /// File value for internal labels 1...N (index 0 unused).
    var segments: [(label: UInt8, fileValue: Int)]
    var url: URL
    var warning: String?
}

enum Loader {
    static func displayName(_ url: URL) -> String {
        var name = url.lastPathComponent
        for ext in [".nii.gz", ".nii", ".gz"] where name.lowercased().hasSuffix(ext) {
            name = String(name.dropLast(ext.count))
            break
        }
        return name
    }

    static func readData(_ url: URL) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var coordError: NSError?
        var result: Result<Data, Error> = .failure(CocoaError(.fileReadUnknown))
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordError) { readURL in
            result = Result { try Data(contentsOf: readURL, options: .mappedIfSafe) }
        }
        if let e = coordError { throw e }
        return try result.get()
    }

    static func writeData(_ data: Data, to url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var coordError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordError) { writeURL in
            do { try data.write(to: writeURL) } catch { writeError = error }
        }
        if let e = coordError { throw e }
        if let e = writeError { throw e }
    }

    static func loadVolume(_ url: URL) throws -> ImageVolume {
        let (header, data) = try NIfTI.read(try readData(url))
        guard header.nx <= 2048, header.ny <= 2048, header.nz <= 2048 else {
            throw NiftiError.geometryMismatch("Images larger than 2048 voxels along an axis are not supported.")
        }
        try MemoryBudget.check(voxelCount: header.voxelCount)
        let voxels = try NIfTI.voxelsAsFloat(data, header: header)
        return ImageVolume(name: displayName(url), header: header, voxels: voxels)
    }

    static func loadSegmentation(_ url: URL, for volume: ImageVolume) throws -> LoadedSegmentation {
        let (header, data) = try NIfTI.read(try readData(url))
        let d = SIMD3(header.nx, header.ny, header.nz)
        guard d == volume.dims else {
            throw NiftiError.geometryMismatch(
                "The segmentation grid (\(d.x)×\(d.y)×\(d.z)) does not match the image (\(volume.dims.x)×\(volume.dims.y)×\(volume.dims.z)).")
        }
        var warning: String?
        let a = header.ijkToRAS, b = volume.ijkToRAS
        var maxDiff = 0.0
        for c in 0..<4 { for r in 0..<3 { maxDiff = max(maxDiff, abs(a[c][r] - b[c][r])) } }
        if maxDiff > 0.01 {
            warning = "The segmentation's position/orientation differs slightly from the image; it is shown on the image grid."
        }
        let floats = try NIfTI.voxelsAsFloat(data, header: header)
        let (labels, segments) = try labelMap(from: floats)
        return LoadedSegmentation(labels: labels, segments: segments, url: url, warning: warning)
    }

    /// Converts label values to internal 1...255 indices. Values 1...255 are kept as they are.
    static func labelMap(from f: [Float]) throws -> ([UInt8], [(label: UInt8, fileValue: Int)]) {
        var values = Set<Int>()
        f.withUnsafeBufferPointer { p in
            var last: Float = 0
            for x in p where x != last {
                last = x
                let v = Int(x.rounded())
                if v != 0 { values.insert(v) }
            }
        }
        guard values.count <= 255 else { throw NiftiError.tooManyLabels(values.count) }
        let sorted = values.sorted()
        if sorted.allSatisfy({ $0 >= 1 && $0 <= 255 }) {
            var out = [UInt8](repeating: 0, count: f.count)
            f.withUnsafeBufferPointer { p in
                out.withUnsafeMutableBufferPointer { o in
                    vDSP_vfixru8(p.baseAddress!, 1, o.baseAddress!, 1, vDSP_Length(f.count))
                }
            }
            return (out, sorted.map { (UInt8($0), $0) })
        }
        var lut = [Int: UInt8]()
        for (i, v) in sorted.enumerated() { lut[v] = UInt8(i + 1) }
        var out = [UInt8](repeating: 0, count: f.count)
        f.withUnsafeBufferPointer { p in
            out.withUnsafeMutableBufferPointer { o in
                var lastX: Float = 0, lastL: UInt8 = 0
                for i in 0..<p.count {
                    let x = p[i]
                    if x == 0 { continue }
                    if x != lastX { lastX = x; lastL = lut[Int(x.rounded())] ?? 0 }
                    o[i] = lastL
                }
            }
        }
        return (out, sorted.enumerated().map { (UInt8($0.offset + 1), $0.element) })
    }

    /// With two files picked, guess which one is the segmentation.
    static func splitVolumeAndSegmentation(_ urls: [URL]) -> (volume: URL, segmentation: URL?) {
        guard urls.count >= 2 else { return (urls[0], nil) }
        let keys = ["seg", "label", "mask", "lbl", "annot", "manual", "gt"]
        func looksLikeSeg(_ u: URL) -> Bool {
            let n = u.lastPathComponent.lowercased()
            return keys.contains { n.contains($0) }
        }
        let a = urls[0], b = urls[1]
        switch (looksLikeSeg(a), looksLikeSeg(b)) {
        case (true, false): return (b, a)
        case (false, true): return (a, b)
        default:
            // Label maps compress far better than images: the smaller file is the segmentation.
            func size(_ u: URL) -> Int {
                let scoped = u.startAccessingSecurityScopedResource()
                defer { if scoped { u.stopAccessingSecurityScopedResource() } }
                return (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            }
            return size(a) <= size(b) ? (b, a) : (a, b)
        }
    }

    // MARK: Saving

    static func segmentationFile(labels: LabelMap, segments: [Segment], volume: ImageVolume, gzip: Bool) throws -> Data {
        var lut = [Int](repeating: 0, count: 256)
        var maxValue = 0, minValue = 0
        for s in segments {
            lut[Int(s.label)] = s.fileValue
            maxValue = max(maxValue, s.fileValue)
            minValue = min(minValue, s.fileValue)
        }
        let count = labels.data.count
        let payload: Data
        let type: NiftiDatatype
        if minValue >= 0 && maxValue <= 255 {
            type = .uint8
            let lut8 = lut.map { UInt8(truncatingIfNeeded: $0) }
            payload = labels.data.withUnsafeBufferPointer { p in
                lut8.withUnsafeBufferPointer { l in
                    var d = Data(count: count)
                    d.withUnsafeMutableBytes { o in
                        let out = o.bindMemory(to: UInt8.self)
                        for i in 0..<count { out[i] = l[Int(p[i])] }
                    }
                    return d
                }
            }
        } else if minValue >= -32768 && maxValue <= 32767 {
            type = .int16
            let lut16 = lut.map { Int16(truncatingIfNeeded: $0) }
            payload = labels.data.withUnsafeBufferPointer { p in
                lut16.withUnsafeBufferPointer { l in
                    var d = Data(count: count * 2)
                    d.withUnsafeMutableBytes { o in
                        let out = o.bindMemory(to: Int16.self)
                        for i in 0..<count { out[i] = l[Int(p[i])] }
                    }
                    return d
                }
            }
        } else {
            type = .int32
            let lut32 = lut.map { Int32(truncatingIfNeeded: $0) }
            payload = labels.data.withUnsafeBufferPointer { p in
                lut32.withUnsafeBufferPointer { l in
                    var d = Data(count: count * 4)
                    d.withUnsafeMutableBytes { o in
                        let out = o.bindMemory(to: Int32.self)
                        for i in 0..<count { out[i] = l[Int(p[i])] }
                    }
                    return d
                }
            }
        }
        let file = NIfTI.makeFile(reference: volume.header, datatype: type, payload: payload,
                                  calMax: Double(maxValue), description: "SegPad segmentation")
        return gzip ? try Gzip.compress(file) : file
    }
}

/// Wraps bytes for SwiftUI's file exporter.
struct NiftiExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    var data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// Recently opened image (+ segmentation) pairs, as security-scoped bookmarks.
struct RecentItem: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var volumeBookmark: Data
    var segmentationBookmark: Data?
    var segmentationName: String?
    var date: Date
}

enum RecentStore {
    private static let key = "recentItems.v1"

    static func load() -> [RecentItem] {
        guard let d = UserDefaults.standard.data(forKey: key),
              let items = try? JSONDecoder().decode([RecentItem].self, from: d) else { return [] }
        return items
    }

    static func save(_ items: [RecentItem]) {
        if let d = try? JSONEncoder().encode(Array(items.prefix(10))) {
            UserDefaults.standard.set(d, forKey: key)
        }
    }

    static func bookmark(_ url: URL) -> Data? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    static func resolve(_ data: Data) -> URL? {
        var stale = false
        return try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
    }
}
