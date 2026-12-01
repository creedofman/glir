import AppKit
import CoreAudio

struct OutputDevice {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let isAirPlay: Bool
}

/// Output devices from CoreAudio. AirPlay speakers that macOS has connected show up here as ordinary devices.
enum AudioOutput {
    private static func address(_ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func string(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String? {
        var a = address(sel)
        var s: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &s) == noErr, let s else { return nil }
        return s.takeRetainedValue() as String
    }

    private static func hasOutput(_ id: AudioObjectID) -> Bool {
        var a = address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr && size > 0
    }

    static func devices() -> [OutputDevice] {
        var a = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            guard hasOutput(id), let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
            var t = address(kAudioDevicePropertyTransportType)
            var transport: UInt32 = 0
            var tsize = UInt32(MemoryLayout<UInt32>.size)
            _ = AudioObjectGetPropertyData(id, &t, 0, nil, &tsize, &transport)
            return OutputDevice(id: id, uid: uid, name: string(id, kAudioObjectPropertyName) ?? uid,
                                isAirPlay: transport == kAudioDeviceTransportTypeAirPlay)
        }
    }

    static func defaultDeviceID() -> AudioDeviceID? {
        var a = address(kAudioHardwarePropertyDefaultOutputDevice)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        return id
    }

    static func deviceID(forUID uid: String) -> AudioDeviceID? { devices().first { $0.uid == uid }?.id }
}

/// Controls ▸ Output Device: lists CoreAudio outputs (including AirPlay) and switches the engine to one.
@MainActor
final class OutputMenuDelegate: NSObject, NSMenuDelegate {
    private let player: PlayerController
    init(player: PlayerController) { self.player = player }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let def = NSMenuItem(title: "System Default", action: #selector(pick(_:)), keyEquivalent: "")
        def.target = self
        def.state = Prefs.outputDeviceUID == nil ? .on : .off
        menu.addItem(def)
        menu.addItem(.separator())
        for d in AudioOutput.devices() {
            let i = NSMenuItem(title: d.name + (d.isAirPlay ? " (AirPlay)" : ""), action: #selector(pick(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = d.uid
            i.state = Prefs.outputDeviceUID == d.uid ? .on : .off
            menu.addItem(i)
        }
    }

    @objc private func pick(_ item: NSMenuItem) { player.setOutputDevice(uid: item.representedObject as? String) }
}
