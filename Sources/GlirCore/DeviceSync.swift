import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Profiles

/// How a particular player wants its files laid out. Adding a player = adding a profile.
public struct DeviceProfile: Codable, Equatable {
    public var id: String
    public var displayName: String
    /// Folder (relative to the volume root) that holds `Artist/Album/NN Title.mp3`.
    public var musicFolder: String
    /// Folder for .m3u playlists. Paths inside playlists are relative to this folder.
    public var playlistFolder: String
    /// Embedded cover art is shrunk to at most this many pixels on a side (baseline JPEG).
    public var artworkMaxPixels: Int
    /// Folder the player treats as audiobooks (resume, bookmarks, speed). Innioasis: "Audiobooks",
    /// capital A — anything outside it is treated as music.
    public var audiobookFolder: String = "Audiobooks"
    /// File extensions the player plays as music. Anything else in the library is left off the device
    /// (Glir never transcodes while syncing). Add "m4a", "flac"… only for players that handle them.
    public var musicFormats: [String] = ["mp3"]
    /// Where podcast episodes go (relative to the volume root; may be nested, e.g. "Audiobooks/Podcasts").
    /// Not assumed to be anything special on the player — configurable per device on the device page.
    public var podcastFolder: String = "Podcasts"
    /// Playlist file extension: "m3u" or "m3u8" (UTF-8; Rockbox prefers m3u8).
    public var playlistExtension: String = "m3u"

    public func supportsMusic(_ t: Track) -> Bool {
        musicFormats.contains(t.fileExtension.isEmpty ? "mp3" : t.fileExtension)
    }

    public static let innioasisY2 = DeviceProfile(
        id: "innioasis-y2", displayName: "Innioasis Y2",
        musicFolder: "Music", playlistFolder: "Music", artworkMaxPixels: 500, audiobookFolder: "Audiobooks",
        musicFormats: ["mp3"])

    /// Rockbox (any target): plays FLAC/OGG/Opus/M4A too; UTF-8 .m3u8 playlists in /Playlists.
    public static let rockbox = DeviceProfile(
        id: "rockbox", displayName: "Rockbox player",
        musicFolder: "Music", playlistFolder: "Playlists", artworkMaxPixels: 500, audiobookFolder: "Audiobooks",
        musicFormats: ["mp3", "flac", "ogg", "opus", "m4a", "aac", "wav"], playlistExtension: "m3u8")

    /// A plain USB player or SD card: MP3 in Music/, .m3u playlists beside the music.
    public static let genericUSB = DeviceProfile(
        id: "generic-usb", displayName: "Generic USB player / SD card",
        musicFolder: "Music", playlistFolder: "Music", artworkMaxPixels: 500, audiobookFolder: "Audiobooks",
        musicFormats: ["mp3"])

    /// FiiO / HiBy style players: lossless and AAC are fine (DSD is never synced).
    public static let fiioHiby = DeviceProfile(
        id: "fiio-hiby", displayName: "FiiO / HiBy player",
        musicFolder: "Music", playlistFolder: "Music", artworkMaxPixels: 800, audiobookFolder: "Audiobooks",
        musicFormats: ["mp3", "flac", "m4a", "aac", "wav", "ogg"], playlistExtension: "m3u8")

    /// A folder setting made safe for FAT: each component sanitized, empty = the default.
    public static func cleanFolder(_ s: String?, default def: String = "Podcasts") -> String {
        let parts = (s ?? "").split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        return parts.isEmpty ? def : parts.map { FileNaming.sanitize($0, maxLength: 60) }.joined(separator: "/")
    }

    /// Device path for a track. Music: `Music/Artist/Album/NN Title.mp3`.
    /// Audiobooks: `Audiobooks/Author/Book/NN Chapter.ext` (or `Author - Book/` when not nested).
    public func devicePath(for t: Track, nestedBooks: Bool = true, extensionOverride: String? = nil, single: Bool? = nil) -> String {
        if t.isPodcast {
            // Podcasts/<Show>/<date> <Episode>.ext — the date-prefixed library file name keeps episodes in order
            let name = (t.relativePath as NSString).lastPathComponent
            let show = FileNaming.sanitize(t.album.isEmpty ? "Unknown Show" : t.album)
            return Self.cleanFolder(podcastFolder) + "/" + show + "/" + (name.isEmpty ? FileNaming.fileName(for: t) : name)
        }
        if t.isAudiobook {
            let ext = extensionOverride ?? (t.fileExtension.isEmpty ? "mp3" : t.fileExtension)
            return audiobookFolder + "/" + FileNaming.bookPath(for: t, ext: ext, nested: nestedBooks, single: single)
        }
        return musicFolder + "/" + FileNaming.relativePath(for: t, ext: extensionOverride ?? (t.fileExtension.isEmpty ? "mp3" : t.fileExtension))
    }

    /// Top-level folders Glir manages on the device.
    public var managedFolders: [String] {
        var out = [musicFolder, audiobookFolder]
        if let top = Self.cleanFolder(podcastFolder).split(separator: "/").first.map(String.init), !out.contains(top) { out.append(top) }
        return out
    }

    public static let all: [DeviceProfile] = [.innioasisY2, .rockbox, .genericUSB, .fiioHiby]
    public static func named(_ id: String) -> DeviceProfile { all.first { $0.id == id } ?? .innioasisY2 }
}

/// Written to `<volume>/.glir/device.json` so Glir recognizes the device next time.
public struct DeviceIdentity: Codable, Equatable {
    public var id: String
    public var name: String
    public var profileId: String
    public var created: Date

    public init(name: String, profileId: String) {
        id = UUID().uuidString
        self.name = name
        self.profileId = profileId
        created = Date()
    }

    /// `.glir` on the device; devices set up before the rename still have `.crate`, which is used until migrated.
    static func metaFolder(_ root: URL) -> URL {
        let fm = FileManager.default
        let current = root.appendingPathComponent(".glir", isDirectory: true)
        if fm.fileExists(atPath: current.path) { return current }
        let legacy = root.appendingPathComponent(legacyFolderName, isDirectory: true)
        if fm.fileExists(atPath: legacy.path) { return legacy }
        return current
    }

    /// The folder name used when the app was called Crate.
    static let legacyFolderName = ".crate"

    /// Renames a pre-rename `.crate` folder to `.glir` (done when Glir next writes to the device).
    public static func migrateLegacyFolder(volume root: URL) {
        let fm = FileManager.default
        let legacy = root.appendingPathComponent(legacyFolderName, isDirectory: true)
        let current = root.appendingPathComponent(".glir", isDirectory: true)
        guard fm.fileExists(atPath: legacy.path), !fm.fileExists(atPath: current.path) else { return }
        try? fm.moveItem(at: legacy, to: current)
        AppleDouble.remove(for: legacy)
    }

    public static func read(volume root: URL) -> DeviceIdentity? {
        guard let d = try? Data(contentsOf: metaFolder(root).appendingPathComponent("device.json")) else { return nil }
        return try? JSONDecoder.glir.decode(DeviceIdentity.self, from: d)
    }

    public func write(volume root: URL) throws {
        Self.migrateLegacyFolder(volume: root)
        let meta = Self.metaFolder(root)
        try FileManager.default.createDirectory(at: meta, withIntermediateDirectories: true)
        try JSONEncoder.glir.encode(self).write(to: meta.appendingPathComponent("device.json"))
        try DeviceMarkers.ensure(volume: root)
        AppleDouble.sweep(volume: root, manifest: SyncManifest.read(volume: root))
    }
}

/// macOS stores extended attributes (e.g. com.apple.provenance, added to every file an app
/// creates) on FAT volumes as hidden "._name" AppleDouble files. Players show those as broken
/// songs, so Glir removes the ones belonging to files and folders it wrote.
public enum AppleDouble {
    public static func remove(for url: URL) {
        let ad = url.deletingLastPathComponent().appendingPathComponent("._" + url.lastPathComponent)
        try? FileManager.default.removeItem(at: ad)
    }

    /// Cleans "._" files for every Glir-owned file and each folder on the way to it.
    public static func sweep(volume root: URL, manifest: SyncManifest) {
        var rels = Set<String>([".glir", ".metadata_never_index", ".glir/.nomedia", ".glir/device.json", ".glir/manifest.json"])
        for p in manifest.tracks.values.map(\.path) + manifest.playlists {
            var parts = p.split(separator: "/").map(String.init)
            while !parts.isEmpty {
                rels.insert(parts.joined(separator: "/"))
                parts.removeLast()
            }
        }
        for r in rels { remove(for: root.appendingPathComponent(r)) }
    }
}

enum DeviceMarkers {
    /// Keeps Spotlight off the card and the player's media scanner out of `.glir`.
    static func ensure(volume root: URL) throws {
        let fm = FileManager.default
        let never = root.appendingPathComponent(".metadata_never_index")
        if !fm.fileExists(atPath: never.path) { fm.createFile(atPath: never.path, contents: Data()) }
        let meta = DeviceIdentity.metaFolder(root)
        try fm.createDirectory(at: meta, withIntermediateDirectories: true)
        let nomedia = meta.appendingPathComponent(".nomedia")
        if !fm.fileExists(atPath: nomedia.path) { fm.createFile(atPath: nomedia.path, contents: Data()) }
    }
}

public enum SyncScope: String, Codable, CaseIterable {
    case everything, selected, nothing
}

/// Per-device sync choices (stored on the Mac, keyed by device id).
public struct DeviceSettings: Codable, Equatable {
    public var autoSync = false
    public var scope: SyncScope = .everything
    public var onlyChecked = true
    public var playlistIds: Set<Int64> = []
    public var artists: Set<String> = []
    public var albums: Set<String> = []
    public var genres: Set<String> = []
    /// Songs dragged onto the device; synced regardless of scope.
    public var manualTrackIds: Set<Int64> = []
    public var lastSync: Date?
    /// Audiobooks: all, selected books, or none.
    public var audiobookScope: SyncScope = .everything
    /// Selected books (album keys: author — book).
    public var books: Set<String> = []
    /// `Audiobooks/Author/Book/` (true) or `Audiobooks/Author - Book/` (false).
    public var nestedBooks = true
    /// Podcasts: all unplayed episodes (`everything`), those of selected shows, or none (the default).
    public var podcastScope: SyncScope = .nothing
    /// Selected shows (feed URLs).
    public var podcastShows: Set<String> = []
    /// Overrides the profile's podcast folder when set.
    public var podcastFolder: String?
    /// Convert songs above this bit rate (kbps) to MP3 at this rate while syncing; nil = off (128, 192 or 256).
    public var convertKbps: Int?
    public var autofill = AutofillSettings()
    /// Import play counts from the player's scrobble log after a sync.
    public var syncPlayCountsBack = false
    /// How many scrobble-log entries were already imported.
    public var scrobbleCursor = 0
    /// The user's own name for this device's player profile (nil = the preset's name).
    public var profileName: String?
    /// Audiobooks: merge multi-file books into one chapter-marked M4A (nil = the global default).
    public var combineMultipart: Bool?
    /// Remove .DS_Store, ._* … from the managed folders on every sync (nil = the global default, on).
    public var cleanJunk: Bool?
    public init() {}

    public static let convertChoices = [128, 192, 256]

    public static func albumKey(_ t: Track) -> String { GlirCore.albumKey(t) }

    enum CodingKeys: String, CodingKey {
        case autoSync, scope, onlyChecked, playlistIds, artists, albums, genres, manualTrackIds, lastSync
        case audiobookScope, books, nestedBooks, podcastScope, podcastShows, podcastFolder
        case convertKbps, autofill, syncPlayCountsBack, scrobbleCursor, profileName, combineMultipart, cleanJunk
    }

    /// Tolerant decoding so settings saved by older versions keep working.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        autoSync = try c.decodeIfPresent(Bool.self, forKey: .autoSync) ?? false
        scope = try c.decodeIfPresent(SyncScope.self, forKey: .scope) ?? .everything
        onlyChecked = try c.decodeIfPresent(Bool.self, forKey: .onlyChecked) ?? true
        playlistIds = try c.decodeIfPresent(Set<Int64>.self, forKey: .playlistIds) ?? []
        artists = try c.decodeIfPresent(Set<String>.self, forKey: .artists) ?? []
        albums = try c.decodeIfPresent(Set<String>.self, forKey: .albums) ?? []
        genres = try c.decodeIfPresent(Set<String>.self, forKey: .genres) ?? []
        manualTrackIds = try c.decodeIfPresent(Set<Int64>.self, forKey: .manualTrackIds) ?? []
        lastSync = try c.decodeIfPresent(Date.self, forKey: .lastSync)
        audiobookScope = try c.decodeIfPresent(SyncScope.self, forKey: .audiobookScope) ?? .everything
        books = try c.decodeIfPresent(Set<String>.self, forKey: .books) ?? []
        nestedBooks = try c.decodeIfPresent(Bool.self, forKey: .nestedBooks) ?? true
        podcastScope = try c.decodeIfPresent(SyncScope.self, forKey: .podcastScope) ?? .nothing
        podcastShows = try c.decodeIfPresent(Set<String>.self, forKey: .podcastShows) ?? []
        podcastFolder = try c.decodeIfPresent(String.self, forKey: .podcastFolder)
        convertKbps = try c.decodeIfPresent(Int.self, forKey: .convertKbps)
        autofill = try c.decodeIfPresent(AutofillSettings.self, forKey: .autofill) ?? AutofillSettings()
        syncPlayCountsBack = try c.decodeIfPresent(Bool.self, forKey: .syncPlayCountsBack) ?? false
        scrobbleCursor = try c.decodeIfPresent(Int.self, forKey: .scrobbleCursor) ?? 0
        profileName = try c.decodeIfPresent(String.self, forKey: .profileName)
        combineMultipart = try c.decodeIfPresent(Bool.self, forKey: .combineMultipart)
        cleanJunk = try c.decodeIfPresent(Bool.self, forKey: .cleanJunk)
    }
}

/// What Glir has put on the device (`<volume>/.glir/manifest.json`).
/// Glir only ever modifies or deletes files listed here.
public struct SyncManifest: Codable, Equatable {
    public struct Entry: Codable, Equatable {
        public var path: String          // relative to volume root
        public var sourceSize: Int64
        public var sourceModified: Date
        public var deviceSize: Int64
        /// "mp3-128" when Glir converted the song for this device; nil for a plain copy.
        public var variant: String? = nil
        /// Put there by Autofill (can be replaced by the next fill).
        public var autofill: Bool? = nil
        /// Merged audiobooks: every library track this one file stands for (the entry is keyed by the first).
        public var members: [Int64]? = nil
    }
    public var tracks: [String: Entry] = [:]   // key = track id
    public var playlists: [String] = []        // relative paths of .m3u files Glir wrote
    /// `cover.jpg` files Glir wrote beside audiobooks (removed with the book).
    public var covers: [String]? = nil
    /// The Glir library that last synced this device.
    public var libraryId: String?
    public init() {}

    /// True when another library has put music on this device.
    public func belongsToAnotherLibrary(_ id: String) -> Bool {
        libraryId != nil && libraryId != id && !tracks.isEmpty
    }

    public var bytesOnDevice: Int64 { tracks.values.reduce(0) { $0 + $1.deviceSize } }
    public var autofilledIds: Set<Int64> { Set(tracks.filter { $0.value.autofill == true }.compactMap { Int64($0.key) }) }
    public var autofilledBytes: Int64 { tracks.values.filter { $0.autofill == true }.reduce(0) { $0 + $1.deviceSize } }

    static func url(_ root: URL) -> URL { DeviceIdentity.metaFolder(root).appendingPathComponent("manifest.json") }

    public static func read(volume root: URL) -> SyncManifest {
        guard let d = try? Data(contentsOf: url(root)),
              let m = try? JSONDecoder.glir.decode(SyncManifest.self, from: d) else { return SyncManifest() }
        return m
    }

    public func write(volume root: URL) throws {
        try FileManager.default.createDirectory(at: DeviceIdentity.metaFolder(root), withIntermediateDirectories: true)
        try JSONEncoder.glir.encode(self).write(to: Self.url(root))
    }
}

extension JSONEncoder {
    static var glir: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .millisecondsSince1970
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }
}
extension JSONDecoder {
    static var glir: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .millisecondsSince1970
        return d
    }
}

// MARK: - Planning

public struct PlaylistContent {
    public var name: String
    public var trackIds: [Int64]
    public init(name: String, trackIds: [Int64]) { self.name = name; self.trackIds = trackIds }
}

public struct SyncPlan {
    public struct Copy {
        public var track: Track; public var path: String
        /// Re-encode to MP3 at this bit rate (from the Sync Cache) instead of copying.
        public var convertKbps: Int? = nil
        /// Audiobooks: what to do (copy as .m4a, convert, merge) and the files that make up this device file.
        public var action: AudiobookAction? = nil
        public var members: [Track] = []
        public var variant: String? = nil
    }
    public struct Cover { public var folder: String; public var source: Track }
    /// Tracks in this plan that were chosen by Autofill.
    public var autofillIds: Set<Int64> = []
    public var copies: [Copy] = []
    public var deletions: [String] = []          // device-relative paths (manifest-owned only)
    public var deletedTrackKeys: [String] = []
    public var keptCount = 0
    public var desired: [Track] = []
    public var assignedPaths: [Int64: String] = [:]
    public var playlists: [PlaylistContent] = []
    public var bytesToCopy: Int64 = 0
    public var bytesToFree: Int64 = 0
    /// Songs left off because the player doesn't play their format (e.g. FLAC, AIFF).
    public var unsupported: [Track] = []
    /// Audiobooks left off because they are copy-protected (track, reason).
    public var protected: [(Track, String)] = []
    /// Paths that were taken by a file Glir didn't put there, so the new file got another name (wanted, actual).
    public var clashes: [(String, String)] = []
    public var covers: [Cover] = []
    public var audiobookOptions = AudiobookOptions()

    public var isEmpty: Bool { copies.isEmpty && deletions.isEmpty }
}

public enum Conversion {
    /// The bit rate this track would be converted to, or nil when it stays as it is.
    public static func target(_ t: Track, kbps: Int?) -> Int? {
        guard let k = kbps, !t.isSpoken, t.bitrate > k else { return nil }
        return k
    }
    public static func variant(_ t: Track, kbps: Int?) -> String? { target(t, kbps: kbps).map { "mp3-\($0)" } }
    /// Size of the converted file: the cached one if it exists, else duration × rate (CBR).
    public static func estimatedSize(_ t: Track, kbps: Int, cache: TranscodeCache?) -> Int64 {
        if let n = cache?.cachedSize(for: t, kbps: kbps) { return n }
        return Int64(t.duration * Double(kbps) * 125) + 4_000
    }
    /// What this track will occupy on the device.
    public static func deviceSize(_ t: Track, kbps: Int?, cache: TranscodeCache?) -> Int64 {
        target(t, kbps: kbps).map { estimatedSize(t, kbps: $0, cache: cache) } ?? t.fileSize
    }
}

public enum SyncPlanner {
    /// "Music/A/B/01 X 2.mp3" has the same base as "Music/A/B/01 X.mp3".
    static func sameBase(_ existing: String, _ wanted: String) -> Bool {
        let e = (existing as NSString).deletingPathExtension.lowercased()
        let w = (wanted as NSString).deletingPathExtension.lowercased()
        if e == w { return true }
        guard e.hasPrefix(w + " ") else { return false }
        return Int(e.dropFirst(w.count + 1)) != nil
    }

    /// Which library tracks belong on the device, and which playlists to write.
    public static func selection(library: [Track], playlists: [(Playlist, [Int64])],
                                 settings s: DeviceSettings, podcasts: [Int64: PodcastSyncInfo] = [:]) -> ([Track], [PlaylistContent]) {
        let music = library.filter { $0.mediaKind == MediaKind.music }
        let pool = s.onlyChecked ? music.filter(\.enabled) : music
        var chosen: [Track]
        var lists: [(Playlist, [Int64])]
        // Folders aren't written to the device as files; picking a folder picks everything inside it.
        let allLists = playlists.map(\.0)
        var wanted = s.playlistIds
        for id in s.playlistIds where allLists.first(where: { $0.id == id })?.isFolder == true {
            wanted.formUnion(PlaylistResolver.descendants(of: id, in: allLists))
        }
        switch s.scope {
        case .everything:
            chosen = pool
            lists = playlists.filter { !$0.0.isFolder }
        case .selected:
            lists = playlists.filter { !$0.0.isFolder && wanted.contains($0.0.id ?? -1) }
            let inLists = Set(lists.flatMap(\.1))
            chosen = pool.filter { t in
                inLists.contains(t.id ?? -1) || s.artists.contains(t.effectiveAlbumArtist)
                    || s.albums.contains(DeviceSettings.albumKey(t)) || (!t.genre.isEmpty && s.genres.contains(t.genre))
            }
        case .nothing:
            chosen = []
            lists = []
        }
        // audiobooks
        let books = library.filter(\.isAudiobook).filter { !s.onlyChecked || $0.enabled }
        switch s.audiobookScope {
        case .everything: chosen += books
        case .selected: chosen += books.filter { s.books.contains(albumKey($0)) }
        case .nothing: break
        }
        // podcasts: only downloaded, unplayed episodes (played ones drop off the device on the next sync)
        let unplayed = library.filter { t in t.isPodcast && t.id.flatMap { podcasts[$0] }.map { !$0.played } == true }
        switch s.podcastScope {
        case .everything: chosen += unplayed
        case .selected: chosen += unplayed.filter { podcasts[$0.id ?? -1].map { s.podcastShows.contains($0.feedURL) } == true }
        case .nothing: break
        }
        var have = Set(chosen.compactMap(\.id))
        for t in library where s.manualTrackIds.contains(t.id ?? -1) && !have.contains(t.id!) {
            if t.isPodcast, podcasts[t.id!]?.played != false { continue }   // a played (or unknown) episode isn't carried over
            chosen.append(t); have.insert(t.id!)
        }
        let contents = lists.map { p in PlaylistContent(name: p.0.name, trackIds: p.1.filter { have.contains($0) }) }
        return (chosen, contents)
    }

    public static func plan(desired: [Track], playlists: [PlaylistContent], manifest: SyncManifest,
                            profile: DeviceProfile, volume root: URL, nestedBooks: Bool = true,
                            convertKbps: Int? = nil, autofillIds: Set<Int64> = [], cache: TranscodeCache? = nil,
                            audiobooks: AudiobookOptions = AudiobookOptions(), mediaRoot: URL? = nil) -> SyncPlan {
        let fm = FileManager.default
        var plan = SyncPlan()
        plan.autofillIds = autofillIds
        plan.audiobookOptions = audiobooks
        // A format the player can't play is fine when it gets converted to MP3 anyway.
        func playable(_ t: Track) -> Bool { t.isSpoken || profile.supportsMusic(t) || Conversion.target(t, kbps: convertKbps) != nil }
        plan.unsupported = desired.filter { !playable($0) }
        var desired = desired.filter(playable)
        // Audiobooks always become M4A (AAC); protected ones never go on a device.
        let (bookUnits, protectedBooks) = AudiobookPlanner.units(for: desired.filter(\.isAudiobook), options: audiobooks, profile: profile,
                                                                 nested: nestedBooks, mediaRoot: mediaRoot)
        plan.protected = protectedBooks
        let protectedIds = Set(protectedBooks.compactMap(\.0.id))
        desired = desired.filter { !protectedIds.contains($0.id ?? -1) }
        let playable = Set(desired.compactMap(\.id))
        let playlists = playlists.map { PlaylistContent(name: $0.name, trackIds: $0.trackIds.filter { playable.contains($0) }) }
        plan.desired = desired
        plan.playlists = playlists
        let owned = Set(manifest.tracks.values.map { $0.path.lowercased() })
        var taken = Set<String>()        // lower-cased: FAT is case-insensitive
        let ordered = desired.filter { !$0.isAudiobook }.sorted { a, b in
            let k1 = [a.effectiveAlbumArtist, a.album].joined(separator: "\u{1}")
            let k2 = [b.effectiveAlbumArtist, b.album].joined(separator: "\u{1}")
            if k1 != k2 { return k1.localizedStandardCompare(k2) == .orderedAscending }
            if (a.discNumber ?? 1) != (b.discNumber ?? 1) { return (a.discNumber ?? 1) < (b.discNumber ?? 1) }
            return (a.trackNumber ?? 0) < (b.trackNumber ?? 0)
        }
        func unmanaged(_ candidate: String) -> Bool {
            !owned.contains(candidate.lowercased()) && fm.fileExists(atPath: root.appendingPathComponent(candidate).path)
        }
        func place(_ base: String) -> String {
            let path = FileNaming.unique(base) { candidate in
                // taken in this plan, or an existing file Glir didn't put there (never overwrite those)
                taken.contains(candidate.lowercased()) || unmanaged(candidate)
            }
            if path != base, unmanaged(base) { plan.clashes.append((base, path)) }
            return path
        }
        // Keep what is already correct first so its paths are reserved.
        var needsCopy: [Track] = []
        for t in ordered {
            guard let id = t.id else { continue }
            let conv = Conversion.target(t, kbps: convertKbps)
            let want = profile.devicePath(for: t, nestedBooks: nestedBooks, extensionOverride: conv == nil ? nil : "mp3")
            if let e = manifest.tracks[String(id)],
               sameBase(e.path, want),
               e.variant == Conversion.variant(t, kbps: convertKbps),
               e.sourceSize == t.fileSize,
               abs(e.sourceModified.timeIntervalSince(t.dateModified)) < 1,
               fm.fileExists(atPath: root.appendingPathComponent(e.path).path) {
                taken.insert(e.path.lowercased())
                plan.assignedPaths[id] = e.path
                plan.keptCount += 1
            } else {
                needsCopy.append(t)
            }
        }
        var unitsToCopy: [BookUnit] = []
        var unitPaths: [String] = []      // final device path of every unit (for covers)
        var unitSources: [Track] = []
        for u in bookUnits {
            guard let id = u.lead.id else { continue }
            if let e = manifest.tracks[String(id)], fm.fileExists(atPath: root.appendingPathComponent(e.path).path),
               e.variant == "adopted" || (sameBase(e.path, u.path) && e.variant == u.variant && e.sourceSize == u.sourceSize) {
                taken.insert(e.path.lowercased())
                for m in u.tracks { if let mid = m.id { plan.assignedPaths[mid] = e.path } }
                plan.keptCount += 1
                unitPaths.append(e.path); unitSources.append(u.tracks.first(where: \.hasArtwork) ?? u.lead)
            } else {
                unitsToCopy.append(u)
            }
        }
        for t in needsCopy {
            let id = t.id!
            let conv = Conversion.target(t, kbps: convertKbps)
            let base = profile.devicePath(for: t, nestedBooks: nestedBooks, extensionOverride: conv == nil ? nil : "mp3")
            let path = place(base)
            taken.insert(path.lowercased())
            plan.assignedPaths[id] = path
            plan.copies.append(.init(track: t, path: path, convertKbps: conv))
            plan.bytesToCopy += Conversion.deviceSize(t, kbps: convertKbps, cache: cache)
        }
        for u in unitsToCopy {
            let path = place(u.path)
            taken.insert(path.lowercased())
            for m in u.tracks { if let mid = m.id { plan.assignedPaths[mid] = path } }
            plan.copies.append(.init(track: u.lead, path: path, action: u.action, members: u.tracks, variant: u.variant))
            plan.bytesToCopy += u.estimatedSize
            unitPaths.append(path); unitSources.append(u.tracks.first(where: \.hasArtwork) ?? u.lead)
        }
        if audiobooks.cover {
            var seen = Set<String>()
            for (p, src) in zip(unitPaths, unitSources) where src.hasArtwork {
                let folder = (p as NSString).deletingLastPathComponent
                if seen.insert(folder.lowercased()).inserted { plan.covers.append(.init(folder: folder, source: src)) }
            }
        }
        // Manifest entries not kept as-is: the track left the device, changed, or moved.
        let copying = Set(plan.copies.compactMap(\.track.id))
        for (key, e) in manifest.tracks {
            let id = Int64(key) ?? -1
            if plan.assignedPaths[id] == e.path && !copying.contains(id) { continue }
            plan.deletedTrackKeys.append(key)
            plan.bytesToFree += e.deviceSize
            // if a new copy lands on the same path it simply overwrites; otherwise remove the file
            if !taken.contains(e.path.lowercased()) { plan.deletions.append(e.path) }
        }
        return plan
    }
}

// MARK: - Executing

public struct SyncProgress {
    public var done: Int
    public var total: Int
    public var current: String
}

public enum SyncError: Error, LocalizedError {
    case notEnoughSpace(needed: Int64, available: Int64)
    case cancelled
    public var errorDescription: String? {
        switch self {
        case .notEnoughSpace(let n, let a):
            let f = ByteCountFormatter()
            return "Not enough space on the device: this sync needs \(f.string(fromByteCount: n)) but only \(f.string(fromByteCount: a)) is free."
        case .cancelled: return "Sync was cancelled."
        }
    }
}

/// What a sync did besides copying (shown after the sync).
public struct SyncReport {
    public var junkRemoved = 0
    public var notes: [String] = []
    public var protectedFiles: [String] = []
}

public final class SyncEngine: @unchecked Sendable {
    private let lock = NSLock()
    public private(set) var report = SyncReport()
    private var _cancelled = false
    public var isCancelled: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _cancelled }
        set { lock.lock(); _cancelled = newValue; lock.unlock() }
    }

    public init() {}

    /// Applies a plan. Saves the manifest as it goes so an interrupted sync resumes cleanly.
    @discardableResult
    public func run(_ plan: SyncPlan, manifest start: SyncManifest, profile: DeviceProfile,
                    volume root: URL, mediaRoot: URL, availableBytes: Int64?, libraryID: String? = nil,
                    cache: TranscodeCache? = nil, progress: (SyncProgress) -> Void) throws -> SyncManifest {
        let fm = FileManager.default
        var manifest = start
        report = SyncReport()
        var touched = Set<URL>()      // folders to tidy up afterwards
        if let libraryID { manifest.libraryId = libraryID }
        if let avail = availableBytes {
            let needed = plan.bytesToCopy - plan.bytesToFree
            if needed > avail - 50_000_000 { throw SyncError.notEnoughSpace(needed: needed, available: avail) }
        }
        DeviceIdentity.migrateLegacyFolder(volume: root)
        try DeviceMarkers.ensure(volume: root)
        for folder in profile.managedFolders { removeStaleTempFiles(in: root.appendingPathComponent(folder)) }
        let total = plan.deletions.count + plan.copies.count + 1
        var done = 0

        // 1. deletions (only manifest-owned files)
        for key in plan.deletedTrackKeys { manifest.tracks.removeValue(forKey: key) }
        for path in plan.deletions {
            if isCancelled { try manifest.write(volume: root); throw SyncError.cancelled }
            progress(SyncProgress(done: done, total: total, current: "Removing " + (path as NSString).lastPathComponent))
            let u = root.appendingPathComponent(path)
            try? fm.removeItem(at: u)
            touched.insert(u.deletingLastPathComponent())
            done += 1
        }
        try manifest.write(volume: root)

        // 2. copies, re-tagged for the device
        for (i, c) in plan.copies.enumerated() {
            if isCancelled { try manifest.write(volume: root); throw SyncError.cancelled }
            progress(SyncProgress(done: done, total: total, current: c.track.title))
            let src = mediaRoot.appendingPathComponent(c.track.relativePath)
            let dest = root.appendingPathComponent(c.path)
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            let tmp = dest.deletingLastPathComponent().appendingPathComponent(".glir-" + UUID().uuidString + ".tmp")
            var written: Int64
            var audio = src
            if let action = c.action {
                // audiobooks: always M4A. AAC in MP4 is copied bit-for-bit, everything else is converted or merged.
                let members = c.members.isEmpty ? [c.track] : c.members
                if let why = members.compactMap({ t in DRMCheck.protection(url: mediaRoot.appendingPathComponent(t.relativePath)) }).first {
                    report.protectedFiles.append(c.track.title + " (" + why + ")")
                    done += 1
                    continue
                }
                let file: URL
                switch action {
                case .copy: file = src
                case .aac(let k):
                    progress(SyncProgress(done: done, total: total, current: "Converting " + c.track.title))
                    file = try (cache ?? TranscodeCache.default).ensureAAC(track: c.track, kbps: k, mediaRoot: mediaRoot)
                case .merge(let k):
                    progress(SyncProgress(done: done, total: total, current: "Combining " + FileNaming.bookTitle(c.track)))
                    file = try (cache ?? TranscodeCache.default).ensureMerged(tracks: members, kbps: k, mediaRoot: mediaRoot)
                }
                try fm.copyItem(at: file, to: tmp)
                written = (try? fm.attributesOfItem(atPath: tmp.path)[.size] as? NSNumber)?.int64Value ?? c.track.fileSize
                AppleDouble.remove(for: tmp)
                if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
                try fm.moveItem(at: tmp, to: dest)
                AppleDouble.remove(for: dest)
                manifest.tracks[String(c.track.id!)] = .init(path: c.path, sourceSize: members.reduce(0) { $0 + $1.fileSize },
                                                              sourceModified: members.map(\.dateModified).max() ?? c.track.dateModified,
                                                              deviceSize: written, variant: c.variant,
                                                              members: members.count > 1 ? members.compactMap(\.id) : nil)
                done += 1
                if i % 20 == 19 { try manifest.write(volume: root) }
                continue
            }
            if let k = c.convertKbps {
                progress(SyncProgress(done: done, total: total, current: "Converting " + c.track.title))
                audio = try (cache ?? TranscodeCache.default).ensure(track: c.track, kbps: k, mediaRoot: mediaRoot)
            }
            if audio.pathExtension.lowercased() == "mp3" {
                // re-tag for the device: library metadata, small baseline art, ID3v2.3
                let data = try Data(contentsOf: audio)
                let art = (ID3Reader.read(url: src)?.artwork ?? ID3Reader.read(url: audio)?.artwork).flatMap { ArtworkResizer.deviceJPEG($0, maxPixels: profile.artworkMaxPixels) }
                var out = ID3Writer.build(c.track.makeTag(artwork: art), padding: 256)
                out.append(ID3Writer.stripTags(data))
                try out.write(to: tmp)
                written = Int64(out.count)
            } else {
                try fm.copyItem(at: src, to: tmp)
                written = (try? fm.attributesOfItem(atPath: tmp.path)[.size] as? NSNumber)?.int64Value ?? c.track.fileSize
            }
            AppleDouble.remove(for: tmp)
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            try fm.moveItem(at: tmp, to: dest)
            AppleDouble.remove(for: dest)
            manifest.tracks[String(c.track.id!)] = .init(path: c.path, sourceSize: c.track.fileSize,
                                                          sourceModified: c.track.dateModified, deviceSize: written,
                                                          variant: c.convertKbps.map { "mp3-\($0)" })
            done += 1
            if i % 20 == 19 { try manifest.write(volume: root) }
        }

        // autofill flags follow the plan (a song moved into the normal selection stops being "replaceable")
        for (id, _) in plan.assignedPaths {
            guard var e = manifest.tracks[String(id)] else { continue }
            e.autofill = plan.autofillIds.contains(id) ? true : nil
            manifest.tracks[String(id)] = e
        }

        // covers: a resized cover.jpg beside each book, only ever replacing files Glir wrote itself
        var covers = Set(manifest.covers ?? [])
        var wanted = Set<String>()
        for cv in plan.covers {
            let rel = cv.folder + "/cover.jpg"
            let url = root.appendingPathComponent(rel)
            let ownedByUs = covers.contains(rel)
            if fm.fileExists(atPath: url.path) {
                let mtime = (try? fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? Date()
                if !ownedByUs { report.notes.append("Left the existing \(rel) alone."); continue }
                wanted.insert(rel)
                if cv.source.dateModified <= mtime { continue }
            }
            guard let art = ArtworkReader.artwork(mediaRoot.appendingPathComponent(cv.source.relativePath)),
                  let jpg = ArtworkResizer.deviceJPEG(art, maxPixels: 600) else { continue }
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let tmp = url.deletingLastPathComponent().appendingPathComponent(".glir-" + UUID().uuidString + ".tmp")
            try jpg.write(to: tmp)
            if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
            try fm.moveItem(at: tmp, to: url)
            AppleDouble.remove(for: url)
            covers.insert(rel); wanted.insert(rel)
        }
        for rel in covers where !wanted.contains(rel) {
            let u = root.appendingPathComponent(rel)
            try? fm.removeItem(at: u)
            touched.insert(u.deletingLastPathComponent())
            covers.remove(rel)
        }
        manifest.covers = covers.isEmpty ? nil : covers.sorted()

        // tidy up: junk files, then folders left empty
        if plan.audiobookOptions.cleanJunk {
            for folder in profile.managedFolders {
                report.junkRemoved += JunkCleaner.clean(folder: root.appendingPathComponent(folder), dirs: &touched)
            }
        }
        for d in touched {
            let top = d.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/")
                ? String(d.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1)).split(separator: "/").first.map(String.init) : nil
            guard let top, profile.managedFolders.contains(top) else { continue }
            if !plan.audiobookOptions.cleanJunk { removeAppleDoubleOnly(d) }
            JunkCleaner.pruneEmpty(from: d, stopAt: root.appendingPathComponent(top))
        }
        for c in plan.clashes { report.notes.append("\(c.0) was already on the device (not from Glir), so the new file is \(c.1).") }

        // 3. playlists
        progress(SyncProgress(done: done, total: total, current: "Writing playlists"))
        for p in manifest.playlists { try? fm.removeItem(at: root.appendingPathComponent(p)) }
        manifest.playlists = []
        var usedNames = Set<String>()
        for pl in plan.playlists where !pl.trackIds.isEmpty {
            var name = FileNaming.sanitize(pl.name, maxLength: 60)
            var n = 2
            while usedNames.contains(name.lowercased()) { name = FileNaming.sanitize(pl.name, maxLength: 56) + " \(n)"; n += 1 }
            usedNames.insert(name.lowercased())
            let rel = (profile.playlistFolder.isEmpty ? "" : profile.playlistFolder + "/") + name + "." + profile.playlistExtension
            let tracksById = Dictionary(uniqueKeysWithValues: plan.desired.compactMap { t in t.id.map { ($0, t) } })
            let body = M3U.render(entries: pl.trackIds.compactMap { id -> (Track, String)? in
                guard let t = tracksById[id], let path = manifest.tracks[String(id)]?.path else { return nil }
                return (t, M3U.relative(path, from: profile.playlistFolder))
            })
            let u = root.appendingPathComponent(rel)
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(body.utf8).write(to: u)
            AppleDouble.remove(for: u)
            manifest.playlists.append(rel)
        }
        try manifest.write(volume: root)
        AppleDouble.sweep(volume: root, manifest: manifest)
        Darwin.sync()
        progress(SyncProgress(done: total, total: total, current: "Done"))
        return manifest
    }

    /// Half-written copies left by an interrupted sync (ours only: ".glir-…tmp", or ".crate-…tmp" from before the rename).
    func removeStaleTempFiles(in folder: URL) {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: folder, includingPropertiesForKeys: nil) else { return }
        while let u = e.nextObject() as? URL {
            let n = u.lastPathComponent
            if (n.hasPrefix(".glir-") || n.hasPrefix(".crate-") || n.hasPrefix("._.glir-") || n.hasPrefix("._.crate-")) && n.hasSuffix(".tmp") {
                try? fm.removeItem(at: u)
            }
        }
    }

    /// Without junk cleanup, a folder holding only macOS "._"/.DS_Store leftovers still counts as empty (as before).
    private func removeAppleDoubleOnly(_ dir: URL) {
        let fm = FileManager.default
        var d = dir
        while let c = try? fm.contentsOfDirectory(atPath: d.path), !c.isEmpty,
              c.allSatisfy({ $0 == ".DS_Store" || $0.hasPrefix("._") }) {
            for n in c { try? fm.removeItem(at: d.appendingPathComponent(n)) }
            break
        }
    }

    private func pruneEmptyFolders(from dir: URL, stopAt: URL) {
        let fm = FileManager.default
        var d = dir.standardizedFileURL
        let stop = stopAt.standardizedFileURL.path
        while d.path.hasPrefix(stop), d.path != stop {
            let contents = (try? fm.contentsOfDirectory(atPath: d.path)) ?? ["x"]
            guard contents.allSatisfy({ $0 == ".DS_Store" || $0.hasPrefix("._") }) else { break }
            try? fm.removeItem(at: d)
            d = d.deletingLastPathComponent()
        }
    }
}

// MARK: - Helpers

public enum M3U {
    public static func render(entries: [(Track, String)]) -> String {
        var s = "#EXTM3U\n"
        for (t, path) in entries {
            let who = t.artist.isEmpty ? t.title : "\(t.artist) - \(t.title)"
            s += "#EXTINF:\(Int(t.duration.rounded())),\(who)\n\(path)\n"
        }
        return s
    }

    /// Path of `target` (relative to volume root) as seen from `folder` (also relative to root).
    public static func relative(_ target: String, from folder: String) -> String {
        let t = target.split(separator: "/").map(String.init)
        let f = folder.split(separator: "/").map(String.init)
        var i = 0
        while i < f.count, i < t.count - 1, f[i] == t[i] { i += 1 }
        return (Array(repeating: "..", count: f.count - i) + t[i...]).joined(separator: "/")
    }
}

public enum ArtworkResizer {
    /// Downscales (never upscales) to a baseline JPEG no larger than `maxPixels` on a side.
    public static func deviceJPEG(_ data: Data, maxPixels: Int) -> Data? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}
