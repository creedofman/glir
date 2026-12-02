import AppKit
import AVFoundation
import MediaPlayer
import GlirCore

extension Notification.Name {
    static let upNextChanged = Notification.Name("GlirUpNextChanged")
}

private extension Equalizer {
    static func describe(_ g: [Double]) -> String { g.map { String(format: "%g", $0) }.joined(separator: ",") }
}

/// Playback queue and transport on an AVAudioEngine pipeline.
///
/// One player node renders a continuous timeline: the feeder decodes (trimmed) files in chunks and appends
/// the next song right behind the current one, so album playback is gapless and crossfades are mixed in
/// sample-accurately. The node feeds `timePitch` (audiobook speed) → optional effects → `gainStage` → main mixer.
@MainActor
final class PlayerController: NSObject {
    enum RepeatMode { case off, all, one }
    private enum Source { case manual, upNext, queue, repeatOne, history }

    private final class Slot {
        let id: Int64, stream: AudioStream, source: Source, queueIndex: Int, fade: Int64
        /// Linear gain baked into the samples (Sound Check + volume adjustment), and the start-time offset in frames.
        var gain: Float = 1, offset: Int64 = 0
        var registered = false
        init(id: Int64, stream: AudioStream, source: Source, queueIndex: Int, fade: Int64) {
            self.id = id; self.stream = stream; self.source = source; self.queueIndex = queueIndex; self.fade = fade
        }
    }
    /// Where a song sits on the node's timeline. `start` is where file frame 0 would be.
    private struct Entry { let id: Int64; let start: Int64; let source: Source; let queueIndex: Int; let total: Int64; var offset: Int64 = 0 }

    private let store: LibraryStore
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    /// Only used for the short fades that hide start/stop clicks; per-track gain is baked into the samples.
    let gainStage = AVAudioMixerNode()
    private let eq = AVAudioUnitEQ(numberOfBands: 10)
    private var lastSoundCheck = Prefs.soundCheck
    /// Nodes between the time-pitch unit and `gainStage` (the equalizer).
    private(set) var effectNodes: [AVAudioNode] = []

    private(set) var queue: [Int64] = []
    private(set) var index = -1
    private(set) var isPlaying = false
    private var originalQueue: [Int64] = []
    private(set) var upNext = UpNextList()
    private var history = PlayHistory(limit: 100)
    private var currentId: Int64?

    // feeder / timeline
    private var cur: Slot?
    private var nxt: Slot?
    private var nextChecked = false
    private var entries: [Entry] = []
    private var curEntry = 0
    private var fed: Int64 = 0
    private var feedEnded = false
    private var endFrame: Int64 = 0
    private var lastSample: Int64 = 0
    private var timer: Timer?
    private var tickCount = 0
    private let chunk = 16384
    /// Output samples for the visualizer; the tap is only installed while something is using it.
    let audioTap = AudioTap()
    private var tapUsers = 0
    func addTapUser() {
        tapUsers += 1
        guard tapUsers == 1 else { return }
        let tap = audioTap
        engine.mainMixerNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { b, _ in tap.feed(b) }
    }
    func removeTapUser() {
        tapUsers = max(0, tapUsers - 1)
        if tapUsers == 0 { engine.mainMixerNode.removeTap(onBus: 0) }
    }
    let probe: Probe? = ProcessInfo.processInfo.environment["GLIR_PROBE"] == "1" ? Probe() : nil

    var shuffle = false {
        didSet { applyShuffle(); pendingChanged(); NotificationCenter.default.post(name: .playerStateChanged, object: self) }
    }
    var repeatMode: RepeatMode = .off {
        didSet { pendingChanged(); NotificationCenter.default.post(name: .playerStateChanged, object: self) }
    }
    var volume: Float {
        get { engine.mainMixerNode.outputVolume }
        set { engine.mainMixerNode.outputVolume = newValue; UserDefaults.standard.set(newValue, forKey: "volume") }
    }

    /// Asked for a queue when Play is pressed with nothing loaded: returns (ids, startIndex).
    var queueProvider: (() -> ([Int64], Int)?)?

    var currentTrackId: Int64? { currentId }
    var currentTrack: Track? { currentId.flatMap { store.tracksById[$0] } }
    var currentTime: Double {
        guard entries.indices.contains(curEntry) else { return 0 }
        return max(0, Double(sampleNow() - entries[curEntry].start + entries[curEntry].offset) / AudioStream.sampleRate)
    }
    var duration: Double {
        if entries.indices.contains(curEntry), entries[curEntry].total > 0 { return Double(entries[curEntry].total) / AudioStream.sampleRate }
        return currentTrack?.duration ?? 0
    }
    // MARK: Chapters (M4B/M4A)

    /// Chapters of the file that's playing (empty when it has none).
    private(set) var chapters: [Chapter] = []
    private var chapterToken = 0
    private var chapterCache: [Int64: [Chapter]] = [:]
    var currentChapterIndex: Int? { ChapterList.index(at: currentTime, in: chapters) }
    var currentChapter: Chapter? { currentChapterIndex.map { chapters[$0] } }

    private func loadChapters(for t: Track) {
        chapterToken += 1
        let token = chapterToken
        guard let id = t.id, ["m4b", "m4a"].contains(t.fileExtension) else { chapters = []; return }
        if let c = chapterCache[id] { chapters = c; return }
        chapters = []
        let url = store.url(for: t), dur = t.duration
        DispatchQueue.global(qos: .userInitiated).async {
            let ch = ChapterReader.read(url: url, duration: dur)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.chapterCache[id] = ch
                    guard token == self.chapterToken, self.currentId == id else { return }
                    self.chapters = ch
                    NotificationCenter.default.post(name: .chaptersChanged, object: self)
                    self.stateChanged()
                }
            }
        }
    }

    func jumpToChapter(_ i: Int) {
        guard chapters.indices.contains(i) else { return }
        seek(toSeconds: chapters[i].start)
        saveBookmark()   // the position (and so the chapter) is remembered like any audiobook position
    }

    /// Skips to the next chapter; false when the file has none (or this is the last), so the caller moves to the next file.
    @discardableResult
    func nextChapter() -> Bool {
        guard let t = ChapterList.next(after: currentTime, in: chapters) else { return false }
        seek(toSeconds: t); saveBookmark(); return true
    }

    /// Restarts the chapter, or goes to the one before it; false at the very start of the first chapter.
    @discardableResult
    func previousChapter() -> Bool {
        guard let i = currentChapterIndex else { return false }
        if i == 0, currentTime - chapters[0].start <= 3 { return false }
        guard let t = ChapterList.previous(before: currentTime, in: chapters) else { return false }
        seek(toSeconds: t); saveBookmark(); return true
    }

    var upNextTracks: [Track] { upNext.ids.compactMap { store.tracksById[$0] } }

    init(store: LibraryStore) {
        self.store = store
        super.init()
        for n in [node, timePitch, gainStage, eq] as [AVAudioNode] { engine.attach(n) }
        for (i, b) in eq.bands.enumerated() {
            b.filterType = .parametric
            b.frequency = Equalizer.bandFrequencies[i]
            b.bandwidth = 1.0
            b.bypass = false
            b.gain = 0
        }
        eq.bypass = true
        effectNodes = [eq]
        rewire()
        engine.mainMixerNode.outputVolume = UserDefaults.standard.object(forKey: "volume") as? Float ?? 0.8
        timePitch.bypass = true
        engine.prepare()
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.engineReconfigured() }
        }
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.heartbeat() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        setupRemoteCommands()
        NotificationCenter.default.addObserver(forName: .soundSettingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.soundSettingsChanged() }
        }
        applyEQ()
        if !LibraryPaths.isTestMode, let uid = Prefs.outputDeviceUID { setOutputDevice(uid: uid, persist: false) }
        if let probe { gainStage.installTap(onBus: 0, bufferSize: 2048, format: nil) { b, _ in probe.feed(b) } }
    }

    /// Replaces the effect chain between the time-pitch unit and the gain stage (for the equalizer).
    func setEffectNodes(_ nodes: [AVAudioNode]) {
        for n in nodes where n.engine == nil { engine.attach(n) }
        effectNodes = nodes
        rewire()
    }

    // MARK: Sound (equalizer, Sound Check, output device)

    /// Applies the equalizer: the song's own preset when it has one, otherwise the window's curve.
    func applyEQ() {
        let song = currentTrack?.eqPreset ?? ""
        guard let g = Equalizer.effectiveGains(enabled: Prefs.eqEnabled, songPreset: song, global: Prefs.eqGains) else {
            eq.bypass = true
            if LibraryPaths.isTestMode { log("eq: off") }
            return
        }
        eq.bypass = false
        for (i, b) in eq.bands.enumerated() { b.gain = Float(g[i]) }
        eq.globalGain = Float(Prefs.eqPreamp)
        if LibraryPaths.isTestMode {
            let src = (!song.isEmpty && Equalizer.preset(named: song) != nil) ? "song preset \(song)" : "window curve"
            log("eq: on (\(src)) bands=[\(Equalizer.describe(g))] preamp=\(Prefs.eqPreamp)")
        }
    }

    private func soundSettingsChanged() {
        applyEQ()
        if lastSoundCheck != Prefs.soundCheck, let id = currentId {
            lastSoundCheck = Prefs.soundCheck
            restart(id: id, at: currentTime)
        }
    }

    /// Routes the engine to a CoreAudio output device (nil = system default). AirPlay speakers appear as devices.
    func setOutputDevice(uid: String?, persist: Bool = true) {
        guard let dev = uid.flatMap({ AudioOutput.deviceID(forUID: $0) }) ?? AudioOutput.defaultDeviceID() else { return }
        if persist { Prefs.outputDeviceUID = uid }
        let pos = currentTime, was = isPlaying, id = currentId
        if was { node.pause() }
        engine.stop()
        do { try engine.outputNode.auAudioUnit.setDeviceID(dev); log("output device set: \(uid ?? "default") (\(dev))") }
        catch { log("output device change failed: \(error)") }
        startEngine()
        if let id { restart(id: id, at: pos); if !was { isPlaying = false } }
    }

    private func rewire() {
        let f = AudioStream.format
        for n in [node, timePitch] + effectNodes { engine.disconnectNodeOutput(n) }
        engine.disconnectNodeOutput(gainStage)
        let chain: [AVAudioNode] = [node, timePitch] + effectNodes + [gainStage]
        for (a, b) in zip(chain, chain.dropFirst()) { engine.connect(a, to: b, format: f) }
        engine.connect(gainStage, to: engine.mainMixerNode, format: f)
    }

    // MARK: Transport

    func play(queue ids: [Int64], startAt start: Int) {
        guard ids.indices.contains(start) else { return }
        originalQueue = ids
        queue = ids
        index = start
        if shuffle { shuffleQueue(keeping: ids[start]) }
        begin(queue[index], source: .queue, queueIndex: index, countSkip: true)
    }

    func togglePlayPause() {
        if currentId == nil {
            if let first = upNext.ids.first { begin(first, source: .upNext, queueIndex: index, countSkip: false) }
            else if let (ids, start) = queueProvider?() { play(queue: ids, startAt: start) }
            return
        }
        if isPlaying {
            lastSample = sampleNow()
            node.pause()
            isPlaying = false
            saveBookmark()
        } else {
            startEngine()
            node.play()
            isPlaying = true
        }
        stateChanged()
    }

    func next() {
        if nextChapter() { return }
        guard let p = peekNext(manual: true) else { return }
        begin(p.id, source: p.source, queueIndex: p.queueIndex, countSkip: true)
    }

    func previous() {
        if previousChapter() { return }
        if currentTime > 3 { seek(toSeconds: 0); return }
        if let id = history.pop() {
            begin(id, source: .history, queueIndex: index, countSkip: false, pushHistory: false)
        } else {
            seek(toSeconds: 0)
        }
    }

    func stop() {
        probe?.armed = false
        saveBookmark()
        node.stop()
        engine.pause()
        isPlaying = false
        currentId = nil
        chapters = []
        loadedId = nil
        index = -1
        queue = []
        resetFeeder()
        entries = []
        curEntry = 0
        lastSample = 0
        stateChanged()
    }

    func seek(toFraction f: Double) { seek(toSeconds: duration * f) }

    func seek(toSeconds s: Double) {
        guard let id = currentId else { return }
        restart(id: id, at: min(max(0, s), max(0, duration - 0.05)))
        tick()
    }

    // MARK: Up Next

    func playNext(_ ids: [Int64]) { upNext.playNext(ids); upNextEdited() }
    func addToUpNext(_ ids: [Int64]) { upNext.append(ids); upNextEdited() }
    func clearUpNext() { upNext.clear(); upNextEdited() }
    func removeFromUpNext(at offsets: IndexSet) { upNext.remove(at: offsets); upNextEdited() }
    func moveUpNext(from offsets: IndexSet, to row: Int) { upNext.move(from: offsets, to: row); upNextEdited() }

    private func upNextEdited() {
        pendingChanged()
        NotificationCenter.default.post(name: .upNextChanged, object: self)
    }

    /// The song after the current one was already decoded ahead of time: decode it again from the new state.
    private func pendingChanged() {
        guard let id = currentId, nxt != nil || entries.count > curEntry + 1 else { nextChecked = false; return }
        restart(id: id, at: currentTime)
    }

    // MARK: Choosing songs

    private func playable(_ id: Int64) -> Bool {
        guard let t = store.tracksById[id], t.enabled else { return false }
        if id < 0 { return store.shared.library(forTrackId: id)?.state == .connected }   // shared songs are fetched when they start
        return FileManager.default.fileExists(atPath: store.url(for: t).path)
    }

    private func peekNext(manual: Bool, after qi: Int? = nil) -> (id: Int64, source: Source, queueIndex: Int)? {
        let before = upNext.ids.count
        upNext.removeAll { !playable($0) }
        if upNext.ids.count != before { NotificationCenter.default.post(name: .upNextChanged, object: self) }
        if qi == nil, let u = upNext.ids.first { return (u, .upNext, index) }
        if qi == nil, !manual, repeatMode == .one, let c = currentId { return (c, .repeatOne, index) }
        guard !queue.isEmpty else { return nil }
        var i = qi ?? index
        for _ in 0..<queue.count {
            i += 1
            if i >= queue.count {
                guard repeatMode == .all || manual else { return nil }
                i = 0
            }
            if playable(queue[i]), !(shuffle && store.tracksById[queue[i]]?.skipWhenShuffling == true) { return (queue[i], .queue, i) }
        }
        return nil
    }

    private func applyShuffle() {
        guard !originalQueue.isEmpty else { return }
        if shuffle { shuffleQueue(keeping: currentId) } else {
            queue = originalQueue
            index = currentId.flatMap { originalQueue.firstIndex(of: $0) } ?? -1
        }
    }

    private func shuffleQueue(keeping current: Int64?) {
        var rest = originalQueue
        if let c = current, let i = rest.firstIndex(of: c) { rest.remove(at: i) }
        rest.shuffle()
        queue = (current.map { [$0] } ?? []) + rest
        index = current == nil ? -1 : 0
    }

    // MARK: Starting and restarting

    /// Starts a song from the beginning (or from an audiobook's bookmark).
    private func begin(_ id0: Int64, source src0: Source, queueIndex qi0: Int, countSkip: Bool, pushHistory: Bool = true) {
        // A song from a shared library plays from a downloaded copy: fetch it first, then start.
        if id0 < 0, let rt = store.tracksById[id0], !store.shared.isCached(rt) {
            fetchToken += 1
            let token = fetchToken
            NotificationCenter.default.post(name: .sharedStatus, object: nil, userInfo: ["text": "Downloading “\(rt.title)”…"])
            store.shared.fetch(rt) { [weak self] ok in
                guard let self, token == self.fetchToken else { return }
                NotificationCenter.default.post(name: .sharedStatus, object: nil, userInfo: ["text": ""])
                if ok { self.begin(id0, source: src0, queueIndex: qi0, countSkip: countSkip, pushHistory: pushHistory) }
                else { NSSound.beep() }
            }
            return
        }
        fetchToken += 1
        var id = id0, source = src0, qi = qi0
        var stream: AudioStream?
        var tries = 0
        while tries < 50 {
            tries += 1
            if playable(id), let s = AudioStream(url: store.url(for: store.tracksById[id]!)) { stream = s; break }
            if source == .upNext { upNext.removeAll { $0 == id } }
            guard let p = peekNext(manual: true, after: source == .upNext ? nil : qi) else { break }
            id = p.id; source = p.source; qi = p.queueIndex
        }
        guard let stream, let t = store.tracksById[id] else { stop(); return }
        saveBookmark()   // the book being switched away from
        if let old = currentId {
            if countSkip, !(store.tracksById[old]?.isAudiobook ?? false),
               PlaybackRules.isSkip(elapsed: currentTime, isAudiobook: false) { store.markSkipped(old) }
            if pushHistory { history.push(old) }
        }
        consume(source, id: id, queueIndex: qi)
        currentId = id
        loadedId = id
        loadChapters(for: t)
        var startSec = 0.0
        if t.remembersPosition, t.bookmark > 5, t.duration <= 0 || t.bookmark < t.duration - 15 { startSec = t.bookmark }
        let slot = makeSlot(t, stream: stream, source: .manual, queueIndex: qi, fade: 0)
        if !(t.remembersPosition && startSec > 0) { startSec = PlaybackOptions.range(start: t.startTime, stop: nil, duration: t.duration).start }
        launch(slot, at: startSec, play: true)
        stateChanged()
        prefetchRemote()
    }

    /// Shared songs: downloads the next few so the following song starts without waiting.
    private func prefetchRemote() {
        var ids = Array(upNext.ids.prefix(2))
        if index >= 0 { ids += queue.dropFirst(index + 1).prefix(2) }
        ids = ids.filter { $0 < 0 }
        if !ids.isEmpty { store.shared.prefetch(ids) }
    }
    private var fetchToken = 0

    /// Re-decodes the current song from `seconds` (seek, or the pending next song changed).
    private func restart(id: Int64, at seconds: Double) {
        guard let t = store.tracksById[id], let stream = AudioStream(url: store.url(for: t)) else { return }
        launch(makeSlot(t, stream: stream, source: .manual, queueIndex: index, fade: 0), at: seconds, play: isPlaying)
    }

    /// A few-millisecond fade down before the node is cut, and up after it restarts, hides the click/dip of a jump.
    private func fadeOutQuick() {
        guard isPlaying, engine.isRunning else { return }
        for i in 1...4 { gainStage.outputVolume = 1 - Float(i) / 4; usleep(3000) }
    }

    private var fadeTimer: Timer?
    private func fadeInQuick() {
        fadeTimer?.invalidate()
        gainStage.outputVolume = 0
        var step = 0
        let t = Timer(timeInterval: 0.004, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                step += 1
                self?.gainStage.outputVolume = min(1, Float(step) / 8)
                if step >= 8 { t.invalidate() }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        fadeTimer = t
    }

    private func launch(_ slot: Slot, at seconds: Double, play: Bool) {
        fadeOutQuick()
        node.stop()
        resetFeeder()
        let frame = Int64(seconds * AudioStream.sampleRate)
        slot.stream.seek(toFrame: frame)
        cur = slot
        slot.registered = true
        entries = [Entry(id: slot.id, start: -frame, source: .manual, queueIndex: slot.queueIndex, total: slot.stream.totalFrames)]
        curEntry = 0
        lastSample = 0
        applyRate()
        startEngine()
        fill()
        applyEQ()
        if play { fadeInQuick(); node.play(); isPlaying = true } else { fadeTimer?.invalidate(); gainStage.outputVolume = 1 }
    }

    /// Builds a slot for a song: stop time applied, gain worked out. Callers seek to the start time themselves.
    private func makeSlot(_ t: Track, stream: AudioStream, source: Source, queueIndex: Int, fade: Int64) -> Slot {
        let r = PlaybackOptions.range(start: t.startTime, stop: t.stopTime, duration: t.duration)
        if let stop = r.stop { stream.limit(stopSeconds: stop) }
        let s = Slot(id: t.id ?? 0, stream: stream, source: source, queueIndex: queueIndex, fade: fade)
        s.gain = TrackGain.linear(for: t, soundCheck: Prefs.soundCheck)
        if LibraryPaths.isTestMode {
            log("slot \(t.title): gain=\(String(format: "%.3f", s.gain)) (\(String(format: "%+.1f", TrackGain.db(for: t, soundCheck: Prefs.soundCheck))) dB) start=\(r.start) stop=\(r.stop.map { String($0) } ?? "-")")
        }
        return s
    }

    private func resetFeeder() {
        cur = nil; nxt = nil; nextChecked = false; fed = 0; feedEnded = false; endFrame = 0
    }

    private func consume(_ source: Source, id: Int64, queueIndex qi: Int) {
        switch source {
        case .upNext:
            _ = upNext.removeFirst()
            NotificationCenter.default.post(name: .upNextChanged, object: self)
        case .queue: index = qi
        case .history: if let i = queue.firstIndex(of: id) { index = i }
        case .manual, .repeatOne: break
        }
    }

    private func startEngine() {
        guard !engine.isRunning else { return }
        do { try engine.start() } catch { log("audio engine failed to start: \(error)") }
    }

    private func engineReconfigured() {
        guard let id = currentId else { return }
        let pos = currentTime, was = isPlaying
        startEngine()
        restart(id: id, at: pos)
        if was { node.play(); isPlaying = true }
    }

    private func applyRate() {
        let r: Float = currentTrack?.isSpoken == true ? Prefs.audiobookSpeed : 1
        timePitch.rate = r
        timePitch.bypass = r == 1
    }

    // MARK: Feeder

    private func sampleNow() -> Int64 {
        if isPlaying, let rt = node.lastRenderTime, let pt = node.playerTime(forNodeTime: rt) { lastSample = max(lastSample, pt.sampleTime) }
        return lastSample
    }

    private func fill() {
        let ahead = Int64(AudioStream.sampleRate) * 3
        var guardCount = 0
        while !feedEnded, fed - sampleNow() < ahead, guardCount < 64 {
            guardCount += 1
            if !produce() { break }
        }
    }

    /// Produces one chunk (or a bookkeeping step). False when nothing can be added right now.
    private func produce() -> Bool {
        guard let c = cur else { return false }
        let fadeSecs = Int64(Prefs.crossfadeSeconds) * Int64(AudioStream.sampleRate)
        if nxt == nil, !nextChecked, c.stream.remaining <= fadeSecs + Int64(chunk) * 2 {
            guard curEntry == entries.count - 1 else { return false }   // wait until this song is the one playing
            nxt = openNext(after: c)
            nextChecked = true
        }
        let rem = c.stream.remaining
        if rem == 0 {
            if let n = nxt { register(n); cur = n; nxt = nil; nextChecked = false; return true }
            feedEnded = true
            endFrame = fed
            return false
        }
        var out: AVAudioPCMBuffer?
        if let n = nxt, n.fade > 0, rem <= n.fade {
            register(n)
            let m = Int(min(Int64(chunk), rem))
            guard let a = c.stream.read(frames: m) else { return true }
            let b = n.stream.read(frames: m)
            let pos0 = n.fade - rem
            out = a
            let ch = Int(AudioStream.format.channelCount)
            for k in 0..<Int(a.frameLength) {
                let x = Double(pos0 + Int64(k)) / Double(n.fade)
                let gOut = Float(cos(x * .pi / 2)) * c.gain, gIn = Float(sin(x * .pi / 2)) * n.gain
                for i in 0..<ch {
                    let bv: Float = (b != nil && k < Int(b!.frameLength)) ? b!.floatChannelData![i][k] : 0
                    a.floatChannelData![i][k] = a.floatChannelData![i][k] * gOut + bv * gIn
                }
            }
        } else {
            var m = Int64(chunk)
            if let n = nxt, n.fade > 0 { m = min(m, rem - n.fade) }
            out = c.stream.read(frames: Int(max(1, m)))
            if let o = out, c.gain != 1, let ch = o.floatChannelData {
                for i in 0..<Int(AudioStream.format.channelCount) { for k in 0..<Int(o.frameLength) { ch[i][k] *= c.gain } }
            }
        }
        guard let buf = out else { return true }
        node.scheduleBuffer(buf, completionHandler: nil)
        fed += Int64(buf.frameLength)
        return true
    }

    private func register(_ s: Slot) {
        guard !s.registered else { return }
        s.registered = true
        entries.append(Entry(id: s.id, start: fed, source: s.source, queueIndex: s.queueIndex, total: s.stream.totalFrames, offset: s.offset))
        probe?.note("entry \(s.id) at \(fed) fade \(s.fade) (prev total \(cur?.stream.totalFrames ?? 0))")
    }

    private func openNext(after c: Slot) -> Slot? {
        var qi: Int?
        for _ in 0..<10 {
            guard let p = peekNext(manual: false, after: qi) else { return nil }
            guard playable(p.id), let t = store.tracksById[p.id], let s = AudioStream(url: store.url(for: t)) else {
                if p.source == .upNext { upNext.removeAll { $0 == p.id }; continue }
                qi = p.queueIndex
                continue
            }
            var fade: Int64 = 0
            if p.source != .repeatOne, let ct = store.tracksById[c.id] {
                fade = PlaybackRules.crossfadeFrames(seconds: Prefs.crossfadeSeconds, sampleRate: AudioStream.sampleRate,
                                                     current: ct, next: t, currentGapless: c.stream.gapless != nil,
                                                     nextGapless: s.gapless != nil, currentFrames: c.stream.totalFrames,
                                                     nextFrames: s.totalFrames)
            }
            let slot = makeSlot(t, stream: s, source: p.source, queueIndex: p.queueIndex, fade: fade)
            let startFrames = Int64(PlaybackOptions.range(start: t.startTime, stop: t.stopTime, duration: t.duration).start * AudioStream.sampleRate)
            if startFrames > 0 { s.seek(toFrame: startFrames); slot.offset = startFrames }
            return slot
        }
        return nil
    }

    // MARK: Heartbeat

    private func heartbeat() {
        guard currentId != nil else { return }
        let pos = sampleNow()
        probe?.armed = isPlaying
        while curEntry + 1 < entries.count, pos >= entries[curEntry + 1].start { advanceTimeline() }
        if feedEnded, isPlaying, pos >= endFrame { finishPlaylist(); return }
        if isPlaying { fill() }
        tickCount += 1
        if tickCount % 5 == 0 { tick() }
    }

    /// The playhead crossed into the next song on its own.
    private func advanceTimeline() {
        if let id = currentId {
            store.markPlayed(id)
            if store.tracksById[id]?.remembersPosition == true { store.setBookmark(id, 0); loadedId = nil }   // finished: start over next time
            history.push(id)
        }
        let e = entries[curEntry + 1]
        consume(e.source, id: e.id, queueIndex: e.queueIndex)
        entries.removeFirst(curEntry + 1)
        curEntry = 0
        currentId = e.id
        loadedId = e.id
        applyRate()
        applyEQ()
        stateChanged()
        prefetchRemote()
    }

    private func finishPlaylist() {
        if let id = currentId {
            store.markPlayed(id)
            if store.tracksById[id]?.remembersPosition == true { store.setBookmark(id, 0); loadedId = nil }
            history.push(id)
        }
        stop()
    }

    // MARK: Audiobooks

    private var loadedId: Int64?
    private var lastBookmarkSave = Date.distantPast

    /// Remembers the position in the audiobook that's loaded (music is ignored).
    private func saveBookmark() {
        guard let id = loadedId, let t = store.tracksById[id], t.remembersPosition else { return }
        let pos = currentTime
        guard pos.isFinite, abs(pos - t.bookmark) >= 1 else { return }
        store.setBookmark(id, pos)
        lastBookmarkSave = Date()
    }

    /// Changes the spoken-word (audiobook and podcast) speed (applies straight away if a book is playing).
    func setAudiobookSpeed(_ rate: Float) {
        Prefs.audiobookSpeed = rate
        applyRate()
        stateChanged()
    }

    private func tick() {
        if isPlaying, Date().timeIntervalSince(lastBookmarkSave) > 5 { lastBookmarkSave = Date(); saveBookmark() }
        if isPlaying, let t = currentTrack, t.isPodcast, let id = t.id { store.podcasts.trackProgress(id, position: currentTime, duration: duration) }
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
on(c.togglePlayPauseCommand) { _ in RadioPlayer.shared.transportToggle() }
        on(c.playCommand) { _ in if !RadioPlayer.shared.transportIsPlaying { RadioPlayer.shared.transportToggle() } }
        on(c.pauseCommand) { _ in if RadioPlayer.shared.transportIsPlaying { RadioPlayer.shared.transportToggle() } }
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
