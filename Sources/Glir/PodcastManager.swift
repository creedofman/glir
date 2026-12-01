import AppKit
import GlirCore

extension Notification.Name {
    static let podcastsChanged = Notification.Name("GlirPodcastsChanged")
    static let podcastArtworkLoaded = Notification.Name("GlirPodcastArtworkLoaded")
}

/// Subscriptions, refreshing, downloading and clean-up. Everything that decides *what* to do lives in GlirCore (`PodcastPolicy`).
@MainActor
final class PodcastManager {
    unowned let store: LibraryStore
    let fetcher = PodcastFetcher()
    let downloader: PodcastDownloader
    /// The library track that is playing right now (spared by delete rules until it moves on).
    var playingTrackId: () -> Int64? = { nil }
    private(set) var refreshing: Set<Int64> = []
    /// Episode ids queued or being downloaded.
    private(set) var downloading: Set<Int64> = []
    private var queue: [Int64] = []
    private var whenReady: [Int64: (Track) -> Void] = [:]
    private var working = false
    private var timer: Timer?
    private var cleanupScheduled = false
    private(set) var lastDownloadError: String?

    init(store: LibraryStore) {
        self.store = store
        downloader = PodcastDownloader(db: store.db, mediaRoot: LibraryPaths.media)
        NotificationCenter.default.addObserver(self, selector: #selector(playerChanged), name: .playerStateChanged, object: nil)
    }

    var db: LibraryDatabase { store.db }
    var shows: [Podcast] { (try? db.podcasts()) ?? [] }

    private func changed() { NotificationCenter.default.post(name: .podcastsChanged, object: self) }

    // MARK: Background refresh

    /// Checks every few minutes for shows that are due (while the app runs).
    func startBackgroundRefresh() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshAll(onlyDue: true) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            MainActor.assumeIsolated { self?.refreshAll(onlyDue: true) }
        }
    }

    // MARK: Subscribe / unsubscribe

    enum SubscribeError: LocalizedError {
        case alreadySubscribed(String)
        var errorDescription: String? {
            if case .alreadySubscribed(let t) = self { return "You're already subscribed to “\(t)”." }
            return nil
        }
    }

    @discardableResult
    func subscribe(to url: URL, policy: PodcastDownloadPolicy? = nil) async throws -> Podcast {
        if let existing = try db.podcast(feedURL: url.absoluteString) { throw SubscribeError.alreadySubscribed(existing.displayTitle) }
        let result = try await fetcher.fetch(url)
        guard let feed = result.feed else { throw PodcastFeedError.notAFeed }
        var feedURL = url.absoluteString
        if let moved = result.movedTo, (try? db.podcast(feedURL: moved.absoluteString)) == nil { feedURL = moved.absoluteString }
        var p = Podcast(feedURL: feedURL)
        if let policy { p.downloadMode = policy }
        p = try db.insertPodcast(p)
        try db.apply(feed: feed, toPodcast: p.id!, etag: result.etag, lastModified: result.lastModified)
        applyPolicies(podcastId: p.id!)
        changed()
        return try db.podcast(id: p.id!) ?? p
    }

    /// Removes a show. `deleteDownloads` also deletes the downloaded files.
    func unsubscribe(_ p: Podcast, deleteDownloads: Bool) {
        guard let pid = p.id else { return }
        if deleteDownloads {
            for e in (try? db.episodes(podcastId: pid)) ?? [] where e.downloaded { removeDownloadFile(e) }
        }
        try? db.deletePodcast(id: pid)
        store.reloadTracks()
        changed()
    }

    // MARK: Refresh

    func refreshAll(onlyDue: Bool) {
        let list = shows.filter { !onlyDue || PodcastPolicy.isDue($0) }
        guard !list.isEmpty else { return }
        Task { for p in list { await refresh(p.id!) } }
    }

    func refresh(_ id: Int64) async {
        guard !refreshing.contains(id), let p = try? db.podcast(id: id), let url = URL(string: p.feedURL) else { return }
        refreshing.insert(id)
        changed()
        defer { refreshing.remove(id); changed() }
        do {
            let r = try await fetcher.fetch(url, etag: p.etag, lastModified: p.lastModified)
            if let feed = r.feed {
                try db.apply(feed: feed, toPodcast: id, etag: r.etag, lastModified: r.lastModified)
                if let moved = r.movedTo, moved.absoluteString != p.feedURL, (try? db.podcast(feedURL: moved.absoluteString)) == nil,
                   var fresh = try db.podcast(id: id) {
                    fresh.feedURL = moved.absoluteString
                    try db.updatePodcast(fresh)
                }
            } else if var fresh = try db.podcast(id: id) {
                fresh.lastChecked = Date(); fresh.lastError = ""
                try db.updatePodcast(fresh)
            }
            applyPolicies(podcastId: id)
        } catch {
            try? db.recordFetchFailure(podcastId: id, message: error.localizedDescription)
        }
    }

    // MARK: Downloading and clean-up

    func applyPolicies(podcastId: Int64) {
        guard let p = try? db.podcast(id: podcastId), let eps = try? db.episodes(podcastId: podcastId) else { return }
        for e in PodcastPolicy.toDownload(podcast: p, episodes: eps) { enqueueDownload(e.id!) }
        cleanup()
    }

    func enqueueDownload(_ episodeId: Int64, whenReady ready: ((Track) -> Void)? = nil) {
        if let ready { whenReady[episodeId] = ready }
        guard !downloading.contains(episodeId) else { return }
        downloading.insert(episodeId)
        queue.append(episodeId)
        changed()
        guard !working else { return }
        working = true
        Task { await drain() }
    }

    private func drain() async {
        while let id = queue.first {
            do {
                let t = try await downloader.download(episodeId: id)
                lastDownloadError = nil
                store.reloadTracks()
                if let cb = whenReady.removeValue(forKey: id) { cb(t) }
            } catch {
                lastDownloadError = error.localizedDescription
                whenReady[id] = nil
                log("podcast download failed: \(error.localizedDescription)")
            }
            queue.removeFirst()
            downloading.remove(id)
            changed()
        }
        working = false
    }

    private func removeDownloadFile(_ e: PodcastEpisode) {
        guard let tid = e.trackId, let t = store.tracksById[tid] else { return }
        try? FileManager.default.removeItem(at: store.url(for: t))
        try? db.deleteTracks(ids: [tid])
    }

    /// Deletes a downloaded episode's file (it can be downloaded again). `byUser` stops auto-download re-fetching it.
    func deleteDownload(_ episodeId: Int64, byUser: Bool = true) {
        guard let e = try? db.episode(id: episodeId), e.downloaded else { return }
        removeDownloadFile(e)
        try? db.unlinkEpisode(id: episodeId, byUser: byUser)
        store.reloadTracks()
        changed()
    }

    /// Applies each show's delete rule (sparing whatever is playing).
    func cleanup() {
        var keep = Set<Int64>()
        if let id = playingTrackId() { keep.insert(id) }
        var any = false
        for p in shows {
            guard p.deleteMode != .never, let pid = p.id, let eps = try? db.episodes(podcastId: pid) else { continue }
            for e in PodcastPolicy.toDelete(podcast: p, episodes: eps, keeping: keep) {
                removeDownloadFile(e)
                try? db.unlinkEpisode(id: e.id!, byUser: false)
                any = true
            }
        }
        if any { store.reloadTracks(); changed() }
    }

    @objc private func playerChanged() {
        guard !cleanupScheduled else { return }
        cleanupScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            MainActor.assumeIsolated { self?.cleanupScheduled = false; self?.cleanup() }
        }
    }

    // MARK: Played state

    func setPlayed(_ episodeId: Int64, _ played: Bool) {
        try? db.setEpisodePlayed(id: episodeId, played: played)
        changed()
        if played { cleanup() }
    }

    func markAll(podcastId: Int64, played: Bool) {
        try? db.setAllPlayed(podcastId: podcastId, played: played)
        changed()
        if played { cleanup() }
    }

    /// A podcast track finished (or crossed 95%): mark its episode played once.
    func trackPlayed(_ trackId: Int64) {
        if (try? db.markEpisodePlayed(trackId: trackId)) == true { changed() }
    }

    /// Called while playing: marks the episode played at 95%.
    func trackProgress(_ trackId: Int64, position: Double, duration: Double) {
        if PodcastPolicy.isFinished(position: position, duration: duration) { trackPlayed(trackId) }
    }

    // MARK: OPML

    func exportOPML(to url: URL) throws {
        let feeds = shows.map { OPMLFeed(title: $0.displayTitle, feedURL: $0.feedURL, siteURL: $0.siteURL) }
        try Data(OPML.write(feeds).utf8).write(to: url, options: .atomic)
    }

    /// Subscribes to every feed in an OPML file that isn't already subscribed. New shows download manually until you choose.
    func importOPML(_ data: Data, progress: @escaping (Int, Int) -> Void = { _, _ in }) async -> (added: Int, skipped: Int, failed: [String]) {
        let feeds = OPML.parse(data)
        var added = 0, skipped = 0
        var failed: [String] = []
        for (i, f) in feeds.enumerated() {
            progress(i + 1, feeds.count)
            guard let url = PodcastDirectory.normalizedFeedURL(f.feedURL) else { failed.append(f.title.isEmpty ? f.feedURL : f.title); continue }
            do { try await subscribe(to: url, policy: .manual); added += 1 }
            catch SubscribeError.alreadySubscribed { skipped += 1 }
            catch { failed.append((f.title.isEmpty ? f.feedURL : f.title) + ": " + error.localizedDescription) }
        }
        return (added, skipped, failed)
    }

    // MARK: Artwork

    private let artCache = NSCache<NSString, NSImage>()
    private var artLoading: Set<String> = []

    private var artFolder: URL { LibraryPaths.root.appendingPathComponent("Podcast Artwork", isDirectory: true) }

    private func artFile(_ urlString: String) -> URL {
        var h: UInt64 = 0xcbf29ce484222325
        for b in urlString.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return artFolder.appendingPathComponent(String(h, radix: 16))
    }

    /// The cached cover for a URL, or nil while it loads (a `podcastArtworkLoaded` notification follows).
    func artwork(_ urlString: String) -> NSImage? {
        guard !urlString.isEmpty else { return nil }
        if let i = artCache.object(forKey: urlString as NSString) { return i }
        let file = artFile(urlString)
        if let img = NSImage(contentsOf: file) { artCache.setObject(img, forKey: urlString as NSString); return img }
        guard !artLoading.contains(urlString), let url = URL(string: urlString) else { return nil }
        artLoading.insert(urlString)
        Task {
            if let (data, resp) = try? await URLSession.shared.data(from: url),
               (resp as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
               NSImage(data: data) != nil {
                try? FileManager.default.createDirectory(at: artFolder, withIntermediateDirectories: true)
                try? data.write(to: file)
            }
            artLoading.remove(urlString)
            NotificationCenter.default.post(name: .podcastArtworkLoaded, object: self)
        }
        return nil
    }
}
