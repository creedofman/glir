import AppKit
import GlirCore
import Darwin

extension Notification.Name {
    static let sharingChanged = Notification.Name("GlirSharingChanged")   // server started/stopped, address changed
}

/// Sharing settings. Throwaway (GLIR_LIBRARY_ROOT) instances use a private defaults domain and
/// environment overrides, so tests never touch the real app's preferences.
enum SharePrefs {
    private static let defaults: UserDefaults = {
        if LibraryPaths.isTestMode {
            let d = UserDefaults(suiteName: "local.alex.glir.test-sharing")!
            d.removePersistentDomain(forName: "local.alex.glir.test-sharing")
            return d
        }
        return .standard
    }()
    private static var env: [String: String] { ProcessInfo.processInfo.environment }

    /// Off by default; never on without an explicit opt-in.
    static var enabled: Bool {
        get { LibraryPaths.isTestMode ? env["GLIR_SHARE"] == "1" || defaults.bool(forKey: "shareEnabled") : defaults.bool(forKey: "shareEnabled") }
        set { defaults.set(newValue, forKey: "shareEnabled") }
    }
    static var name: String {
        get { env["GLIR_SHARE_NAME"] ?? (defaults.string(forKey: "shareName").flatMap { $0.isEmpty ? nil : $0 } ?? (Host.current().localizedName ?? "Glir") + " Library") }
        set { defaults.set(newValue, forKey: "shareName") }
    }
    static var password: String {
        get { env["GLIR_SHARE_PASSWORD"] ?? Secrets.store.get(SecretKeys.sharePassword) ?? "" }
        set { Secrets.store.set(newValue, for: SecretKeys.sharePassword) }
    }
    static var wholeLibrary: Bool {
        get { defaults.object(forKey: "shareWhole") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "shareWhole") }
    }
    static var playlistIDs: Set<Int64> {
        get { Set((defaults.array(forKey: "sharePlaylists") as? [Int]  ?? []).map(Int64.init)) }
        set { defaults.set(newValue.map { Int($0) }, forKey: "sharePlaylists") }
    }
    /// Off by default.
    static var remoteEnabled: Bool {
        get { LibraryPaths.isTestMode ? env["GLIR_SHARE_REMOTE"] == "1" || defaults.bool(forKey: "shareRemote") : defaults.bool(forKey: "shareRemote") }
        set { defaults.set(newValue, forKey: "shareRemote") }
    }
    static var port: UInt16 {
        if let p = env["GLIR_SHARE_PORT"].flatMap({ UInt16($0) }) { return p }
        if LibraryPaths.isTestMode { return 0 }
        let p = defaults.integer(forKey: "sharePort")
        return p > 0 ? UInt16(p) : 52480
    }
    static var serverID: String {
        if LibraryPaths.isTestMode { return LibraryPaths.libraryID }
        return LibraryPaths.libraryID
    }
}

/// Everything the network threads may touch: a lock-protected snapshot plus bridges to the main thread.
final class ShareBackend: ShareLibrarySource, RemoteControlBridge, @unchecked Sendable {
    private let lock = NSLock()
    private var snap = ShareSnapshot.empty
    private let artCache = NSCache<NSString, NSData>()
    /// Runs on the main actor (synchronously from the network queue).
    var main: (@MainActor () -> MainSide)!

    @MainActor struct MainSide {
        var state: () -> [String: Any]
        var command: (String, [String: String]) -> Bool
        var search: (String) -> [[String: Any]]
        var url: (Int64) -> URL?
    }

    func setSnapshot(_ s: ShareSnapshot) { lock.lock(); snap = s; lock.unlock() }
    func snapshot() -> ShareSnapshot { lock.lock(); defer { lock.unlock() }; return snap }

    private func onMain<T>(_ body: @escaping @MainActor (MainSide) -> T) -> T {
        let run: () -> T = { MainActor.assumeIsolated { body(self.main()) } }
        return Thread.isMainThread ? run() : DispatchQueue.main.sync(execute: run)
    }

    private func art(_ url: URL, key: String, maxPixels: Int) -> Data? {
        if let c = artCache.object(forKey: key as NSString) { return c as Data }
        guard let full = ArtworkReader.artwork(url) else { return nil }
        let d = ArtworkResizer.deviceJPEG(full, maxPixels: maxPixels) ?? full
        artCache.setObject(d as NSData, forKey: key as NSString, cost: d.count)
        return d
    }

    func artwork(forTrack id: Int64, maxPixels: Int) -> Data? {
        guard let url = snapshot().files[id] else { return nil }
        return art(url, key: "\(id)-\(maxPixels)", maxPixels: maxPixels)
    }

    func remoteState() -> Data {
        let s = onMain { $0.state() }
        return (try? JSONSerialization.data(withJSONObject: s)) ?? Data("{}".utf8)
    }
    func remoteCommand(_ name: String, _ params: [String: String]) -> Bool { onMain { $0.command(name, params) } }
    func remoteSearch(_ query: String) -> Data {
        let r = onMain { $0.search(query) }
        return (try? JSONSerialization.data(withJSONObject: r)) ?? Data("[]".utf8)
    }
    func remoteArtwork(trackId: Int64, maxPixels: Int) -> Data? {
        guard trackId > 0, let url = onMain({ $0.url(trackId) }) else { return nil }
        return art(url, key: "r\(trackId)-\(maxPixels)", maxPixels: maxPixels)
    }
}

/// Runs the sharing server (library sharing + web remote) according to the Settings.
@MainActor
final class SharingManager {
    let store: LibraryStore
    weak var player: PlayerController?
    private let backend = ShareBackend()
    private var server: ShareServer?
    private var router: ShareRouter?
    private(set) var port: UInt16 = 0
    private(set) var statusText = "Sharing is off."
    private var refreshWork: DispatchWorkItem?

    init(store: LibraryStore) {
        self.store = store
        backend.main = { [unowned self] in
            ShareBackend.MainSide(state: { self.remoteState() }, command: { self.remoteCommand($0, $1) },
                                  search: { self.remoteSearch($0) }, url: { self.store.tracksById[$0].map { self.store.url(for: $0) } })
        }
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(libraryChanged), name: .libraryChanged, object: nil)
        nc.addObserver(self, selector: #selector(libraryChanged), name: .playlistsChanged, object: nil)
    }

    var isRunning: Bool { server != nil && port != 0 }

    /// Where the web remote can be opened (nil when it isn't running).
    var remoteURL: URL? {
        guard isRunning, SharePrefs.remoteEnabled, !SharePrefs.password.isEmpty, let ip = Self.localIPv4() else { return nil }
        return URL(string: "http://\(ip):\(port)/remote")
    }
    /// The same address with the PIN, for the QR code (opens the page and sets the cookie).
    var remoteURLWithPIN: URL? {
        guard let u = remoteURL else { return nil }
        return URL(string: u.absoluteString + "?pin=" + (SharePrefs.password.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))
    }

    /// (Re)applies the settings: starts, restarts or stops the server.
    func apply() {
        let cfg = ShareConfig(name: SharePrefs.name, password: SharePrefs.password, remoteEnabled: SharePrefs.remoteEnabled)
        guard SharePrefs.enabled else { stop(); return }
        if let router, server != nil {
            if router.config.name != cfg.name { restart(cfg); return }   // the Bonjour name changed
            router.config = cfg
            if !cfg.password.isEmpty || router.config.password.isEmpty { /* TXT pw flag refreshed on restart only */ }
            rebuildSnapshot()
            statusText = Self.describe(port: port)
            NotificationCenter.default.post(name: .sharingChanged, object: self)
            return
        }
        restart(cfg)
    }

    private func restart(_ cfg: ShareConfig) {
        server?.stop(); server = nil; port = 0
        rebuildSnapshot()
        let r = ShareRouter(config: cfg, source: backend, bridge: backend)
        let s = ShareServer(router: r, advertise: true, serverID: SharePrefs.serverID)
        s.onLog = { log($0) }
        router = r; server = s
        statusText = "Starting…"
        NotificationCenter.default.post(name: .sharingChanged, object: self)
        s.start(preferredPort: SharePrefs.port) { [weak self] p in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.server === s else { return }
                    if let p { self.port = p; self.statusText = Self.describe(port: p); log("sharing: listening on \(p)") }
                    else { self.server = nil; self.statusText = "Couldn't start sharing (the network port is unavailable)." }
                    NotificationCenter.default.post(name: .sharingChanged, object: self)
                }
            }
        }
    }

    func stop() {
        server?.stop(); server = nil; router = nil; port = 0
        statusText = "Sharing is off."
        NotificationCenter.default.post(name: .sharingChanged, object: self)
    }

    private static func describe(port: UInt16) -> String {
        let ip = localIPv4().map { "\($0):\(port)" } ?? "port \(port)"
        return "Sharing on your local network (\(ip))."
    }

    // MARK: Snapshot

    @objc private func libraryChanged() {
        guard server != nil else { return }
        refreshWork?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.rebuildSnapshot() } }
        refreshWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: w)
    }

    func rebuildSnapshot() {
        let whole = SharePrefs.wholeLibrary
        let chosen = SharePrefs.playlistIDs
        var allowed: Set<Int64>?
        var lists: [SharePlaylist] = []
        let playlists = store.playlists.filter { !$0.isFolder }
        for p in playlists where whole || chosen.contains(p.id!) {
            let ids = store.trackIds(inPlaylist: p.id!)
            lists.append(SharePlaylist(id: p.id!, name: p.name, trackIds: ids))
        }
        if !whole { allowed = Set(lists.flatMap(\.trackIds)) }
        var tracks: [ShareTrack] = [], files: [Int64: URL] = [:]
        for t in store.tracks {
            guard let id = t.id, t.enabled, allowed?.contains(id) ?? true else { continue }
            tracks.append(ShareTrack(t)); files[id] = store.url(for: t)
        }
        let ids = Set(files.keys)
        lists = lists.map { SharePlaylist(id: $0.id, name: $0.name, trackIds: $0.trackIds.filter(ids.contains)) }
        backend.setSnapshot(ShareSnapshot(tracks: tracks, playlists: lists, files: files, mediaRoot: LibraryPaths.media))
    }

    // MARK: Web remote

    private func remoteState() -> [String: Any] {
        var s: [String: Any] = ["playing": false, "volume": Double(player?.volume ?? 0)]
        let radio = RadioPlayer.shared
        if radio.isActive {
            s["playing"] = radio.isPlaying; s["station"] = radio.station?.name ?? ""; s["radioTitle"] = radio.nowPlaying
            s["title"] = radio.nowPlaying.isEmpty ? (radio.station?.name ?? "") : Icy.split(radio.nowPlaying).title
            s["artist"] = radio.nowPlaying.isEmpty ? "" : Icy.split(radio.nowPlaying).artist
            s["album"] = radio.station?.name ?? ""; s["live"] = true
            return s
        }
        guard let p = player else { return s }
        s["playing"] = p.isPlaying; s["position"] = p.currentTime; s["duration"] = p.duration
        s["shuffle"] = p.shuffle; s["repeat"] = p.repeatMode == .off ? "off" : (p.repeatMode == .all ? "all" : "one")
        if let t = p.currentTrack {
            s["title"] = t.title; s["artist"] = t.artist; s["album"] = t.album
            if let id = t.id, id > 0, t.hasArtwork { s["trackId"] = id }
        }
        s["upNext"] = p.upNextTracks.prefix(20).map { ["id": $0.id ?? 0, "title": $0.title, "artist": $0.artist] as [String: Any] }
        return s
    }

    private func remoteSearch(_ q: String) -> [[String: Any]] {
        let terms = q.split(separator: " ").map(String.init)
        guard !terms.isEmpty else { return [] }
        return matches(terms).prefix(50).map {
            ["id": $0.id ?? 0, "title": $0.title, "artist": $0.artist, "album": $0.album] as [String: Any]
        }
    }

    private func matches(_ terms: [String]) -> [Track] {
        store.tracks.filter { t in
            guard t.enabled else { return false }
            let hay = [t.title, t.artist, t.album, t.albumArtist, t.genre].joined(separator: " ")
            return terms.allSatisfy { hay.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    private func remoteCommand(_ name: String, _ q: [String: String]) -> Bool {
        guard let p = player else { return false }
        let radio = RadioPlayer.shared
        let id = q["id"].flatMap { Int64($0) }
        switch name {
        case "toggle": if radio.isActive { radio.toggle() } else { p.togglePlayPause() }
        case "play":
            if let id, id > 0, store.tracksById[id] != nil {
                if let s = q["q"], !s.isEmpty {   // play from a search: the rest of the results follow
                    let ids = matches(s.split(separator: " ").map(String.init)).compactMap(\.id)
                    if let i = ids.firstIndex(of: id) { p.play(queue: ids, startAt: i); return true }
                }
                p.play(queue: [id], startAt: 0)
            } else if !p.isPlaying { p.togglePlayPause() }
        case "pause": if radio.isActive { if radio.isPlaying { radio.toggle() } } else if p.isPlaying { p.togglePlayPause() }
        case "next": p.next()
        case "prev": p.previous()
        case "stop": radio.isActive ? radio.stop() : p.stop()
        case "volume":
            guard let v = q["v"].flatMap(Float.init) else { return false }
            p.volume = min(1, max(0, v))
            NotificationCenter.default.post(name: .volumeChangedExternally, object: nil)
        case "seek":
            guard let s = q["s"].flatMap(Double.init) else { return false }
            p.seek(toSeconds: max(0, s))
        case "queue": guard let id, id > 0, store.tracksById[id] != nil else { return false }; p.addToUpNext([id])
        case "playnext": guard let id, id > 0, store.tracksById[id] != nil else { return false }; p.playNext([id])
        case "shuffle": p.shuffle.toggle()
        default: return false
        }
        return true
    }

    // MARK: Address

    /// Every IPv4 address of this Mac (a library found at one of these is on this very machine).
    nonisolated static func ownIPv4Addresses() -> Set<String> {
        var out = Set<String>()
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return out }
        defer { freeifaddrs(head) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let i = p {
            defer { p = i.pointee.ifa_next }
            guard let a = i.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(a, socklen_t(a.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 { out.insert(String(cString: host)) }
        }
        return out
    }

    static func localIPv4() -> String? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }
        var best: String?
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let i = p {
            defer { p = i.pointee.ifa_next }
            guard let a = i.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_INET),
                  i.pointee.ifa_flags & UInt32(IFF_UP) != 0, i.pointee.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(a, socklen_t(a.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let s = String(cString: host)
            let name = String(cString: i.pointee.ifa_name)
            if LocalNetwork.isPrivateIPv4(s.split(separator: ".").compactMap { UInt8($0) }) {
                if name.hasPrefix("en") { return s }
                best = best ?? s
            }
        }
        return best
    }
}

extension Notification.Name {
    static let volumeChangedExternally = Notification.Name("GlirVolumeChangedExternally")
}
