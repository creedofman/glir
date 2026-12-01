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
    private var pendingSync: Set<URL> = []
    private(set) var lastError: String?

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
        let testDevice = env["GLIR_DEMO_DEVICE"].map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL.path }
        for url in urls {
            if testMode && url.standardizedFileURL.path != testDevice { continue }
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

    func plan(for d: DeviceInfo) -> SyncPlan {
        let (desired, lists) = selection(for: d)
        return SyncPlanner.plan(desired: desired, playlists: lists, manifest: d.manifest, profile: d.profile,
                                volume: d.volume, nestedBooks: d.settings.nestedBooks)
    }

    /// Adds dragged songs to the device's manual list and syncs.
    func addManually(_ ids: [Int64], to volume: URL) {
        updateSettings(volume) { $0.manualTrackIds.formUnion(ids) }
        sync(volume)   // (asks first if another library owns the device)
    }

    func removeManually(_ ids: [Int64], from volume: URL) {
        updateSettings(volume) { $0.manualTrackIds.subtract(ids) }
    }

    var isSyncing: Bool { syncingVolume != nil }

    func sync(_ volume: URL, automatic: Bool = false) {
        guard let d = device(at: volume), d.isSetUp else { return }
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
        if syncingVolume != nil { pendingSync.insert(volume); return }
        if store.isImporting { pendingSync.insert(volume); retryLater(); return }
        let plan = plan(for: d)
        let engine = SyncEngine()
        self.engine = engine
        syncingVolume = volume
        lastError = nil
        NotificationCenter.default.post(name: .devicesChanged, object: self)
        let manifest = d.manifest, profile = d.profile, free = d.freeBytes, name = d.displayName
        let libraryID = LibraryPaths.libraryID
        NotificationCenter.default.post(name: .syncProgress, object: self,
                                        userInfo: ["done": 0, "total": 1, "name": "Preparing", "device": name])
        Task.detached {
            var errorText: String?
            do {
                try engine.run(plan, manifest: manifest, profile: profile, volume: volume,
                               mediaRoot: LibraryPaths.media, availableBytes: free, libraryID: libraryID) { p in
                    DispatchQueue.main.async {
                        NotificationCenter.default.post(name: .syncProgress, object: nil, userInfo:
                            ["done": p.done, "total": p.total, "name": p.current, "device": name])
                    }
                }
            } catch {
                errorText = error.localizedDescription
            }
            await MainActor.run { self.finishSync(volume, error: errorText) }
        }
    }

    private func retryLater() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            MainActor.assumeIsolated { self?.drainPending() }
        }
    }

    private func drainPending() {
        guard let next = pendingSync.first else { return }
        pendingSync.remove(next)
        sync(next)
    }

    private func finishSync(_ volume: URL, error: String?) {
        syncingVolume = nil
        engine = nil
        lastError = error
        if error == nil { updateSettings(volume) { $0.lastSync = Date() } }
        rescan()
        NotificationCenter.default.post(name: .syncFinished, object: self, userInfo: error.map { ["error": $0] } ?? [:])
        if let error, !error.contains("cancelled") {
            let a = NSAlert()
            a.messageText = "Sync didn't finish"
            a.informativeText = error
            a.runModal()
        }
        drainPending()
    }

    func cancelSync() { engine?.isCancelled = true }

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
