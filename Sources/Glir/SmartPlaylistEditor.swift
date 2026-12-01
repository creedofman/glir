import AppKit
import GlirCore

/// Target/action shim so rows can be built with closures.
final class ControlAction: NSObject {
    let handler: (NSControl) -> Void
    init(_ h: @escaping (NSControl) -> Void) { handler = h }
    @objc func fire(_ sender: Any?) { if let c = sender as? NSControl { handler(c) } }
}

private final class RuleFlippedView: NSView { override var isFlipped: Bool { true } }

/// iTunes-style smart playlist sheet: rule rows (with nested "…" groups), limit, checked-only, live updating.
@MainActor
final class SmartPlaylistEditor: NSObject {
    static var starter: SmartPlaylist {
        SmartPlaylist(rules: SmartGroup(matchAll: true, nodes: [.rule(.text(.artist, .contains, ""))]))
    }

    let window: NSWindow
    private(set) var model: SmartPlaylist
    private let store: LibraryStore
    private let editingId: Int64?
    var onDone: ((String, SmartPlaylist) -> Void)?
    var onCancel: (() -> Void)?

    private let nameField = NSTextField()
    private let rulesStack = NSStackView()
    private let limitCheck = NSButton(checkboxWithTitle: "Limit to", target: nil, action: nil)
    private let limitValue = NSTextField()
    private let limitUnit = NSPopUpButton()
    private let limitBy = NSPopUpButton()
    private let checkedOnly = NSButton(checkboxWithTitle: "Match only checked songs", target: nil, action: nil)
    private let live = NSButton(checkboxWithTitle: "Live updating", target: nil, action: nil)
    private var actions: [ControlAction] = []

    init(store: LibraryStore, name: String, smart: SmartPlaylist, editingId: Int64?) {
        self.store = store
        self.model = smart
        self.editingId = editingId
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 470), styleMask: [.titled], backing: .buffered, defer: false)
        super.init()
        window.appearance = NSAppearance(named: .aqua)
        window.title = "Smart Playlist"
        nameField.stringValue = name
        build()
        limitCheck.state = smart.limit != nil ? .on : .off
        let lim = smart.limit ?? SmartLimit(value: 25)
        limitValue.stringValue = lim.value == lim.value.rounded() ? String(Int(lim.value)) : String(lim.value)
        limitUnit.selectItem(at: SmartLimitUnit.allCases.firstIndex(of: lim.unit) ?? 0)
        limitBy.selectItem(at: SmartSelection.allCases.firstIndex(of: lim.selectedBy) ?? 0)
        checkedOnly.state = smart.matchOnlyChecked ? .on : .off
        live.state = smart.liveUpdating ? .on : .off
        updateLimitEnabled()
        rebuild()
    }

    // MARK: Layout

    private func build() {
        let root = NSView()
        window.contentView = root
        func label(_ s: String) -> NSTextField {
            let l = NSTextField(labelWithString: s); l.font = .systemFont(ofSize: 12); return l
        }
        nameField.placeholderString = "Name"
        nameField.widthAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true
        let nameRow = NSStackView(views: [label("Name:"), nameField])
        nameRow.spacing = 8

        rulesStack.orientation = .vertical
        rulesStack.alignment = .leading
        rulesStack.spacing = 6
        rulesStack.translatesAutoresizingMaskIntoConstraints = false
        let doc = RuleFlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(rulesStack)
        NSLayoutConstraint.activate([
            rulesStack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 8),
            rulesStack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 8),
            rulesStack.trailingAnchor.constraint(lessThanOrEqualTo: doc.trailingAnchor, constant: -8),
            rulesStack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -8),
        ])
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = .white
        scroll.documentView = doc
        doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true

        limitValue.widthAnchor.constraint(equalToConstant: 56).isActive = true
        for u in SmartLimitUnit.allCases { limitUnit.addItem(withTitle: u.label) }
        for s in SmartSelection.allCases { limitBy.addItem(withTitle: s.label) }
        for p in [limitUnit, limitBy] { p.controlSize = .small; p.font = .systemFont(ofSize: 11) }
        let limitAct = ControlAction { [weak self] _ in self?.updateLimitEnabled() }
        actions.append(limitAct)
        limitCheck.target = limitAct
        limitCheck.action = #selector(ControlAction.fire(_:))
        let limitRow = NSStackView(views: [limitCheck, limitValue, limitUnit, label("selected by"), limitBy])
        limitRow.spacing = 6

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelClicked))
        cancel.keyEquivalent = "\u{1b}"
        let ok = NSButton(title: "OK", target: self, action: #selector(okClicked))
        ok.keyEquivalent = "\r"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [spacer, cancel, ok])
        buttons.spacing = 10

        let main = NSStackView(views: [nameRow, scroll, limitRow, checkedOnly, live, buttons])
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
            scroll.leadingAnchor.constraint(equalTo: main.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: main.trailingAnchor),
            buttons.leadingAnchor.constraint(equalTo: main.leadingAnchor),
            buttons.trailingAnchor.constraint(equalTo: main.trailingAnchor),
        ])
    }

    private func updateLimitEnabled() {
        let on = limitCheck.state == .on
        limitValue.isEnabled = on; limitUnit.isEnabled = on; limitBy.isEnabled = on
    }

    @objc private func cancelClicked() {
        window.sheetParent?.endSheet(window)
        onCancel?()
    }

    @objc private func okClicked() {
        window.makeFirstResponder(nil)   // commit any text being edited
        var m = model
        m.matchOnlyChecked = checkedOnly.state == .on
        m.liveUpdating = live.state == .on
        if limitCheck.state == .on, let v = Double(limitValue.stringValue.trimmingCharacters(in: .whitespaces)), v > 0 {
            m.limit = SmartLimit(value: v, unit: SmartLimitUnit.allCases[max(0, limitUnit.indexOfSelectedItem)],
                                 selectedBy: SmartSelection.allCases[max(0, limitBy.indexOfSelectedItem)])
        } else {
            m.limit = nil
        }
        let name = nameField.stringValue.trimmingCharacters(in: .whitespaces)
        window.sheetParent?.endSheet(window)
        onDone?(name.isEmpty ? "untitled smart playlist" : name, m)
    }

    // MARK: Model editing

    private func withGroup(_ g: inout SmartGroup, _ path: ArraySlice<Int>, _ f: (inout SmartGroup) -> Void) {
        guard let first = path.first else { f(&g); return }
        if case .group(var sub) = g.nodes[first] {
            withGroup(&sub, path.dropFirst(), f)
            g.nodes[first] = .group(sub)
        }
    }
    private func edit(_ path: [Int], rebuild: Bool, _ f: (inout SmartGroup) -> Void) {
        withGroup(&model.rules, path[...], f)
        if rebuild { self.rebuild() }
    }
    private func editRule(_ path: [Int], _ i: Int, rebuild: Bool = false, _ f: @escaping (inout SmartRule) -> Void) {
        edit(path, rebuild: rebuild) { g in
            if case .rule(var r) = g.nodes[i] { f(&r); g.nodes[i] = .rule(r) }
        }
    }

    private func act(_ f: @escaping (NSControl) -> Void) -> ControlAction {
        let a = ControlAction(f); actions.append(a); return a
    }
    private func bind(_ c: NSControl, _ f: @escaping (NSControl) -> Void) {
        let a = act(f); c.target = a; c.action = #selector(ControlAction.fire(_:))
    }

    // MARK: Rows

    func rebuild() {
        actions.removeAll()
        // keep the limit/checkbox actions alive
        let limitAct = ControlAction { [weak self] _ in self?.updateLimitEnabled() }
        actions.append(limitAct)
        limitCheck.target = limitAct
        limitCheck.action = #selector(ControlAction.fire(_:))
        rulesStack.arrangedSubviews.forEach { rulesStack.removeArrangedSubview($0); $0.removeFromSuperview() }
        addGroupRows(model.rules, path: [], depth: 0, isRoot: true)
        window.contentView?.layoutSubtreeIfNeeded()
    }

    private func matchPopup(_ g: SmartGroup, path: [Int]) -> NSPopUpButton {
        let p = NSPopUpButton()
        p.controlSize = .small
        p.font = .systemFont(ofSize: 11)
        p.addItems(withTitles: ["all", "any"])
        p.selectItem(at: g.matchAll ? 0 : 1)
        bind(p) { [weak self] c in
            let all = (c as! NSPopUpButton).indexOfSelectedItem == 0
            self?.edit(path, rebuild: false) { $0.matchAll = all }
        }
        return p
    }

    private func indent(_ depth: Int) -> NSView {
        let v = NSView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.widthAnchor.constraint(equalToConstant: CGFloat(depth) * 26).isActive = true
        return v
    }

    private func addGroupRows(_ g: SmartGroup, path: [Int], depth: Int, isRoot: Bool) {
        let head = NSTextField(labelWithString: isRoot ? "Match" : "Match")
        head.font = .systemFont(ofSize: 11)
        let rest = NSTextField(labelWithString: "of the following rules:")
        rest.font = .systemFont(ofSize: 11)
        var views: [NSView] = depth > 0 ? [indent(depth)] : []
        views += [head, matchPopup(g, path: path), rest]
        if !isRoot {
            let rm = smallButton("minus", "Remove this group") { [weak self] in
                self?.edit(Array(path.dropLast()), rebuild: true) { $0.nodes.remove(at: path.last!) }
            }
            views.append(rm)
        }
        rulesStack.addArrangedSubview(row(views))
        for (i, node) in g.nodes.enumerated() {
            switch node {
            case .rule(let r): addRuleRow(r, path: path, index: i, depth: depth + 1, count: g.nodes.count, isRoot: isRoot)
            case .group(let sub): addGroupRows(sub, path: path + [i], depth: depth + 1, isRoot: false)
            }
        }
        if g.nodes.isEmpty {
            let add = smallButton("plus", "Add a rule") { [weak self] in
                self?.edit(path, rebuild: true) { $0.nodes.append(.rule(.text(.artist, .contains, ""))) }
            }
            rulesStack.addArrangedSubview(row([indent(depth + 1), add]))
        }
    }

    private func row(_ views: [NSView]) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .horizontal
        s.spacing = 6
        s.alignment = .centerY
        return s
    }

    private func smallButton(_ symbol: String, _ tip: String, _ f: @escaping () -> Void) -> NSButton {
        let b = NSButton(image: NSImage(systemSymbolName: symbol + ".circle", accessibilityDescription: tip) ?? NSImage(),
                         target: nil, action: nil)
        b.isBordered = false
        b.toolTip = tip
        b.imageScaling = .scaleProportionallyUpOrDown
        b.widthAnchor.constraint(equalToConstant: 20).isActive = true
        b.heightAnchor.constraint(equalToConstant: 20).isActive = true
        bind(b) { _ in f() }
        return b
    }

    private func popup(_ items: [String], selected: Int, width: CGFloat? = nil, _ f: @escaping (Int) -> Void) -> NSPopUpButton {
        let p = NSPopUpButton()
        p.controlSize = .small
        p.font = .systemFont(ofSize: 11)
        p.addItems(withTitles: items)
        p.selectItem(at: max(0, selected))
        if let width { p.widthAnchor.constraint(equalToConstant: width).isActive = true }
        bind(p) { c in f((c as! NSPopUpButton).indexOfSelectedItem) }
        return p
    }

    private func textField(_ s: String, width: CGFloat, _ f: @escaping (String) -> Void) -> NSTextField {
        let t = NSTextField(string: s)
        t.controlSize = .small
        t.font = .systemFont(ofSize: 11)
        t.widthAnchor.constraint(equalToConstant: width).isActive = true
        t.isContinuous = true   // update the model as the user types
        bind(t) { c in f(c.stringValue) }
        return t
    }

    private func datePicker(_ d: Date, _ f: @escaping (Date) -> Void) -> NSDatePicker {
        let p = NSDatePicker()
        p.datePickerStyle = .textField
        p.datePickerElements = .yearMonthDay
        p.controlSize = .small
        p.font = .systemFont(ofSize: 11)
        p.dateValue = d.timeIntervalSince1970 == 0 ? Date() : d
        bind(p) { c in f((c as! NSDatePicker).dateValue) }
        return p
    }

    static func formatDuration(_ s: Double) -> String {
        let t = Int(s.rounded()); return String(format: "%d:%02d", t / 60, t % 60)
    }
    static func parseDuration(_ s: String) -> Double {
        let parts = s.split(separator: ":").map { Double($0.trimmingCharacters(in: .whitespaces)) ?? 0 }
        return parts.count == 2 ? parts[0] * 60 + parts[1] : (parts.first ?? 0)
    }

    private func addRuleRow(_ r: SmartRule, path: [Int], index i: Int, depth: Int, count: Int, isRoot: Bool) {
        var views: [NSView] = [indent(depth)]
        let fields = SmartField.allCases
        views.append(popup(fields.map(\.label), selected: fields.firstIndex(of: r.field) ?? 0, width: 120) { [weak self] n in
            let f = fields[n]
            self?.editRule(path, i, rebuild: true) { r in
                r.field = f
                if !f.operators.contains(r.op) { r.op = f.operators[0] }
                if f == .kind, r.text != MediaKind.music, r.text != MediaKind.audiobook { r.text = MediaKind.music }
                if f == .playlist, r.playlistId == 0 { r.playlistId = self?.playlistChoices().first?.id ?? 0 }
            }
        })
        let ops = r.field.operators
        views.append(popup(ops.map(\.label), selected: ops.firstIndex(of: r.op) ?? 0, width: 140) { [weak self] n in
            self?.editRule(path, i, rebuild: true) { $0.op = ops[n] }
        })
        views += valueViews(r, path: path, index: i)
        let spacer = NSView()
        views.append(spacer)
        let canRemove = !(isRoot && count == 1)
        let minus = smallButton("minus", "Remove this rule") { [weak self] in
            self?.edit(path, rebuild: true) { $0.nodes.remove(at: i) }
        }
        minus.isEnabled = canRemove
        let plus = smallButton("plus", "Add a rule") { [weak self] in
            self?.edit(path, rebuild: true) { $0.nodes.insert(.rule(.text(.artist, .contains, "")), at: i + 1) }
        }
        let group = NSButton(title: "…", target: nil, action: nil)
        group.isBordered = false
        group.toolTip = "Add a group of rules"
        group.font = .boldSystemFont(ofSize: 14)
        bind(group) { [weak self] _ in
            self?.edit(path, rebuild: true) {
                $0.nodes.insert(.group(SmartGroup(matchAll: true, nodes: [.rule(.text(.artist, .contains, ""))])), at: i + 1)
            }
        }
        views += [minus, plus, group]
        rulesStack.addArrangedSubview(row(views))
    }

    private func playlistChoices() -> [Playlist] {
        store.playlists.filter { !$0.isFolder && $0.id != editingId }
    }

    private func valueViews(_ r: SmartRule, path: [Int], index i: Int) -> [NSView] {
        func label(_ s: String) -> NSTextField { let l = NSTextField(labelWithString: s); l.font = .systemFont(ofSize: 11); return l }
        switch r.field.type {
        case .text:
            return [textField(r.text, width: 230) { [weak self] s in self?.editRule(path, i) { $0.text = s } }]
        case .number:
            if r.field == .rating {
                let stars = ["no stars", "★", "★★", "★★★", "★★★★", "★★★★★"]
                func pop(_ v: Double, _ set: @escaping (inout SmartRule, Double) -> Void) -> NSPopUpButton {
                    popup(stars, selected: Int((v / 20).rounded()), width: 90) { [weak self] n in
                        self?.editRule(path, i) { set(&$0, Double(n) * 20) }
                    }
                }
                var v: [NSView] = [pop(r.number) { $0.number = $1 }]
                if r.op == .inRange { v += [label("to"), pop(r.number2) { $0.number2 = $1 }] }
                return v
            }
            let isTime = r.field == .duration
            func text(_ n: Double) -> String { isTime ? Self.formatDuration(n) : String(Int(n)) }
            func parse(_ s: String) -> Double { isTime ? Self.parseDuration(s) : (Double(s.trimmingCharacters(in: .whitespaces)) ?? 0) }
            var v: [NSView] = [textField(text(r.number), width: r.op == .inRange ? 70 : 100) { [weak self] s in
                self?.editRule(path, i) { $0.number = parse(s) } }]
            if r.op == .inRange {
                v += [label("to"), textField(text(r.number2), width: 70) { [weak self] s in
                    self?.editRule(path, i) { $0.number2 = parse(s) } }]
            }
            if isTime { v.append(label("m:ss")) }
            return v
        case .date:
            switch r.op {
            case .inTheLast, .notInTheLast:
                let units = SmartTimeUnit.allCases
                return [textField(String(r.amount), width: 50) { [weak self] s in self?.editRule(path, i) { $0.amount = max(1, Int(s) ?? 1) } },
                        popup(units.map(\.label), selected: units.firstIndex(of: r.unit) ?? 0, width: 90) { [weak self] n in
                            self?.editRule(path, i) { $0.unit = units[n] } }]
            case .inRange:
                return [datePicker(r.date) { [weak self] d in self?.editRule(path, i) { $0.date = d } }, label("to"),
                        datePicker(r.date2) { [weak self] d in self?.editRule(path, i) { $0.date2 = d } }]
            default:
                return [datePicker(r.date) { [weak self] d in self?.editRule(path, i) { $0.date = d } }]
            }
        case .kind:
            let kinds = [MediaKind.music, MediaKind.audiobook]
            return [popup(["Music", "Audiobook"], selected: kinds.firstIndex(of: r.text) ?? 0, width: 110) { [weak self] n in
                self?.editRule(path, i) { $0.text = kinds[n] } }]
        case .playlist:
            let lists = playlistChoices()
            guard !lists.isEmpty else { return [label("(no playlists)")] }
            return [popup(lists.map(\.name), selected: lists.firstIndex { $0.id == r.playlistId } ?? 0, width: 180) { [weak self] n in
                self?.editRule(path, i) { $0.playlistId = lists[n].id ?? 0 } }]
        case .bool:
            return []
        }
    }
}

/// View ▸ View Options…: columns, sort and grouping for the selected source.
@MainActor
final class ViewOptionsSheet: NSObject {
    let window: NSWindow
    var onDone: ((ViewOptions) -> Void)?
    var onCancel: (() -> Void)?
    private var checks: [(id: String, button: NSButton)] = []
    private let groupPopup = NSPopUpButton()
    private let sortPopup = NSPopUpButton()
    private let ascending = NSButton(checkboxWithTitle: "Ascending", target: nil, action: nil)
    private let current: ViewOptions
    private let sortable: [TrackListController.ColumnSpec]

    init(current: ViewOptions, grouping: ViewOptions.Grouping) {
        self.current = current
        sortable = TrackListController.columns.filter { $0.sortable }
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        super.init()
        window.appearance = NSAppearance(named: .aqua)
        window.title = "View Options"
        let root = NSView()
        window.contentView = root

        func label(_ s: String, bold: Bool = false) -> NSTextField {
            let l = NSTextField(labelWithString: s); l.font = bold ? .boldSystemFont(ofSize: 12) : .systemFont(ofSize: 12); return l
        }
        let visible = Set(current.columns ?? [])
        let specs = TrackListController.columns.filter { !TrackListController.fixedColumns.contains($0.id) }
        var colViews: [NSView] = []
        for s in specs {
            let b = NSButton(checkboxWithTitle: s.title, target: nil, action: nil)
            b.controlSize = .small
            b.font = .systemFont(ofSize: 11)
            b.state = visible.contains(s.id) ? .on : .off
            checks.append((s.id, b))
            colViews.append(b)
        }
        // two columns of checkboxes
        let half = (colViews.count + 1) / 2
        let left = NSStackView(views: Array(colViews[..<half])), right = NSStackView(views: Array(colViews[half...]))
        for s in [left, right] { s.orientation = .vertical; s.alignment = .leading; s.spacing = 4 }
        let grid = NSStackView(views: [left, right])
        grid.orientation = .horizontal; grid.alignment = .top; grid.spacing = 40

        groupPopup.addItems(withTitles: ViewOptions.Grouping.allCases.map(\.label))
        groupPopup.selectItem(at: ViewOptions.Grouping.allCases.firstIndex(of: grouping) ?? 0)
        sortPopup.addItem(withTitle: "Playlist order / none")
        sortPopup.addItems(withTitles: sortable.map(\.title))
        let first = current.sort?.first
        sortPopup.selectItem(at: first.flatMap { f in sortable.firstIndex { $0.id == f.key }.map { $0 + 1 } } ?? 0)
        ascending.state = (first?.ascending ?? true) ? .on : .off
        let groupRow = NSStackView(views: [label("Group by:"), groupPopup]); groupRow.spacing = 8
        let sortRow = NSStackView(views: [label("Sort by:"), sortPopup, ascending]); sortRow.spacing = 8

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelClicked))
        cancel.keyEquivalent = "\u{1b}"
        let ok = NSButton(title: "OK", target: self, action: #selector(okClicked))
        ok.keyEquivalent = "\r"
        let spacer = NSView(); spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [spacer, cancel, ok]); buttons.spacing = 10

        let main = NSStackView(views: [label("Show Columns", bold: true), grid, groupRow, sortRow, buttons])
        main.orientation = .vertical; main.alignment = .leading; main.spacing = 12
        main.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(main)
        NSLayoutConstraint.activate([
            main.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            main.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            main.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            main.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            buttons.leadingAnchor.constraint(equalTo: main.leadingAnchor),
            buttons.trailingAnchor.constraint(equalTo: main.trailingAnchor),
        ])
    }

    @objc private func cancelClicked() { window.sheetParent?.endSheet(window); onCancel?() }

    @objc private func okClicked() {
        let on = Set(checks.filter { $0.button.state == .on }.map(\.id))
        let kept = (current.columns ?? []).filter { on.contains($0) }
        let added = checks.map(\.id).filter { on.contains($0) && !kept.contains($0) }
        let n = sortPopup.indexOfSelectedItem
        let sort: [ViewOptions.Sort] = n <= 0 ? [] : [.init(key: sortable[n - 1].id, ascending: ascending.state == .on)]
        let g = ViewOptions.Grouping.allCases[max(0, groupPopup.indexOfSelectedItem)]
        window.sheetParent?.endSheet(window)
        onDone?(ViewOptions(columns: kept + added, sort: sort, grouping: g))
    }
}
