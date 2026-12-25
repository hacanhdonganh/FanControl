import AppKit

/// Main window, laid out like Macs Fan Control: preset bar + fan table on the left, sensor table on
/// the right (draggable divider; the left pane keeps its width), buttons along the bottom.
/// A plain AppKit window, so the native title bar gives the centred title, active/inactive colours
/// and window dragging for free.
@MainActor final class MainWindow: NSObject, NSWindowDelegate, NSSplitViewDelegate {
    let window: NSWindow
    private let fanTable = FanTable()
    private let sensorTable = SensorTable()
    private let preset = NSPopUpButton(frame: .zero, pullsDown: false)
    private let helperNote = NSTextField(labelWithString: "")
    private let helperButton = NSButton(title: "Allow…", target: nil, action: nil)

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 729, height: 247),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = Theme.windowTitle
        window.colorSpace = .deviceRGB          // draw colours exactly as written, like Macs Fan Control
        window.backgroundColor = Theme.windowBG
        window.contentMinSize = NSSize(width: 729, height: 243)   // + title bar = 275, like Macs Fan Control
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setFrameAutosaveName("MainWindow")
        centerTitle(window)
        build()
        fanTable.onCustom = { id in
            let st = AppState.shared
            st.ensureTemps()
            CustomDialog.show(fan: st.fans[id], setting: st.settings[id], sensorNames: st.temps.map(\.name)) {
                AppState.shared.settings[id] = $0
            }
        }
        AppState.shared.observe { [weak self] in self?.refresh() }
        refresh(force: true)
    }

    func windowDidChangeOcclusionState(_ n: Notification) {
        AppState.shared.fullRead = window.occlusionState.contains(.visible)
    }
    func windowWillClose(_ n: Notification) { AppState.shared.fullRead = false }

    func show() {
        AppState.shared.daemon.refreshStatus()
        AppState.shared.fullRead = true
        refresh(force: true)
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private func build() {
        let content = NSView()
        window.contentView = content

        // Left pane
        let left = NSView()
        let presetLabel = label("Active preset:", size: 11, weight: .semibold)
        preset.controlSize = .small
        preset.target = self
        preset.action = #selector(presetChanged)
        let more = NSPopUpButton(frame: .zero, pullsDown: true)
        more.controlSize = .small
        more.addItem(withTitle: "")
        more.item(at: 0)?.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: nil)
        more.addItems(withTitles: ["New preset…", "Edit presets…"])
        more.item(at: 1)?.target = self; more.item(at: 1)?.action = #selector(newPreset)
        more.item(at: 2)?.target = self; more.item(at: 2)?.action = #selector(editPresets)
        pin(presetLabel, in: left) { v, p in [v.centerYAnchor.constraint(equalTo: p.topAnchor, constant: 22)] }
        pin(preset, in: left) { v, p in [v.leadingAnchor.constraint(equalTo: presetLabel.trailingAnchor, constant: 8),
                                         v.centerYAnchor.constraint(equalTo: presetLabel.centerYAnchor), v.widthAnchor.constraint(equalToConstant: 165),
                                         v.centerXAnchor.constraint(equalTo: p.centerXAnchor, constant: 10)] }
        pin(more, in: left) { v, p in [v.leadingAnchor.constraint(equalTo: preset.trailingAnchor, constant: 10),
                                       v.centerYAnchor.constraint(equalTo: presetLabel.centerYAnchor), v.widthAnchor.constraint(equalToConstant: 44)] }
        pin(fanTable.scroll, in: left) { v, p in [v.topAnchor.constraint(equalTo: p.topAnchor, constant: 45), v.leadingAnchor.constraint(equalTo: p.leadingAnchor, constant: 10),
                                                  v.trailingAnchor.constraint(equalTo: p.trailingAnchor), v.bottomAnchor.constraint(equalTo: p.bottomAnchor)] }
        helperNote.font = .systemFont(ofSize: 11)
        helperNote.textColor = Theme.dimText
        helperButton.controlSize = .small
        helperButton.target = self
        helperButton.action = #selector(allowHelper)
        pin(helperNote, in: left) { v, p in [v.leadingAnchor.constraint(equalTo: p.leadingAnchor, constant: 20), v.bottomAnchor.constraint(equalTo: p.bottomAnchor, constant: -10)] }
        pin(helperButton, in: left) { v, p in [v.leadingAnchor.constraint(equalTo: helperNote.trailingAnchor, constant: 8), v.centerYAnchor.constraint(equalTo: helperNote.centerYAnchor)] }

        // Right pane
        let right = NSView()
        let sensorsLabel = label("Temperature sensors:", size: 11, weight: .semibold)
        pin(sensorsLabel, in: right) { v, p in [v.centerXAnchor.constraint(equalTo: p.centerXAnchor), v.centerYAnchor.constraint(equalTo: p.topAnchor, constant: 22)] }
        pin(sensorTable.scroll, in: right) { v, p in [v.topAnchor.constraint(equalTo: p.topAnchor, constant: 45), v.leadingAnchor.constraint(equalTo: p.leadingAnchor, constant: 6),
                                                      v.trailingAnchor.constraint(equalTo: p.trailingAnchor, constant: -12), v.bottomAnchor.constraint(equalTo: p.bottomAnchor)] }

        let split = InvisibleSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self
        split.addArrangedSubview(left)
        split.addArrangedSubview(right)
        split.setHoldingPriority(.defaultHigh, forSubviewAt: 0)     // left keeps its width on resize
        split.setHoldingPriority(.defaultLow, forSubviewAt: 1)
        split.autosaveName = "MainSplit"

        // Footer
        let hide = NSButton(title: "Hide to menu bar", target: self, action: #selector(hide))
        let options = NSButton(title: "Options…", target: self, action: #selector(openOptions))
        let help = NSButton(title: "", target: nil, action: nil)                      // placeholder
        help.bezelStyle = .helpButton

        pin(split, in: content) { v, p in [v.topAnchor.constraint(equalTo: p.topAnchor), v.leadingAnchor.constraint(equalTo: p.leadingAnchor),
                                           v.trailingAnchor.constraint(equalTo: p.trailingAnchor), v.bottomAnchor.constraint(equalTo: p.bottomAnchor, constant: -43)] }
        pin(help, in: content) { v, p in [v.trailingAnchor.constraint(equalTo: p.trailingAnchor, constant: -10), v.centerYAnchor.constraint(equalTo: p.bottomAnchor, constant: -24)] }
        pin(options, in: content) { v, p in [v.trailingAnchor.constraint(equalTo: help.leadingAnchor, constant: -12), v.centerYAnchor.constraint(equalTo: help.centerYAnchor)] }
        pin(hide, in: content) { v, p in [v.trailingAnchor.constraint(equalTo: options.leadingAnchor, constant: -12), v.centerYAnchor.constraint(equalTo: help.centerYAnchor)] }

        addBorder(around: fanTable.scroll, in: left)
        addBorder(around: sensorTable.scroll, in: right)
        DispatchQueue.main.async { split.setPosition(510, ofDividerAt: 0) }
    }

    func splitView(_ s: NSSplitView, constrainMinCoordinate p: CGFloat, ofSubviewAt i: Int) -> CGFloat { 510 }
    func splitView(_ s: NSSplitView, constrainMaxCoordinate p: CGFloat, ofSubviewAt i: Int) -> CGFloat { s.bounds.width - 212 }

    private func refresh(force: Bool = false) {
        guard force || (window.isVisible && window.occlusionState.contains(.visible)) else { return }
        let st = AppState.shared
        fanTable.update()
        sensorTable.update()
        // Tagged items: -1 Auto, -2 Full blast, -3 Custom, else the user preset's index
        // (names may repeat or clash with "Custom", so items aren't looked up by title).
        let sel = st.allAuto ? -1 : st.allMax ? -2 : st.activePreset ?? -3
        let items = [("Auto", -1), ("Full blast", -2)] + st.presets.enumerated().map { ($1.name, $0) } + (sel == -3 ? [("Custom", -3)] : [])
        if preset.itemArray.map({ "\($0.tag)\($0.title)" }) != items.map({ "\($1)\($0)" }) {
            preset.removeAllItems()
            for (t, tag) in items { preset.menu?.addItem(withTitle: t, action: nil, keyEquivalent: "").tag = tag }
        }
        if preset.selectedTag() != sel { preset.selectItem(withTag: sel) }
        preset.isEnabled = st.daemon.isReady
        let ready = st.daemon.isReady
        helperNote.isHidden = ready
        helperButton.isHidden = ready
        helperNote.stringValue = "Fan control needs the FanControl helper allowed in Login Items."
    }

    @objc private func presetChanged() {
        let st = AppState.shared
        switch preset.selectedTag() {
        case -1: st.setAllAuto()
        case -2: st.setAllMax()
        case let i: st.apply(preset: i)        // apply ignores -3 (Custom)
        }
    }
    /// New preset starts from the fans' current settings.
    @objc private func newPreset() { PresetEditor.show(index: nil) }
    /// Opens the active user preset, or the first one.
    @objc private func editPresets() { PresetEditor.show(index: AppState.shared.activePreset ?? 0) }
    @objc private func openOptions() { OptionsWindow.shared.show() }
    @objc private func hide() { window.close() }   // closing ends the window process
    @objc private func allowHelper() { AppState.shared.daemon.register(); AppState.shared.daemon.openApproval() }
}

/// Split view whose divider is invisible (Macs Fan Control shows just a gap between the tables).
final class InvisibleSplitView: NSSplitView {
    override var dividerColor: NSColor { .clear }
}

/// Title label that ignores the mouse (drags still move the window) and dims when the window isn't key.
final class PassThroughLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard let w = window else { return }
        for n in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(keyChanged), name: n, object: w)
        }
        keyChanged()
    }
    @objc private func keyChanged() { textColor = (window?.isKeyWindow ?? false) ? .labelColor : .tertiaryLabelColor }
}

/// Tall unified title bar (Chrome / Claude style): larger rounded corners, traffic lights inset from the edge.
@MainActor func applyChrome(_ w: NSWindow) {
    w.toolbar = NSToolbar(identifier: "chrome")
    w.toolbarStyle = .unified
}

/// macOS 27 left-aligns window titles; Macs Fan Control's is centred. Hide the system title and
/// put a centred label in the title bar.
/// Safe to call again after the title changes: the previous label is replaced.
@MainActor func centerTitle(_ w: NSWindow) {
    w.titleVisibility = .hidden
    guard let bar = w.standardWindowButton(.closeButton)?.superview else { return }
    bar.subviews.filter { $0 is PassThroughLabel }.forEach { $0.removeFromSuperview() }
    let l = PassThroughLabel(labelWithString: w.title)
    l.font = .titleBarFont(ofSize: 13)
    pin(l, in: bar) { v, p in [v.centerXAnchor.constraint(equalTo: p.centerXAnchor), v.centerYAnchor.constraint(equalTo: p.centerYAnchor)] }
}

/// 1px frame drawn above a table (header included), like Macs Fan Control's table box.
final class BorderOverlay: NSView {
    override func draw(_ r: NSRect) {
        Theme.tableBorder.setStroke()
        NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()
    }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
}

@MainActor func addBorder(around v: NSView, in p: NSView) {
    let o = BorderOverlay()
    pin(o, in: p) { o, _ in [o.topAnchor.constraint(equalTo: v.topAnchor), o.bottomAnchor.constraint(equalTo: v.bottomAnchor),
                             o.leadingAnchor.constraint(equalTo: v.leadingAnchor), o.trailingAnchor.constraint(equalTo: v.trailingAnchor)] }
}
