import AppKit
import GlirCore

/// "Look Up Audiobook…": search Audible/Audnexus, Hardcover (with a key) and Open Library, compare, apply.
/// Nothing is sent until Look Up (or Auto-Match All) is clicked.
@MainActor
final class BookLookupWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    private let store: LibraryStore
    private var service: BookLookupService!

    private var books: [[Track]] = []
    private var manual: [Int] = []              // indices into `books` still to choose by hand
    private var position = 0                    // which entry of `manual` is showing
    private var pending: [(Track, TrackEdit)] = []
    private var tally = (auto: 0, manual: 0, skipped: 0, failed: 0)
    private var candidates: [BookCandidate] = []
    private var current: BookCandidate?
    private var coverData: Data?
    private var diffs: [FieldDiff] = []
    private var ticked = Set<BookField>()
    private var thumbs: [URL: NSImage] = [:]
    private var searchTask: Task<Void, Never>?
    private var detailTask: Task<Void, Never>?
    private var batchTask: Task<Void, Never>?
    private var generation = 0

    private let titleField = NSTextField(string: "")
    private let authorField = NSTextField(string: "")
    private let lookUpButton = NSButton(title: "Look Up", target: nil, action: nil)
    private let autoButton = NSButton(title: "Auto-Match All", target: nil, action: nil)
    private let status = NSTextField(labelWithString: "Nothing is sent until you click Look Up.")
    private let spinner = NSProgressIndicator()
    private let resultsTable = NSTableView()
    private let diffTable = NSTableView()
    private let relocate = NSButton(checkboxWithTitle: "Update file location to match", target: nil, action: nil)
    private let queueLabel = NSTextField(labelWithString: "")
    private let applyButton = NSButton(title: "Apply", target: nil, action: nil)
    private let skipButton = NSButton(title: "Skip", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)

    init(store: LibraryStore) {
        self.store = store
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 660), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = "Look Up Audiobook"
        w.minSize = NSSize(width: 780, height: 560)
        w.appearance = NSAppearance(named: .aqua)
        super.init(window: w)
        w.delegate = self
        build()
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Build

    private func column(_ id: String, _ title: String, _ width: CGFloat, cell: NSCell? = nil) -> NSTableColumn {
        let c = NSTableColumn(identifier: .init(id)); c.title = title; c.width = width; c.minWidth = 24
        if let cell { c.dataCell = cell }
        return c
    }

    private func build() {
        let root = NSView()
        window!.contentView = root
        func label(_ s: String) -> NSTextField { NSTextField(labelWithString: s) }
        for f in [titleField, authorField] { f.widthAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true; f.target = self; f.action = #selector(lookUp) }
        lookUpButton.target = self; lookUpButton.action = #selector(lookUp); lookUpButton.keyEquivalent = "\r"
        autoButton.target = self; autoButton.action = #selector(autoMatch)
        autoButton.toolTip = "Search every selected book and apply the top result when the title is ≥85% similar and the author matches; the rest are queued for you."
        spinner.style = .spinning; spinner.controlSize = .small; spinner.isDisplayedWhenStopped = false
        status.font = .systemFont(ofSize: 11); status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail

        let queryRow = NSStackView(views: [label("Title"), titleField, label("Author"), authorField, lookUpButton, autoButton, spinner])
        queryRow.spacing = 8

        let cover = column("cover", "", 44, cell: { let c = NSImageCell(); c.imageScaling = .scaleProportionallyUpOrDown; return c }())
        cover.maxWidth = 44
        for c in [cover, column("title", "Title", 220), column("author", "Author", 120), column("narrator", "Narrator", 130),
                  column("series", "Series", 130), column("year", "Year", 50), column("source", "Source", 80)] { resultsTable.addTableColumn(c) }
        resultsTable.rowHeight = 44
        resultsTable.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        diffTable.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        resultsTable.dataSource = self; resultsTable.delegate = self
        resultsTable.usesAlternatingRowBackgroundColors = true
        let rs = NSScrollView(); rs.documentView = resultsTable; rs.hasVerticalScroller = true; rs.borderType = .bezelBorder

        let check = NSButtonCell(); check.setButtonType(.switch); check.title = ""
        for c in [column("use", "Apply", 50, cell: check), column("field", "Field", 110), column("before", "Current", 330), column("after", "From lookup", 330)] { diffTable.addTableColumn(c) }
        diffTable.dataSource = self; diffTable.delegate = self
        diffTable.rowHeight = 22
        diffTable.usesAlternatingRowBackgroundColors = true
        let ds = NSScrollView(); ds.documentView = diffTable; ds.hasVerticalScroller = true; ds.borderType = .bezelBorder

        applyButton.target = self; applyButton.action = #selector(applyClicked)
        applyButton.keyEquivalent = "\r"
        skipButton.target = self; skipButton.action = #selector(skip)
        cancelButton.target = self; cancelButton.action = #selector(cancel); cancelButton.keyEquivalent = "\u{1b}"
        queueLabel.font = .systemFont(ofSize: 11); queueLabel.textColor = .secondaryLabelColor
        let bottom = NSStackView(views: [relocate, queueLabel, NSView(), skipButton, cancelButton, applyButton])
        bottom.spacing = 10

        let pane = label("Changes to apply"); pane.font = .boldSystemFont(ofSize: 12)
        let all = [queryRow, status, rs, pane, ds, bottom]
        for v in all { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        NSLayoutConstraint.activate([
            queryRow.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            queryRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            queryRow.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -20),
            status.topAnchor.constraint(equalTo: queryRow.bottomAnchor, constant: 6),
            status.leadingAnchor.constraint(equalTo: queryRow.leadingAnchor),
            status.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            rs.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 8),
            rs.leadingAnchor.constraint(equalTo: queryRow.leadingAnchor),
            rs.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            rs.heightAnchor.constraint(greaterThanOrEqualToConstant: 200),
            pane.topAnchor.constraint(equalTo: rs.bottomAnchor, constant: 12),
            pane.leadingAnchor.constraint(equalTo: queryRow.leadingAnchor),
            ds.topAnchor.constraint(equalTo: pane.bottomAnchor, constant: 4),
            ds.leadingAnchor.constraint(equalTo: queryRow.leadingAnchor),
            ds.trailingAnchor.constraint(equalTo: rs.trailingAnchor),
            ds.heightAnchor.constraint(equalToConstant: 9 * 22 + 10),
            bottom.topAnchor.constraint(equalTo: ds.bottomAnchor, constant: 12),
            bottom.leadingAnchor.constraint(equalTo: queryRow.leadingAnchor),
            bottom.trailingAnchor.constraint(equalTo: rs.trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
        ])
    }

    // MARK: Flow

    func start(_ tracks: [Track]) {
        batchTask?.cancel(); searchTask?.cancel(); detailTask?.cancel()
        books = BookDiff.books(tracks)
        guard !books.isEmpty else { return }
        manual = Array(books.indices); position = 0; pending = []; tally = (0, 0, 0, 0)
        let env = ProcessInfo.processInfo.environment
        let fetcher: HTTPFetching = env["GLIR_LOOKUP_STUB"].map { FixtureFetcher(directory: URL(fileURLWithPath: $0)) } ?? URLSessionFetcher()
        service = BookLookupService.standard(fetcher: fetcher, secretStore: Secrets.store, interval: env["GLIR_LOOKUP_STUB"] == nil ? 1.0 : 0)
        autoButton.isHidden = books.count < 2
        relocate.state = .off
        if window?.isVisible != true { window?.center() }
        showWindow(nil)
        showBook()
    }

    private func query(for i: Int) -> BookQuery { BookDiff.query(for: books[i][0], mediaRoot: LibraryPaths.media) }

    private func showBook() {
        guard position < manual.count else { finish(); return }
        let i = manual[position]
        generation += 1
        let q = query(for: i)
        titleField.stringValue = q.title; authorField.stringValue = q.author
        candidates = []; current = nil; coverData = nil; diffs = []; ticked = []
        resultsTable.reloadData(); diffTable.reloadData()
        applyButton.isEnabled = false
        let remaining = manual.count - position - 1
        queueLabel.stringValue = books.count > 1 ? "Book \(position + 1) of \(manual.count)" + (remaining > 0 ? "" : "") : ""
        skipButton.isHidden = books.count < 2
        applyButton.title = position + 1 < manual.count ? "Apply & Next" : "Apply"
        status.stringValue = "Nothing is sent until you click Look Up."
        window?.title = books.count > 1 ? "Look Up Audiobook — \(books[i][0].album.isEmpty ? books[i][0].title : books[i][0].album)" : "Look Up Audiobook"
    }

    @objc private func lookUp() {
        let q = BookQuery(title: titleField.stringValue.trimmingCharacters(in: .whitespaces), author: authorField.stringValue.trimmingCharacters(in: .whitespaces))
        guard !q.title.isEmpty else { NSSound.beep(); return }
        searchTask?.cancel(); detailTask?.cancel()
        let gen = generation
        status.stringValue = "Searching…"; spinner.startAnimation(nil)
        searchTask = Task { [weak self] in
            guard let self else { return }
            let out = await self.service.search(q)
            guard !Task.isCancelled, gen == self.generation else { return }
            self.spinner.stopAnimation(nil)
            self.candidates = out.candidates
            if ProcessInfo.processInfo.environment["GLIR_DEMO_DIR"] != nil { log("book lookup status: \(out.statuses.map { "\($0.source.rawValue)=\($0.count)" }) providers=\(self.service.providers.map { $0.source.rawValue })") }
            self.status.stringValue = (out.candidates.isEmpty ? "No results. " : "\(out.candidates.count) result\(out.candidates.count == 1 ? "" : "s"). ") + out.summary
            self.resultsTable.reloadData()
            if !out.candidates.isEmpty { self.resultsTable.selectRowIndexes([0], byExtendingSelection: false) }
            for c in out.candidates { self.loadThumb(c.coverURL, gen: gen) }
        }
    }

    private func loadThumb(_ url: URL?, gen: Int) {
        guard let url, thumbs[url] == nil else { return }
        Task { [weak self] in
            guard let self, let d = await self.service.cover(url), let img = NSImage(data: d) else { return }
            self.thumbs[url] = img
            if gen == self.generation { self.resultsTable.reloadData() }
        }
    }

    private func choose(_ c: BookCandidate) {
        current = c; coverData = nil; seen = []
        refreshDiff()
        let gen = generation
        detailTask?.cancel()
        detailTask = Task { [weak self] in
            guard let self else { return }
            let full = await self.service.detail(c)
            guard !Task.isCancelled, gen == self.generation, self.current?.id == c.id else { return }
            self.current = full
            if let u = full.coverURL { self.coverData = await self.service.cover(u) }
            guard !Task.isCancelled, gen == self.generation, self.current?.id == c.id else { return }
            self.refreshDiff(keepSelection: true)
        }
    }

    private var seen = Set<BookField>()
    private func refreshDiff(keepSelection: Bool = false) {
        guard let c = current else { diffs = []; diffTable.reloadData(); applyButton.isEnabled = false; return }
        let t = books[manual[position]][0]
        diffs = BookDiff.compute(track: t, candidate: c, currentHasCover: t.hasArtwork, newCover: coverData != nil)
        let changed = Set(diffs.filter(\.changed).map(\.field))
        // keep the user's unticks when richer detail arrives; tick whatever is newly changed
        ticked = keepSelection ? ticked.intersection(changed).union(changed.subtracting(seen)) : changed
        seen = changed
        diffTable.reloadData()
        applyButton.isEnabled = !ticked.isEmpty
    }

    private func edits(for book: [Track], _ c: BookCandidate, fields: Set<BookField>, cover: Data?) -> [(Track, TrackEdit)] {
        book.map { ($0, BookDiff.edit(for: $0, candidate: c, fields: fields, cover: cover, singleFile: book.count == 1, relocate: relocate.state == .on)) }
    }

    @objc private func applyClicked() {
        guard let c = current, !ticked.isEmpty else { return }
        pending += edits(for: books[manual[position]], c, fields: ticked, cover: coverData)
        tally.manual += 1
        advance()
    }
    @objc private func skip() { tally.skipped += 1; advance() }
    private func advance() { position += 1; showBook() }
    func demoLookUp() { lookUp() }
    func demoApply() { applyClicked() }
    @objc private func cancel() { batchTask?.cancel(); pending = []; close() }

    private func finish() {
        let n = pending.count
        if n > 0 { store.applyEdits(pending, actionName: "Look Up Audiobook") }
        pending = []
        let summary = "\(tally.auto) matched automatically, \(tally.manual) chosen by hand, \(tally.skipped) skipped" + (tally.failed > 0 ? ", \(tally.failed) not found" : "")
        let wasBatch = books.count > 1
        close()
        if wasBatch, ProcessInfo.processInfo.environment["GLIR_DEMO_DIR"] == nil {
            let a = NSAlert(); a.messageText = "Audiobook lookup finished"; a.informativeText = summary; a.runModal()
        } else if wasBatch { log("book lookup: " + summary) }
    }

    // MARK: Batch

    @objc private func autoMatch() {
        guard batchTask == nil else { return }
        let gen = generation
        spinner.startAnimation(nil); autoButton.isEnabled = false; lookUpButton.isEnabled = false
        let allBooks = books
        batchTask = Task { [weak self] in
            guard let self else { return }
            var rest: [Int] = []
            for (n, i) in allBooks.indices.enumerated() {
                if Task.isCancelled { break }
                self.status.stringValue = "Auto-matching \(n + 1) of \(allBooks.count)…"
                let q = self.query(for: i)
                guard !q.title.isEmpty else { rest.append(i); continue }
                let out = await self.service.search(q)
                if let pick = BookRanking.autoPick(q, out.candidates) {
                    let full = await self.service.detail(pick)
                    let cover = await full.coverURL.asyncFlatMap { await self.service.cover($0) }
                    let t = allBooks[i][0]
                    let fields = Set(BookDiff.compute(track: t, candidate: full, currentHasCover: t.hasArtwork, newCover: cover != nil).filter(\.changed).map(\.field))
                    self.pending += self.edits(for: allBooks[i], full, fields: fields, cover: cover)
                    self.tally.auto += 1
                } else { rest.append(i) }
            }
            guard !Task.isCancelled else { return }
            self.batchTask = nil
            self.spinner.stopAnimation(nil); self.autoButton.isEnabled = true; self.lookUpButton.isEnabled = true
            self.manual = rest; self.position = 0
            self.autoButton.isHidden = true
            if rest.isEmpty { self.finish() } else {
                self.showBook()
                self.status.stringValue = "\(self.tally.auto) matched automatically. \(rest.count) need your choice — click Look Up."
            }
            _ = gen
        }
    }

    func windowWillClose(_ notification: Notification) {
        searchTask?.cancel(); detailTask?.cancel(); batchTask?.cancel(); batchTask = nil
        spinner.stopAnimation(nil); autoButton.isEnabled = true; lookUpButton.isEnabled = true
        generation += 1
    }

    // MARK: Tables

    func numberOfRows(in tableView: NSTableView) -> Int { tableView === resultsTable ? candidates.count : diffs.count }

    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
        guard let id = tableColumn?.identifier.rawValue else { return nil }
        if tableView === resultsTable {
            guard row < candidates.count else { return nil }
            let c = candidates[row]
            switch id {
            case "cover": return c.coverURL.flatMap { thumbs[$0] }
            case "title": return c.subtitle.map { c.title + " — " + $0 } ?? c.title
            case "author": return c.author
            case "narrator": return c.narrator
            case "series": return c.series.map { s in c.seriesPart.map { "\(s) #\($0)" } ?? s } ?? ""
            case "year": return c.year.map(String.init) ?? ""
            case "source": return c.sources.first?.badge ?? ""
            default: return nil
            }
        }
        guard row < diffs.count else { return nil }
        let d = diffs[row]
        switch id {
        case "use": return ticked.contains(d.field)
        case "field": return d.field.label
        case "before": return d.before.isEmpty ? "—" : String(d.before.prefix(300)).replacingOccurrences(of: "\n", with: " ")
        case "after": return d.available ? (d.field == .cover ? d.after : String(d.after.prefix(300)).replacingOccurrences(of: "\n", with: " ")) : "(not provided)"
        default: return nil
        }
    }

    func tableView(_ tableView: NSTableView, setObjectValue object: Any?, for tableColumn: NSTableColumn?, row: Int) {
        guard tableView === diffTable, tableColumn?.identifier.rawValue == "use", row < diffs.count else { return }
        let f = diffs[row].field
        guard diffs[row].available else { return }
        if (object as? NSNumber)?.boolValue == true { ticked.insert(f) } else { ticked.remove(f) }
        applyButton.isEnabled = !ticked.isEmpty
        diffTable.reloadData()
    }

    func tableView(_ tableView: NSTableView, willDisplayCell cell: Any, for tableColumn: NSTableColumn?, row: Int) {
        guard tableView === diffTable, row < diffs.count, let tc = cell as? NSTextFieldCell else { return }
        let d = diffs[row]
        tc.textColor = !d.available ? .tertiaryLabelColor : (tableColumn?.identifier.rawValue == "after" && d.changed ? .systemGreen : .labelColor)
        tc.font = .systemFont(ofSize: 12, weight: d.changed && tableColumn?.identifier.rawValue == "field" ? .semibold : .regular)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard (notification.object as? NSTableView) === resultsTable else { return }
        let r = resultsTable.selectedRow
        guard r >= 0, r < candidates.count else { return }
        ticked = []
        choose(candidates[r])
    }
}

private extension Optional {
    func asyncFlatMap<U>(_ f: (Wrapped) async -> U?) async -> U? {
        switch self { case .some(let w): return await f(w); case .none: return nil }
    }
}
