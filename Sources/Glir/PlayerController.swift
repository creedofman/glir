import AppKit
import AVFoundation
import MediaPlayer
import GlirCore

/// Playback queue and transport. (Gapless playback via AVQueuePlayer prebuffering comes in a later milestone.)
@MainActor
final class PlayerController: NSObject {
    enum RepeatMode { case off, all, one }

    private let store: LibraryStore
    private let player = AVPlayer()
    private var timeObserver: Any?
    private(set) var queue: [Int64] = []
    private(set) var index = -1
    private(set) var isPlaying = false
    private var originalQueue: [Int64] = []

    var shuffle = false {
        didSet { applyShuffle(); NotificationCenter.default.post(name: .playerStateChanged, object: self) }
    }
    var repeatMode: RepeatMode = .off {
        didSet { NotificationCenter.default.post(name: .playerStateChanged, object: self) }
    }
    var volume: Float {
        get { player.volume }
        set { player.volume = newValue; UserDefaults.standard.set(newValue, forKey: "volume") }
    }

    /// Asked for a queue when Play is pressed with nothing loaded: returns (ids, startIndex).
    var queueProvider: (() -> ([Int64], Int)?)?

    var currentTrackId: Int64? { queue.indices.contains(index) ? queue[index] : nil }
    var currentTrack: Track? { currentTrackId.flatMap { store.tracksById[$0] } }
    var currentTime: Double { player.currentTime().seconds.isFinite ? player.currentTime().seconds : 0 }
    var duration: Double {
        if let d = player.currentItem?.duration.seconds, d.isFinite, d > 0 { return d }
        return currentTrack?.duration ?? 0
    }

    init(store: LibraryStore) {
        self.store = store
        super.init()
        player.volume = UserDefaults.standard.object(forKey: "volume") as? Float ?? 0.8
        player.actionAtItemEnd = .pause
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
                                                      queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(itemFinished(_:)),
                                               name: .AVPlayerItemDidPlayToEndTime, object: nil)
        setupRemoteCommands()
    }

    // MARK: Transport

    func play(queue ids: [Int64], startAt start: Int) {
        guard ids.indices.contains(start) else { return }
        originalQueue = ids
        queue = ids
        index = start
        if shuffle { applyShuffle() }
        load(andPlay: true)
    }

    func togglePlayPause() {
        if currentTrackId == nil {
            if let (ids, start) = queueProvider?() { play(queue: ids, startAt: start) }
            return
        }
        if isPlaying { player.pause(); isPlaying = false; saveBookmark() } else { player.play(); isPlaying = true }
        stateChanged()
    }

    func next() { advance(by: 1, automatic: false) }

    func previous() {
        if currentTime > 3 { seek(toSeconds: 0); return }
        advance(by: -1, automatic: false)
    }

    func stop() {
        saveBookmark()
        player.pause()
        player.replaceCurrentItem(with: nil)
        isPlaying = false
        index = -1
        queue = []
        stateChanged()
    }

    func seek(toFraction f: Double) { seek(toSeconds: duration * f) }

    func seek(toSeconds s: Double) {
        player.seek(to: CMTime(seconds: s, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        tick()
    }

    // MARK: Internals

    private func advance(by delta: Int, automatic: Bool) {
        guard !queue.isEmpty else { return }
        var i = index + delta
        if i >= queue.count {
            if repeatMode == .all || !automatic { i = 0 }
            if repeatMode != .all && automatic { stop(); return }
        }
        if i < 0 { i = repeatMode == .all ? queue.count - 1 : 0 }
        index = i
        load(andPlay: true)
    }

    private func applyShuffle() {
        guard !originalQueue.isEmpty else { return }
        let current = currentTrackId
        if shuffle {
            var rest = originalQueue.filter { $0 != current }
            rest.shuffle()
            queue = (current.map { [$0] } ?? []) + rest
            index = current == nil ? -1 : 0
        } else {
            queue = originalQueue
            index = current.flatMap { originalQueue.firstIndex(of: $0) } ?? -1
        }
    }

    private func load(andPlay: Bool) {
        saveBookmark()   // the book being switched away from
        // Skip unchecked or missing tracks, like iTunes did.
        var guardCount = 0
        while let t = currentTrack, (!t.enabled || !FileManager.default.fileExists(atPath: store.url(for: t).path)),
              guardCount < queue.count {
            index = (index + 1) % queue.count
            guardCount += 1
        }
        guard let t = currentTrack, guardCount < queue.count else { stop(); return }
        let item = AVPlayerItem(url: store.url(for: t))
        item.audioTimePitchAlgorithm = .spectral   // keeps voices natural at audiobook speeds
        player.replaceCurrentItem(with: item)
        player.defaultRate = t.isAudiobook ? Prefs.audiobookSpeed : 1
        loadedId = t.id
        // audiobooks pick up where you left off
        if t.isAudiobook, t.bookmark > 5, t.duration <= 0 || t.bookmark < t.duration - 15 {
            player.seek(to: CMTime(seconds: t.bookmark, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        if andPlay { player.play(); isPlaying = true }
        stateChanged()
    }

    // MARK: Audiobooks

    private var loadedId: Int64?
    private var lastBookmarkSave = Date.distantPast

    /// Remembers the position in the audiobook that's loaded (music is ignored).
    private func saveBookmark() {
        guard let id = loadedId, let t = store.tracksById[id], t.isAudiobook else { return }
        let pos = currentTime
        guard pos.isFinite, abs(pos - t.bookmark) >= 1 else { return }
        store.setBookmark(id, pos)
        lastBookmarkSave = Date()
    }

    /// Changes the audiobook speed (applies straight away if a book is playing).
    func setAudiobookSpeed(_ rate: Float) {
        Prefs.audiobookSpeed = rate
        if currentTrack?.isAudiobook == true {
            player.defaultRate = rate
            if isPlaying { player.rate = rate }
        }
        stateChanged()
    }

    @objc private func itemFinished(_ note: Notification) {
        guard (note.object as? AVPlayerItem) === player.currentItem, let id = currentTrackId else { return }
        store.markPlayed(id)
        if store.tracksById[id]?.isAudiobook == true { store.setBookmark(id, 0); loadedId = nil }   // finished: start over next time
        if repeatMode == .one { seek(toSeconds: 0); player.play(); return }
        advance(by: 1, automatic: true)
    }

    private func tick() {
        if isPlaying, Date().timeIntervalSince(lastBookmarkSave) > 5 { lastBookmarkSave = Date(); saveBookmark() }
        NotificationCenter.default.post(name: .playerTick, object: self)
        updateNowPlayingInfo()
    }

    private func stateChanged() {
        NotificationCenter.default.post(name: .playerStateChanged, object: self)
        updateNowPlayingInfo()
    }

    // MARK: Media keys / Now Playing

    private func setupRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        func on(_ cmd: MPRemoteCommand, _ body: @escaping @MainActor (PlayerController) -> Void) {
            cmd.isEnabled = true
            cmd.addTarget { [weak self] _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { if let s = self { body(s) } } }
                return .success
            }
        }
        on(c.togglePlayPauseCommand) { $0.togglePlayPause() }
        on(c.playCommand) { if !$0.isPlaying { $0.togglePlayPause() } }
        on(c.pauseCommand) { if $0.isPlaying { $0.togglePlayPause() } }
        on(c.nextTrackCommand) { $0.next() }
        on(c.previousTrackCommand) { $0.previous() }
        c.changePlaybackPositionCommand.isEnabled = true
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            let pos = (e as? MPChangePlaybackPositionCommandEvent)?.positionTime ?? 0
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.seek(toSeconds: pos) } }
            return .success
        }
    }

    private func updateNowPlayingInfo() {
        let center = MPNowPlayingInfoCenter.default()
        guard let t = currentTrack else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }
        center.nowPlayingInfo = [
            MPMediaItemPropertyTitle: t.title,
            MPMediaItemPropertyArtist: t.artist,
            MPMediaItemPropertyAlbumTitle: t.album,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        center.playbackState = isPlaying ? .playing : .paused
    }
}
