import AppKit
import Network
import GlirCore

extension Notification.Name {
    static let sharedChanged = Notification.Name("GlirSharedChanged")        // list of libraries, or one's state/contents
    static let sharedStatus = Notification.Name("GlirSharedStatus")          // userInfo["text"]
}

/// One library shared by another Glir on the network.
@MainActor
final class SharedLibrary {
    enum State: Equatable { case discovered, connecting, connected, failed(String) }
    let id: String
    let index: Int                    // makes synthetic track ids unique per library
    var name: String
    var endpoint: NWEndpoint?
    var baseURL: URL?
    var passwordRequired = false
    var password = ""
    var state: State = .discovered
    var tracks: [Track] = []
    var playlists: [SharePlaylist] = []
    var client: ShareClient?
    let isManual: Bool
    init(id: String, index: Int, name: String, endpoint: NWEndpoint?, baseURL: URL? = nil, isManual: Bool = false) {
        self.id = id; self.index = index; self.name = name; self.endpoint = endpoint; self.baseURL = baseURL; self.isManual = isManual
    }
}

/// Finds shared libraries (Bonjour), connects to them, and plays/copies their songs.
/// Remote songs are read-only `Track`s with negative ids; playing one downloads it to a temporary cache first.
@MainActor
final class SharedLibraries {
    static let idScale: Int64 = 10_000_000
    let store: LibraryStore
    private(set) var libraries: [SharedLibrary] = []
    private var browser: NWBrowser?
    private var nextIndex = 1
    private var inFlight: [Int64: [(Bool) -> Void]] = [:]
    private let lock = NSLock()
    private nonisolated(unsafe) var clients: [Int: ShareClient] = [:]    // for background artwork loads

    static var cacheRoot: URL { FileManager.default.temporaryDirectory.appendingPathComponent("GlirShared-\(getpid())", isDirectory: true) }

    init(store: LibraryStore) {
        self.store = store
        // each run starts with an empty cache (leftovers from earlier runs)
        let parent = FileManager.default.temporaryDirectory
        for u in (try? FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)) ?? []
        where u.lastPathComponent.hasPrefix("GlirShared-") { try? FileManager.default.removeItem(at: u) }
    }

    // MARK: Discovery

    func startBrowsing() {
        guard browser == nil else { return }
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: ShareProtocol.bonjourType, domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.updateDiscovered(Array(results)) } }
        }
        b.stateUpdateHandler = { state in
            if case .failed(let e) = state { log("shared: browser failed \(e)") }
        }
        b.start(queue: .main)
        browser = b
    }

    func stopBrowsing() { browser?.cancel(); browser = nil }

    private func updateDiscovered(_ results: [NWBrowser.Result]) {
        var seen = Set<String>()
        var changed = false
        let ownID = SharePrefs.enabled ? SharePrefs.serverID : nil
        for r in results {
            guard case .service(let name, _, _, _) = r.endpoint else { continue }
            var sid = name
            var display = name
            if case .bonjour(let txt) = r.metadata {
                if let i = txt["id"] { sid = i }
                if let n = txt["name"], !n.isEmpty { display = n }
            }
            if sid == ownID { continue }   // not our own library
            seen.insert(sid)
            if let l = libraries.first(where: { $0.id == sid }) {
                if l.endpoint != r.endpoint { l.endpoint = r.endpoint; l.baseURL = nil }
                if l.name != display { l.name = display; changed = true }
            } else {
                libraries.append(SharedLibrary(id: sid, index: nextIndex, name: display, endpoint: r.endpoint)); nextIndex += 1
                changed = true
            }
        }
        // drop discovered libraries that went away (keep connected/manual ones until disconnected)
        let before = libraries.count
        libraries.removeAll { !$0.isManual && !seen.contains($0.id) && $0.state != .connected && $0.state != .connecting }
        if libraries.count != before { changed = true }
        if changed { NotificationCenter.default.post(name: .sharedChanged, object: self) }
    }

    func library(_ id: String) -> SharedLibrary? { libraries.first { $0.id == id } }
    func library(forTrackId id: Int64) -> SharedLibrary? {
        guard id < 0 else { return nil }
        let idx = Int((-id) / Self.idScale)
        return libraries.first { $0.index == idx }
    }
    func tracks(in id: String) -> [Track] { library(id)?.tracks ?? [] }

    // MARK: Connecting

    /// Adds a library by address ("host:port"), connecting to it.
    func addManual(_ address: String, password: String = "", completion: ((String?) -> Void)? = nil) {
        let a = address.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "http://", with: "")
        guard let url = URL(string: "http://" + a), url.host != nil else { completion?(nil); return }
        let id = "manual-" + a
        let lib = library(id) ?? {
            let l = SharedLibrary(id: id, index: nextIndex, name: a, endpoint: nil, baseURL: url, isManual: true)
            nextIndex += 1; libraries.append(l); return l
        }()
        lib.password = password
        NotificationCenter.default.post(name: .sharedChanged, object: self)
        connect(lib.id) { completion?(lib.state == .connected ? lib.id : nil) }
    }

    /// Resolves, authenticates (asking for a password when needed) and loads the library.
    func connect(_ id: String, completion: (() -> Void)? = nil) {
        guard let lib = library(id) else { completion?(); return }
        if lib.state == .connecting { return }
        if lib.password.isEmpty, LibraryPaths.isTestMode, let pw = ProcessInfo.processInfo.environment["GLIR_SHARED_PASSWORD"] { lib.password = pw }
        lib.state = .connecting
        post(lib, "Connecting to “\(lib.name)”…")
        Task { @MainActor in
            do {
                let base = try await self.resolve(lib)
                var client = ShareClient(base: base, password: lib.password)
                let info = try await client.info()
                lib.passwordRequired = info.passwordRequired
                if !info.name.isEmpty, !lib.isManual || lib.name == base.host.map({ "\($0):\(base.port ?? 80)" }) { lib.name = info.name }
                var payload: ShareLibraryPayload?
                var attempts = 0
                while payload == nil {
                    if info.passwordRequired, lib.password.isEmpty || attempts > 0 {
                        guard let pw = self.askPassword(for: lib, retry: attempts > 0) else { throw CancellationError() }
                        lib.password = pw
                        client = ShareClient(base: base, password: pw)
                    }
                    do { payload = try await client.library() }
                    catch ShareClientError.unauthorized where info.passwordRequired { attempts += 1; lib.password = "" }
                }
                self.loaded(lib, client: client, payload: payload!)
            } catch is CancellationError {
                lib.state = .discovered; lib.password = ""
            } catch {
                lib.state = .failed(error.localizedDescription)
                log("shared: connect failed \(error)")
            }
            self.post(lib, nil)
            completion?()
        }
    }

    private func loaded(_ lib: SharedLibrary, client: ShareClient, payload: ShareLibraryPayload) {
        lib.client = client
        lib.name = payload.name.isEmpty ? lib.name : payload.name
        let base = Int64(lib.index) * Self.idScale
        lib.tracks = payload.tracks.compactMap { t -> Track? in
            guard t.id > 0, t.id < Self.idScale else { return nil }
            return t.makeTrack(localId: -(base + t.id), relativePath: "shared/\(lib.index)/\(t.id).\(t.ext.isEmpty ? "mp3" : t.ext)")
        }
        lib.playlists = payload.playlists
        lib.state = .connected
        store.registerRemote(lib.tracks, replacingPrefix: lib.index)
        lock.lock(); clients[lib.index] = client; lock.unlock()
    }

    func disconnect(_ id: String) {
        guard let lib = library(id) else { return }
        lib.state = .discovered; lib.tracks = []; lib.playlists = []; lib.client = nil; lib.password = ""
        store.registerRemote([], replacingPrefix: lib.index)
        lock.lock(); clients[lib.index] = nil; lock.unlock()
        if lib.isManual { libraries.removeAll { $0 === lib } }
        post(lib, nil)
    }

    private func post(_ lib: SharedLibrary, _ text: String?) {
        NotificationCenter.default.post(name: .sharedChanged, object: self, userInfo: ["id": lib.id])
        if let text { NotificationCenter.default.post(name: .sharedStatus, object: self, userInfo: ["text": text]) }
    }

    /// The library's address: a manual one, else the service endpoint resolved to an IPv4 host and port.
    private func resolve(_ lib: SharedLibrary) async throws -> URL {
        if let u = lib.baseURL { return u }
        guard let ep = lib.endpoint else { throw URLError(.cannotFindHost) }
        let u: URL = try await withCheckedThrowingContinuation { cont in
            let params = NWParameters.tcp
            if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
            let c = NWConnection(to: ep, using: params)
            var done = false
            c.stateUpdateHandler = { s in
                guard !done else { return }
                switch s {
                case .ready:
                    done = true
                    if case .hostPort(let host, let port)? = c.currentPath?.remoteEndpoint {
                        var h = "\(host)"
                        if let pct = h.firstIndex(of: "%") { h = String(h[..<pct]) }
                        if SharingManager.ownIPv4Addresses().contains(h) { h = "127.0.0.1" }   // a library on this same Mac
                        c.cancel()
                        if let url = URL(string: "http://\(h):\(port.rawValue)") { cont.resume(returning: url); return }
                    }
                    c.cancel(); cont.resume(throwing: URLError(.cannotFindHost))
                case .failed(let e): done = true; c.cancel(); cont.resume(throwing: e)
                case .waiting(let e): done = true; c.cancel(); cont.resume(throwing: e)
                default: break
                }
            }
            c.start(queue: .main)
        }
        lib.baseURL = u
        return u
    }

    private func askPassword(for lib: SharedLibrary, retry: Bool) -> String? {
        let a = NSAlert()
        a.messageText = retry ? "That password wasn't accepted" : "“\(lib.name)” needs a password"
        a.informativeText = "Enter the password the owner chose in Glir ▸ Settings ▸ Sharing."
        let f = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 22))
        a.accessoryView = f
        a.addButton(withTitle: "Connect")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = f
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        return f.stringValue
    }

    // MARK: Cache and playback

    func cacheURL(for t: Track) -> URL { Self.cacheRoot.appendingPathComponent(t.relativePath) }
    func isCached(_ t: Track) -> Bool { FileManager.default.fileExists(atPath: cacheURL(for: t).path) }

    /// Downloads a song into the cache (once, even if asked repeatedly).
    func fetch(_ t: Track, completion: ((Bool) -> Void)? = nil) {
        guard let id = t.id, let lib = library(forTrackId: id), let client = lib.client else { completion?(false); return }
        if isCached(t) { completion?(true); return }
        if inFlight[id] != nil { if let completion { inFlight[id]!.append(completion) }; return }
        inFlight[id] = completion.map { [$0] } ?? []
        let remoteId = (-id) % Self.idScale
        let dest = cacheURL(for: t)
        Task { @MainActor in
            var ok = true
            do { try await client.download(trackId: remoteId, to: dest) } catch { ok = false; log("shared: download failed \(error)") }
            let cbs = self.inFlight.removeValue(forKey: id) ?? []
            cbs.forEach { $0(ok) }
        }
    }

    func prefetch(_ ids: [Int64]) {
        for id in ids where id < 0 { if let t = store.tracksById[id], !isCached(t) { fetch(t) } }
    }

    /// Cover art for a song, from the sharing Mac (called off the main thread).
    nonisolated func artworkData(for t: Track) -> Data? {
        guard let id = t.id, id < 0 else { return nil }
        let idx = Int((-id) / Self.idScale)
        lock.lock(); let c = clients[idx]; lock.unlock()
        return c?.artworkSync(trackId: (-id) % Self.idScale, maxPixels: 400)
    }

    // MARK: Copy to Library

    /// Downloads the songs and imports them (tags and artwork come with the original files).
    func copyToLibrary(_ ids: [Int64], addTo playlist: Int64? = nil) {
        let tracks = ids.compactMap { store.tracksById[$0] }.filter { ($0.id ?? 0) < 0 }
        guard !tracks.isEmpty else { return }
        let dir = Self.cacheRoot.appendingPathComponent("import-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Task { @MainActor in
            var files: [URL] = []
            for (i, t) in tracks.enumerated() {
                NotificationCenter.default.post(name: .importProgress, object: nil, userInfo:
                    ["index": i + 1, "total": tracks.count, "name": t.title, "verb": "Copying"])
                let dest = dir.appendingPathComponent(String(format: "%03d ", i + 1) + FileNaming.sanitize(t.title.isEmpty ? "Track" : t.title) + "." + t.fileExtension)
                if self.isCached(t) { try? FileManager.default.copyItem(at: self.cacheURL(for: t), to: dest); files.append(dest); continue }
                guard let id = t.id, let client = self.library(forTrackId: id)?.client else { continue }
                do { try await client.download(trackId: (-id) % Self.idScale, to: dest); files.append(dest) } catch { log("shared: copy failed \(error)") }
            }
            NotificationCenter.default.post(name: .importFinished, object: nil)
            if !files.isEmpty { self.store.importURLs(files, addTo: playlist) }
        }
    }
}
