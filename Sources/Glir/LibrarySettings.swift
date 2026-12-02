import AppKit
import GlirCore

/// Starts Glir again after it quits (used after the library location changes).
enum Relauncher {
    static func relaunch() {
        guard !LibraryPaths.isTestMode else { return }
        let app = Bundle.main.bundleURL
        guard app.pathExtension == "app" else { NSApp.terminate(nil); return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Waits for this process to exit, then opens the bundle again.
        p.arguments = ["-c", "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$1\"", "sh", app.path]
        try? p.run()
        NSApp.terminate(nil)
    }
}

private final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock(); private var v = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return v }
    func set() { lock.lock(); v = true; lock.unlock() }
}

/// Settings ▸ Library: where the library lives, and choosing, creating or moving it.
@MainActor
final class LibrarySettingsPane: NSObject {
    var store: LibraryStore!
    weak var window: NSWindow?

    private let pathField = NSTextField(labelWithString: "")
    private let infoField = NSTextField(labelWithString: "")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let showButton = NSButton(title: "Show in Finder", target: nil, action: nil)
    private let chooseButton = NSButton(title: "Choose Library…", target: nil, action: nil)
    private let newButton = NSButton(title: "Create New Library…", target: nil, action: nil)
    private let defaultButton = NSButton(title: "Use Default Library", target: nil, action: nil)
    private let moveButton = NSButton(title: "Move Library…", target: nil, action: nil)

    /// GLIR_DEMO_SETTINGS_LIBRARY=1 shows the section as it looks for a normal run, with a made-up path; buttons do nothing.
    private var demo: Bool { ProcessInfo.processInfo.environment["GLIR_DEMO_SETTINGS_LIBRARY"] == "1" }
    private var fixedByEnvironment: Bool { LibraryPaths.isTestMode && !demo }

    private func note(_ s: String) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: s)
        l.font = .systemFont(ofSize: 11); l.textColor = .secondaryLabelColor
        l.preferredMaxLayoutWidth = 480
        return l
    }

    func build() -> NSView {
        let head = NSTextField(labelWithString: "Library folder"); head.font = .boldSystemFont(ofSize: 12)
        pathField.isSelectable = true
        pathField.lineBreakMode = .byTruncatingMiddle
        pathField.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        pathField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        infoField.font = .systemFont(ofSize: 11); infoField.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 11); status.textColor = .systemOrange
        status.preferredMaxLayoutWidth = 480
        for (b, a) in [(showButton, #selector(showInFinder)), (chooseButton, #selector(choose)), (newButton, #selector(createNew)),
                       (defaultButton, #selector(useDefault)), (moveButton, #selector(moveLibrary))] {
            b.target = self; b.action = a; b.bezelStyle = .rounded
        }
        let row1 = NSStackView(views: [showButton, chooseButton, newButton]); row1.spacing = 8
        let row2 = NSStackView(views: [defaultButton, moveButton]); row2.spacing = 8
        let stack = NSStackView(views: [head, pathField, infoField, status, row1, row2,
            note("Your music, playlists and settings for this library live in this folder. Changes take effect after Glir relaunches. You can also hold Option while Glir starts to choose a library."),
            note("Move Library… copies everything to an empty folder (for example on an external drive), checks the copy, and only then asks whether to put the original in the Trash.")])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 10
        stack.setCustomSpacing(18, after: infoField)
        stack.setCustomSpacing(18, after: status)
        pathField.widthAnchor.constraint(equalToConstant: 500).isActive = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView()
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -20),
        ])
        load()
        return root
    }

    func load() {
        let path = demo ? "/Volumes/Music Drive/Glir Library" : LibraryPaths.root.path
        pathField.stringValue = path
        pathField.toolTip = path
        if let s = store {
            let bytes = s.tracks.reduce(Int64(0)) { $0 + $1.fileSize }
            let n = s.tracks.count
            infoField.stringValue = "\(n) item\(n == 1 ? "" : "s") · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"
        }
        if demo { infoField.stringValue = "4,812 items · 31.4 GB" }
        let fixed = fixedByEnvironment
        status.stringValue = fixed ? "The library location is fixed by the GLIR_LIBRARY_ROOT environment variable in this session, so it can't be changed here." : ""
        status.isHidden = !fixed
        for b in [chooseButton, newButton, moveButton] { b.isEnabled = !fixed }
        showButton.isEnabled = true
        defaultButton.isEnabled = !fixed && (demo || LibraryPaths.customRootPath != nil)
    }

    // MARK: Actions

    @objc private func showInFinder() {
        guard !demo else { return }
        NSWorkspace.shared.activateFileViewerSelecting([LibraryPaths.root])
    }

    @objc private func choose() {
        guard !fixedByEnvironment, !demo, let url = Housekeeping.pickExistingLibrary() else { return }
        applyNewRoot(url)
    }

    @objc private func createNew() {
        guard !fixedByEnvironment, !demo, let url = Housekeeping.pickNewLibraryFolder() else { return }
        applyNewRoot(url)
    }

    @objc private func useDefault() {
        guard !fixedByEnvironment, !demo else { return }
        applyNewRoot(nil)
    }

    private func applyNewRoot(_ url: URL?) {
        if let url { try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        LibraryPaths.setCustomRoot(url)
        load()
        offerRelaunch()
    }

    private func offerRelaunch() {
        let a = NSAlert()
        a.messageText = "Glir needs to relaunch to use the new library"
        a.informativeText = "Until then, Glir keeps using the current library."
        a.addButton(withTitle: "Relaunch Now")
        a.addButton(withTitle: "Later")
        let done: (NSApplication.ModalResponse) -> Void = { r in if r == .alertFirstButtonReturn { Relauncher.relaunch() } }
        if let w = window, w.isVisible { a.beginSheetModal(for: w, completionHandler: done) } else { done(a.runModal()) }
    }

    // MARK: Move

    @objc private func moveLibrary() {
        guard !fixedByEnvironment, !demo else { return }
        let source = LibraryPaths.root
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.prompt = "Move Here"
        p.message = "Choose an empty folder (or create one) to move the library to"
        guard p.runModal() == .OK, let dest = p.url else { return }
        let plan: LibraryMove.Plan
        do {
            plan = try LibraryMove.plan(source: source, destination: dest)
            try LibraryMove.checkSpace(plan)
        } catch { NSAlert(error: error).runModal(); return }
        let size = ByteCountFormatter.string(fromByteCount: plan.totalBytes, countStyle: .file)
        let a = NSAlert()
        a.messageText = "Move the library to “\(dest.lastPathComponent)”?"
        a.informativeText = "\(plan.fileCount) files (\(size)) will be copied to:\n\(dest.path)\n\nGlir checks the copy before anything else happens, then asks whether to remove the original. If something goes wrong, the original is left as it is."
        a.addButton(withTitle: "Move Library"); a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        runCopy(plan)
    }

    private func runCopy(_ plan: LibraryMove.Plan) {
        let cancel = CancelFlag()
        let bar = NSProgressIndicator(); bar.isIndeterminate = false; bar.minValue = 0; bar.maxValue = Double(max(plan.totalBytes, 1))
        bar.style = .bar
        let label = NSTextField(labelWithString: "Copying the library…")
        let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 110), styleMask: [.titled], backing: .buffered, defer: false)
        let stack = NSStackView(views: [label, bar, cancelButton]); stack.orientation = .vertical; stack.spacing = 12; stack.alignment = .centerX
        stack.translatesAutoresizingMaskIntoConstraints = false
        bar.widthAnchor.constraint(equalToConstant: 340).isActive = true
        sheet.contentView = NSView()
        sheet.contentView!.addSubview(stack)
        NSLayoutConstraint.activate([stack.centerXAnchor.constraint(equalTo: sheet.contentView!.centerXAnchor),
                                     stack.centerYAnchor.constraint(equalTo: sheet.contentView!.centerYAnchor)])
        let h = CancelHandler { cancel.set(); cancelButton.isEnabled = false; label.stringValue = "Cancelling…" }
        cancelButton.target = h; cancelButton.action = #selector(CancelHandler.fire)
        objc_setAssociatedObject(sheet, "h", h, .OBJC_ASSOCIATION_RETAIN)
        if let w = window { w.beginSheet(sheet) } else { sheet.center(); sheet.makeKeyAndOrderFront(nil) }
        let db = store.db
        Task {
            let result: Result<Void, Error> = await Task.detached {
                do {
                    try LibraryMove.copy(plan, shouldCancel: { cancel.isSet }, beforeDatabaseCopy: { try? db.checkpoint() },
                                         progress: { done in DispatchQueue.main.async { bar.doubleValue = Double(done) } })
                    return .success(())
                } catch { return .failure(error) }
            }.value
            if let w = window { w.endSheet(sheet) }
            sheet.orderOut(nil)
            switch result {
            case .failure(let e): NSAlert(error: e).runModal()
            case .success: finishMove(plan)
            }
        }
    }

    private func finishMove(_ plan: LibraryMove.Plan) {
        let a = NSAlert()
        a.messageText = "The library was copied and checked"
        a.informativeText = "Use the copy in “\(plan.destination.lastPathComponent)” from now on? You can put the original in the Trash, or keep it."
        a.addButton(withTitle: "Use New Library, Trash Original")
        a.addButton(withTitle: "Use New Library, Keep Original")
        a.addButton(withTitle: "Cancel and Remove the Copy")
        let r = a.runModal()
        switch r {
        case .alertFirstButtonReturn, .alertSecondButtonReturn:
            let trash = r == .alertFirstButtonReturn
            LibraryPaths.setCustomRoot(plan.destination)
            if trash {
                do { try FileManager.default.trashItem(at: plan.source, resultingItemURL: nil) }
                catch { NSAlert(error: error).runModal() }
            }
            load()
            offerRelaunch()
        default:
            LibraryMove.cleanup(plan)
        }
    }
}

private final class CancelHandler: NSObject {
    let action: () -> Void
    init(_ a: @escaping () -> Void) { action = a }
    @objc func fire() { action() }
}
