import Foundation

/// The visualizers you can pick in View ▸ Visualizer.
public enum VisualizerKind: String, CaseIterable, Sendable {
    case spectrum

    public var title: String {
        switch self {
        case .spectrum: return "Spectrum Analyzer"
        }
    }

    /// The saved choice, falling back to the default for unknown or missing values.
    public static func from(_ raw: String?) -> VisualizerKind { raw.flatMap(VisualizerKind.init(rawValue:)) ?? .spectrum }
}

/// One line of the "?" help overlay.
public struct VisualizerKeyHelp: Equatable, Sendable {
    public let keys: String
    public let text: String
    /// The characters that trigger it (lower-cased `charactersIgnoringModifiers`), used to check for clashes.
    public let chars: [String]
    public init(_ keys: String, _ text: String, chars: [String]) { self.keys = keys; self.text = text; self.chars = chars }
}

/// Keys every visualizer understands. A visualizer's own keys must not reuse these characters.
public enum VisualizerKeys {
    public static let left = "\u{F702}", right = "\u{F703}", up = "\u{F700}", down = "\u{F701}", escape = "\u{1b}"

    public static let shared: [VisualizerKeyHelp] = [
        VisualizerKeyHelp("? or H", "Show or hide this help", chars: ["?", "/", "h"]),
        VisualizerKeyHelp("I", "Show song info", chars: ["i"]),
        VisualizerKeyHelp("Space", "Play or pause", chars: [" "]),
        VisualizerKeyHelp("← →", "Previous or next song", chars: [left, right]),
        VisualizerKeyHelp("↑ ↓", "Volume up or down", chars: [up, down]),
        VisualizerKeyHelp("Esc", "Close the visualizer", chars: [escape]),
        VisualizerKeyHelp("⌃⌘F or double-click", "Full screen", chars: []),
    ]

    public static func own(_ kind: VisualizerKind) -> [VisualizerKeyHelp] {
        switch kind {
        case .spectrum:
            return [VisualizerKeyHelp("M", "Next style (spectrum, waveform, both)", chars: ["m"]),
                    VisualizerKeyHelp("1 2 3", "Spectrum, waveform or both", chars: ["1", "2", "3"])]
        }
    }

    /// Volume after one press of ↑ or ↓ (steps of 10 %, kept in 0…1).
    public static func volume(_ v: Float, up: Bool) -> Float {
        let stepped = ((v * 10).rounded() + (up ? 1 : -1)) / 10
        return max(0, min(1, stepped))
    }
}

/// When the song-info card is shown and how opaque it is: it fades in, holds, then fades out.
public struct VisualizerInfoCard: Equatable, Sendable {
    public static let fadeIn: TimeInterval = 0.4
    public static let hold: TimeInterval = 5
    public static let fadeOut: TimeInterval = 1

    public private(set) var shownAt: Date?
    public init() {}

    public mutating func show(at t: Date) {
        // Pressing I again while the card is up keeps it up rather than fading it in again.
        if let s = shownAt, alpha(at: t) > 0 { shownAt = t.addingTimeInterval(-min(t.timeIntervalSince(s), Self.fadeIn)) }
        else { shownAt = t }
    }
    public mutating func hide() { shownAt = nil }

    public func alpha(at t: Date) -> Double {
        guard let s = shownAt else { return 0 }
        let e = t.timeIntervalSince(s)
        if e < 0 { return 0 }
        if e < Self.fadeIn { return e / Self.fadeIn }
        if e < Self.fadeIn + Self.hold { return 1 }
        return max(0, 1 - (e - Self.fadeIn - Self.hold) / Self.fadeOut)
    }
}
