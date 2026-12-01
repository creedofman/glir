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
    private let notifyStatus = NSTextField(wrappingLabelWithString: "")
    private let toolStatus = NSTextField(wrappingLabelWithString: "")

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 800),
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
        ])
        grid.rowSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        for r in [0, 3, 9, 13, 18, 23] { grid.row(at: r).topPadding = r == 0 ? 0 : 10; grid.cell(atColumnIndex: 0, rowIndex: r).xPlacement = .leading }
        for r in [2, 7, 11, 15, 17, 20, 22, 25, 27] { grid.cell(atColumnIndex: 1, rowIndex: r).contentView?.widthAnchor.constraint(equalToConstant: 360).isActive = true }
        grid.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView()
        root.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            grid.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -20),
            grid.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor, constant: -20),
        ])
        window!.contentView = root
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
        notifyStatus.stringValue = ""
        let fp = Fingerprinter.fpcalc
        toolStatus.stringValue = fp == nil ? "⚠️ fpcalc (Chromaprint) not found — identifying by sound is unavailable."
                                           : "✓ fpcalc found (\(fp!.path.contains(".app/") ? "bundled with Glir" : fp!.path))."
        toolStatus.textColor = fp == nil ? .systemOrange : .secondaryLabelColor
    }

    override func showWindow(_ sender: Any?) {
        load()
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
