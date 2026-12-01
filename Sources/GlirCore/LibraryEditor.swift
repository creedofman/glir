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
    public var sortTitle: String?
    public var sortArtist: String?
    public var sortAlbumArtist: String?
    public var sortAlbum: String?
    public var sortComposer: String?
    public var grouping: String?
    public var bpm: Int??
    public var lyrics: String?
    public var series: String?
    public var seriesPart: Int??
    public var narrator: String?
    /// false: write tags but leave the file where it is.
    public var relocate = true
    public var rating: Int?
    public var enabled: Bool?
    // Library-only playback options (never touch the file).
    public var volumeAdjustment: Int?
    public var startTime: Double??
    public var stopTime: Double??
    public var skipWhenShuffling: Bool?
    public var rememberPosition: Bool?
    public var eqPreset: String?
    /// "music" or "audiobook": moves the file between the Music and Audiobooks folders.
    public var mediaKind: String?
    public var artwork: ArtworkChange = .keep

    public init() {}

    /// True when the change affects what's stored in the file (not just library-only fields).
    public var touchesFile: Bool {
        title != nil || artist != nil || albumArtist != nil || album != nil || genre != nil || composer != nil
            || comment != nil || year != nil || trackNumber != nil || trackCount != nil || discNumber != nil
            || discCount != nil || compilation != nil || artwork != .keep || mediaKind != nil
            || sortTitle != nil || sortArtist != nil || sortAlbumArtist != nil || sortAlbum != nil
            || sortComposer != nil || grouping != nil || bpm != nil || lyrics != nil || series != nil || seriesPart != nil || narrator != nil
    }

    public var isEmpty: Bool {
        !touchesFile && rating == nil && enabled == nil && volumeAdjustment == nil && startTime == nil
            && stopTime == nil && skipWhenShuffling == nil && rememberPosition == nil && eqPreset == nil
    }

    /// The edit that puts back `original`'s values for every field this edit changes (for Undo).
    /// Artwork is handled by the caller, which has the file's previous picture.
    public func inverse(restoring o: Track) -> TrackEdit {
        var e = TrackEdit()
        e.relocate = relocate
        if narrator != nil { e.narrator = o.narrator }
        if title != nil { e.title = o.title }
        if artist != nil { e.artist = o.artist }
        if albumArtist != nil { e.albumArtist = o.albumArtist }
        if album != nil { e.album = o.album }
        if genre != nil { e.genre = o.genre }
        if composer != nil { e.composer = o.composer }
        if comment != nil { e.comment = o.comment }
        if year != nil { e.year = .some(o.year) }
        if trackNumber != nil { e.trackNumber = .some(o.trackNumber) }
        if trackCount != nil { e.trackCount = .some(o.trackCount) }
        if discNumber != nil { e.discNumber = .some(o.discNumber) }
        if discCount != nil { e.discCount = .some(o.discCount) }
        if compilation != nil { e.compilation = o.compilation }
        if sortTitle != nil { e.sortTitle = o.sortTitle }
        if sortArtist != nil { e.sortArtist = o.sortArtist }
        if sortAlbumArtist != nil { e.sortAlbumArtist = o.sortAlbumArtist }
        if sortAlbum != nil { e.sortAlbum = o.sortAlbum }
        if sortComposer != nil { e.sortComposer = o.sortComposer }
        if grouping != nil { e.grouping = o.grouping }
        if bpm != nil { e.bpm = .some(o.bpm) }
        if lyrics != nil { e.lyrics = o.lyrics }
        if series != nil { e.series = o.series }
        if seriesPart != nil { e.seriesPart = .some(o.seriesPart) }
        if rating != nil { e.rating = o.rating }
        if enabled != nil { e.enabled = o.enabled }
        if volumeAdjustment != nil { e.volumeAdjustment = o.volumeAdjustment }
        if startTime != nil { e.startTime = .some(o.startTime) }
        if stopTime != nil { e.stopTime = .some(o.stopTime) }
        if skipWhenShuffling != nil { e.skipWhenShuffling = o.skipWhenShuffling }
        if rememberPosition != nil { e.rememberPosition = o.rememberPosition }
        if eqPreset != nil { e.eqPreset = o.eqPreset }
        if mediaKind != nil { e.mediaKind = o.mediaKind }
        return e
    }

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
        if let v = sortTitle { t.sortTitle = v }
        if let v = sortArtist { t.sortArtist = v }
        if let v = sortAlbumArtist { t.sortAlbumArtist = v }
        if let v = sortAlbum { t.sortAlbum = v }
        if let v = sortComposer { t.sortComposer = v }
        if let v = grouping { t.grouping = v }
        if let v = bpm { t.bpm = v }
        if let v = lyrics { t.lyrics = v }
        if let v = series { t.series = v }
        if let v = seriesPart { t.seriesPart = v }
        if let v = narrator { t.narrator = v }
        if let v = rating { t.rating = v }
        if let v = enabled { t.enabled = v }
        if let v = mediaKind { t.mediaKind = v }
        if let v = volumeAdjustment { t.volumeAdjustment = max(-100, min(100, v)) }
        if let v = startTime { t.startTime = v }
        if let v = stopTime { t.stopTime = v }
        if let v = skipWhenShuffling { t.skipWhenShuffling = v }
        if let v = rememberPosition { t.rememberPosition = v }
        if let v = eqPreset { t.eqPreset = v }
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
                let ext = url.pathExtension.lowercased()
                if ext == "mp3" {
                    // Values that live in the file but not yet in the library must survive the rewrite.
                    if let existing = ID3Reader.read(url: url) { t.fillMissing(from: existing, keeping: edit) }
                    let artwork: Data?
                    switch edit.artwork {
                    case .keep: artwork = ID3Reader.read(url: url)?.artwork
                    case .set(let d): artwork = d
                    case .remove: artwork = nil
                    }
                    try ID3Writer.update(t.makeTag(artwork: artwork), at: url)
                    t.hasArtwork = artwork != nil
                } else if MP4Tagger.extensions.contains(ext) {
                    try MP4Tagger.write(t, artwork: edit.artwork, to: url)
                    if case .set = edit.artwork { t.hasArtwork = true }
                    if case .remove = edit.artwork { t.hasArtwork = false }
                }
                t.relativePath = edit.relocate ? try reorganize(from: original.relativePath, to: t) : original.relativePath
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

/// Rewrites tags of MP4-family files (M4A/M4B) by remuxing with ffmpeg: no re-encoding,
/// chapters and other streams kept.
public enum MP4Tagger {
    public static let extensions: Set<String> = ["m4a", "m4b", "mp4", "aac"]

    public static func write(_ t: Track, artwork: TrackEdit.ArtworkChange, to url: URL) throws {
        guard let ffmpeg = ExternalTools.ffmpeg else { throw ExternalTools.ToolError.missing("ffmpeg") }
        let fm = FileManager.default
        let tmpDir = fm.temporaryDirectory.appendingPathComponent("glir-mp4-" + UUID().uuidString)
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpDir) }
        let out = tmpDir.appendingPathComponent("tagged." + url.pathExtension)
        var args = ["-nostdin", "-y", "-loglevel", "error", "-i", url.path]
        switch artwork {
        case .keep:
            // Audio + embedded cover only. Chapter text tracks (mov_text) are re-created from the
            // chapter list via -map_chapters; copying them as streams makes the ipod muxer fail.
            args += ["-map", "0:a", "-map", "0:v?", "-c", "copy"]
        case .remove:
            args += ["-map", "0:a", "-c", "copy"]
        case .set(let data):
            let cover = tmpDir.appendingPathComponent("cover.jpg")
            try data.write(to: cover)
            args = ["-nostdin", "-y", "-loglevel", "error", "-i", url.path, "-i", cover.path,
                    "-map", "0:a", "-map", "1", "-c", "copy", "-disposition:v:0", "attached_pic"]
        }
        func pair(_ a: Int?, _ b: Int?) -> String {
            guard let a else { return "" }
            if let b { return "\(a)/\(b)" }
            return "\(a)"
        }
        args += ["-map_metadata", "0", "-map_chapters", "0",
                 "-metadata", "title=\(t.title)", "-metadata", "artist=\(t.artist)",
                 "-metadata", "album_artist=\(t.albumArtist)", "-metadata", "album=\(t.album)",
                 "-metadata", "genre=\(t.genre)", "-metadata", "composer=\(t.composer)",
                 "-metadata", "comment=\(t.comment)", "-metadata", "date=\(t.year.map(String.init) ?? "")",
                 "-metadata", "track=\(pair(t.trackNumber, t.trackCount))",
                 "-metadata", "disc=\(pair(t.discNumber, t.discCount))",
                 "-metadata", "sort_name=\(t.sortTitle)", "-metadata", "sort_artist=\(t.sortArtist)",
                 "-metadata", "sort_album_artist=\(t.sortAlbumArtist)", "-metadata", "sort_album=\(t.sortAlbum)",
                 "-metadata", "sort_composer=\(t.sortComposer)", "-metadata", "grouping=\(MP4Series.grouping(for: t))",
                 "-metadata", "tmpo=\(t.bpm.map(String.init) ?? "")", "-metadata", "lyrics=\(t.lyrics)",
                 out.path]
        let r = try ExternalTools.run(ffmpeg, args)
        guard r.status == 0, fm.fileExists(atPath: out.path) else { throw ExternalTools.ToolError.failed("ffmpeg", r.stderr) }
        _ = try fm.replaceItemAt(url, withItemAt: out)
    }
}
