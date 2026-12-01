import Foundation
import GRDB

/// Tracks whose files have gone missing, and fixing their paths (move/rename of folders, external drives).
public enum MissingFiles {
    public struct Fix: Equatable {
        public var trackId: Int64
        public var newRelativePath: String
        public init(trackId: Int64, newRelativePath: String) { self.trackId = trackId; self.newRelativePath = newRelativePath }
    }

    public static func missing(_ tracks: [Track], mediaRoot: URL,
                               fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> [Track] {
        tracks.filter { !fileExists(mediaRoot.appendingPathComponent($0.relativePath)) }
    }

    /// `file` relative to `root`, using `..` segments when it lies outside.
    public static func relativePath(of file: URL, from root: URL) -> String {
        let f = file.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let r = root.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        var i = 0
        while i < f.count, i < r.count, f[i] == r[i] { i += 1 }
        return (Array(repeating: "..", count: r.count - i) + f[i...]).joined(separator: "/")
    }

    static func comps(_ rel: String) -> [String] { rel.split(separator: "/").map(String.init) }

    /// After the user located `track`'s file at `located`: the fix for that track, plus the fix for every other
    /// missing track that shared the same old folder prefix and whose file exists under the matching new prefix.
    public static func fixes(locating track: Track, at located: URL, among missing: [Track], mediaRoot: URL,
                             fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> [Fix] {
        guard let id = track.id else { return [] }
        let newRel = relativePath(of: located, from: mediaRoot)
        var out = [Fix(trackId: id, newRelativePath: newRel)]
        let old = comps(track.relativePath), new = comps(newRel)
        var k = 0   // length of the common tail (file name, then folders)
        while k < old.count, k < new.count, old[old.count - 1 - k] == new[new.count - 1 - k] { k += 1 }
        guard k >= 1 else { return out }
        let oldPrefix = Array(old.dropLast(k)), newPrefix = Array(new.dropLast(k))
        guard oldPrefix != newPrefix else { return out }
        for m in missing where m.id != nil && m.id != id {
            let c = comps(m.relativePath)
            guard c.count > oldPrefix.count, Array(c.prefix(oldPrefix.count)) == oldPrefix else { continue }
            let candidate = (newPrefix + c.dropFirst(oldPrefix.count)).joined(separator: "/")
            if fileExists(mediaRoot.appendingPathComponent(candidate)) { out.append(Fix(trackId: m.id!, newRelativePath: candidate)) }
        }
        return out
    }

    /// Looks for missing files by name (and size, when known) anywhere under `folder`.
    public static func search(missing: [Track], in folder: URL, mediaRoot: URL) -> [Fix] {
        var byName: [String: [(URL, Int64)]] = [:]
        let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                                               options: [.skipsHiddenFiles, .skipsPackageDescendants])
        while let u = e?.nextObject() as? URL {
            guard let v = try? u.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true else { continue }
            byName[u.lastPathComponent.lowercased(), default: []].append((u, Int64(v.fileSize ?? 0)))
        }
        var out: [Fix] = [], used = Set<String>()
        for t in missing {
            guard let id = t.id else { continue }
            let name = (t.relativePath as NSString).lastPathComponent.lowercased()
            let cands = (byName[name] ?? []).filter { !used.contains($0.0.path) }
            let pick = cands.first { t.fileSize > 0 && $0.1 == t.fileSize } ?? (cands.count == 1 && t.fileSize == 0 ? cands[0] : nil)
            if let p = pick {
                used.insert(p.0.path)
                out.append(Fix(trackId: id, newRelativePath: relativePath(of: p.0, from: mediaRoot)))
            }
        }
        return out
    }
}

extension LibraryDatabase {
    /// Points tracks at their located files. Returns how many were updated (a clash with an existing path is skipped).
    @discardableResult
    public func applyPathFixes(_ fixes: [MissingFiles.Fix]) throws -> Int {
        var n = 0
        try dbQueue.write { db in
            for f in fixes {
                do {
                    try db.execute(sql: "UPDATE track SET relativePath = ? WHERE id = ?", arguments: [f.newRelativePath, f.trackId])
                    n += 1
                } catch { continue }
            }
        }
        return n
    }
}
