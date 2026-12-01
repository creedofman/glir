import AppKit
import DiscRecording
import GlirCore

/// Writes a staged disc (see `DiscStager`) with the DiscRecording framework.
/// Never called in tests: they stop at the staged image.
@MainActor
final class DiscBurner: NSObject {
    enum BurnError: Error, LocalizedError {
        case noDrive, noBlankDisc, failed(String)
        var errorDescription: String? {
            switch self {
            case .noDrive: return "No disc burner was found. Connect one and try again."
            case .noBlankDisc: return "Insert a blank, writable disc."
            case .failed(let s): return s
            }
        }
    }

    static var drives: [DRDevice] { (DRDevice.devices() as? [DRDevice]) ?? [] }

    /// A writable, blank disc in the first drive that has one (nil with the reason otherwise).
    static func blankDrive() -> (DRDevice?, BurnError?) {
        let ds = drives
        guard !ds.isEmpty else { return (nil, .noDrive) }
        for d in ds {
            let st = d.status() as? [String: Any] ?? [:]
            let media = st[DRDeviceMediaInfoKey] as? [String: Any] ?? [:]
            if (media[DRDeviceMediaIsBlankKey] as? Bool) == true { return (d, nil) }
        }
        return (nil, .noBlankDisc)
    }

    private var burn: DRBurn?
    private var timer: Timer?

    /// Starts writing. `progress` gets a status line and 0…1; `done` is called once with nil on success.
    func burn(_ stage: DiscStageResult, options: DiscOptions, device: DRDevice, title: String, artist: String,
              progress: @escaping (String, Double) -> Void, done: @escaping (Error?) -> Void) {
        var tracks: [DRTrack] = []
        switch stage.kind {
        case .audioCD:
            for (i, d) in stage.layout.enumerated() {
                guard let t = DRTrack(forAudioFile: stage.files[i].path) else { done(BurnError.failed("Couldn't read \(stage.files[i].lastPathComponent)")); return }
                if d.pregapSectors > 0 || i > 0 {
                    t.setPreGap(DRMSF(frames: UInt32(d.pregapSectors)))
                }
                tracks.append(t)
            }
        case .mp3CD, .dataDisc:
            let content = stage.folder.appendingPathComponent("Contents")
            guard let folder = DRFolder(path: content.path) else { done(BurnError.failed("Couldn't read the disc contents")); return }
            folder.setBaseName(String(options.volumeName.prefix(32)))
            tracks = [DRTrack(forRootFolder: folder)]
        }
        let b = DRBurn(device: device)!
        var props: [String: Any] = [
            DRBurnVerifyDiscKey: true,
            DRBurnCompletionActionKey: DRBurnCompletionActionEject,
            DRBurnUnderrunProtectionKey: true,
            DRBurnAppendableKey: false,
        ]
        if stage.kind == .audioCD && options.cdText {
            let block = DRCDTextBlock(language: "en", encoding: String.Encoding.isoLatin1.rawValue)
            block?.setObject(title, forKey: DRCDTextTitleKey, ofTrack: 0)
            block?.setObject(artist, forKey: DRCDTextPerformerKey, ofTrack: 0)
            for d in stage.layout {
                block?.setObject(d.track.title, forKey: DRCDTextTitleKey, ofTrack: d.number)
                block?.setObject(d.track.artist.isEmpty ? artist : d.track.artist, forKey: DRCDTextPerformerKey, ofTrack: d.number)
            }
            if let block { props[DRCDTextKey] = [block] }
        }
        b.setProperties(props)
        burn = b
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let st = self.burn?.status() as? [String: Any] else { return }
                let state = st[DRStatusStateKey] as? String ?? ""
                let pct = st[DRStatusPercentCompleteKey] as? Double ?? 0
                switch state {
                case DRStatusStatePreparing: progress("Preparing to burn…", 0)
                case DRStatusStateSessionOpen, DRStatusStateTrackOpen, DRStatusStateTrackWrite: progress("Burning…", max(0, pct))
                case DRStatusStateTrackClose, DRStatusStateSessionClose: progress("Finishing…", 1)
                case DRStatusStateVerifying: progress("Verifying…", max(0, pct))
                case DRStatusStateDone:
                    self.timer?.invalidate(); self.burn = nil
                    done(nil)
                case DRStatusStateFailed:
                    self.timer?.invalidate(); self.burn = nil
                    let err = (st[DRErrorStatusKey] as? [String: Any])?[DRErrorStatusErrorStringKey] as? String
                    done(BurnError.failed(err ?? "The disc could not be written."))
                default: break
                }
            }
        }
        let layout: Any = (stage.kind != .audioCD && tracks.count == 1) ? tracks[0] : tracks
        b.writeLayout(layout)
    }

    func cancel() { burn?.abort(); timer?.invalidate(); burn = nil }
}
