import AppKit
import GlirCore

extension Notification.Name {
    static let devicesChanged = Notification.Name("GlirDevicesChanged")
    static let syncProgress = Notification.Name("GlirSyncProgress")     // userInfo: done,total,name,device
    static let syncFinished = Notification.Name("GlirSyncFinished")
}

/// A mounted removable volume, set up for Glir or not.
struct DeviceInfo {
    let volume: URL
    var volumeName: String
    var identity: DeviceIdentity?
    var settings: DeviceSettings
    var manifest: SyncManifest
    var totalBytes: Int64
    var freeBytes: Int64
    var format: String

    var isSetUp: Bool { identity != nil }
    /// Set-up devices use their Glir name; others use the mount name ("NO NAME 1"), which
    /// tells two same-named cards apart.
    var displayName: String { identity?.name ?? volume.lastPathComponent }
    /// The player's profile, with this device's own podcast-folder choice applied.
    var profile: DeviceProfile {
        var p = DeviceProfile.named(identity?.profileId ?? "")
        if let f = settings.podcastFolder, !f.trimmingCharacters(in: .whitespaces).isEmpty { p.podcastFolder = DeviceProfile.cleanFolder(f, default: p.podcastFolder) }
        if let n = settings.profileName?.trimmingCharacters(in: .whitespaces), !n.isEmpty { p.displayName = n }
        return p
    }
}

/// Watches for mounted players and runs syncs.
@MainActor
final class DeviceManager: NSObject {
    let store: LibraryStore
    private(set) var devices: [DeviceInfo] = []
    private(set) var syncingVolume: URL?
    private var engine: SyncEngine?
    /// Devices waiting to sync (one at a time), keyed by volume path.
    private(set) var queue = SyncQueue()
    private struct Queued { var automatic: Bool; var fill: AutofillMode? }
    private var queued: [String: Queued] = [:]
    private(set) var lastError: String?
    /// Things worth telling the user after a sync (renamed clashes, protected files left off, junk removed).
    private(set) var lastNotes: [String] = []
    let transcodeCache = TranscodeCache.default

    init(store: LibraryStore) {
        self.store = store
        super.init()
        let wnc = NSWorkspace.shared.notificationCenter
        wnc.addObserver(self, selector: #selector(volumesChanged(_:)), name: NSWorkspace.didMountNotification, object: nil)
        wnc.addObserver(self, selector: #selector(volumesChanged(_:)), name: NSWorkspace.didUnmountNotification, object: nil)
        wnc.addObserver(self, selector: #selector(volumesChanged(_:)), name: NSWorkspace.didRenameVolumeNotification, object: nil)
        rescan(autoSync: true)
    }

    func device(at url: URL) -> DeviceInfo? { devices.first { $0.volume == url } }

    // MARK: Discovery

    @objc private func volumesChanged(_ n: Notification) {
        let mounted = n.name == NSWorkspace.didMountNotification
        // give the volume a moment to settle before touching it
        DispatchQueue.main.asyncAfter(deadline: .now() + (mounted ? 1.0 : 0.1)) { [weak self] in
            MainActor.assumeIsolated { self?.rescan(autoSync: mounted) }
        }
    }

    func rescan(autoSync: Bool = false) {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsRemovableKey, .volumeIsEjectableKey, .volumeIsInternalKey,
                                      .volumeIsReadOnlyKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                      .volumeLocalizedFormatDescriptionKey, .volumeIsRootFileSystemKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        let before = Set(devices.filter(\.isSetUp).map(\.volume))
        var found: [DeviceInfo] = []
        // Test runs (GLIR_LIBRARY_ROOT set) see only the explicitly named test device, never real players.
        let env = ProcessInfo.processInfo.environment
        let testMode = env["GLIR_LIBRARY_ROOT"] != nil
        // GLIR_DEMO_DEVICE may name several volumes, separated by commas
        let testDevices = Set((env["GLIR_DEMO_DEVICE"] ?? "").split(separator: ",").map { URL(fileURLWithPath: String($0), isDirectory: true).standardizedFileURL.path })
        for url in urls {
            if testMode && !testDevices.contains(url.standardizedFileURL.path) { continue }
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if v.volumeIsRootFileSystem == true || v.volumeIsReadOnly == true { continue }
            let name = v.volumeName ?? url.lastPathComponent
            if name.hasPrefix("Backups of") || name.hasPrefix("com.apple") { continue }
            let identity = DeviceIdentity.read(volume: url)
            let format = v.volumeLocalizedFormatDescription ?? ""
            let removable = v.volumeIsRemovable == true || v.volumeIsEjectable == true || v.volumeIsInternal == false
            let looksLikePlayer = format.contains("MS-DOS") || format.lowercased().contains("exfat")
            guard identity != nil || (removable && looksLikePlayer) else { continue }
            found.append(DeviceInfo(
                volume: url, volumeName: name, identity: identity,
                settings: identity.map { loadSettings($0.id) } ?? DeviceSettings(),
                manifest: SyncManifest.read(volume: url),
                totalBytes: Int64(v.volumeTotalCapacity ?? 0),
                freeBytes: Int64(v.volumeAvailableCapacity ?? 0),
                format: format))
        }
        devices = found.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        for id in queue.pending where !devices.contains(where: { $0.volume.path == id }) { queue.remove(id); queued[id] = nil }
        NotificationCenter.default.post(name: .devicesChanged, object: self)
        // never auto-sync from a throwaway test library
        if autoSync && ProcessInfo.processInfo.environment["GLIR_LIBRARY_ROOT"] == nil {
            for d in devices where d.isSetUp && d.settings.autoSync && !before.contains(d.volume) {
                sync(d.volume, automatic: true)
            }
        }
    }

    // MARK: Settings

    private var settingsFolder: URL { LibraryPaths.root.appendingPathComponent("Devices", isDirectory: true) }

    private func loadSettings(_ id: String) -> DeviceSettings {
        let u = settingsFolder.appendingPathComponent(id + ".json")
        guard let d = try? Data(contentsOf: u), let s = try? JSONDecoder().decode(DeviceSettings.self, from: d) else {
            return DeviceSettings()
        }
        return s
    }

    func updateSettings(_ volume: URL, _ change: (inout DeviceSettings) -> Void) {
        guard let i = devices.firstIndex(where: { $0.volume == volume }), let id = devices[i].identity?.id else { return }
        change(&devices[i].settings)
        try? FileManager.default.createDirectory(at: settingsFolder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(devices[i].settings).write(to: settingsFolder.appendingPathComponent(id + ".json"))
        NotificationCenter.default.post(name: .devicesChanged, object: self, userInfo: ["settingsOnly": true])
    }

    /// Renames a set-up device (stored in its `.glir/device.json`, so it travels with the device).
    func rename(_ volume: URL, to name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, var identity = device(at: volume)?.identity, identity.name != clean else { return }
        identity.name = clean
        do {
            try identity.write(volume: volume)
        } catch {
            let a = NSAlert(error: error)
            a.messageText = "Couldn't rename the device"
            a.runModal()
        }
        rescan()
    }

    func setUp(_ volume: URL, name: String, profile: DeviceProfile) throws {
        let identity = DeviceIdentity(name: name, profileId: profile.id)
        try identity.write(volume: volume)
        rescan()
    }

    // MARK: Planning & syncing

    func selection(for d: DeviceInfo) -> ([Track], [PlaylistContent]) {
        let lists = store.playlists.map { p in (p, store.trackIds(inPlaylist: p.id!)) }
        return SyncPlanner.selection(library: store.tracks, playlists: lists, settings: d.settings,
                                     podcasts: (try? store.db.podcastSyncInfo()) ?? [:])
    }

    /// The sync plan, including the songs Autofill keeps (or adds, per `fill`).
    func plan(for d: DeviceInfo, fill: AutofillMode = .keep) -> SyncPlan {
        let (desired, lists) = selection(for: d)
        let kbps = d.settings.convertKbps
        func make(_ tracks: [Track], _ fillIds: Set<Int64>) -> SyncPlan {
            SyncPlanner.plan(desired: tracks, playlists: lists, manifest: d.manifest, profile: d.profile, volume: d.volume,
                             nestedBooks: d.settings.nestedBooks, convertKbps: kbps, autofillIds: fillIds, cache: transcodeCache,
                             audiobooks: AudiobookOptions.resolved(for: d.settings), mediaRoot: LibraryPaths.media)
        }
        let existing = d.manifest.autofilledIds
        if fill == .keep && existing.isEmpty { return make(desired, []) }
        let base = make(desired, [])
        let reserve = max(d.settings.autofill.reserveBytes, 80_000_000)   // never below the sync engine's own headroom
        let budget = Autofiller.budget(freeBytes: d.freeBytes, bytesFreedByPlan: base.bytesToFree,
                                       bytesNeededByPlan: base.bytesToCopy, reserveBytes: reserve)
        let profile = d.profile
        let chosen = Autofiller.choose(library: store.tracks, base: base.desired, existing: existing, mode: fill,
                                       source: d.settings.autofill.source, budget: budget,
                                       sizeOf: { Conversion.deviceSize($0, kbps: kbps, cache: self.transcodeCache) },
                                       playable: { profile.supportsMusic($0) || Conversion.target($0, kbps: kbps) != nil },
                                       seed: UInt64.random(in: 1...UInt64.max))
        return make(desired + chosen, Set(chosen.compactMap(\.id)))
    }

    /// Replaces the autofilled songs with a fresh selection and syncs.
    func autofill(_ volume: URL) { sync(volume, fill: .replace) }

    /// Adds dragged songs to the device's manual list and syncs.
    func addManually(_ ids: [Int64], to volume: URL) {
        updateSettings(volume) { $0.manualTrackIds.formUnion(ids) }
        sync(volume)   // (asks first if another library owns the device)
    }

    func removeManually(_ ids: [Int64], from volume: URL) {
        updateSettings(volume) { $0.manualTrackIds.subtract(ids) }
    }

    var isSyncing: Bool { syncingVolume != nil }

    /// Queues every set-up device (one syncs at a time). Devices owned by another library are skipped, not asked about.
    func syncAll() {
        for d in devices where d.isSetUp { sync(d.volume, automatic: true) }
    }

    var setUpDeviceCount: Int { devices.filter(\.isSetUp).count }

    func sync(_ volume: URL, automatic: Bool = false, fill: AutofillMode? = nil) {
        guard let d = device(at: volume), d.isSetUp else { return }
        if queue.isQueued(volume.path) { return }
        if d.manifest.belongsToAnotherLibrary(LibraryPaths.libraryID) {
            if automatic { return }   // never replace another library's music without asking
            let a = NSAlert()
            a.messageText = "“\(d.displayName)” is synced with another Glir library"
            a.informativeText = "It was last synced from a different Glir library (on this Mac or another one). Syncing with this library will remove the \(d.manifest.tracks.count) songs that library put on it and replace them with music from this one. Files Glir didn't put there are never touched."
            a.addButton(withTitle: "Replace and Sync")
            a.addButton(withTitle: "Cancel")
            a.alertStyle = .warning
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        queued[volume.path] = Queued(automatic: automatic, fill: fill)
        queue.enqueue([volume.path])
        NotificationCenter.default.post(name: .devicesChanged, object: self)
        startNextIfIdle()
    }

    private func startNextIfIdle() {
        guard syncingVolume == nil, !queue.pending.isEmpty else { return }
        if store.isImporting { retryLater(); return }
        guard let key = queue.startNext() else { return }
        let q = queued.removeValue(forKey: key) ?? Queued(automatic: false, fill: nil)
        guard let d = devices.first(where: { $0.volume.path == key }) else {
            queue.finishCurrent(error: "The device was disconnected.")
            startNextIfIdle()
            return
        }
        let volume = d.volume
        var mode = q.fill ?? .keep
        if q.fill == nil, q.automatic, d.settings.autofill.onAutoSync { mode = .topUp }
        let plan = plan(for: d, fill: mode)
        let engine = SyncEngine()
        self.engine = engine
        syncingVolume = volume
        lastError = nil
        NotificationCenter.default.post(name: .devicesChanged, object: self)
        let manifest = d.manifest, profile = d.profile, free = d.freeBytes, name = d.displayName
        let libraryID = LibraryPaths.libraryID
        let cache = transcodeCache
        let planProtected = plan.protected.map { $0.0.title + " (" + $0.1 + ")" }
        postProgress(done: 0, total: 1, name: "Preparing", device: name)
        Task.detached {
            var errorText: String?
            do {
                try engine.run(plan, manifest: manifest, profile: profile, volume: volume,
                               mediaRoot: LibraryPaths.media, availableBytes: free, libraryID: libraryID, cache: cache) { p in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { self.postProgress(done: p.done, total: p.total, name: p.current, device: name) }
                    }
                }
            } catch {
                errorText = error.localizedDescription
            }
            let report = engine.report
            await MainActor.run { self.finishSync(volume, error: errorText, protected: planProtected + report.protectedFiles, notes: report.notes, junk: report.junkRemoved) }
        }
    }

    private func postProgress(done: Int, total: Int, name: String, device: String) {
        var info: [String: Any] = ["done": done, "total": total, "name": name, "device": device]
        if let pos = queue.position, pos.of > 1 {
            info["queueIndex"] = pos.index; info["queueTotal"] = pos.of
            info["queueFraction"] = queue.fraction(currentFraction: Double(done) / Double(max(total, 1)))
        }
        NotificationCenter.default.post(name: .syncProgress, object: nil, userInfo: info)
    }

    private func retryLater() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            MainActor.assumeIsolated { self?.startNextIfIdle() }
        }
    }

    /// Adds plays the player logged (Rockbox `.scrobbler.log`) to the library.
    private func importPlayCounts(_ volume: URL) {
        guard let d = device(at: volume), d.settings.syncPlayCountsBack,
              let entries = ScrobbleLog.read(volume: volume) else { return }
        let r = ScrobbleLog.updates(entries: entries, cursor: d.settings.scrobbleCursor, library: store.tracks)
        for u in r.updates { try? store.db.addPlays(id: u.trackId, count: u.plays, lastPlayed: u.lastPlayed) }
        updateSettings(volume) { $0.scrobbleCursor = r.cursor }
        if !r.updates.isEmpty { store.reloadTracks() }
    }

    private func finishSync(_ volume: URL, error: String?, protected: [String] = [], notes: [String] = [], junk: Int = 0) {
        syncingVolume = nil
        engine = nil
        lastError = error
        lastNotes = notes + (junk > 0 ? ["Removed \(junk) junk file\(junk == 1 ? "" : "s") (.DS_Store and the like)."] : [])
        if !protected.isEmpty {
            let a = NSAlert()
            a.messageText = "\(protected.count) protected audiobook\(protected.count == 1 ? " wasn't" : "s weren't") copied"
            a.informativeText = "These files are copy-protected (DRM) and the player can't read them, so Glir left them off the device:\n\n" + protected.prefix(12).joined(separator: "\n") + (protected.count > 12 ? "\n…and \(protected.count - 12) more" : "")
            a.runModal()
        }
        queue.finishCurrent(error: error)
        if error == nil {
            updateSettings(volume) { $0.lastSync = Date() }
            importPlayCounts(volume)
        }
        rescan()
        NotificationCenter.default.post(name: .syncFinished, object: self, userInfo: error.map { ["error": $0] } ?? [:])
        if let error, !error.contains("cancelled") {
            let a = NSAlert()
            a.messageText = "Sync didn't finish"
            a.informativeText = error
            a.runModal()
        }
        startNextIfIdle()
    }

    // MARK: Adopt existing audiobooks

    /// Scans the device's audiobook folder (read-only) and matches what is there to library books.
    func scanForAdoption(_ volume: URL) async -> AdoptResult? {
        guard let d = device(at: volume), d.isSetUp else { return nil }
        let library = store.tracks, profile = d.profile, manifest = d.manifest
        return await Task.detached {
            let files = AdoptScanner.scan(volume: volume, profile: profile, manifest: manifest, duration: AdoptScanner.probeDuration)
            return AdoptScanner.match(files: files, library: library, claimed: Set(manifest.tracks.keys.compactMap { Int64($0) }))
        }.value
    }

    /// Records the matches in the device manifest as Glir's own; nothing on the device itself is changed.
    func adopt(_ result: AdoptResult, on volume: URL) {
        var m = SyncManifest.read(volume: volume)
        if m.libraryId == nil { m.libraryId = LibraryPaths.libraryID }
        AdoptScanner.commit(result, into: &m)
        do { try m.write(volume: volume) } catch {
            let a = NSAlert(error: error); a.messageText = "Couldn't record the adopted audiobooks"; a.runModal()
        }
        rescan()
    }

    /// Cancels the running sync and drops anything still waiting.
    func cancelSync() {
        for id in queue.pending { queue.remove(id) }
        queued.removeAll()
        engine?.isCancelled = true
    }

    func eject(_ volume: URL) {
        guard syncingVolume != volume else { NSSound.beep(); return }
        do {
            try NSWorkspace.shared.unmountAndEjectDevice(at: volume)
        } catch {
            let a = NSAlert(error: error)
            a.messageText = "Couldn't eject “\(device(at: volume)?.displayName ?? volume.lastPathComponent)”"
            a.runModal()
        }
    }
}
