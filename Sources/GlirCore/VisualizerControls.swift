import Foundation

/// The visualizers you can pick in View ▸ Visualizer.
public enum VisualizerKind: String, CaseIterable, Sendable {
    case particles
    case classic
    case spectrum

    public var title: String {
        switch self {
        case .particles: return "Glir Visualizer"
        case .classic: return "Glir Classic Visualizer"
        case .spectrum: return "Spectrum Analyzer"
        }
    }

    /// The saved choice, falling back to the default for unknown or missing values.
    public static func from(_ raw: String?) -> VisualizerKind { raw.flatMap(VisualizerKind.init(rawValue:)) ?? .particles }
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
        case .particles:
            return [VisualizerKeyHelp("M", "Next mode", chars: ["m"]),
                    VisualizerKeyHelp("P", "Next palette", chars: ["p"]),
                    VisualizerKeyHelp("C", "Auto-cycle: a new mode for each song", chars: ["c"]),
                    VisualizerKeyHelp("F", "Freeze: stop the particles while the camera moves round them", chars: ["f"]),
                    VisualizerKeyHelp("L", "Lock or unlock the camera", chars: ["l"]),
                    VisualizerKeyHelp("N", "Nebula on or off", chars: ["n"]),
                    VisualizerKeyHelp("A S", "More or fewer particles", chars: ["a", "s"]),
                    VisualizerKeyHelp("+ −", "Brighter or dimmer", chars: ["+", "=", "-"])]
        case .classic:
            return [VisualizerKeyHelp("Q W", "Previous or next form", chars: ["q", "w"]),
                    VisualizerKeyHelp("A S", "Previous or next effect", chars: ["a", "s"]),
                    VisualizerKeyHelp("Z X", "Previous or next color scheme", chars: ["z", "x"]),
                    VisualizerKeyHelp("R", "Random configuration", chars: ["r"]),
                    VisualizerKeyHelp("M", "Mode: random, saved configurations or freeze", chars: ["m"]),
                    VisualizerKeyHelp("0 – 9", "Show a saved configuration", chars: (0...9).map { String($0) }),
                    VisualizerKeyHelp("⇧0 – ⇧9", "Save the current configuration", chars: []),
                    VisualizerKeyHelp("D", "Reset to default (clears saved configurations)", chars: ["d"]),
                    VisualizerKeyHelp("N", "Normal or high-contrast colors", chars: ["n"]),
                    VisualizerKeyHelp("C", "Show the current configuration", chars: ["c"]),
                    VisualizerKeyHelp("F", "Show or hide the frame rate", chars: ["f"]),
                    VisualizerKeyHelp("T", "Cap the frame rate at 30 fps or not", chars: ["t"])]
        case .spectrum:
            return [VisualizerKeyHelp("M", "Next style (spectrum, waveform, both)", chars: ["m"]),
                    VisualizerKeyHelp("1 2 3", "Spectrum, waveform or both", chars: ["1", "2", "3"])]
        }
    }

    /// The digit for a number-row key code (US and most layouts), so Shift-1 reads as "1" rather than "!".
    public static func digit(keyCode: UInt16) -> String? {
        let codes: [UInt16: String] = [29: "0", 18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9",
                                       82: "0", 83: "1", 84: "2", 85: "3", 86: "4", 87: "5", 88: "6", 89: "7", 91: "8", 92: "9"]
        return codes[keyCode]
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
