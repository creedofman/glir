import Foundation

/// Spectrum and waveform maths for the visualizer (pure Swift, no Accelerate, so it is portable and testable).
public enum SpectrumAnalyzer {
    public static let fftSize = 1024

    /// In-place radix-2 FFT. `re.count` must be a power of two.
    static func fft(_ re: inout [Float], _ im: inout [Float]) {
        let n = re.count
        var j = 0
        for i in 1..<n {
            var bit = n >> 1
            while j & bit != 0 { j ^= bit; bit >>= 1 }
            j ^= bit
            if i < j { re.swapAt(i, j); im.swapAt(i, j) }
        }
        var len = 2
        while len <= n {
            let ang = -2 * Float.pi / Float(len)
            let wr = cos(ang), wi = sin(ang)
            var i = 0
            while i < n {
                var cr: Float = 1, ci: Float = 0
                for k in 0..<len / 2 {
                    let a = i + k, b = i + k + len / 2
                    let tr = re[b] * cr - im[b] * ci
                    let ti = re[b] * ci + im[b] * cr
                    re[b] = re[a] - tr; im[b] = im[a] - ti
                    re[a] += tr; im[a] += ti
                    let ncr = cr * wr - ci * wi
                    ci = cr * wi + ci * wr
                    cr = ncr
                }
                i += len
            }
            len <<= 1
        }
    }

    /// Log-spaced band levels in 0…1 for the most recent `fftSize` samples (a full-scale sine reads 1.0).
    public static func bands(samples: [Float], sampleRate: Double, count: Int, floorDB: Float = -70,
                             minHz: Double = 40, maxHz: Double = 16000) -> [Float] {
        let n = fftSize
        guard count > 0 else { return [] }
        var re = [Float](repeating: 0, count: n), im = [Float](repeating: 0, count: n)
        let src = samples.suffix(n)
        let offset = n - src.count
        var energy: Float = 0
        for (i, s) in src.enumerated() {
            let w = 0.5 - 0.5 * cos(2 * Float.pi * Float(i + offset) / Float(n - 1))
            re[i + offset] = s * w
            energy += abs(s)
        }
        guard energy > 1e-6 else { return [Float](repeating: 0, count: count) }
        fft(&re, &im)
        let half = n / 2
        var mags = [Float](repeating: 0, count: half)
        for k in 0..<half { mags[k] = (re[k] * re[k] + im[k] * im[k]).squareRoot() / (Float(n) / 4) }
        let binHz = sampleRate / Double(n)
        let top = min(maxHz, sampleRate / 2 - binHz)
        var out = [Float](repeating: 0, count: count)
        for b in 0..<count {
            let f0 = minHz * pow(top / minHz, Double(b) / Double(count))
            let f1 = minHz * pow(top / minHz, Double(b + 1) / Double(count))
            var k0 = Int((f0 / binHz).rounded(.down)), k1 = Int((f1 / binHz).rounded(.up))
            k0 = max(1, min(half - 1, k0)); k1 = max(k0 + 1, min(half, k1))
            var m: Float = 0
            for k in k0..<k1 { m = max(m, mags[k]) }
            let db = 20 * log10(max(m, 1e-9))
            out[b] = max(0, min(1, (db - floorDB) / -floorDB))
        }
        return out
    }

    /// `count` points for drawing the waveform: the largest-magnitude sample of each slice (keeps its sign).
    public static func waveform(samples: [Float], count: Int) -> [Float] {
        guard count > 0, !samples.isEmpty else { return [Float](repeating: 0, count: max(0, count)) }
        var out = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let a = i * samples.count / count, b = max(a + 1, (i + 1) * samples.count / count)
            var best: Float = 0
            for s in samples[a..<min(b, samples.count)] where abs(s) > abs(best) { best = s }
            out[i] = best
        }
        return out
    }
}

/// Fast attack, slow decay, plus falling peak caps.
public struct SpectrumSmoother {
    public private(set) var values: [Float] = []
    public private(set) var peaks: [Float] = []
    public var decay: Float
    public var peakFall: Float
    public init(decay: Float = 0.82, peakFall: Float = 0.012) { self.decay = decay; self.peakFall = peakFall }

    public mutating func update(_ new: [Float]) {
        if values.count != new.count { values = [Float](repeating: 0, count: new.count); peaks = values }
        for i in 0..<new.count {
            values[i] = max(new[i], values[i] * decay)
            peaks[i] = max(values[i], peaks[i] - peakFall)
        }
    }
}

/// Typing in the MiniPlayer's search field: every word must appear in the title, artist, album, genre or composer.
public enum TrackSearch {
    public static func filter(_ tracks: [Track], query: String, limit: Int? = nil) -> [Track] {
        let terms = query.split(separator: " ").map(String.init)
        guard !terms.isEmpty else { return [] }
        func has(_ hay: String, _ t: String) -> Bool { hay.range(of: t, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        var starts: [Track] = [], rest: [Track] = []
        for t in tracks where t.enabled {
            let hay = [t.title, t.artist, t.album, t.albumArtist, t.genre, t.composer].joined(separator: " ")
            guard terms.allSatisfy({ has(hay, $0) }) else { continue }
            if t.title.range(of: terms[0], options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil { starts.append(t) } else { rest.append(t) }
        }
        let all = starts + rest
        return limit.map { Array(all.prefix($0)) } ?? all
    }
}
