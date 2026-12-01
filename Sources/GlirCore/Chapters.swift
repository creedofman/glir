import Foundation

public struct Chapter: Equatable, Hashable {
    public var title: String
    public var start: Double
    public var end: Double?
    public init(title: String, start: Double, end: Double? = nil) { self.title = title; self.start = start; self.end = end }
}

public enum ChapterList {
    /// Index of the chapter containing `time` (the last one starting at or before it).
    public static func index(at time: Double, in ch: [Chapter]) -> Int? {
        guard !ch.isEmpty else { return nil }
        var found = 0
        for (i, c) in ch.enumerated() where c.start <= time + 0.05 { found = i }
        return found
    }

    /// Start of the next chapter, nil on the last one.
    public static func next(after time: Double, in ch: [Chapter]) -> Double? {
        guard let i = index(at: time, in: ch), i + 1 < ch.count else { return nil }
        return ch[i + 1].start
    }

    /// Like a CD player: more than `restartAfter` seconds into a chapter restarts it, otherwise the one before.
    public static func previous(before time: Double, in ch: [Chapter], restartAfter: Double = 3) -> Double? {
        guard let i = index(at: time, in: ch) else { return nil }
        if time - ch[i].start > restartAfter || i == 0 { return ch[i].start }
        return ch[i - 1].start
    }

    public static func formatTime(_ t: Double) -> String {
        let s = Int(max(0, t).rounded(.down))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    /// Fills missing end times from the next start / total duration.
    public static func closed(_ ch: [Chapter], duration: Double) -> [Chapter] {
        var out = ch.sorted { $0.start < $1.start }
        for i in out.indices where out[i].end == nil { out[i].end = i + 1 < out.count ? out[i + 1].start : (duration > 0 ? duration : nil) }
        return out
    }
}

/// Reads chapter lists from M4B/M4A: the Nero `chpl` atom natively, anything else (QuickTime chapter tracks) via ffprobe.
public enum ChapterReader {
    public static func read(url: URL, duration: Double = 0) -> [Chapter] {
        let ext = url.pathExtension.lowercased()
        guard ["m4b", "m4a", "mp4", "aac"].contains(ext) else { return [] }
        if let moov = moovBox(url: url), let ch = parseChpl(inMoov: moov), !ch.isEmpty { return ChapterList.closed(ch, duration: duration) }
        if let ffprobe = ExternalTools.ffprobe,
           let r = try? ExternalTools.run(ffprobe, ["-v", "error", "-print_format", "json", "-show_chapters", url.path]), r.status == 0 {
            return ChapterList.closed(parseFFprobe(r.stdout), duration: duration)
        }
        return []
    }

    // MARK: ffprobe

    public static func parseFFprobe(_ data: Data) -> [Chapter] {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = o["chapters"] as? [[String: Any]] else { return [] }
        var out: [Chapter] = []
        for (i, c) in arr.enumerated() {
            guard let s = (c["start_time"] as? String).flatMap(Double.init) ?? (c["start_time"] as? Double) else { continue }
            let e = (c["end_time"] as? String).flatMap(Double.init) ?? (c["end_time"] as? Double)
            let tags = c["tags"] as? [String: Any]
            let title = (tags?["title"] as? String) ?? (tags?.first { $0.key.lowercased() == "title" }?.value as? String) ?? "Chapter \(i + 1)"
            out.append(Chapter(title: title, start: s, end: e))
        }
        return out
    }

    // MARK: MP4 boxes

    /// Reads the `moov` box (first 64-bit-safe walk of the top level) without loading the whole file.
    static func moovBox(url: URL) -> Data? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        var pos: UInt64 = 0
        while pos + 8 <= size {
            try? h.seek(toOffset: pos)
            guard let head = try? h.read(upToCount: 16), head.count >= 8 else { return nil }
            var len = UInt64(be32(head, 0))
            let type = String(decoding: head[head.startIndex + 4 ..< head.startIndex + 8], as: UTF8.self)
            var headerLen: UInt64 = 8
            if len == 1, head.count >= 16 { len = be64(head, 8); headerLen = 16 }
            if len == 0 { len = size - pos }
            if len < headerLen { return nil }
            if type == "moov" {
                guard len - headerLen < 64_000_000 else { return nil }
                try? h.seek(toOffset: pos + headerLen)
                return try? h.read(upToCount: Int(len - headerLen))
            }
            pos += len
        }
        return nil
    }

    static func be32(_ d: Data, _ o: Int) -> UInt32 {
        let b = d.startIndex + o
        return (UInt32(d[b]) << 24) | (UInt32(d[b + 1]) << 16) | (UInt32(d[b + 2]) << 8) | UInt32(d[b + 3])
    }
    static func be64(_ d: Data, _ o: Int) -> UInt64 { (UInt64(be32(d, o)) << 32) | UInt64(be32(d, o + 4)) }

    /// Finds `udta/chpl` inside a moov payload and decodes it.
    public static func parseChpl(inMoov moov: Data) -> [Chapter]? {
        guard let udta = child(moov, "udta"), let chpl = child(udta, "chpl") else { return nil }
        return parseChplPayload(chpl)
    }

    static func child(_ d: Data, _ name: String) -> Data? {
        var p = 0
        while p + 8 <= d.count {
            let len = Int(be32(d, p))
            let type = String(decoding: d[d.startIndex + p + 4 ..< d.startIndex + p + 8], as: UTF8.self)
            guard len >= 8, p + len <= d.count else { return nil }
            if type == name { return Data(d[d.startIndex + p + 8 ..< d.startIndex + p + len]) }
            p += len
        }
        return nil
    }

    /// chpl payload: version(1) flags(3) [reserved(4) if version 1] count(1) then {start u64 in 100 ns, len u8, title}.
    public static func parseChplPayload(_ d: Data) -> [Chapter]? {
        guard d.count >= 5 else { return nil }
        var p = 0
        let version = d[d.startIndex]
        p = 4
        if version == 1 { p += 4 }
        guard p < d.count else { return nil }
        let count = Int(d[d.startIndex + p]); p += 1
        var out: [Chapter] = []
        for _ in 0..<count {
            guard p + 9 <= d.count else { break }
            let start = Double(be64(d, p)) / 10_000_000; p += 8
            let n = Int(d[d.startIndex + p]); p += 1
            guard p + n <= d.count else { break }
            let title = String(decoding: d[d.startIndex + p ..< d.startIndex + p + n], as: UTF8.self); p += n
            out.append(Chapter(title: title, start: start))
        }
        return out
    }
}
