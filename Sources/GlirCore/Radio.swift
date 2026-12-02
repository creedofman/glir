import Foundation

// MARK: - Stations

/// An internet radio station (from radio-browser.info, or added by hand).
public struct RadioStation: Codable, Hashable, Identifiable, Sendable {
    public var id: String            // stationuuid, or a generated id for custom streams
    public var name: String
    public var url: String           // the stream (or playlist) address
    public var homepage: String
    public var favicon: String
    public var tags: String
    public var country: String
    public var codec: String
    public var bitrate: Int
    public var clickCount: Int
    public var isCustom: Bool

    public init(id: String = UUID().uuidString, name: String, url: String, homepage: String = "", favicon: String = "",
                tags: String = "", country: String = "", codec: String = "", bitrate: Int = 0, clickCount: Int = 0, isCustom: Bool = false) {
        self.id = id; self.name = name; self.url = url; self.homepage = homepage; self.favicon = favicon
        self.tags = tags; self.country = country; self.codec = codec; self.bitrate = bitrate; self.clickCount = clickCount
        self.isCustom = isCustom
    }
}

/// radio-browser.info's station JSON (all fields optional on the wire).
struct RadioBrowserStation: Decodable {
    var stationuuid: String?
    var name: String?
    var url: String?
    var url_resolved: String?
    var homepage: String?
    var favicon: String?
    var tags: String?
    var country: String?
    var codec: String?
    var bitrate: Int?
    var clickcount: Int?
}

public enum RadioBrowser {
    public static let defaultServer = URL(string: "https://all.api.radio-browser.info")!
    public static let userAgent = "Glir/1.0 (internet radio)"

    public enum Query: Equatable {
        case topClicked
        case name(String), tag(String), country(String)
    }

    /// The request URL for a directory query.
    public static func url(for q: Query, limit: Int = 60, server: URL = defaultServer) -> URL {
        var c = URLComponents(url: server, resolvingAgainstBaseURL: false)!
        let common = [URLQueryItem(name: "hidebroken", value: "true"), URLQueryItem(name: "limit", value: String(limit))]
        switch q {
        case .topClicked:
            c.path = "/json/stations/topclick/\(limit)"
            c.queryItems = [URLQueryItem(name: "hidebroken", value: "true")]
        case .name(let s), .tag(let s), .country(let s):
            c.path = "/json/stations/search"
            var items = common + [URLQueryItem(name: "order", value: "clickcount"), URLQueryItem(name: "reverse", value: "true")]
            switch q {
            case .name: items.append(URLQueryItem(name: "name", value: s))
            case .tag: items.append(URLQueryItem(name: "tag", value: s))
            default: items.append(URLQueryItem(name: "country", value: s))
            }
            c.queryItems = items
        }
        return c.url!
    }

    public static func parseStations(_ data: Data) -> [RadioStation] {
        guard let list = try? JSONDecoder().decode([RadioBrowserStation].self, from: data) else { return [] }
        return list.compactMap { s in
            let url = (s.url_resolved?.isEmpty == false ? s.url_resolved : s.url) ?? ""
            guard let name = s.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty, URL(string: url)?.scheme?.hasPrefix("http") == true
            else { return nil }
            return RadioStation(id: s.stationuuid ?? url, name: name, url: url, homepage: s.homepage ?? "", favicon: s.favicon ?? "",
                                tags: s.tags ?? "", country: s.country ?? "", codec: s.codec ?? "", bitrate: s.bitrate ?? 0,
                                clickCount: s.clickcount ?? 0)
        }
    }

    public static func search(_ q: Query, session: URLSession = .shared, server: URL = defaultServer) async throws -> [RadioStation] {
        var req = URLRequest(url: url(for: q, server: server))
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 20
        let (d, r) = try await session.data(for: req)
        guard (r as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return parseStations(d)
    }
}

/// Favorites and hand-added streams, persisted as JSON.
public final class RadioFavorites {
    public private(set) var stations: [RadioStation] = []
    private let file: URL

    public init(file: URL) {
        self.file = file
        if let d = try? Data(contentsOf: file), let s = try? JSONDecoder().decode([RadioStation].self, from: d) { stations = s }
    }

    public func contains(_ id: String) -> Bool { stations.contains { $0.id == id } }

    public func add(_ s: RadioStation) {
        guard !contains(s.id), !stations.contains(where: { $0.url == s.url }) else { return }
        stations.append(s); save()
    }
    public func remove(_ id: String) { stations.removeAll { $0.id == id }; save() }
    public func toggle(_ s: RadioStation) { contains(s.id) ? remove(s.id) : add(s) }

    private func save() {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(stations) { try? d.write(to: file, options: .atomic) }
    }
}

// MARK: - Playlists (PLS / M3U / direct)

public enum StreamPlaylist {
    public struct Entry: Equatable { public var url: URL; public var title: String? }

    /// Entries of a PLS or M3U/M3U8 document; relative addresses resolve against `base`.
    public static func parse(_ text: String, base: URL? = nil) -> [Entry] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true).map { $0.trimmingCharacters(in: .whitespaces) }
        func resolve(_ s: String) -> URL? {
            guard !s.isEmpty else { return nil }
            if let u = URL(string: s), u.scheme != nil { return u }
            return base.flatMap { URL(string: s, relativeTo: $0)?.absoluteURL }
        }
        if lines.first?.lowercased() == "[playlist]" {
            var files: [Int: String] = [:], titles: [Int: String] = [:]
            for l in lines {
                guard let eq = l.firstIndex(of: "=") else { continue }
                let key = l[..<eq].lowercased(), val = String(l[l.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                if key.hasPrefix("file"), let n = Int(key.dropFirst(4)) { files[n] = val }
                if key.hasPrefix("title"), let n = Int(key.dropFirst(5)) { titles[n] = val }
            }
            return files.keys.sorted().compactMap { n in resolve(files[n]!).map { Entry(url: $0, title: titles[n]) } }
        }
        var out: [Entry] = []
        var pendingTitle: String?
        for l in lines {
            if l.hasPrefix("#EXTINF") {
                if let c = l.firstIndex(of: ",") { pendingTitle = String(l[l.index(after: c)...]).trimmingCharacters(in: .whitespaces) }
                continue
            }
            if l.hasPrefix("#") { continue }
            if let u = resolve(l) { out.append(Entry(url: u, title: pendingTitle)) }
            pendingTitle = nil
        }
        return out
    }

    /// Whether an address (or its content type) names a playlist rather than a stream.
    public static func looksLikePlaylist(_ url: URL, contentType: String? = nil) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ["pls", "m3u", "m3u8"].contains(ext) { return true }
        let ct = (contentType ?? "").lowercased()
        return ct.contains("mpegurl") || ct.contains("scpls")
    }

    /// Resolves a station address to a playable stream (fetching a playlist if that's what it is).
    public static func resolve(_ url: URL, session: URLSession = .shared) async -> URL {
        guard looksLikePlaylist(url) else { return url }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        guard let (d, r) = try? await session.data(for: req), (r as? HTTPURLResponse)?.statusCode == 200,
              d.count < 200_000, let text = String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1) else { return url }
        return parse(text, base: url).first?.url ?? url
    }
}

// MARK: - ICY metadata

public enum Icy {
    /// "Artist - Title" → (artist, title); without a separator the whole string is the title.
    public static func split(_ streamTitle: String) -> (artist: String, title: String) {
        if let r = streamTitle.range(of: " - ") {
            return (String(streamTitle[..<r.lowerBound]).trimmingCharacters(in: .whitespaces),
                    String(streamTitle[r.upperBound...]).trimmingCharacters(in: .whitespaces))
        }
        return ("", streamTitle.trimmingCharacters(in: .whitespaces))
    }

    /// Fields of a metadata block: `StreamTitle='A - B';StreamUrl='http://…';` (quotes inside a title are tolerated).
    public static func parseBlock(_ s: String) -> [String: String] {
        var out: [String: String] = [:]
        let text = s.replacingOccurrences(of: "\0", with: "")
        var i = text.startIndex
        while i < text.endIndex {
            guard let eq = text[i...].firstIndex(of: "="), text.index(after: eq) < text.endIndex, text[text.index(after: eq)] == "'" else { break }
            let key = String(text[i..<eq]).trimmingCharacters(in: .whitespaces)
            let valStart = text.index(eq, offsetBy: 2)
            // the value ends at the last `';` before the next `Key='` (or at the end)
            var end: String.Index?
            var search = valStart
            while let r = text.range(of: "';", range: search..<text.endIndex) {
                end = r.lowerBound
                let after = r.upperBound
                if after >= text.endIndex || text[after...].range(of: #"^[A-Za-z]+='"#, options: .regularExpression) != nil { break }
                search = r.upperBound
            }
            if end == nil, text.hasSuffix("'") { end = text.index(before: text.endIndex) }
            guard let e = end else { break }
            out[key] = String(text[valStart..<e])
            i = text.index(e, offsetBy: min(2, text.distance(from: e, to: text.endIndex)))
        }
        return out
    }

    /// Incremental parser for an `Icy-MetaData: 1` stream: splits audio from metadata blocks.
    public struct StreamParser {
        public let metaint: Int
        private var audioLeft: Int
        private var blockLeft = -1       // -1 = expecting the length byte
        private var block = Data()

        public init(metaint: Int) { self.metaint = metaint; audioLeft = metaint }

        /// Returns the audio bytes in `data` and any StreamTitle values completed by it.
        public mutating func feed(_ data: Data) -> (audio: Data, titles: [String]) {
            var audio = Data(), titles: [String] = []
            guard metaint > 0 else { return (data, []) }
            var i = data.startIndex
            while i < data.endIndex {
                if audioLeft > 0 {
                    let n = min(audioLeft, data.endIndex - i)
                    audio.append(data[i..<(i + n)]); i += n; audioLeft -= n
                } else if blockLeft < 0 {
                    blockLeft = Int(data[i]) * 16; i += 1; block = Data()
                    if blockLeft == 0 { blockLeft = -1; audioLeft = metaint }
                } else {
                    let n = min(blockLeft, data.endIndex - i)
                    block.append(data[i..<(i + n)]); i += n; blockLeft -= n
                    if blockLeft == 0 {
                        if let s = String(data: block, encoding: .utf8) ?? String(data: block, encoding: .isoLatin1),
                           let t = parseBlock(s)["StreamTitle"], !t.isEmpty { titles.append(t) }
                        blockLeft = -1; audioLeft = metaint
                    }
                }
            }
            return (audio, titles)
        }
    }
}


// MARK: - Radio LCD text

/// What the now-playing LCD shows while an internet radio station is active (shared by the main window and the MiniPlayer).
public enum RadioLCD {
    public static func lines(station: String, nowPlaying: String, status: String) -> (line1: String, line2: String) {
        let np = nowPlaying.isEmpty ? nil : Icy.split(nowPlaying)
        guard let np else { return (station, status.isEmpty ? "Internet Radio" : status) }
        return (np.title, (np.artist.isEmpty ? "" : np.artist + " — ") + station)
    }
}
