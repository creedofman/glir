import AppKit
import GlirCore
import UniformTypeIdentifiers

/// iTunes-style Get Info: edits one song, or several at once (only the fields you touch are changed).
@MainActor
final class InfoWindowController: NSWindowController, NSTextFieldDelegate, NSComboBoxDelegate, NSWindowDelegate {
    private let store: LibraryStore
    /// Returns the neighbouring track (delta -1/+1) in the current list, selecting it there.
    var navigate: ((Int64, Int) -> Track?)?
    private var tracks: [Track] = []
    private var dirty = Set<String>()
    private var artworkChange: TrackEdit.ArtworkChange = .keep
    private var isMulti: Bool { tracks.count > 1 }

    private let header = NSTextField(labelWithString: "")
    private let headerSub = NSTextField(labelWithString: "")
    private var fields: [String: NSTextField] = [:]
    private let genre = NSComboBox()
    private let kind = NSPopUpButton()
    private let compilation = NSButton(checkboxWithTitle: "Part of a compilation", target: nil, action: nil)
    private let checked = NSButton(checkboxWithTitle: "Checked (plays and syncs)", target: nil, action: nil)
    private let rating = NSLevelIndicator()
    private let volumeSlider = NSSlider(value: 0, minValue: -100, maxValue: 100, target: nil, action: nil)
    private let volumeLabel = NSTextField(labelWithString: "0%")
    private let eqPopup = NSPopUpButton()
    private let skipShuffle = NSButton(checkboxWithTitle: "Skip when shuffling", target: nil, action: nil)
    private let remember = NSButton(checkboxWithTitle: "Remember playback position", target: nil, action: nil)
    private let artwork = ArtworkWell()
    private let artNote = NSTextField(labelWithString: "")
    private let summary = NSTextField(wrappingLabelWithString: "")
    private let prevButton = NSButton(title: "Previous", target: nil, action: nil)
    private let nextButton = NSButton(title: "Next", target: nil, action: nil)

    init(store: LibraryStore) {
        self.store = store
        let w = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 720, height: 620),
                        styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
        w.isFloatingPanel = false
        w.hidesOnDeactivate = false
        w.appearance = NSAppearance(named: .aqua)
        super.init(window: w)
        w.delegate = self
        build()
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Layout

    private func field(_ key: String, width: CGFloat? = nil) -> NSTextField {
        let f = NSTextField(string: "")
        f.delegate = self
        f.identifier = .init(key)
        f.font = .systemFont(ofSize: 12)
        f.translatesAutoresizingMaskIntoConstraints = false
        if let width { f.widthAnchor.constraint(equalToConstant: width).isActive = true }
        fields[key] = f
        return f
    }

    private func label(_ s: String) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = .systemFont(ofSize: 12)
        l.alignment = .right
        return l
    }

    private func build() {
        let root = NSView()
        window!.contentView = root

        header.font = .boldSystemFont(ofSize: 15)
        header.lineBreakMode = .byTruncatingTail
        headerSub.font = .systemFont(ofSize: 12)
        headerSub.textColor = .secondaryLabelColor
        headerSub.lineBreakMode = .byTruncatingTail

        let num = { (k: String) in self.field(k, width: 44) }
        let of = { NSTextField(labelWithString: "of") }
        genre.delegate = self
        genre.completes = true
        genre.font = .systemFont(ofSize: 12)
        genre.identifier = .init("genre")
        compilation.target = self
        compilation.action = #selector(checkboxChanged(_:))
        checked.target = self
        checked.action = #selector(checkboxChanged(_:))
        rating.levelIndicatorStyle = .rating
        rating.minValue = 0
        rating.maxValue = 5
        rating.isEditable = true
        rating.target = self
        rating.action = #selector(ratingChanged)

        kind.addItems(withTitles: ["Music", "Audiobook"])
        kind.font = .systemFont(ofSize: 12)
        kind.target = self
        kind.action = #selector(kindChanged)
        volumeSlider.target = self
        volumeSlider.action = #selector(volumeMoved)
        volumeSlider.controlSize = .small
        volumeSlider.numberOfTickMarks = 3
        volumeSlider.widthAnchor.constraint(equalToConstant: 170).isActive = true
        volumeLabel.font = .systemFont(ofSize: 11)
        volumeLabel.widthAnchor.constraint(equalToConstant: 50).isActive = true
        let volumeRow = NSStackView(views: [volumeSlider, volumeLabel])
        eqPopup.addItems(withTitles: ["None"] + Equalizer.presetNames)
        eqPopup.font = .systemFont(ofSize: 12)
        eqPopup.target = self
        eqPopup.action = #selector(eqChanged)
        skipShuffle.target = self; skipShuffle.action = #selector(checkboxChanged(_:))
        remember.target = self; remember.action = #selector(checkboxChanged(_:))
        let timeRow = NSStackView(views: [field("start", width: 70), label("Stop Time"), field("stop", width: 70)])
        timeRow.spacing = 8
        let optionsHeader = NSTextField(labelWithString: "Options")
        optionsHeader.font = .boldSystemFont(ofSize: 12)
        let trackRow = NSStackView(views: [num("trackNumber"), of(), num("trackCount")])
        let discRow = NSStackView(views: [num("discNumber"), of(), num("discCount")])
        let grid = NSGridView(views: [
            [label("Name"), field("title")],
            [label("Artist"), field("artist")],
            [label("Album Artist"), field("albumArtist")],
            [label("Album"), field("album")],
            [label("Composer"), field("composer")],
            [label("Genre"), genre],
            [label("Year"), field("year", width: 60)],
            [label("Track"), trackRow],
            [label("Disc"), discRow],
            [label("Comment"), field("comment")],
            [label("Kind"), kind],
            [label("My Rating"), rating],
            [NSGridCell.emptyContentView, compilation],
            [NSGridCell.emptyContentView, checked],
            [NSGridCell.emptyContentView, optionsHeader],
            [label("Volume Adjust"), volumeRow],
            [label("Equalizer"), eqPopup],
            [label("Start Time"), timeRow],
            [NSGridCell.emptyContentView, skipShuffle],
            [NSGridCell.emptyContentView, remember],
        ])
        grid.rowSpacing = 7
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        for k in ["title", "artist", "albumArtist", "album", "composer", "comment"] {
            fields[k]!.widthAnchor.constraint(greaterThanOrEqualToConstant: 330).isActive = true
        }
        genre.widthAnchor.constraint(equalToConstant: 200).isActive = true

        artwork.onChange = { [weak self] data in
            guard let self else { return }
            self.artworkChange = data.map { .set($0) } ?? .remove
            self.artNote.stringValue = data == nil ? "Artwork will be removed" : "New artwork"
        }
        artwork.translatesAutoresizingMaskIntoConstraints = false
        artNote.font = .systemFont(ofSize: 11)
        artNote.textColor = .secondaryLabelColor
        artNote.alignment = .center
        let choose = NSButton(title: "Choose…", target: self, action: #selector(chooseArtwork))
        let remove = NSButton(title: "Remove", target: self, action: #selector(removeArtwork))
        let artButtons = NSStackView(views: [choose, remove])
        let artColumn = NSStackView(views: [artwork, artNote, artButtons])
        artColumn.orientation = .vertical
        artColumn.spacing = 8
        let artHint = NSTextField(wrappingLabelWithString: "Drag an image here, paste one, or click Choose.")
        artHint.font = .systemFont(ofSize: 10)
        artHint.textColor = .tertiaryLabelColor
        artHint.alignment = .center
        artColumn.addArrangedSubview(artHint)
        artHint.widthAnchor.constraint(equalToConstant: 200).isActive = true

        summary.font = .systemFont(ofSize: 11)
        summary.textColor = .secondaryLabelColor

        prevButton.target = self; prevButton.action = #selector(previous)
        nextButton.target = self; nextButton.action = #selector(next)
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel))
        cancel.keyEquivalent = "\u{1b}"
        let ok = NSButton(title: "OK", target: self, action: #selector(ok))
        ok.keyEquivalent = "\r"
        let buttons = NSStackView(views: [prevButton, nextButton, NSView(), cancel, ok])

        for v in [header, headerSub, grid, artColumn, summary, buttons] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            headerSub.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 2),
            headerSub.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            headerSub.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            grid.topAnchor.constraint(equalTo: headerSub.bottomAnchor, constant: 16),
            grid.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            artColumn.topAnchor.constraint(equalTo: grid.topAnchor),
            artColumn.leadingAnchor.constraint(equalTo: grid.trailingAnchor, constant: 20),
            artColumn.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            artwork.widthAnchor.constraint(equalToConstant: 200),
            artwork.heightAnchor.constraint(equalToConstant: 200),
            summary.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 14),
            summary.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            summary.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            buttons.topAnchor.constraint(greaterThanOrEqualTo: summary.bottomAnchor, constant: 14),
            buttons.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            buttons.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            buttons.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
        ])
    }

    // MARK: Loading

    func show(_ list: [Track]) {
        guard !list.isEmpty else { return }
        tracks = list
        dirty = []
        artworkChange = .keep
        artNote.stringValue = ""
        let f = ByteCountFormatter()

        func common<T: Equatable>(_ kp: KeyPath<Track, T>) -> T? {
            let first = list[0][keyPath: kp]
            return list.allSatisfy { $0[keyPath: kp] == first } ? first : nil
        }
        func set(_ key: String, _ value: String?) {
            let tf = fields[key]!
            tf.stringValue = value ?? ""
            tf.placeholderString = value == nil ? "Mixed" : nil
        }
        func num(_ v: Int??) -> String? {
            switch v { case .none: return nil; case .some(.none): return ""; case .some(.some(let n)): return String(n) }
        }
        set("title", common(\.title))
        set("artist", common(\.artist))
        set("albumArtist", common(\.albumArtist))
        set("album", common(\.album))
        set("composer", common(\.composer))
        set("comment", common(\.comment))
        set("year", num(common(\.year)))
        set("trackNumber", num(common(\.trackNumber)))
        set("trackCount", num(common(\.trackCount)))
        set("discNumber", num(common(\.discNumber)))
        set("discCount", num(common(\.discCount)))
        fields["title"]!.isEnabled = !isMulti
        fields["trackNumber"]!.isEnabled = !isMulti

        let genres = Set(store.tracks.map(\.genre).filter { !$0.isEmpty } + Genres.v1).sorted()
        genre.removeAllItems()
        genre.addItems(withObjectValues: genres)
        let g = common(\.genre)
        genre.stringValue = g ?? ""
        genre.placeholderString = g == nil ? "Mixed" : nil

        compilation.allowsMixedState = true
        compilation.state = common(\.compilation).map { $0 ? .on : .off } ?? .mixed
        checked.allowsMixedState = true
        checked.state = common(\.enabled).map { $0 ? .on : .off } ?? .mixed
        rating.doubleValue = Double((common(\.rating) ?? 0) / 20)
        let vol = common(\.volumeAdjustment)
        volumeSlider.doubleValue = Double(vol ?? 0)
        volumeLabel.stringValue = vol.map { String(format: "%+d%%", $0) } ?? "Mixed"
        if eqPopup.itemTitles.count > Equalizer.presets.count + 1 { eqPopup.removeItem(at: eqPopup.itemTitles.count - 1) }
        if let e = common(\.eqPreset) { eqPopup.selectItem(withTitle: e.isEmpty ? "None" : e) } else { eqPopup.addItem(withTitle: "Mixed"); eqPopup.selectItem(withTitle: "Mixed") }
        func optTime(_ v: Double??) -> String? { v.map { PlaybackOptions.formatTime($0) } }
        set("start", optTime(common(\.startTime)))
        set("stop", optTime(common(\.stopTime)))
        fields["start"]!.placeholderString = common(\.startTime) == nil ? "Mixed" : "0:00"
        fields["stop"]!.placeholderString = common(\.stopTime) == nil ? "Mixed" : "end"
        skipShuffle.allowsMixedState = true
        skipShuffle.state = common(\.skipWhenShuffling).map { $0 ? .on : .off } ?? .mixed
        remember.allowsMixedState = true
        remember.state = common(\.rememberPosition).map { $0 ? .on : .off } ?? .mixed
        if kind.itemTitles.count == 3 { kind.removeItem(at: 2) }
        switch common(\.mediaKind) {
        case MediaKind.audiobook?: kind.selectItem(at: 1)
        case MediaKind.music?: kind.selectItem(at: 0)
        default: kind.addItem(withTitle: "Mixed"); kind.selectItem(at: 2)
        }

        // artwork: show the first file's art; for several songs only if they're all one album
        let sameAlbum = common(\.album) != nil
        artwork.data = (isMulti && !sameAlbum) ? nil : ArtworkReader.artwork(store.url(for: list[0]))
        if isMulti && !sameAlbum { artNote.stringValue = "Mixed — adding art applies it to all \(list.count) songs" }

        if isMulti {
            header.stringValue = "\(list.count) songs"
            headerSub.stringValue = "Only the fields you change will be updated."
            window?.title = "Multiple Item Information"
            let secs = list.reduce(0) { $0 + $1.duration }
            summary.stringValue = "\(LCDView.format(secs)) total · \(f.string(fromByteCount: list.reduce(0) { $0 + $1.fileSize }))"
        } else {
            let t = list[0]
            header.stringValue = t.title
            headerSub.stringValue = [t.artist, t.album].filter { !$0.isEmpty }.joined(separator: " — ")
            window?.title = t.title
            let df = DateFormatter(); df.dateStyle = .medium; df.timeStyle = .short
            var lines = ["MP3 audio · \(t.bitrate) kbps · \(LCDView.format(t.duration)) · \(f.string(fromByteCount: t.fileSize))",
                         "Added \(df.string(from: t.dateAdded)) · Played \(t.playCount) time\(t.playCount == 1 ? "" : "s")"
                            + (t.lastPlayed.map { ", last \(df.string(from: $0))" } ?? "")]
            lines.append(store.url(for: t).path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
            summary.stringValue = lines.joined(separator: "\n")
        }
        prevButton.isHidden = isMulti
        nextButton.isHidden = isMulti
        if window?.isVisible != true { window?.center() }
        showWindow(nil)
        window?.makeFirstResponder(isMulti ? fields["artist"] : fields["title"])
    }

    // MARK: Change tracking

    func controlTextDidChange(_ obj: Notification) {
        if let id = (obj.object as? NSView)?.identifier?.rawValue { dirty.insert(id) }
    }
    func comboBoxSelectionDidChange(_ notification: Notification) { dirty.insert("genre") }

    @objc private func checkboxChanged(_ b: NSButton) {
        b.allowsMixedState = false
        if b.state == .mixed { b.state = .on }
        dirty.insert(b === compilation ? "compilation" : b === skipShuffle ? "skipShuffle" : b === remember ? "remember" : "enabled")
    }
    @objc private func volumeMoved() {
        volumeLabel.stringValue = String(format: "%+d%%", Int(volumeSlider.doubleValue.rounded()))
        dirty.insert("volume")
    }
    @objc private func eqChanged() { if eqPopup.titleOfSelectedItem != "Mixed" { dirty.insert("eq") } }
    @objc private func ratingChanged() { dirty.insert("rating") }

    @objc private func chooseArtwork() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image]
        p.beginSheetModal(for: window!) { [weak self] r in
            MainActor.assumeIsolated {
                guard r == .OK, let u = p.url, let d = try? Data(contentsOf: u) else { return }
                self?.artwork.setFromUser(d)
            }
        }
    }
    @objc private func removeArtwork() { artwork.setFromUser(nil) }
    @objc private func kindChanged() { if kind.indexOfSelectedItem < 2 { dirty.insert("kind") } }

    private func buildEdit() -> TrackEdit {
        var e = TrackEdit()
        func text(_ k: String) -> String? {
            guard dirty.contains(k) else { return nil }
            return fields[k]!.stringValue.trimmingCharacters(in: .whitespaces)
        }
        func number(_ k: String) -> Int?? {
            guard let s = text(k) else { return nil }
            if s.isEmpty { return .some(nil) }
            return Int(s).map { .some($0) }
        }
        e.title = text("title")
        e.artist = text("artist")
        e.albumArtist = text("albumArtist")
        e.album = text("album")
        e.composer = text("composer")
        e.comment = text("comment")
        if dirty.contains("genre") { e.genre = genre.stringValue.trimmingCharacters(in: .whitespaces) }
        if dirty.contains("kind") { e.mediaKind = kind.indexOfSelectedItem == 1 ? MediaKind.audiobook : MediaKind.music }
        e.year = number("year")
        e.trackNumber = number("trackNumber")
        e.trackCount = number("trackCount")
        e.discNumber = number("discNumber")
        e.discCount = number("discCount")
        if dirty.contains("compilation") { e.compilation = compilation.state == .on }
        if dirty.contains("enabled") { e.enabled = checked.state == .on }
        if dirty.contains("volume") { e.volumeAdjustment = Int(volumeSlider.doubleValue.rounded()) }
        if dirty.contains("eq"), let t = eqPopup.titleOfSelectedItem { e.eqPreset = t == "None" ? "" : t }
        if dirty.contains("start") { e.startTime = .some(PlaybackOptions.parseTime(fields["start"]!.stringValue)) }
        if dirty.contains("stop") { e.stopTime = .some(PlaybackOptions.parseTime(fields["stop"]!.stringValue)) }
        if dirty.contains("skipShuffle") { e.skipWhenShuffling = skipShuffle.state == .on }
        if dirty.contains("remember") { e.rememberPosition = remember.state == .on }
        if dirty.contains("rating") { e.rating = Int(rating.doubleValue.rounded()) * 20 }
        e.artwork = artworkChange
        if isMulti { e.title = nil; e.trackNumber = nil }
        return e
    }

    /// Commits pending edits. Returns false if nothing needed saving.
    @discardableResult
    private func commit() -> Bool {
        window?.makeFirstResponder(nil)   // end editing so the last keystrokes count
        let e = buildEdit()
        guard !e.isEmpty else { return false }
        store.applyEdit(e, to: tracks)
        dirty = []
        artworkChange = .keep
        return true
    }

    // MARK: Buttons

    @objc private func ok() { commit(); close() }
    @objc private func cancel() { close() }

    @objc private func previous() { step(-1) }
    @objc private func next() { step(1) }

    private func step(_ delta: Int) {
        guard let id = tracks.first?.id else { return }
        commit()
        if let t = navigate?(id, delta) { show([store.tracksById[t.id ?? -1] ?? t]) }
    }
}

/// Editable artwork well that reports image data (re-encoded as JPEG, max 1200 px).
final class ArtworkWell: NSImageView {
    var onChange: ((Data?) -> Void)?
    var data: Data? {
        didSet {
            image = data.flatMap { NSImage(data: $0) }
            if image == nil { image = Self.placeholder }
        }
    }
    static let placeholder: NSImage? = {
        let img = NSImage(systemSymbolName: "music.note", accessibilityDescription: "No artwork")
        return img?.withSymbolConfiguration(.init(pointSize: 60, weight: .ultraLight))
    }()

    override init(frame: NSRect) {
        super.init(frame: frame)
        isEditable = true
        allowsCutCopyPaste = true
        imageFrameStyle = .grayBezel
        imageScaling = .scaleProportionallyUpOrDown
        target = self
        action = #selector(changed)
        image = Self.placeholder
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Called when the user drops/pastes/deletes in the well.
    @objc private func changed() {
        guard let img = image, img !== Self.placeholder,
              let tiff = img.tiffRepresentation else { setFromUser(nil); return }
        setFromUser(tiff)
    }

    func setFromUser(_ raw: Data?) {
        let jpeg = raw.flatMap { ArtworkResizer.deviceJPEG($0, maxPixels: 1200) }
        data = jpeg
        onChange?(jpeg)
    }
}
