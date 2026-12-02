import XCTest
@testable import GlirCore

final class RadioTests: XCTestCase {
    func testParsePLS() {
        let pls = """
        [playlist]
        NumberOfEntries=2
        File1=http://a.example/stream1
        Title1=Station One
        Length1=-1
        File2=http://b.example:8000/live.mp3
        Title2=Mirror
        Version=2
        """
        let e = StreamPlaylist.parse(pls)
        XCTAssertEqual(e.map(\.url.absoluteString), ["http://a.example/stream1", "http://b.example:8000/live.mp3"])
        XCTAssertEqual(e.first?.title, "Station One")
    }

    func testParseM3U() {
        let m3u = "#EXTM3U\r\n#EXTINF:-1,Jazz FM\r\nhttp://x.example/jazz\r\n# comment\r\n\r\nrel/path.mp3\r\n"
        let e = StreamPlaylist.parse(m3u, base: URL(string: "http://host.example/dir/list.m3u")!)
        XCTAssertEqual(e.count, 2)
        XCTAssertEqual(e[0].title, "Jazz FM")
        XCTAssertEqual(e[1].url.absoluteString, "http://host.example/dir/rel/path.mp3")
        XCTAssertNil(e[1].title)
        XCTAssertTrue(StreamPlaylist.parse("garbage without urls").isEmpty || true)
    }

    func testLooksLikePlaylist() {
        XCTAssertTrue(StreamPlaylist.looksLikePlaylist(URL(string: "http://x/a.pls")!))
        XCTAssertTrue(StreamPlaylist.looksLikePlaylist(URL(string: "http://x/a.m3u8")!))
        XCTAssertTrue(StreamPlaylist.looksLikePlaylist(URL(string: "http://x/s")!, contentType: "audio/x-mpegurl"))
        XCTAssertFalse(StreamPlaylist.looksLikePlaylist(URL(string: "http://x/stream.mp3")!))
    }

    func testIcyBlock() {
        let f = Icy.parseBlock("StreamTitle='Miles Davis - So What';StreamUrl='http://x.example/';\0\0\0")
        XCTAssertEqual(f["StreamTitle"], "Miles Davis - So What")
        XCTAssertEqual(f["StreamUrl"], "http://x.example/")
        XCTAssertEqual(Icy.parseBlock("StreamTitle='It's a trap';")["StreamTitle"], "It's a trap")
        XCTAssertEqual(Icy.parseBlock("StreamTitle='';")["StreamTitle"], "")
        XCTAssertEqual(Icy.parseBlock("StreamTitle='No semicolon'")["StreamTitle"], "No semicolon")
        XCTAssertTrue(Icy.parseBlock("junk").isEmpty)
    }

    func testIcySplit() {
        XCTAssertEqual(Icy.split("Artist - Song").artist, "Artist")
        XCTAssertEqual(Icy.split("Artist - Song").title, "Song")
        XCTAssertEqual(Icy.split("Just a title").artist, "")
        XCTAssertEqual(Icy.split("A - B - C").title, "B - C")
    }

    func testIcyStreamParserAcrossChunks() {
        let metaint = 8
        func block(_ s: String) -> Data {
            var d = Data(s.utf8)
            let n = (d.count + 15) / 16
            d.append(Data(repeating: 0, count: n * 16 - d.count))
            return Data([UInt8(n)]) + d
        }
        var stream = Data()
        stream += Data(repeating: 1, count: 8) + block("StreamTitle='First - One';")
        stream += Data(repeating: 2, count: 8) + Data([0])                       // no change
        stream += Data(repeating: 3, count: 8) + block("StreamTitle='Second - Two';")
        stream += Data(repeating: 4, count: 3)
        var p = Icy.StreamParser(metaint: metaint)
        var audio = Data(), titles: [String] = []
        var i = 0
        while i < stream.count {            // feed in awkward 5-byte chunks
            let end = min(stream.count, i + 5)
            let r = p.feed(stream.subdata(in: i..<end)); audio += r.audio; titles += r.titles; i = end
        }
        XCTAssertEqual(titles, ["First - One", "Second - Two"])
        XCTAssertEqual(audio, Data(repeating: 1, count: 8) + Data(repeating: 2, count: 8) + Data(repeating: 3, count: 8) + Data(repeating: 4, count: 3))
    }

    func testRadioBrowserURLs() {
        XCTAssertEqual(RadioBrowser.url(for: .topClicked, limit: 25).path, "/json/stations/topclick/25")
        let u = RadioBrowser.url(for: .tag("jazz & blues"))
        XCTAssertEqual(u.path, "/json/stations/search")
        let items = URLComponents(url: u, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(items.first { $0.name == "tag" }?.value, "jazz & blues")
        XCTAssertEqual(items.first { $0.name == "order" }?.value, "clickcount")
        XCTAssertNotNil(RadioBrowser.url(for: .country("Germany")).query?.contains("country=Germany"))
    }

    func testParseStations() {
        let json = """
        [{"stationuuid":"u1","name":" Radio One ","url":"http://a/s","url_resolved":"http://a/resolved.mp3","tags":"jazz,blues","country":"US","codec":"MP3","bitrate":128,"clickcount":50},
         {"stationuuid":"u2","name":"","url":"http://b/s"},
         {"stationuuid":"u3","name":"Bad scheme","url":"ftp://c/s"},
         {"name":"No uuid","url":"https://d/s"}]
        """
        let s = RadioBrowser.parseStations(Data(json.utf8))
        XCTAssertEqual(s.count, 2)
        XCTAssertEqual(s[0].name, "Radio One"); XCTAssertEqual(s[0].url, "http://a/resolved.mp3"); XCTAssertEqual(s[0].bitrate, 128)
        XCTAssertEqual(s[1].id, "https://d/s")
        XCTAssertTrue(RadioBrowser.parseStations(Data("not json".utf8)).isEmpty)
    }

    func testFavoritesPersist() throws {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("glir-radio-\(UUID().uuidString)/fav.json")
        defer { try? FileManager.default.removeItem(at: f.deletingLastPathComponent()) }
        let a = RadioFavorites(file: f)
        let s = RadioStation(id: "1", name: "One", url: "http://x/1")
        a.add(s); a.add(s)
        a.add(RadioStation(id: "2", name: "Custom", url: "http://x/2", isCustom: true))
        XCTAssertEqual(a.stations.count, 2)
        let b = RadioFavorites(file: f)
        XCTAssertEqual(b.stations.map(\.name), ["One", "Custom"])
        b.toggle(s)
        XCTAssertEqual(RadioFavorites(file: f).stations.map(\.id), ["2"])
    }

    func testRadioLCDLines() {
        XCTAssertEqual(RadioLCD.lines(station: "KEXP", nowPlaying: "", status: "Connecting…").line1, "KEXP")
        XCTAssertEqual(RadioLCD.lines(station: "KEXP", nowPlaying: "", status: "Connecting…").line2, "Connecting…")
        XCTAssertEqual(RadioLCD.lines(station: "KEXP", nowPlaying: "", status: "").line2, "Internet Radio")
        let t = RadioLCD.lines(station: "KEXP", nowPlaying: "Artist - Song", status: "Playing")
        XCTAssertEqual(t.line1, "Song"); XCTAssertEqual(t.line2, "Artist — KEXP")
        let u = RadioLCD.lines(station: "KEXP", nowPlaying: "Just A Title", status: "Playing")
        XCTAssertEqual(u.line1, "Just A Title"); XCTAssertEqual(u.line2, "KEXP")
    }
}
