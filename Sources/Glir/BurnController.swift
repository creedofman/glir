import AppKit
import GlirCore

/// File ▸ Burn Playlist to Disc…: options sheet, capacity check with "split across discs", staging, burning.
@MainActor
final class BurnController: NSObject {
    let store: LibraryStore
    private let window: () -> NSWindow?
    private let burner = DiscBurner()

    /// GLIR_BURN_DRYRUN=<folder>: stage the disc image there and never touch a drive.
    static var dryRunFolder: URL? {
        ProcessInfo.processInfo.environment["GLIR_BURN_DRYRUN"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
    }

    init(store: LibraryStore, window: @escaping () -> NSWindow?) {
        self.store = store
        self.window = window
    }

    // options accessory
    private let kind = NSPopUpButton()
    private let gap = NSPopUpButton()
    private let soundCheck = NSButton(checkboxWithTitle: "Use Sound Check", target: nil, action: nil)
    private let cdText = NSButton(checkboxWithTitle: "Include CD Text", target: nil, action: nil)
    private let capacity = NSPopUpButton()
    private let summary = NSTextField(wrappingLabelWithString: "")
    private var tracks: [Track] = []

    private var options: DiscOptions {
        var o = DiscOptions()
        o.kind = DiscKind.allCases[max(0, kind.indexOfSelectedItem)]
        o.gapSeconds = gap.indexOfSelectedItem == 1 ? 0 : 2
        o.soundCheck = soundCheck.state == .on
        o.cdText = cdText.state == .on
        o.capacity = DiscCapacity.allCases[max(0, capacity.indexOfSelectedItem)]
        return o
    }

    func accessory() -> NSView {
        kind.removeAllItems(); kind.addItems(withTitles: DiscKind.allCases.map(\.displayName))
        gap.removeAllItems(); gap.addItems(withTitles: ["2 seconds", "none (gapless)"])
        capacity.removeAllItems(); capacity.addItems(withTitles: DiscCapacity.allCases.map(\.displayName))
        capacity.selectItem(at: DiscCapacity.allCases.firstIndex(of: .cd80) ?? 0)
        soundCheck.state = Prefs.soundCheck ? .on : .off
        cdText.state = .on
        for c in [kind, gap, capacity] { c.target = self; c.action = #selector(optionsChanged) }
        for c in [soundCheck, cdText] { c.target = self; c.action = #selector(optionsChanged) }
        summary.font = .systemFont(ofSize: 11)
        summary.preferredMaxLayoutWidth = 360
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "Disc Format:"), kind],
            [NSTextField(labelWithString: "Disc Size:"), capacity],
            [NSTextField(labelWithString: "Gap Between Songs:"), gap],
            [NSGridCell.emptyContentView, soundCheck],
            [NSGridCell.emptyContentView, cdText],
            [NSGridCell.emptyContentView, summary],
        ])
        grid.rowSpacing = 6
        grid.column(at: 0).xPlacement = .trailing
        grid.frame = NSRect(x: 0, y: 0, width: 400, height: 190)
        optionsChanged()
        return grid
    }

    @objc func optionsChanged() {
        let o = options
        let audio = o.kind == .audioCD
        gap.isEnabled = audio; soundCheck.isEnabled = audio; cdText.isEnabled = audio
        if !audio && o.capacity == .cd74 { }
        let discs = DiscPlanner.split(tracks, options: o).count
        let total: String
        if audio {
            total = DiscPlanner.minutes(sectors: DiscPlanner.totalSectors(tracks, gapSeconds: o.gapSeconds)) + " of " + DiscPlanner.minutes(sectors: o.capacity.audioSectors)
        } else {
            let f = ByteCountFormatter()
            total = f.string(fromByteCount: tracks.reduce(0) { $0 + DiscPlanner.bytes($1, kind: o.kind) }) + " of " + f.string(fromByteCount: o.capacity.dataBytes)
        }
        if o.kind == .audioCD && o.capacity == .dvd {
            summary.stringValue = "Audio CDs need a CD-R."
            summary.textColor = .systemRed
        } else {
            summary.stringValue = "\(tracks.count) song\(tracks.count == 1 ? "" : "s"), \(total)" + (discs > 1 ? " — needs \(discs) discs" : "")
            summary.textColor = discs > 1 ? .systemOrange : .secondaryLabelColor
        }
    }

    func burnPlaylist(name: String, tracks list: [Track]) {
        let usable = list.filter { !store.missingIds.contains($0.id ?? -1) }
        guard !usable.isEmpty else { NSSound.beep(); return }
        tracks = usable
        let a = NSAlert()
        a.messageText = "Burn “\(name)” to disc"
        a.informativeText = "Choose a disc format."
        a.accessoryView = accessory()
        a.addButton(withTitle: Self.dryRunFolder == nil ? "Burn…" : "Create Disc Image")
        a.addButton(withTitle: "Save Disc Image…")
        a.addButton(withTitle: "Cancel")
        let r = a.runModal()
        guard r != .alertThirdButtonReturn else { return }
        let o = options
        var opts = o
        opts.volumeName = String(name.prefix(32))
        if o.kind == .audioCD && o.capacity == .dvd { opts.capacity = .cd80 }
        var discs = [usable]
        if !DiscPlanner.fits(usable, options: opts) {
            discs = DiscPlanner.split(usable, options: opts)
            let b = NSAlert()
            b.messageText = "“\(name)” doesn't fit on one disc"
            b.informativeText = "It would take \(discs.count) discs (" + discs.map { "\($0.count)" }.joined(separator: ", ") + " songs). Split the songs across discs?"
            b.addButton(withTitle: "Split Across \(discs.count) Discs")
            b.addButton(withTitle: "Cancel")
            guard b.runModal() == .alertFirstButtonReturn else { return }
        }
        if r == .alertSecondButtonReturn || Self.dryRunFolder != nil {
            saveImages(discs: discs, options: opts, name: name, ask: Self.dryRunFolder == nil)
        } else {
            burnDiscs(discs, options: opts, name: name, index: 0)
        }
    }

    // MARK: Image output (also the dry run)

    private func saveImages(discs: [[Track]], options o: DiscOptions, name: String, ask: Bool) {
        var folder = Self.dryRunFolder
        if ask {
            let p = NSOpenPanel()
            p.canChooseFiles = false; p.canChooseDirectories = true; p.canCreateDirectories = true
            p.prompt = "Save Here"
            p.message = "Choose where to save the disc image folder."
            guard p.runModal() == .OK, let u = p.url else { return }
            folder = u
        }
        guard let base = folder else { return }
        DispatchQueue.global().async {
            do {
                var made: [URL] = []
                for (i, d) in discs.enumerated() {
                    let out = base.appendingPathComponent(discs.count > 1 ? "\(FileNaming.sanitize(name)) – Disc \(i + 1)" : FileNaming.sanitize(name))
                    let r = try DiscStager.stage(d, options: o, mediaRoot: LibraryPaths.media, into: out, title: name,
                                                 artist: Self.commonArtist(d)) { n, total in
                        DispatchQueue.main.async {
                            NotificationCenter.default.post(name: .importProgress, object: nil, userInfo:
                                ["index": n, "total": total, "name": name, "verb": "Preparing disc \(i + 1) of \(discs.count):"])
                        }
                    }
                    made.append(r.image ?? r.folder)
                    log("burn dry-run: \(r.kind) → \(r.image?.path ?? r.folder.path), \(r.files.count) files")
                }
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .importFinished, object: nil)
                    if ask { NSWorkspace.shared.activateFileViewerSelecting(made) }
                }
            } catch {
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .importFinished, object: nil)
                    let a = NSAlert(error: error); a.runModal()
                }
            }
        }
    }

    static func commonArtist(_ d: [Track]) -> String {
        let artists = Set(d.map { $0.effectiveAlbumArtist }.filter { !$0.isEmpty })
        return artists.count == 1 ? artists.first! : (artists.isEmpty ? "" : "Various Artists")
    }

    // MARK: Burning

    private func burnDiscs(_ discs: [[Track]], options: DiscOptions, name: String, index: Int) {
        guard index < discs.count else { return }
        let label = discs.count > 1 ? "\(name) (disc \(index + 1) of \(discs.count))" : name
        // wait for a blank disc
        var drive: DRDeviceBox?
        while true {
            let (d, err) = DiscBurner.blankDrive()
            if let d { drive = DRDeviceBox(d); break }
            let a = NSAlert()
            var noDrive = false; if case .noDrive? = err { noDrive = true }
            a.messageText = noDrive ? "No disc burner found" : "Insert a blank disc"
            a.informativeText = (err?.errorDescription ?? "") + (discs.count > 1 ? "\n\nNext: \(label)" : "")
            a.addButton(withTitle: "Try Again")
            a.addButton(withTitle: "Cancel")
            if a.runModal() != .alertFirstButtonReturn { return }
        }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("glir-burn-" + UUID().uuidString)
        let disc = discs[index]
        let o = options
        let artist = Self.commonArtist(disc)
        Task.detached {
            do {
                let r = try DiscStager.stage(disc, options: o, mediaRoot: LibraryPaths.media, into: tmp, title: name, artist: artist) { n, total in
                    DispatchQueue.main.async {
                        NotificationCenter.default.post(name: .importProgress, object: nil, userInfo:
                            ["index": n, "total": total, "name": label, "verb": "Preparing"])
                    }
                }
                await MainActor.run {
                    self.burner.burn(r, options: o, device: drive!.device, title: name, artist: artist, progress: { text, pct in
                        NotificationCenter.default.post(name: .importProgress, object: nil, userInfo:
                            ["index": Int(pct * 100), "total": 100, "name": label, "verb": text])
                    }, done: { err in
                        try? FileManager.default.removeItem(at: tmp)
                        NotificationCenter.default.post(name: .importFinished, object: nil)
                        if let err {
                            NSAlert(error: err).runModal()
                        } else {
                            NSSound(named: "Glass")?.play()
                            if index + 1 < discs.count {
                                let a = NSAlert()
                                a.messageText = "Disc \(index + 1) is done"
                                a.informativeText = "Insert a blank disc for disc \(index + 2) of \(discs.count)."
                                a.addButton(withTitle: "Continue")
                                a.addButton(withTitle: "Stop")
                                if a.runModal() == .alertFirstButtonReturn { self.burnDiscs(discs, options: options, name: name, index: index + 1) }
                            }
                        }
                    })
                }
            } catch {
                await MainActor.run {
                    try? FileManager.default.removeItem(at: tmp)
                    NotificationCenter.default.post(name: .importFinished, object: nil)
                    NSAlert(error: error).runModal()
                }
            }
        }
    }
}

import DiscRecording
/// DRDevice isn't Sendable; this carries it into the main-actor closure.
private struct DRDeviceBox: @unchecked Sendable { let device: DRDevice; init(_ d: DRDevice) { device = d } }
