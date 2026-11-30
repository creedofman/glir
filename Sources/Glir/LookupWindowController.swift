import AppKit
import GlirCore

/// One album (or song) to look up. Jobs from "Identify by Sound" carry recording hints and
/// a known release group/recording, so no text search is needed.
struct LookupJob {
    var tracks: [Track]
    var hints: [Int: String] = [:]
    var releaseGroup: String?
    var recording: String?
}

/// "Look Up Online": find the album (or song) on MusicBrainz, preview the changes, apply them.
/// Several albums can be queued; Skip moves to the next.
@MainActor
final class LookupWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    private let store: LibraryStore
    private let mb = MusicBrainzClient.shared

    private var queue: [LookupJob] = []
    private var job = LookupJob(tracks: [])
    private var local: [Track] = []
    private var singleMode: Bool { local.count == 1 }
    private var candidates: [(release: MBRelease, rough: Double)] = []
    private var current: MBRelease? { didSet { currentTracks = current?.flatTracks ?? [] } }
    private var currentTracks: [ReleaseTrack] = []
    private var mapping: [Int: Int] = [:]
    private var included = Set<Int>()            // local indices to apply
    private var cover: Data?
    private var searchTask: Task<Void, Never>?
    private var detailTask: Task<Void, Never>?

    private let artistField = NSTextField(string: "")
    private let albumField = NSTextField(string: "")
    private let albumLabel = NSTextField(labelWithString: "Album")
    private let searchButton = NSButton(title: "Search", target: nil, action: nil)
    private let candidateTable = NSTableView()
    private let mappingTable = NSTableView()
    private let coverView = NSImageView()
    private let coverNote = NSTextField(labelWithString: "")
    private let releaseInfo = NSTextField(wrappingLabelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let queueLabel = NSTextField(labelWithString: "")
    private let applyButton = NSButton(title: "Apply", target: nil, action: nil)
    private let skipButton = NSButton(title: "Skip", target: nil, action: nil)
    private var optionBoxes: [String: NSButton] = [:]
    private var options = LookupOptions()

    init(store: LibraryStore) {
        self.store = store
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 640),
                         styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = "Look Up Online"
        w.minSize = NSSize(width: 820, height: 560)
        w.appearance = NSAppearance(named: .aqua)
        super.init(window: w)
        w.delegate = self
        build()
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Layout

    private func makeTable(_ t: NSTableView, columns: [(String, String, CGFloat)]) -> NSScrollView {
        for (id, title, width) in columns {
            let c = NSTableColumn(identifier: .init(id))
            c.title = title
            c.width = width
            t.addTableColumn(c)
        }
        t.usesAlternatingRowBackgroundColors = true
        t.rowHeight = 18
        t.style = .plain
        t.dataSource = self
        t.delegate = self
        let s = NSScrollView()
        s.documentView = t
        s.hasVerticalScroller = true
        s.borderType = .bezelBorder
        s.translatesAutoresizingMaskIntoConstraints = false
        return s
    }

    private func build() {
        let root = NSView()
        window!.contentView = root

        for f in [artistField, albumField] {
            f.font = .systemFont(ofSize: 12)
            f.target = self
            f.action = #selector(search)
            f.widthAnchor.constraint(equalToConstant: 230).isActive = true
        }
        searchButton.target = self
        searchButton.action = #selector(search)
        let attribution = NSTextField(labelWithString: "Data from MusicBrainz · Covers from the Cover Art Archive")
        attribution.font = .systemFont(ofSize: 10)
        attribution.textColor = .tertiaryLabelColor
        let queryRow = NSStackView(views: [NSTextField(labelWithString: "Artist"), artistField, albumLabel, albumField,
                                           searchButton, NSView(), attribution])

        let candScroll = makeTable(candidateTable, columns: [("title", "Release", 230), ("artist", "Artist", 150),
                                                             ("year", "Year", 44), ("country", "Country", 54),
                                                             ("format", "Format", 80), ("tracks", "Tracks", 46)])
        candidateTable.allowsEmptySelection = false

        coverView.imageFrameStyle = .grayBezel
        coverView.imageScaling = .scaleProportionallyUpOrDown
        coverView.translatesAutoresizingMaskIntoConstraints = false
        coverNote.font = .systemFont(ofSize: 10)
        coverNote.textColor = .secondaryLabelColor
        coverNote.alignment = .center
        releaseInfo.font = .systemFont(ofSize: 11)
        releaseInfo.textColor = .secondaryLabelColor
        let coverCol = NSStackView(views: [coverView, coverNote, releaseInfo])
        coverCol.orientation = .vertical
        coverCol.alignment = .centerX
        coverCol.translatesAutoresizingMaskIntoConstraints = false

        let mapScroll = makeTable(mappingTable, columns: [("use", "", 22), ("current", "Current", 230), ("new", "New Title", 230),
                                                          ("artist", "Artist", 150), ("num", "#", 50), ("time", "Time", 90)])
        mappingTable.selectionHighlightStyle = .none

        var boxes: [NSView] = [NSTextField(labelWithString: "Update:")]
        for (key, title) in [("titles", "Song names"), ("artists", "Artists"), ("album", "Album"), ("year", "Year"),
                             ("genre", "Genre"), ("numbers", "Track & disc numbers"), ("artwork", "Artwork")] {
            let b = NSButton(checkboxWithTitle: title, target: self, action: #selector(optionChanged(_:)))
            b.identifier = .init(key)
            b.state = .on
            optionBoxes[key] = b
            boxes.append(b)
        }
        let optionsRow = NSStackView(views: boxes)
        optionsRow.spacing = 12

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        queueLabel.font = .systemFont(ofSize: 11)
        queueLabel.textColor = .secondaryLabelColor
        skipButton.target = self
        skipButton.action = #selector(skip)
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel))
        cancel.keyEquivalent = "\u{1b}"
        applyButton.target = self
        applyButton.action = #selector(apply)
        applyButton.keyEquivalent = "\r"
        let buttons = NSStackView(views: [spinner, status, NSView(), queueLabel, skipButton, cancel, applyButton])

        for v in [queryRow, candScroll, coverCol, mapScroll, optionsRow, buttons] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            queryRow.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            queryRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            queryRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),

            candScroll.topAnchor.constraint(equalTo: queryRow.bottomAnchor, constant: 12),
            candScroll.leadingAnchor.constraint(equalTo: queryRow.leadingAnchor),
            candScroll.heightAnchor.constraint(equalToConstant: 190),
            coverCol.topAnchor.constraint(equalTo: candScroll.topAnchor),
            coverCol.leadingAnchor.constraint(equalTo: candScroll.trailingAnchor, constant: 14),
            coverCol.trailingAnchor.constraint(equalTo: queryRow.trailingAnchor),
            coverCol.widthAnchor.constraint(equalToConstant: 190),
            coverView.widthAnchor.constraint(equalToConstant: 170),
            coverView.heightAnchor.constraint(equalToConstant: 170),
            releaseInfo.widthAnchor.constraint(equalToConstant: 186),

            mapScroll.topAnchor.constraint(equalTo: coverCol.bottomAnchor, constant: 12),
            mapScroll.topAnchor.constraint(greaterThanOrEqualTo: candScroll.bottomAnchor, constant: 12),
            mapScroll.leadingAnchor.constraint(equalTo: queryRow.leadingAnchor),
            mapScroll.trailingAnchor.constraint(equalTo: queryRow.trailingAnchor),
            optionsRow.topAnchor.constraint(equalTo: mapScroll.bottomAnchor, constant: 10),
            optionsRow.leadingAnchor.constraint(equalTo: queryRow.leadingAnchor),
            buttons.topAnchor.constraint(equalTo: optionsRow.bottomAnchor, constant: 12),
            buttons.leadingAnchor.constraint(equalTo: queryRow.leadingAnchor),
            buttons.trailingAnchor.constraint(equalTo: queryRow.trailingAnchor),
            buttons.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
        ])
    }

    // MARK: Flow

    /// Starts a lookup for the given tracks, one album at a time.
    func start(_ tracks: [Track]) {
        start(jobs: LookupMatcher.albumGroups(tracks).map { LookupJob(tracks: $0) })
    }

    func start(jobs: [LookupJob]) {
        queue = jobs
        if window?.isVisible != true { window?.center() }
        showWindow(nil)
        nextGroup()
    }

    private func nextGroup() {
        guard !queue.isEmpty else { close(); return }
        job = queue.removeFirst()
        local = job.tracks
        candidates = []; current = nil; mapping = [:]; included = []; cover = nil
        candidateTable.reloadData(); mappingTable.reloadData()
        coverView.image = nil; coverNote.stringValue = ""; releaseInfo.stringValue = ""
        let first = local[0]
        artistField.stringValue = first.albumArtist.isEmpty ? first.artist : first.albumArtist
        if singleMode {
            albumLabel.stringValue = "Song"
            albumField.stringValue = first.title
            artistField.stringValue = first.artist
        } else {
            albumLabel.stringValue = "Album"
            albumField.stringValue = first.album
        }
        queueLabel.stringValue = queue.isEmpty ? "" : "\(queue.count) more album\(queue.count == 1 ? "" : "s") after this"
        skipButton.isHidden = queue.isEmpty
        window?.title = "Look Up Online — " + (singleMode ? first.title : "\(first.album.isEmpty ? "Untitled" : first.album) (\(local.count) songs)")
        if job.releaseGroup != nil || job.recording != nil { loadIdentified() } else { search() }
    }

    /// Candidates for a job identified by sound: the album's editions, or the releases a song appears on.
    private func loadIdentified() {
        searchTask?.cancel(); detailTask?.cancel()
        setStatus("Identified by sound — loading releases…", busy: true)
        let job = self.job, local = self.local
        searchTask = Task { [weak self] in
            guard let self else { return }
            do {
                var found: [MBRelease] = []
                if let rg = job.releaseGroup, local.count > 1 || job.recording == nil {
                    found = try await self.mb.releases(inGroup: rg)
                } else if let rec = job.recording ?? job.hints.values.first {
                    found = try await self.mb.recording(id: rec).releases ?? []
                }
                if Task.isCancelled { return }
                self.candidates = found.map { ($0, LookupMatcher.roughScore($0, local: local)) }.sorted { $0.rough > $1.rough }
                self.candidateTable.reloadData()
                if let first = found.first {
                    self.artistField.stringValue = first.artist
                    self.albumField.stringValue = local.count == 1 ? (local[0].title) : first.title
                    self.candidateTable.selectRowIndexes([0], byExtendingSelection: false)
                } else {
                    self.setStatus("Identified, but MusicBrainz has no releases to choose from. Try Search.", busy: false)
                }
            } catch {
                if !Task.isCancelled { self.setStatus(error.localizedDescription, busy: false) }
            }
        }
    }

    @objc private func search() {
        searchTask?.cancel(); detailTask?.cancel()
        job.releaseGroup = nil; job.recording = nil   // manual search; recording hints still help matching
        let artist = artistField.stringValue.trimmingCharacters(in: .whitespaces)
        let term = albumField.stringValue.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else { setStatus("Enter an \(singleMode ? "song" : "album") name to search.", busy: false); return }
        setStatus("Searching MusicBrainz…", busy: true)
        let local = self.local, single = singleMode
        searchTask = Task { [weak self] in
            guard let self else { return }
            do {
                var found: [MBRelease]
                if single {
                    let recs = try await self.mb.searchRecordings(artist: artist, title: term)
                    var seen = Set<String>()
                    found = recs.flatMap { rec in (rec.releases ?? []).map { r -> MBRelease in var r = r; r.score = rec.score; return r } }
                        .filter { seen.insert($0.id).inserted }
                } else {
                    found = try await self.mb.searchReleases(artist: artist, album: term)
                }
                if Task.isCancelled { return }
                self.candidates = found.map { ($0, LookupMatcher.roughScore($0, local: local)) }
                    .sorted { $0.rough > $1.rough }
                self.candidateTable.reloadData()
                if self.candidates.isEmpty {
                    self.setStatus("No matches. Try a shorter name, or check the artist spelling.", busy: false)
                } else {
                    self.setStatus("\(self.candidates.count) release\(self.candidates.count == 1 ? "" : "s") found.", busy: false)
                    self.candidateTable.selectRowIndexes([0], byExtendingSelection: false)
                }
            } catch {
                if !Task.isCancelled { self.setStatus(error.localizedDescription, busy: false) }
            }
        }
    }

    private func loadDetails(_ r: MBRelease) {
        detailTask?.cancel()
        current = nil; mapping = [:]; cover = nil
        mappingTable.reloadData()
        coverView.image = nil
        coverNote.stringValue = "Loading…"
        setStatus("Loading “\(r.title)”…", busy: true)
        detailTask = Task { [weak self] in
            guard let self else { return }
            do {
                let full = try await self.mb.release(id: r.id)
                if Task.isCancelled { return }
                self.current = full
                self.mapping = LookupMatcher.map(local: self.local, release: full.flatTracks, hints: self.job.hints)
                self.included = Set(self.mapping.keys)
                self.mappingTable.reloadData()
                var info = [full.artist, full.year.map(String.init), full.country, full.formatSummary, full.bestGenre]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                if let rg = full.releaseGroup?.primaryType { info += "\n" + rg }
                self.releaseInfo.stringValue = info
                let pct = Int(LookupMatcher.coverage(self.mapping, localCount: self.local.count) * 100)
                self.setStatus("Matched \(self.mapping.count) of \(self.local.count) song\(self.local.count == 1 ? "" : "s") (\(pct)%).", busy: true)
                let art = await self.mb.coverArt(releaseId: full.id, releaseGroupId: full.releaseGroup?.id)
                if Task.isCancelled { return }
                self.cover = art
                self.coverView.image = art.flatMap { NSImage(data: $0) }
                self.coverNote.stringValue = art == nil ? "No cover art available" : "Front cover"
                self.setStatus("Matched \(self.mapping.count) of \(self.local.count) song\(self.local.count == 1 ? "" : "s") (\(pct)%).", busy: false)
                self.updateApply()
            } catch {
                if !Task.isCancelled { self.setStatus(error.localizedDescription, busy: false) }
            }
        }
    }

    private func setStatus(_ s: String, busy: Bool) {
        status.stringValue = s
        busy ? spinner.startAnimation(nil) : spinner.stopAnimation(nil)
        updateApply()
    }

    private func updateApply() {
        applyButton.isEnabled = current != nil && !included.isEmpty
    }

    @objc private func optionChanged(_ b: NSButton) {
        let on = b.state == .on
        switch b.identifier?.rawValue {
        case "titles": options.titles = on
        case "artists": options.artists = on
        case "album": options.album = on
        case "year": options.year = on
        case "genre": options.genre = on
        case "numbers": options.numbers = on
        case "artwork": options.artwork = on
        default: break
        }
        mappingTable.reloadData()
    }

    @objc func apply() {
        guard let r = current else { return }
        let chosen = mapping.filter { included.contains($0.key) }
        let edits = LookupMatcher.edits(local: local, release: r, mapping: chosen, options: options,
                                        artwork: ArtworkResizer.deviceJPEG(cover ?? Data(), maxPixels: 1200) ?? cover)
        store.applyEdits(edits)
        nextGroup()
    }

    @objc private func skip() { nextGroup() }
    @objc private func cancel() { queue = []; close() }

    func windowWillClose(_ notification: Notification) { searchTask?.cancel(); detailTask?.cancel() }

    // MARK: Tables

    func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === candidateTable ? candidates.count : local.count
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard (notification.object as? NSTableView) === candidateTable else { return }
        let row = candidateTable.selectedRow
        if candidates.indices.contains(row) { loadDetails(candidates[row].release) }
    }

    private func cell(_ tableView: NSTableView, _ text: String, color: NSColor = .labelColor, bold: Bool = false) -> NSView {
        let tf = (tableView.makeView(withIdentifier: .init("text"), owner: nil) as? NSTextField) ?? {
            let f = NSTextField(labelWithString: "")
            f.identifier = .init("text")
            f.lineBreakMode = .byTruncatingTail
            return f
        }()
        tf.stringValue = text
        tf.textColor = color
        tf.font = bold ? .boldSystemFont(ofSize: 11) : .systemFont(ofSize: 11)
        return tf
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let col = tableColumn?.identifier.rawValue ?? ""
        if tableView === candidateTable {
            let r = candidates[row].release
            switch col {
            case "title": return cell(tableView, r.title + (r.releaseGroup?.primaryType.map { $0 == "Album" ? "" : " (\($0))" } ?? ""))
            case "artist": return cell(tableView, r.artist)
            case "year": return cell(tableView, r.date.map { String($0.prefix(4)) } ?? "")
            case "country": return cell(tableView, r.country ?? "")
            case "format": return cell(tableView, r.formatSummary)
            case "tracks": return cell(tableView, r.trackCount.map(String.init) ?? "")
            default: return nil
            }
        }
        // mapping table
        let t = local[row]
        let rt = mapping[row].flatMap { j in currentTracks.indices.contains(j) ? currentTracks[j] : nil }
        switch col {
        case "use":
            let b = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleRow(_:)))
            b.tag = row
            b.state = included.contains(row) ? .on : .off
            b.isEnabled = rt != nil
            return b
        case "current":
            return cell(tableView, [t.trackNumber.map { "\($0). " } ?? "", t.title].joined(), color: .secondaryLabelColor)
        case "new":
            guard let rt else { return cell(tableView, current == nil ? "" : "— no match —", color: .tertiaryLabelColor) }
            let title = options.titles ? rt.title : t.title
            return cell(tableView, title, color: title == t.title ? .labelColor : .systemBlue, bold: title != t.title)
        case "artist":
            guard let rt else { return cell(tableView, "") }
            let a = options.artists ? rt.artist : t.artist
            return cell(tableView, a, color: a == t.artist ? .labelColor : .systemBlue)
        case "num":
            guard let rt else { return cell(tableView, "") }
            let txt = rt.discCount > 1 ? "\(rt.discNumber)-\(rt.trackNumber)" : "\(rt.trackNumber)"
            return cell(tableView, options.numbers ? txt : "", color: rt.trackNumber == t.trackNumber ? .labelColor : .systemBlue)
        case "time":
            guard let rt, let len = rt.length else { return cell(tableView, "") }
            let diff = t.duration > 0 ? t.duration - len : 0
            let warn = abs(diff) > 6
            let note = t.duration > 0 && abs(diff) >= 1 ? String(format: "  (%+.0fs)", diff) : ""
            return cell(tableView, LCDView.format(len) + note,
                        color: warn ? .systemOrange : .secondaryLabelColor)
        default: return nil
        }
    }

    @objc private func toggleRow(_ b: NSButton) {
        if b.state == .on { included.insert(b.tag) } else { included.remove(b.tag) }
        updateApply()
    }
}
