import Foundation

/// A 10-band equalizer setting (dB per band, -12...+12).
public struct EQPreset: Equatable, Sendable {
    public let name: String
    public let gains: [Double]
    public init(_ name: String, _ gains: [Double]) { self.name = name; self.gains = gains }
}

public enum Equalizer {
    public static let bandFrequencies: [Float] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    public static let bandLabels = ["32", "64", "125", "250", "500", "1K", "2K", "4K", "8K", "16K"]
    public static let range = 12.0

    /// iTunes' preset list (values follow iTunes' curves).
    public static let presets: [EQPreset] = [
        .init("Acoustic",        [5, 5, 4, 1, 2, 2, 3, 4, 3, 2]),
        .init("Bass Booster",    [5.5, 4.5, 4, 2.5, 1, 0, 0, 0, 0, 0]),
        .init("Bass Reducer",    [-5.5, -4.5, -4, -2.5, -1, 0, 0, 0, 0, 0]),
        .init("Classical",       [5, 4, 3, 3, -2, -2, 0, 2, 3, 4]),
        .init("Dance",           [4, 7, 5, 0, 2, 4, 6, 5, 4, 0]),
        .init("Deep",            [5, 4, 2, 1, 3, 3, 2, 0, -2, -4]),
        .init("Electronic",      [4, 4, 1, 0, -2, 2, 1, 1, 4, 5]),
        .init("Flat",            [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        .init("Hip-Hop",         [5, 4, 1, 3, -1, -1, 1, -1, 2, 3]),
        .init("Jazz",            [4, 3, 1, 2, -2, -2, 0, 1, 3, 4]),
        .init("Latin",           [4, 2, 0, 0, -2, -2, -2, 0, 3, 5]),
        .init("Loudness",        [6, 4, 0, 0, -2, 0, -1, -5, 5, 1]),
        .init("Lounge",          [-3, -1, 2, 1, 0, -2, -3, 1, 2, 1]),
        .init("Piano",           [3, 2, 0, 3, 3, 1, 4, 5, 3, 4]),
        .init("Pop",             [-2, -1, 0, 2, 4, 4, 2, 0, -1, -2]),
        .init("R&B",             [2.5, 7, 6, 1, -2, -1.5, 2, 2.5, 3, 4]),
        .init("Rock",            [5, 4, 3, 1, -1, -1, 0, 2, 3, 4]),
        .init("Small Speakers",  [5.5, 4, 3, 2, 0, -2, -3, -4, -4.5, -5.5]),
        .init("Spoken Word",     [-3.5, -0.5, 0, 0.5, 3.5, 4.5, 4.5, 4, 2, 0]),
        .init("Treble Booster",  [0, 0, 0, 0, 0, 1.5, 3, 4.5, 5.5, 6]),
        .init("Treble Reducer",  [0, 0, 0, 0, 0, -1.5, -3, -4.5, -5.5, -6]),
        .init("Vocal Booster",   [-2, -3, -3, 1, 3.5, 3.5, 3, 2, 0, -2]),
    ]

    public static var presetNames: [String] { presets.map(\.name) }
    public static func preset(named name: String) -> EQPreset? { presets.first { $0.name.lowercased() == name.lowercased() } }

    /// Clamps to the slider range and pads/truncates to 10 bands.
    public static func normalized(_ gains: [Double]) -> [Double] {
        (0..<10).map { i in i < gains.count ? min(range, max(-range, gains[i])) : 0 }
    }

    /// The preset whose gains match exactly, if any (so the window can show its name after loading).
    public static func matchingPreset(_ gains: [Double]) -> EQPreset? {
        let g = normalized(gains)
        return presets.first { $0.gains == g }
    }

    /// The gains to apply for a song: its own preset when the equalizer is on and it has one, else the global curve.
    public static func effectiveGains(enabled: Bool, songPreset: String, global: [Double]) -> [Double]? {
        guard enabled else { return nil }
        if !songPreset.isEmpty, let p = preset(named: songPreset) { return p.gains }
        return normalized(global)
    }
}
