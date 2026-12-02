import AppKit
import GlirCore

/// Glir ▸ Settings…: import quality, CD behaviour, AcoustID key.
@MainActor
final class SettingsWindowController: NSWindowController, NSTextFieldDelegate {
    private let encoder = NSPopUpButton()
    private let cdAction = NSPopUpButton()
    private let secure = NSButton(checkboxWithTitle: "Use error correction when reading Audio CDs (reads each track twice)", target: nil, action: nil)
    private let accurate = NSButton(checkboxWithTitle: "Check rips against the AccurateRip database", target: nil, action: nil)
    private let eject = NSButton(checkboxWithTitle: "Eject the CD when importing finishes", target: nil, action: nil)
    private let keyField = NSTextField(string: "")
    private let crossfade = NSPopUpButton()
    private let soundCheck = NSButton(checkboxWithTitle: "Sound Check", target: nil, action: nil)
    private let autoAdd = NSButton(checkboxWithTitle: "Automatically add songs from the “Automatically Add to Glir” folder", target: nil, action: nil)
    private let writeXML = NSButton(checkboxWithTitle: "Keep an iTunes-compatible library file up to date", target: nil, action: nil)
    private let songNotes = NSButton(checkboxWithTitle: "Show a notification with the cover when the song changes", target: nil, action: nil)
    private let menuBar = NSButton(checkboxWithTitle: "Show Glir in the menu bar", target: nil, action: nil)
    private let abKbps = NSPopUpButton()
    private let abCombine = NSButton(checkboxWithTitle: "Combine multi-part books into one file (per-device override on the device page)", target: nil, action: nil)
    private let abCover = NSButton(checkboxWithTitle: "Write a cover.jpg beside each audiobook on the device", target: nil, action: nil)
    private let abJunk = NSButton(checkboxWithTitle: "Clean up junk files (.DS_Store etc.) on sync", target: nil, action: nil)
    private let notifyStatus = NSTextField(wrappingLabelWithString: "")
    private let toolStatus = NSTextField(wrappingLabelWithString: "")

    private let store: LibraryStore
    private let sharing = SharingSettingsPane()
    private let lookup = LookupSettingsPane()
    private let libraryPane = LibrarySettingsPane()

    init(store: LibraryStore) {
        self.store = store
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 960),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Glir Settings"
        w.appearance = NSAppearance(named: .aqua)
        super.init(window: w)
        build()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func heading(_ s: String) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = .boldSystemFont(ofSize: 12)
        return l
    }

    private func note(_ s: String) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: s)
        l.font = .systemFont(ofSize: 11)
        l.textColor = .secondaryLabelColor
        return l
    }

    private func build() {
        encoder.addItems(withTitles: EncoderSetting.allCases.map(\.displayName))
        encoder.target = self
        encoder.action = #selector(save)
        cdAction.addItems(withTitles: ["Show the CD", "Ask to import it", "Import it automatically"])
        cdAction.target = self
        cdAction.action = #selector(save)
        crossfade.addItems(withTitles: ["Off"] + (1...12).map { "\($0) second\($0 == 1 ? "" : "s")" })
        crossfade.target = self
        crossfade.action = #selector(save)
        soundCheck.target = self
        soundCheck.action = #selector(save)
        abKbps.addItems(withTitles: AudiobookOptions.kbpsChoices.map { "\($0) kbps AAC\($0 <= 64 ? " (mono)" : "")" })
        for c in [abCombine, abCover, abJunk] { c.target = self; c.action = #selector(saveAudiobooks) }
        abKbps.target = self; abKbps.action = #selector(saveAudiobooks)
        eject.target = self
        eject.action = #selector(save)
        secure.target = self; secure.action = #selector(save)
        accurate.target = self; accurate.action = #selector(save)
        songNotes.target = self; songNotes.action = #selector(notesToggled)
        menuBar.target = self; menuBar.action = #selector(menuBarToggled)
        notifyStatus.font = .systemFont(ofSize: 11)
        notifyStatus.textColor = .systemOrange
        autoAdd.target = self; autoAdd.action = #selector(save)
        writeXML.target = self; writeXML.action = #selector(save)
        keyField.placeholderString = "Paste your AcoustID application key"
        keyField.delegate = self
        keyField.widthAnchor.constraint(equalToConstant: 300).isActive = true
        let getKey = NSButton(title: "Get a Free Key…", target: self, action: #selector(openKeyPage))
        getKey.bezelStyle = .rounded
        toolStatus.font = .systemFont(ofSize: 11)

        let grid = NSGridView(views: [
            [heading("Importing"), NSGridCell.emptyContentView],
            [NSTextField(labelWithString: "Import Using:"), encoder],
            [NSGridCell.emptyContentView, note("Used when ripping CDs and converting other formats. Songs already in MP3 or AAC/ALAC .m4a form (matching this choice) are copied as-is. AIFF and WAV keep text tags but not cover art. The Innioasis Y2 plays MP3 only, so other formats stay off the device.")],
            [heading("Audio CDs"), NSGridCell.emptyContentView],
            [NSTextField(labelWithString: "When a CD is inserted:"), cdAction],
            [NSGridCell.emptyContentView, secure],
            [NSGridCell.emptyContentView, accurate],
            [NSGridCell.emptyContentView, note("Logs are saved in \(LibraryPaths.ripLogs.path). Without a network connection the AccurateRip check is skipped.")],
            [NSGridCell.emptyContentView, eject],
            [heading("Identify by Sound"), NSGridCell.emptyContentView],
            [NSTextField(labelWithString: "AcoustID key:"), NSStackView(views: [keyField, getKey])],
            [NSGridCell.emptyContentView, note("AcoustID identifies songs from their audio. Register a free “application” at acoustid.org (sign in, then New Application) and paste its API key here.")],
            [NSGridCell.emptyContentView, toolStatus],
            [heading("Playback"), NSGridCell.emptyContentView],
            [NSTextField(labelWithString: "Crossfade songs:"), crossfade],
            [NSGridCell.emptyContentView, note("Not used between songs of the same album that play gapless, or for audiobooks.")],
            [NSGridCell.emptyContentView, soundCheck],
            [NSGridCell.emptyContentView, note("Plays songs at a similar volume. Glir measures each song's loudness when it is added, and in the background for songs added earlier.")],
            [heading("Desktop"), NSGridCell.emptyContentView],
            [NSGridCell.emptyContentView, songNotes],
            [NSGridCell.emptyContentView, notifyStatus],
            [NSGridCell.emptyContentView, menuBar],
            [NSGridCell.emptyContentView, note("The menu-bar item shows the current song and has Play/Pause, Next and Previous.")],
            [heading("Library"), NSGridCell.emptyContentView],
            [NSGridCell.emptyContentView, autoAdd],
            [NSGridCell.emptyContentView, note("Songs dropped in \(LibraryPaths.autoAddFolder.path) are added and removed from the folder. Anything that can't be added is moved to its “Not Added” folder.")],
            [NSGridCell.emptyContentView, writeXML],
            [NSGridCell.emptyContentView, note("Writes “Glir Library.xml” (songs and playlists) in your Glir folder, a few seconds after each change, for apps that read iTunes libraries.")],
            [heading("Audiobooks on devices"), NSGridCell.emptyContentView],
            [NSTextField(labelWithString: "Convert to:"), abKbps],
            [NSGridCell.emptyContentView, abCombine],
            [NSGridCell.emptyContentView, abCover],
            [NSGridCell.emptyContentView, abJunk],
            [NSGridCell.emptyContentView, note("Audiobooks always go on a device as M4A with chapters. AAC in M4B/M4A is copied as it is; MP3, FLAC and the rest are converted at this rate (kept in the Sync Cache). Copy-protected (DRM) books are never imported or synced.")],
        ])
        grid.rowSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        for r in [0, 3, 9, 13, 18, 23, 28] { grid.row(at: r).topPadding = r == 0 ? 0 : 10; grid.cell(atColumnIndex: 0, rowIndex: r).xPlacement = .leading }
        for r in [2, 7, 11, 15, 17, 20, 22, 25, 27, 33] { grid.cell(atColumnIndex: 1, rowIndex: r).contentView?.widthAnchor.constraint(equalToConstant: 360).isActive = true }
        grid.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView()
        root.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            grid.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -20),
            grid.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor, constant: -20),
        ])
        let tabs = NSTabView()
        let general = NSTabViewItem(identifier: "general"); general.label = "General"; general.view = root
        let share = NSTabViewItem(identifier: "sharing"); share.label = "Sharing"
        sharing.store = store
        share.view = sharing.build()
        let lookupTab = NSTabViewItem(identifier: "lookup"); lookupTab.label = "Lookup"
        lookupTab.view = lookup.build()
        libraryPane.store = store
        libraryPane.window = window
        let libraryTab = NSTabViewItem(identifier: "library"); libraryTab.label = "Library"
        libraryTab.view = libraryPane.build()
        tabs.addTabViewItem(general); tabs.addTabViewItem(libraryTab); tabs.addTabViewItem(share); tabs.addTabViewItem(lookupTab)
        let wanted = ProcessInfo.processInfo.environment["GLIR_SETTINGS_TAB"]
        if wanted == "library" || ProcessInfo.processInfo.environment["GLIR_DEMO_SETTINGS_LIBRARY"] == "1" { tabs.selectTabViewItem(libraryTab) }
        if ProcessInfo.processInfo.environment["GLIR_SETTINGS_TAB"] == "lookup" { tabs.selectTabViewItem(lookupTab) }
        window!.contentView = tabs
        if ProcessInfo.processInfo.environment["GLIR_SETTINGS_TAB"] == "sharing" { tabs.selectTabViewItem(share) }
        load()
    }

    private func load() {
        encoder.selectItem(at: EncoderSetting.allCases.firstIndex(of: Prefs.encoder) ?? 0)
        cdAction.selectItem(at: Prefs.CDAction.allCases.firstIndex(of: Prefs.cdAction) ?? 1)
        eject.state = Prefs.ejectAfterImport ? .on : .off
        secure.state = Prefs.secureRip ? .on : .off
        accurate.state = Prefs.accurateRip ? .on : .off
        keyField.stringValue = Prefs.acoustIDKey
        crossfade.selectItem(at: Prefs.crossfadeSeconds)
        soundCheck.state = Prefs.soundCheck ? .on : .off
        autoAdd.state = Prefs.autoAddEnabled ? .on : .off
        writeXML.state = Prefs.writeLibraryXML ? .on : .off
        songNotes.state = Prefs.songNotifications ? .on : .off
        menuBar.state = Prefs.menuBarItem ? .on : .off
        let ab = AudiobookOptions.defaults
        abKbps.selectItem(at: AudiobookOptions.kbpsChoices.firstIndex(of: ab.kbps) ?? 0)
        abCombine.state = ab.combine ? .on : .off
        abCover.state = ab.cover ? .on : .off
        abJunk.state = ab.cleanJunk ? .on : .off
        notifyStatus.stringValue = ""
        let fp = Fingerprinter.fpcalc
        toolStatus.stringValue = fp == nil ? "⚠️ fpcalc (Chromaprint) not found — identifying by sound is unavailable."
                                           : "✓ fpcalc found (\(fp!.path.contains(".app/") ? "bundled with Glir" : fp!.path))."
        toolStatus.textColor = fp == nil ? .systemOrange : .secondaryLabelColor
    }

    override func showWindow(_ sender: Any?) {
        load()
        sharing.load()
        lookup.load()
        libraryPane.load()
        if window?.isVisible != true { window?.center() }
        super.showWindow(sender)
    }

    @objc private func save() {
        Prefs.encoder = EncoderSetting.allCases[max(0, encoder.indexOfSelectedItem)]
        Prefs.cdAction = Prefs.CDAction.allCases[max(0, cdAction.indexOfSelectedItem)]
        Prefs.ejectAfterImport = eject.state == .on
        Prefs.secureRip = secure.state == .on
        Prefs.accurateRip = accurate.state == .on
        Prefs.acoustIDKey = keyField.stringValue
        Prefs.crossfadeSeconds = max(0, crossfade.indexOfSelectedItem)
        if Prefs.autoAddEnabled != (autoAdd.state == .on) || Prefs.writeLibraryXML != (writeXML.state == .on) {
            Prefs.autoAddEnabled = autoAdd.state == .on
            Prefs.writeLibraryXML = writeXML.state == .on
            NotificationCenter.default.post(name: .housekeepingSettingsChanged, object: nil)
        }
        if Prefs.soundCheck != (soundCheck.state == .on) {
            Prefs.soundCheck = soundCheck.state == .on
            NotificationCenter.default.post(name: .soundSettingsChanged, object: nil)
        }
    }

    @objc private func saveAudiobooks() {
        let d = UserDefaults.standard
        d.set(AudiobookOptions.kbpsChoices[max(0, abKbps.indexOfSelectedItem)], forKey: "audiobookKbps")
        d.set(abCombine.state == .on, forKey: "audiobookCombine")
        d.set(abCover.state == .on, forKey: "audiobookCover")
        d.set(abJunk.state == .on, forKey: "cleanJunk")
    }

    @objc private func notesToggled() {
        guard songNotes.state == .on else {
            Prefs.songNotifications = false
            notifyStatus.stringValue = ""
            return
        }
        Prefs.songNotifications = true
        SongNotifier.requestAccess { [weak self] granted, why in
            guard let self else { return }
            if !granted { Prefs.songNotifications = false; self.songNotes.state = .off }
            self.notifyStatus.stringValue = why ?? ""
        }
    }

    @objc private func menuBarToggled() {
        Prefs.menuBarItem = menuBar.state == .on
        NotificationCenter.default.post(name: .extrasSettingsChanged, object: nil)
    }

    func controlTextDidChange(_ obj: Notification) { save() }

    @objc private func openKeyPage() {
        NSWorkspace.shared.open(URL(string: "https://acoustid.org/new-application")!)
    }
}

/// Settings ▸ Sharing: library sharing on the local network, and the web remote.
@MainActor
final class SharingSettingsPane: NSObject, NSTextFieldDelegate {
    var store: LibraryStore!
    private let enable = NSButton(checkboxWithTitle: "Share my library on my local network", target: nil, action: nil)
    private let nameField = NSTextField(string: "")
    private let passField = NSTextField(string: "")
    private let scopeAll = NSButton(radioButtonWithTitle: "Entire library", target: nil, action: nil)
    private let scopeSome = NSButton(radioButtonWithTitle: "Selected playlists:", target: nil, action: nil)
    private let listStack = NSStackView()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let remote = NSButton(checkboxWithTitle: "Allow remote control from web page", target: nil, action: nil)
    private let urlLabel = NSTextField(wrappingLabelWithString: "")
    private let qr = NSImageView()
    private var boxes: [NSButton] = []

    private func note(_ s: String) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: s)
        l.font = .systemFont(ofSize: 11); l.textColor = .secondaryLabelColor
        return l
    }
    private func heading(_ s: String) -> NSTextField {
        let l = NSTextField(labelWithString: s); l.font = .boldSystemFont(ofSize: 12); return l
    }

    func build() -> NSView {
        enable.target = self; enable.action = #selector(changed)
        remote.target = self; remote.action = #selector(remoteToggled)
        scopeAll.target = self; scopeAll.action = #selector(changed)
        scopeSome.target = self; scopeSome.action = #selector(changed)
        for f in [nameField, passField] {
            f.delegate = self
            f.widthAnchor.constraint(equalToConstant: 260).isActive = true
        }
        passField.placeholderString = "No password"
        status.font = .systemFont(ofSize: 11)
        urlLabel.isSelectable = true
        urlLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        qr.imageScaling = .scaleProportionallyUpOrDown
        qr.widthAnchor.constraint(equalToConstant: 140).isActive = true
        qr.heightAnchor.constraint(equalToConstant: 140).isActive = true
        listStack.orientation = .vertical; listStack.alignment = .leading; listStack.spacing = 2
        let scroll = NSScrollView()
        scroll.documentView = listStack
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.heightAnchor.constraint(equalToConstant: 110).isActive = true
        scroll.widthAnchor.constraint(equalToConstant: 300).isActive = true
        listStack.translatesAutoresizingMaskIntoConstraints = false

        let grid = NSGridView(views: [
            [heading("Library Sharing"), NSGridCell.emptyContentView],
            [NSGridCell.emptyContentView, enable],
            [NSGridCell.emptyContentView, note("Other copies of Glir on this network can browse and play your library, and copy songs from it. Nothing is shared until you turn this on, and only on your local network (never the internet).")],
            [NSTextField(labelWithString: "Shared name:"), nameField],
            [NSTextField(labelWithString: "Password:"), passField],
            [NSGridCell.emptyContentView, note("Optional for sharing. Anyone who knows it can listen to the shared songs; leave it empty to share without a password.")],
            [NSTextField(labelWithString: "Share:"), scopeAll],
            [NSGridCell.emptyContentView, scopeSome],
            [NSGridCell.emptyContentView, scroll],
            [NSGridCell.emptyContentView, status],
            [heading("Web Remote"), NSGridCell.emptyContentView],
            [NSGridCell.emptyContentView, remote],
            [NSGridCell.emptyContentView, note("Control playback from a phone or tablet on the same network: play/pause, next/previous, volume, search, Up Next. Requires a password (a PIN is made for you if the password is empty). Off by default.")],
            [NSGridCell.emptyContentView, urlLabel],
            [NSGridCell.emptyContentView, qr],
            [NSGridCell.emptyContentView, note("The first time sharing starts, macOS may ask whether Glir may accept incoming network connections. Choose Allow so other Macs can reach it.")],
        ])
        grid.rowSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        for r in [0, 10] { grid.cell(atColumnIndex: 0, rowIndex: r).xPlacement = .leading; grid.row(at: r).topPadding = r == 0 ? 0 : 12 }
        for r in [2, 5, 12, 15] { grid.cell(atColumnIndex: 1, rowIndex: r).contentView?.widthAnchor.constraint(equalToConstant: 360).isActive = true }
        grid.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView()
        root.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            grid.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -20),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(refreshStatus), name: .sharingChanged, object: nil)
        load()
        return root
    }

    func load() {
        enable.state = SharePrefs.enabled ? .on : .off
        nameField.stringValue = SharePrefs.name
        passField.stringValue = SharePrefs.password
        scopeAll.state = SharePrefs.wholeLibrary ? .on : .off
        scopeSome.state = SharePrefs.wholeLibrary ? .off : .on
        remote.state = SharePrefs.remoteEnabled ? .on : .off
        listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        boxes = []
        let chosen = SharePrefs.playlistIDs
        for p in store.playlists where !p.isFolder {
            let b = NSButton(checkboxWithTitle: p.name, target: self, action: #selector(changed))
            b.tag = Int(p.id!)
            b.state = chosen.contains(p.id!) ? .on : .off
            b.font = .systemFont(ofSize: 11)
            boxes.append(b); listStack.addArrangedSubview(b)
        }
        if boxes.isEmpty { listStack.addArrangedSubview(note("No playlists yet.")) }
        refreshStatus()
    }

    @objc private func changed() {
        SharePrefs.enabled = enable.state == .on
        SharePrefs.name = nameField.stringValue.trimmingCharacters(in: .whitespaces)
        SharePrefs.password = passField.stringValue
        SharePrefs.wholeLibrary = scopeAll.state == .on
        scopeSome.state = scopeAll.state == .on ? .off : .on
        SharePrefs.playlistIDs = Set(boxes.filter { $0.state == .on }.map { Int64($0.tag) })
        boxes.forEach { $0.isEnabled = scopeAll.state != .on }
        if SharePrefs.password.isEmpty, SharePrefs.remoteEnabled { SharePrefs.remoteEnabled = false; remote.state = .off }
        store.sharing.apply()
        refreshStatus()
    }

    @objc private func remoteToggled() {
        if remote.state == .on, passField.stringValue.isEmpty {
            passField.stringValue = ShareAuth.generatePIN()   // the remote is never open
        }
        SharePrefs.remoteEnabled = remote.state == .on
        changed()
    }

    func controlTextDidChange(_ obj: Notification) { changed() }

    @objc private func refreshStatus() {
        let m = store.sharing
        status.stringValue = m.statusText
        status.textColor = SharePrefs.enabled ? .labelColor : .secondaryLabelColor
        boxes.forEach { $0.isEnabled = scopeAll.state != .on }
        if let u = m.remoteURL {
            urlLabel.stringValue = "\(u.absoluteString)\nPIN / password: \(SharePrefs.password)"
            qr.image = m.remoteURLWithPIN.flatMap { Self.qrImage($0.absoluteString) }
        } else {
            urlLabel.stringValue = SharePrefs.remoteEnabled ? "Turn on sharing to get the address." : "The address and QR code appear here when the remote is on."
            qr.image = nil
        }
    }

    static func qrImage(_ s: String) -> NSImage? {
        guard let f = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        f.setValue(Data(s.utf8), forKey: "inputMessage")
        f.setValue("M", forKey: "inputCorrectionLevel")
        guard let out = f.outputImage else { return nil }
        let scaled = out.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let rep = NSCIImageRep(ciImage: scaled)
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        return img
    }
}


/// Settings ▸ Lookup: the optional Hardcover key. It lives only in the macOS Keychain; the field is never
/// pre-filled, so the key can't be read back out of the window.
@MainActor
final class LookupSettingsPane: NSObject {
    private let keyField = NSSecureTextField(string: "")
    private let saveButton = NSButton(title: "Save", target: nil, action: nil)
    private let removeButton = NSButton(title: "Remove", target: nil, action: nil)
    private let status = NSTextField(labelWithString: "")

    private func note(_ s: String) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: s)
        l.font = .systemFont(ofSize: 11); l.textColor = .secondaryLabelColor
        return l
    }

    func build() -> NSView {
        keyField.placeholderString = "Paste your Hardcover API key"
        keyField.widthAnchor.constraint(equalToConstant: 320).isActive = true
        saveButton.target = self; saveButton.action = #selector(save)
        removeButton.target = self; removeButton.action = #selector(remove)
        status.font = .systemFont(ofSize: 11)
        let heading = NSTextField(labelWithString: "Audiobook Lookup"); heading.font = .boldSystemFont(ofSize: 12)
        let hc = NSTextField(labelWithString: "Hardcover key:")
        let buttons = NSStackView(views: [saveButton, removeButton, status]); buttons.spacing = 10
        let grid = NSGridView(views: [
            [heading, NSGridCell.emptyContentView],
            [NSGridCell.emptyContentView, note("Look Up Audiobook searches Audible (via Audnexus) and Open Library with no setup. Hardcover is added when you save a key below (hardcover.app ▸ Account ▸ API). Nothing is sent until you click Look Up.")],
            [hc, keyField],
            [NSGridCell.emptyContentView, buttons],
            [NSGridCell.emptyContentView, note("The key is stored only in your macOS Keychain. It is not saved in Glir's settings, library, backups or exports, and it is never shown here again. You can paste it with or without the leading “Bearer”.")],
        ])
        grid.rowSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.cell(atColumnIndex: 0, rowIndex: 0).xPlacement = .leading
        grid.cell(atColumnIndex: 1, rowIndex: 1).contentView?.widthAnchor.constraint(equalToConstant: 420).isActive = true
        grid.cell(atColumnIndex: 1, rowIndex: 4).contentView?.widthAnchor.constraint(equalToConstant: 420).isActive = true
        grid.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView()
        root.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            grid.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -20),
        ])
        load()
        return root
    }

    func load() {
        keyField.stringValue = ""
        refresh()
    }

    private func refresh() {
        let has = Secrets.store.get(SecretKeys.hardcover).map { !HardcoverKey.normalize($0).isEmpty } ?? false
        status.stringValue = has ? "Key saved" : "No key"
        status.textColor = has ? .systemGreen : .secondaryLabelColor
        removeButton.isEnabled = has
    }

    @objc private func save() {
        let k = HardcoverKey.normalize(keyField.stringValue)
        guard !k.isEmpty else { NSSound.beep(); return }
        Secrets.store.set(k, for: SecretKeys.hardcover)
        keyField.stringValue = ""
        refresh()
    }

    @objc private func remove() {
        Secrets.store.set(nil, for: SecretKeys.hardcover)
        keyField.stringValue = ""
        refresh()
    }
}
