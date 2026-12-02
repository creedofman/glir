import AppKit
import UniformTypeIdentifiers
import GlirCore

/// Library housekeeping commands: locating missing files, playlist/library export and import, backup and restore.
@MainActor
final class Housekeeping: NSObject {
    let store: LibraryStore
    private let window: () -> NSWindow?
    var currentSource: () -> Source = { .library }
    var onSelectPlaylist: (Int64) -> Void = { _ in }
    var xmlUpdater: LibraryXMLUpdater?

    init(store: LibraryStore, window: @escaping () -> NSWindow?) {
        self.store = store
        self.window = window
    }

    private func info(_ message: String, _ detail: String = "") {
        let a = NSAlert()
        a.messageText = message
        a.informativeText = detail
        a.runModal()
    }

    private static func audioTypes() -> [UTType] { LibraryImporter.audioExtensions.compactMap { UTType(filenameExtension: $0) } }

    // MARK: Missing files

    /// Offers to find a song's file; after one is found, other missing songs from the same old folder are fixed too.
    func locate(_ t: Track) {
        let a = NSAlert()
        a.messageText = "The song “\(t.title)” could not be found."
        a.informativeText = "The file may have been moved, renamed or deleted, or its drive may be disconnected.\n\nLast known location:\n\(store.url(for: t).path)"
        a.addButton(withTitle: "Locate…")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let p = NSOpenPanel()
        p.message = "Locate “\(t.title)”"
        p.prompt = "Locate"
        p.canChooseDirectories = false
        p.allowedContentTypes = Self.audioTypes()
        let parent = store.url(for: t).deletingLastPathComponent()
        p.directoryURL = FileManager.default.fileExists(atPath: parent.path) ? parent : LibraryPaths.media
        guard p.runModal() == .OK, let url = p.url else { return }
        let fixes = MissingFiles.fixes(locating: t, at: url, among: store.missingTracks, mediaRoot: LibraryPaths.media)
        store.applyPathFixes(fixes)
        if fixes.count > 1 {
            info("Found \(fixes.count - 1) other song\(fixes.count == 2 ? "" : "s") too",
                 "They were in the same folder as “\(t.title)” and have been reconnected.")
        }
    }

    /// File ▸ Library ▸ Find Missing Files: searches the Glir folder by name, then any folder the user picks.
    func findMissing() {
        var left = store.missingTracks
        guard !left.isEmpty else { info("No missing files", "Every song in your library has its file."); return }
        let total = left.count
        func search(in folder: URL) -> Int {
            let fixes = MissingFiles.search(missing: left, in: folder, mediaRoot: LibraryPaths.media)
            let n = store.applyPathFixes(fixes)
            let fixed = Set(fixes.map(\.trackId))
            left.removeAll { $0.id.map(fixed.contains) ?? false }
            return n
        }
        var found = search(in: LibraryPaths.media)
        while !left.isEmpty {
            let a = NSAlert()
            a.messageText = "\(left.count) of \(total) missing song\(total == 1 ? "" : "s") still can't be found"
            a.informativeText = (found > 0 ? "Reconnected \(found) from your Glir folder.\n\n" : "") + left.prefix(6).map { "• \($0.title)" }.joined(separator: "\n")
                + (left.count > 6 ? "\n…" : "") + "\n\nChoose a folder to search (for example, a drive you moved music to)."
            a.addButton(withTitle: "Search Folder…")
            a.addButton(withTitle: "Done")
            guard a.runModal() == .alertFirstButtonReturn else { return }
            let p = NSOpenPanel()
            p.canChooseDirectories = true; p.canChooseFiles = false
            p.prompt = "Search"
            p.message = "Choose a folder to search for the missing songs"
            guard p.runModal() == .OK, let url = p.url else { return }
            found += search(in: url)
        }
        info("All missing songs found", "Reconnected \(found) song\(found == 1 ? "" : "s").")
    }

    // MARK: Playlists

    private final class FormatPicker: NSObject {
        let popup = NSPopUpButton()
        weak var panel: NSSavePanel?
        override init() {
            super.init()
            popup.addItems(withTitles: PlaylistFormat.allCases.map(\.displayName))
            popup.target = self
            popup.action = #selector(changed)
        }
        var format: PlaylistFormat { PlaylistFormat.allCases[max(0, popup.indexOfSelectedItem)] }
        @objc func changed() {
            guard let p = panel else { return }
            p.nameFieldStringValue = ((p.nameFieldStringValue as NSString).deletingPathExtension as NSString).appendingPathExtension(format.fileExtension) ?? p.nameFieldStringValue
        }
    }

    /// The songs and name of the source on screen: a playlist, or the whole Music / Audiobooks library.
    func exportable() -> (name: String, tracks: [Track]) {
        switch currentSource() {
        case .playlist(let id): return (store.playlist(id)?.name ?? "Playlist", store.tracks(inPlaylist: id))
        case .audiobooks: return ("Audiobooks", store.tracks.filter(\.isAudiobook))
        default: return ("Music", store.tracks.filter { $0.mediaKind == MediaKind.music })
        }
    }

    func exportPlaylist() {
        let (name, tracks) = exportable()
        guard !tracks.isEmpty else { info("Nothing to export", "“\(name)” has no songs."); return }
        let picker = FormatPicker()
        let panel = NSSavePanel()
        picker.panel = panel
        panel.accessoryView = picker.popup
        panel.message = "Export “\(name)” as a playlist file"
        panel.nameFieldStringValue = name + "." + picker.format.fileExtension
        panel.allowsOtherFileTypes = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let data = PlaylistWriter.data(picker.format, name: name, tracks: tracks, mediaRoot: LibraryPaths.media)
        do { try data.write(to: url, options: .atomic) } catch { NSAlert(error: error).runModal() }
    }

    func importPlaylist() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = false
        p.allowedContentTypes = ["m3u", "m3u8", "pls", "txt", "xml"].compactMap { UTType(filenameExtension: $0) }
        p.message = "Choose playlist files (M3U, M3U8, PLS, text, or iTunes XML)"
        p.prompt = "Import"
        guard p.runModal() == .OK else { return }
        importPlaylists(from: p.urls)
    }

    /// Creates a playlist for each file, matching songs by file path, then by name, artist and length.
    func importPlaylists(from urls: [URL]) {
        var created: [(String, Int, Int)] = [], missed: [String] = []
        var lastId: Int64?
        for url in urls {
            guard let data = try? Data(contentsOf: url) else { continue }
            let parsed = PlaylistParser.parse(data: data, ext: url.pathExtension, name: url.deletingPathExtension().lastPathComponent,
                                              baseURL: url.deletingLastPathComponent())
            for pl in parsed where !pl.entries.isEmpty {
                let m = PlaylistMatcher.match(pl.entries, library: store.tracks, mediaRoot: LibraryPaths.media)
                if let made = store.createPlaylist(name: pl.name, trackIds: m.matched) {
                    lastId = made.id
                    created.append((made.name, m.matched.count, pl.entries.count))
                    missed += m.unmatched.map { $0.artist.isEmpty ? $0.title : "\($0.artist) – \($0.title)" }
                }
            }
        }
        if let id = lastId { onSelectPlaylist(id) }
        guard !created.isEmpty else { info("No playlists imported", "Those files didn't contain any songs."); return }
        if !missed.isEmpty {
            info("Imported \(created.count) playlist\(created.count == 1 ? "" : "s")",
                 created.map { "\($0.0): \($0.1) of \($0.2) songs found" }.joined(separator: "\n")
                    + "\n\nNot in your library:\n" + missed.prefix(8).joined(separator: "\n") + (missed.count > 8 ? "\n…" : ""))
        }
    }

    // MARK: Library XML

    func exportLibrary() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Glir Library.xml"
        panel.message = "Export the library as an iTunes Music Library XML file"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try (xmlUpdater ?? LibraryXMLUpdater(store: store)).writeNow(to: url) } catch { NSAlert(error: error).runModal() }
    }

    // MARK: Backup

    static func currentSettings() -> [String: Any] {
        var d = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "local.alex.glir") ?? [:]
        d.removeValue(forKey: LibraryPaths.customRootKey)
        return d
    }

    func backup() {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Glir Library Backup \(f.string(from: Date())).zip"
        panel.message = "Back up your library database and settings (not the music files)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        backup(to: url) { err in
            if let err { NSAlert(error: err).runModal() }
            else { self.info("Library backed up", "The backup holds your library information, playlists, ratings, settings and device settings. Your music files aren't included.") }
        }
    }

    func backup(to url: URL, completion: @escaping @MainActor (Error?) -> Void) {
        let db = store.db, settings = Self.currentSettings(), devices = LibraryPaths.devicesFolder
        Task.detached {
            let err: Error?
            do { try LibraryBackup.create(db: db, devicesFolder: devices, settings: settings, to: url); err = nil } catch { err = error }
            await MainActor.run { completion(err) }
        }
    }

    func restore() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.zip]
        panel.canChooseDirectories = false
        panel.message = "Choose a Glir library backup"
        panel.prompt = "Restore"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let a = NSAlert()
        a.messageText = "Restore your library from this backup?"
        a.informativeText = "Your current library information and playlists will be replaced. A backup of the current library is saved first in the Backups folder. Music files aren't changed."
        a.addButton(withTitle: "Restore")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        restore(from: url) { err in
            if let err { NSAlert(error: err).runModal() } else { self.info("Library restored") }
        }
    }

    func restore(from url: URL, completion: @escaping @MainActor (Error?) -> Void) {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let safety = LibraryPaths.root.appendingPathComponent("Backups/Before Restore \(f.string(from: Date())).zip")
        try? FileManager.default.createDirectory(at: safety.deletingLastPathComponent(), withIntermediateDirectories: true)
        let db = store.db, settings = Self.currentSettings(), devices = LibraryPaths.devicesFolder
        Task.detached {
            var err: Error?
            var restored: [String: Any] = [:]
            do {
                try LibraryBackup.create(db: db, devicesFolder: devices, settings: settings, to: safety)
                restored = try LibraryBackup.restore(from: url, into: db, devicesFolder: devices)
            } catch { err = error }
            await MainActor.run {
                for (k, v) in restored where k != LibraryPaths.customRootKey { UserDefaults.standard.set(v, forKey: k) }
                self.store.reloadTracks()
                self.store.reloadPlaylists()
                self.store.undoManager.removeAllActions()
                NotificationCenter.default.post(name: .housekeepingSettingsChanged, object: nil)
                completion(err)
            }
        }
    }

    // MARK: Multiple libraries

    /// Asks for a folder holding a Glir library; offers to create one if the folder has none. Nil if cancelled.
    static func pickExistingLibrary() -> URL? {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.prompt = "Choose"
        p.message = "Choose a folder that holds a Glir library"
        guard p.runModal() == .OK, let url = p.url else { return nil }
        if !LibraryPaths.isLibrary(url) {
            let b = NSAlert()
            b.messageText = "There's no Glir library in “\(url.lastPathComponent)”"
            b.informativeText = "Create a new, empty library there?"
            b.addButton(withTitle: "Create Library"); b.addButton(withTitle: "Cancel")
            guard b.runModal() == .alertFirstButtonReturn else { return nil }
        }
        return url
    }

    /// Asks for (or lets the user create) a folder for a new library. Nil if cancelled.
    static func pickNewLibraryFolder() -> URL? {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.prompt = "Create"
        p.message = "Choose or create a folder for the new library"
        guard p.runModal() == .OK, let url = p.url else { return nil }
        return url
    }

    /// Shown at launch with Option held: pick another library folder, create a new one, or return to the default.
    static func chooseLibraryAtLaunch() {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Choose a Glir library"
        a.informativeText = "Current library:\n\(LibraryPaths.root.path)"
        a.addButton(withTitle: "Choose Library…")
        a.addButton(withTitle: "Create New Library…")
        a.addButton(withTitle: LibraryPaths.customRootPath == nil ? "Cancel" : "Use Default Library")
        switch a.runModal() {
        case .alertFirstButtonReturn:
            if let url = pickExistingLibrary() { LibraryPaths.setCustomRoot(url) }
        case .alertSecondButtonReturn:
            if let url = pickNewLibraryFolder() { LibraryPaths.setCustomRoot(url) }
        default:
            if LibraryPaths.customRootPath != nil { LibraryPaths.setCustomRoot(nil) }
        }
    }

    /// At launch: if the remembered library folder is missing (e.g. an external drive that isn't connected),
    /// ask instead of silently creating an empty library there. Returns false if the user chose Quit.
    static func resolveUnavailableCustomRoot() -> Bool {
        while case .unavailable(let path, let volume) = LibraryPaths.customRootStatus() {
            NSApp.activate(ignoringOtherApps: true)
            let a = NSAlert()
            a.alertStyle = .warning
            a.messageText = "Glir can't find its library"
            a.informativeText = (volume.map { "The volume “\($0)” isn't connected.\n\n" } ?? "")
                + "Your library is set to:\n\(path)\n\nConnect the drive and quit and reopen Glir, or choose another library. Your music isn't changed either way."
            a.addButton(withTitle: "Use Default Library")
            a.addButton(withTitle: "Choose…")
            a.addButton(withTitle: "Quit")
            switch a.runModal() {
            case .alertFirstButtonReturn: LibraryPaths.setCustomRoot(nil)
            case .alertSecondButtonReturn: if let url = pickExistingLibrary() { LibraryPaths.setCustomRoot(url) }
            default: return false
            }
        }
        return true
    }
}
