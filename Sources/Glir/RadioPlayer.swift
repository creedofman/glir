import AppKit
import AVFoundation
import GlirCore

extension Notification.Name {
    static let radioChanged = Notification.Name("GlirRadioChanged")
}

/// Plays an internet radio stream with AVPlayer (HTTP/ICY streams) and reads its ICY metadata (StreamTitle).
@MainActor
final class RadioPlayer: NSObject {
    static let shared = RadioPlayer()
    weak var player: PlayerController?

    private(set) var station: RadioStation?
    /// The current StreamTitle ("Artist - Title"), empty when the station sends none.
    private(set) var nowPlaying = ""
    private(set) var status = ""
    private(set) var isPlaying = false
    var isActive: Bool { station != nil }

    private var av: AVPlayer?
    private var statusObs: NSKeyValueObservation?
    private var rateObs: NSKeyValueObservation?
    private var icy: IcyReader?
    private var generation = 0

    override init() {
        super.init()
        NotificationCenter.default.addObserver(forName: .playerStateChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // starting a song takes over from the radio
                if let self, self.isActive, self.player?.currentTrackId != nil, self.player?.isPlaying == true { self.stop() }
            }
        }
    }

    func play(_ s: RadioStation) {
        generation += 1
        let gen = generation
        teardown()
        player?.stop()
        station = s; nowPlaying = ""; status = "Connecting…"; isPlaying = false
        changed()
        guard let url = URL(string: s.url) else { status = "Not a valid address."; changed(); return }
        Task { @MainActor in
            let stream = await StreamPlaylist.resolve(url)
            guard gen == self.generation else { return }
            let item = AVPlayerItem(url: stream)
            let p = AVPlayer(playerItem: item)
            p.volume = self.player?.volume ?? 0.8
            self.av = p
            self.statusObs = item.observe(\.status, options: [.new]) { [weak self] it, _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, gen == self.generation else { return }
                        if it.status == .failed { self.status = "Couldn't play this stream."; self.isPlaying = false; self.changed() }
                        else if it.status == .readyToPlay { self.status = "Playing" ; self.changed() }
                    }
                }
            }
            self.rateObs = p.observe(\.rate, options: [.new]) { [weak self] pl, _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, gen == self.generation else { return }
                        let playing = pl.rate > 0
                        if playing != self.isPlaying { self.isPlaying = playing; self.changed() }
                    }
                }
            }
            p.play()
            self.isPlaying = true
            let reader = IcyReader(url: stream) { [weak self] title in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, gen == self.generation else { return }
                        self.nowPlaying = title; self.changed()
                    }
                }
            }
            self.icy = reader
            reader.start()
            self.changed()
        }
    }

    func toggle() {
        guard let av else { return }
        if isPlaying { av.pause(); isPlaying = false } else { av.play(); isPlaying = true }
        changed()
    }

    func stop() {
        generation += 1
        teardown()
        station = nil; nowPlaying = ""; status = ""; isPlaying = false
        changed()
    }

    /// Transport helpers: while a station is active the transport controls (mini player, Dock, menu bar, media keys) drive it.
    func transportToggle() { if isActive { toggle() } else { player?.togglePlayPause() } }
    var transportIsPlaying: Bool { isActive ? isPlaying : (player?.isPlaying ?? false) }

    func applyVolume() { av?.volume = player?.volume ?? 0.8 }

    private func teardown() {
        statusObs = nil; rateObs = nil
        av?.pause(); av = nil
        icy?.cancel(); icy = nil
    }

    private func changed() { NotificationCenter.default.post(name: .radioChanged, object: self) }
}

/// A second connection to the stream that only reads the `icy-metaint` metadata blocks.
final class IcyReader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let url: URL
    private let onTitle: @Sendable (String) -> Void
    private var session: URLSession?
    private var parser: Icy.StreamParser?
    private var last = ""

    init(url: URL, onTitle: @escaping @Sendable (String) -> Void) { self.url = url; self.onTitle = onTitle }

    func start() {
        var req = URLRequest(url: url)
        req.setValue("1", forHTTPHeaderField: "Icy-MetaData")
        req.setValue("Glir/1.0", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 30
        let s = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        session = s
        s.dataTask(with: req).resume()
    }

    func cancel() { session?.invalidateAndCancel(); session = nil }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let h = (response as? HTTPURLResponse)?.allHeaderFields ?? [:]
        var metaint: Int?
        for (k, v) in h where "\(k)".lowercased() == "icy-metaint" { metaint = Int("\(v)") }
        if let m = metaint, m > 0 { parser = Icy.StreamParser(metaint: m); completionHandler(.allow) }
        else { completionHandler(.cancel) }   // no metadata on this stream
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard var p = parser else { return }
        let r = p.feed(data)
        parser = p
        for t in r.titles where t != last { last = t; onTitle(t) }
    }
}
