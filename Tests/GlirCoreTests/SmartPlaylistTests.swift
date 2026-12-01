import XCTest
@testable import GlirCore

struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state }
}

final class SmartPlaylistTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    var ctx: SmartContext { SmartContext(now: now, calendar: cal) }

    func t(_ id: Int64, _ title: String, artist: String = "A", album: String = "X", genre: String = "Rock",
           year: Int? = 2000, rating: Int = 0, plays: Int = 0, dur: Double = 180, size: Int64 = 3_000_000,
           added: Double = 0, played: Double? = nil, enabled: Bool = true, kind: String = "music") -> Track {
        var t = Track(relativePath: "\(id).mp3"); t.id = id; t.title = title; t.artist = artist; t.album = album
        t.genre = genre; t.year = year; t.rating = rating; t.playCount = plays; t.duration = dur; t.fileSize = size
        t.dateAdded = now.addingTimeInterval(-added * 86400)
        t.lastPlayed = played.map { now.addingTimeInterval(-$0 * 86400) }
        t.enabled = enabled; t.mediaKind = kind
        return t
    }
    func ids(_ l: [Track]) -> [Int64] { l.compactMap(\.id) }
    func eval(_ rules: SmartGroup, _ tracks: [Track], limit: SmartLimit? = nil, checked: Bool = false) -> [Int64] {
        var rng = SeededRNG(state: 7)
        return ids(SmartEvaluator.evaluate(SmartPlaylist(rules: rules, limit: limit, matchOnlyChecked: checked),
                                           tracks: tracks, context: ctx, using: &rng))
    }
    func g(_ all: Bool, _ r: SmartRule...) -> SmartGroup { SmartGroup(matchAll: all, nodes: r.map { .rule($0) }) }
    func g(_ r: SmartRule...) -> SmartGroup { SmartGroup(matchAll: true, nodes: r.map { .rule($0) }) }

    func testTextOperators() {
        let a = t(1, "Café Blue"), b = t(2, "Blue Moon"), c = t(3, "Red")
        let all = [a, b, c]
        XCTAssertEqual(eval(g(.text(.title, .contains, "cafe")), all), [1])   // case + diacritic insensitive
        XCTAssertEqual(eval(g(.text(.title, .doesNotContain, "blue")), all), [3])
        XCTAssertEqual(eval(g(.text(.title, .is, "red")), all), [3])
        XCTAssertEqual(eval(g(.text(.title, .isNot, "red")), all), [1, 2])
        XCTAssertEqual(eval(g(.text(.title, .startsWith, "blue")), all), [2])
        XCTAssertEqual(eval(g(.text(.title, .endsWith, "blue")), all), [1])
        XCTAssertEqual(eval(g(.text(.comment, .doesNotContain, "x")), all), [1, 2, 3])   // empty field
    }

    func testNumberOperators() {
        let all = [t(1, "a", year: 1999, rating: 40, plays: 0), t(2, "b", year: 2005, rating: 80, plays: 5),
                   t(3, "c", year: nil, rating: 100, plays: 10)]
        XCTAssertEqual(eval(g(.number(.year, .greaterThan, 2000)), all), [2])
        XCTAssertEqual(eval(g(.number(.year, .lessThan, 2000)), all), [1, 3])   // missing year counts as 0
        XCTAssertEqual(eval(g(.number(.rating, .inRange, 80, 100)), all), [2, 3])
        XCTAssertEqual(eval(g(.number(.rating, .inRange, 100, 80)), all), [2, 3])   // reversed bounds
        XCTAssertEqual(eval(g(.number(.playCount, .is, 5)), all), [2])
        XCTAssertEqual(eval(g(.number(.playCount, .isNot, 5)), all), [1, 3])
        XCTAssertEqual(eval(g(.number(.playCount, .is, 0)), all), [1])
    }

    func testDurationBitrateSkipsTrackNumber() {
        var a = t(1, "a", dur: 100); a.bitrate = 128; a.skipCount = 3; a.trackNumber = 2
        var b = t(2, "b", dur: 400); b.bitrate = 320
        XCTAssertEqual(eval(g(.number(.duration, .greaterThan, 300)), [a, b]), [2])
        XCTAssertEqual(eval(g(.number(.bitrate, .lessThan, 200)), [a, b]), [1])
        XCTAssertEqual(eval(g(.number(.skipCount, .greaterThan, 0)), [a, b]), [1])
        XCTAssertEqual(eval(g(.number(.trackNumber, .is, 2)), [a, b]), [1])
    }

    func testDateOperators() {
        let all = [t(1, "a", added: 2, played: 1), t(2, "b", added: 20, played: 40), t(3, "c", added: 100, played: nil)]
        XCTAssertEqual(eval(g(.last(.dateAdded, 7, .days)), all), [1])
        XCTAssertEqual(eval(g(.last(.dateAdded, 4, .weeks)), all), [1, 2])
        XCTAssertEqual(eval(g(.last(.dateAdded, 2, .months)), all), [1, 2])
        XCTAssertEqual(eval(g(.last(.lastPlayed, 30, .days)), all), [1])
        XCTAssertEqual(eval(g(.last(.lastPlayed, 30, .days, op: .notInTheLast)), all), [2, 3])   // never played counts
        var after = SmartRule(.dateAdded, .after); after.date = now.addingTimeInterval(-30 * 86400)
        XCTAssertEqual(eval(g(after), all), [1, 2])
        var before = SmartRule(.dateAdded, .before); before.date = now.addingTimeInterval(-30 * 86400)
        XCTAssertEqual(eval(g(before), all), [3])
        var range = SmartRule(.dateAdded, .inRange)
        range.date = now.addingTimeInterval(-25 * 86400); range.date2 = now.addingTimeInterval(-15 * 86400)
        XCTAssertEqual(eval(g(range), all), [2])
        var on = SmartRule(.dateAdded, .is); on.date = now.addingTimeInterval(-20 * 86400 + 3600)
        XCTAssertEqual(eval(g(on), all), [2])
    }

    func testKindAndChecked() {
        let all = [t(1, "a"), t(2, "b", enabled: false), t(3, "c", kind: "audiobook")]
        var k = SmartRule(.kind, .is); k.text = "audiobook"
        XCTAssertEqual(eval(g(k), all), [3])
        k.op = .isNot
        XCTAssertEqual(eval(g(k), all), [1, 2])
        XCTAssertEqual(eval(g(SmartRule(.checked, .isTrue)), all), [1, 3])
        XCTAssertEqual(eval(g(SmartRule(.checked, .isFalse)), all), [2])
        XCTAssertEqual(eval(SmartGroup(), all, checked: true), [1, 3])   // empty rules + only checked
    }

    func testPlaylistMembership() {
        let all = [t(1, "a"), t(2, "b"), t(3, "c")]
        var r = SmartRule(.playlist, .is); r.playlistId = 5
        let c = SmartContext(now: now, calendar: cal) { $0 == 5 ? [2, 3] : [] }
        var rng = SeededRNG(state: 1)
        XCTAssertEqual(ids(SmartEvaluator.evaluate(SmartPlaylist(rules: g(r)), tracks: all, context: c, using: &rng)), [2, 3])
        r.op = .isNot
        XCTAssertEqual(ids(SmartEvaluator.evaluate(SmartPlaylist(rules: g(r)), tracks: all, context: c, using: &rng)), [1])
    }

    func testMatchAllAnyAndNesting() {
        let all = [t(1, "a", artist: "X", genre: "Rock", rating: 100), t(2, "b", artist: "X", genre: "Jazz", rating: 20),
                   t(3, "c", artist: "Y", genre: "Jazz", rating: 100), t(4, "d", artist: "Z", genre: "Pop", rating: 100)]
        let artistX = SmartRule.text(.artist, .is, "x"), jazz = SmartRule.text(.genre, .is, "jazz")
        XCTAssertEqual(eval(g(true, artistX, jazz), all), [2])
        XCTAssertEqual(eval(g(false, artistX, jazz), all), [1, 2, 3])
        // rating = 5 stars AND (artist X OR genre Jazz)
        let nested = SmartGroup(matchAll: true, nodes: [
            .rule(.number(.rating, .is, 100)),
            .group(SmartGroup(matchAll: false, nodes: [.rule(artistX), .rule(jazz)])),
        ])
        XCTAssertEqual(eval(nested, all), [1, 3])
        // deeper: NOT-ish via nested all inside any
        let deep = SmartGroup(matchAll: false, nodes: [
            .group(SmartGroup(matchAll: true, nodes: [.rule(artistX), .group(g(true, .number(.rating, .lessThan, 50)))])),
            .rule(.text(.genre, .is, "pop")),
        ])
        XCTAssertEqual(eval(deep, all), [2, 4])
        XCTAssertEqual(eval(SmartGroup(matchAll: false), all), [1, 2, 3, 4])   // empty = everything
    }

    func testLimitsAndSelection() {
        let all = [t(1, "b", plays: 5, added: 3, played: 9), t(2, "a", plays: 9, added: 1, played: 1),
                   t(3, "c", plays: 1, added: 2, played: nil), t(4, "d", rating: 100, plays: 3, added: 4, played: 5)]
        func lim(_ n: Double, _ u: SmartLimitUnit = .songs, _ s: SmartSelection) -> [Int64] {
            eval(SmartGroup(), all, limit: SmartLimit(value: n, unit: u, selectedBy: s))
        }
        XCTAssertEqual(lim(2, .songs, .mostPlayed), [2, 1])
        XCTAssertEqual(lim(2, .songs, .leastPlayed), [3, 4])
        XCTAssertEqual(lim(1, .songs, .highestRated), [4])
        XCTAssertEqual(lim(1, .songs, .lowestRated), [1])   // ties keep library order
        XCTAssertEqual(lim(2, .songs, .mostRecentlyAdded), [2, 3])
        XCTAssertEqual(lim(2, .songs, .leastRecentlyAdded), [4, 1])
        XCTAssertEqual(lim(2, .songs, .mostRecentlyPlayed), [2, 4])
        XCTAssertEqual(lim(1, .songs, .leastRecentlyPlayed), [3])   // never played first
        XCTAssertEqual(lim(2, .songs, .title), [2, 1])
        XCTAssertEqual(lim(9, .songs, .title), [2, 1, 3, 4])
        XCTAssertEqual(lim(0, .songs, .title).count, 4)   // zero = no limit
    }

    func testLimitUnits() {
        let all = [t(1, "a", plays: 3, dur: 600, size: 40_000_000), t(2, "b", plays: 2, dur: 600, size: 40_000_000),
                   t(3, "c", plays: 1, dur: 120, size: 5_000_000)]
        func lim(_ n: Double, _ u: SmartLimitUnit) -> [Int64] {
            eval(SmartGroup(), all, limit: SmartLimit(value: n, unit: u, selectedBy: .mostPlayed))
        }
        XCTAssertEqual(lim(12, .minutes), [1, 3])      // 10 + (20 doesn't fit) + 2
        XCTAssertEqual(lim(0.5, .hours), [1, 2, 3])
        XCTAssertEqual(lim(0.25, .hours), [1, 3])
        XCTAssertEqual(lim(45, .megabytes), [1, 3])
        XCTAssertEqual(lim(0.05, .gigabytes), [1, 3])
        XCTAssertEqual(lim(0.04, .gigabytes), [1])
    }

    func testRandomIsSeededAndStaysWithinMatches() {
        let all = (1...30).map { t(Int64($0), "s\($0)", genre: $0 % 2 == 0 ? "Even" : "Odd") }
        let rules = g(.text(.genre, .is, "even"))
        let l = SmartLimit(value: 5, unit: .songs, selectedBy: .random)
        let a = eval(rules, all, limit: l), b = eval(rules, all, limit: l)
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.count, 5)
        XCTAssertTrue(a.allSatisfy { $0 % 2 == 0 })
        XCTAssertNotEqual(a, [2, 4, 6, 8, 10])
    }

    func testOnlyCheckedAppliesBeforeLimit() {
        let all = [t(1, "a", plays: 9, enabled: false), t(2, "b", plays: 5), t(3, "c", plays: 1)]
        XCTAssertEqual(eval(SmartGroup(), all, limit: SmartLimit(value: 1, selectedBy: .mostPlayed), checked: true), [2])
    }

    func testCodableRoundTripAndTolerantDecode() throws {
        var r = SmartRule.last(.dateAdded, 3, .weeks); r.playlistId = 4
        let sp = SmartPlaylist(rules: SmartGroup(matchAll: false, nodes: [.rule(r), .group(g(true, .text(.artist, .contains, "x")))]),
                               limit: SmartLimit(value: 2, unit: .gigabytes, selectedBy: .highestRated),
                               matchOnlyChecked: true, liveUpdating: false)
        let data = try JSONEncoder().encode(sp)
        XCTAssertEqual(try JSONDecoder().decode(SmartPlaylist.self, from: data), sp)
        let minimal = #"{"rules":{"matchAll":true,"nodes":[{"rule":{"field":"artist","op":"is","text":"q"}}]},"matchOnlyChecked":false,"liveUpdating":true}"#
        let d = try JSONDecoder().decode(SmartPlaylist.self, from: Data(minimal.utf8))
        XCTAssertEqual(d.rules.nodes.count, 1)
        XCTAssertNil(d.limit)
    }

    func testOperatorsPerFieldType() {
        XCTAssertTrue(SmartField.title.operators.contains(.startsWith))
        XCTAssertTrue(SmartField.rating.operators.contains(.inRange))
        XCTAssertTrue(SmartField.dateAdded.operators.contains(.inTheLast))
        XCTAssertEqual(SmartField.checked.operators, [.isTrue, .isFalse])
        for f in SmartField.allCases { XCTAssertFalse(f.operators.isEmpty) }
    }

    // MARK: database + folders

    func testDatabaseSmartPlaylistAndFolders() throws {
        let db = try LibraryDatabase()
        let folder = try db.createFolder(name: "Genres")
        let sub = try db.createFolder(name: "Sub", parentId: folder.id)
        let smart = try db.createSmartPlaylist(name: "Rock", smart: SmartPlaylist(rules: g(.text(.genre, .is, "rock"))), parentId: sub.id)
        let manual = try db.createPlaylist(name: "Manual")
        var all = try db.allPlaylists()
        XCTAssertEqual(all.first { $0.id == smart.id }?.smart?.rules.nodes.count, 1)
        XCTAssertTrue(all.first { $0.id == sub.id }!.isFolder)
        XCTAssertFalse(try db.movePlaylist(id: folder.id!, toParent: sub.id))        // cycle
        XCTAssertFalse(try db.movePlaylist(id: manual.id!, toParent: smart.id))      // not a folder
        XCTAssertTrue(try db.movePlaylist(id: manual.id!, toParent: folder.id))
        XCTAssertFalse(try db.movePlaylist(id: folder.id!, toParent: folder.id))
        all = try db.allPlaylists()
        XCTAssertEqual(Set(PlaylistResolver.descendants(of: folder.id!, in: all)), [sub.id!, smart.id!, manual.id!])
        try db.updateSmartPlaylist(id: smart.id!, smart: SmartPlaylist(rules: SmartGroup(), limit: SmartLimit(value: 3)))
        XCTAssertEqual(try db.allPlaylists().first { $0.id == smart.id }?.smart?.limit?.value, 3)
        try db.deletePlaylist(id: folder.id!)
        XCTAssertTrue(try db.allPlaylists().isEmpty)
    }

    func testResolveFoldersAndSmartReferences() {
        let tracks = [t(1, "a", genre: "Rock"), t(2, "b", genre: "Jazz"), t(3, "c", genre: "Rock")]
        var folder = Playlist(name: "F"); folder.id = 1; folder.isFolder = true
        var man = Playlist(name: "M"); man.id = 2; man.parentId = 1
        var smart = Playlist(name: "S"); smart.id = 3; smart.parentId = 1
        smart.smart = SmartPlaylist(rules: g(.text(.genre, .is, "rock")))
        var rule = SmartRule(.playlist, .is); rule.playlistId = 2
        var ref = Playlist(name: "R"); ref.id = 4
        ref.smart = SmartPlaylist(rules: g(rule))
        var cyc = Playlist(name: "C"); cyc.id = 5
        var cr = SmartRule(.playlist, .is); cr.playlistId = 5
        cyc.smart = SmartPlaylist(rules: g(cr))
        let r = PlaylistResolver.resolve(playlists: [folder, man, smart, ref, cyc], manual: [2: [3, 2]], tracks: tracks, now: now, calendar: cal)
        XCTAssertEqual(r[2], [3, 2])
        XCTAssertEqual(r[3], [1, 3])
        XCTAssertEqual(r[1], [3, 2, 1])      // children in order, de-duplicated
        XCTAssertEqual(r[4], [2, 3])         // sees manual membership
        XCTAssertEqual(r[5], [])             // self-reference terminates
    }

    func testNonLiveSmartPlaylistKeepsStoredContents() {
        var p = Playlist(name: "Frozen"); p.id = 1
        p.smart = SmartPlaylist(rules: g(.text(.genre, .is, "rock")), liveUpdating: false)
        let r = PlaylistResolver.resolve(playlists: [p], manual: [1: [2]], tracks: [t(1, "a", genre: "Rock"), t(2, "b", genre: "Jazz")])
        XCTAssertEqual(r[1], [2])
    }

    func testSyncSelectionAcceptsSmartPlaylistsAndFolders() {
        let tracks = (1...5).map { t(Int64($0), "s\($0)") }
        var folder = Playlist(name: "F"); folder.id = 10; folder.isFolder = true
        var smart = Playlist(name: "S"); smart.id = 11; smart.parentId = 10; smart.smart = SmartPlaylist()
        var man = Playlist(name: "M"); man.id = 12; man.parentId = 10
        var other = Playlist(name: "O"); other.id = 13
        let lists: [(Playlist, [Int64])] = [(folder, [1, 2, 4]), (smart, [1, 2]), (man, [4]), (other, [5])]
        var s = DeviceSettings(); s.scope = .selected; s.playlistIds = [11]
        var (chosen, pls) = SyncPlanner.selection(library: tracks, playlists: lists, settings: s)
        XCTAssertEqual(Set(ids(chosen)), [1, 2])
        XCTAssertEqual(pls.map(\.name), ["S"])
        s.playlistIds = [10]   // folder → children
        (chosen, pls) = SyncPlanner.selection(library: tracks, playlists: lists, settings: s)
        XCTAssertEqual(Set(ids(chosen)), [1, 2, 4])
        XCTAssertEqual(Set(pls.map(\.name)), ["S", "M"])   // folder itself isn't written
        s.scope = .everything
        (_, pls) = SyncPlanner.selection(library: tracks, playlists: lists, settings: s)
        XCTAssertEqual(Set(pls.map(\.name)), ["S", "M", "O"])
    }

    func testViewOptionsPersistence() {
        let suite = UserDefaults(suiteName: "glir-vo-" + UUID().uuidString)!
        let s = ViewOptionsStore(defaults: suite)
        XCTAssertEqual(s.options(for: "library"), ViewOptions())
        let o = ViewOptions(columns: ["title", "artist"], sort: [.init(key: "album", ascending: false)], grouping: .genre)
        s.set(o, for: "library")
        s.set(ViewOptions(grouping: .album), for: ViewOptionsStore.sourceKey(playlist: 3))
        let s2 = ViewOptionsStore(defaults: suite)
        XCTAssertEqual(s2.options(for: "library"), o)
        XCTAssertEqual(s2.options(for: "playlist:3").grouping, .album)
        XCTAssertEqual(s2.options(for: "audiobooks"), ViewOptions())
        s2.set(ViewOptions(), for: "library")
        XCTAssertEqual(ViewOptionsStore(defaults: suite).options(for: "library"), ViewOptions())
    }
}
