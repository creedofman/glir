import AppKit
import GlirCore

enum ChapterLabel {
    /// "Ch. 3/12: Title"
    static func text(_ c: Chapter, _ index: Int?, _ count: Int) -> String {
        let n = index.map { "Ch. \($0 + 1)/\(count)" } ?? "Chapter"
        return c.title.isEmpty ? n : "\(n): \(c.title)"
    }
}

/// Chapter list for the playing M4B: title and start time; a click jumps there.
@MainActor
final class ChapterListController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private static var popover: NSPopover?
    private let player: PlayerController
    private let table = NSTableView()
    private var observers: [NSObjectProtocol] = []

    init(player: PlayerController) {
        self.player = player
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    static func toggle(player: PlayerController, in window: NSWindow?) {
        if let p = popover, p.isShown { p.close(); popover = nil; return }
        guard let content = window?.contentView else { return }
        let p = NSPopover()
        p.behavior = .transient
        p.contentViewController = ChapterListController(player: player)
        // anchored under the top edge of the window, where the LCD sits
        let r = NSRect(x: content.bounds.midX - 1, y: content.isFlipped ? 40 : content.bounds.maxY - 60, width: 2, height: 2)
        p.show(relativeTo: r, of: content, preferredEdge: .minY)
        popover = p
    }

    override func loadView() {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 360, height: 300))
        scroll.hasVerticalScroller = true
        let c1 = NSTableColumn(identifier: .init("title")); c1.title = "Chapter"; c1.width = 270
        let c2 = NSTableColumn(identifier: .init("time")); c2.title = "Start"; c2.width = 70
        table.addTableColumn(c1); table.addTableColumn(c2)
        table.rowHeight = 20
        table.usesAlternatingRowBackgroundColors = true
        table.dataSource = self; table.delegate = self
        table.target = self; table.action = #selector(clicked)
        scroll.documentView = table
        view = scroll
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .playerTick, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.highlight() }
        })
        observers.append(nc.addObserver(forName: .chaptersChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.table.reloadData(); self?.highlight() }
        })
        highlight()
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    private func highlight() {
        guard let i = player.currentChapterIndex, table.selectedRow != i else { return }
        table.selectRowIndexes([i], byExtendingSelection: false)
        table.scrollRowToVisible(i)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { player.chapters.count }

    func tableView(_ tableView: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        let ch = player.chapters[row]
        let f = NSTextField(labelWithString: col?.identifier.rawValue == "time" ? ChapterList.formatTime(ch.start) : (ch.title.isEmpty ? "Chapter \(row + 1)" : ch.title))
        f.font = col?.identifier.rawValue == "time" ? .monospacedDigitSystemFont(ofSize: 11, weight: .regular) : .systemFont(ofSize: 12)
        f.lineBreakMode = .byTruncatingTail
        return f
    }

    @objc private func clicked() {
        let r = table.clickedRow
        if r >= 0 { player.jumpToChapter(r) }
    }
}
