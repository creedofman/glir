import Foundation
import GlirCore

extension Notification.Name {
    /// Sound Check, equalizer or output settings changed.
    static let soundSettingsChanged = Notification.Name("GlirSoundSettingsChanged")
}

/// Sound-related settings. Throwaway test libraries keep them in memory so real preferences stay untouched.
extension Prefs {
    nonisolated(unsafe) private static var scratch: [String: Any] = [:]
    private static func get(_ k: String) -> Any? { LibraryPaths.isTestMode ? scratch[k] : UserDefaults.standard.object(forKey: k) }
    private static func put(_ k: String, _ v: Any?) {
        if LibraryPaths.isTestMode { scratch[k] = v } else { UserDefaults.standard.set(v, forKey: k) }
    }

    /// Sound Check: play songs at a similar loudness (on by default).
    static var soundCheck: Bool {
        get { get("soundCheck") as? Bool ?? true }
        set { put("soundCheck", newValue) }
    }
    static var eqEnabled: Bool {
        get { get("eqEnabled") as? Bool ?? false }
        set { put("eqEnabled", newValue) }
    }
    static var eqGains: [Double] {
        get { Equalizer.normalized(get("eqGains") as? [Double] ?? []) }
        set { put("eqGains", Equalizer.normalized(newValue)) }
    }
    static var eqPreamp: Double {
        get { min(12, max(-12, get("eqPreamp") as? Double ?? 0)) }
        set { put("eqPreamp", min(12, max(-12, newValue))) }
    }
    /// CoreAudio UID of the chosen output device (nil = system default).
    static var outputDeviceUID: String? {
        get { get("outputDeviceUID") as? String }
        set { put("outputDeviceUID", newValue) }
    }
}
