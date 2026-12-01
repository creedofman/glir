import AppKit
import GlirCore

/// Subscribe…: paste a feed address, or search Apple's free podcast directory (lookup only).
@MainActor
final class PodcastSubscribeSheet: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    let window: NSWindow
    var onSubscribe: ((URL) -> Void)?
    var onCancel: (() -> Void)?
    private let field = NSSearchField()
    private let table = NSTableView()
    private let status = NSTextField(labelWithString: "")
    private let subscribeButton = NSButton(title: "Subscribe", target: nil, action: nil)
    private let searchButton = NSButton(title: "Search", target: nil, action: nil)
    private var results: [PodcastSearchResult] = []
    private let manager: PodcastManager

    init(manager: PodcastManager) {
        self.manager = manager
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        super.init()
        build()
        NotificationCenter.default.addObserver(forName: .podcastArtworkLoaded, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { guard let self, !self.results.isEmpty else { return }
                self.table.reloadData(forRowIndexes: IndexSet(integersIn: 0..<self.results.count), columnIndexes: IndexSet(integer: 0)) }
        }
    }

    private func build() {
        let root = NSView()
        window.contentView = root
        let title = NSTextField(labelWithString: "Subscribe to a Podcast")
        title.font = .boldSystemFont(ofSize: 13)
        let hint = NSTextField(wrappingLabelWithString: "Paste a feed address (https://…), or type a name to search the free Apple Podcasts directory.")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        field.placeholderString = "Feed address or search term"
        field.delegate = self
        field.target = self
        field.action = #selector(go)
        field.sendsSearchStringImmediately = false
        searchButton.bezelStyle = .rounded
        searchButton.target = self
        searchButton.action = #selector(go)
        let row = NSStackView(views: [field, searchButton])
        row.spacing = 8

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let col = NSTableColumn(identifier: .init("c"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.headerView = nil
        table.rowHeight = 40
        table.usesAlternatingRowBackgroundColors = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(subscribeClicked)
        scroll.documentView = table
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelClicked))
        cancel.keyEquivalent = "\u{1b}"
        subscribeButton.bezelStyle = .rounded
        subscribeButton.target = self
        subscribeButton.action = #selector(subscribeClicked)
        subscribeButton.isEnabled = false
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [status, spacer, cancel, subscribeButton])
        buttons.spacing = 10

        let main = NSStackView(views: [title, hint, row, scroll, buttons])
        main.orientation = .vertical
        main.alignment = .leading
        main.spacing = 10
        main.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(main)
        NSLayoutConstraint.activate([
            main.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            main.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            main.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            main.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            hint.widthAnchor.constraint(equalTo: main.widthAnchor),
            row.widthAnchor.constraint(equalTo: main.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: main.widthAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 200),
            buttons.widthAnchor.constraint(equalTo: main.widthAnchor),
        ])
        updateButtons()
    }

    func reset() {
        field.stringValue = ""
        results = []
        table.reloadData()
        status.stringValue = ""
        updateButtons()
    }

    /// Fills in the field (used by the demo tour).
    func setText(_ s: String) { field.stringValue = s; updateButtons() }

    private var feedURL: URL? { PodcastDirectory.normalizedFeedURL(field.stringValue) }

    private func updateButtons() {
        let isURL = feedURL != nil
        searchButton.title = isURL ? "Subscribe" : "Search"
        searchButton.isEnabled = !field.stringValue.trimmingCharacters(in: .whitespaces).isEmpty
        subscribeButton.isEnabled = isURL || table.selectedRow >= 0
    }

    func controlTextDidChange(_ obj: Notification) { updateButtons() }

    func search() { go() }
    func cancel() { cancelClicked() }

    @objc private func go() {
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        if let url = feedURL { finish(url); return }
        status.stringValue = "Searching…"
        Task {
            do {
                let r = try await PodcastDirectory.search(text)
                results = r
                table.reloadData()
                status.stringValue = r.isEmpty ? "No podcasts found." : "\(r.count) result\(r.count == 1 ? "" : "s")"
            } catch {
                status.stringValue = "Search failed: " + error.localizedDescription
            }
            updateButtons()
        }
    }

    @objc private func subscribeClicked() {
        if let url = feedURL { finish(url); return }
        let row = table.selectedRow
        guard results.indices.contains(row), let url = PodcastDirectory.normalizedFeedURL(results[row].feedURL) else { return }
        finish(url)
    }

    private func finish(_ url: URL) {
        window.sheetParent?.endSheet(window)
        onSubscribe?(url)
    }

    @objc private func cancelClicked() { window.sheetParent?.endSheet(window); onCancel?() }

    // MARK: table

    func numberOfRows(in tableView: NSTableView) -> Int { results.count }
    func tableViewSelectionDidChange(_ notification: Notification) { updateButtons() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let r = results[row]
        let cell = NSTableCellView()
        let iv = NSImageView(image: manager.artwork(r.artworkURL) ?? NSImage(systemSymbolName: "dot.radiowaves.left.and.right", accessibilityDescription: nil) ?? NSImage())
        iv.imageScaling = .scaleProportionallyUpOrDown
        let t = NSTextField(labelWithString: r.title)
        t.font = .boldSystemFont(ofSize: 11)
        t.lineBreakMode = .byTruncatingTail
        let a = NSTextField(labelWithString: r.author)
        a.font = .systemFont(ofSize: 10)
        a.textColor = .secondaryLabelColor
        a.lineBreakMode = .byTruncatingTail
        let stack = NSStackView(views: [t, a])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 1
        for v in [iv, stack] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(v) }
        NSLayoutConstraint.activate([
            iv.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            iv.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            iv.widthAnchor.constraint(equalToConstant: 32), iv.heightAnchor.constraint(equalToConstant: 32),
            stack.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }
}

/// Per-show settings: refresh, download, delete and sort.
@MainActor
final class PodcastSettingsSheet: NSObject {
    let window: NSWindow
    var onDone: ((Podcast) -> Void)?
    private var podcast: Podcast
    private let refresh = NSPopUpButton()
    private let download = NSPopUpButton()
    private let count = NSPopUpButton()
    private let delete = NSPopUpButton()
    private let sort = NSPopUpButton()
    static let counts = [1, 2, 3, 5, 10]

    init(podcast: Podcast) {
        self.podcast = podcast
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 250), styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        super.init()
        build()
    }

    private func label(_ s: String) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.alignment = .right
        l.font = .systemFont(ofSize: 12)
        return l
    }

    private func build() {
        let root = NSView()
        window.contentView = root
        let title = NSTextField(labelWithString: "Settings for “\(podcast.displayTitle)”")
        title.font = .boldSystemFont(ofSize: 13)
        title.lineBreakMode = .byTruncatingTail
        refresh.addItems(withTitles: PodcastRefresh.allCases.map(\.label))
        refresh.selectItem(at: PodcastRefresh.allCases.firstIndex(of: podcast.refreshMode) ?? 0)
        download.addItems(withTitles: PodcastDownloadPolicy.allCases.map(\.label))
        download.selectItem(at: PodcastDownloadPolicy.allCases.firstIndex(of: podcast.downloadMode) ?? 0)
        download.target = self
        download.action = #selector(downloadChanged)
        count.addItems(withTitles: Self.counts.map { "\($0)" })
        count.selectItem(at: Self.counts.firstIndex(of: podcast.downloadCount) ?? 0)
        delete.addItems(withTitles: PodcastDeleteRule.allCases.map(\.label))
        delete.selectItem(at: PodcastDeleteRule.allCases.firstIndex(of: podcast.deleteMode) ?? 0)
        sort.addItems(withTitles: PodcastSort.allCases.map(\.label))
        sort.selectItem(at: PodcastSort.allCases.firstIndex(of: podcast.sortMode) ?? 0)
        let countRow = NSStackView(views: [download, count])
        countRow.spacing = 6
        let grid = NSGridView(views: [
            [label("Check for new episodes:"), refresh],
            [label("Download:"), countRow],
            [label("Delete downloads:"), delete],
            [label("Episode order:"), sort],
        ])
        grid.rowSpacing = 10
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelClicked))
        cancel.keyEquivalent = "\u{1b}"
        let ok = NSButton(title: "OK", target: self, action: #selector(okClicked))
        ok.keyEquivalent = "\r"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [spacer, cancel, ok])
        buttons.spacing = 10
        let main = NSStackView(views: [title, grid, buttons])
        main.orientation = .vertical
        main.alignment = .leading
        main.spacing = 16
        main.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(main)
        NSLayoutConstraint.activate([
            main.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            main.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            main.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            main.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            buttons.widthAnchor.constraint(equalTo: main.widthAnchor),
            title.widthAnchor.constraint(lessThanOrEqualTo: main.widthAnchor),
        ])
        downloadChanged()
    }

    @objc private func downloadChanged() {
        count.isEnabled = PodcastDownloadPolicy.allCases[max(0, download.indexOfSelectedItem)] == .newest
    }

    @objc private func cancelClicked() { window.sheetParent?.endSheet(window) }

    @objc private func okClicked() {
        podcast.refreshMode = PodcastRefresh.allCases[max(0, refresh.indexOfSelectedItem)]
        podcast.downloadMode = PodcastDownloadPolicy.allCases[max(0, download.indexOfSelectedItem)]
        podcast.downloadCount = Self.counts[max(0, count.indexOfSelectedItem)]
        podcast.deleteMode = PodcastDeleteRule.allCases[max(0, delete.indexOfSelectedItem)]
        podcast.sortMode = PodcastSort.allCases[max(0, sort.indexOfSelectedItem)]
        window.sheetParent?.endSheet(window)
        onDone?(podcast)
    }
}
