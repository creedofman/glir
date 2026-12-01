import AppKit
import GlirCore

extension Notification.Name {
    static let geniusChanged = Notification.Name("GlirGeniusChanged")
}

/// Genius substitute: a similarity-based playlist from a seed song, automatic genre/era mixes,
/// and the "Related" suggestions for the playing song. Everything is local; online hints are optional.
@MainActor
final class GeniusManager {
    unowned let store: LibraryStore
    private(set) var state: GeniusState?
    private var mixCache: [GeniusMix] = []
    private var mixSignature = 0
    private var mixSeed: UInt64
    private var jitterSeed: UInt64 = 1
    private static let hintsKey = "geniusOnlineHints"

    init(store: LibraryStore) {
        self.store = store
        state = GeniusState.load(from: Self.fileURL)
        let saved = LibraryPaths.isTestMode ? 0 : UserDefaults.standard.integer(forKey: "geniusMixSeed")
        mixSeed = UInt64(max(1, saved))
    }

    static var fileURL: URL { LibraryPaths.root.appendingPathComponent("Genius.json") }

    var onlineHints: Bool {
        get { UserDefaults.standard.object(forKey: Self.hintsKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.hintsKey) }
    }
    /// Throwaway test libraries stay off the network unless asked.
    private var networkAllowed: Bool {
        onlineHints && (!LibraryPaths.isTestMode || ProcessInfo.processInfo.environment["GLIR_GENIUS_ONLINE"] == "1")
    }

    // MARK: Genius playlist

    var seedTrack: Track? { state.flatMap { store.tracksById[$0.seedId] } }
    var tracks: [Track] { (state?.trackIds ?? []).compactMap { store.tracksById[$0] } }

    func start(seed: Track, count: Int? = nil) {
        guard Similarity.eligible(seed) else { NSSound.beep(); return }
        build(seed: seed, count: count ?? state?.count ?? 50, jitter: 0)
        fetchHints(for: seed)
    }

    func refresh() {
        guard let seed = seedTrack, let n = state?.count else { return }
        jitterSeed &+= 1
        build(seed: seed, count: n, jitter: 0.05)
        fetchHints(for: seed)
    }

    func setCount(_ n: Int) {
        guard let seed = seedTrack, n != state?.count else { return }
        build(seed: seed, count: n, jitter: 0)
    }

    private func build(seed: Track, count: Int, jitter: Double) {
        let ctx = (try? store.db.similarityContext(for: seed, useOnlineHints: onlineHints)) ?? SimilarityContext()
        var rng = SeededGenerator(seed: jitterSeed)
        let list = GeniusPlaylist.build(seed: seed, library: store.tracks, count: count, context: ctx, jitter: jitter, rng: &rng)
        state = GeniusState(seedId: seed.id ?? 0, count: count, trackIds: list.compactMap(\.id))
        state?.save(to: Self.fileURL)
        NotificationCenter.default.post(name: .geniusChanged, object: self)
    }

    /// Looks up similar artists once (cached for weeks); redoes the list if that taught us something.
    private func fetchHints(for seed: Track) {
        guard networkAllowed, !seed.artist.isEmpty else { return }
        let db = store.db, id = seed.id
        Task { [weak self] in
            let gotNew = await SimilarArtistService.shared.ensureHints(for: seed.artist, in: db)
            guard gotNew, let self, self.state?.seedId == id, let s = self.seedTrack else { return }
            self.build(seed: s, count: self.state?.count ?? 50, jitter: 0)
        }
    }

    @discardableResult
    func saveAsPlaylist(name: String, ids: [Int64]) -> Playlist? {
        guard !ids.isEmpty else { return nil }
        return store.createPlaylist(name: name, trackIds: ids)
    }

    var geniusTitle: String {
        guard let s = seedTrack else { return "Genius" }
        return "Genius: \(s.title)"
    }

    // MARK: Mixes

    /// Current mixes; recomputed when the library's songs, genres or years change (not on every play).
    var mixes: [GeniusMix] {
        var h = Hasher()
        for t in store.tracks where Similarity.eligible(t) { h.combine(t.id); h.combine(t.genre); h.combine(t.year) }
        h.combine(mixSeed)
        let sig = h.finalize()
        if sig != mixSignature { mixSignature = sig; mixCache = GeniusMixes.generate(tracks: store.tracks, seed: mixSeed) }
        return mixCache
    }

    func mix(_ key: String) -> GeniusMix? { mixes.first { $0.id == key } }
    func mixTracks(_ key: String) -> [Track] { (mix(key)?.trackIds ?? []).compactMap { store.tracksById[$0] } }

    func regenerateMixes() {
        mixSeed = mixSeed &+ 7919
        if !LibraryPaths.isTestMode { UserDefaults.standard.set(Int(truncatingIfNeeded: mixSeed & 0x7fffffff), forKey: "geniusMixSeed") }
        NotificationCenter.default.post(name: .geniusChanged, object: self)
    }

    // MARK: Related

    func related(to seed: Track, limit: Int = 25) -> [Track] {
        guard Similarity.eligible(seed) else { return [] }
        let ctx = (try? store.db.similarityContext(for: seed, useOnlineHints: onlineHints)) ?? SimilarityContext()
        return Similarity.rank(seed: seed, among: store.tracks, context: ctx).prefix(limit).map(\.track)
    }

    /// Fetch hints for a song that started playing (quietly; the panel refreshes when they arrive).
    func warmHints(for seed: Track, then: @escaping @MainActor () -> Void) {
        guard networkAllowed, !seed.artist.isEmpty else { return }
        let db = store.db
        Task {
            if await SimilarArtistService.shared.ensureHints(for: seed.artist, in: db) { then() }
        }
    }
}
