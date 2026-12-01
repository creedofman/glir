import AppKit
import GlirCore

extension Notification.Name {
    static let libraryChanged = Notification.Name("GlirLibraryChanged")
    static let playlistsChanged = Notification.Name("GlirPlaylistsChanged")
    static let importProgress = Notification.Name("GlirImportProgress")   // userInfo: index,total,name
    static let importFinished = Notification.Name("GlirImportFinished")
    static let playerStateChanged = Notification.Name("GlirPlayerStateChanged")
    static let playerTick = Notification.Name("GlirPlayerTick")
}

/// App-wide library state, used from the main thread.
@MainActor
final class LibraryStore {
    let db: LibraryDatabase
    let importer: LibraryImporter
    let editor: LibraryEditor
    private(set) var tracks: [Track] = []
    private(set) var tracksById: [Int64: Track] = [:]
    /// Ratings set on whole albums, by `albumKey`.
    private(set) var albumRatings: [String: Int] = [:]
    private(set) var playlists: [Playlist] = []
    /// Track ids of every playlist (smart lists evaluated, folders combined); rebuilt lazily after any change.
    private var resolvedCache: [Int64: [Int64]]?
    let viewOptions: ViewOptionsStore = {
        if LibraryPaths.isTestMode {
            let d = UserDefaults(suiteName: "local.alex.glir.test-viewoptions")!
            d.removePersistentDomain(forName: "local.alex.glir.test-viewoptions")
            return ViewOptionsStore(defaults: d)
        }
        return ViewOptionsStore()
    }()
    private(set) var isImporting = false
    private var pendingImports: [([URL], Int64?, ImportKind)] = []

    init() throws {
        try LibraryPaths.ensureExists()
        db = try LibraryDatabase(url: LibraryPaths.database)
        importer = LibraryImporter(db: db, mediaRoot: LibraryPaths.media)
        editor = LibraryEditor(db: db, mediaRoot: LibraryPaths.media)
        reloadTracks()
        reloadPlaylists()
    }

    func reloadTracks() {
        tracks = (try? db.allTracks()) ?? []
        tracksById = Dictionary(uniqueKeysWithValues: tracks.compactMap { t in t.id.map { ($0, t) } })
        albumRatings = (try? db.albumRatings()) ?? [:]
        resolvedCache = nil
        NotificationCenter.default.post(name: .libraryChanged, object: self)
    }

    /// Rating shown for an album: its own, else the average of its songs' ratings.
    func albumRating(key: String, tracks: [Track]) -> AlbumRating.Value {
        AlbumRating.effective(stored: albumRatings[key], tracks: tracks)
    }

    func setAlbumRating(_ rating: Int, key: String) {
        try? db.setAlbumRating(key, rating)
        albumRatings[key] = rating > 0 ? rating : nil
        NotificationCenter.default.post(name: .libraryChanged, object: self)
    }

    func reloadPlaylists() {
        playlists = (try? db.allPlaylists()) ?? []
        resolvedCache = nil
        NotificationCenter.default.post(name: .playlistsChanged, object: self)
    }

    func url(for t: Track) -> URL { LibraryPaths.media.appendingPathComponent(t.relativePath) }

    /// Contents of a playlist of any kind: stored order, smart-rule matches, or a folder's combined children.
    func trackIds(inPlaylist id: Int64) -> [Int64] {
        if resolvedCache == nil {
            let manual = (try? db.allPlaylistContents()) ?? [:]
            resolvedCache = PlaylistResolver.resolve(playlists: playlists, manual: manual, tracks: tracks)
        }
        return resolvedCache?[id] ?? []
    }

    func tracks(inPlaylist id: Int64) -> [Track] {
        trackIds(inPlaylist: id).compactMap { tracksById[$0] }
    }

    /// Playlists songs can be added to by hand.
    var manualPlaylists: [Playlist] { playlists.filter { !$0.isFolder && !$0.isSmart } }
    func playlist(_ id: Int64) -> Playlist? { playlists.first { $0.id == id } }

    // MARK: Editing

    func update(_ t: Track) {
        try? db.update(t)
        reloadTracks()
    }

    /// Saves an audiobook resume position quietly (no reload, no re-sync).
    func setBookmark(_ id: Int64, _ seconds: Double) {
        try? db.setBookmark(id: id, seconds: seconds)
        if var t = tracksById[id] {
            t.bookmark = seconds
            tracksById[id] = t
            if let i = tracks.firstIndex(where: { $0.id == id }) { tracks[i] = t }
        }
    }

    /// Stores a Sound Check measurement quietly (no reload, no re-sync).
    func setLoudness(_ id: Int64, _ l: Loudness) {
        try? db.setLoudness(id: id, lufs: l.lufs, peak: l.peakDB)
        if var t = tracksById[id] {
            t.loudness = l.lufs; t.peak = l.peakDB
            tracksById[id] = t
            if let i = tracks.firstIndex(where: { $0.id == id }) { tracks[i] = t }
        }
    }

    func markPlayed(_ id: Int64) {
        try? db.markPlayed(id: id)
        if var t = tracksById[id] {
            t.playCount += 1; t.lastPlayed = Date()
            tracksById[id] = t
            resolvedCache = nil
            if let i = tracks.firstIndex(where: { $0.id == id }) { tracks[i] = t }
            NotificationCenter.default.post(name: .libraryChanged, object: self)
        }
    }

    func markSkipped(_ id: Int64) {
        try? db.markSkipped(id: id)
        if var t = tracksById[id] {
            t.skipCount += 1; t.lastSkipped = Date()
            tracksById[id] = t
            resolvedCache = nil
            if let i = tracks.firstIndex(where: { $0.id == id }) { tracks[i] = t }
            NotificationCenter.default.post(name: .libraryChanged, object: self)
        }
    }

    /// Removes tracks from the library; optionally moves their files to the Trash.
    func remove(ids: [Int64], moveFilesToTrash: Bool) {
        if moveFilesToTrash {
            for id in ids { if let t = tracksById[id] { try? FileManager.default.trashItem(at: url(for: t), resultingItemURL: nil) } }
        }
        try? db.deleteTracks(ids: ids)
        reloadTracks()
    }

    /// Writes edits into the files (renaming them to match) and the database, in the background.
    func applyEdit(_ edit: TrackEdit, to list: [Track]) {
        applyEdits(list.map { ($0, edit) })
    }

    /// Per-track edits (e.g. from an online lookup).
    func applyEdits(_ pairs: [(Track, TrackEdit)], verb: String = "Updating", completion: (() -> Void)? = nil) {
        // use fresh copies so we never write stale data back
        let work = pairs.compactMap { p in p.0.id.flatMap { tracksById[$0] }.map { ($0, p.1) } }.filter { !$0.1.isEmpty }
        guard !work.isEmpty else { completion?(); return }
        if work.allSatisfy({ !$0.1.touchesFile }) {   // rating / checkbox only: instant
            for (t, e) in work { _ = try? editor.apply(e, to: [t]) }
            reloadTracks()
            completion?()
            return
        }
        let editor = self.editor
        Task.detached {
            var failures: [String] = []
            for (i, (t, e)) in work.enumerated() {
                if work.count > 3 {
                    DispatchQueue.main.async {
                        NotificationCenter.default.post(name: .importProgress, object: nil, userInfo:
                            ["index": i + 1, "total": work.count, "name": t.title, "verb": verb])
                    }
                }
                do { _ = try editor.apply(e, to: [t]) } catch { failures.append("\(t.title): \(error.localizedDescription)") }
            }
            await MainActor.run {
                self.reloadTracks()
                if work.count > 3 { NotificationCenter.default.post(name: .importFinished, object: nil) }
                if !failures.isEmpty {
                    let a = NSAlert()
                    a.messageText = "Some songs couldn't be updated"
                    a.informativeText = failures.prefix(8).joined(separator: "\n")
                    a.runModal()
                }
                completion?()
            }
        }
    }

    /// iTunes' "Get Album Artwork": finds each selected album on MusicBrainz and embeds its front cover.
    /// Only confident matches are used; albums are skipped rather than guessed.
    func fetchArtwork(for list: [Track], onlyMissing: Bool) {
        let groups = LookupMatcher.albumGroups(list).filter { g in
            !g[0].album.isEmpty && (!onlyMissing || g.contains { !$0.hasArtwork })
        }
        guard !groups.isEmpty else {
            let a = NSAlert()
            a.messageText = onlyMissing ? "All selected albums already have artwork." : "Select songs that have an album name."
            a.runModal()
            return
        }
        Task {
            var found = 0
            var missed: [String] = []
            for (i, g) in groups.enumerated() {
                let t = g[0]
                NotificationCenter.default.post(name: .importProgress, object: nil, userInfo:
                    ["index": i + 1, "total": groups.count, "name": t.album, "verb": "Getting artwork for"])
                let artist = t.albumArtist.isEmpty ? t.artist : t.albumArtist
                guard let releases = try? await MusicBrainzClient.shared.searchReleases(artist: artist, album: t.album, limit: 8),
                      let best = releases.map({ ($0, LookupMatcher.roughScore($0, local: g)) }).max(by: { $0.1 < $1.1 }),
                      (best.0.score ?? 0) >= 90,
                      LookupMatcher.similarity(best.0.title, t.album) >= 0.8,
                      let art = await MusicBrainzClient.shared.coverArt(releaseId: best.0.id, releaseGroupId: best.0.releaseGroup?.id)
                else { missed.append("\(artist) — \(t.album)"); continue }
                var e = TrackEdit()
                e.artwork = .set(ArtworkResizer.deviceJPEG(art, maxPixels: 1200) ?? art)
                for track in g { _ = try? self.editor.apply(e, to: [track]) }
                found += 1
            }
            self.reloadTracks()
            NotificationCenter.default.post(name: .importFinished, object: nil)
            let a = NSAlert()
            a.messageText = "Found artwork for \(found) of \(groups.count) album\(groups.count == 1 ? "" : "s")"
            if !missed.isEmpty {
                a.informativeText = "No confident match for:\n" + missed.prefix(10).joined(separator: "\n")
                    + (missed.count > 10 ? "\n…" : "") + "\n\nTry Look Up Online for these, or add art in Get Info."
            }
            a.runModal()
        }
    }

    // MARK: Playlists

    @discardableResult
    func createPlaylist(name: String, trackIds: [Int64] = []) -> Playlist? {
        let p = try? db.createPlaylist(name: uniquePlaylistName(name), trackIds: trackIds)
        reloadPlaylists()
        return p
    }

    func uniquePlaylistName(_ base: String) -> String {
        let names = Set(playlists.map(\.name))
        if !names.contains(base) { return base }
        var n = 2
        while names.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    @discardableResult
    func createFolder(name: String = "untitled folder", parentId: Int64? = nil) -> Playlist? {
        let p = try? db.createFolder(name: uniquePlaylistName(name), parentId: parentId)
        reloadPlaylists()
        return p
    }

    @discardableResult
    func createSmartPlaylist(name: String, smart: SmartPlaylist, parentId: Int64? = nil) -> Playlist? {
        guard let p = try? db.createSmartPlaylist(name: uniquePlaylistName(name), smart: smart, parentId: parentId) else { return nil }
        freezeIfNeeded(p.id!, smart)
        reloadPlaylists()
        return p
    }

    func updateSmartPlaylist(_ id: Int64, name: String, smart: SmartPlaylist) {
        try? db.updateSmartPlaylist(id: id, smart: smart)
        if let p = playlist(id), p.name != name { try? db.renamePlaylist(id: id, to: name) }
        freezeIfNeeded(id, smart)
        reloadPlaylists()
    }

    /// A smart playlist that isn't "live updating" keeps the songs it matched when it was saved.
    private func freezeIfNeeded(_ id: Int64, _ smart: SmartPlaylist) {
        guard !smart.liveUpdating else { return }
        var rng = SystemRandomNumberGenerator()
        let manual = (try? db.allPlaylistContents()) ?? [:]
        let all = (try? db.allPlaylists()) ?? []
        let ctx = SmartContext { pid in Set(PlaylistResolver.resolve(playlists: all, manual: manual, tracks: self.tracks)[pid] ?? []) }
        let ids = SmartEvaluator.evaluate(smart, tracks: tracks, context: ctx, using: &rng).compactMap(\.id)
        try? db.setTracks(ids, inPlaylist: id)
    }

    @discardableResult
    func movePlaylist(_ id: Int64, toParent parent: Int64?) -> Bool {
        let ok = (try? db.movePlaylist(id: id, toParent: parent)) ?? false
        if ok { reloadPlaylists() }
        return ok
    }

    func renamePlaylist(_ id: Int64, to name: String) {
        try? db.renamePlaylist(id: id, to: name)
        reloadPlaylists()
    }

    func deletePlaylist(_ id: Int64) {
        try? db.deletePlaylist(id: id)
        viewOptions.remove(source: ViewOptionsStore.sourceKey(playlist: id))
        reloadPlaylists()
    }

    func add(_ ids: [Int64], toPlaylist pid: Int64) {
        guard let p = playlist(pid), !p.isFolder, !p.isSmart else { return }
        try? db.addTracks(ids, toPlaylist: pid)
        resolvedCache = nil
        NotificationCenter.default.post(name: .playlistsChanged, object: self, userInfo: ["contents": pid])
    }

    func setTracks(_ ids: [Int64], inPlaylist pid: Int64) {
        try? db.setTracks(ids, inPlaylist: pid)
        resolvedCache = nil
        NotificationCenter.default.post(name: .playlistsChanged, object: self, userInfo: ["contents": pid])
    }

    // MARK: Import

    /// Imports files/folders; if `playlist` is set, imported tracks are also added to it.
    func importURLs(_ urls: [URL], addTo playlist: Int64? = nil, kind: ImportKind = .auto) {
        if isImporting { pendingImports.append((urls, playlist, kind)); return }
        let files = LibraryImporter.collectFiles(urls)
        guard !files.isEmpty else { return }
        isImporting = true
        let importer = self.importer
        Task.detached {
            let result = await importer.importFiles(files, kind: kind) { p in
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .importProgress, object: nil,
                                                    userInfo: ["index": p.index, "total": p.total, "name": p.name])
                }
            }
            await MainActor.run { self.finishImport(result, playlist: playlist) }
        }
    }

    private func finishImport(_ result: ImportResult, playlist: Int64?) {
        isImporting = false
        reloadTracks()
        if let pid = playlist {
            add(result.imported.compactMap(\.id), toPlaylist: pid)
        }
        NotificationCenter.default.post(name: .importFinished, object: nil)
        if !result.failures.isEmpty {
            let alert = NSAlert()
            alert.messageText = "\(result.failures.count) file(s) could not be imported"
            alert.informativeText = result.failures.prefix(8)
                .map { "\($0.0.lastPathComponent): \($0.1)" }.joined(separator: "\n")
            alert.runModal()
        }
        if !pendingImports.isEmpty {
            let (urls, pid, kind) = pendingImports.removeFirst()
            importURLs(urls, addTo: pid, kind: kind)
        }
    }
}
