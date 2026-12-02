import AppKit
import GlirCore

/// Optional menu-bar item (Settings ▸ Show Glir in the menu bar): current song plus transport controls.
/// (A Notification Center widget needs a WidgetKit extension with a developer signature; see README.)
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    private let player: PlayerController
    private var item: NSStatusItem?
    var onShowMain: (() -> Void)?
    var onMini: (() -> Void)?

    init(player: PlayerController) {
        self.player = player
        super.init()
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(update), name: .playerStateChanged, object: nil)
        nc.addObserver(self, selector: #selector(update), name: .radioChanged, object: nil)
        nc.addObserver(self, selector: #selector(apply), name: .extrasSettingsChanged, object: nil)
        apply()
    }

    @objc func apply() {
        if Prefs.menuBarItem {
            guard item == nil else { update(); return }
            let i = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            i.menu = NSMenu()
            i.menu?.delegate = self
            item = i
            update()
        } else if let i = item {
            NSStatusBar.system.removeStatusItem(i)
            item = nil
        }
    }

    var isVisible: Bool { item != nil }
    var title: String { item?.button?.title ?? "" }

    @objc private func update() {
        guard let b = item?.button else { return }
        let radio = RadioPlayer.shared
        b.image = NSImage(systemSymbolName: radio.transportIsPlaying ? "play.fill" : "music.note", accessibilityDescription: "Glir")
        b.image?.isTemplate = true
        if radio.isActive, let st = radio.station {
            let s = radio.nowPlaying.isEmpty ? st.name : radio.nowPlaying
            b.title = " " + (s.count > 34 ? String(s.prefix(33)) + "…" : s)
            b.imagePosition = .imageLeading
        } else if let t = player.currentTrack {
            let s = t.artist.isEmpty ? t.title : "\(t.title) — \(t.artist)"
            b.title = " " + (s.count > 34 ? String(s.prefix(33)) + "…" : s)
            b.imagePosition = .imageLeading
        } else {
            b.title = ""
            b.imagePosition = .imageOnly
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let radio = RadioPlayer.shared
        let head = NSMenuItem(title: radio.station.map { radio.nowPlaying.isEmpty ? $0.name : "\(radio.nowPlaying) — \($0.name)" } ?? player.currentTrack.map { "\($0.title)" + ($0.artist.isEmpty ? "" : " — \($0.artist)") } ?? "Not Playing", action: nil, keyEquivalent: "")
        head.isEnabled = false
        menu.addItem(head)
        menu.addItem(.separator())
        func add(_ t: String, _ a: Selector) { let m = NSMenuItem(title: t, action: a, keyEquivalent: ""); m.target = self; menu.addItem(m) }
        add(radio.transportIsPlaying ? "Pause" : "Play", #selector(playPause))
        add("Next", #selector(next))
        add("Previous", #selector(previous))
        menu.addItem(.separator())
        add("Show Glir", #selector(showMain))
        add("MiniPlayer", #selector(mini))
    }

    @objc private func playPause() { RadioPlayer.shared.transportToggle() }
    @objc private func next() { player.next() }
    @objc private func previous() { player.previous() }
    @objc private func showMain() { onShowMain?() }
    @objc private func mini() { onMini?() }
}
