import Foundation

public enum DiscKind: String, CaseIterable, Codable {
    case audioCD, mp3CD, dataDisc
    public var displayName: String {
        switch self {
        case .audioCD: return "Audio CD"
        case .mp3CD: return "MP3 CD"
        case .dataDisc: return "Data Disc"
        }
    }
}

/// Blank-disc sizes. Audio capacity is in seconds; data capacity in bytes (2048-byte sectors).
public enum DiscCapacity: String, CaseIterable, Codable {
    case cd74, cd80, dvd
    public var displayName: String {
        switch self { case .cd74: return "CD-R 74 min (650 MB)"; case .cd80: return "CD-R 80 min (700 MB)"; case .dvd: return "DVD-R (4.7 GB)" }
    }
    public var audioSectors: Int {
        switch self { case .cd74: return 74 * 60 * 75; case .cd80: return 80 * 60 * 75; case .dvd: return 0 }
    }
    public var dataBytes: Int64 {
        switch self { case .cd74: return 681_984_000; case .cd80: return 737_280_000; case .dvd: return 4_700_000_000 }
    }
}

public struct DiscOptions: Equatable {
    public var kind: DiscKind = .audioCD
    /// Silence between songs on an audio CD, in seconds (iTunes default 2; 0 = none, for gapless albums).
    public var gapSeconds: Int = 2
    public var soundCheck = false
    public var cdText = true
    public var capacity: DiscCapacity = .cd80
    public var volumeName = "Glir Disc"
    public init() {}
}

public struct DiscTrack: Equatable {
    public var track: Track
    public var number: Int            // 1-based on the disc
    public var startSector: Int       // of the audio (index 01), counting from the first track's start
    public var lengthSectors: Int
    public var pregapSectors: Int     // silence before this track (0 for the first)
    public var gainDB: Double
}

public enum DiscPlanner {
    public static let maxAudioTracks = 99
    public static let audioFrameBytes = CDAudio.bytesPerSector

    public static func sectors(_ seconds: Double) -> Int { Int((seconds * 75).rounded(.up)) }

    /// Bytes a song takes on an MP3 CD or data disc: non-MP3 songs are converted to 256 kbps MP3 for MP3 CDs.
    public static func bytes(_ t: Track, kind: DiscKind) -> Int64 {
        if kind == .mp3CD && t.fileExtension != "mp3" { return Int64(t.duration * 256_000 / 8) }
        return t.fileSize
    }

    /// Whether `tracks` fit on one disc.
    public static func fits(_ tracks: [Track], options o: DiscOptions) -> Bool {
        switch o.kind {
        case .audioCD:
            return tracks.count <= maxAudioTracks && totalSectors(tracks, gapSeconds: o.gapSeconds) <= o.capacity.audioSectors
        case .mp3CD, .dataDisc:
            return tracks.reduce(Int64(0)) { $0 + bytes($1, kind: o.kind) } <= o.capacity.dataBytes
        }
    }

    public static func totalSectors(_ tracks: [Track], gapSeconds: Int) -> Int {
        tracks.reduce(0) { $0 + sectors($1.duration) } + max(0, tracks.count - 1) * gapSeconds * 75
    }

    /// Splits the list, in order, into as few discs as possible without reordering. A song bigger than a disc gets its own (over-full) disc.
    public static func split(_ tracks: [Track], options o: DiscOptions) -> [[Track]] {
        var discs: [[Track]] = []
        var cur: [Track] = []
        for t in tracks {
            if !cur.isEmpty && !fits(cur + [t], options: o) { discs.append(cur); cur = [] }
            cur.append(t)
        }
        if !cur.isEmpty { discs.append(cur) }
        return discs
    }

    /// Track layout of an audio CD: every song's start sector, length and gap before it.
    public static func layout(_ tracks: [Track], options o: DiscOptions) -> [DiscTrack] {
        var pos = 0
        return tracks.enumerated().map { i, t in
            let gap = i == 0 ? 0 : o.gapSeconds * 75
            pos += gap
            let len = sectors(t.duration)
            defer { pos += len }
            return DiscTrack(track: t, number: i + 1, startSector: pos, lengthSectors: len, pregapSectors: gap,
                             gainDB: TrackGain.db(for: t, soundCheck: o.soundCheck))
        }
    }

    /// "Minutes:seconds" for capacity messages.
    public static func minutes(sectors: Int) -> String {
        let s = sectors / 75
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// CUE sheet with CD-Text fields, referencing the staged master (`MOTOROLA` = big-endian samples).
    public static func cueSheet(layout: [DiscTrack], title: String, performer: String, cdText: Bool, file: String) -> String {
        func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "'") + "\"" }
        func msf(_ sectors: Int) -> String { String(format: "%02d:%02d:%02d", sectors / 4500, sectors / 75 % 60, sectors % 75) }
        var s = ""
        if cdText { s += "TITLE \(q(title))\nPERFORMER \(q(performer))\n" }
        s += "FILE \(q(file)) MOTOROLA\n"
        for d in layout {
            s += String(format: "  TRACK %02d AUDIO\n", d.number)
            if cdText { s += "    TITLE \(q(d.track.title))\n    PERFORMER \(q(d.track.artist.isEmpty ? performer : d.track.artist))\n" }
            if d.pregapSectors > 0 { s += "    INDEX 00 \(msf(d.startSector - d.pregapSectors))\n" }
            s += "    INDEX 01 \(msf(d.startSector))\n"
        }
        return s
    }
}

public struct DiscStageResult {
    public var kind: DiscKind
    public var folder: URL
    public var image: URL?            // .cdr master (audio) or .iso (MP3 / data)
    public var files: [URL]           // per-track AIFFs (audio) or the files that go on the disc
    public var layout: [DiscTrack]    // audio only
    public var cue: URL?
}

/// Builds everything a burn needs in a folder: the per-song CD-format files, a disc image and the track list.
/// The burner (or a dry run) takes it from there, so tests never touch a real disc.
public enum DiscStager {
    public enum StageError: Error, LocalizedError {
        case failed(String)
        public var errorDescription: String? { if case .failed(let s) = self { return s } else { return nil } }
    }

    public static func stage(_ tracks: [Track], options o: DiscOptions, mediaRoot: URL, into out: URL,
                             title: String, artist: String, progress: (Int, Int) -> Void = { _, _ in }) throws -> DiscStageResult {
        let fm = FileManager.default
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        guard let ffmpeg = ExternalTools.ffmpeg else { throw ExternalTools.ToolError.missing("ffmpeg") }
        switch o.kind {
        case .audioCD:
            let layout = DiscPlanner.layout(tracks, options: o)
            let dir = out.appendingPathComponent("Tracks", isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var master = Data()
            var files: [URL] = []
            for (i, d) in layout.enumerated() {
                progress(i + 1, layout.count)
                let src = mediaRoot.appendingPathComponent(d.track.relativePath)
                let raw = dir.appendingPathComponent(String(format: "%02d.pcm", d.number))
                var filter = "aresample=44100"
                if abs(d.gainDB) > 0.01 { filter += String(format: ",volume=%.2fdB,alimiter=limit=0.89:level=disabled", d.gainDB) }
                let r = try ExternalTools.run(ffmpeg, ["-nostdin", "-y", "-loglevel", "error", "-i", src.path, "-map", "0:a:0", "-vn",
                                                       "-af", filter, "-ac", "2", "-ar", "44100", "-f", "s16be", raw.path])
                guard r.status == 0, var pcm = try? Data(contentsOf: raw) else { throw StageError.failed("Couldn't convert “\(d.track.title)”: \(r.stderr)") }
                try? fm.removeItem(at: raw)
                let pad = (CDAudio.bytesPerSector - pcm.count % CDAudio.bytesPerSector) % CDAudio.bytesPerSector
                pcm.append(Data(count: pad))      // whole sectors
                master.append(Data(count: d.pregapSectors * CDAudio.bytesPerSector))
                master.append(pcm)
                let aiff = dir.appendingPathComponent(String(format: "%02d %@.aiff", d.number, FileNaming.sanitize(d.track.title, maxLength: 60)))
                try CDAudio.aiff(wrappingPCM: pcm).write(to: aiff)
                files.append(aiff)
            }
            let image = out.appendingPathComponent("Audio CD.cdr")
            try master.write(to: image)
            let cue = out.appendingPathComponent("Audio CD.cue")
            try DiscPlanner.cueSheet(layout: layout, title: title, performer: artist, cdText: o.cdText, file: image.lastPathComponent)
                .write(to: cue, atomically: true, encoding: .utf8)
            return DiscStageResult(kind: .audioCD, folder: out, image: image, files: files, layout: layout, cue: cue)

        case .mp3CD, .dataDisc:
            let content = out.appendingPathComponent("Contents", isDirectory: true)
            try? fm.removeItem(at: content)
            try fm.createDirectory(at: content, withIntermediateDirectories: true)
            var files: [URL] = []
            for (i, t) in tracks.enumerated() {
                progress(i + 1, tracks.count)
                let src = mediaRoot.appendingPathComponent(t.relativePath)
                var rel = FileNaming.relativePath(for: t, ext: t.fileExtension.isEmpty ? "mp3" : t.fileExtension)
                if o.kind == .mp3CD { rel = (rel as NSString).deletingPathExtension + ".mp3" }
                rel = FileNaming.unique(rel) { fm.fileExists(atPath: content.appendingPathComponent($0).path) }
                let dest = content.appendingPathComponent(rel)
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                if o.kind == .mp3CD && t.fileExtension != "mp3" {
                    let r = try ExternalTools.run(ffmpeg, ["-nostdin", "-y", "-loglevel", "error", "-i", src.path, "-map", "0:a:0", "-vn",
                                                           "-c:a", "libmp3lame", "-b:a", "256k", "-map_metadata", "0", "-id3v2_version", "3", dest.path])
                    guard r.status == 0 else { throw StageError.failed("Couldn't convert “\(t.title)”: \(r.stderr)") }
                } else {
                    try fm.copyItem(at: src, to: dest)
                }
                files.append(dest)
            }
            var image: URL?
            if FileManager.default.isExecutableFile(atPath: "/usr/bin/hdiutil") {
                let iso = out.appendingPathComponent("\(FileNaming.sanitize(o.volumeName, maxLength: 32)).iso")
                try? fm.removeItem(at: iso)
                let hd = try ExternalTools.run(URL(fileURLWithPath: "/usr/bin/hdiutil"), [
                    "makehybrid", "-iso", "-joliet", "-default-volume-name", String(FileNaming.sanitize(o.volumeName, maxLength: 32)),
                    "-o", iso.path, content.path])
                guard hd.status == 0 else { throw StageError.failed("hdiutil: \(hd.stderr)") }
                image = iso.pathExtension == "iso" && fm.fileExists(atPath: iso.path) ? iso : out.appendingPathComponent(iso.lastPathComponent + ".iso")
            }
            return DiscStageResult(kind: o.kind, folder: out, image: image, files: files, layout: [], cue: nil)
        }
    }
}
