import Foundation

/// Encoder delay / padding of an MP3, from the LAME/Xing info frame or an iTunSMPB comment.
public struct GaplessInfo: Equatable, Sendable {
    public enum Source: Sendable { case lame, iTunSMPB }
    public var delay: Int
    public var padding: Int
    public var source: Source
    /// LAME/Xing: frames in the file × samples per frame (the undecoded length incl. delay and padding).
    public var rawSamples: Int64?
    /// iTunSMPB: the real number of samples.
    public var validSamples: Int64?

    public init(delay: Int, padding: Int, source: Source, rawSamples: Int64? = nil, validSamples: Int64? = nil) {
        self.delay = delay; self.padding = padding; self.source = source
        self.rawSamples = rawSamples; self.validSamples = validSamples
    }

    /// Reads the head of the file (ID3 tag + first frame). Returns nil when there is no usable information.
    public static func read(from url: URL) -> GaplessInfo? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return parse(data)
    }

    public static func parse(_ data: Data) -> GaplessInfo? {
        let bytes = [UInt8](data.prefix(8_000_000))
        var audioStart = 0
        if bytes.count > 10, bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 {
            let size = Int(bytes[6] & 0x7F) << 21 | Int(bytes[7] & 0x7F) << 14 | Int(bytes[8] & 0x7F) << 7 | Int(bytes[9] & 0x7F)
            audioStart = 10 + size
            if let s = parseITunSMPB(bytes[0..<min(audioStart, bytes.count)]) { return s }
        }
        return parseXing(bytes, from: audioStart)
    }

    static func parseITunSMPB(_ tag: ArraySlice<UInt8>) -> GaplessInfo? {
        let key = Array("iTunSMPB".utf8)
        let b = Array(tag)
        guard b.count > key.count, let at = (0...(b.count - key.count)).first(where: { Array(b[$0..<($0 + key.count)]) == key }) else { return nil }
        let after = b[(at + key.count)..<min(b.count, at + key.count + 200)]
        // keep printable ASCII (the text may be UTF-16 or have a BOM/terminators in front)
        let text = String(decoding: after.filter { $0 >= 0x20 && $0 < 0x7F }, as: UTF8.self)
        let hex = text.split(separator: " ").filter { !$0.isEmpty && $0.allSatisfy(\.isHexDigit) }
        guard hex.count >= 4, let d = Int(hex[1], radix: 16), let p = Int(hex[2], radix: 16),
              let n = Int64(hex[3], radix: 16), d >= 0, p >= 0, d + p > 0, d < 20000, p < 20000 else { return nil }
        return GaplessInfo(delay: d, padding: p, source: .iTunSMPB, validSamples: n)
    }

    static func parseXing(_ b: [UInt8], from start: Int) -> GaplessInfo? {
        var i = start
        while i + 4 < b.count, i < start + 4096, !(b[i] == 0xFF && b[i + 1] & 0xE0 == 0xE0) { i += 1 }
        guard i + 4 < b.count else { return nil }
        let h1 = b[i + 1], h3 = b[i + 3]
        let version = (h1 >> 3) & 3          // 3 = MPEG1, 2 = MPEG2, 0 = MPEG2.5
        guard (h1 >> 1) & 3 == 1, version != 1 else { return nil }   // layer III only
        let mono = (h3 >> 6) == 3
        let mpeg1 = version == 3
        let side = mpeg1 ? (mono ? 17 : 32) : (mono ? 9 : 17)
        let crc = h1 & 1 == 0 ? 2 : 0
        let x = i + 4 + crc + side
        guard x + 12 < b.count else { return nil }
        let id = String(decoding: b[x..<(x + 4)], as: UTF8.self)
        guard id == "Xing" || id == "Info" else { return nil }
        func u32(_ o: Int) -> Int64 { Int64(b[o]) << 24 | Int64(b[o + 1]) << 16 | Int64(b[o + 2]) << 8 | Int64(b[o + 3]) }
        let flags = u32(x + 4)
        var p = x + 8
        var frames: Int64?
        if flags & 1 != 0 { frames = u32(p); p += 4 }
        if flags & 2 != 0 { p += 4 }
        if flags & 4 != 0 { p += 100 }
        if flags & 8 != 0 { p += 4 }
        guard p + 24 <= b.count, b[p..<(p + 4)].allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) else { return nil }
        let delay = Int(b[p + 21]) << 4 | Int(b[p + 22] >> 4)
        let padding = Int(b[p + 22] & 0x0F) << 8 | Int(b[p + 23])
        guard delay + padding > 0 else { return nil }
        let raw = frames.map { $0 * (mpeg1 ? 1152 : 576) }
        return GaplessInfo(delay: delay, padding: padding, source: .lame, rawSamples: raw)
    }

    /// Which part of `decodedFrames` is music. macOS's decoder already trims files with a LAME info tag,
    /// so a length that matches the trimmed one is left alone.
    public func trim(decodedFrames n: Int64) -> (start: Int64, count: Int64) {
        let slack: Int64 = 2
        switch source {
        case .lame:
            if let raw = rawSamples {
                let trimmed = raw - Int64(delay) - Int64(padding)
                if abs(n - trimmed) <= slack || n < raw - Int64(delay) { return (0, n) }   // already trimmed
            }
            // LAME's delay is the encoder's; the decoder adds 529 more samples of its own
            let s = Int64(delay) + 529
            let e = max(0, Int64(padding) - 529)
            return clamp(s, n - s - e, n)
        case .iTunSMPB:
            if let v = validSamples {
                if abs(n - v) <= slack { return (0, n) }
                return clamp(Int64(delay), v, n)
            }
            return clamp(Int64(delay), n - Int64(delay) - Int64(padding), n)
        }
    }

    private func clamp(_ start: Int64, _ count: Int64, _ n: Int64) -> (Int64, Int64) {
        let s = min(max(0, start), n)
        return (s, max(0, min(count, n - s)))
    }
}
