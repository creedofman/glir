import Foundation

/// MP3 down-conversions made for device sync, cached so re-syncs are fast.
/// File name = track id + modification time + bit rate, so an edited or re-encoded setting never reuses a stale file.
public final class TranscodeCache: @unchecked Sendable {
    public let folder: URL
    public init(folder: URL) { self.folder = folder }

    /// `~/Music/Glir/Sync Cache` (inside the library folder).
    public static var `default`: TranscodeCache { TranscodeCache(folder: LibraryPaths.root.appendingPathComponent("Sync Cache", isDirectory: true)) }

    public func fileName(for t: Track, kbps: Int) -> String {
        "\(t.id ?? 0)-\(Int64(t.dateModified.timeIntervalSince1970 * 1000))-\(kbps).mp3"
    }
    public func url(for t: Track, kbps: Int) -> URL { folder.appendingPathComponent(fileName(for: t, kbps: kbps)) }

    public func cachedSize(for t: Track, kbps: Int) -> Int64? {
        let u = url(for: t, kbps: kbps)
        guard let n = (try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? NSNumber)?.int64Value, n > 0 else { return nil }
        return n
    }

    /// The converted file, creating it with ffmpeg if needed. Older conversions of the same track are removed.
    public func ensure(track t: Track, kbps: Int, mediaRoot: URL) throws -> URL {
        let fm = FileManager.default
        let out = url(for: t, kbps: kbps)
        if cachedSize(for: t, kbps: kbps) != nil { return out }
        guard let ffmpeg = ExternalTools.ffmpeg else { throw ExternalTools.ToolError.missing("ffmpeg") }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let tmp = folder.appendingPathComponent(".tmp-" + UUID().uuidString + ".mp3")
        defer { try? fm.removeItem(at: tmp) }
        let src = mediaRoot.appendingPathComponent(t.relativePath)
        let r = try ExternalTools.run(ffmpeg, ["-nostdin", "-y", "-loglevel", "error", "-i", src.path, "-map", "0:a:0", "-vn",
                                               "-map_metadata", "-1", "-c:a", "libmp3lame", "-b:a", "\(kbps)k",
                                               "-write_id3v2", "0", "-f", "mp3", tmp.path])
        guard r.status == 0, fm.fileExists(atPath: tmp.path) else { throw ExternalTools.ToolError.failed("ffmpeg", r.stderr) }
        if fm.fileExists(atPath: out.path) { try fm.removeItem(at: out) }
        try fm.moveItem(at: tmp, to: out)
        // drop stale versions of this track (other mtime or rate)
        let prefix = "\(t.id ?? 0)-"
        for n in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where n.hasPrefix(prefix) && n != out.lastPathComponent {
            try? fm.removeItem(at: folder.appendingPathComponent(n))
        }
        return out
    }

    public var totalBytes: Int64 {
        let fm = FileManager.default
        return ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).reduce(0) { sum, n in
            sum + ((try? fm.attributesOfItem(atPath: folder.appendingPathComponent(n).path)[.size] as? NSNumber)?.int64Value ?? 0)
        }
    }

    public func clear() { try? FileManager.default.removeItem(at: folder) }
}
