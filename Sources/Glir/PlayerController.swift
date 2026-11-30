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
        if isPlaying { player.pause(); isPlaying = false } else { player.play(); isPlaying = true }
        stateChanged()
    }

    func next() { advance(by: 1, automatic: false) }

    func previous() {
        if currentTime > 3 { seek(toSeconds: 0); return }
        advance(by: -1, automatic: false)
    }

    func stop() {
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
        // Skip unchecked or missing tracks, like iTunes did.
        var guardCount = 0
        while let t = currentTrack, (!t.enabled || !FileManager.default.fileExists(atPath: store.url(for: t).path)),
              guardCount < queue.count {
            index = (index + 1) % queue.count
            guardCount += 1
        }
        guard let t = currentTrack, guardCount < queue.count else { stop(); return }
        player.replaceCurrentItem(with: AVPlayerItem(url: store.url(for: t)))
        if andPlay { player.play(); isPlaying = true }
        stateChanged()
    }

    @objc private func itemFinished(_ note: Notification) {
        guard (note.object as? AVPlayerItem) === player.currentItem, let id = currentTrackId else { return }
        store.markPlayed(id)
        if repeatMode == .one { seek(toSeconds: 0); player.play(); return }
        advance(by: 1, automatic: true)
    }

    private func tick() {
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
