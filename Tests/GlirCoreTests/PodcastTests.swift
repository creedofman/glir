import XCTest
@testable import GlirCore

private let feedXML = """
<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd" xmlns:content="http://purl.org/rss/1.0/modules/content/" xmlns:atom="http://www.w3.org/2005/Atom">
<channel>
  <title>The Test Show</title>
  <link>https://example.com/show</link>
  <atom:link href="https://example.com/feed.xml" rel="self" type="application/rss+xml"/>
  <language>en-us</language>
  <description><![CDATA[<p>A show about <b>testing</b> &amp; things.</p>]]></description>
  <itunes:author>Test Author</itunes:author>
  <itunes:image href="https://example.com/art.jpg"/>
  <image><url>https://example.com/old.png</url><title>Ignored</title></image>
  <itunes:category text="Technology"><itunes:category text="Tech News"/></itunes:category>
  <category>Gadgets</category>
  <item>
    <title>Episode Three</title>
    <guid isPermaLink="false">ep-3</guid>
    <pubDate>Tue, 10 Jun 2025 04:00:00 GMT</pubDate>
    <enclosure url="https://cdn.example.com/ep3.mp3" length="12345" type="audio/mpeg"/>
    <itunes:duration>1:02:03</itunes:duration>
    <itunes:image href="https://example.com/ep3.jpg"/>
    <description><![CDATA[Notes for <i>three</i><br/>second line]]></description>
  </item>
  <item>
    <title>Episode Two</title>
    <guid>ep-2</guid>
    <pubDate>Mon, 02 Jun 2025 09:30:00 -0500</pubDate>
    <enclosure url="https://cdn.example.com/ep2.m4a?x=1" length="999" type="audio/x-m4a"/>
    <itunes:duration>754</itunes:duration>
  </item>
  <item>
    <title>Episode One</title>
    <pubDate>Mon, 26 May 2025 12:00:00 EST</pubDate>
    <enclosure url="https://cdn.example.com/ep1.mp3" type="audio/mpeg"/>
    <itunes:duration>12:34</itunes:duration>
  </item>
  <item><title>No audio here</title><guid>blog-post</guid></item>
</channel>
</rss>
"""

final class PodcastTests: XCTestCase {
    var tmp: URL!, media: URL!, volume: URL!
    var db: LibraryDatabase!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("glir-pod-" + UUID().uuidString)
        media = tmp.appendingPathComponent("media"); volume = tmp.appendingPathComponent("volume")
        for d in [media!, volume!] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        db = try LibraryDatabase()
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: tmp) }

    // MARK: parsing

    func testParseFeed() throws {
        let f = try PodcastFeedParser.parse(Data(feedXML.utf8))
        XCTAssertEqual(f.title, "The Test Show")
        XCTAssertEqual(f.author, "Test Author")
        XCTAssertEqual(f.link, "https://example.com/show")
        XCTAssertEqual(f.imageURL, "https://example.com/art.jpg", "itunes:image wins over <image><url>")
        XCTAssertEqual(f.summary, "A show about testing & things.")
        XCTAssertEqual(f.language, "en-us")
        XCTAssertEqual(f.categories, ["Technology", "Tech News", "Gadgets"])
        XCTAssertEqual(f.items.count, 3, "items without an enclosure are skipped")
        let e3 = f.items[0]
        XCTAssertEqual(e3.guid, "ep-3"); XCTAssertEqual(e3.title, "Episode Three")
        XCTAssertEqual(e3.enclosureURL, "https://cdn.example.com/ep3.mp3")
        XCTAssertEqual(e3.enclosureType, "audio/mpeg"); XCTAssertEqual(e3.enclosureLength, 12345)
        XCTAssertEqual(e3.duration, 3723)
        XCTAssertEqual(e3.imageURL, "https://example.com/ep3.jpg")
        XCTAssertEqual(e3.summary, "Notes for three\nsecond line")
        XCTAssertEqual(e3.pubDate, Date(timeIntervalSince1970: 1749528000))
        XCTAssertEqual(f.items[1].duration, 754)
        XCTAssertEqual(f.items[1].pubDate, Date(timeIntervalSince1970: 1748874600), "offset -0500")
        XCTAssertEqual(f.items[2].guid, "https://cdn.example.com/ep1.mp3", "guid falls back to the enclosure URL")
        XCTAssertEqual(f.items[2].duration, 754)
        XCTAssertEqual(f.items[2].pubDate, Date(timeIntervalSince1970: 1748278800) , "EST name")
    }

    func testRejectsNonFeeds() {
        XCTAssertThrowsError(try PodcastFeedParser.parse(Data("<html><body>hi</body></html>".utf8)))
        XCTAssertThrowsError(try PodcastFeedParser.parse(Data("not xml".utf8)))
    }

    func testDurations() {
        XCTAssertEqual(PodcastText.parseDuration("3600"), 3600)
        XCTAssertEqual(PodcastText.parseDuration("62:03"), 3723)
        XCTAssertEqual(PodcastText.parseDuration("1:02:03"), 3723)
        XCTAssertEqual(PodcastText.parseDuration("00:00:45"), 45)
        XCTAssertEqual(PodcastText.parseDuration("34.5"), 34.5)
        XCTAssertEqual(PodcastText.parseDuration(""), 0)
        XCTAssertEqual(PodcastText.parseDuration("abc"), 0)
        XCTAssertEqual(PodcastText.parseDuration("1:2:3:4"), 0)
    }

    func testDates() {
        let want = Date(timeIntervalSince1970: 1055217600) // 2003-06-10 04:00:00 UTC
        XCTAssertEqual(PodcastDates.parse("Tue, 10 Jun 2003 04:00:00 GMT"), want)
        XCTAssertEqual(PodcastDates.parse("Tue, 10 Jun 2003 04:00:00 +0000"), want)
        XCTAssertEqual(PodcastDates.parse("Tue, 10 Jun 2003 00:00:00 EDT"), want)
        XCTAssertEqual(PodcastDates.parse("10 Jun 2003 04:00:00 UT"), want)
        XCTAssertEqual(PodcastDates.parse("Tue, 10 Jun 03 04:00:00 GMT"), want)
        XCTAssertEqual(PodcastDates.parse("2003-06-10T04:00:00Z"), want)
        XCTAssertNil(PodcastDates.parse("yesterday-ish"))
    }

    // MARK: fetching

    func testConditionalGetAndRedirect() async throws {
        final class Box: @unchecked Sendable { var requests: [URLRequest] = []; var step = 0 }
        let box = Box()
        let url = URL(string: "https://example.com/feed.xml")!
        let fetcher = PodcastFetcher { req in
            box.requests.append(req)
            box.step += 1
            if box.step == 1 {
                let r = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil,
                                        headerFields: ["ETag": "\"abc\"", "Last-Modified": "Mon, 02 Jun 2025 09:30:00 GMT"])!
                return (Data(feedXML.utf8), r, URL(string: "https://new.example.com/feed.xml"))
            }
            let r = HTTPURLResponse(url: req.url!, statusCode: 304, httpVersion: nil, headerFields: nil)!
            return (Data(), r, nil)
        }
        let first = try await fetcher.fetch(url)
        XCTAssertNil(box.requests[0].value(forHTTPHeaderField: "If-None-Match"))
        XCTAssertEqual(first.feed?.items.count, 3)
        XCTAssertEqual(first.etag, "\"abc\"")
        XCTAssertEqual(first.lastModified, "Mon, 02 Jun 2025 09:30:00 GMT")
        XCTAssertEqual(first.movedTo?.host, "new.example.com")
        let second = try await fetcher.fetch(url, etag: first.etag, lastModified: first.lastModified)
        XCTAssertEqual(box.requests[1].value(forHTTPHeaderField: "If-None-Match"), "\"abc\"")
        XCTAssertEqual(box.requests[1].value(forHTTPHeaderField: "If-Modified-Since"), "Mon, 02 Jun 2025 09:30:00 GMT")
        XCTAssertTrue(second.notModified)
        XCTAssertEqual(second.etag, "\"abc\"")
    }

    func testHTTPError() async {
        let fetcher = PodcastFetcher { req in (Data(), HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!, nil) }
        do { _ = try await fetcher.fetch(URL(string: "https://example.com/x")!); XCTFail() }
        catch { XCTAssertEqual(error as? PodcastFeedError, .http(404)) }
    }

    // MARK: directory + OPML

    func testSearchParsing() {
        XCTAssertEqual(PodcastDirectory.searchURL(term: "hello world")?.absoluteString,
                       "https://itunes.apple.com/search?media=podcast&entity=podcast&limit=25&term=hello%20world")
        let json = #"{"resultCount":3,"results":[{"collectionName":"Show A","artistName":"Ann","feedUrl":"https://a.example/feed","artworkUrl100":"https://a.example/100.jpg","artworkUrl600":"https://a.example/600.jpg"},{"collectionName":"No Feed","artistName":"X"},{"trackName":"Show B","artistName":"Bob","feedUrl":"https://b.example/feed","artworkUrl100":"https://b.example/100.jpg"}]}"#
        let r = PodcastDirectory.parse(Data(json.utf8))
        XCTAssertEqual(r.map(\.title), ["Show A", "Show B"])
        XCTAssertEqual(r[0].artworkURL, "https://a.example/600.jpg")
        XCTAssertEqual(r[1].artworkURL, "https://b.example/100.jpg")
        XCTAssertTrue(PodcastDirectory.parse(Data("garbage".utf8)).isEmpty)
    }

    func testFeedURLNormalizing() {
        XCTAssertEqual(PodcastDirectory.normalizedFeedURL(" https://example.com/feed.xml ")?.absoluteString, "https://example.com/feed.xml")
        XCTAssertEqual(PodcastDirectory.normalizedFeedURL("feed://example.com/rss")?.absoluteString, "https://example.com/rss")
        XCTAssertEqual(PodcastDirectory.normalizedFeedURL("itpc://example.com/rss")?.absoluteString, "https://example.com/rss")
        XCTAssertEqual(PodcastDirectory.normalizedFeedURL("feed:https://example.com/rss")?.absoluteString, "https://example.com/rss")
        XCTAssertEqual(PodcastDirectory.normalizedFeedURL("http://localhost:8000/feed.xml")?.absoluteString, "http://localhost:8000/feed.xml")
        XCTAssertNil(PodcastDirectory.normalizedFeedURL("this american life"))
        XCTAssertNil(PodcastDirectory.normalizedFeedURL("ftp://example.com/x"))
    }

    func testOPMLRoundTrip() {
        let feeds = [OPMLFeed(title: "Fish & Chips", feedURL: "https://a.example/feed?x=1&y=2", siteURL: "https://a.example"),
                     OPMLFeed(title: "Plain", feedURL: "https://b.example/rss")]
        let xml = OPML.write(feeds)
        XCTAssertTrue(xml.contains("Fish &amp; Chips"))
        XCTAssertEqual(OPML.parse(Data(xml.utf8)), feeds)
        let nested = #"<opml version="1.0"><body><outline text="Group"><outline type="rss" text="One" xmlUrl="https://one.example/f"/><outline type="rss" title="Dup" XMLURL="https://one.example/f"/><outline text="no feed"/></outline></body></opml>"#
        XCTAssertEqual(OPML.parse(Data(nested.utf8)), [OPMLFeed(title: "One", feedURL: "https://one.example/f")])
    }

    // MARK: database

    func subscribe() throws -> Podcast {
        let p = try db.insertPodcast(Podcast(feedURL: "https://example.com/feed.xml"))
        try db.apply(feed: PodcastFeedParser.parse(Data(feedXML.utf8)), toPodcast: p.id!, etag: "e1", lastModified: "lm")
        return try db.podcast(id: p.id!)!
    }

    func testApplyFeedAndRefresh() throws {
        let p = try subscribe()
        XCTAssertEqual(p.title, "The Test Show"); XCTAssertEqual(p.author, "Test Author")
        XCTAssertEqual(p.artworkURL, "https://example.com/art.jpg"); XCTAssertEqual(p.etag, "e1")
        XCTAssertNotNil(p.lastChecked)
        var eps = try db.episodes(podcastId: p.id!)
        XCTAssertEqual(eps.count, 3)
        XCTAssertEqual(try db.unplayedCounts()[p.id!], 3)
        // played state survives a refresh; a new episode is reported as new
        let ep3 = eps.first { $0.guid == "ep-3" }!
        try db.setEpisodePlayed(id: ep3.id!, played: true)
        var feed = try PodcastFeedParser.parse(Data(feedXML.utf8))
        var extra = ParsedEpisode(); extra.guid = "ep-4"; extra.title = "Episode Four"; extra.enclosureURL = "https://cdn.example.com/ep4.mp3"
        feed.items.insert(extra, at: 0)
        feed.items[1].title = "Episode Three (edited)"
        let added = try db.apply(feed: feed, toPodcast: p.id!)
        XCTAssertEqual(added.count, 1)
        eps = try db.episodes(podcastId: p.id!)
        XCTAssertEqual(eps.count, 4)
        let again = eps.first { $0.guid == "ep-3" }!
        XCTAssertTrue(again.played); XCTAssertEqual(again.title, "Episode Three (edited)")
        XCTAssertEqual(try db.unplayedCounts()[p.id!], 3)
        // unsubscribing removes the episodes
        try db.deletePodcast(id: p.id!)
        XCTAssertTrue(try db.episodes(podcastId: p.id!).isEmpty)
    }

    func testMigrationOnExistingStyleDatabase() throws {
        XCTAssertEqual(try db.podcasts().count, 0)
        _ = try subscribe()
        XCTAssertEqual(try db.podcasts().map(\.title), ["The Test Show"])
    }

    // MARK: policies

    func testDownloadPolicy() throws {
        var p = try subscribe()
        var eps = try db.episodes(podcastId: p.id!)
        p.downloadMode = .manual
        XCTAssertTrue(PodcastPolicy.toDownload(podcast: p, episodes: eps).isEmpty)
        p.downloadMode = .newest; p.downloadCount = 2
        XCTAssertEqual(PodcastPolicy.toDownload(podcast: p, episodes: eps).map(\.guid), ["ep-3", "ep-2"])
        // newest N counts the newest episodes overall: a played one uses up a slot
        eps[eps.firstIndex { $0.guid == "ep-3" }!].played = true
        XCTAssertEqual(PodcastPolicy.toDownload(podcast: p, episodes: eps).map(\.guid), ["ep-2"])
        // already downloaded or deleted-by-hand episodes are left alone
        eps[eps.firstIndex { $0.guid == "ep-2" }!].userDeleted = true
        XCTAssertTrue(PodcastPolicy.toDownload(podcast: p, episodes: eps).isEmpty)
        p.downloadMode = .allUnplayed
        XCTAssertEqual(PodcastPolicy.toDownload(podcast: p, episodes: eps).map(\.guid).count, 1)
    }

    func testDeleteRulesAndSort() throws {
        var p = try subscribe()
        let now = Date()
        func ep(_ g: String, track: Int64?, played: Bool, ago: TimeInterval) -> PodcastEpisode {
            var e = PodcastEpisode(podcastId: p.id!, guid: g)
            e.trackId = track; e.downloaded = track != nil; e.played = played; e.playedDate = now.addingTimeInterval(-ago)
            return e
        }
        let eps = [ep("a", track: 1, played: true, ago: 60), ep("b", track: 2, played: true, ago: 8 * 86_400),
                   ep("c", track: 3, played: false, ago: 0), ep("d", track: nil, played: true, ago: 99)]
        p.deleteMode = .never
        XCTAssertTrue(PodcastPolicy.toDelete(podcast: p, episodes: eps, now: now).isEmpty)
        p.deleteMode = .afterPlayed
        XCTAssertEqual(PodcastPolicy.toDelete(podcast: p, episodes: eps, now: now).map(\.guid), ["a", "b"])
        XCTAssertEqual(PodcastPolicy.toDelete(podcast: p, episodes: eps, now: now, keeping: [1]).map(\.guid), ["b"], "what is playing is spared")
        p.deleteMode = .afterWeek
        XCTAssertEqual(PodcastPolicy.toDelete(podcast: p, episodes: eps, now: now).map(\.guid), ["b"])
        let all = try db.episodes(podcastId: p.id!)
        XCTAssertEqual(PodcastPolicy.sorted(all, by: .newestFirst).map(\.guid), ["ep-3", "ep-2", "https://cdn.example.com/ep1.mp3"])
        XCTAssertEqual(PodcastPolicy.sorted(all, by: .oldestFirst).map(\.guid).first, "https://cdn.example.com/ep1.mp3")
    }

    func testRefreshDueAndFinished() {
        var p = Podcast(feedURL: "x")
        let now = Date()
        p.refreshMode = .manual; XCTAssertFalse(PodcastPolicy.isDue(p, now: now))
        p.refreshMode = .hourly; XCTAssertTrue(PodcastPolicy.isDue(p, now: now), "never checked")
        p.lastChecked = now.addingTimeInterval(-1800); XCTAssertFalse(PodcastPolicy.isDue(p, now: now))
        p.lastChecked = now.addingTimeInterval(-3700); XCTAssertTrue(PodcastPolicy.isDue(p, now: now))
        p.refreshMode = .weekly; XCTAssertFalse(PodcastPolicy.isDue(p, now: now))
        XCTAssertTrue(PodcastPolicy.isFinished(position: 95, duration: 100))
        XCTAssertFalse(PodcastPolicy.isFinished(position: 94, duration: 100))
        XCTAssertFalse(PodcastPolicy.isFinished(position: 10, duration: 0))
    }

    // MARK: files + download

    func testFileNaming() {
        var e = PodcastEpisode(podcastId: 1, guid: "g")
        e.title = "What: a/title?"; e.pubDate = Date(timeIntervalSince1970: 1749528000)
        e.enclosureURL = "https://cdn.example.com/a.m4a?x=1"; e.enclosureType = "audio/x-m4a"
        XCTAssertEqual(PodcastFiles.relativePath(show: "My Show: Part 2", episode: e), "Podcasts/My Show_ Part 2/2025-06-10 What_ a_title_.m4a")
        e.enclosureURL = "https://cdn.example.com/stream"; e.enclosureType = "audio/mpeg"
        XCTAssertTrue(PodcastFiles.relativePath(show: "S", episode: e).hasSuffix(".mp3"))
    }

    func testDownloadCreatesPodcastTrack() async throws {
        let p = try subscribe()
        let ep = try db.episodes(podcastId: p.id!).first { $0.guid == "ep-3" }!
        let src = tmp.appendingPathComponent("remote.mp3")
        try Data([0xFF, 0xFB, 0x90, 0x64, 1, 2, 3]).write(to: src)
        let dl = PodcastDownloader(db: db, mediaRoot: media) { _ in
            let c = self.tmp.appendingPathComponent("dl-" + UUID().uuidString); try FileManager.default.copyItem(at: src, to: c); return c
        }
        let t = try await dl.download(episodeId: ep.id!)
        XCTAssertEqual(t.mediaKind, MediaKind.podcast)
        XCTAssertTrue(t.isPodcast); XCTAssertTrue(t.isSpoken); XCTAssertTrue(t.remembersPosition)
        XCTAssertEqual(t.relativePath, "Podcasts/The Test Show/2025-06-10 Episode Three.mp3")
        XCTAssertEqual(t.album, "The Test Show"); XCTAssertEqual(t.artist, "Test Author")
        XCTAssertEqual(t.duration, 3723, accuracy: 1, "falls back to the feed's duration")
        XCTAssertTrue(FileManager.default.fileExists(atPath: media.appendingPathComponent(t.relativePath).path))
        let linked = try db.episode(id: ep.id!)!
        XCTAssertTrue(linked.downloaded); XCTAssertEqual(linked.trackId, t.id)
        // downloading again reuses the file
        let again = try await dl.download(episodeId: ep.id!)
        XCTAssertEqual(again.id, t.id)
        // playback: position mirrors the bookmark; finishing marks played once
        try db.setBookmark(id: t.id!, seconds: 120)
        XCTAssertEqual(try db.episode(id: ep.id!)!.position, 120)
        XCTAssertTrue(try db.markEpisodePlayed(trackId: t.id!))
        XCTAssertFalse(try db.markEpisodePlayed(trackId: t.id!))
        XCTAssertTrue(try db.episode(id: ep.id!)!.played)
        // removing the track from the library un-downloads the episode
        try db.deleteTracks(ids: [t.id!])
        let after = try db.episodes(podcastId: p.id!).first { $0.guid == "ep-3" }!
        XCTAssertFalse(after.downloaded); XCTAssertNil(after.trackId)
    }

    // MARK: device sync

    func podTrack(_ id: Int64, show: String, _ title: String, day: String) throws -> Track {
        var t = Track(relativePath: "Podcasts/\(show)/\(day) \(title).mp3")
        t.id = id; t.mediaKind = MediaKind.podcast; t.title = title; t.album = show; t.artist = show
        let u = media.appendingPathComponent(t.relativePath)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        var data = ID3Writer.build(t.makeTag()); data.append(Data([0xFF, 0xFB, 0x90, 0x64, UInt8(id)]))
        try data.write(to: u); t.fileSize = Int64(data.count)
        return t
    }

    func testPodcastDeviceSync() throws {
        let a1 = try podTrack(1, show: "Show A", "One", day: "2025-06-01")
        let a2 = try podTrack(2, show: "Show A", "Two", day: "2025-06-08")
        let b1 = try podTrack(3, show: "Show B", "Uno", day: "2025-06-02")
        var song = Track(relativePath: "Band/Album/01 Song.mp3"); song.id = 9; song.title = "Song"; song.artist = "Band"; song.album = "Album"; song.trackNumber = 1
        let su = media.appendingPathComponent(song.relativePath)
        try FileManager.default.createDirectory(at: su.deletingLastPathComponent(), withIntermediateDirectories: true)
        var sd = ID3Writer.build(song.makeTag()); sd.append(Data([0xFF, 0xFB, 1])); try sd.write(to: su); song.fileSize = Int64(sd.count)
        let lib = [a1, a2, b1, song]
        var info: [Int64: PodcastSyncInfo] = [1: .init(feedURL: "feedA", played: false), 2: .init(feedURL: "feedA", played: false),
                                              3: .init(feedURL: "feedB", played: false)]
        var profile = DeviceProfile.innioasisY2
        let fm = FileManager.default

        func run(_ s: DeviceSettings) throws -> SyncPlan {
            let (desired, lists) = SyncPlanner.selection(library: lib, playlists: [], settings: s, podcasts: info)
            let manifest = SyncManifest.read(volume: volume)
            let plan = SyncPlanner.plan(desired: desired, playlists: lists, manifest: manifest, profile: profile, volume: volume)
            try SyncEngine().run(plan, manifest: manifest, profile: profile, volume: volume, mediaRoot: media, availableBytes: nil) { _ in }
            return plan
        }
        var s = DeviceSettings()
        XCTAssertEqual(s.podcastScope, .nothing, "podcasts are off until chosen")
        s.audiobookScope = .nothing; s.scope = .nothing
        XCTAssertEqual(try run(s).copies.count, 0)

        s.podcastScope = .everything
        let plan = try run(s)
        XCTAssertEqual(plan.copies.count, 3)
        XCTAssertTrue(fm.fileExists(atPath: volume.appendingPathComponent("Podcasts/Show A/2025-06-01 One.mp3").path))
        XCTAssertTrue(fm.fileExists(atPath: volume.appendingPathComponent("Podcasts/Show B/2025-06-02 Uno.mp3").path))
        XCTAssertEqual(ID3Reader.read(url: volume.appendingPathComponent("Podcasts/Show A/2025-06-08 Two.mp3"))?.album, "Show A")

        // playing an episode removes it from the device on the next sync (and its empty folder)
        info[3] = .init(feedURL: "feedB", played: true)
        let p2 = try run(s)
        XCTAssertEqual(p2.deletions, ["Podcasts/Show B/2025-06-02 Uno.mp3"])
        XCTAssertEqual(p2.copies.count, 0)
        XCTAssertFalse(fm.fileExists(atPath: volume.appendingPathComponent("Podcasts/Show B").path))
        XCTAssertEqual(Set(SyncManifest.read(volume: volume).tracks.keys), ["1", "2"])

        // selected shows only
        s.podcastScope = .selected; s.podcastShows = ["feedB"]
        info[3] = .init(feedURL: "feedB", played: false)
        _ = try run(s)
        XCTAssertEqual(Set(SyncManifest.read(volume: volume).tracks.keys), ["3"])
        XCTAssertFalse(fm.fileExists(atPath: volume.appendingPathComponent("Podcasts/Show A").path))

        // a played episode dragged on by hand is not carried; unplayed ones are
        s.podcastScope = .nothing; s.manualTrackIds = [1, 2]
        info[1] = .init(feedURL: "feedA", played: true)
        _ = try run(s)
        XCTAssertEqual(Set(SyncManifest.read(volume: volume).tracks.keys), ["2"])

        // the folder is configurable, including nested under Audiobooks
        profile.podcastFolder = "Audiobooks/Podcasts"
        let p4 = try run(s)
        XCTAssertEqual(p4.copies.map(\.path), ["Audiobooks/Podcasts/Show A/2025-06-08 Two.mp3"])
        XCTAssertTrue(fm.fileExists(atPath: volume.appendingPathComponent("Audiobooks/Podcasts/Show A/2025-06-08 Two.mp3").path))
        XCTAssertEqual(profile.managedFolders, ["Music", "Audiobooks"])
        XCTAssertEqual(DeviceProfile.cleanFolder(" /My Pods/../x:y/ "), "My Pods/x_y")
        XCTAssertEqual(DeviceProfile.cleanFolder(""), "Podcasts")
        XCTAssertEqual(DeviceProfile.innioasisY2.podcastFolder, "Podcasts")
    }

    func testPodcastSettingsDecode() throws {
        let old = #"{"autoSync":true,"scope":"everything"}"#
        var s = try JSONDecoder().decode(DeviceSettings.self, from: Data(old.utf8))
        XCTAssertEqual(s.podcastScope, .nothing); XCTAssertNil(s.podcastFolder)
        s.podcastScope = .selected; s.podcastShows = ["f"]; s.podcastFolder = "Pods"
        let back = try JSONDecoder().decode(DeviceSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back, s)
    }
}
