import AppKit

/// "Custom…" window, laid out like Macs Fan Control's fan-control dialog.
@MainActor final class CustomDialog: NSObject {
    private static var current: CustomDialog?

    let window: NSWindow
    private let fan: FanInfo
    private var draft: FanSetting
    private let onOK: (FanSetting) -> Void
    private let constant = NSButton(radioButtonWithTitle: "Constant value of RPM", target: nil, action: nil)
    private let sensorBased = NSButton(radioButtonWithTitle: "Sensor-based value", target: nil, action: nil)
    private let slider = NSSlider()
    // Read-only labels + steppers instead of editable text fields: an editable field that takes
    // focus makes macOS start an "AutoFill (FanControl)" helper process.
    private let rpmField = NSTextField(labelWithString: "")
    private let rpmStep = NSStepper()
    private let sensorPopup = NSPopUpButton()
    private let lowField = NSTextField(labelWithString: ""), highField = NSTextField(labelWithString: "")
    private let lowStep = NSStepper(), highStep = NSStepper()
    private var tempRows: [NSView] = []

    static func show(fan: FanInfo, setting: FanSetting, sensorNames: [String], onOK: @escaping (FanSetting) -> Void) {
        current?.window.close()
        let d = CustomDialog(fan: fan, setting: setting, sensorNames: sensorNames, onOK: onOK)
        current = d
        d.window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private init(fan: FanInfo, setting: FanSetting, sensorNames: [String], onOK: @escaping (FanSetting) -> Void) {
        self.fan = fan
        self.onOK = onOK
        var s = setting
        if s.mode == .auto { s.mode = .constant }
        if !sensorNames.contains(s.sensor) { s.sensor = sensorNames.first { $0 == "CPU Core Average" } ?? sensorNames.first ?? "" }
        draft = s
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 199), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = "Fan control for \(fan.name)"
        window.colorSpace = .deviceRGB
        window.backgroundColor = Theme.windowBG
        window.isReleasedWhenClosed = false
        centerTitle(window)
        build(sensorNames: sensorNames)
        sync()
        if let main = NSApp.windows.first(where: { $0.title == Theme.windowTitle && $0.isVisible }) {
            window.setFrameOrigin(NSPoint(x: main.frame.midX - 230, y: main.frame.maxY - window.frame.height - 30))
        } else { window.center() }
    }

    private func build(sensorNames: [String]) {
        let c = NSView()
        window.contentView = c
        for b in [constant, sensorBased] { b.target = self; b.action = #selector(modeChanged(_:)); b.font = .systemFont(ofSize: 13) }
        slider.minValue = Double(fan.min); slider.maxValue = Double(fan.max)
        slider.controlSize = .small
        slider.target = self; slider.action = #selector(sliderMoved)
        rpmField.alignment = .right; rpmField.font = .systemFont(ofSize: 13)
        rpmStep.minValue = Double(fan.min); rpmStep.maxValue = Double(fan.max); rpmStep.increment = 50
        rpmStep.target = self; rpmStep.action = #selector(rpmStepped)
        sensorPopup.addItems(withTitles: sensorNames)
        sensorPopup.target = self; sensorPopup.action = #selector(sensorChosen)

        pin(constant, in: c) { v, p in [v.leadingAnchor.constraint(equalTo: p.leadingAnchor, constant: 20), v.centerYAnchor.constraint(equalTo: p.topAnchor, constant: 30)] }
        pin(rpmStep, in: c) { v, p in [v.trailingAnchor.constraint(equalTo: p.trailingAnchor, constant: -20), v.centerYAnchor.constraint(equalTo: constant.centerYAnchor)] }
        pin(rpmField, in: c) { v, p in [v.trailingAnchor.constraint(equalTo: rpmStep.leadingAnchor, constant: -2), v.centerYAnchor.constraint(equalTo: constant.centerYAnchor), v.widthAnchor.constraint(equalToConstant: 52)] }
        pin(slider, in: c) { v, p in [v.trailingAnchor.constraint(equalTo: rpmField.leadingAnchor, constant: -10), v.centerYAnchor.constraint(equalTo: constant.centerYAnchor), v.widthAnchor.constraint(equalToConstant: 150)] }
        pin(sensorBased, in: c) { v, p in [v.leadingAnchor.constraint(equalTo: p.leadingAnchor, constant: 20), v.centerYAnchor.constraint(equalTo: p.topAnchor, constant: 68)] }
        pin(sensorPopup, in: c) { v, p in [v.trailingAnchor.constraint(equalTo: p.trailingAnchor, constant: -20), v.centerYAnchor.constraint(equalTo: sensorBased.centerYAnchor), v.widthAnchor.constraint(equalToConstant: 232)] }

        func tempRow(_ title: String, _ field: NSTextField, _ step: NSStepper, y: CGFloat, range: ClosedRange<Double>) {
            let l = label(title, size: 11, weight: .semibold)
            let unit = label("°C", size: 12)
            field.alignment = .right; field.textColor = Theme.text
            step.minValue = range.lowerBound; step.maxValue = range.upperBound; step.increment = 1
            step.target = self; step.action = #selector(stepped)
            pin(l, in: c) { v, p in [v.leadingAnchor.constraint(equalTo: p.leadingAnchor, constant: 20), v.centerYAnchor.constraint(equalTo: p.topAnchor, constant: y)] }
            pin(unit, in: c) { v, p in [v.trailingAnchor.constraint(equalTo: p.trailingAnchor, constant: -20), v.centerYAnchor.constraint(equalTo: l.centerYAnchor)] }
            pin(step, in: c) { v, p in [v.trailingAnchor.constraint(equalTo: unit.leadingAnchor, constant: -12), v.centerYAnchor.constraint(equalTo: l.centerYAnchor)] }
            pin(field, in: c) { v, p in [v.trailingAnchor.constraint(equalTo: step.leadingAnchor, constant: -2), v.centerYAnchor.constraint(equalTo: l.centerYAnchor), v.widthAnchor.constraint(equalToConstant: 36)] }
            tempRows += [l, unit, step, field]
        }
        tempRow("Temperature that speed will start increasing from:", lowField, lowStep, y: 99, range: 20...100)
        tempRow("Maximum temperature:", highField, highStep, y: 130, range: 25...110)

        let ok = NSButton(title: "OK", target: self, action: #selector(okPressed))
        ok.keyEquivalent = "\r"
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelPressed))
        cancel.keyEquivalent = "\u{1b}"
        pin(ok, in: c) { v, p in [v.trailingAnchor.constraint(equalTo: p.trailingAnchor, constant: -20), v.bottomAnchor.constraint(equalTo: p.bottomAnchor, constant: -14),
                                  v.widthAnchor.constraint(greaterThanOrEqualToConstant: 60)] }
        pin(cancel, in: c) { v, p in [v.trailingAnchor.constraint(equalTo: ok.leadingAnchor, constant: -12), v.centerYAnchor.constraint(equalTo: ok.centerYAnchor)] }
    }

    private func sync() {
        constant.state = draft.mode == .constant ? .on : .off
        sensorBased.state = draft.mode == .sensor ? .on : .off
        slider.doubleValue = draft.rpm
        rpmField.integerValue = Int(draft.rpm); rpmStep.doubleValue = draft.rpm
        sensorPopup.selectItem(withTitle: draft.sensor)
        lowField.integerValue = Int(draft.tempLow); lowStep.doubleValue = draft.tempLow
        highField.integerValue = Int(draft.tempHigh); highStep.doubleValue = draft.tempHigh
        slider.isEnabled = draft.mode == .constant
        rpmField.textColor = draft.mode == .constant ? Theme.text : .disabledControlTextColor
        rpmStep.isEnabled = draft.mode == .constant
        sensorPopup.isEnabled = draft.mode == .sensor
        tempRows.forEach { $0.isHidden = draft.mode != .sensor }
    }

    @objc private func modeChanged(_ b: NSButton) { draft.mode = b === constant ? .constant : .sensor; sync() }
    @objc private func sliderMoved() { draft.rpm = (slider.doubleValue / 50).rounded() * 50; rpmField.integerValue = Int(draft.rpm); rpmStep.doubleValue = draft.rpm }
    @objc private func rpmStepped() { draft.rpm = fan.clamp(rpmStep.doubleValue); sync() }
    @objc private func sensorChosen() { draft.sensor = sensorPopup.titleOfSelectedItem ?? draft.sensor }
    @objc private func stepped() { draft.tempLow = lowStep.doubleValue; draft.tempHigh = max(highStep.doubleValue, draft.tempLow + 5); sync() }
    @objc private func okPressed() { onOK(draft); window.close() }
    @objc private func cancelPressed() { window.close() }
}
