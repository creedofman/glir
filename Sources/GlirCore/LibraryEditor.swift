import Foundation

/// A set of changes to apply to one or more tracks. `nil` means "leave as is";
/// for the optional-number fields, `.some(nil)` clears the value.
public struct TrackEdit {
    public enum ArtworkChange: Equatable { case keep, set(Data), remove }

    public var title: String?
    public var artist: String?
    public var albumArtist: String?
    public var album: String?
    public var genre: String?
    public var composer: String?
    public var comment: String?
    public var year: Int??
    public var trackNumber: Int??
    public var trackCount: Int??
    public var discNumber: Int??
    public var discCount: Int??
    public var compilation: Bool?
    public var rating: Int?
    public var enabled: Bool?
    public var artwork: ArtworkChange = .keep

    public init() {}

    /// True when the change affects what's stored in the file (not just library-only fields).
    public var touchesFile: Bool {
        title != nil || artist != nil || albumArtist != nil || album != nil || genre != nil || composer != nil
            || comment != nil || year != nil || trackNumber != nil || trackCount != nil || discNumber != nil
            || discCount != nil || compilation != nil || artwork != .keep
    }

    public var isEmpty: Bool { !touchesFile && rating == nil && enabled == nil }

    func applied(to t: Track) -> Track {
        var t = t
        if let v = title { t.title = v }
        if let v = artist { t.artist = v }
        if let v = albumArtist { t.albumArtist = v }
        if let v = album { t.album = v }
        if let v = genre { t.genre = v }
        if let v = composer { t.composer = v }
        if let v = comment { t.comment = v }
        if let v = year { t.year = v }
        if let v = trackNumber { t.trackNumber = v }
        if let v = trackCount { t.trackCount = v }
        if let v = discNumber { t.discNumber = v }
        if let v = discCount { t.discCount = v }
        if let v = compilation { t.compilation = v }
        if let v = rating { t.rating = v }
        if let v = enabled { t.enabled = v }
        return t
    }
}

/// Applies edits: writes tags into the files, keeps the library folder organized
/// (renaming/moving files to match), and updates the database.
public final class LibraryEditor: @unchecked Sendable {
    let db: LibraryDatabase
    let mediaRoot: URL

    public init(db: LibraryDatabase, mediaRoot: URL) {
        self.db = db
        self.mediaRoot = mediaRoot
    }

    @discardableResult
    public func apply(_ edit: TrackEdit, to tracks: [Track]) throws -> [Track] {
        var results: [Track] = []
        for original in tracks {
            var t = edit.applied(to: original)
            if edit.touchesFile {
                let url = mediaRoot.appendingPathComponent(original.relativePath)
                if url.pathExtension.lowercased() == "mp3" {
                    let artwork: Data?
                    switch edit.artwork {
                    case .keep: artwork = ID3Reader.read(url: url)?.artwork
                    case .set(let d): artwork = d
                    case .remove: artwork = nil
                    }
                    try ID3Writer.update(t.makeTag(artwork: artwork), at: url)
                    t.hasArtwork = artwork != nil
                }
                t.relativePath = try reorganize(from: original.relativePath, to: t)
                let attrs = try FileManager.default.attributesOfItem(atPath: mediaRoot.appendingPathComponent(t.relativePath).path)
                t.fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? t.fileSize
                t.dateModified = Date()
            }
            try db.update(t)
            results.append(t)
        }
        return results
    }

    /// Moves the file to `Artist/Album/NN Title.ext` if its tags now point somewhere else.
    func reorganize(from current: String, to t: Track) throws -> String {
        let fm = FileManager.default
        let ext = (current as NSString).pathExtension.isEmpty ? "mp3" : (current as NSString).pathExtension
        let wanted = FileNaming.relativePath(for: t, ext: ext)
        if wanted == current { return current }
        let target = FileNaming.unique(wanted) { candidate in
            if candidate.lowercased() == current.lowercased() { return false }   // that's us
            return fm.fileExists(atPath: self.mediaRoot.appendingPathComponent(candidate).path)
                || ((try? self.db.pathExists(candidate)) ?? false)
        }
        if target == current { return current }
        let src = mediaRoot.appendingPathComponent(current)
        let dst = mediaRoot.appendingPathComponent(target)
        try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
        if target.lowercased() == current.lowercased() {
            // case-only rename on a case-insensitive disk: go via a temporary name
            let tmp = src.deletingLastPathComponent().appendingPathComponent(".glir-rename-" + UUID().uuidString)
            try fm.moveItem(at: src, to: tmp)
            try fm.moveItem(at: tmp, to: dst)
        } else {
            try fm.moveItem(at: src, to: dst)
        }
        pruneEmptyFolders(from: src.deletingLastPathComponent())
        return target
    }

    private func pruneEmptyFolders(from dir: URL) {
        let fm = FileManager.default
        var d = dir.standardizedFileURL
        let stop = mediaRoot.standardizedFileURL.path
        while d.path.hasPrefix(stop), d.path != stop {
            let contents = (try? fm.contentsOfDirectory(atPath: d.path)) ?? ["x"]
            guard contents.allSatisfy({ $0 == ".DS_Store" }) else { break }
            try? fm.removeItem(at: d)
            d = d.deletingLastPathComponent()
        }
    }
}
