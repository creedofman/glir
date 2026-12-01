import Foundation

// MARK: - Options

/// How audiobooks are prepared for a device (global defaults in Settings, per-device overrides on the device page).
public struct AudiobookOptions: Equatable {
    /// AAC bit rate for books that have to be converted (64 = mono, 96/128 = stereo).
    public var kbps = 64
    /// Merge multi-file books into one chapter-marked M4A on the device.
    public var combine = true
    /// Write a resized `cover.jpg` beside each book.
    public var cover = true
    /// Remove `.DS_Store`, `._*`, `Thumbs.db`… inside the managed folders on every sync.
    public var cleanJunk = true
    public init() {}

    public static let kbpsChoices = [64, 96, 128]

    /// The global defaults (Settings).
    public static var defaults: AudiobookOptions {
        let d = UserDefaults.standard
        var o = AudiobookOptions()
        let k = d.integer(forKey: "audiobookKbps")
        if kbpsChoices.contains(k) { o.kbps = k }
        if d.object(forKey: "audiobookCombine") != nil { o.combine = d.bool(forKey: "audiobookCombine") }
        if d.object(forKey: "audiobookCover") != nil { o.cover = d.bool(forKey: "audiobookCover") }
        if d.object(forKey: "cleanJunk") != nil { o.cleanJunk = d.bool(forKey: "cleanJunk") }
        return o
    }

    /// Defaults with the device's own choices on top.
    public static func resolved(for s: DeviceSettings, defaults: AudiobookOptions = .defaults) -> AudiobookOptions {
        var o = defaults
        if let c = s.combineMultipart { o.combine = c }
        if let j = s.cleanJunk { o.cleanJunk = j }
        return o
    }
}

// MARK: - DRM and probing

/// What ffprobe says about a file (just the parts Glir needs).
public struct AudioInfo: Equatable {
    public var codecName = ""
    public var codecTag = ""
    public var duration: Double = 0
    public var chapterCount = 0
    public var channels = 0
    public var hasVideo = false
}

public enum AudioProbe {
    public static func parse(_ json: Data) -> AudioInfo? {
        guard let j = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { return nil }
        var info = AudioInfo()
        let streams = j["streams"] as? [[String: Any]] ?? []
        if let a = streams.first(where: { ($0["codec_type"] as? String) == "audio" }) {
            info.codecName = (a["codec_name"] as? String ?? "").lowercased()
            info.codecTag = (a["codec_tag_string"] as? String ?? "").lowercased()
            info.channels = a["channels"] as? Int ?? 0
        }
        info.hasVideo = streams.contains { ($0["codec_type"] as? String) == "video" }
        if let f = j["format"] as? [String: Any], let d = f["duration"] as? String { info.duration = Double(d) ?? 0 }
        info.chapterCount = (j["chapters"] as? [Any])?.count ?? 0
        return info
    }

    nonisolated(unsafe) private static var cache: [String: AudioInfo?] = [:]
    private static let lock = NSLock()

    /// Runs ffprobe (cached by path and modification time unless `useCache` is false).
    public static func info(url: URL, useCache: Bool = true) -> AudioInfo? {
        let mtime = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = url.path + "|\(mtime)"
        if useCache { lock.lock(); let c = cache[key]; lock.unlock(); if let c { return c } }
        var out: AudioInfo?
        if let ffprobe = ExternalTools.ffprobe,
           let r = try? ExternalTools.run(ffprobe, ["-v", "error", "-print_format", "json", "-show_format", "-show_streams", "-show_chapters", url.path]),
           r.status == 0 { out = parse(r.stdout) }
        if useCache { lock.lock(); cache[key] = .some(out); lock.unlock() }
        return out
    }
}

/// Detects copy-protected audiobooks (Audible AAX/AAXC, FairPlay M4P/M4B). These are never imported or put on a device.
public enum DRMCheck {
    public static let protectedExtensions: Set<String> = ["aax", "aaxc", "m4p"]
    static let protectedTags: Set<String> = ["drms", "drmi", "enca", "encv", "aavd", "aaxc"]
    static let protectedCodecs: Set<String> = ["aax", "aaxc", "aavd"]
    static let mp4Family: Set<String> = ["m4a", "m4b", "mp4", "m4p", "aax", "aaxc"]

    /// Why the file is protected (nil when it is not). `info` comes from ffprobe; nil = unknown, judged by extension only.
    public static func protection(ext: String, info: AudioInfo?) -> String? {
        let e = ext.lowercased()
        if e == "aax" || e == "aaxc" { return "Audible \(e.uppercased()) file" }
        if e == "m4p" { return "FairPlay-protected M4P file" }
        guard let i = info else { return nil }
        if protectedTags.contains(i.codecTag) { return i.codecTag == "aavd" ? "Audible-protected audio (aavd)" : "FairPlay/DRM-protected audio (\(i.codecTag))" }
        if protectedCodecs.contains(i.codecName) { return "Audible-protected audio (\(i.codecName))" }
        return nil
    }

    /// From ffprobe JSON (unit-testable).
    public static func protection(ext: String, ffprobeJSON: Data) -> String? {
        protection(ext: ext, info: AudioProbe.parse(ffprobeJSON))
    }

    /// Checks a file on disk (runs ffprobe for MP4-family files).
    public static func protection(url: URL) -> String? {
        let e = url.pathExtension.lowercased()
        if protectedExtensions.contains(e) { return protection(ext: e, info: nil) }
        guard mp4Family.contains(e) else { return nil }
        return protection(ext: e, info: AudioProbe.info(url: url))
    }
}

public enum ImportError: Error, LocalizedError {
    case protected(String, String)
    public var errorDescription: String? {
        switch self {
        case .protected(let name, let why): return "\(name) is copy-protected (\(why)) and can't be added. Glir doesn't handle DRM-protected audiobooks."
        }
    }
}

// MARK: - Format policy

public enum AudiobookPolicy {
    public static let mp4Passthrough: Set<String> = ["m4b", "m4a", "mp4"]

    /// Non-protected AAC in an MP4 container is copied bit-for-bit (with an `.m4a` name). Everything else is converted.
    public static func canCopy(ext: String, info: AudioInfo?) -> Bool {
        guard mp4Passthrough.contains(ext.lowercased()) else { return false }
        guard let i = info, !i.codecName.isEmpty else { return true }   // unknown (not probed): assume AAC
        return i.codecName == "aac"
    }

    /// Reason this track must not be synced (DRM), nil when fine.
    public static func protection(_ t: Track, mediaRoot: URL?) -> String? {
        let ext = t.fileExtension
        if DRMCheck.protectedExtensions.contains(ext) { return DRMCheck.protection(ext: ext, info: nil) }
        guard let root = mediaRoot, DRMCheck.mp4Family.contains(ext) else { return nil }
        return DRMCheck.protection(ext: ext, info: AudioProbe.info(url: root.appendingPathComponent(t.relativePath)))
    }
}

public enum AudiobookAction: Equatable {
    case copy            // bit-for-bit, named .m4a
    case aac(Int)        // converted to AAC M4A
    case merge(Int)      // several files merged into one chapter-marked AAC M4A
}

/// One file that ends up on the device: a whole book (single or merged) or one part of an un-merged book.
public struct BookUnit {
    public var tracks: [Track]
    public var action: AudiobookAction
    public var path: String
    public var variant: String
    public var lead: Track { tracks[0] }
    public var sourceSize: Int64 { tracks.reduce(0) { $0 + $1.fileSize } }
    public var sourceModified: Date { tracks.map(\.dateModified).max() ?? Date() }
    public var estimatedSize: Int64 {
        switch action {
        case .copy: return sourceSize
        case .aac(let k), .merge(let k): return Int64(tracks.reduce(0) { $0 + $1.duration } * Double(k) * 125) + 8_000
        }
    }
}

public enum AudiobookPlanner {
    static func fnv(_ s: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return String(h, radix: 16)
    }

    /// Hash of everything a merged file depends on (track ids, modification times, sizes, bit rate).
    public static func mergeKey(_ tracks: [Track], kbps: Int) -> String {
        fnv(tracks.map { "\($0.id ?? 0):\(Int64($0.dateModified.timeIntervalSince1970 * 1000)):\($0.fileSize)" }.joined(separator: ",") + "|\(kbps)")
    }

    public static func ordered(_ tracks: [Track]) -> [Track] {
        tracks.sorted { a, b in
            if (a.discNumber ?? 1) != (b.discNumber ?? 1) { return (a.discNumber ?? 1) < (b.discNumber ?? 1) }
            if (a.trackNumber ?? 0) != (b.trackNumber ?? 0) { return (a.trackNumber ?? 0) < (b.trackNumber ?? 0) }
            return a.relativePath.localizedStandardCompare(b.relativePath) == .orderedAscending
        }
    }

    /// Groups books, drops protected files and decides per device file what happens to it.
    public static func units(for tracks: [Track], options: AudiobookOptions, profile: DeviceProfile, nested: Bool,
                             mediaRoot: URL?) -> (units: [BookUnit], protected: [(Track, String)]) {
        var protected: [(Track, String)] = []
        var groups: [String: [Track]] = [:]
        var keys: [String] = []
        for t in tracks {
            if let why = AudiobookPolicy.protection(t, mediaRoot: mediaRoot) { protected.append((t, why)); continue }
            let k = albumKey(t) + "\u{1}" + t.series
            if groups[k] == nil { keys.append(k) }
            groups[k, default: []].append(t)
        }
        keys.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        var units: [BookUnit] = []
        for k in keys {
            let members = ordered(groups[k]!)
            if members.count >= 2 && options.combine {
                let path = profile.devicePath(for: members[0], nestedBooks: nested, extensionOverride: "m4a", single: true)
                units.append(BookUnit(tracks: members, action: .merge(options.kbps), path: path,
                                      variant: "merge-\(options.kbps)-" + mergeKey(members, kbps: options.kbps)))
                continue
            }
            for t in members {
                let path = profile.devicePath(for: t, nestedBooks: nested, extensionOverride: "m4a", single: members.count == 1)
                let info = mediaRoot.flatMap { AudioProbe.info(url: $0.appendingPathComponent(t.relativePath)) }
                if AudiobookPolicy.canCopy(ext: t.fileExtension, info: info) {
                    units.append(BookUnit(tracks: [t], action: .copy, path: path, variant: "m4a-copy"))
                } else {
                    units.append(BookUnit(tracks: [t], action: .aac(options.kbps), path: path, variant: "aac-\(options.kbps)"))
                }
            }
        }
        return (units, protected)
    }
}

// MARK: - MP4 series tag

public enum MP4Series {
    /// MP4 has no standard series atom ffmpeg can write, so the series travels in Grouping as "Series #N".
    public static func grouping(for t: Track) -> String {
        guard !t.series.isEmpty else { return t.grouping }
        return t.seriesPart.map { "\(t.series) #\($0)" } ?? t.series
    }
    /// "Series #3" -> ("Series", 3).
    public static func parse(_ g: String) -> (String, Int)? {
        guard let r = g.range(of: #"^(.+?)\s*#(\d{1,4})$"#, options: .regularExpression) else { return nil }
        let s = String(g[r])
        guard let hash = s.lastIndex(of: "#"), let n = Int(s[s.index(after: hash)...]) else { return nil }
        let name = s[..<hash].trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : (name, n)
    }
}

// MARK: - Inference from file paths

public struct InferredBook: Equatable {
    public var author: String?
    public var series: String?
    public var seriesPart: Int?
    public var album: String?
    public var title: String?
}

public enum PathInference {
    /// "3 - The Title" / "03. The Title" -> (3, "The Title").
    public static func numbered(_ name: String) -> (Int, String)? {
        guard let r = name.range(of: #"^\d{1,3}\s*(?:-|–|\.|_)\s*\S.*$"#, options: .regularExpression), r.lowerBound == name.startIndex else { return nil }
        var digits = ""
        var rest = Substring(name)
        while let c = rest.first, c.isNumber { digits.append(c); rest = rest.dropFirst() }
        let title = rest.drop { $0 == " " || $0 == "-" || $0 == "–" || $0 == "." || $0 == "_" }.trimmingCharacters(in: .whitespaces)
        guard let n = Int(digits), !title.isEmpty else { return nil }
        return (n, title)
    }

    /// `dirs` are the folders above the file (outermost first), `stem` the file name without extension.
    public static func infer(dirs: [String], stem: String) -> InferredBook {
        var b = InferredBook()
        let d = Array(dirs.suffix(3))
        if d.count == 3 {                       // Author / Series / N - Title
            b.author = d[0]; b.series = d[1]
            if let (n, t) = numbered(d[2]) { b.seriesPart = n; b.album = t } else { b.album = d[2] }
        } else if d.count == 2 {                // Author / Book  (or Author / Series with "N - Title" files)
            b.author = d[0]
            if let (n, t) = numbered(d[1]) { b.seriesPart = n; b.album = t }
            else if let (n, t) = numbered(stem) { b.series = d[1]; b.seriesPart = n; b.album = t }
            else { b.album = d[1] }
        } else if d.count == 1 {
            if let (n, t) = numbered(d[0]) { b.seriesPart = n; b.album = t } else { b.album = d[0] }
        }
        if let (_, t) = numbered(stem), b.album == t || b.album == nil { b.title = t } else { b.title = stem }
        if b.album == nil { b.album = b.title }
        return b
    }

    /// From a path: the folders below an `Audiobooks` folder if there is one, else the two folders above the file.
    public static func infer(url: URL) -> InferredBook {
        let comps = url.deletingLastPathComponent().pathComponents.filter { $0 != "/" }
        let stem = url.deletingPathExtension().lastPathComponent
        if let i = comps.lastIndex(where: { $0.caseInsensitiveCompare("Audiobooks") == .orderedSame }) {
            return infer(dirs: Array(comps[(i + 1)...]), stem: stem)
        }
        return infer(dirs: Array(comps.suffix(2)), stem: stem)
    }

    /// Fills empty author/book/title/series fields of a freshly imported audiobook from where the file was.
    public static func fill(_ t: inout Track, from url: URL, tagHadTitle: Bool) {
        let i = infer(url: url)
        if t.artist.isEmpty && t.albumArtist.isEmpty, let a = i.author { t.artist = a; t.albumArtist = a }
        if t.album.isEmpty, let a = i.album { t.album = a }
        if !tagHadTitle, let title = i.title { t.title = title }
        if t.series.isEmpty, let s = i.series { t.series = s }
        if t.seriesPart == nil, let p = i.seriesPart { t.seriesPart = p }
    }
}

public enum AudiobookDetector {
    /// m4a/m4b/mp3 anywhere under a folder called `Audiobooks` is an audiobook.
    public static func isUnderAudiobooksFolder(_ url: URL) -> Bool {
        guard ["m4a", "m4b", "mp3"].contains(url.pathExtension.lowercased()) else { return false }
        return url.deletingLastPathComponent().pathComponents.contains { $0.caseInsensitiveCompare("Audiobooks") == .orderedSame }
    }
    /// A long, chaptered .m4a probably is a book (offered in a prompt; never applied silently).
    public static func isCandidate(ext: String, chapters: Int, duration: Double) -> Bool {
        ext.lowercased() == "m4a" && chapters >= 3 && duration > 3600
    }
    public static func isCandidate(url: URL) -> Bool {
        guard url.pathExtension.lowercased() == "m4a", let i = AudioProbe.info(url: url, useCache: false) else { return false }
        return isCandidate(ext: "m4a", chapters: i.chapterCount, duration: i.duration)
    }
}

// MARK: - Encoding (Sync Cache)

public enum AudiobookEncoder {
    public static func aacArgs(kbps: Int) -> [String] {
        ["-c:a", Transcoder.aacCodec, "-b:a", "\(kbps)k"] + (kbps <= 64 ? ["-ac", "1"] : [])
    }

    /// ffmpeg arguments that turn any audio file into a tagged AAC M4A keeping tags, chapters and cover.
    public static func convertArgs(source: URL, out: URL, kbps: Int, cover: Bool, keepMetadata: Bool = true) -> [String] {
        var a = ["-nostdin", "-y", "-loglevel", "error", "-i", source.path, "-map", "0:a:0"]
        a += cover ? ["-map", "0:v:0?", "-c:v", "copy", "-disposition:v:0", "attached_pic"] : ["-vn"]
        a += keepMetadata ? ["-map_metadata", "0", "-map_chapters", "0"] : ["-map_metadata", "-1", "-map_chapters", "-1"]
        return a + aacArgs(kbps: kbps) + ["-movflags", "+faststart", "-f", "ipod", out.path]
    }

    static func escape(_ s: String) -> String {
        var o = ""
        for c in s { if "=;#\\\n".contains(c) { o.append("\\") }; o.append(c) }
        return o
    }

    /// ffmetadata text: book tags plus one chapter per part.
    public static func ffmetadata(book: Track, parts: [(title: String, duration: Double)]) -> String {
        var s = ";FFMETADATA1\n"
        func add(_ k: String, _ v: String) { if !v.isEmpty { s += "\(k)=\(escape(v))\n" } }
        add("title", FileNaming.bookTitle(book)); add("album", FileNaming.bookTitle(book))
        add("artist", book.artist.isEmpty ? FileNaming.bookAuthor(book) : book.artist)
        add("album_artist", FileNaming.bookAuthor(book))
        add("genre", book.genre.isEmpty ? "Audiobook" : book.genre)
        add("date", book.year.map(String.init) ?? "")
        add("grouping", MP4Series.grouping(for: book))
        add("comment", book.comment)
        var t = 0.0
        for p in parts {
            let start = Int((t * 1000).rounded()), end = Int(((t + p.duration) * 1000).rounded())
            s += "[CHAPTER]\nTIMEBASE=1/1000\nSTART=\(start)\nEND=\(max(end, start + 1))\ntitle=\(escape(p.title))\n"
            t += p.duration
        }
        return s
    }

    /// "Chapter title" for a merged part: the track's title, or "Part N" when it has none or only repeats the book title.
    public static func partTitle(_ t: Track, index: Int, bookTitle: String) -> String {
        let title = t.title.trimmingCharacters(in: .whitespaces)
        return title.isEmpty || title == bookTitle ? "Part \(index + 1)" : title
    }

    public static func concatList(_ files: [URL]) -> String {
        files.map { "file '" + $0.path.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: "\n") + "\n"
    }
}

extension TranscodeCache {
    public func aacURL(for t: Track, kbps: Int) -> URL {
        folder.appendingPathComponent("ab-\(t.id ?? 0)-\(Int64(t.dateModified.timeIntervalSince1970 * 1000))-\(kbps).m4a")
    }
    public func mergedURL(for tracks: [Track], kbps: Int) -> URL {
        folder.appendingPathComponent("abm-\(tracks.first?.id ?? 0)-\(AudiobookPlanner.mergeKey(tracks, kbps: kbps)).m4a")
    }
    private func dropStale(prefix: String, keeping keep: String) {
        let fm = FileManager.default
        for n in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where n.hasPrefix(prefix) && n != keep {
            try? fm.removeItem(at: folder.appendingPathComponent(n))
        }
    }
    private func size(_ u: URL) -> Int64? {
        guard let n = (try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? NSNumber)?.int64Value, n > 0 else { return nil }
        return n
    }

    /// One file as AAC M4A (tags, chapters and cover kept), cached.
    public func ensureAAC(track t: Track, kbps: Int, mediaRoot: URL) throws -> URL {
        let out = aacURL(for: t, kbps: kbps)
        if size(out) != nil { return out }
        try convert(source: mediaRoot.appendingPathComponent(t.relativePath), to: out, kbps: kbps, keepMetadata: true)
        dropStale(prefix: "ab-\(t.id ?? 0)-", keeping: out.lastPathComponent)
        return out
    }

    func convert(source: URL, to out: URL, kbps: Int, keepMetadata: Bool) throws {
        let fm = FileManager.default
        guard let ffmpeg = ExternalTools.ffmpeg else { throw ExternalTools.ToolError.missing("ffmpeg") }
        try fm.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = out.deletingLastPathComponent().appendingPathComponent(".tmp-" + UUID().uuidString + ".m4a")
        defer { try? fm.removeItem(at: tmp) }
        var r = try ExternalTools.run(ffmpeg, AudiobookEncoder.convertArgs(source: source, out: tmp, kbps: kbps, cover: keepMetadata, keepMetadata: keepMetadata))
        if r.status != 0 || !fm.fileExists(atPath: tmp.path) {   // odd cover streams: retry without them
            try? fm.removeItem(at: tmp)
            r = try ExternalTools.run(ffmpeg, AudiobookEncoder.convertArgs(source: source, out: tmp, kbps: kbps, cover: false, keepMetadata: keepMetadata))
        }
        guard r.status == 0, fm.fileExists(atPath: tmp.path) else { throw ExternalTools.ToolError.failed("ffmpeg", r.stderr) }
        if fm.fileExists(atPath: out.path) { try fm.removeItem(at: out) }
        try fm.moveItem(at: tmp, to: out)
    }

    /// All parts as one M4A with a chapter per part, cached by track ids + modification times + bit rate.
    public func ensureMerged(tracks: [Track], kbps: Int, mediaRoot: URL) throws -> URL {
        let fm = FileManager.default
        let out = mergedURL(for: tracks, kbps: kbps)
        if size(out) != nil { return out }
        guard let ffmpeg = ExternalTools.ffmpeg, let book = tracks.first else { throw ExternalTools.ToolError.missing("ffmpeg") }
        let work = fm.temporaryDirectory.appendingPathComponent("glir-merge-" + UUID().uuidString)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        var parts: [URL] = []
        var meta: [(title: String, duration: Double)] = []
        let bookTitle = FileNaming.bookTitle(book)
        for (i, t) in tracks.enumerated() {
            let p = work.appendingPathComponent(String(format: "part-%03d.m4a", i))
            try convert(source: mediaRoot.appendingPathComponent(t.relativePath), to: p, kbps: kbps, keepMetadata: false)
            parts.append(p)
            let d = AudioProbe.info(url: p, useCache: false)?.duration ?? t.duration
            meta.append((AudiobookEncoder.partTitle(t, index: i, bookTitle: bookTitle), d))
        }
        let list = work.appendingPathComponent("list.txt"), metaFile = work.appendingPathComponent("meta.txt")
        try AudiobookEncoder.concatList(parts).write(to: list, atomically: true, encoding: .utf8)
        try AudiobookEncoder.ffmetadata(book: book, parts: meta).write(to: metaFile, atomically: true, encoding: .utf8)
        var args = ["-nostdin", "-y", "-loglevel", "error", "-f", "concat", "-safe", "0", "-i", list.path, "-i", metaFile.path]
        var coverURL: URL?
        for t in tracks where t.hasArtwork {
            if let art = ArtworkReader.artwork(mediaRoot.appendingPathComponent(t.relativePath)),
               let jpg = ArtworkResizer.deviceJPEG(art, maxPixels: 800) {
                let c = work.appendingPathComponent("cover.jpg"); try jpg.write(to: c); coverURL = c; break
            }
        }
        if let c = coverURL { args += ["-i", c.path] }
        args += ["-map", "0:a", "-map_metadata", "1", "-map_chapters", "1"]
        if coverURL != nil { args += ["-map", "2:v", "-disposition:v:0", "attached_pic"] }
        args += ["-c", "copy", "-movflags", "+faststart", "-f", "ipod"]
        let tmp = work.appendingPathComponent("merged.m4a")
        let r = try ExternalTools.run(ffmpeg, args + [tmp.path])
        guard r.status == 0, fm.fileExists(atPath: tmp.path) else { throw ExternalTools.ToolError.failed("ffmpeg", r.stderr) }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        if fm.fileExists(atPath: out.path) { try fm.removeItem(at: out) }
        try fm.copyItem(at: tmp, to: out)
        dropStale(prefix: "abm-\(book.id ?? 0)-", keeping: out.lastPathComponent)
        return out
    }
}

// MARK: - Junk cleanup

public enum JunkCleaner {
    /// Files Glir may delete inside the folders it manages. Nothing else is ever removed.
    public static func isJunk(_ name: String) -> Bool {
        let l = name.lowercased()
        if l == ".ds_store" || l == "thumbs.db" || l == "desktop.ini" || l.hasPrefix("._") { return true }
        return (l.hasPrefix(".glir-") || l.hasPrefix(".crate-")) && l.hasSuffix(".tmp")
    }

    /// Removes junk files under `folder`; returns how many, and the folders they were in.
    @discardableResult
    public static func clean(folder: URL, dirs: inout Set<URL>) -> Int {
        let fm = FileManager.default
        var n = 0
        // (FileManager's enumerator hides AppleDouble "._" files on some volumes, so list folders by hand.)
        func walk(_ dir: URL) {
            let listed = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            // macOS hides "._X" while "X" exists, so look for those companions explicitly
            let hidden = listed.filter { !$0.hasPrefix("._") && !listed.contains("._" + $0) && fm.fileExists(atPath: dir.appendingPathComponent("._" + $0).path) }.map { "._" + $0 }
            for name in listed + hidden {
                let u = dir.appendingPathComponent(name)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: u.path, isDirectory: &isDir) || isJunk(name) else { continue }
                if isDir.boolValue { walk(u); continue }
                if isJunk(name), (try? fm.removeItem(at: u)) != nil { n += 1; dirs.insert(dir) }
            }
        }
        walk(folder)
        return n
    }

    /// Removes `dir` and its parents (up to, not including, `top`) while they are empty.
    public static func pruneEmpty(from dir: URL, stopAt top: URL) {
        let fm = FileManager.default
        var d = dir.standardizedFileURL
        let stop = top.standardizedFileURL.path
        while d.path.hasPrefix(stop + "/") {
            guard let c = try? fm.contentsOfDirectory(atPath: d.path), c.isEmpty else { break }
            try? fm.removeItem(at: d)
            d = d.deletingLastPathComponent()
        }
    }
}

// MARK: - Adopt an existing drive

public struct DeviceBookFile: Equatable {
    public var path: String      // relative to the volume root
    public var size: Int64
    public var duration: Double?
    public var inferred: InferredBook
    public init(path: String, size: Int64, duration: Double?, inferred: InferredBook) {
        self.path = path; self.size = size; self.duration = duration; self.inferred = inferred
    }
}

public struct AdoptMatch {
    public var file: DeviceBookFile
    public var tracks: [Track]
    public var reason: String
}

public struct AdoptResult {
    public var matched: [AdoptMatch] = []
    public var unmatched: [DeviceBookFile] = []
}

public enum AdoptScanner {
    static func norm(_ s: String?) -> String {
        (s ?? "").folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber }
    }

    /// Audio files in the device's audiobook folder that Glir didn't put there (read-only).
    public static func scan(volume root: URL, profile: DeviceProfile, manifest: SyncManifest,
                            duration: ((URL) -> Double?)? = nil) -> [DeviceBookFile] {
        let fm = FileManager.default
        let root = root.resolvingSymlinksInPath()
        let top = root.appendingPathComponent(profile.audiobookFolder, isDirectory: true)
        let owned = Set(manifest.tracks.values.map { $0.path.lowercased() })
        guard let e = fm.enumerator(at: top, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: [.skipsHiddenFiles]) else { return [] }
        var out: [DeviceBookFile] = []
        let exts = LibraryImporter.audioExtensions.union(["mp4"])
        while let u0 = e.nextObject() as? URL {
            let u = u0.resolvingSymlinksInPath()
            guard exts.contains(u.pathExtension.lowercased()), !JunkCleaner.isJunk(u.lastPathComponent) else { continue }
            let rel = String(u.path.dropFirst(root.path.count + 1))
            if owned.contains(rel.lowercased()) { continue }
            let size = Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            let below = Array(u.deletingLastPathComponent().pathComponents.dropFirst(top.pathComponents.count))
            out.append(DeviceBookFile(path: rel, size: size, duration: duration?(u),
                                      inferred: PathInference.infer(dirs: below, stem: u.deletingPathExtension().lastPathComponent)))
        }
        return out.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    /// ffprobe duration, for matching by length.
    public static func probeDuration(_ u: URL) -> Double? { AudioProbe.info(url: u, useCache: false).map(\.duration) }

    /// Matches device files to library books: series + part, title (+ author), or duration within 2 s.
    public static func match(files: [DeviceBookFile], library: [Track], claimed: Set<Int64> = []) -> AdoptResult {
        struct Book { var tracks: [Track]; var duration: Double }
        var byKey: [String: [Track]] = [:]
        for t in library where t.isAudiobook && !claimed.contains(t.id ?? -1) { byKey[albumKey(t) + "\u{1}" + t.series, default: []].append(t) }
        let books = byKey.values.map { Book(tracks: AudiobookPlanner.ordered($0), duration: $0.reduce(0) { $0 + $1.duration }) }
        var hits: [Int: [(DeviceBookFile, String)]] = [:]     // book index -> files
        var unmatched: [DeviceBookFile] = []
        func authorOK(_ f: DeviceBookFile, _ b: Book) -> Bool {
            guard let fa = f.inferred.author, !fa.isEmpty else { return true }
            return norm(fa) == norm(FileNaming.bookAuthor(b.tracks[0]))
        }
        for f in files {
            var found: (Int, String)?
            for (i, b) in books.enumerated() where found == nil {
                let t = b.tracks[0]
                if let p = f.inferred.seriesPart, !t.series.isEmpty, t.seriesPart == p, norm(f.inferred.series) == norm(t.series), authorOK(f, b) { found = (i, "series") }
            }
            for (i, b) in books.enumerated() where found == nil {
                let t = b.tracks[0]
                let names = [FileNaming.bookTitle(t), t.title]
                if names.contains(where: { !$0.isEmpty && norm($0) == norm(f.inferred.album) }) && authorOK(f, b)
                    && (f.inferred.seriesPart == nil || t.seriesPart == nil || f.inferred.seriesPart == t.seriesPart) { found = (i, "title") }
            }
            if found == nil, let d = f.duration, d > 0 {
                for (i, b) in books.enumerated() where found == nil {
                    if abs(b.duration - d) <= 2 || (b.tracks.count == 1 && abs(b.tracks[0].duration - d) <= 2) { found = (i, "length") }
                }
            }
            if let (i, why) = found { hits[i, default: []].append((f, why)) } else { unmatched.append(f) }
        }
        var result = AdoptResult()
        for (i, fs) in hits.sorted(by: { $0.key < $1.key }) {
            let b = books[i]
            let sorted = fs.sorted { $0.0.path.localizedStandardCompare($1.0.path) == .orderedAscending }
            if sorted.count == 1 {
                result.matched.append(AdoptMatch(file: sorted[0].0, tracks: b.tracks, reason: sorted[0].1))
            } else if sorted.count == b.tracks.count {
                for (k, f) in sorted.enumerated() { result.matched.append(AdoptMatch(file: f.0, tracks: [b.tracks[k]], reason: f.1)) }
            } else {
                unmatched += sorted.map(\.0)       // ambiguous: leave them alone
            }
        }
        result.matched.sort { $0.file.path.localizedStandardCompare($1.file.path) == .orderedAscending }
        result.unmatched = unmatched.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return result
    }

    /// Records the matches in the manifest as owned (path + size only; nothing on the device is touched).
    public static func commit(_ r: AdoptResult, into manifest: inout SyncManifest) {
        for m in r.matched {
            guard let lead = m.tracks.first, let id = lead.id else { continue }
            manifest.tracks[String(id)] = .init(path: m.file.path, sourceSize: m.tracks.reduce(0) { $0 + $1.fileSize },
                                                sourceModified: m.tracks.map(\.dateModified).max() ?? Date(),
                                                deviceSize: m.file.size, variant: "adopted", autofill: nil,
                                                members: m.tracks.count > 1 ? m.tracks.compactMap(\.id) : nil)
        }
    }
}
