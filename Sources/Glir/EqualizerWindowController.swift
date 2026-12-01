import AppKit
import GlirCore

/// View ▸ Show Equalizer: ten band sliders, preamp, preset menu, On switch. Brushed-metal like the main window.
@MainActor
final class EqualizerWindowController: NSWindowController {
    private let enabled = NSButton(checkboxWithTitle: "On", target: nil, action: nil)
    private let presets = NSPopUpButton()
    private var sliders: [NSSlider] = []
    private let preamp = NSSlider(value: 0, minValue: -12, maxValue: 12, target: nil, action: nil)

    init() {
        let w = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 270),
                        styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
        w.title = "Equalizer"
        w.isFloatingPanel = true
        w.hidesOnDeactivate = false
        w.appearance = NSAppearance(named: .aqua)
        w.setFrameAutosaveName("GlirEqualizer")
        super.init(window: w)
        build()
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: .soundSettingsChanged, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    func toggle() {
        if window?.isVisible == true { window?.orderOut(nil) } else { refresh(); showWindow(nil) }
    }

    private func slider(min lo: Double, max hi: Double, tag: Int) -> NSSlider {
        let s = NSSlider(value: 0, minValue: lo, maxValue: hi, target: self, action: #selector(sliderMoved(_:)))
        s.isVertical = true
        s.tag = tag
        s.numberOfTickMarks = 3
        s.allowsTickMarkValuesOnly = false
        s.translatesAutoresizingMaskIntoConstraints = false
        s.heightAnchor.constraint(equalToConstant: 130).isActive = true
        return s
    }

    private func column(_ s: NSSlider, _ title: String) -> NSStackView {
        let l = Theme.etchedLabel(title, size: 10)
        l.alignment = .center
        let c = NSStackView(views: [s, l])
        c.orientation = .vertical
        c.spacing = 4
        c.alignment = .centerX
        return c
    }

    private func build() {
        let root = MetalBackgroundView()
        window!.contentView = root

        enabled.target = self
        enabled.action = #selector(toggled)
        presets.addItems(withTitles: ["Manual"] + Equalizer.presetNames)
        presets.target = self
        presets.action = #selector(presetPicked)
        presets.controlSize = .small
        let top = NSStackView(views: [enabled, presets])
        top.spacing = 12

        preamp.isVertical = true
        preamp.target = self
        preamp.action = #selector(preampMoved)
        preamp.numberOfTickMarks = 3
        preamp.translatesAutoresizingMaskIntoConstraints = false
        preamp.heightAnchor.constraint(equalToConstant: 130).isActive = true
        var cols = [column(preamp, "Preamp")]
        let divider = NSBox(); divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.widthAnchor.constraint(equalToConstant: 1).isActive = true
        cols.append(NSStackView(views: [divider]))
        for i in 0..<10 {
            let s = slider(min: -Equalizer.range, max: Equalizer.range, tag: i)
            sliders.append(s)
            cols.append(column(s, Equalizer.bandLabels[i] + " Hz"))
        }
        let row = NSStackView(views: cols)
        row.spacing = 14
        row.alignment = .top
        let scale = Theme.etchedLabel("+12 dB  …  0  …  −12 dB", size: 10)

        for v in [top, row, scale] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            top.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            row.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 14),
            row.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            scale.topAnchor.constraint(equalTo: row.bottomAnchor, constant: 6),
            scale.centerXAnchor.constraint(equalTo: root.centerXAnchor),
        ])
        refresh()
    }

    @objc func refresh() {
        enabled.state = Prefs.eqEnabled ? .on : .off
        let g = Prefs.eqGains
        for (i, s) in sliders.enumerated() { s.doubleValue = g[i]; s.isEnabled = true }
        preamp.doubleValue = Prefs.eqPreamp
        if let p = Equalizer.matchingPreset(g) { presets.selectItem(withTitle: p.name) } else { presets.selectItem(withTitle: "Manual") }
    }

    private func changed() { NotificationCenter.default.post(name: .soundSettingsChanged, object: nil) }

    @objc private func toggled() { Prefs.eqEnabled = enabled.state == .on; changed() }

    @objc private func presetPicked() {
        guard let t = presets.titleOfSelectedItem, let p = Equalizer.preset(named: t) else { return }
        Prefs.eqGains = p.gains
        Prefs.eqEnabled = true      // choosing a preset turns the equalizer on, like iTunes
        changed()
    }

    @objc private func sliderMoved(_ s: NSSlider) {
        var g = Prefs.eqGains
        g[s.tag] = (s.doubleValue * 2).rounded() / 2
        Prefs.eqGains = g
        changed()
    }

    @objc private func preampMoved() { Prefs.eqPreamp = (preamp.doubleValue * 2).rounded() / 2; changed() }
}
