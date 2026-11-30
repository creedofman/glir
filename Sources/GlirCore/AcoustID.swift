import Foundation

/// Audio fingerprint from Chromaprint's `fpcalc` (brew install chromaprint).
public struct Fingerprint: Decodable, Equatable {
    public var duration: Double
    public var fingerprint: String
}

public enum Fingerprinter {
    public static var fpcalc: URL? { ExternalTools.find("fpcalc") }

    public static func fingerprint(_ url: URL) throws -> Fingerprint {
        guard let tool = fpcalc else { throw ExternalTools.ToolError.missing("fpcalc (brew install chromaprint)") }
        let r = try ExternalTools.run(tool, ["-json", "-length", "120", url.path])
        guard r.status == 0, let fp = try? JSONDecoder().decode(Fingerprint.self, from: r.stdout) else {
            throw ExternalTools.ToolError.failed("fpcalc", r.stderr.isEmpty ? "couldn't read the audio" : r.stderr)
        }
        return fp
    }
}

/// One AcoustID result: a recording the audio matched, with how sure the match is.
public struct AcoustIDMatch: Equatable {
    public var score: Double
    public var recordingId: String
    public var title: String
    public var artist: String
    public var releaseGroupIds: [String]
    public var releaseGroupTitles: [String]
}

public enum AcoustIDError: Error, LocalizedError {
    case noKey, service(String), http(Int)
    public var errorDescription: String? {
        switch self {
        case .noKey: return "Add your AcoustID application key in Glir ▸ Settings to identify songs by sound."
        case .service(let m): return "AcoustID: \(m)"
        case .http(let c): return "AcoustID returned HTTP \(c)."
        }
    }
}

/// AcoustID web service (max 3 requests/second).
public actor AcoustIDClient {
    public static let shared = AcoustIDClient()
    private var nextSlot = Date.distantPast
    private let session: URLSession
    public init(session: URLSession = .shared) { self.session = session }

    private func waitForSlot() async {
        let now = Date()
        let slot = max(now, nextSlot)
        nextSlot = slot.addingTimeInterval(0.35)
        let wait = slot.timeIntervalSince(now)
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
    }

    public func lookup(_ fp: Fingerprint, apiKey: String) async throws -> [AcoustIDMatch] {
        guard !apiKey.isEmpty else { throw AcoustIDError.noKey }
        await waitForSlot()
        var req = URLRequest(url: URL(string: "https://api.acoustid.org/v2/lookup")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue(MusicBrainzClient.userAgent, forHTTPHeaderField: "User-Agent")
        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "client", value: apiKey),
            URLQueryItem(name: "meta", value: "recordings releasegroups"),
            URLQueryItem(name: "duration", value: String(Int(fp.duration.rounded()))),
            URLQueryItem(name: "fingerprint", value: fp.fingerprint),
        ]
        req.httpBody = Data((form.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        req.timeoutInterval = 30
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let matches = try Self.parse(data)
        if code != 200 && matches.isEmpty { throw AcoustIDError.http(code) }
        return matches
    }

    /// Parses an AcoustID lookup response into matches, best first.
    public static func parse(_ data: Data) throws -> [AcoustIDMatch] {
        struct Artist: Decodable { var name: String; var joinphrase: String? }
        struct RG: Decodable { var id: String; var title: String? }
        struct Rec: Decodable { var id: String; var title: String?; var artists: [Artist]?; var releasegroups: [RG]? }
        struct Result: Decodable { var score: Double; var recordings: [Rec]? }
        struct Err: Decodable { var message: String }
        struct Resp: Decodable { var status: String; var results: [Result]?; var error: Err? }
        let r = try JSONDecoder().decode(Resp.self, from: data)
        if r.status != "ok" { throw AcoustIDError.service(r.error?.message ?? "lookup failed") }
        var out: [AcoustIDMatch] = []
        for res in r.results ?? [] {
            for rec in res.recordings ?? [] where rec.title != nil {
                out.append(AcoustIDMatch(
                    score: res.score, recordingId: rec.id, title: rec.title ?? "",
                    artist: (rec.artists ?? []).map { $0.name + ($0.joinphrase ?? "") }.joined(),
                    releaseGroupIds: (rec.releasegroups ?? []).map(\.id),
                    releaseGroupTitles: (rec.releasegroups ?? []).compactMap(\.title)))
            }
        }
        return out.sorted { $0.score > $1.score }
    }
}

/// A set of identified files that belong to one album (release group).
public struct IdentifiedGroup: Equatable {
    public var releaseGroup: String?
    public var indices: [Int]
    /// Local index → recording id.
    public var hints: [Int: String]
}

public enum IdentifyGrouping {
    /// Splits identified files into albums: repeatedly takes the release group most files share.
    /// Files with no confident match are left out.
    public static func groups(_ per: [Int: [AcoustIDMatch]], minScore: Double = 0.7) -> [IdentifiedGroup] {
        func good(_ i: Int) -> [AcoustIDMatch] { (per[i] ?? []).filter { $0.score >= minScore } }
        var remaining = Set(per.keys.filter { !good($0).isEmpty })
        var out: [IdentifiedGroup] = []
        while !remaining.isEmpty {
            var votes: [String: Int] = [:]
            for i in remaining { for rg in Set(good(i).flatMap(\.releaseGroupIds)) { votes[rg, default: 0] += 1 } }
            guard let top = votes.max(by: { a, b in a.value != b.value ? a.value < b.value : a.key > b.key }) else {
                for i in remaining.sorted() { out.append(IdentifiedGroup(releaseGroup: nil, indices: [i], hints: [i: good(i)[0].recordingId])) }
                break
            }
            let members = remaining.filter { i in good(i).contains { $0.releaseGroupIds.contains(top.key) } }.sorted()
            var hints: [Int: String] = [:]
            for i in members { hints[i] = good(i).first { $0.releaseGroupIds.contains(top.key) }!.recordingId }
            out.append(IdentifiedGroup(releaseGroup: top.key, indices: members, hints: hints))
            remaining.subtract(members)
        }
        return out
    }
}

/// The outcome of identifying a set of files by sound.
public struct IdentifyResult {
    /// Local index → best recording id.
    public var hints: [Int: String] = [:]
    /// Local index → best match (for display).
    public var matches: [Int: AcoustIDMatch] = [:]
    /// Release group most of the files agree on, if any.
    public var dominantReleaseGroup: String?
    public var failures: [Int: String] = [:]
    public init() {}

    /// Chooses each file's recording, preferring release groups the other files share
    /// (so an album's tracks all resolve to the same album).
    public static func resolve(_ perTrack: [Int: [AcoustIDMatch]], minScore: Double = 0.7) -> IdentifyResult {
        var res = IdentifyResult()
        var votes: [String: Int] = [:]
        for (_, ms) in perTrack {
            for rg in Set(ms.filter { $0.score >= minScore }.flatMap(\.releaseGroupIds)) { votes[rg, default: 0] += 1 }
        }
        let dominant = votes.max { a, b in a.value != b.value ? a.value < b.value : a.key > b.key }
        if let d = dominant, d.value >= max(1, perTrack.count / 2) { res.dominantReleaseGroup = d.key }
        for (i, ms) in perTrack {
            let good = ms.filter { $0.score >= minScore }
            let pick = good.first { m in res.dominantReleaseGroup.map { m.releaseGroupIds.contains($0) } ?? false } ?? good.first
            if let p = pick { res.hints[i] = p.recordingId; res.matches[i] = p }
        }
        return res
    }
}
