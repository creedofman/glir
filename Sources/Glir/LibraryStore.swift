import AppKit
import GlirCore

extension Notification.Name {
    static let libraryChanged = Notification.Name("GlirLibraryChanged")
    static let playlistsChanged = Notification.Name("GlirPlaylistsChanged")
    static let importProgress = Notification.Name("GlirImportProgress")   // userInfo: index,total,name
    static let importFinished = Notification.Name("GlirImportFinished")
    static let playerStateChanged = Notification.Name("GlirPlayerStateChanged")
    static let playerTick = Notification.Name("GlirPlayerTick")
    static let chaptersChanged = Notification.Name("GlirChaptersChanged")
    static let missingChanged = Notification.Name("GlirMissingChanged")
    static let housekeepingSettingsChanged = Notification.Name("GlirHousekeepingSettingsChanged")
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
            let d = UserDefaults(suiteName: "local.user.glir.test-viewoptions")!
            d.removePersistentDomain(forName: "local.user.glir.test-viewoptions")
            return ViewOptionsStore(defaults: d)
        }
        return ViewOptionsStore()
    }()
    /// Undo/Redo for tag edits, removals and playlist changes (the Edit menu drives this).
    let undoManager: UndoManager = { let u = UndoManager(); u.levelsOfUndo = 50; u.groupsByEvent = false; return u }()
    /// Songs whose files can't be found (shown with "!" in the list).
    private(set) var missingIds: Set<Int64> = []
    private var missingBusy = false, missingDirty = false
    private(set) var isImporting = false
    /// Podcast subscriptions, refreshing and downloads.
    lazy var podcasts = PodcastManager(store: self)
    /// Libraries shared by other Macs, and the sharing server for this one.
    lazy var shared = SharedLibraries(store: self)
    lazy var sharing = SharingManager(store: self)
    /// Genius playlist, mixes and related songs.
    lazy var genius = GeniusManager(store: self)
    /// Songs of connected shared libraries (read-only, negative ids); kept apart from the database.
    private var remoteTracks: [Int64: Track] = [:]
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
        tracksById.merge(remoteTracks) { a, _ in a }
        albumRatings = (try? db.albumRatings()) ?? [:]
        resolvedCache = nil
        NotificationCenter.default.post(name: .libraryChanged, object: self)
        refreshMissing()
    }

    // MARK: Missing files

    var missingTracks: [Track] { tracks.filter { $0.id.map(missingIds.contains) ?? false } }

    /// Re-checks every file in the background; posts `.missingChanged` when the set differs.
    func refreshMissing() {
        if missingBusy { missingDirty = true; return }
        missingBusy = true
        let root = LibraryPaths.media
        let paths = tracks.compactMap { t in t.id.map { ($0, t.relativePath) } }
        Task.detached {
            var m = Set<Int64>()
            for (id, rel) in paths where !FileManager.default.fileExists(atPath: root.appendingPathComponent(rel).path) { m.insert(id) }
            await MainActor.run {
                self.missingBusy = false
                if m != self.missingIds { self.missingIds = m; NotificationCenter.default.post(name: .missingChanged, object: self) }
                if self.missingDirty { self.missingDirty = false; self.refreshMissing() }
            }
        }
    }

    /// Points tracks at their located files (after Locate… or Find Missing Files).
    @discardableResult
    func applyPathFixes(_ fixes: [MissingFiles.Fix]) -> Int {
        let before = fixes.compactMap { f in tracksById[f.trackId].map { MissingFiles.Fix(trackId: f.trackId, newRelativePath: $0.relativePath) } }
        let n = (try? db.applyPathFixes(fixes)) ?? 0
        reloadTracks()
        if n > 0 { registerUndo("Locate Files") { s in s.applyPathFixes(before) } }
        return n
    }

    // MARK: Undo

    func registerUndo(_ name: String, _ handler: @escaping @MainActor (LibraryStore) -> Void) {
        // one group per registration (each user action registers once), independent of run-loop timing
        let nested = undoManager.isUndoing || undoManager.isRedoing
        if !nested { undoManager.beginUndoGrouping() }
        undoManager.registerUndo(withTarget: self) { s in MainActor.assumeIsolated { handler(s) } }
        undoManager.setActionName(name)
        if !nested { undoManager.endUndoGrouping() }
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

    func url(for t: Track) -> URL {
        if (t.id ?? 0) < 0 { return shared.cacheURL(for: t) }   // a song of a shared library: its downloaded copy
        return LibraryPaths.media.appendingPathComponent(t.relativePath)
    }

    /// Makes a shared library's songs known to the player (replacing that library's earlier ones).
    func registerRemote(_ list: [Track], replacingPrefix index: Int) {
        let lo = -(Int64(index + 1) * SharedLibraries.idScale), hi = -(Int64(index) * SharedLibraries.idScale)
        for id in remoteTracks.keys where id > lo && id <= hi { remoteTracks[id] = nil; tracksById[id] = nil }
        for t in list { if let id = t.id { remoteTracks[id] = t; tracksById[id] = t } }
    }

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

    func update(_ t: Track, undoName: String? = nil) {
        guard (t.id ?? 0) > 0 else { return }   // shared songs are read-only
        let old = t.id.flatMap { tracksById[$0] }
        try? db.update(t)
        reloadTracks()
        if let name = undoName, let old { registerUndo(name) { s in s.update(old, undoName: name) } }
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
        if tracksById[id]?.isPodcast == true { podcasts.trackPlayed(id) }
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

    /// Removes tracks from the library; optionally moves their files to the Trash. Undoable (files come back from the Trash).
    func remove(ids ids0: [Int64], moveFilesToTrash: Bool) {
        let ids = ids0.filter { $0 > 0 }
        let removed = ids.compactMap { tracksById[$0] }
        let items = (try? db.playlistItems(forTracks: ids)) ?? []
        var trashed: [(original: URL, trash: URL)] = []
        if moveFilesToTrash {
            for t in removed {
                var res: NSURL?
                let u = url(for: t)
                if (try? FileManager.default.trashItem(at: u, resultingItemURL: &res)) != nil, let r = res as URL? { trashed.append((u, r)) }
            }
        }
        try? db.deleteTracks(ids: ids)
        reloadTracks()
        if !items.isEmpty { reloadPlaylists() }
        let name = removed.count == 1 ? "Remove Song" : "Remove Songs"
        registerUndo(name) { s in s.restoreRemoved(removed, items: items, trashed: trashed, name: name) }
    }

    private func restoreRemoved(_ tracks: [Track], items: [PlaylistItem], trashed: [(original: URL, trash: URL)], name: String) {
        let fm = FileManager.default
        for (orig, trash) in trashed {
            try? fm.createDirectory(at: orig.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.moveItem(at: trash, to: orig)
        }
        try? db.restoreTracks(tracks, items: items)
        reloadTracks()
        if !items.isEmpty { reloadPlaylists() }
        let hadTrash = !trashed.isEmpty
        registerUndo(name) { s in s.remove(ids: tracks.compactMap(\.id), moveFilesToTrash: hadTrash) }
    }

    /// Writes edits into the files (renaming them to match) and the database, in the background.
    func applyEdit(_ edit: TrackEdit, to list: [Track], actionName: String? = nil) {
        applyEdits(list.map { ($0, edit) }, actionName: actionName)
    }

    /// Per-track edits (e.g. from an online lookup).
    func applyEdits(_ pairs: [(Track, TrackEdit)], verb: String = "Updating", actionName: String? = nil, completion: (() -> Void)? = nil) {
        // use fresh copies so we never write stale data back
        let work = pairs.compactMap { p in p.0.id.flatMap { tracksById[$0] }.map { ($0, p.1) } }.filter { !$0.1.isEmpty && ($0.0.id ?? 0) > 0 }
        guard !work.isEmpty else { completion?(); return }
        // Undo: the inverse edit for each song, from its values right now (artwork from the file's current picture).
        let inverses: [(Int64, TrackEdit)] = work.compactMap { t, e in
            guard let id = t.id else { return nil }
            var inv = e.inverse(restoring: t)
            switch e.artwork {
            case .keep: break
            case .set, .remove:
                if t.fileExtension == "mp3" { inv.artwork = ID3Reader.read(url: url(for: t))?.artwork.map { .set($0) } ?? .remove }
            }
            return inv.isEmpty ? nil : (id, inv)
        }
        if !inverses.isEmpty {
            let name = actionName ?? (work.allSatisfy { !$0.1.touchesFile && $0.1.rating != nil } ? "Change Rating" : "Edit Info")
            registerUndo(name) { s in
                s.applyEdits(inverses.compactMap { id, e in s.tracksById[id].map { ($0, e) } }, actionName: name)
            }
        }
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

    /// Runs a playlist change and registers Undo/Redo for it. `existing` are playlists the change touches;
    /// `change` returns the ids of any playlists it creates.
    private func playlistChange(_ name: String, existing: [Int64], _ change: () -> [Int64]) {
        let before = (try? db.snapshotPlaylists(ids: existing)) ?? PlaylistSnapshot(playlists: [], items: [])
        let created = change()
        let after = (try? db.snapshotPlaylists(ids: existing + created)) ?? PlaylistSnapshot(playlists: [], items: [])
        let universe = Set(before.playlists.compactMap(\.id) + after.playlists.compactMap(\.id))
        registerUndo(name) { s in s.setPlaylistState(before, universe: universe, name: name) }
    }

    private func setPlaylistState(_ target: PlaylistSnapshot, universe: Set<Int64>, name: String) {
        let current = (try? db.snapshotPlaylists(ids: Array(universe))) ?? PlaylistSnapshot(playlists: [], items: [])
        let keep = Set(target.playlists.compactMap(\.id))
        for id in universe where !keep.contains(id) { try? db.deletePlaylist(id: id) }
        try? db.restore(target)
        reloadPlaylists()
        NotificationCenter.default.post(name: .playlistsChanged, object: self, userInfo: ["contents": Int64(0)])
        registerUndo(name) { s in s.setPlaylistState(current, universe: universe, name: name) }
    }

    @discardableResult
    func createPlaylist(name: String, trackIds: [Int64] = []) -> Playlist? {
        var p: Playlist?
        playlistChange("New Playlist", existing: []) {
            p = try? db.createPlaylist(name: uniquePlaylistName(name), trackIds: trackIds)
            return p?.id.map { [$0] } ?? []
        }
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
        var p: Playlist?
        playlistChange("New Folder", existing: []) {
            p = try? db.createFolder(name: uniquePlaylistName(name), parentId: parentId)
            return p?.id.map { [$0] } ?? []
        }
        reloadPlaylists()
        return p
    }

    @discardableResult
    func createSmartPlaylist(name: String, smart: SmartPlaylist, parentId: Int64? = nil) -> Playlist? {
        var p: Playlist?
        playlistChange("New Smart Playlist", existing: []) {
            p = try? db.createSmartPlaylist(name: uniquePlaylistName(name), smart: smart, parentId: parentId)
            if let id = p?.id { freezeIfNeeded(id, smart) }
            return p?.id.map { [$0] } ?? []
        }
        reloadPlaylists()
        return p
    }

    func updateSmartPlaylist(_ id: Int64, name: String, smart: SmartPlaylist) {
        playlistChange("Edit Smart Playlist", existing: [id]) {
            try? db.updateSmartPlaylist(id: id, smart: smart)
            if let p = playlist(id), p.name != name { try? db.renamePlaylist(id: id, to: name) }
            freezeIfNeeded(id, smart)
            return []
        }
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
        guard PlaylistResolver.canMove(id, toParent: parent, in: playlists) else { return false }
        playlistChange("Move Playlist", existing: [id]) { _ = try? db.movePlaylist(id: id, toParent: parent); return [] }
        reloadPlaylists()
        return true
    }

    func renamePlaylist(_ id: Int64, to name: String) {
        guard playlist(id)?.name != name else { return }
        playlistChange("Rename Playlist", existing: [id]) { try? db.renamePlaylist(id: id, to: name); return [] }
        reloadPlaylists()
    }

    func deletePlaylist(_ id: Int64) {
        playlistChange("Delete Playlist", existing: [id]) { try? db.deletePlaylist(id: id); return [] }
        viewOptions.remove(source: ViewOptionsStore.sourceKey(playlist: id))
        reloadPlaylists()
    }

    func add(_ ids0: [Int64], toPlaylist pid: Int64) {
        let ids = ids0.filter { $0 > 0 }
        guard !ids.isEmpty else { return }
        guard let p = playlist(pid), !p.isFolder, !p.isSmart else { return }
        playlistChange("Add to Playlist", existing: [pid]) { try? db.addTracks(ids, toPlaylist: pid); return [] }
        resolvedCache = nil
        NotificationCenter.default.post(name: .playlistsChanged, object: self, userInfo: ["contents": pid])
    }

    func setTracks(_ ids: [Int64], inPlaylist pid: Int64, actionName: String = "Change Playlist") {
        playlistChange(actionName, existing: [pid]) { try? db.setTracks(ids, inPlaylist: pid); return [] }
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

    /// File ▸ Convert ▸ Create <Format> Version. Runs in the background and reports through the import progress display.
    func createVersions(of list: [Track], setting: EncoderSetting, replace: Bool, completion: (() -> Void)? = nil) {
        guard !isImporting, !list.isEmpty else { NSSound.beep(); return }
        isImporting = true
        let importer = self.importer, db = self.db, media = LibraryPaths.media
        Task.detached {
            let out = await VersionCreator.createAll(list, setting: setting, importer: importer, db: db, mediaRoot: media, replace: replace) { i, n, name in
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .importProgress, object: nil,
                                                    userInfo: ["index": i, "total": n, "name": name, "verb": "Converting"])
                }
            }
            await MainActor.run {
                self.isImporting = false
                self.reloadTracks()
                if replace { self.reloadPlaylists() }
                NotificationCenter.default.post(name: .importFinished, object: nil)
                if !out.failures.isEmpty {
                    let a = NSAlert()
                    a.messageText = "\(out.failures.count) song\(out.failures.count == 1 ? "" : "s") couldn't be converted"
                    a.informativeText = out.failures.prefix(8).map { "\($0.0.title): \($0.1)" }.joined(separator: "\n")
                    a.runModal()
                }
                completion?()
            }
        }
    }

    /// Imports files from the watch folder; the files are deleted when added and moved to "Not Added" when they fail.
    func autoAdd(files: [URL], folder: URL, completion: @escaping () -> Void) {
        if isImporting { completion(); return }
        isImporting = true
        importer.encoder = Prefs.encoder
        let importer = self.importer
        Task.detached {
            let out = await AutoAddFolder.process(files, folder: folder, importer: importer) { i, n, name in
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .importProgress, object: nil, userInfo: ["index": i, "total": n, "name": name])
                }
            }
            await MainActor.run {
                self.isImporting = false
                self.reloadTracks()
                NotificationCenter.default.post(name: .importFinished, object: nil)
                log("auto-add: \(out.imported.count) added, \(out.failed.count) not added")
                if !out.failed.isEmpty {
                    let a = NSAlert()
                    a.messageText = "\(out.failed.count) file\(out.failed.count == 1 ? "" : "s") couldn't be added"
                    a.informativeText = "They were moved to the “\(AutoAddFolder.failedName)” folder inside Automatically Add to Glir.\n\n"
                        + out.failed.prefix(6).map { "\($0.0.lastPathComponent): \($0.1)" }.joined(separator: "\n")
                    // a sheet, so a background import never freezes the app behind a modal dialog
                    if let win = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) { a.beginSheetModal(for: win) { _ in } }
                    else { log("auto-add: \(a.informativeText)") }
                }
                if !self.pendingImports.isEmpty {
                    let (urls, pid, kind) = self.pendingImports.removeFirst()
                    self.importURLs(urls, addTo: pid, kind: kind)
                }
                completion()
            }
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
