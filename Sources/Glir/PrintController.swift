import AppKit
import GlirCore

/// A view that lays out as a sequence of pages, each drawn by a closure (flipped coordinates, origin at the page's top left).
final class PagedPrintView: NSView {
    let pageSize: NSSize
    var pages: [(NSRect) -> Void] = []

    init(pageSize: NSSize) {
        self.pageSize = pageSize
        super.init(frame: NSRect(origin: .zero, size: pageSize))
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func finish() { setFrameSize(NSSize(width: pageSize.width, height: pageSize.height * CGFloat(max(1, pages.count)))) }

    override func knowsPageRange(_ range: NSRangePointer) -> Bool {
        range.pointee = NSRange(location: 1, length: max(1, pages.count))
        return true
    }
    override func rectForPage(_ page: Int) -> NSRect {
        NSRect(x: 0, y: CGFloat(page - 1) * pageSize.height, width: pageSize.width, height: pageSize.height)
    }
    override func draw(_ dirtyRect: NSRect) {
        for (i, draw) in pages.enumerated() {
            let r = rectForPage(i + 1)
            guard r.intersects(dirtyRect) else { continue }
            NSGraphicsContext.saveGraphicsState()
            r.clip()
            let t = NSAffineTransform(); t.translateX(by: r.minX, yBy: r.minY); t.concat()
            draw(NSRect(origin: .zero, size: pageSize))
            NSGraphicsContext.restoreGraphicsState()
        }
    }
}

/// File ▸ Print…: iTunes-style jewel-case inserts, song lists and album lists.
@MainActor
final class PrintController: NSObject {
    let store: LibraryStore
    private let window: () -> NSWindow?

    init(store: LibraryStore, window: @escaping () -> NSWindow?) {
        self.store = store
        self.window = window
    }

    // MARK: Drawing helpers

    private static func font(_ size: CGFloat, bold: Bool = false) -> NSFont {
        NSFont(name: bold ? "HelveticaNeue-Bold" : "HelveticaNeue", size: size) ?? .systemFont(ofSize: size, weight: bold ? .bold : .regular)
    }

    private static func text(_ s: String, at p: NSPoint, width: CGFloat, font: NSFont, color: NSColor = .black,
                             align: NSTextAlignment = .left, lines: Int = 1) {
        let para = NSMutableParagraphStyle()
        para.alignment = align
        para.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: para]
        let h = font.ascender - font.descender + font.leading
        NSString(string: s).draw(with: NSRect(x: p.x, y: p.y, width: width, height: h * CGFloat(lines)),
                                 options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
    }

    private static func cover(for album: PrintAlbum) -> NSImage? {
        for t in album.tracks where t.hasArtwork {
            if let d = ArtworkReader.artwork(LibraryPaths.media.appendingPathComponent(t.relativePath)), let i = NSImage(data: d) { return i }
        }
        return nil
    }

    private static func drawImage(_ img: NSImage, in r: NSRect) {
        // aspect-fill, flipped view: draw with respect to flipped context
        let s = max(r.width / img.size.width, r.height / img.size.height)
        let w = img.size.width * s, h = img.size.height * s
        NSGraphicsContext.saveGraphicsState()
        r.clip()
        img.draw(in: NSRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h), from: .zero, operation: .sourceOver,
                 fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func placeholder(_ r: NSRect, title: String, artist: String) {
        NSColor(white: 0.88, alpha: 1).setFill(); r.fill()
        NSColor(white: 0.55, alpha: 1).setStroke(); NSBezierPath(rect: r.insetBy(dx: 0.5, dy: 0.5)).stroke()
        text(title, at: NSPoint(x: r.minX + 12, y: r.midY - 22), width: r.width - 24, font: font(min(24, r.width / 10), bold: true),
             color: NSColor(white: 0.25, alpha: 1), align: .center, lines: 2)
        text(artist, at: NSPoint(x: r.minX + 12, y: r.midY + 22), width: r.width - 24, font: font(min(16, r.width / 16)),
             color: NSColor(white: 0.35, alpha: 1), align: .center)
    }

    private static func cutLines(_ r: NSRect) {
        let p = NSBezierPath(rect: r)
        p.lineWidth = 0.5
        p.setLineDash([3, 3], count: 2, phase: 0)
        NSColor(white: 0.5, alpha: 1).setStroke()
        p.stroke()
    }

    // MARK: Documents

    func makeView(style: PrintStyle, tracks: [Track], listName: String, pageSize: NSSize) -> PagedPrintView {
        let v = PagedPrintView(pageSize: pageSize)
        switch style {
        case .jewelCase: jewelPages(v, tracks: tracks, listName: listName)
        case .songList: songPages(v, tracks: tracks, listName: listName)
        case .albumList: albumPages(v, tracks: tracks, listName: listName)
        }
        v.finish()
        return v
    }

    /// Booklet cover (4.72" square) over the back card (5.9" × 4.6", spines at both ends), with cut lines.
    private func jewelPages(_ v: PagedPrintView, tracks: [Track], listName: String) {
        let cases = PrintModel.jewelCases(tracks, listName: listName)
        for album in cases {
            let isMix = Set(PrintModel.albums(album.tracks).map { albumKey($0.tracks[0]) }).count > 1
            let covers: [NSImage] = isMix
                ? PrintModel.coverAlbums(album.tracks).compactMap { Self.cover(for: PrintAlbum(title: "", artist: "", year: nil, tracks: [$0])) }
                : [Self.cover(for: album)].compactMap { $0 }
            v.pages.append { page in
                let front = NSRect(x: (page.width - 340) / 2, y: 6, width: 340, height: 340)
                if covers.count <= 1 || !isMix {
                    if let c = covers.first { Self.drawImage(c, in: front) } else { Self.placeholder(front, title: album.title, artist: album.artist) }
                } else {
                    let n = covers.count >= 5 ? 3 : 2
                    let cell = front.width / CGFloat(n)
                    for r in 0..<n { for c in 0..<n {
                        let img = covers[(r * n + c) % covers.count]
                        Self.drawImage(img, in: NSRect(x: front.minX + CGFloat(c) * cell, y: front.minY + CGFloat(r) * cell, width: cell, height: cell))
                    } }
                    NSColor.black.withAlphaComponent(0.55).setFill()
                    NSRect(x: front.minX, y: front.maxY - 56, width: front.width, height: 56).fill()
                    Self.text(album.title, at: NSPoint(x: front.minX + 10, y: front.maxY - 50), width: front.width - 20, font: Self.font(18, bold: true), color: .white)
                    Self.text(album.artist, at: NSPoint(x: front.minX + 10, y: front.maxY - 26), width: front.width - 20, font: Self.font(12), color: .white)
                }
                Self.cutLines(front)

                // back card
                let spine: CGFloat = 22
                let card = NSRect(x: (page.width - 425) / 2, y: front.maxY + 28, width: 425, height: 331)
                NSColor.white.setFill(); card.fill()
                Self.cutLines(card)
                for x in [card.minX + spine, card.maxX - spine] {
                    let l = NSBezierPath(); l.move(to: NSPoint(x: x, y: card.minY)); l.line(to: NSPoint(x: x, y: card.maxY))
                    l.lineWidth = 0.5; l.setLineDash([3, 3], count: 2, phase: 0); NSColor(white: 0.5, alpha: 1).setStroke(); l.stroke()
                }
                // spines: rotated text
                for (i, x) in [card.minX, card.maxX - spine].enumerated() {
                    NSGraphicsContext.saveGraphicsState()
                    let t = NSAffineTransform()
                    t.translateX(by: x + spine / 2 + 5, yBy: i == 0 ? card.maxY - 8 : card.maxY - 8)
                    t.rotate(byDegrees: -90)
                    t.concat()
                    Self.text(album.artist + " — " + album.title, at: .zero, width: card.height - 16, font: Self.font(10, bold: true))
                    NSGraphicsContext.restoreGraphicsState()
                }
                let inner = NSRect(x: card.minX + spine + 12, y: card.minY + 12, width: card.width - 2 * spine - 24, height: card.height - 24)
                Self.text(album.title, at: inner.origin, width: inner.width, font: Self.font(14, bold: true))
                Self.text(album.artist + (album.year.map { " · \($0)" } ?? ""), at: NSPoint(x: inner.minX, y: inner.minY + 19), width: inner.width,
                          font: Self.font(10), color: NSColor(white: 0.35, alpha: 1))
                let list = album.tracks
                let perCol = max(1, min(24, Int(ceil(Double(list.count) / Double(list.count > 24 ? 2 : 1)))))
                let cols = Int(ceil(Double(list.count) / Double(perCol)))
                let colW = inner.width / CGFloat(cols)
                let rowH: CGFloat = list.count > 24 ? 11 : 12.5
                let fs: CGFloat = list.count > 24 ? 7 : 8.5
                for (i, t) in list.enumerated() {
                    let c = i / perCol, r = i % perCol
                    let x = inner.minX + CGFloat(c) * colW, y = inner.minY + 46 + CGFloat(r) * rowH
                    Self.text(String(format: "%02d", i + 1), at: NSPoint(x: x, y: y), width: 16, font: Self.font(fs), color: NSColor(white: 0.45, alpha: 1))
                    Self.text(t.title, at: NSPoint(x: x + 18, y: y), width: colW - 18 - 34, font: Self.font(fs))
                    Self.text(PrintModel.time(t.duration), at: NSPoint(x: x + colW - 34 - 6, y: y), width: 34, font: Self.font(fs),
                              color: NSColor(white: 0.45, alpha: 1), align: .right)
                }
                Self.text("\(list.count) songs, \(PrintModel.time(album.duration))", at: NSPoint(x: inner.minX, y: inner.maxY - 12), width: inner.width,
                          font: Self.font(8), color: NSColor(white: 0.45, alpha: 1))
            }
        }
    }

    private func header(_ title: String, _ sub: String, in page: NSRect) {
        Self.text(title, at: NSPoint(x: 0, y: 0), width: page.width, font: Self.font(18, bold: true))
        Self.text(sub, at: NSPoint(x: 0, y: 24), width: page.width, font: Self.font(10), color: NSColor(white: 0.4, alpha: 1))
        let l = NSBezierPath(); l.move(to: NSPoint(x: 0, y: 42)); l.line(to: NSPoint(x: page.width, y: 42)); l.lineWidth = 0.75
        NSColor.black.setStroke(); l.stroke()
    }

    private func footer(_ i: Int, _ n: Int, in page: NSRect) {
        Self.text("Page \(i) of \(n)", at: NSPoint(x: 0, y: page.height - 12), width: page.width, font: Self.font(8),
                  color: NSColor(white: 0.45, alpha: 1), align: .center)
    }

    private func songPages(_ v: PagedPrintView, tracks: [Track], listName: String) {
        let rowH: CGFloat = 15
        let usable = v.pageSize.height - 60 - 22 - 16
        let first = Int((usable - 4) / rowH), rest = Int((v.pageSize.height - 22 - 24 - 16) / rowH)
        let pages = PrintModel.paginate(tracks, first: first, rest: rest)
        let sub = "\(tracks.count) song\(tracks.count == 1 ? "" : "s"), \(PrintModel.time(tracks.reduce(0) { $0 + $1.duration }))"
        for (pi, chunk) in pages.enumerated() {
            v.pages.append { page in
                var y: CGFloat = 0
                if pi == 0 { self.header(listName, sub, in: page); y = 52 } else { y = 4 }
                let w = page.width
                let cols: [(String, CGFloat, CGFloat, NSTextAlignment)] = [("Name", 0, w * 0.38, .left), ("Time", w * 0.38, w * 0.07, .right),
                                                                         ("Artist", w * 0.47, w * 0.26, .left), ("Album", w * 0.75, w * 0.25, .left)]
                for c in cols { Self.text(c.0, at: NSPoint(x: c.1, y: y), width: c.2 - 6, font: Self.font(9, bold: true), align: c.3) }
                y += rowH
                NSColor(white: 0.6, alpha: 1).setFill(); NSRect(x: 0, y: y - 2, width: w, height: 0.5).fill()
                for (i, t) in chunk.enumerated() {
                    let ry = y + CGFloat(i) * rowH
                    if i % 2 == 1 { NSColor(white: 0.95, alpha: 1).setFill(); NSRect(x: 0, y: ry - 1, width: w, height: rowH).fill() }
                    let vals = [t.title, PrintModel.time(t.duration), t.artist, t.album]
                    for (k, c) in cols.enumerated() { Self.text(vals[k], at: NSPoint(x: c.1, y: ry), width: c.2 - 6, font: Self.font(9), align: c.3) }
                }
                self.footer(pi + 1, pages.count, in: page)
            }
        }
    }

    private func albumPages(_ v: PagedPrintView, tracks: [Track], listName: String) {
        let albums = PrintModel.albums(tracks)
        let blockHeights: [Double] = albums.map { a in
            let rows = Int(ceil(Double(a.tracks.count) / 2))
            return Double(max(78, 30 + CGFloat(rows) * 11 + 12))
        }
        let first = Double(v.pageSize.height - 60 - 16), full = Double(v.pageSize.height - 8 - 16)
        let pages = PrintModel.paginateBlocks(heights: blockHeights, firstPageHeight: first, pageHeight: full)
        for (pi, idx) in pages.enumerated() {
            v.pages.append { page in
                var y: CGFloat = 4
                if pi == 0 {
                    self.header(listName, "\(albums.count) album\(albums.count == 1 ? "" : "s"), \(tracks.count) songs", in: page)
                    y = 54
                }
                for i in idx {
                    let a = albums[i]
                    let h = CGFloat(blockHeights[i])
                    let art = NSRect(x: 0, y: y, width: 64, height: 64)
                    if let c = Self.cover(for: a) { Self.drawImage(c, in: art) } else { Self.placeholder(art, title: "", artist: "") }
                    Self.text(a.title, at: NSPoint(x: 76, y: y), width: page.width - 76, font: Self.font(11, bold: true))
                    Self.text(a.artist + (a.year.map { " · \($0)" } ?? "") + " · " + PrintModel.time(a.duration), at: NSPoint(x: 76, y: y + 14),
                              width: page.width - 76, font: Self.font(9), color: NSColor(white: 0.4, alpha: 1))
                    let rows = Int(ceil(Double(a.tracks.count) / 2))
                    let colW = (page.width - 76) / 2
                    for (k, t) in a.tracks.enumerated() {
                        let c = k / rows, r = k % rows
                        let x = 76 + CGFloat(c) * colW, ty = y + 30 + CGFloat(r) * 11
                        Self.text(String(format: "%d", k + 1), at: NSPoint(x: x, y: ty), width: 16, font: Self.font(8), color: NSColor(white: 0.45, alpha: 1), align: .right)
                        Self.text(t.title, at: NSPoint(x: x + 20, y: ty), width: colW - 20 - 32, font: Self.font(8))
                        Self.text(PrintModel.time(t.duration), at: NSPoint(x: x + colW - 38, y: ty), width: 32, font: Self.font(8), color: NSColor(white: 0.45, alpha: 1), align: .right)
                    }
                    NSColor(white: 0.8, alpha: 1).setFill(); NSRect(x: 0, y: y + h - 6, width: page.width, height: 0.5).fill()
                    y += h
                }
                self.footer(pi + 1, pages.count, in: page)
            }
        }
    }

    // MARK: Printing

    /// A print info with 0.5" margins; the content size is the paper minus the margins.
    func printInfo() -> (NSPrintInfo, NSSize) {
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        info.topMargin = 36; info.bottomMargin = 36; info.leftMargin = 36; info.rightMargin = 36
        info.isHorizontallyCentered = false; info.isVerticallyCentered = false
        info.orientation = .portrait
        let size = NSSize(width: info.paperSize.width - 72, height: info.paperSize.height - 72)
        return (info, size)
    }

    /// File ▸ Print…: asks what to print, then shows the standard print panel (with its PDF preview).
    func present(tracks: [Track], listName: String) {
        guard !tracks.isEmpty else { NSSound.beep(); return }
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 260, height: 26))
        popup.addItems(withTitles: PrintStyle.allCases.map(\.displayName))
        let a = NSAlert()
        a.messageText = "Print “\(listName)”"
        a.informativeText = "\(tracks.count) song\(tracks.count == 1 ? "" : "s"). Choose what to print. A jewel case insert has the album cover and, on the back card, the song list."
        a.accessoryView = popup
        a.addButton(withTitle: "Continue")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn, let style = PrintStyle(rawValue: popup.indexOfSelectedItem) else { return }
        let (info, size) = printInfo()
        let view = makeView(style: style, tracks: tracks, listName: listName, pageSize: size)
        let op = NSPrintOperation(view: view, printInfo: info)
        op.jobTitle = "\(listName) — \(style.displayName)"
        op.showsPrintPanel = true
        op.showsProgressPanel = true
        if let w = window() { op.runModal(for: w, delegate: nil, didRun: nil, contextInfo: nil) } else { op.run() }
    }

    /// Renders to a PDF file without any panel (used by the tour and tests).
    @discardableResult
    func savePDF(style: PrintStyle, tracks: [Track], listName: String, to url: URL) -> Bool {
        let (info, size) = printInfo()
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
        let view = makeView(style: style, tracks: tracks, listName: listName, pageSize: size)
        let op = NSPrintOperation(view: view, printInfo: info)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        return op.run()
    }
}
