import Foundation
import CryptoKit

// MARK: - Wire models

/// One song as shared over the network (the original file is served separately).
public struct ShareTrack: Codable, Hashable, Sendable {
    public var id: Int64
    public var title, artist, albumArtist, album, genre, composer, comment: String
    public var year: Int?
    public var trackNumber: Int?, trackCount: Int?, discNumber: Int?, discCount: Int?
    public var compilation: Bool
    public var duration: Double
    public var bitrate: Int
    public var fileSize: Int64
    public var hasArtwork: Bool
    public var mediaKind: String
    public var ext: String

    public init(_ t: Track) {
        id = t.id ?? 0; title = t.title; artist = t.artist; albumArtist = t.albumArtist; album = t.album
        genre = t.genre; composer = t.composer; comment = t.comment; year = t.year
        trackNumber = t.trackNumber; trackCount = t.trackCount; discNumber = t.discNumber; discCount = t.discCount
        compilation = t.compilation; duration = t.duration; bitrate = t.bitrate; fileSize = t.fileSize
        hasArtwork = t.hasArtwork; mediaKind = t.mediaKind; ext = t.fileExtension
    }

    /// A read-only stand-in for a song of someone else's library. `localId` is the synthetic (negative) id.
    public func makeTrack(localId: Int64, relativePath: String) -> Track {
        var t = Track(relativePath: relativePath)
        t.id = localId; t.title = title; t.artist = artist; t.albumArtist = albumArtist; t.album = album
        t.genre = genre; t.composer = composer; t.comment = comment; t.year = year
        t.trackNumber = trackNumber; t.trackCount = trackCount; t.discNumber = discNumber; t.discCount = discCount
        t.compilation = compilation; t.duration = duration; t.bitrate = bitrate; t.fileSize = fileSize
        t.hasArtwork = hasArtwork; t.mediaKind = mediaKind
        t.dateAdded = Date(timeIntervalSince1970: 0); t.dateModified = Date(timeIntervalSince1970: 0)
        return t
    }
}

public struct SharePlaylist: Codable, Hashable, Sendable {
    public var id: Int64
    public var name: String
    public var trackIds: [Int64]
    public init(id: Int64, name: String, trackIds: [Int64]) { self.id = id; self.name = name; self.trackIds = trackIds }
}

public struct ShareInfo: Codable, Sendable {
    public var name: String
    public var protocolVersion: Int
    public var passwordRequired: Bool
    public var trackCount: Int
    public init(name: String, protocolVersion: Int = ShareProtocol.version, passwordRequired: Bool, trackCount: Int) {
        self.name = name; self.protocolVersion = protocolVersion; self.passwordRequired = passwordRequired; self.trackCount = trackCount
    }
}

public struct ShareLibraryPayload: Codable, Sendable {
    public var name: String
    public var tracks: [ShareTrack]
    public var playlists: [SharePlaylist]
    public init(name: String, tracks: [ShareTrack], playlists: [SharePlaylist]) { self.name = name; self.tracks = tracks; self.playlists = playlists }
}

public enum ShareProtocol {
    public static let version = 1
    public static let bonjourType = "_glir._tcp"
}

// MARK: - Configuration and data source

public struct ShareConfig: Sendable, Equatable {
    public var name: String
    /// Empty = no password (not allowed for the web remote).
    public var password: String
    public var remoteEnabled: Bool
    public init(name: String, password: String = "", remoteEnabled: Bool = false) {
        self.name = name; self.password = password; self.remoteEnabled = remoteEnabled
    }
}

/// What the server may expose: only these songs, only these files.
public struct ShareSnapshot: Sendable {
    public var tracks: [ShareTrack]
    public var playlists: [SharePlaylist]
    /// Absolute file for every shared song id.
    public var files: [Int64: URL]
    /// Files outside this folder are never served.
    public var mediaRoot: URL
    public init(tracks: [ShareTrack], playlists: [SharePlaylist], files: [Int64: URL], mediaRoot: URL) {
        self.tracks = tracks; self.playlists = playlists; self.files = files; self.mediaRoot = mediaRoot
    }
    public static let empty = ShareSnapshot(tracks: [], playlists: [], files: [:], mediaRoot: URL(fileURLWithPath: "/nonexistent"))
}

public protocol ShareLibrarySource: AnyObject, Sendable {
    func snapshot() -> ShareSnapshot
    /// A JPEG no larger than `maxPixels`, for a song that is in the snapshot.
    func artwork(forTrack id: Int64, maxPixels: Int) -> Data?
}

/// The web remote's view of the app. Called from the network queue; implementations hop to the main thread.
public protocol RemoteControlBridge: AnyObject, Sendable {
    func remoteState() -> Data
    func remoteCommand(_ name: String, _ params: [String: String]) -> Bool
    func remoteSearch(_ query: String) -> Data
    /// Cover for any song in the library (remote control is not limited to the shared set).
    func remoteArtwork(trackId: Int64, maxPixels: Int) -> Data?
}

// MARK: - HTTP

public struct HTTPRequest: Sendable {
    public var method: String
    public var path: String
    public var query: [String: String]
    /// Lower-cased names.
    public var headers: [String: String]
    public var body: Data
    public init(method: String, path: String, query: [String: String] = [:], headers: [String: String] = [:], body: Data = Data()) {
        self.method = method; self.path = path; self.query = query; self.headers = headers; self.body = body
    }
}

public enum HTTPParseResult {
    case needMore
    case request(HTTPRequest, consumed: Int)
    case bad
}

public enum HTTPParser {
    public static let maxHeaderBytes = 16 * 1024
    public static let maxBodyBytes = 64 * 1024

    public static func parse(_ data: Data) -> HTTPParseResult {
        let sep = Data("\r\n\r\n".utf8)
        guard let r = data.range(of: sep) else { return data.count > maxHeaderBytes ? .bad : .needMore }
        guard r.lowerBound <= maxHeaderBytes, let head = String(data: data[data.startIndex..<r.lowerBound], encoding: .utf8) else { return .bad }
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard first.count == 3, first[2].hasPrefix("HTTP/1.") else { return .bad }
        var headers: [String: String] = [:]
        for l in lines {
            guard let c = l.firstIndex(of: ":") else { return .bad }
            headers[l[..<c].lowercased().trimmingCharacters(in: .whitespaces)] = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces)
        }
        let bodyStart = r.upperBound
        let length = Int(headers["content-length"] ?? "0") ?? -1
        guard length >= 0, length <= maxBodyBytes else { return .bad }
        guard data.count - bodyStart >= length else { return .needMore }
        let target = first[1]
        var path = target, queryString = ""
        if let q = target.firstIndex(of: "?") { path = String(target[..<q]); queryString = String(target[target.index(after: q)...]) }
        guard let decodedPath = path.removingPercentEncoding, decodedPath.hasPrefix("/") else { return .bad }
        var query: [String: String] = [:]
        for pair in queryString.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let k = String(kv[0]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? ""
            let v = kv.count > 1 ? (String(kv[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? "") : ""
            if !k.isEmpty { query[k] = v }
        }
        let req = HTTPRequest(method: first[0].uppercased(), path: decodedPath, query: query, headers: headers,
                              body: data.subdata(in: bodyStart..<(bodyStart + length)))
        return .request(req, consumed: bodyStart + length)
    }
}

public struct HTTPResponse: Sendable {
    public enum Body: Sendable {
        case none
        case data(Data)
        case file(URL, offset: Int64, length: Int64)
    }
    public var status: Int
    public var headers: [(String, String)]
    public var body: Body

    public init(status: Int, headers: [(String, String)] = [], body: Body = .none) {
        self.status = status; self.headers = headers; self.body = body
    }

    public var contentLength: Int64 {
        switch body {
        case .none: return 0
        case .data(let d): return Int64(d.count)
        case .file(_, _, let n): return n
        }
    }

    static func reason(_ s: Int) -> String {
        switch s {
        case 200: return "OK"; case 204: return "No Content"; case 206: return "Partial Content"
        case 302: return "Found"; case 400: return "Bad Request"; case 401: return "Unauthorized"
        case 403: return "Forbidden"; case 404: return "Not Found"; case 405: return "Method Not Allowed"
        case 416: return "Range Not Satisfiable"; case 429: return "Too Many Requests"
        default: return "Status"
        }
    }

    public func headData() -> Data {
        var s = "HTTP/1.1 \(status) \(Self.reason(status))\r\n"
        var seen = Set<String>()
        for (k, v) in headers { s += "\(k): \(v)\r\n"; seen.insert(k.lowercased()) }
        if !seen.contains("content-length") { s += "Content-Length: \(contentLength)\r\n" }
        s += "Connection: close\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n\r\n"
        return Data(s.utf8)
    }

    public static func json<T: Encodable>(_ value: T, status: Int = 200) -> HTTPResponse {
        let enc = JSONEncoder()
        let d = (try? enc.encode(value)) ?? Data("{}".utf8)
        return HTTPResponse(status: status, headers: [("Content-Type", "application/json; charset=utf-8")], body: .data(d))
    }
    public static func rawJSON(_ d: Data) -> HTTPResponse {
        HTTPResponse(status: 200, headers: [("Content-Type", "application/json; charset=utf-8")], body: .data(d))
    }
    public static func text(_ s: String, status: Int, type: String = "text/plain; charset=utf-8") -> HTTPResponse {
        HTTPResponse(status: status, headers: [("Content-Type", type)], body: .data(Data(s.utf8)))
    }
}

// MARK: - Ranges

public enum ByteRange {
    public enum Result: Equatable { case full, partial(start: Int64, end: Int64), unsatisfiable }

    /// `Range: bytes=…` for a resource of `total` bytes (inclusive end). Multiple ranges are ignored (full body).
    public static func parse(_ header: String?, total: Int64) -> Result {
        guard let header, header.lowercased().hasPrefix("bytes=") else { return .full }
        let spec = header.dropFirst(6).trimmingCharacters(in: .whitespaces)
        if spec.contains(",") { return .full }
        let parts = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 else { return .full }
        if parts[0].isEmpty {   // suffix: last N bytes
            guard let n = Int64(parts[1]), n > 0 else { return .unsatisfiable }
            if total == 0 { return .unsatisfiable }
            return .partial(start: max(0, total - n), end: total - 1)
        }
        guard let start = Int64(parts[0]), start >= 0 else { return .full }
        if start >= total { return .unsatisfiable }
        if parts[1].isEmpty { return .partial(start: start, end: total - 1) }
        guard let end = Int64(parts[1]), end >= start else { return .full }
        return .partial(start: start, end: min(end, total - 1))
    }
}

// MARK: - Authentication

public enum ShareAuth {
    public static let cookieName = "glirpin"

    /// Constant-time comparison.
    static func equal(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        var diff = x.count ^ y.count
        for i in 0..<max(x.count, y.count) { diff |= Int(i < x.count ? x[i] : 0) ^ Int(i < y.count ? y[i] : 0) }
        return diff == 0
    }

    /// HTTP Basic (any user name) or the `glirpin` cookie the web remote sets. No password configured = open.
    public static func isAuthorized(_ req: HTTPRequest, password: String) -> Bool {
        if password.isEmpty { return true }
        if let h = req.headers["authorization"], h.lowercased().hasPrefix("basic "),
           let d = Data(base64Encoded: String(h.dropFirst(6)).trimmingCharacters(in: .whitespaces)),
           let s = String(data: d, encoding: .utf8), let c = s.firstIndex(of: ":") {
            if equal(String(s[s.index(after: c)...]), password) { return true }
        }
        if let cookie = req.headers["cookie"] {
            for part in cookie.split(separator: ";") {
                let kv = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if kv.count == 2, kv[0] == cookieName, let v = kv[1].removingPercentEncoding, equal(v, password) { return true }
            }
        }
        return false
    }

    public static func basicHeader(password: String) -> String {
        "Basic " + Data(("glir:" + password).utf8).base64EncodedString()
    }

    public static func unauthorized() -> HTTPResponse {
        HTTPResponse(status: 401, headers: [("WWW-Authenticate", "Basic realm=\"Glir\", charset=\"UTF-8\""),
                                            ("Content-Type", "text/plain; charset=utf-8")],
                     body: .data(Data("Password required".utf8)))
    }

    /// A random 6-digit PIN for the web remote.
    public static func generatePIN() -> String { String(format: "%06d", Int.random(in: 0..<1_000_000)) }
}

// MARK: - Local network only

public enum LocalNetwork {
    public static func isPrivateIPv4(_ b: [UInt8]) -> Bool {
        guard b.count == 4 else { return false }
        switch (b[0], b[1]) {
        case (10, _), (127, _), (192, 168), (169, 254): return true
        case (172, let x) where (16...31).contains(x): return true
        default: return false
        }
    }
    public static func isLocalIPv6(_ b: [UInt8]) -> Bool {
        guard b.count == 16 else { return false }
        if b == [UInt8](repeating: 0, count: 15) + [1] { return true }                  // ::1
        if b[0] == 0xfe, b[1] & 0xc0 == 0x80 { return true }                           // fe80::/10
        if b[0] & 0xfe == 0xfc { return true }                                          // fc00::/7
        if b[0..<10].allSatisfy({ $0 == 0 }), b[10] == 0xff, b[11] == 0xff { return isPrivateIPv4(Array(b[12..<16])) }  // ::ffff:a.b.c.d
        return false
    }
}

// MARK: - Router

/// Maps requests to responses. Pure (no sockets), so it is tested directly.
public final class ShareRouter: @unchecked Sendable {
    public var config: ShareConfig
    public let source: ShareLibrarySource
    public weak var bridge: RemoteControlBridge?

    public init(config: ShareConfig, source: ShareLibrarySource, bridge: RemoteControlBridge? = nil) {
        self.config = config; self.source = source; self.bridge = bridge
    }

    static let mime: [String: String] = [
        "mp3": "audio/mpeg", "m4a": "audio/mp4", "m4b": "audio/mp4", "aac": "audio/aac", "flac": "audio/flac",
        "wav": "audio/wav", "aif": "audio/aiff", "aiff": "audio/aiff", "ogg": "audio/ogg", "opus": "audio/ogg", "alac": "audio/mp4",
    ]

    public func handle(_ req: HTTPRequest) -> HTTPResponse {
        let cfg = config
        guard req.method == "GET" || req.method == "HEAD" || req.method == "POST" else {
            return .text("Method not allowed", status: 405)
        }
        // The one unauthenticated endpoint tells a client whether to ask for a password.
        if req.path == "/api/info" {
            return .json(ShareInfo(name: cfg.name, passwordRequired: !cfg.password.isEmpty, trackCount: source.snapshot().tracks.count))
        }
        if req.path.hasPrefix("/remote") { return remote(req, cfg) }
        guard req.path.hasPrefix("/api/") else { return .text("Not found", status: 404) }
        guard ShareAuth.isAuthorized(req, password: cfg.password) else { return ShareAuth.unauthorized() }
        guard req.method != "POST" else { return .text("Method not allowed", status: 405) }
        let snap = source.snapshot()
        if req.path == "/api/library" {
            return .json(ShareLibraryPayload(name: cfg.name, tracks: snap.tracks, playlists: snap.playlists))
        }
        let parts = req.path.split(separator: "/").map(String.init)   // api, tracks, <id>, audio|art
        guard parts.count == 4, parts[1] == "tracks", let id = Int64(parts[2]) else { return .text("Not found", status: 404) }
        switch parts[3] {
        case "audio": return audio(id, snap, req)
        case "art":
            let size = min(1200, max(32, Int(req.query["size"] ?? "") ?? 300))
            guard snap.files[id] != nil, let d = source.artwork(forTrack: id, maxPixels: size) else { return .text("No artwork", status: 404) }
            return HTTPResponse(status: 200, headers: [("Content-Type", "image/jpeg")], body: .data(d))
        default: return .text("Not found", status: 404)
        }
    }

    func audio(_ id: Int64, _ snap: ShareSnapshot, _ req: HTTPRequest) -> HTTPResponse {
        guard let url = snap.files[id] else { return .text("Not found", status: 404) }
        // Never serve anything that doesn't resolve inside the library's media folder.
        let file = url.resolvingSymlinksInPath().standardizedFileURL.path
        let root = snap.mediaRoot.resolvingSymlinksInPath().standardizedFileURL.path
        guard file.hasPrefix(root.hasSuffix("/") ? root : root + "/") else { return .text("Forbidden", status: 403) }
        guard let size = (try? FileManager.default.attributesOfItem(atPath: file))?[.size] as? Int64 else { return .text("Not found", status: 404) }
        let type = Self.mime[url.pathExtension.lowercased()] ?? "application/octet-stream"
        var headers = [("Content-Type", type), ("Accept-Ranges", "bytes")]
        switch ByteRange.parse(req.headers["range"], total: size) {
        case .full:
            return HTTPResponse(status: 200, headers: headers, body: req.method == "HEAD" ? .none : .file(URL(fileURLWithPath: file), offset: 0, length: size))
                .withLength(size, head: req.method == "HEAD")
        case .partial(let s, let e):
            headers.append(("Content-Range", "bytes \(s)-\(e)/\(size)"))
            return HTTPResponse(status: 206, headers: headers, body: req.method == "HEAD" ? .none : .file(URL(fileURLWithPath: file), offset: s, length: e - s + 1))
                .withLength(e - s + 1, head: req.method == "HEAD")
        case .unsatisfiable:
            return HTTPResponse(status: 416, headers: [("Content-Range", "bytes */\(size)")])
        }
    }

    // MARK: Web remote

    func remote(_ req: HTTPRequest, _ cfg: ShareConfig) -> HTTPResponse {
        guard cfg.remoteEnabled, !cfg.password.isEmpty, let bridge else { return .text("Remote control is off", status: 404) }
        // A QR code carries the PIN: set the cookie and move on to the page.
        if req.path == "/remote", let pin = req.query["pin"] {
            guard ShareAuth.equal(pin, cfg.password) else { return ShareAuth.unauthorized() }
            let enc = pin.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
            return HTTPResponse(status: 302, headers: [("Location", "/remote"),
                                                       ("Set-Cookie", "\(ShareAuth.cookieName)=\(enc); Path=/; HttpOnly; SameSite=Strict; Max-Age=31536000")])
        }
        guard ShareAuth.isAuthorized(req, password: cfg.password) else { return ShareAuth.unauthorized() }
        if req.path == "/remote" || req.path == "/remote/" {
            return HTTPResponse(status: 200, headers: [("Content-Type", "text/html; charset=utf-8")], body: .data(Data(RemotePage.html.utf8)))
        }
        let parts = req.path.split(separator: "/").map(String.init)   // remote, api, <name>[, <arg>]
        guard parts.count >= 3, parts[1] == "api" else { return .text("Not found", status: 404) }
        switch parts[2] {
        case "state": return .rawJSON(bridge.remoteState())
        case "search": return .rawJSON(bridge.remoteSearch(req.query["q"] ?? ""))
        case "art":
            guard parts.count == 4, let id = Int64(parts[3]) else { return .text("Not found", status: 404) }
            let size = min(800, max(32, Int(req.query["size"] ?? "") ?? 300))
            guard let d = bridge.remoteArtwork(trackId: id, maxPixels: size) else { return .text("No artwork", status: 404) }
            var r = HTTPResponse(status: 200, headers: [("Content-Type", "image/jpeg"), ("Cache-Control", "max-age=3600")], body: .data(d))
            r.headers.append(("X-Glir", "art"))
            return r
        case "cmd":
            guard req.method == "POST" || req.method == "GET", parts.count == 4 else { return .text("Not found", status: 404) }
            let ok = bridge.remoteCommand(parts[3], req.query)
            return ok ? .json(["ok": true]) : .json(["ok": false], status: 400)
        default: return .text("Not found", status: 404)
        }
    }
}

extension HTTPResponse {
    /// HEAD answers carry the length of the body they would have had.
    func withLength(_ n: Int64, head: Bool) -> HTTPResponse {
        guard head else { return self }
        var r = self
        r.headers.append(("Content-Length", String(n)))
        return r
    }
}
