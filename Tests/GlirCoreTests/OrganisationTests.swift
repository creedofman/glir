import XCTest
@testable import GlirCore

final class OrganisationTests: XCTestCase {
    func track(_ title: String, artist: String, album: String, genre: String = "", n: Int = 1, rating: Int = 0) -> Track {
        var t = Track(relativePath: "\(artist)/\(album)/\(n) \(title).mp3")
        t.title = title; t.artist = artist; t.album = album; t.genre = genre; t.trackNumber = n; t.rating = rating
        return t
    }

    func testStripArticles() {
        XCTAssertEqual(SortKey.strip("The Beatles"), "Beatles")
        XCTAssertEqual(SortKey.strip("A Tribe Called Quest"), "Tribe Called Quest")
        XCTAssertEqual(SortKey.strip("An Albatross"), "Albatross")
        XCTAssertEqual(SortKey.strip("Anchor"), "Anchor")
        XCTAssertEqual(SortKey.strip("The "), "The ")
    }

    func testSortFieldWinsOverName() {
        var a = track("Zed", artist: "The Band", album: "The Album")
        XCTAssertEqual(SortKey.artist(a), "Band")
        a.sortArtist = "Zebra"; a.sortTitle = "Alpha"; a.sortAlbum = "Omega"
        XCTAssertEqual(SortKey.artist(a), "Zebra")
        XCTAssertEqual(SortKey.title(a), "Alpha")
        XCTAssertEqual(SortKey.album(a), "Omega")
        a.albumArtist = "Various"; a.sortAlbumArtist = "Mix"
        XCTAssertEqual(SortKey.albumArtist(a), "Mix")
    }

    func testSortingUsesSortFields() {
        var a = track("One", artist: "The Alpha", album: "X")
        var b = track("Two", artist: "Beta", album: "X")
        XCTAssertEqual(TrackSorting.compare(a, b, key: "artist"), .orderedAscending)   // "Alpha" < "Beta"
        a.sortArtist = "Zulu"
        XCTAssertEqual(TrackSorting.compare(a, b, key: "artist"), .orderedDescending)
        b.sortTitle = "AAA"; a.sortTitle = ""
        XCTAssertEqual(TrackSorting.compare(a, b, key: "title"), .orderedDescending)
    }

    func testTagRoundTripOfExtendedFields() throws {
        var t = ID3Tag()
        t.title = "T"; t.sortTitle = "Tee"; t.sortArtist = "Art, The"; t.sortAlbumArtist = "AA"; t.sortAlbum = "Alb"
        t.sortComposer = "Comp"; t.grouping = "Suite"; t.bpm = 128; t.lyrics = "Line one\nLine two é"
        let data = ID3Writer.build(t) + Data([0xFF, 0xFB, 0x90, 0x64])
        let r = try XCTUnwrap(ID3Reader.read(data: data))
        XCTAssertEqual(r.sortTitle, "Tee"); XCTAssertEqual(r.sortArtist, "Art, The")
        XCTAssertEqual(r.sortAlbumArtist, "AA"); XCTAssertEqual(r.sortAlbum, "Alb"); XCTAssertEqual(r.sortComposer, "Comp")
        XCTAssertEqual(r.grouping, "Suite"); XCTAssertEqual(r.bpm, 128)
        XCTAssertEqual(r.lyrics, "Line one\nLine two é")
    }

    func testTrackMigrationAndPersistence() throws {
        let db = try LibraryDatabase()
        var t = track("A", artist: "B", album: "C")
        t.sortArtist = "Bee"; t.grouping = "G"; t.bpm = 90; t.lyrics = "la"
        let saved = try db.insert(t)
        let back = try XCTUnwrap(db.track(id: saved.id!))
        XCTAssertEqual(back.sortArtist, "Bee"); XCTAssertEqual(back.bpm, 90); XCTAssertEqual(back.lyrics, "la")
    }

    func testBrowseItemsSortedByIgnoringArticles() {
        let list = [track("1", artist: "The Zebras", album: "Z"), track("2", artist: "Apple", album: "A"),
                    track("3", artist: "Apple", album: "B"), track("4", artist: "", album: "Q")]
        let items = LibraryBrowse.items(.artists, in: list)
        XCTAssertEqual(items.map(\.name), ["Apple", "The Zebras", ""])
        XCTAssertEqual(items[0].albums, 2); XCTAssertEqual(items[0].count, 2)
    }

    func testBrowseTracksOrdered() {
        let list = [track("b", artist: "X", album: "Two", n: 2), track("a", artist: "X", album: "One", n: 1), track("c", artist: "Y", album: "A")]
        XCTAssertEqual(LibraryBrowse.tracks(.artists, item: "X", in: list).map(\.title), ["a", "b"])
        XCTAssertEqual(LibraryBrowse.tracks(.artists, item: nil, in: list).count, 3)
    }

    func testColumnBrowserFiltersAndNormalizes() {
        let list = [track("1", artist: "A", album: "A1", genre: "Rock"), track("2", artist: "B", album: "B1", genre: "Jazz"),
                    track("3", artist: "A", album: "A2", genre: "Jazz")]
        var s = ColumnBrowserSelection()
        XCTAssertEqual(s.filter(list).count, 3)
        s.genre = "Jazz"
        XCTAssertEqual(s.filter(list).count, 2)
        XCTAssertEqual(s.artists(in: list).map(\.name), ["A", "B"])
        s.artist = "A"
        XCTAssertEqual(s.albums(in: list).map(\.name), ["A2"])
        s.album = "A2"
        XCTAssertEqual(s.filter(list).map(\.title), ["3"])
        s.genre = "Rock"   // A2 isn't Rock → artist stays (A is Rock), album drops
        XCTAssertEqual(s.normalized(in: list), ColumnBrowserSelection(genre: "Rock", artist: "A", album: nil))
    }

    func testAlbumRatingStoredAndAverage() throws {
        let list = [track("1", artist: "A", album: "X", rating: 80), track("2", artist: "A", album: "X", rating: 60),
                    track("3", artist: "A", album: "X")]
        XCTAssertEqual(AlbumRating.effective(stored: nil, tracks: list), .init(rating: 80, isComputed: true))
        XCTAssertEqual(AlbumRating.effective(stored: 40, tracks: list), .init(rating: 40, isComputed: false))
        XCTAssertEqual(AlbumRating.effective(stored: nil, tracks: [list[2]]), .init(rating: 0, isComputed: true))
        let db = try LibraryDatabase()
        let key = albumKey(list[0])
        try db.setAlbumRating(key, 60)
        XCTAssertEqual(try db.albumRatings()[key], 60)
        try db.setAlbumRating(key, 0)
        XCTAssertNil(try db.albumRatings()[key])
    }

    func testMP3HeaderInfo() {
        // MPEG1 Layer3, 128k, 44.1kHz, joint stereo
        let info = AudioFileInfo.readMP3Header([0, 0, 0xFF, 0xFB, 0x90, 0x64])
        XCTAssertEqual(info, AudioFileInfo(sampleRate: 44100, channels: 2))
        XCTAssertEqual(AudioFileInfo.readMP3Header([0xFF, 0xFB, 0x94, 0xC4])?.channels, 1)
    }
}
