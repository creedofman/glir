import Foundation
import AVFoundation

public enum EncoderSetting: String, CaseIterable, Codable {
    case v0, v2, cbr320, cbr256
    case aac128, aac192, aac256, aac320
    case alac, aiff, wav

    public var displayName: String {
        switch self {
        case .v0: return "MP3 — highest quality VBR (V0, ~245 kbps) — recommended"
        case .v2: return "MP3 — high quality VBR (V2, ~190 kbps) — smaller files"
        case .cbr320: return "MP3 — 320 kbps constant bit rate"
        case .cbr256: return "MP3 — 256 kbps constant bit rate"
        case .aac128: return "AAC — 128 kbps (.m4a)"
        case .aac192: return "AAC — 192 kbps (.m4a)"
        case .aac256: return "AAC — 256 kbps (.m4a)"
        case .aac320: return "AAC — 320 kbps (.m4a)"
        case .alac: return "Apple Lossless (.m4a)"
        case .aiff: return "AIFF (uncompressed)"
        case .wav: return "WAV (uncompressed)"
        }
    }

    /// Compact name for status lines: "MP3 V0", "AAC 256 kbps", "Apple Lossless".
    public var shortName: String {
        switch self {
        case .v0: return "MP3 V0"
        case .v2: return "MP3 V2"
        case .cbr320: return "MP3 320 kbps"
        case .cbr256: return "MP3 256 kbps"
        case .aac128: return "AAC 128 kbps"
        case .aac192: return "AAC 192 kbps"
        case .aac256: return "AAC 256 kbps"
        case .aac320: return "AAC 320 kbps"
        default: return formatName
        }
    }

    /// Short name for menus: "MP3", "AAC", "Apple Lossless", "AIFF", "WAV".
    public var formatName: String {
        switch self {
        case .v0, .v2, .cbr320, .cbr256: return "MP3"
        case .aac128, .aac192, .aac256, .aac320: return "AAC"
        case .alac: return "Apple Lossless"
        case .aiff: return "AIFF"
        case .wav: return "WAV"
        }
    }

    /// File extension of the encoded files.
    public var fileExtension: String {
        switch self {
        case .v0, .v2, .cbr320, .cbr256: return "mp3"
        case .aac128, .aac192, .aac256, .aac320, .alac: return "m4a"
        case .aiff: return "aiff"
        case .wav: return "wav"
        }
    }

    public var isMP3: Bool { fileExtension == "mp3" }
    public var isMP4: Bool { fileExtension == "m4a" }
    /// AIFF and WAV carry text tags (ID3 chunk) but no cover art.
    public var isPCM: Bool { self == .aiff || self == .wav }
    public var supportsArtwork: Bool { !isPCM }

    /// The "Create <Format> Version" menu choices: one entry per format, using the default quality.
    public static let versionChoices: [EncoderSetting] = [.v0, .aac256, .alac, .aiff, .wav]

    /// ffmpeg codec/quality arguments.
    var ffmpegArgs: [String] {
        switch self {
        case .v0: return ["-c:a", "libmp3lame", "-q:a", "0"]
        case .v2: return ["-c:a", "libmp3lame", "-q:a", "2"]
        case .cbr320: return ["-c:a", "libmp3lame", "-b:a", "320k"]
        case .cbr256: return ["-c:a", "libmp3lame", "-b:a", "256k"]
        case .aac128: return ["-c:a", Transcoder.aacCodec, "-b:a", "128k"]
        case .aac192: return ["-c:a", Transcoder.aacCodec, "-b:a", "192k"]
        case .aac256: return ["-c:a", Transcoder.aacCodec, "-b:a", "256k"]
        case .aac320: return ["-c:a", Transcoder.aacCodec, "-b:a", "320k"]
        case .alac: return ["-c:a", "alac"]
        case .aiff: return ["-c:a", "pcm_s16be"]
        case .wav: return ["-c:a", "pcm_s16le"]
        }
    }
}

/// What an import should become.
public enum ImportKind: Sendable {
    case auto        // .m4b or an "Audiobook" genre → audiobook; everything else → music
    case music
    case audiobook
}

public struct ImportProgress {
    public var index: Int
    public var total: Int
    public var name: String
}

public struct ImportResult {
    public var imported: [Track] = []
    public var failures: [(URL, String)] = []
    /// Copy-protected files that were refused (also listed in `failures`).
    public var protectedFiles: [URL] = []

    /// One message listing the refused protected files, nil when there were none.
    public var protectedMessage: String? {
        guard !protectedFiles.isEmpty else { return nil }
        let names = protectedFiles.prefix(15).map { "• " + $0.lastPathComponent }.joined(separator: "\n")
        let more = protectedFiles.count > 15 ? "\n…and \(protectedFiles.count - 15) more" : ""
        return "\(protectedFiles.count) copy-protected audiobook\(protectedFiles.count == 1 ? "" : "s") (DRM) can't be added; Glir never imports or syncs protected files:\n\(names)\(more)"
    }
}

/// Copies audio into the library folder, converting non-MP3 files to MP3 (LAME V0 via ffmpeg),
/// embedding tags and artwork, and recording each file in the database.
public final class LibraryImporter: @unchecked Sendable {
    public static let audioExtensions: Set<String> = [
        "mp3", "m4a", "m4b", "aac", "flac", "wav", "aif", "aiff", "aifc", "caf",
        "ogg", "oga", "opus", "wma", "ape", "wv", "mp2",
        "aax", "aaxc", "m4p",   // copy-protected: collected so they can be refused with a clear message
    ]

    let db: LibraryDatabase
    let mediaRoot: URL
    /// MP3 encoder setting for conversions and CD rips.
    public var encoder: EncoderSetting = .v0

    public init(db: LibraryDatabase, mediaRoot: URL) {
        self.db = db
        self.mediaRoot = mediaRoot
    }

    /// Expands folders recursively and filters to supported audio files.
    public static func collectFiles(_ urls: [URL]) -> [URL] {
        var result: [URL] = []
        let fm = FileManager.default
        for url in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                let e = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey],
                                      options: [.skipsHiddenFiles, .skipsPackageDescendants])
                while let f = e?.nextObject() as? URL {
                    if isAudio(f) { result.append(f) }
                }
            } else if isAudio(url) {
                result.append(url)
            }
        }
        return result.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    static func isAudio(_ u: URL) -> Bool {
        !u.lastPathComponent.hasPrefix("._") && audioExtensions.contains(u.pathExtension.lowercased())
    }

    public func importFiles(_ files: [URL], kind: ImportKind = .auto,
                            progress: @escaping (ImportProgress) -> Void) async -> ImportResult {
        var result = ImportResult()
        for (i, f) in files.enumerated() {
            progress(ImportProgress(index: i + 1, total: files.count, name: f.deletingPathExtension().lastPathComponent))
            do {
                result.imported.append(try await importOne(f, kind: kind))
            } catch {
                if case ImportError.protected = error { result.protectedFiles.append(f) }
                result.failures.append((f, error.localizedDescription))
            }
        }
        return result
    }

    /// Imports one file. `overrideTag` replaces whatever metadata the source has (used for CD rips).
    /// Audiobook formats the Y2 plays that are kept as-is (M4B keeps its chapters).
    /// Sound Check measurement while importing (needs ffmpeg; skipped quietly without it).
    nonisolated(unsafe) public static var analyzeLoudnessOnImport = true

    public static let audiobookPassthrough: Set<String> = ["mp3", "m4b", "m4a"]

    static func looksLikeAudiobook(ext: String, genre: String?, url: URL? = nil) -> Bool {
        if ext == "m4b" { return true }
        if let url, AudiobookDetector.isUnderAudiobooksFolder(url) { return true }
        let g = (genre ?? "").lowercased()
        return g.contains("audiobook") || g.contains("audio book") || g == "spoken word" || g == "speech"
    }

    /// `forceConvert` re-encodes even MP3 sources (used by Create Version).
    public func importOne(_ source: URL, overrideTag: ID3Tag? = nil, kind: ImportKind = .auto,
                          forceConvert: Bool = false) async throws -> Track {
        let fm = FileManager.default
        let ext = source.pathExtension.lowercased()
        let isMP3 = ext == "mp3"
        if let why = DRMCheck.protection(url: source) { throw ImportError.protected(source.lastPathComponent, why) }
        var tag: ID3Tag
        var workFile = source
        var tempDir: URL?
        defer { if let t = tempDir { try? fm.removeItem(at: t) } }

        // Decide the media kind up front: audiobooks in MP3/M4B/M4A are kept as they are.
        let quickGenre = overrideTag?.genre ?? (isMP3 ? ID3Reader.read(url: source)?.genre : nil) ?? (isMP3 ? nil : probeMetadata(source).genre)
        let audiobook: Bool
        switch kind {
        case .music: audiobook = false
        case .audiobook: audiobook = true
        case .auto: audiobook = Self.looksLikeAudiobook(ext: ext, genre: quickGenre, url: source)
        }

        if audiobook && !isMP3 && !forceConvert && Self.audiobookPassthrough.contains(ext) {
            tag = overrideTag ?? probeMetadata(source)
            tag.artwork = nil   // stays inside the file; the library only records that it exists
        } else if !forceConvert && !isMP3 && ext == "m4a" && encoder.isMP4 {
            // already AAC/ALAC in an .m4a: keep it as it is
            tag = overrideTag ?? probeMetadata(source)
            tag.artwork = nil
        } else if isMP3 && !forceConvert {
            tag = overrideTag ?? ID3Reader.read(url: source) ?? ID3Tag()
            if overrideTag != nil {   // re-tag a copy rather than the original
                let tmp = fm.temporaryDirectory.appendingPathComponent("glir-" + UUID().uuidString)
                try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
                tempDir = tmp
                let copy = tmp.appendingPathComponent("tagged.mp3")
                try fm.copyItem(at: source, to: copy)
                try ID3Writer.write(tag, to: copy)
                workFile = copy
            }
        } else {
            guard let ffmpeg = ExternalTools.ffmpeg else { throw ExternalTools.ToolError.missing("ffmpeg") }
            let tmp = fm.temporaryDirectory.appendingPathComponent("glir-" + UUID().uuidString)
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            tempDir = tmp
            if let o = overrideTag {
                tag = o
            } else {
                tag = probeMetadata(source)
                tag.artwork = extractArtwork(source, ffmpeg: ffmpeg, into: tmp)
            }
            workFile = try Transcoder.encode(source: source, tag: tag, setting: encoder, in: tmp, ffmpeg: ffmpeg)
            if !encoder.supportsArtwork { tag.artwork = nil }
        }

        var track = Track(relativePath: "")
        track.title = source.deletingPathExtension().lastPathComponent
        track.apply(tag)
        track.mediaKind = audiobook ? MediaKind.audiobook : MediaKind.music
        if audiobook { PathInference.fill(&track, from: source, tagHadTitle: !(tag.title ?? "").isEmpty) }
        let outExt = workFile.pathExtension.lowercased().isEmpty ? "mp3" : workFile.pathExtension.lowercased()
        if workFile == source && !isMP3 {   // passthrough M4B/M4A
            track.hasArtwork = ArtworkReader.artwork(source) != nil
        }

        let rel = FileNaming.unique(FileNaming.relativePath(for: track, ext: outExt)) { candidate in
            fm.fileExists(atPath: self.mediaRoot.appendingPathComponent(candidate).path)
                || ((try? self.db.pathExists(candidate)) ?? false)
        }
        let dest = mediaRoot.appendingPathComponent(rel)
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        if workFile == source { try fm.copyItem(at: workFile, to: dest) } else { try fm.moveItem(at: workFile, to: dest) }

        track.relativePath = rel
        let attrs = try fm.attributesOfItem(atPath: dest.path)
        track.fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let asset = AVURLAsset(url: dest)
        if let d = try? await asset.load(.duration), d.isNumeric {
            track.duration = d.seconds
        }
        if track.duration > 0 {
            track.bitrate = Int(Double(track.fileSize) * 8 / track.duration / 1000)
        }
        if Self.analyzeLoudnessOnImport, let l = LoudnessAnalyzer.analyze(dest) { track.loudness = l.lufs; track.peak = l.peakDB }
        track.dateAdded = Date()
        track.dateModified = Date()
        return try db.insert(track)
    }

    // MARK: metadata from non-MP3 sources (ffprobe)

    func probeMetadata(_ url: URL) -> ID3Tag {
        var tag = ID3Tag()
        guard let ffprobe = ExternalTools.ffprobe,
              let r = try? ExternalTools.run(ffprobe, ["-v", "error", "-print_format", "json",
                                                        "-show_format", "-show_streams", url.path]),
              let json = try? JSONSerialization.jsonObject(with: r.stdout) as? [String: Any] else { return tag }
        var tags: [String: String] = [:]
        func merge(_ d: Any?) {
            guard let d = d as? [String: Any] else { return }
            for (k, v) in d { if let s = v as? String { tags[k.lowercased()] = s } }
        }
        if let streams = json["streams"] as? [[String: Any]] { for s in streams { merge(s["tags"]) } }
        merge((json["format"] as? [String: Any])?["tags"])

        func get(_ keys: String...) -> String? {
            for k in keys { if let v = tags[k]?.trimmingCharacters(in: .whitespaces), !v.isEmpty { return v } }
            return nil
        }
        tag.title = get("title")
        tag.artist = get("artist")
        tag.albumArtist = get("album_artist", "albumartist", "album artist")
        tag.album = get("album")
        tag.genre = get("genre").map(Genres.resolve)
        tag.composer = get("composer")
        tag.narrator = get("narrator", "©nrt")
        tag.comment = get("comment", "description")
        if let g = get("grouping") {
            if let (name, n) = MP4Series.parse(g) { tag.series = name; tag.seriesPart = n } else { tag.grouping = g }
        }
        tag.year = get("date", "year", "originaldate").flatMap { Int($0.prefix(4)) }
        let tr = ID3Reader.numberPair(get("track", "tracknumber"))
        tag.trackNumber = tr.0
        tag.trackCount = tr.1 ?? get("tracktotal", "totaltracks").flatMap { Int($0) }
        let dr = ID3Reader.numberPair(get("disc", "discnumber"))
        tag.discNumber = dr.0
        tag.discCount = dr.1 ?? get("disctotal", "totaldiscs").flatMap { Int($0) }
        tag.compilation = ["1", "true", "yes"].contains((get("compilation", "cpil") ?? "").lowercased())
        return tag
    }

    func extractArtwork(_ url: URL, ffmpeg: URL, into dir: URL) -> Data? {
        ArtworkReader.extract(url, ffmpeg: ffmpeg, into: dir)
    }
}

/// Reads embedded cover art from any supported file.
public enum ArtworkReader {
    public static func artwork(_ url: URL) -> Data? {
        if url.pathExtension.lowercased() == "mp3" { return ID3Reader.read(url: url)?.artwork }
        guard let ffmpeg = ExternalTools.ffmpeg else { return nil }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("glir-art-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        return extract(url, ffmpeg: ffmpeg, into: dir)
    }

    /// Pulls embedded cover art out as JPEG, if the file has any.
    static func extract(_ url: URL, ffmpeg: URL, into dir: URL) -> Data? {
        let out = dir.appendingPathComponent("cover.jpg")
        guard let r = try? ExternalTools.run(ffmpeg, [
            "-nostdin", "-y", "-loglevel", "error", "-i", url.path,
            "-an", "-map", "0:v:0", "-frames:v", "1", "-c:v", "mjpeg", "-q:v", "2", out.path,
        ]), r.status == 0 else { return nil }
        return try? Data(contentsOf: out)
    }
}
