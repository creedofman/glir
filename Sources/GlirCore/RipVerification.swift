import Foundation
import CryptoKit

// MARK: - CD audio (AIFF) helpers

/// Reads and writes the 16-bit stereo 44.1 kHz big-endian PCM that macOS presents for CD tracks.
public enum CDAudio {
    public static let bytesPerSector = 2352
    public static let samplesPerSector = 588          // stereo frames

    public enum AIFFError: Error { case notAIFF, noSound }

    /// The raw sample bytes (big-endian, interleaved) of an AIFF.
    public static func pcm(ofAIFF data: Data) throws -> Data {
        let b = [UInt8](data)
        guard b.count > 12, String(decoding: b[0..<4], as: UTF8.self) == "FORM" else { throw AIFFError.notAIFF }
        var i = 12
        while i + 8 <= b.count {
            let id = String(decoding: b[i..<i + 4], as: UTF8.self)
            let size = Int(b[i + 4]) << 24 | Int(b[i + 5]) << 16 | Int(b[i + 6]) << 8 | Int(b[i + 7])
            if id == "SSND" {
                let offset = i + 8 + 8     // skip offset + blockSize fields
                let end = min(b.count, i + 8 + size)
                guard offset <= end else { throw AIFFError.noSound }
                return Data(b[offset..<end])
            }
            i += 8 + size + (size & 1)
        }
        throw AIFFError.noSound
    }

    /// Wraps raw 16-bit stereo 44.1 kHz big-endian PCM in an AIFF container.
    public static func aiff(wrappingPCM pcm: Data) -> Data {
        func be32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 255), UInt8(v >> 16 & 255), UInt8(v >> 8 & 255), UInt8(v & 255)] }
        let frames = pcm.count / 4
        var comm: [UInt8] = [0, 2] + be32(frames) + [0, 16]
        comm += [0x40, 0x0E, 0xAC, 0x44, 0, 0, 0, 0, 0, 0]   // 44100 as an 80-bit extended float
        let ssndSize = 8 + pcm.count
        var out = Data("FORM".utf8)
        out.append(contentsOf: be32(4 + 8 + comm.count + 8 + ssndSize + (ssndSize & 1)))
        out.append(Data("AIFF".utf8))
        out.append(Data("COMM".utf8)); out.append(contentsOf: be32(comm.count)); out.append(contentsOf: comm)
        out.append(Data("SSND".utf8)); out.append(contentsOf: be32(ssndSize)); out.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 0])
        out.append(pcm)
        if ssndSize & 1 == 1 { out.append(0) }
        return out
    }
}

// MARK: - Secure reading

/// How trustworthy a track's samples are after reading them more than once.
public enum ReadOutcome: Equatable {
    /// Two reads were identical (after `attempts` reads in total).
    case consistent(attempts: Int)
    /// No two reads ever agreed; the most common read was used.
    case inconsistent(attempts: Int)
    /// The drive failed to deliver the track.
    case failed(String)

    public var isGood: Bool { if case .consistent = self { return true } else { return false } }
}

public enum SecureReader {
    /// Reads twice and compares; on disagreement keeps reading (up to `maxAttempts` reads) until two reads match.
    /// If none match, returns the read that occurred most often (the first, on a tie) flagged `.inconsistent`.
    public static func readSecurely(maxAttempts: Int = 5, _ fetch: () throws -> Data) -> (data: Data?, outcome: ReadOutcome) {
        var reads: [(hash: SHA256.Digest, data: Data)] = []
        var lastError: Error?
        var attempts = 0
        while attempts < max(2, maxAttempts) {
            attempts += 1
            do {
                let d = try fetch()
                let h = SHA256.hash(data: d)
                if let m = reads.first(where: { $0.hash == h }) { return (m.data, .consistent(attempts: attempts)) }
                reads.append((h, d))
            } catch { lastError = error }
        }
        guard !reads.isEmpty else { return (nil, .failed(lastError?.localizedDescription ?? "unreadable")) }
        return (reads[0].data, .inconsistent(attempts: attempts))
    }

    /// Reads a file without filling the system cache so a second read really goes back to the disc.
    public static func uncachedRead(_ url: URL) throws -> Data {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw CocoaError(.fileReadNoSuchFile) }
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 1 << 20)
        while true {
            let n = Darwin.read(fd, &buf, buf.count)
            if n < 0 { throw CocoaError(.fileReadUnknown) }
            if n == 0 { break }
            out.append(buf, count: n)
        }
        return out
    }
}

// MARK: - AccurateRip

public struct AccurateRipEntry: Equatable {
    public var confidence: Int
    public var crc: UInt32
    public var crc450: UInt32
}

public struct AccurateRipPressing: Equatable {
    public var trackCount: Int
    public var id1: UInt32, id2: UInt32, cddb: UInt32
    public var tracks: [AccurateRipEntry]
}

public enum AccurateRip {
    /// The three IDs of a disc. Offsets are LBA (MusicBrainz offsets minus 150); the lead-out counts as track n+1.
    public static func discIDs(_ toc: CDTOC) -> (id1: UInt32, id2: UInt32, cddb: UInt32) {
        var id1: UInt64 = 0, id2: UInt64 = 0
        for (i, o) in toc.offsets.enumerated() {
            let lba = UInt64(max(0, o - 150))
            id1 += lba
            id2 += max(lba, 1) * UInt64(i + 1)
        }
        let lead = UInt64(max(0, toc.leadout - 150))
        id1 += lead
        id2 += lead * UInt64(toc.offsets.count + 1)
        func digitSum(_ n: Int) -> Int { String(n).compactMap { $0.wholeNumberValue }.reduce(0, +) }
        let n = toc.offsets.map { digitSum($0 / 75) }.reduce(0, +)
        let total = toc.leadout / 75 - (toc.offsets.first ?? 0) / 75
        let cddb = UInt32(truncatingIfNeeded: (n % 255) << 24 | total << 8 | toc.offsets.count)
        return (UInt32(truncatingIfNeeded: id1), UInt32(truncatingIfNeeded: id2), cddb)
    }

    /// `http://www.accuraterip.com/accuraterip/<a>/<b>/<c>/dBAR-NNN-<id1>-<id2>-<cddb>.bin`
    public static func url(for toc: CDTOC) -> URL {
        let ids = discIDs(toc)
        let h = String(format: "%08x", ids.id1)
        let c = Array(h.reversed())    // last three hex digits, least significant first
        let name = String(format: "dBAR-%03d-%08x-%08x-%08x.bin", toc.offsets.count, ids.id1, ids.id2, ids.cddb)
        return URL(string: "http://www.accuraterip.com/accuraterip/\(c[0])/\(c[1])/\(c[2])/\(name)")!
    }

    /// Parses a dBAR response: one or more pressings, each a 13-byte header and 9 bytes per track.
    public static func parse(_ data: Data) -> [AccurateRipPressing] {
        let b = [UInt8](data)
        func le32(_ i: Int) -> UInt32 { UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24 }
        var out: [AccurateRipPressing] = []
        var i = 0
        while i + 13 <= b.count {
            let n = Int(b[i])
            let need = 13 + 9 * n
            guard n > 0, i + need <= b.count else { break }
            var p = AccurateRipPressing(trackCount: n, id1: le32(i + 1), id2: le32(i + 5), cddb: le32(i + 9), tracks: [])
            for t in 0..<n {
                let o = i + 13 + 9 * t
                p.tracks.append(.init(confidence: Int(b[o]), crc: le32(o + 1), crc450: le32(o + 5)))
            }
            out.append(p)
            i += need
        }
        return out
    }

    /// Checksums of a track's samples (`pcm` is big-endian 16-bit stereo, as in the AIFF files).
    /// The first track ignores its first 5 sectors and the last track its last 5, as AccurateRip does,
    /// because drives disagree about the lead-in/lead-out edges.
    public static func checksums(pcm: Data, isFirst: Bool, isLast: Bool) -> (v1: UInt32, v2: UInt32) {
        let b = [UInt8](pcm)
        let frames = b.count / 4
        let skip = 5 * CDAudio.samplesPerSector - 1
        let from = isFirst ? skip : 0
        let to = isLast ? frames - skip - 1 : frames       // exclusive; frames are 1-based multipliers
        var v1: UInt32 = 0, v2: UInt32 = 0
        var i = max(0, from)
        while i < min(to, frames) {
            let o = i * 4
            // AccurateRip sums the CD's little-endian 32-bit words (left in the low half); the AIFF is big-endian
            let l = UInt32(b[o]) << 8 | UInt32(b[o + 1])
            let r = UInt32(b[o + 2]) << 8 | UInt32(b[o + 3])
            let word = l | r << 16
            let prod = UInt64(word) * UInt64(i + 1)
            v1 = v1 &+ UInt32(truncatingIfNeeded: prod)
            v2 = v2 &+ UInt32(truncatingIfNeeded: prod) &+ UInt32(truncatingIfNeeded: prod >> 32)
            i += 1
        }
        return (v1, v2)
    }

    public enum Verdict: Equatable {
        case verified(confidence: Int)
        case notInDatabase
        case mismatch
        case unavailable(String)       // offline etc.

        public var text: String {
            switch self {
            case .verified(let c): return "verified (confidence \(c))"
            case .notInDatabase: return "not in AccurateRip"
            case .mismatch: return "doesn't match AccurateRip"
            case .unavailable: return "AccurateRip unavailable"
            }
        }
    }

    /// Compares a track's checksums with every pressing; the best confidence among matches wins.
    public static func verdict(trackIndex: Int, checksums c: (v1: UInt32, v2: UInt32), pressings: [AccurateRipPressing]) -> Verdict {
        guard !pressings.isEmpty else { return .notInDatabase }
        var best = 0
        for p in pressings where p.tracks.indices.contains(trackIndex) {
            let e = p.tracks[trackIndex]
            if e.crc != 0 || e.crc450 != 0, e.crc == c.v1 || e.crc == c.v2 { best = max(best, e.confidence) }
        }
        return best > 0 ? .verified(confidence: best) : .mismatch
    }

    /// Fetches the disc's entry. Returns `[]` when AccurateRip doesn't know the disc and throws when it can't be reached.
    public static func fetch(_ toc: CDTOC, session: URLSession = .shared) async throws -> [AccurateRipPressing] {
        var req = URLRequest(url: url(for: toc), timeoutInterval: 15)
        req.setValue(MusicBrainzClient.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await session.data(for: req)
        if let h = resp as? HTTPURLResponse {
            if h.statusCode == 404 { return [] }
            guard h.statusCode == 200 else { throw URLError(.badServerResponse) }
        }
        return parse(data)
    }
}

// MARK: - Per-track status and the log

public struct TrackRipStatus: Equatable {
    public var number: Int
    public var title: String
    public var read: ReadOutcome?
    public var accurate: AccurateRip.Verdict?
    public var crc1: UInt32?
    public var crc2: UInt32?

    public init(number: Int, title: String) { self.number = number; self.title = title }

    /// Short text for the CD view.
    public var summary: String {
        if case .failed = read { return "✗ unreadable" }
        if let a = accurate, case .verified(let c) = a { return "✓ verified (\(c))" }
        if let r = read {
            if case .inconsistent = r { return "⚠︎ reads differed" }
            if let a = accurate, a == .mismatch { return "⚠︎ no AccurateRip match" }
            if r.isGood { return "✓ secure" }
        }
        return ""
    }
}

public enum RipLog {
    /// Plain-text log, written beside the library after each rip.
    public static func render(album: String, artist: String, discID: String, date: Date = Date(), secure: Bool,
                              accurateRipNote: String, tracks: [TrackRipStatus]) -> String {
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd HH:mm"; df.locale = Locale(identifier: "en_US_POSIX")
        var s = "Glir rip log — \(df.string(from: date))\n"
        s += "Album: \(album) — \(artist)\nMusicBrainz Disc ID: \(discID)\n"
        s += "Reading: \(secure ? "secure (each track read twice and compared, retried on mismatch)" : "standard")\n"
        s += "AccurateRip: \(accurateRipNote)\n\n"
        for t in tracks {
            s += String(format: "Track %02d  %@\n", t.number, t.title)
            switch t.read {
            case .consistent(let n)?: s += "    Read: consistent (\(n) reads)\n"
            case .inconsistent(let n)?: s += "    Read: INCONSISTENT after \(n) reads\n"
            case .failed(let e)?: s += "    Read: FAILED (\(e))\n"
            case nil: s += "    Read: not compared\n"
            }
            if let c1 = t.crc1, let c2 = t.crc2 { s += String(format: "    CRC: v1 %08X  v2 %08X\n", c1, c2) }
            s += "    AccurateRip: \(t.accurate?.text ?? "not checked")\n"
        }
        let good = tracks.filter { if case .verified = $0.accurate ?? .mismatch { return true } else { return false } }.count
        s += "\n\(good) of \(tracks.count) tracks verified by AccurateRip.\n"
        return s
    }

    public static func fileName(album: String, date: Date = Date()) -> String {
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd HHmm"; df.locale = Locale(identifier: "en_US_POSIX")
        return FileNaming.sanitize(album.isEmpty ? "Unknown Album" : album, maxLength: 80) + " " + df.string(from: date) + ".log"
    }

    @discardableResult
    public static func write(_ text: String, album: String, to folder: URL, date: Date = Date()) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let u = folder.appendingPathComponent(fileName(album: album, date: date))
        try text.write(to: u, atomically: true, encoding: .utf8)
        return u
    }
}

// MARK: - Joining tracks

/// One thing to rip: a single CD track, or several consecutive ones joined into one file.
public struct RipUnit: Equatable {
    public var numbers: [Int]
    public var isJoined: Bool { numbers.count > 1 }
    public var first: Int { numbers[0] }
}

public enum RipPlanner {
    /// Normalises user-chosen joins: only runs of consecutive, included tracks of 2+ survive; overlaps keep the first.
    public static func validJoins(_ joins: [[Int]], tracks: [RipTrack]) -> [[Int]] {
        var used = Set<Int>()
        var out: [[Int]] = []
        let included = Set(tracks.filter(\.include).map(\.number))
        for j in joins.map({ $0.sorted() }).sorted(by: { ($0.first ?? 0) < ($1.first ?? 0) }) {
            guard j.count >= 2, zip(j, j.dropFirst()).allSatisfy({ $1 == $0 + 1 }),
                  j.allSatisfy({ included.contains($0) && !used.contains($0) }) else { continue }
            used.formUnion(j)
            out.append(j)
        }
        return out
    }

    /// Rip units in disc order for the included tracks.
    public static func units(tracks: [RipTrack], joins: [[Int]]) -> [RipUnit] {
        let valid = validJoins(joins, tracks: tracks)
        var firstOf: [Int: [Int]] = [:]
        var inner = Set<Int>()
        for j in valid { firstOf[j[0]] = j; inner.formUnion(j.dropFirst()) }
        return tracks.filter(\.include).compactMap { t in
            if inner.contains(t.number) { return nil }
            return RipUnit(numbers: firstOf[t.number] ?? [t.number])
        }
    }

    /// Gapless concatenation of the tracks' samples.
    public static func concatenate(_ pcm: [Data]) -> Data { pcm.reduce(into: Data()) { $0.append($1) } }
}
