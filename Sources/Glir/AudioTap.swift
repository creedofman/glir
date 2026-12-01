import AVFoundation

/// The most recent output samples (mono mix), filled from a tap on the engine's main mixer and read by the visualizer.
final class AudioTap: @unchecked Sendable {
    private let lock = NSLock()
    private var ring = [Float](repeating: 0, count: 8192)
    private var head = 0
    private(set) var sampleRate = 44100.0
    private var lastFeed = Date.distantPast

    func feed(_ b: AVAudioPCMBuffer) {
        guard let ch = b.floatChannelData else { return }
        let n = Int(b.frameLength), channels = Int(b.format.channelCount)
        guard n > 0, channels > 0 else { return }
        lock.lock(); defer { lock.unlock() }
        sampleRate = b.format.sampleRate
        lastFeed = Date()
        for i in 0..<n {
            var s: Float = 0
            for c in 0..<channels { s += ch[c][i] }
            ring[head] = s / Float(channels)
            head = (head + 1) % ring.count
        }
    }

    /// The last `count` samples, oldest first. Silence when nothing has arrived recently (paused/stopped).
    func snapshot(_ count: Int) -> [Float] {
        lock.lock(); defer { lock.unlock() }
        guard Date().timeIntervalSince(lastFeed) < 0.3 else { return [Float](repeating: 0, count: count) }
        var out = [Float](repeating: 0, count: count)
        for i in 0..<count { out[i] = ring[(head - count + i + ring.count * 2) % ring.count] }
        return out
    }
}
