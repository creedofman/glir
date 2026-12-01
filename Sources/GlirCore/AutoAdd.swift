import Foundation

/// The "Automatically Add to Glir" watch folder: files dropped in are imported, then removed;
/// anything that fails is moved to a "Not Added" subfolder.
public enum AutoAddFolder {
    public static let folderName = "Automatically Add to Glir"
    public static let failedName = "Not Added"
    static let partialExtensions: Set<String> = ["part", "crdownload", "download", "tmp", "partial", "filepart"]

    public static func ensureExists(_ folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// Regular, non-hidden files (outside "Not Added") whose last change is older than `settle` seconds.
    /// `waiting` is true when some files are still too fresh (being copied) and a rescan is needed.
    public static func scan(_ folder: URL, now: Date = Date(), settle: TimeInterval = 2) -> (ready: [URL], waiting: Bool) {
        var ready: [URL] = [], waiting = false
        let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
                                               options: [.skipsHiddenFiles, .skipsPackageDescendants])
        while let u = e?.nextObject() as? URL {
            if u.pathComponents.contains(failedName) {
                e?.skipDescendants(); continue
            }
            guard let v = try? u.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]), v.isRegularFile == true else { continue }
            if partialExtensions.contains(u.pathExtension.lowercased()) { waiting = true; continue }
            if let m = v.contentModificationDate, now.timeIntervalSince(m) < settle { waiting = true; continue }
            ready.append(u)
        }
        return (ready.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }, waiting)
    }

    public struct Outcome {
        public var imported: [Track] = []
        public var failed: [(URL, String)] = []
    }

    /// Imports each file; successes are deleted from the folder, failures moved to "Not Added".
    public static func process(_ files: [URL], folder: URL, importer: LibraryImporter,
                               progress: ((Int, Int, String) -> Void)? = nil) async -> Outcome {
        var out = Outcome()
        let fm = FileManager.default
        for (i, f) in files.enumerated() {
            progress?(i + 1, files.count, f.deletingPathExtension().lastPathComponent)
            do {
                guard LibraryImporter.isAudio(f) else { throw NSError(domain: "Glir", code: 1, userInfo: [NSLocalizedDescriptionKey: "Not an audio file"]) }
                out.imported.append(try await importer.importOne(f))
                try? fm.removeItem(at: f)
            } catch {
                out.failed.append((f, error.localizedDescription))
                let dir = folder.appendingPathComponent(failedName, isDirectory: true)
                try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
                var dest = dir.appendingPathComponent(f.lastPathComponent)
                var n = 2
                while fm.fileExists(atPath: dest.path) {
                    dest = dir.appendingPathComponent("\(f.deletingPathExtension().lastPathComponent) \(n).\(f.pathExtension)"); n += 1
                }
                try? fm.moveItem(at: f, to: dest)
            }
        }
        removeEmptyFolders(in: folder)
        return out
    }

    /// Cleans up emptied subfolders (never the watch folder itself or "Not Added").
    static func removeEmptyFolders(in folder: URL) {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return }
        let dirs = (e.allObjects as? [URL] ?? []).filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        for d in dirs.sorted(by: { $0.path.count > $1.path.count }) where d.lastPathComponent != failedName {
            if (try? fm.contentsOfDirectory(atPath: d.path))?.filter({ $0 != ".DS_Store" }).isEmpty == true { try? fm.removeItem(at: d) }
        }
    }
}
