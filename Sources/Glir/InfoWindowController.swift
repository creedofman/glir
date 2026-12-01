import AppKit
import GlirCore
import UniformTypeIdentifiers

/// iTunes 12.1-style Get Info: Details, Artwork, Lyrics, Options, Sorting and File tabs.
/// Edits one song, or several at once (only the fields you touch are changed).
@MainActor
final class InfoWindowController: NSWindowController, NSTextFieldDelegate, NSComboBoxDelegate, NSTextViewDelegate, NSWindowDelegate {
    private let store: LibraryStore
    /// Returns the neighbouring track (delta -1/+1) in the current list, selecting it there.
    var navigate: ((Int64, Int) -> Track?)?
    var onLookUpBook: (([Track]) -> Void)?
    private let lookUpBookButton = NSButton(title: "Look Up Audiobook…", target: nil, action: nil)
    private var tracks: [Track] = []
    private var dirty = Set<String>()
    private var artworkChange: TrackEdit.ArtworkChange = .keep
    private var isMulti: Bool { tracks.count > 1 }

    private let header = NSTextField(labelWithString: "")
    private let headerSub = NSTextField(labelWithString: "")
    private let tabs = NSTabView()
    private var fields: [String: NSTextField] = [:]
    private let genre = NSComboBox()
    private let kind = NSPopUpButton()
    private let compilation = NSButton(checkboxWithTitle: "Part of a compilation", target: nil, action: nil)
    private let checked = NSButton(checkboxWithTitle: "Checked (plays and syncs)", target: nil, action: nil)
    private let rating = NSLevelIndicator()
    private let albumRatingView = StarRatingView()
    private var albumRatingRow: NSGridRow?
    private let volumeSlider = NSSlider(value: 0, minValue: -100, maxValue: 100, target: nil, action: nil)
    private let volumeLabel = NSTextField(labelWithString: "0%")
    private let eqPopup = NSPopUpButton()
    private let skipShuffle = NSButton(checkboxWithTitle: "Skip when shuffling", target: nil, action: nil)
    private let remember = NSButton(checkboxWithTitle: "Remember playback position", target: nil, action: nil)
    private let artwork = ArtworkWell()
    private let artNote = NSTextField(labelWithString: "")
    private let lyricsView = NSTextView()
    private let lyricsNote = NSTextField(labelWithString: "")
    private var fileValues: [String: NSTextField] = [:]
    private let showInFinderButton = NSButton(title: "Show in Finder", target: nil, action: nil)
    private let prevButton = NSButton(title: "Previous", target: nil, action: nil)
    private let nextButton = NSButton(title: "Next", target: nil, action: nil)
    private var loadingLyrics = false

    init(store: LibraryStore) {
        self.store = store
        let w = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 600, height: 700),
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

    private func styled(_ grid: NSGridView) -> NSGridView {
        grid.rowSpacing = 7
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.translatesAutoresizingMaskIntoConstraints = false
        return grid
    }

    /// Adds a tab whose content sits at the top-left with a standard margin.
    private func addTab(_ title: String, _ content: NSView, stretch: Bool = false) {
        let page = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(content)
        var cs = [content.topAnchor.constraint(equalTo: page.topAnchor, constant: 18),
                  content.leadingAnchor.constraint(equalTo: page.leadingAnchor, constant: 18)]
        if stretch {
            cs += [content.trailingAnchor.constraint(equalTo: page.trailingAnchor, constant: -18),
                   content.bottomAnchor.constraint(equalTo: page.bottomAnchor, constant: -18)]
        } else {
            cs.append(content.trailingAnchor.constraint(lessThanOrEqualTo: page.trailingAnchor, constant: -18))
        }
        NSLayoutConstraint.activate(cs)
        let item = NSTabViewItem(identifier: title)
        item.label = title
        item.view = page
        tabs.addTabViewItem(item)
    }

    private func build() {
        let root = NSView()
        window!.contentView = root

        header.font = .boldSystemFont(ofSize: 15)
        header.lineBreakMode = .byTruncatingTail
        headerSub.font = .systemFont(ofSize: 12)
        headerSub.textColor = .secondaryLabelColor
        headerSub.lineBreakMode = .byTruncatingTail

        // Details
        let num = { (k: String) in self.field(k, width: 50) }
        let of = { NSTextField(labelWithString: "of") }
        genre.delegate = self
        genre.completes = true
        genre.font = .systemFont(ofSize: 12)
        genre.identifier = .init("genre")
        compilation.target = self; compilation.action = #selector(checkboxChanged(_:))
        checked.target = self; checked.action = #selector(checkboxChanged(_:))
        rating.levelIndicatorStyle = .rating
        rating.minValue = 0
        rating.maxValue = 5
        rating.isEditable = true
        rating.target = self
        rating.action = #selector(ratingChanged)
        albumRatingView.onChange = { [weak self] _ in self?.dirty.insert("albumRating") }
        kind.addItems(withTitles: ["Music", "Audiobook"])
        kind.font = .systemFont(ofSize: 12)
        kind.target = self
        kind.action = #selector(kindChanged)
        let trackRow = NSStackView(views: [num("trackNumber"), of(), num("trackCount")])
        let discRow = NSStackView(views: [num("discNumber"), of(), num("discCount")])
        let details = styled(NSGridView(views: [
            [label("Name"), field("title")],
            [label("Artist"), field("artist")],
            [label("Album Artist"), field("albumArtist")],
            [label("Album"), field("album")],
            [label("Composer"), field("composer")],
            [label("Grouping"), field("grouping")],
            [label("Series"), field("series")],
            [label("Series Part"), field("seriesPart", width: 60)],
            [label("Narrator"), field("narrator")],
            [label("Genre"), genre],
            [label("Year"), field("year", width: 60)],
            [label("Track"), trackRow],
            [label("Disc"), discRow],
            [label("BPM"), field("bpm", width: 60)],
            [label("Comment"), field("comment")],
            [label("Kind"), kind],
            [label("My Rating"), rating],
            [label("Album Rating"), albumRatingView],
            [NSGridCell.emptyContentView, compilation],
            [NSGridCell.emptyContentView, checked],
        ]))
        albumRatingRow = details.row(at: 17)
        for k in ["title", "artist", "albumArtist", "album", "composer", "grouping", "series", "narrator", "comment"] {
            fields[k]!.widthAnchor.constraint(greaterThanOrEqualToConstant: 380).isActive = true
        }
        genre.widthAnchor.constraint(equalToConstant: 220).isActive = true
        addTab("Details", details)

        // Artwork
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
        let artHint = NSTextField(wrappingLabelWithString: "Drag an image here, paste one, or click Choose.")
        artHint.font = .systemFont(ofSize: 11)
        artHint.textColor = .tertiaryLabelColor
        artHint.alignment = .center
        let artColumn = NSStackView(views: [artwork, artNote, artButtons, artHint])
        artColumn.orientation = .vertical
        artColumn.spacing = 10
        artColumn.alignment = .centerX
        NSLayoutConstraint.activate([artwork.widthAnchor.constraint(equalToConstant: 300),
                                     artwork.heightAnchor.constraint(equalToConstant: 300)])
        let artPage = NSView()
        artColumn.translatesAutoresizingMaskIntoConstraints = false
        artPage.addSubview(artColumn)
        NSLayoutConstraint.activate([artColumn.centerXAnchor.constraint(equalTo: artPage.centerXAnchor),
                                     artColumn.topAnchor.constraint(equalTo: artPage.topAnchor, constant: 24)])
        let artItem = NSTabViewItem(identifier: "Artwork"); artItem.label = "Artwork"; artItem.view = artPage
        tabs.addTabViewItem(artItem)

        // Lyrics
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        lyricsView.isRichText = false
        lyricsView.font = .systemFont(ofSize: 13)
        lyricsView.isVerticallyResizable = true
        lyricsView.isHorizontallyResizable = false
        lyricsView.autoresizingMask = [.width]
        lyricsView.textContainer?.widthTracksTextView = true
        lyricsView.textContainerInset = NSSize(width: 4, height: 6)
        lyricsView.delegate = self
        scroll.documentView = lyricsView
        scroll.translatesAutoresizingMaskIntoConstraints = false
        lyricsNote.font = .systemFont(ofSize: 11)
        lyricsNote.textColor = .secondaryLabelColor
        lyricsNote.translatesAutoresizingMaskIntoConstraints = false
        let lyricsPage = NSView()
        lyricsPage.addSubview(scroll); lyricsPage.addSubview(lyricsNote)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: lyricsPage.topAnchor, constant: 14),
            scroll.leadingAnchor.constraint(equalTo: lyricsPage.leadingAnchor, constant: 14),
            scroll.trailingAnchor.constraint(equalTo: lyricsPage.trailingAnchor, constant: -14),
            lyricsNote.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 6),
            lyricsNote.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            lyricsNote.bottomAnchor.constraint(equalTo: lyricsPage.bottomAnchor, constant: -10),
        ])
        let lyricsItem = NSTabViewItem(identifier: "Lyrics"); lyricsItem.label = "Lyrics"; lyricsItem.view = lyricsPage
        tabs.addTabViewItem(lyricsItem)

        // Options
        volumeSlider.target = self
        volumeSlider.action = #selector(volumeMoved)
        volumeSlider.controlSize = .small
        volumeSlider.numberOfTickMarks = 3
        volumeSlider.widthAnchor.constraint(equalToConstant: 220).isActive = true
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
        addTab("Options", styled(NSGridView(views: [
            [label("Volume Adjust"), volumeRow],
            [label("Equalizer"), eqPopup],
            [label("Start Time"), timeRow],
            [NSGridCell.emptyContentView, skipShuffle],
            [NSGridCell.emptyContentView, remember],
        ])))

        // Sorting
        let sortNote = NSTextField(wrappingLabelWithString: "Leave a field empty to sort by the name, ignoring a leading “The”, “A” or “An”.")
        sortNote.font = .systemFont(ofSize: 11)
        sortNote.textColor = .secondaryLabelColor
        let sorting = styled(NSGridView(views: [
            [label("Sort Name"), field("sortTitle")],
            [label("Sort Artist"), field("sortArtist")],
            [label("Sort Album Artist"), field("sortAlbumArtist")],
            [label("Sort Album"), field("sortAlbum")],
            [label("Sort Composer"), field("sortComposer")],
            [NSGridCell.emptyContentView, sortNote],
        ]))
        for k in ["sortTitle", "sortArtist", "sortAlbumArtist", "sortAlbum", "sortComposer"] {
            fields[k]!.widthAnchor.constraint(greaterThanOrEqualToConstant: 360).isActive = true
        }
        sortNote.widthAnchor.constraint(lessThanOrEqualToConstant: 360).isActive = true
        addTab("Sorting", sorting)

        // File
        var rows: [[NSView]] = []
        for (k, title) in [("kind", "Kind"), ("format", "Format"), ("size", "Size"), ("duration", "Time"), ("bitrate", "Bit Rate"),
                           ("sampleRate", "Sample Rate"), ("channels", "Channels"), ("added", "Date Added"), ("modified", "Date Modified"),
                           ("played", "Last Played"), ("plays", "Play Count"), ("skips", "Skips"), ("location", "Location")] {
            let v = NSTextField(wrappingLabelWithString: "")
            v.font = .systemFont(ofSize: 12)
            v.isSelectable = true
            v.preferredMaxLayoutWidth = 400
            v.translatesAutoresizingMaskIntoConstraints = false
            v.widthAnchor.constraint(lessThanOrEqualToConstant: 400).isActive = true
            fileValues[k] = v
            let l = label(title)
            l.textColor = .secondaryLabelColor
            rows.append([l, v])
        }
        showInFinderButton.target = self
        showInFinderButton.action = #selector(showInFinder)
        rows.append([NSGridCell.emptyContentView, showInFinderButton])
        addTab("File", styled(NSGridView(views: rows)))

        tabs.translatesAutoresizingMaskIntoConstraints = false
        prevButton.target = self; prevButton.action = #selector(previous)
        nextButton.target = self; nextButton.action = #selector(next)
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel))
        cancel.keyEquivalent = "\u{1b}"
        let ok = NSButton(title: "OK", target: self, action: #selector(ok))
        ok.keyEquivalent = "\r"
        lookUpBookButton.target = self; lookUpBookButton.action = #selector(lookUpBook)
        lookUpBookButton.isHidden = true
        let buttons = NSStackView(views: [prevButton, nextButton, lookUpBookButton, NSView(), cancel, ok])

        for v in [header, headerSub, tabs, buttons] as [NSView] {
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
            tabs.topAnchor.constraint(equalTo: headerSub.bottomAnchor, constant: 10),
            tabs.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            tabs.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            buttons.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 12),
            buttons.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            buttons.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            buttons.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
        ])
    }

    // MARK: Loading

    func show(_ list: [Track]) {
        guard !list.isEmpty else { return }
        tracks = list
        lookUpBookButton.isHidden = !list.allSatisfy(\.isAudiobook)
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
        set("grouping", common(\.grouping))
        set("series", common(\.series))
        set("narrator", common(\.narrator))
        set("seriesPart", num(common(\.seriesPart)))
        set("comment", common(\.comment))
        set("year", num(common(\.year)))
        set("bpm", num(common(\.bpm)))
        set("trackNumber", num(common(\.trackNumber)))
        set("trackCount", num(common(\.trackCount)))
        set("discNumber", num(common(\.discNumber)))
        set("discCount", num(common(\.discCount)))
        fields["title"]!.isEnabled = !isMulti
        fields["trackNumber"]!.isEnabled = !isMulti
        // Sorting tab: when empty, hint at the key derived from the name
        set("sortTitle", common(\.sortTitle)); set("sortArtist", common(\.sortArtist))
        set("sortAlbumArtist", common(\.sortAlbumArtist)); set("sortAlbum", common(\.sortAlbum))
        set("sortComposer", common(\.sortComposer))
        if !isMulti {
            let t = list[0]
            fields["sortTitle"]!.placeholderString = SortKey.title(t)
            fields["sortArtist"]!.placeholderString = SortKey.artist(t)
            fields["sortAlbumArtist"]!.placeholderString = SortKey.albumArtist(t)
            fields["sortAlbum"]!.placeholderString = SortKey.album(t)
            fields["sortComposer"]!.placeholderString = SortKey.composer(t)
        }
        fields["sortTitle"]!.isEnabled = !isMulti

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

        // Album rating: only for several songs of one album
        let albums = Set(list.map { albumKey($0) })
        let oneAlbum = isMulti && albums.count == 1
        albumRatingRow?.isHidden = !oneAlbum
        if oneAlbum {
            let v = store.albumRating(key: albums.first!, tracks: store.tracks.filter { albumKey($0) == albums.first! })
            albumRatingView.rating = v.rating
            albumRatingView.isComputed = v.isComputed
        }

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

        // lyrics: one song at a time
        loadingLyrics = true
        if isMulti {
            lyricsView.string = ""
            lyricsView.isEditable = false
            lyricsNote.stringValue = "Lyrics can be edited for one song at a time."
        } else {
            lyricsView.string = list[0].lyrics
            lyricsView.isEditable = true
            lyricsNote.stringValue = "Saved in the file's lyrics tag."
        }
        loadingLyrics = false

        fillFileTab(list, formatter: f)

        if isMulti {
            header.stringValue = "\(list.count) songs"
            headerSub.stringValue = "Only the fields you change will be updated."
            window?.title = "Multiple Item Information"
        } else {
            let t = list[0]
            header.stringValue = t.title
            headerSub.stringValue = [t.artist, t.album].filter { !$0.isEmpty }.joined(separator: " — ")
            window?.title = t.title
        }
        prevButton.isHidden = isMulti
        nextButton.isHidden = isMulti
        if window?.isVisible != true { window?.center() }
        showWindow(nil)
        window?.makeFirstResponder(isMulti ? fields["artist"] : fields["title"])
    }

    /// Selects a tab by name (used by the demo tour).
    func select(tab name: String) { tabs.selectTabViewItem(withIdentifier: name) }

    static func kindName(_ t: Track) -> String {
        switch t.fileExtension {
        case "mp3": return "MPEG audio file"
        case "m4b": return "Audiobook"
        case "m4a", "aac", "mp4": return "AAC audio file"
        case "": return "Audio file"
        default: return t.fileExtension.uppercased() + " audio file"
        }
    }

    private func fillFileTab(_ list: [Track], formatter f: ByteCountFormatter) {
        func put(_ k: String, _ v: String) { fileValues[k]?.stringValue = v }
        let df = DateFormatter(); df.dateStyle = .medium; df.timeStyle = .short
        func same(_ s: [String]) -> String { Set(s).count == 1 ? s[0] : "Mixed" }
        put("size", f.string(fromByteCount: list.reduce(0) { $0 + $1.fileSize }) + (isMulti ? " total" : ""))
        put("duration", LCDView.format(list.reduce(0) { $0 + $1.duration }) + (isMulti ? " total" : ""))
        put("kind", same(list.map(Self.kindName)))
        put("format", same(list.map { $0.fileExtension.isEmpty ? "—" : $0.fileExtension.uppercased() }))
        put("bitrate", same(list.map { $0.bitrate > 0 ? "\($0.bitrate) kbps" : "—" }))
        put("plays", isMulti ? "\(list.reduce(0) { $0 + $1.playCount }) total" : "\(list[0].playCount)")
        put("skips", isMulti ? "\(list.reduce(0) { $0 + $1.skipCount }) total" : "\(list[0].skipCount)")
        if isMulti {
            put("added", df.string(from: list.map(\.dateAdded).min()!) + " (earliest)")
            put("modified", df.string(from: list.map(\.dateModified).max()!) + " (latest)")
            put("played", list.compactMap(\.lastPlayed).max().map { df.string(from: $0) } ?? "Never")
            put("location", "\(list.count) files")
            put("sampleRate", "—"); put("channels", "—")
        } else {
            let t = list[0]
            put("added", df.string(from: t.dateAdded))
            put("modified", df.string(from: t.dateModified))
            put("played", t.lastPlayed.map { df.string(from: $0) } ?? "Never")
            put("location", store.url(for: t).path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
            put("sampleRate", "…"); put("channels", "…")
            let url = store.url(for: t), id = t.id
            Task { [weak self] in
                let info = await Task.detached { AudioFileInfo.read(url: url) }.value
                guard let self, self.tracks.count == 1, self.tracks[0].id == id else { return }
                self.put2("sampleRate", info?.sampleRate.map { String(format: "%g kHz", Double($0) / 1000) } ?? "—")
                self.put2("channels", info?.channels.map { $0 == 1 ? "Mono" : "Stereo" } ?? "—")
            }
        }
        showInFinderButton.isEnabled = true
    }

    private func put2(_ k: String, _ v: String) { fileValues[k]?.stringValue = v }

    @objc private func lookUpBook() { onLookUpBook?(tracks) }

    @objc private func showInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting(tracks.map { store.url(for: $0) })
    }

    // MARK: Change tracking

    func controlTextDidChange(_ obj: Notification) {
        if let id = (obj.object as? NSView)?.identifier?.rawValue { dirty.insert(id) }
    }
    func comboBoxSelectionDidChange(_ notification: Notification) { dirty.insert("genre") }
    func textDidChange(_ notification: Notification) { if !loadingLyrics { dirty.insert("lyrics") } }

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
        e.grouping = text("grouping")
        e.series = text("series")
        e.narrator = text("narrator")
        e.seriesPart = number("seriesPart")
        e.comment = text("comment")
        e.sortTitle = text("sortTitle")
        e.sortArtist = text("sortArtist")
        e.sortAlbumArtist = text("sortAlbumArtist")
        e.sortAlbum = text("sortAlbum")
        e.sortComposer = text("sortComposer")
        e.bpm = number("bpm")
        if dirty.contains("lyrics") && !isMulti { e.lyrics = lyricsView.string.trimmingCharacters(in: .whitespacesAndNewlines) }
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
        if isMulti { e.title = nil; e.trackNumber = nil; e.sortTitle = nil }
        return e
    }

    /// Commits pending edits. Returns false if nothing needed saving.
    @discardableResult
    private func commit() -> Bool {
        window?.makeFirstResponder(nil)   // end editing so the last keystrokes count
        var saved = false
        if dirty.contains("albumRating"), isMulti, let key = Set(tracks.map { albumKey($0) }).first, Set(tracks.map { albumKey($0) }).count == 1 {
            store.setAlbumRating(albumRatingView.rating, key: key)
            saved = true
        }
        let e = buildEdit()
        if !e.isEmpty {
            store.applyEdit(e, to: tracks)
            saved = true
        }
        dirty = []
        artworkChange = .keep
        return saved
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
