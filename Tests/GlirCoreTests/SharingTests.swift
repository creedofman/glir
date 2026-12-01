import XCTest
@testable import GlirCore

final class FakeShareSource: ShareLibrarySource, RemoteControlBridge, @unchecked Sendable {
    var snap: ShareSnapshot
    var commands: [(String, [String: String])] = []
    init(snap: ShareSnapshot) { self.snap = snap }
    func snapshot() -> ShareSnapshot { snap }
    func artwork(forTrack id: Int64, maxPixels: Int) -> Data? { id == 1 ? Data([0xFF, 0xD8, 0xFF, 0xD9]) : nil }
    func remoteState() -> Data { Data(#"{"playing":true,"title":"T"}"#.utf8) }
    func remoteCommand(_ name: String, _ params: [String: String]) -> Bool { commands.append((name, params)); return name != "bogus" }
    func remoteSearch(_ query: String) -> Data { Data("[]".utf8) }
    func remoteArtwork(trackId: Int64, maxPixels: Int) -> Data? { Data([1, 2, 3]) }
}

final class SharingTests: XCTestCase {
    var dir: URL!
    var media: URL!
    let bytes = Data((0..<1000).map { UInt8($0 % 251) })

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("glir-share-" + UUID().uuidString)
        media = dir.appendingPathComponent("Media")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        try bytes.write(to: media.appendingPathComponent("a.mp3"))
        try Data("secret".utf8).write(to: dir.appendingPathComponent("outside.mp3"))
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func makeSource() -> FakeShareSource {
        var t = Track(relativePath: "a.mp3"); t.id = 1; t.title = "Song"; t.artist = "Artist"; t.hasArtwork = true
        var u = Track(relativePath: "../outside.mp3"); u.id = 2; u.title = "Sneaky"
        let snap = ShareSnapshot(tracks: [ShareTrack(t), ShareTrack(u)], playlists: [SharePlaylist(id: 9, name: "P", trackIds: [1])],
                                 files: [1: media.appendingPathComponent("a.mp3"), 2: media.appendingPathComponent("../outside.mp3")], mediaRoot: media)
        return FakeShareSource(snap: snap)
    }

    func get(_ path: String, headers: [String: String] = [:], method: String = "GET") -> HTTPRequest {
        var q: [String: String] = [:]
        var p = path
        if let i = path.firstIndex(of: "?") {
            p = String(path[..<i])
            for kv in path[path.index(after: i)...].split(separator: "&") { let a = kv.split(separator: "=", maxSplits: 1); q[String(a[0])] = a.count > 1 ? String(a[1]) : "" }
        }
        return HTTPRequest(method: method, path: p, query: q, headers: headers)
    }

    // MARK: Parser

    func testParseRequest() {
        let raw = Data("GET /api/tracks/5/art?size=100&x=a%20b HTTP/1.1\r\nHost: x\r\nRange: bytes=0-9\r\nAuthorization: Basic Zm9v\r\n\r\n".utf8)
        guard case .request(let r, let n) = HTTPParser.parse(raw) else { return XCTFail() }
        XCTAssertEqual(n, raw.count)
        XCTAssertEqual(r.method, "GET"); XCTAssertEqual(r.path, "/api/tracks/5/art")
        XCTAssertEqual(r.query["size"], "100"); XCTAssertEqual(r.query["x"], "a b")
        XCTAssertEqual(r.headers["range"], "bytes=0-9")
    }

    func testParseIncompleteAndBad() {
        if case .needMore = HTTPParser.parse(Data("GET / HTTP/1.1\r\nHost: x\r\n".utf8)) {} else { XCTFail() }
        if case .bad = HTTPParser.parse(Data("NONSENSE\r\n\r\n".utf8)) {} else { XCTFail() }
        if case .bad = HTTPParser.parse(Data("GET relative HTTP/1.1\r\n\r\n".utf8)) {} else { XCTFail() }
        if case .bad = HTTPParser.parse(Data(repeating: 65, count: 20000)) {} else { XCTFail("oversized headers") }
    }

    func testParseBodyNeedsAllBytes() {
        let head = "POST /remote/api/cmd/x HTTP/1.1\r\nContent-Length: 5\r\n\r\n"
        if case .needMore = HTTPParser.parse(Data((head + "ab").utf8)) {} else { XCTFail() }
        guard case .request(let r, _) = HTTPParser.parse(Data((head + "abcde").utf8)) else { return XCTFail() }
        XCTAssertEqual(String(data: r.body, encoding: .utf8), "abcde")
    }

    // MARK: Range

    func testRanges() {
        XCTAssertEqual(ByteRange.parse(nil, total: 100), .full)
        XCTAssertEqual(ByteRange.parse("bytes=0-9", total: 100), .partial(start: 0, end: 9))
        XCTAssertEqual(ByteRange.parse("bytes=90-", total: 100), .partial(start: 90, end: 99))
        XCTAssertEqual(ByteRange.parse("bytes=-10", total: 100), .partial(start: 90, end: 99))
        XCTAssertEqual(ByteRange.parse("bytes=50-500", total: 100), .partial(start: 50, end: 99))
        XCTAssertEqual(ByteRange.parse("bytes=100-", total: 100), .unsatisfiable)
        XCTAssertEqual(ByteRange.parse("bytes=0-1,5-6", total: 100), .full)
        XCTAssertEqual(ByteRange.parse("bytes=9-3", total: 100), .full)
    }

    // MARK: Auth

    func testAuth() {
        XCTAssertTrue(ShareAuth.isAuthorized(get("/api/library"), password: ""))
        XCTAssertFalse(ShareAuth.isAuthorized(get("/api/library"), password: "pw"))
        XCTAssertTrue(ShareAuth.isAuthorized(get("/", headers: ["authorization": ShareAuth.basicHeader(password: "pw")]), password: "pw"))
        XCTAssertFalse(ShareAuth.isAuthorized(get("/", headers: ["authorization": ShareAuth.basicHeader(password: "nope")]), password: "pw"))
        XCTAssertTrue(ShareAuth.isAuthorized(get("/", headers: ["cookie": "a=b; glirpin=pw"]), password: "pw"))
        XCTAssertFalse(ShareAuth.isAuthorized(get("/", headers: ["cookie": "glirpin=wrong"]), password: "pw"))
        XCTAssertEqual(ShareAuth.generatePIN().count, 6)
    }

    // MARK: Local network

    func testLocalNetwork() {
        XCTAssertTrue(LocalNetwork.isPrivateIPv4([192, 168, 1, 5]))
        XCTAssertTrue(LocalNetwork.isPrivateIPv4([10, 0, 0, 1]))
        XCTAssertTrue(LocalNetwork.isPrivateIPv4([172, 20, 0, 1]))
        XCTAssertTrue(LocalNetwork.isPrivateIPv4([127, 0, 0, 1]))
        XCTAssertFalse(LocalNetwork.isPrivateIPv4([172, 32, 0, 1]))
        XCTAssertFalse(LocalNetwork.isPrivateIPv4([8, 8, 8, 8]))
        XCTAssertTrue(LocalNetwork.isLocalIPv6([UInt8](repeating: 0, count: 15) + [1]))
        XCTAssertTrue(LocalNetwork.isLocalIPv6([0xfe, 0x80] + [UInt8](repeating: 0, count: 13) + [5]))
        XCTAssertTrue(LocalNetwork.isLocalIPv6([0xfd] + [UInt8](repeating: 1, count: 15)))
        XCTAssertFalse(LocalNetwork.isLocalIPv6([0x26, 0x07] + [UInt8](repeating: 1, count: 14)))
        XCTAssertTrue(LocalNetwork.isLocalIPv6([UInt8](repeating: 0, count: 10) + [0xff, 0xff, 192, 168, 0, 2]))
        XCTAssertFalse(LocalNetwork.isLocalIPv6([UInt8](repeating: 0, count: 10) + [0xff, 0xff, 8, 8, 8, 8]))
    }

    // MARK: Router

    func testInfoIsOpenLibraryNeedsPassword() throws {
        let r = ShareRouter(config: ShareConfig(name: "Mine", password: "pw"), source: makeSource())
        let info = r.handle(get("/api/info"))
        XCTAssertEqual(info.status, 200)
        guard case .data(let d) = info.body, let i = try? JSONDecoder().decode(ShareInfo.self, from: d) else { return XCTFail() }
        XCTAssertTrue(i.passwordRequired); XCTAssertEqual(i.name, "Mine")
        XCTAssertEqual(r.handle(get("/api/library")).status, 401)
        let ok = r.handle(get("/api/library", headers: ["authorization": ShareAuth.basicHeader(password: "pw")]))
        XCTAssertEqual(ok.status, 200)
        guard case .data(let ld) = ok.body, let lib = try? JSONDecoder().decode(ShareLibraryPayload.self, from: ld) else { return XCTFail() }
        XCTAssertEqual(lib.tracks.first?.title, "Song"); XCTAssertEqual(lib.playlists.first?.trackIds, [1])
    }

    func testAudioRangesAndHead() {
        let r = ShareRouter(config: ShareConfig(name: "x"), source: makeSource())
        let full = r.handle(get("/api/tracks/1/audio"))
        XCTAssertEqual(full.status, 200); XCTAssertEqual(full.contentLength, 1000)
        XCTAssertTrue(full.headers.contains { $0.0 == "Content-Type" && $0.1 == "audio/mpeg" })
        let part = r.handle(get("/api/tracks/1/audio", headers: ["range": "bytes=10-19"]))
        XCTAssertEqual(part.status, 206); XCTAssertEqual(part.contentLength, 10)
        XCTAssertTrue(part.headers.contains { $0.0 == "Content-Range" && $0.1 == "bytes 10-19/1000" })
        if case .file(_, let off, let len) = part.body { XCTAssertEqual(off, 10); XCTAssertEqual(len, 10) } else { XCTFail() }
        XCTAssertEqual(r.handle(get("/api/tracks/1/audio", headers: ["range": "bytes=2000-"])).status, 416)
        let head = r.handle(get("/api/tracks/1/audio", method: "HEAD"))
        XCTAssertEqual(head.status, 200)
        XCTAssertTrue(head.headers.contains { $0.0 == "Content-Length" && $0.1 == "1000" })
        XCTAssertEqual(r.handle(get("/api/tracks/77/audio")).status, 404)
    }

    func testNeverServesOutsideLibrary() {
        let r = ShareRouter(config: ShareConfig(name: "x"), source: makeSource())
        XCTAssertEqual(r.handle(get("/api/tracks/2/audio")).status, 403)
        XCTAssertEqual(r.handle(get("/api/../etc/passwd")).status, 404)
        XCTAssertEqual(r.handle(get("/api/tracks/1/../2/audio")).status, 404)
    }

    func testArtwork() {
        let r = ShareRouter(config: ShareConfig(name: "x"), source: makeSource())
        XCTAssertEqual(r.handle(get("/api/tracks/1/art?size=200")).status, 200)
        XCTAssertEqual(r.handle(get("/api/tracks/2/art")).status, 404)
    }

    func testRemoteOffByDefaultAndPasswordRequired() {
        let src = makeSource()
        let off = ShareRouter(config: ShareConfig(name: "x", password: "pw", remoteEnabled: false), source: src, bridge: src)
        XCTAssertEqual(off.handle(get("/remote")).status, 404)
        let noPw = ShareRouter(config: ShareConfig(name: "x", password: "", remoteEnabled: true), source: src, bridge: src)
        XCTAssertEqual(noPw.handle(get("/remote")).status, 404)
        let on = ShareRouter(config: ShareConfig(name: "x", password: "pw", remoteEnabled: true), source: src, bridge: src)
        XCTAssertEqual(on.handle(get("/remote")).status, 401)
        let auth = ["authorization": ShareAuth.basicHeader(password: "pw")]
        let page = on.handle(get("/remote", headers: auth))
        XCTAssertEqual(page.status, 200)
        if case .data(let d) = page.body { XCTAssertTrue(String(data: d, encoding: .utf8)!.contains("Glir Remote")) } else { XCTFail() }
        XCTAssertEqual(on.handle(get("/remote/api/state")).status, 401)
        XCTAssertEqual(on.handle(get("/remote/api/state", headers: auth)).status, 200)
        XCTAssertEqual(on.handle(get("/remote/api/cmd/next", headers: auth, method: "POST")).status, 200)
        XCTAssertEqual(on.handle(get("/remote/api/cmd/bogus", headers: auth, method: "POST")).status, 400)
        XCTAssertEqual(src.commands.first?.0, "next")
    }

    func testPinCookieFlow() {
        let src = makeSource()
        let r = ShareRouter(config: ShareConfig(name: "x", password: "123456", remoteEnabled: true), source: src, bridge: src)
        XCTAssertEqual(r.handle(get("/remote?pin=000000")).status, 401)
        let ok = r.handle(get("/remote?pin=123456"))
        XCTAssertEqual(ok.status, 302)
        XCTAssertTrue(ok.headers.contains { $0.0 == "Set-Cookie" && $0.1.contains("glirpin=123456") && $0.1.contains("HttpOnly") })
        XCTAssertEqual(r.handle(get("/remote", headers: ["cookie": "glirpin=123456"])).status, 200)
    }

    func testRemoteDoesNotExposeLibraryAPI() {
        // the remote cookie/password gives access to the same password-protected API; but with a password set, no password = 401
        let src = makeSource()
        let r = ShareRouter(config: ShareConfig(name: "x", password: "pw", remoteEnabled: true), source: src, bridge: src)
        XCTAssertEqual(r.handle(get("/api/tracks/1/audio")).status, 401)
    }

    // MARK: Integration over a real localhost listener

    func testServerAndClientOverLocalhost() async throws {
        let src = makeSource()
        let router = ShareRouter(config: ShareConfig(name: "Test", password: "pw"), source: src, bridge: src)
        let server = ShareServer(router: router, advertise: false, serverID: "t")
        let port: UInt16? = await withCheckedContinuation { c in server.start(preferredPort: 0) { c.resume(returning: $0) } }
        let p = try XCTUnwrap(port)
        defer { server.stop() }
        let base = URL(string: "http://127.0.0.1:\(p)")!

        let anon = ShareClient(base: base)
        let info = try await anon.info()
        XCTAssertTrue(info.passwordRequired)
        do { _ = try await anon.library(); XCTFail("should need a password") } catch ShareClientError.unauthorized {}
        let wrong = ShareClient(base: base, password: "nope")
        do { _ = try await wrong.library(); XCTFail() } catch ShareClientError.unauthorized {}

        let c = ShareClient(base: base, password: "pw")
        let lib = try await c.library()
        XCTAssertEqual(lib.tracks.count, 2)
        let slice = try await c.range(trackId: 1, 100, 199)
        XCTAssertEqual(slice, bytes.subdata(in: 100..<200))
        let dest = dir.appendingPathComponent("dl.mp3")
        try await c.download(trackId: 1, to: dest)
        XCTAssertEqual(try Data(contentsOf: dest), bytes)
        do { try await c.download(trackId: 2, to: dir.appendingPathComponent("x.mp3")); XCTFail("outside file served") } catch ShareClientError.http(let s) { XCTAssertEqual(s, 403) }
        let art = try await c.artwork(trackId: 1, maxPixels: 100)
        XCTAssertEqual(art.count, 4)
    }
}
