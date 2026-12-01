import Foundation

/// Sound Check: EBU R128 integrated loudness measured with ffmpeg's `ebur128` filter.
public struct Loudness: Equatable, Sendable {
    public var lufs: Double
    public var peakDB: Double      // true peak, dBFS
    public init(lufs: Double, peakDB: Double) { self.lufs = lufs; self.peakDB = peakDB }
}

public enum LoudnessAnalyzer {
    public static let targetLUFS = -16.0
    public static let maxBoostDB = 12.0
    public static let maxCutDB = -18.0
    /// Headroom kept below full scale when boosting.
    public static let peakCeilingDB = -1.0

    /// Parses ffmpeg's `ebur128` summary (stderr). Nil when there is no usable measurement (silence, errors).
    public static func parse(_ output: String) -> Loudness? {
        guard let r = output.range(of: "Summary:", options: .backwards) else { return nil }
        var lufs: Double?, peak: Double?
        var inTruePeak = false
        for raw in output[r.upperBound...].split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("True peak") { inTruePeak = true; continue }
            if line.hasPrefix("I:"), lufs == nil { lufs = number(after: "I:", in: line) }
            if inTruePeak, line.hasPrefix("Peak:") { peak = number(after: "Peak:", in: line) }
        }
        guard let l = lufs, l.isFinite, l > -70 else { return nil }
        return Loudness(lufs: l, peakDB: (peak?.isFinite ?? false) ? peak! : 0)
    }

    private static func number(after key: String, in line: String) -> Double? {
        let rest = line.dropFirst(key.count).trimmingCharacters(in: .whitespaces)
        return Double(rest.split(separator: " ").first ?? "")
    }

    /// Gain in dB that brings a track to the target, clamped, and never pushing the peak past the ceiling.
    public static func gainDB(lufs: Double, peakDB: Double?, target: Double = targetLUFS) -> Double {
        var g = min(maxBoostDB, max(maxCutDB, target - lufs))
        if g > 0 { g = max(0, min(g, peakCeilingDB - (peakDB ?? 0))) }
        return g
    }

    /// Runs the analysis (blocking; call from a background thread). Runs at the lowest CPU priority when possible.
    public static func analyze(_ url: URL) -> Loudness? {
        guard let ffmpeg = ExternalTools.ffmpeg else { return nil }
        let args = ["-nostdin", "-hide_banner", "-nostats", "-i", url.path, "-vn", "-map", "0:a:0",
                    "-af", "ebur128=peak=true:framelog=quiet", "-f", "null", "-"]
        let nice = URL(fileURLWithPath: "/usr/bin/nice")
        let r: ExternalTools.Result?
        if FileManager.default.isExecutableFile(atPath: nice.path) {
            r = try? ExternalTools.run(nice, ["-n", "19", ffmpeg.path] + args)
        } else {
            r = try? ExternalTools.run(ffmpeg, args)
        }
        guard let r, r.status == 0 else { return nil }
        return parse(r.stderr)
    }
}

/// How loud a song should play, combining Sound Check and the per-song volume adjustment.
public enum TrackGain {
    /// iTunes-style volume adjustment: -100% is silent, +100% is +12 dB.
    public static func adjustmentDB(percent: Int) -> Double {
        let p = max(-100, min(100, percent))
        if p == 0 { return 0 }
        if p > 0 { return 12.0 * Double(p) / 100 }
        return p == -100 ? -120 : 20 * log10(1 + Double(p) / 100)
    }

    public static func db(for t: Track, soundCheck: Bool) -> Double {
        var g = adjustmentDB(percent: t.volumeAdjustment)
        if soundCheck, let l = t.loudness { g += LoudnessAnalyzer.gainDB(lufs: l, peakDB: t.peak) }
        return g
    }

    public static func linear(for t: Track, soundCheck: Bool) -> Float {
        let d = db(for: t, soundCheck: soundCheck)
        return d <= -100 ? 0 : Float(pow(10, d / 20))
    }
}

/// Start/stop time options and "m:ss" parsing.
public enum PlaybackOptions {
    /// Usable (start, stop) in seconds. Invalid or tiny ranges fall back to the whole song.
    public static func range(start: Double?, stop: Double?, duration: Double) -> (start: Double, stop: Double?) {
        var s = max(0, start ?? 0)
        var e = stop.flatMap { $0 > 0 ? $0 : nil }
        if duration > 0 {
            if s >= duration - 1 { s = 0 }
            if let x = e, x >= duration { e = nil }
        }
        if let x = e, x < s + 1 { s = 0; if x < 1 { e = nil } }
        return (s, e)
    }

    /// "1:23", "1:23.5", "83" -> seconds. Empty string -> nil.
    public static func parseTime(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return nil }
        let parts = t.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count <= 3 else { return nil }
        var total = 0.0
        for p in parts {
            guard let v = Double(p), v >= 0 else { return nil }
            total = total * 60 + v
        }
        return total
    }

    public static func formatTime(_ s: Double?) -> String {
        guard let s, s > 0 else { return "" }
        let whole = Int(s), frac = s - Double(whole)
        let base = String(format: "%d:%02d", whole / 60, whole % 60)
        return frac >= 0.05 ? base + String(format: "%.1f", frac).dropFirst() : base
    }
}
