import Foundation

/// The metadata Glir reads and writes. Written to files as ID3v2.3, the most widely supported
/// version on hardware players.
public struct ID3Tag: Equatable {
    public var title: String?
    public var artist: String?
    public var albumArtist: String?
    public var album: String?
    public var genre: String?
    public var composer: String?
    public var comment: String?
    public var year: Int?
    public var trackNumber: Int?
    public var trackCount: Int?
    public var discNumber: Int?
    public var discCount: Int?
    public var compilation: Bool = false
    public var sortTitle: String?
    public var sortArtist: String?
    public var sortAlbumArtist: String?
    public var sortAlbum: String?
    public var sortComposer: String?
    public var grouping: String?
    /// Audiobook series (TXXX `GLIR_SERIES` / `GLIR_SERIES_PART`, or MP4 Grouping "Series #N").
    public var series: String?
    public var seriesPart: Int?
    public var narrator: String?
    public var bpm: Int?
    public var lyrics: String?
    public var artwork: Data?
    public var artworkMIME: String?

    public init() {}
}

// MARK: - Reading

public enum ID3Reader {
    /// Reads ID3v2.2/2.3/2.4 (falling back to ID3v1). Returns nil if the file has no tag.
    public static func read(url: URL) -> ID3Tag? {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        let header = [UInt8](fh.readData(ofLength: 10))
        if header.count == 10, header[0] == 0x49, header[1] == 0x44, header[2] == 0x33 {
            let size = syncsafe(header, 6)
            let body = [UInt8](fh.readData(ofLength: size))
            if let tag = parseV2(major: header[3], flags: header[5], body: body) { return tag }
        }
        return readV1(fh)
    }

    /// Parses a complete tag (header + body) from memory. Used by tests.
    public static func read(data: Data) -> ID3Tag? {
        let b = [UInt8](data)
        guard b.count >= 10, b[0] == 0x49, b[1] == 0x44, b[2] == 0x33 else { return nil }
        let size = min(syncsafe(b, 6), b.count - 10)
        return parseV2(major: b[3], flags: b[5], body: Array(b[10..<(10 + size)]))
    }

    static func syncsafe(_ b: [UInt8], _ o: Int) -> Int {
        (Int(b[o] & 0x7f) << 21) | (Int(b[o+1] & 0x7f) << 14) | (Int(b[o+2] & 0x7f) << 7) | Int(b[o+3] & 0x7f)
    }

    static func bigEndian(_ b: [UInt8], _ o: Int, _ n: Int) -> Int {
        var v = 0
        for i in 0..<n { v = (v << 8) | Int(b[o + i]) }
        return v
    }

    static func deunsync(_ b: [UInt8]) -> [UInt8] {
        var out = [UInt8](); out.reserveCapacity(b.count)
        var i = 0
        while i < b.count {
            out.append(b[i])
            if b[i] == 0xFF, i + 1 < b.count, b[i+1] == 0x00 { i += 2 } else { i += 1 }
        }
        return out
    }

    static let v22Map: [String: String] = [
        "TT2": "TIT2", "TP1": "TPE1", "TP2": "TPE2", "TAL": "TALB", "TCO": "TCON", "TCM": "TCOM",
        "TYE": "TYER", "TRK": "TRCK", "TPA": "TPOS", "COM": "COMM", "PIC": "PIC", "TCP": "TCMP",
        "TST": "TSOT", "TSP": "TSOP", "TS2": "TSO2", "TSA": "TSOA", "TSC": "TSOC", "TT1": "TIT1", "TBP": "TBPM", "ULT": "USLT",
    ]

    /// Splits a tag body into (frame id, payload). v2.2 ids are mapped to v2.3 names; v2.4 frame
    /// unsynchronisation/data-length flags are undone; compressed/encrypted frames are skipped.
    static func splitFrames(major: UInt8, flags: UInt8, body raw: [UInt8]) -> [(String, [UInt8])] {
        guard major >= 2 && major <= 4 else { return [] }
        var body = raw
        if flags & 0x80 != 0 && major < 4 { body = deunsync(body) }
        var pos = 0
        if flags & 0x40 != 0 && major >= 3, body.count >= 4 {
            pos = major == 3 ? 4 + bigEndian(body, 0, 4) : syncsafe(body, 0)
        }
        var frames: [(String, [UInt8])] = []
        let hdr = major == 2 ? 6 : 10
        while pos + hdr <= body.count {
            if body[pos] == 0 { break }   // padding
            let idLen = major == 2 ? 3 : 4
            guard let id = String(bytes: body[pos..<(pos + idLen)], encoding: .ascii),
                  id.allSatisfy({ $0.isUppercase || $0.isNumber }) else { break }
            let size: Int
            switch major {
            case 2: size = bigEndian(body, pos + 3, 3)
            case 3: size = bigEndian(body, pos + 4, 4)
            default: size = syncsafe(body, pos + 4)
            }
            let start = pos + hdr
            let end = min(start + size, body.count)
            guard size >= 0, start <= end else { break }
            var data = Array(body[start..<end])
            if major == 4 {
                let f2 = body[pos + 9]
                if f2 & 0x0C != 0 { pos = end; continue }   // compressed / encrypted: skip
                if f2 & 0x02 != 0 { data = deunsync(data) }
                if f2 & 0x01 != 0, data.count >= 4 { data.removeFirst(4) }
            } else if major == 3 {
                let f2 = body[pos + 9]
                if f2 & 0xC0 != 0 { pos = end; continue }   // compressed / encrypted
                if f2 & 0x20 != 0, !data.isEmpty { data.removeFirst() } // grouping id
            }
            frames.append((major == 2 ? (v22Map[id] ?? id) : id, data))
            pos = end
        }
        return frames
    }

    /// All frames of a file's ID3v2 tag, with the tag's major version.
    public static func rawFrames(url: URL) -> (major: UInt8, frames: [(String, [UInt8])])? {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        let header = [UInt8](fh.readData(ofLength: 10))
        guard header.count == 10, header[0] == 0x49, header[1] == 0x44, header[2] == 0x33 else { return nil }
        let body = [UInt8](fh.readData(ofLength: syncsafe(header, 6)))
        return (header[3], splitFrames(major: header[3], flags: header[5], body: body))
    }

    static func parseV2(major: UInt8, flags: UInt8, body raw: [UInt8]) -> ID3Tag? {
        let frames = splitFrames(major: major, flags: flags, body: raw)
        guard !frames.isEmpty else { return nil }

        var tag = ID3Tag()
        var comments: [(String, String)] = []
        var pictures: [(UInt8, String, Data)] = []
        for (id, data) in frames {
            switch id {
            case "TIT2": tag.title = text(data)
            case "TPE1": tag.artist = text(data)
            case "TPE2": tag.albumArtist = text(data)
            case "TALB": tag.album = text(data)
            case "TCOM": tag.composer = text(data)
            case "TCON": tag.genre = text(data).map(Genres.resolve)
            case "TYER", "TDRC", "TORY", "TDOR":
                if tag.year == nil, let s = text(data), s.count >= 4 { tag.year = Int(s.prefix(4)) }
            case "TRCK": (tag.trackNumber, tag.trackCount) = numberPair(text(data))
            case "TPOS": (tag.discNumber, tag.discCount) = numberPair(text(data))
            case "TCMP": tag.compilation = (text(data) ?? "") == "1"
            case "TSOT": tag.sortTitle = text(data)
            case "TSOP": tag.sortArtist = text(data)
            case "TSO2": tag.sortAlbumArtist = text(data)
            case "TSOA": tag.sortAlbum = text(data)
            case "TSOC": tag.sortComposer = text(data)
            case "TIT1": tag.grouping = text(data)
            case "TXXX":
                if let e = data.first {
                    let (d, v) = splitTerminated(data[1...], encoding: e)
                    let desc = decode(d, encoding: e).uppercased(), val = decode(v, encoding: e).trimmingCharacters(in: .whitespaces)
                    if desc == "GLIR_SERIES", !val.isEmpty { tag.series = val }
                    if desc == "GLIR_SERIES_PART" { tag.seriesPart = Int(val) }
                    if desc == "NARRATOR", !val.isEmpty { tag.narrator = val }
                }
            case "TBPM": tag.bpm = text(data).flatMap { Int($0.split(separator: ".").first ?? "") }
            case "USLT": if tag.lyrics == nil, let l = lyricsFrame(data) { tag.lyrics = l }
            case "COMM": if let c = commentFrame(data) { comments.append(c) }
            case "APIC": if let p = apicFrame(data) { pictures.append(p) }
            case "PIC":  if let p = picV22Frame(data) { pictures.append(p) }
            default: break
            }
        }
        if !comments.isEmpty {
            tag.comment = (comments.first { $0.0.isEmpty } ?? comments.first { !$0.0.hasPrefix("iTun") })?.1
        }
        if let pic = pictures.first(where: { $0.0 == 3 }) ?? pictures.first {
            tag.artworkMIME = pic.1
            tag.artwork = pic.2
        }
        return tag
    }

    // MARK: frame helpers

    static func decode(_ bytes: ArraySlice<UInt8>, encoding: UInt8) -> String {
        let b = Array(bytes)
        let s: String?
        switch encoding {
        case 1:
            if b.count >= 2, (b[0] == 0xFF && b[1] == 0xFE) || (b[0] == 0xFE && b[1] == 0xFF) {
                s = String(bytes: b, encoding: .utf16)
            } else {
                s = String(bytes: b, encoding: .utf16LittleEndian)
            }
        case 2: s = String(bytes: b, encoding: .utf16BigEndian)
        case 3: s = String(bytes: b, encoding: .utf8)
        default: s = String(bytes: b, encoding: .isoLatin1)
        }
        return s ?? ""
    }

    /// Splits at the encoding-appropriate null terminator.
    static func splitTerminated(_ b: ArraySlice<UInt8>, encoding: UInt8) -> (ArraySlice<UInt8>, ArraySlice<UInt8>) {
        if encoding == 1 || encoding == 2 {
            var i = b.startIndex
            while i + 1 < b.endIndex {
                if b[i] == 0 && b[i+1] == 0 { return (b[b.startIndex..<i], b[(i+2)...]) }
                i += 2
            }
            return (b, [])
        } else {
            if let i = b.firstIndex(of: 0) { return (b[b.startIndex..<i], b[(i+1)...]) }
            return (b, [])
        }
    }

    static func text(_ data: [UInt8]) -> String? {
        guard let enc = data.first else { return nil }
        let s = decode(data[1...], encoding: enc)
        let first = s.split(separator: "\0", omittingEmptySubsequences: true).first.map(String.init) ?? ""
        let trimmed = first.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func numberPair(_ s: String?) -> (Int?, Int?) {
        guard let s else { return (nil, nil) }
        let parts = s.split(separator: "/").map { Int($0.trimmingCharacters(in: .whitespaces)) }
        let a = parts.first ?? nil
        let b = parts.count > 1 ? parts[1] : nil
        return (a.flatMap { $0 > 0 ? $0 : nil }, b.flatMap { $0 > 0 ? $0 : nil })
    }

    static func commentFrame(_ d: [UInt8]) -> (String, String)? {
        guard d.count > 4 else { return nil }
        let enc = d[0]
        let (desc, rest) = splitTerminated(d[4...], encoding: enc)
        let text = decode(rest, encoding: enc).trimmingCharacters(in: CharacterSet(charactersIn: "\0").union(.whitespacesAndNewlines))
        guard !text.isEmpty else { return nil }
        return (decode(desc, encoding: enc), text)
    }

    /// USLT: encoding, language, descriptor, text.
    static func lyricsFrame(_ d: [UInt8]) -> String? {
        guard d.count > 4 else { return nil }
        let enc = d[0]
        let (_, rest) = splitTerminated(d[4...], encoding: enc)
        let t = decode(rest, encoding: enc).trimmingCharacters(in: CharacterSet(charactersIn: "\0").union(.whitespacesAndNewlines))
        return t.isEmpty ? nil : t
    }

    static func apicFrame(_ d: [UInt8]) -> (UInt8, String, Data)? {
        guard d.count > 4 else { return nil }
        let enc = d[0]
        let (mime, r1) = splitTerminated(d[1...], encoding: 0)
        guard let type = r1.first else { return nil }
        let (_, img) = splitTerminated(r1.dropFirst(), encoding: enc)
        guard !img.isEmpty else { return nil }
        var m = String(bytes: mime, encoding: .isoLatin1) ?? "image/jpeg"
        if !m.contains("/") { m = "image/" + m.lowercased() }
        return (type, m, Data(img))
    }

    static func picV22Frame(_ d: [UInt8]) -> (UInt8, String, Data)? {
        guard d.count > 6 else { return nil }
        let enc = d[0]
        let fmt = String(bytes: d[1...3], encoding: .isoLatin1)?.uppercased() ?? "JPG"
        let type = d[4]
        let (_, img) = splitTerminated(d[5...], encoding: enc)
        guard !img.isEmpty else { return nil }
        return (type, fmt == "PNG" ? "image/png" : "image/jpeg", Data(img))
    }

    // MARK: ID3v1

    static func readV1(_ fh: FileHandle) -> ID3Tag? {
        guard let end = try? fh.seekToEnd(), end >= 128 else { return nil }
        try? fh.seek(toOffset: end - 128)
        let b = [UInt8](fh.readData(ofLength: 128))
        guard b.count == 128, b[0] == 0x54, b[1] == 0x41, b[2] == 0x47 else { return nil }
        func field(_ r: Range<Int>) -> String? {
            let s = (String(bytes: b[r], encoding: .isoLatin1) ?? "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "\0 "))
            return s.isEmpty ? nil : s
        }
        var t = ID3Tag()
        t.title = field(3..<33); t.artist = field(33..<63); t.album = field(63..<93)
        t.year = field(93..<97).flatMap { Int($0) }
        if b[125] == 0 && b[126] != 0 {
            t.trackNumber = Int(b[126]); t.comment = field(97..<125)
        } else {
            t.comment = field(97..<127)
        }
        if Int(b[127]) < Genres.v1.count { t.genre = Genres.v1[Int(b[127])] }
        return t
    }
}

// MARK: - Writing

public enum ID3Writer {
    /// Replaces any existing ID3v2/ID3v1 tags in an MP3 file with a fresh ID3v2.3 tag.
    public static func write(_ tag: ID3Tag, to url: URL) throws {
        let original = try Data(contentsOf: url)
        var out = build(tag)
        out.append(stripTags(original))
        try out.write(to: url, options: .atomic)
    }

    /// Returns the audio portion of an MP3 with leading ID3v2 tag(s) and trailing ID3v1 tag removed.
    public static func stripTags(_ data: Data) -> Data {
        let b = [UInt8](data)
        var start = 0
        while start + 10 <= b.count, b[start] == 0x49, b[start+1] == 0x44, b[start+2] == 0x33 {
            var len = 10 + ID3Reader.syncsafe(b, start + 6)
            if b[start + 5] & 0x10 != 0 { len += 10 }   // v2.4 footer
            start += len
        }
        var end = b.count
        if end - start >= 128, b[end-128] == 0x54, b[end-127] == 0x41, b[end-126] == 0x47 { end -= 128 }
        guard start < end else { return Data() }
        return Data(b[start..<end])
    }

    /// Frames Glir writes itself; everything else in an existing tag is carried over on edit.
    static let managedFrames: Set<String> = ["TIT2", "TPE1", "TPE2", "TALB", "TCON", "TCOM", "TYER", "TDRC", "TDAT",
                                             "TIME", "TORY", "TDOR", "TRCK", "TPOS", "TCMP", "APIC", "PIC",
                                             "TSOT", "TSOP", "TSO2", "TSOA", "TSOC", "TIT1", "TBPM", "USLT"]

    /// Rewrites the tag of an MP3 in place, keeping frames Glir doesn't manage
    /// (lyrics, ReplayGain, sort orders, MusicBrainz ids, play counters, named comments, …).
    public static func update(_ tag: ID3Tag, at url: URL) throws {
        var extra: [(String, Data)] = []
        if let (major, frames) = ID3Reader.rawFrames(url: url), major >= 3 {
            for (id, data) in frames where !managedFrames.contains(id) {
                if id == "TXXX", data.count > 1 {
                    let (d, _) = ID3Reader.splitTerminated(data[1...], encoding: data[0])
                    if ["GLIR_SERIES", "GLIR_SERIES_PART", "NARRATOR"].contains(ID3Reader.decode(d, encoding: data[0]).uppercased()) { continue }
                }
                if id == "COMM", let c = ID3Reader.commentFrame(data), c.0.isEmpty { continue }   // the managed comment
                if let f = convertToV23(id: id, data: data, from: major) { extra.append((id, f)) }
            }
        }
        let original = try Data(contentsOf: url)
        var out = build(tag, extraFrames: extra)
        out.append(stripTags(original))
        try out.write(to: url, options: .atomic)
    }

    /// v2.4 allows UTF-8/UTF-16BE text; v2.3 doesn't. Re-encode text-bearing frames when needed.
    static func convertToV23(id: String, data: [UInt8], from major: UInt8) -> Data? {
        guard let enc = data.first else { return nil }
        if major == 3 || !(enc == 2 || enc == 3) { return Data(data) }
        func terminator(_ ascii: Bool) -> Data { ascii ? Data([0]) : Data([0, 0]) }
        switch id {
        case "TXXX", "WXXX":
            let (desc, rest) = ID3Reader.splitTerminated(data[1...], encoding: enc)
            let ds = ID3Reader.decode(desc, encoding: enc), vs = ID3Reader.decode(rest, encoding: enc)
            let ascii = isASCII(ds) && isASCII(vs)
            var d = Data([ascii ? 0 : 1]); d.append(reencodeString(ds, ascii)); d.append(terminator(ascii))
            d.append(id == "WXXX" ? Data(Array(vs.utf8)) : reencodeString(vs, ascii))
            return d
        case "COMM", "USLT":
            guard data.count > 4 else { return nil }
            let lang = Data(data[1...3])
            let (desc, rest) = ID3Reader.splitTerminated(data[4...], encoding: enc)
            let ds = ID3Reader.decode(desc, encoding: enc), vs = ID3Reader.decode(rest, encoding: enc)
            let ascii = isASCII(ds) && isASCII(vs)
            var d = Data([ascii ? 0 : 1]); d.append(lang); d.append(reencodeString(ds, ascii)); d.append(terminator(ascii))
            d.append(reencodeString(vs, ascii))
            return d
        default:
            if id.hasPrefix("T") {
                let s = ID3Reader.decode(data[1...], encoding: enc)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\0")).replacingOccurrences(of: "\0", with: "/")
                return encodeText(s)
            }
            return Data(data)   // binary frames: copy as-is
        }
    }

    static func reencodeString(_ s: String, _ ascii: Bool) -> Data {
        ascii ? Data(Array(s.utf8)) : utf16LEWithBOM(s)
    }

    /// Serializes an ID3v2.3 tag with 1 KB of padding.
    public static func build(_ tag: ID3Tag, padding: Int = 1024, extraFrames: [(String, Data)] = []) -> Data {
        var frames = Data()
        func add(_ id: String, _ value: String?) {
            guard let v = value, !v.isEmpty else { return }
            frames.append(frame(id, encodeText(v)))
        }
        add("TIT2", tag.title)
        add("TPE1", tag.artist)
        add("TPE2", tag.albumArtist)
        add("TALB", tag.album)
        add("TCON", tag.genre)
        add("TCOM", tag.composer)
        add("TYER", tag.year.map { String(format: "%04d", $0) })
        add("TRCK", pair(tag.trackNumber, tag.trackCount))
        add("TPOS", pair(tag.discNumber, tag.discCount))
        if tag.compilation { add("TCMP", "1") }
        add("TSOT", tag.sortTitle); add("TSOP", tag.sortArtist); add("TSO2", tag.sortAlbumArtist)
        add("TSOA", tag.sortAlbum); add("TSOC", tag.sortComposer)
        add("TIT1", tag.grouping)
        add("TBPM", tag.bpm.map(String.init))
        func txxx(_ desc: String, _ value: String?) {
            guard let v = value, !v.isEmpty else { return }
            let ascii = isASCII(desc) && isASCII(v)
            var d = Data([ascii ? 0 : 1]); d.append(reencodeString(desc, ascii)); d.append(ascii ? Data([0]) : Data([0, 0]))
            d.append(reencodeString(v, ascii))
            frames.append(frame("TXXX", d))
        }
        txxx("GLIR_SERIES", tag.series)
        txxx("GLIR_SERIES_PART", tag.seriesPart.map(String.init))
        txxx("NARRATOR", tag.narrator)
        if let l = tag.lyrics, !l.isEmpty {
            var d = Data()
            if isASCII(l) {
                d.append(0); d.append(contentsOf: Array("eng".utf8)); d.append(0)
                d.append(contentsOf: Array(l.utf8))
            } else {
                d.append(1); d.append(contentsOf: Array("eng".utf8))
                d.append(contentsOf: [0xFF, 0xFE, 0, 0])
                d.append(utf16LEWithBOM(l))
            }
            frames.append(frame("USLT", d))
        }
        if let c = tag.comment, !c.isEmpty {
            var d = Data()
            if isASCII(c) {
                d.append(0); d.append(contentsOf: Array("eng".utf8)); d.append(0)
                d.append(contentsOf: Array(c.utf8))
            } else {
                d.append(1); d.append(contentsOf: Array("eng".utf8))
                d.append(contentsOf: [0xFF, 0xFE, 0, 0])
                d.append(utf16LEWithBOM(c))
            }
            frames.append(frame("COMM", d))
        }
        if let art = tag.artwork, !art.isEmpty {
            var d = Data([0])
            d.append(contentsOf: Array(mime(for: art).utf8)); d.append(0)
            d.append(3)   // front cover
            d.append(0)   // empty description
            d.append(art)
            frames.append(frame("APIC", d))
        }
        for (id, payload) in extraFrames { frames.append(frame(id, payload)) }
        let size = frames.count + padding
        var out = Data([0x49, 0x44, 0x33, 3, 0, 0])
        out.append(contentsOf: [UInt8((size >> 21) & 0x7f), UInt8((size >> 14) & 0x7f),
                                UInt8((size >> 7) & 0x7f), UInt8(size & 0x7f)])
        out.append(frames)
        out.append(Data(count: padding))
        return out
    }

    static func pair(_ a: Int?, _ b: Int?) -> String? {
        guard let a else { return nil }
        if let b { return "\(a)/\(b)" }
        return "\(a)"
    }

    static func isASCII(_ s: String) -> Bool { s.unicodeScalars.allSatisfy { $0.value < 0x80 } }

    static func utf16LEWithBOM(_ s: String) -> Data {
        var d = Data([0xFF, 0xFE])
        for u in s.utf16 { d.append(UInt8(u & 0xff)); d.append(UInt8(u >> 8)) }
        return d
    }

    static func encodeText(_ s: String) -> Data {
        if isASCII(s) { var d = Data([0]); d.append(contentsOf: Array(s.utf8)); return d }
        var d = Data([1]); d.append(utf16LEWithBOM(s)); return d
    }

    static func frame(_ id: String, _ payload: Data) -> Data {
        var d = Data(Array(id.utf8))
        let n = payload.count
        d.append(contentsOf: [UInt8((n >> 24) & 0xff), UInt8((n >> 16) & 0xff), UInt8((n >> 8) & 0xff), UInt8(n & 0xff)])
        d.append(contentsOf: [0, 0])
        d.append(payload)
        return d
    }

    public static func mime(for image: Data) -> String {
        image.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? "image/png" : "image/jpeg"
    }
}

// MARK: - Genres

public enum Genres {
    public static let v1: [String] = [
        "Blues", "Classic Rock", "Country", "Dance", "Disco", "Funk", "Grunge", "Hip-Hop", "Jazz", "Metal",
        "New Age", "Oldies", "Other", "Pop", "R&B", "Rap", "Reggae", "Rock", "Techno", "Industrial",
        "Alternative", "Ska", "Death Metal", "Pranks", "Soundtrack", "Euro-Techno", "Ambient", "Trip-Hop",
        "Vocal", "Jazz+Funk", "Fusion", "Trance", "Classical", "Instrumental", "Acid", "House", "Game",
        "Sound Clip", "Gospel", "Noise", "Alternative Rock", "Bass", "Soul", "Punk", "Space", "Meditative",
        "Instrumental Pop", "Instrumental Rock", "Ethnic", "Gothic", "Darkwave", "Techno-Industrial",
        "Electronic", "Pop-Folk", "Eurodance", "Dream", "Southern Rock", "Comedy", "Cult", "Gangsta",
        "Top 40", "Christian Rap", "Pop/Funk", "Jungle", "Native American", "Cabaret", "New Wave",
        "Psychedelic", "Rave", "Showtunes", "Trailer", "Lo-Fi", "Tribal", "Acid Punk", "Acid Jazz", "Polka",
        "Retro", "Musical", "Rock & Roll", "Hard Rock",
    ]

    /// Turns "(17)", "(17)Rock", "17" into "Rock"; passes through anything else.
    public static func resolve(_ s: String) -> String {
        var str = s
        if str.hasPrefix("("), let close = str.firstIndex(of: ")") {
            let num = str[str.index(after: str.startIndex)..<close]
            let rest = str[str.index(after: close)...].trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty { return rest }
            str = String(num)
        }
        if let n = Int(str), n >= 0, n < v1.count { return v1[n] }
        return s
    }
}
