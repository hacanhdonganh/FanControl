import AppKit

/// Create or edit a user preset: its name and each fan's control. Auto and Full blast are built in
/// and can't be edited.
@MainActor final class PresetEditor: NSObject {
    private static var current: PresetEditor?

    let window: NSWindow
    private var index: Int?                 // nil = new preset
    private var draft: Preset
    private let picker = NSPopUpButton()
    private let nameField = NSTextField(string: "")
    private let rows = NSStackView()
    private let delete = NSButton(title: "Delete", target: nil, action: nil)

    static func show(index: Int?) {
        current?.window.close()
        let st = AppState.shared
        st.ensureTemps()
        let e = PresetEditor(index: index.flatMap { st.presets.indices.contains($0) ? $0 : nil })
        current = e
        e.window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private init(index: Int?) {
        self.index = index
        draft = Self.draft(for: index)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 100), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.colorSpace = .deviceRGB
        window.backgroundColor = Theme.windowBG
        window.isReleasedWhenClosed = false
        build()
        load()
        window.center()
    }

    private static func draft(for index: Int?) -> Preset {
        let st = AppState.shared
        if let index { return st.presets[index] }
        var n = st.presets.count + 1
        while st.presets.contains(where: { $0.name == "Preset \(n)" }) { n += 1 }
        return Preset(name: "Preset \(n)", settings: st.settings)
    }

    private func build() {
        let c = NSView()
        window.contentView = c
        picker.target = self; picker.action = #selector(picked)
        nameField.font = .systemFont(ofSize: 13)
        rows.orientation = .vertical; rows.alignment = .leading; rows.spacing = 8

        let pickLabel = label("Preset:", size: 11, weight: .semibold)
        let nameLabel = label("Name:", size: 11, weight: .semibold)
        let fansLabel = label("Fans:", size: 11, weight: .semibold)
        pin(pickLabel, in: c) { v, p in [v.leadingAnchor.constraint(equalTo: p.leadingAnchor, constant: 20), v.topAnchor.constraint(equalTo: p.topAnchor, constant: 20)] }
        pin(picker, in: c) { v, p in [v.leadingAnchor.constraint(equalTo: p.leadingAnchor, constant: 80), v.centerYAnchor.constraint(equalTo: pickLabel.centerYAnchor),
                                      v.trailingAnchor.constraint(equalTo: p.trailingAnchor, constant: -20)] }
        pin(nameLabel, in: c) { v, p in [v.leadingAnchor.constraint(equalTo: p.leadingAnchor, constant: 20), v.topAnchor.constraint(equalTo: pickLabel.bottomAnchor, constant: 20)] }
        pin(nameField, in: c) { v, p in [v.leadingAnchor.constraint(equalTo: p.leadingAnchor, constant: 80), v.centerYAnchor.constraint(equalTo: nameLabel.centerYAnchor),
                                         v.trailingAnchor.constraint(equalTo: p.trailingAnchor, constant: -20)] }
        pin(fansLabel, in: c) { v, p in [v.leadingAnchor.constraint(equalTo: p.leadingAnchor, constant: 20), v.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 22)] }
        pin(rows, in: c) { v, p in [v.leadingAnchor.constraint(equalTo: p.leadingAnchor, constant: 80), v.topAnchor.constraint(equalTo: fansLabel.topAnchor),
                                    v.trailingAnchor.constraint(equalTo: p.trailingAnchor, constant: -20)] }

        let save = NSButton(title: "Save", target: self, action: #selector(savePressed))
        save.keyEquivalent = "\r"
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelPressed))
        cancel.keyEquivalent = "\u{1b}"
        delete.target = self; delete.action = #selector(deletePressed)
        pin(save, in: c) { v, p in [v.trailingAnchor.constraint(equalTo: p.trailingAnchor, constant: -20), v.topAnchor.constraint(equalTo: self.rows.bottomAnchor, constant: 22),
                                    v.bottomAnchor.constraint(equalTo: p.bottomAnchor, constant: -14), v.widthAnchor.constraint(greaterThanOrEqualToConstant: 60)] }
        pin(cancel, in: c) { v, p in [v.trailingAnchor.constraint(equalTo: save.leadingAnchor, constant: -12), v.centerYAnchor.constraint(equalTo: save.centerYAnchor)] }
        pin(delete, in: c) { v, p in [v.leadingAnchor.constraint(equalTo: p.leadingAnchor, constant: 20), v.centerYAnchor.constraint(equalTo: save.centerYAnchor)] }
    }

    /// Fills the controls from `index`/`draft`.
    private func load() {
        let st = AppState.shared
        window.title = index == nil ? "New preset" : "Edit preset"
        picker.removeAllItems()
        st.presets.forEach { picker.menu?.addItem(withTitle: $0.name, action: nil, keyEquivalent: "") }
        if index == nil { picker.menu?.addItem(withTitle: draft.name + " (new)", action: nil, keyEquivalent: "") }
        picker.selectItem(at: index ?? st.presets.count)
        nameField.stringValue = draft.name
        delete.isHidden = index == nil
        rebuildRows()
        centerTitle(window)
    }

    private func rebuildRows() {
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for fan in AppState.shared.fans {
            let mode = NSPopUpButton()
            mode.controlSize = .small
            mode.addItems(withTitles: ["Auto", "Custom…"])
            mode.selectItem(at: draft.setting(for: fan.id).mode == .auto ? 0 : 1)
            mode.tag = fan.id; mode.target = self; mode.action = #selector(modeChosen(_:))
            let row = NSStackView(views: [label(fan.name, size: 12, weight: .semibold), mode, label(describe(draft.setting(for: fan.id)), size: 11, color: Theme.dimText)])
            row.spacing = 10
            rows.addArrangedSubview(row)
        }
    }

    private func describe(_ s: FanSetting) -> String {
        switch s.mode {
        case .auto: return "Controlled by macOS"
        case .constant: return "Constant \(Int(s.rpm)) rpm"
        case .sensor: return "\(s.sensor), \(Int(s.tempLow))–\(Int(s.tempHigh))°C"
        }
    }

    private func set(_ s: FanSetting, for id: Int) {
        draft.pad(to: id + 1)
        draft.settings[id] = s
        rebuildRows()
    }

    @objc private func modeChosen(_ p: NSPopUpButton) {
        let id = p.tag
        if p.indexOfSelectedItem == 0 { var s = draft.setting(for: id); s.mode = .auto; set(s, for: id); return }
        guard let fan = AppState.shared.fans.first(where: { $0.id == id }) else { return }
        var s = draft.setting(for: id)
        if s.mode == .constant { s.rpm = fan.clamp(s.rpm) }
        rebuildRows()     // until OK, keep showing the old choice
        CustomDialog.show(fan: fan, setting: s, sensorNames: AppState.shared.temps.map(\.name)) { [weak self] in self?.set($0, for: id) }
    }

    @objc private func picked() {
        let st = AppState.shared, i = picker.indexOfSelectedItem
        guard st.presets.indices.contains(i), i != index else { return }
        index = i; draft = st.presets[i]; load()
    }

    @objc private func savePressed() {
        let st = AppState.shared
        let name = nameField.stringValue.trimmingCharacters(in: .whitespaces)
        draft.name = name.isEmpty ? draft.name : name
        draft.pad(to: st.settings.count)
        // A new preset, or an edit of the one in use, takes effect right away.
        let apply = index == nil || index == st.activePreset
        if let index { st.presets[index] = draft } else { st.presets.append(draft) }
        if apply { st.apply(preset: index ?? st.presets.count - 1) }
        window.close()
    }

    @objc private func deletePressed() {
        guard let index else { return }
        let a = NSAlert()
        a.messageText = "Delete preset “\(draft.name)”?"
        a.addButton(withTitle: "Delete"); a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        AppState.shared.presets.remove(at: index)
        window.close()
    }

    @objc private func cancelPressed() { window.close() }
}
