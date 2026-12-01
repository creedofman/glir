import AVFoundation
import GlirCore

/// One file decoded to the engine's common format (44.1 kHz stereo float), with encoder delay/padding trimmed.
final class AudioStream {
    static let sampleRate = 44100.0
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 2, interleaved: false)!

    let file: AVAudioFile
    let gapless: GaplessInfo?
    private let converter: AVAudioConverter?
    private let trimStart: Int64
    private let validFrames: Int64          // in the file's own rate
    private let ratio: Double               // out frames per file frame
    private(set) var totalFrames: Int64     // in engine frames
    private(set) var produced: Int64 = 0
    private var exhausted = false

    var remaining: Int64 { exhausted ? 0 : max(0, totalFrames - produced) }
    var duration: Double { Double(totalFrames) / Self.sampleRate }

    init?(url: URL) {
        guard let f = try? AVAudioFile(forReading: url) else { return nil }
        file = f
        let fmt = f.processingFormat
        let g = url.pathExtension.lowercased() == "mp3" ? GaplessInfo.read(from: url) : nil
        gapless = g
        let t: (start: Int64, count: Int64) = g?.trim(decodedFrames: f.length) ?? (0, f.length)
        trimStart = t.start
        validFrames = t.count
        ratio = Self.sampleRate / fmt.sampleRate
        totalFrames = Int64((Double(t.count) * (Self.sampleRate / fmt.sampleRate)).rounded())
        if fmt.sampleRate == Self.sampleRate, fmt.channelCount == 2, fmt.commonFormat == .pcmFormatFloat32 {
            converter = nil
        } else {
            guard let c = AVAudioConverter(from: fmt, to: Self.format) else { return nil }
            converter = c
        }
        guard totalFrames > 0 else { return nil }
        f.framePosition = trimStart
    }

    /// Ends the song at `seconds` (the per-song stop time). Call before seeking.
    func limit(stopSeconds seconds: Double) {
        totalFrames = min(totalFrames, max(1, Int64(seconds * Self.sampleRate)))
    }

    func seek(toFrame out: Int64) {
        let o = min(max(0, out), totalFrames)
        file.framePosition = trimStart + Int64(Double(o) / ratio)
        converter?.reset()
        produced = o
        exhausted = o >= totalFrames
    }

    private var fileRemaining: Int64 { max(0, trimStart + validFrames - file.framePosition) }

    /// Up to `frames` engine frames; nil at the end.
    func read(frames: Int) -> AVAudioPCMBuffer? {
        let want = min(Int64(frames), remaining)
        guard want > 0, let out = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(want)) else {
            exhausted = true
            return nil
        }
        if let converter {
            var err: NSError?
            let inFmt = file.processingFormat
            converter.convert(to: out, error: &err) { [self] needed, status in
                let n = min(Int64(needed), fileRemaining)
                guard n > 0, let inb = AVAudioPCMBuffer(pcmFormat: inFmt, frameCapacity: AVAudioFrameCount(n)) else {
                    status.pointee = .endOfStream
                    return nil
                }
                do { try file.read(into: inb, frameCount: AVAudioFrameCount(n)) } catch { status.pointee = .endOfStream; return nil }
                if inb.frameLength == 0 { status.pointee = .endOfStream; return nil }
                status.pointee = .haveData
                return inb
            }
        } else {
            let n = min(want, fileRemaining)
            guard n > 0 else { exhausted = true; return nil }
            do { try file.read(into: out, frameCount: AVAudioFrameCount(n)) } catch { exhausted = true; return nil }
        }
        guard out.frameLength > 0 else { exhausted = true; return nil }
        produced += Int64(out.frameLength)
        if Int64(out.frameLength) < want { exhausted = true }
        return out
    }
}

/// Test hook (GLIR_PROBE=1): watches the output for stretches of digital silence while playing.
final class Probe: @unchecked Sendable {
    static let start = Date()
    private let lock = NSLock()
    init() { _ = Probe.start }
    private var run = 0
    private(set) var maxRun = 0
    private(set) var gaps = 0
    var armed = false
    private var armedFrames = 0
    private var events: [String] = []
    private var sumSq = 0.0
    private var sumN = 0

    /// Output level (dBFS RMS) since the last reset, measured while armed.
    func resetLevel() { lock.lock(); sumSq = 0; sumN = 0; lock.unlock() }
    var levelDB: Double { lock.lock(); defer { lock.unlock() }; return sumN == 0 ? -200 : 10 * log10(max(1e-20, sumSq / Double(sumN))) }

    func feed(_ b: AVAudioPCMBuffer) {
        guard let d = b.floatChannelData?[0] else { return }
        lock.lock(); defer { lock.unlock() }
        guard armed else { run = 0; return }
        for i in 0..<Int(b.frameLength) {
            armedFrames += 1
            sumSq += Double(d[i] * d[i]); sumN += 1
            if abs(d[i]) < 0.0004 { run += 1; if run == 48 { gaps += 1 } } else {
                if run >= 48 { events.append(String(format: "silent %d frames ending at %.2fs", run, Date().timeIntervalSince(Probe.start))) }
                run = 0
            }
            maxRun = max(maxRun, run)
        }
    }

    func note(_ s: String) { log("probe: " + s) }

    var summary: String { lock.lock(); defer { lock.unlock() }; return "frames=\(armedFrames) maxSilentRun=\(maxRun) gaps(>=48 silent frames)=\(gaps)\n" + events.joined(separator: "\n") }
}
