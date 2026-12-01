import Foundation

/// Encodes audio into one of the formats Glir imports as (see `EncoderSetting`), with tags and art.
public enum Transcoder {
    /// AudioToolbox's AAC encoder when this ffmpeg has it (macOS builds), else ffmpeg's native one.
    nonisolated(unsafe) static var _aac: String?
    public static var aacCodec: String {
        if let a = _aac { return a }
        var name = "aac"
        if let ffmpeg = ExternalTools.ffmpeg,
           let r = try? ExternalTools.run(ffmpeg, ["-hide_banner", "-encoders"]),
           String(decoding: r.stdout, as: UTF8.self).contains(" aac_at ") { name = "aac_at" }
        _aac = name
        return name
    }

    /// Text tags as ffmpeg `-metadata` arguments (used for AIFF/WAV ID3 chunks).
    static func metadataArgs(_ tag: ID3Tag) -> [String] {
        func pair(_ a: Int?, _ b: Int?) -> String? {
            guard let a else { return nil }
            return b.map { "\(a)/\($0)" } ?? "\(a)"
        }
        let items: [(String, String?)] = [
            ("title", tag.title), ("artist", tag.artist), ("album_artist", tag.albumArtist), ("album", tag.album),
            ("genre", tag.genre), ("composer", tag.composer), ("comment", tag.comment),
            ("date", tag.year.map(String.init)), ("track", pair(tag.trackNumber, tag.trackCount)),
            ("disc", pair(tag.discNumber, tag.discCount)), ("compilation", tag.compilation ? "1" : nil),
        ]
        return items.flatMap { k, v in v.map { ["-metadata", "\(k)=\($0)"] } ?? [] }
    }

    /// The complete ffmpeg command line for `setting` (pure; unit-tested).
    public static func arguments(source: URL, out: URL, setting: EncoderSetting, tag: ID3Tag) -> [String] {
        var a = ["-nostdin", "-y", "-loglevel", "error", "-i", source.path, "-map", "0:a:0", "-vn"]
        a += setting.ffmpegArgs
        a += ["-map_metadata", "-1"]
        switch setting.fileExtension {
        case "mp3": a += ["-id3v2_version", "0", "-write_id3v1", "0"]
        case "aiff", "wav": a += metadataArgs(tag) + ["-write_id3v2", "1", "-id3v2_version", "3"]
        default: break
        }
        return a + [out.path]
    }

    /// Encodes `source` into `dir` and tags it: ID3v2.3 for MP3, MP4 atoms (via `MP4Tagger`) for M4A,
    /// an ID3 chunk for AIFF/WAV (text only, no cover art).
    public static func encode(source: URL, tag: ID3Tag, setting: EncoderSetting, in dir: URL, ffmpeg: URL) throws -> URL {
        let fm = FileManager.default
        let out = dir.appendingPathComponent("converted." + setting.fileExtension)
        try? fm.removeItem(at: out)
        let r = try ExternalTools.run(ffmpeg, arguments(source: source, out: out, setting: setting, tag: tag))
        guard r.status == 0, fm.fileExists(atPath: out.path) else { throw ExternalTools.ToolError.failed("ffmpeg", r.stderr) }
        switch setting.fileExtension {
        case "mp3": try ID3Writer.write(tag, to: out)
        case "m4a":
            var t = Track(relativePath: "x.m4a")
            t.apply(tag)
            try MP4Tagger.write(t, artwork: tag.artwork.map { .set($0) } ?? .keep, to: out)
        default: break
        }
        return out
    }
}
