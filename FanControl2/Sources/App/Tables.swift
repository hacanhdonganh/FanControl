import AppKit

/// Table that paints Macs Fan Control's alternating stripes, including empty rows below the data.
final class StripedTableView: NSTableView {
    override func drawBackground(inClipRect clip: NSRect) {
        let h = rowHeight + intercellSpacing.height
        var i = max(0, Int(clip.minY / h))
        while CGFloat(i) * h < clip.maxY {
            (i % 2 == 0 ? Theme.rowOdd : Theme.rowEven).setFill()
            NSRect(x: clip.minX, y: CGFloat(i) * h, width: clip.width, height: h).fill()
            i += 1
        }
    }
}

/// Column header like Macs Fan Control's: window-coloured, centred title, light/dark double line
/// on the right edge, dark line underneath.
final class HeaderCell: NSTableHeaderCell {
    override func draw(withFrame f: NSRect, in v: NSView) {
        Theme.windowBG.setFill(); f.fill()
        Theme.tableBorder.setFill(); NSRect(x: f.minX, y: f.maxY - 1, width: f.width, height: 1).fill()
        let h: CGFloat = 16, y = f.midY - h / 2
        Theme.headerSepLight.setFill(); NSRect(x: f.maxX - 2, y: y, width: 1, height: h).fill()
        Theme.headerSepDark.setFill(); NSRect(x: f.maxX - 1, y: y, width: 1, height: h).fill()
        let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: Theme.text]
        let s = NSAttributedString(string: stringValue, attributes: a)
        s.draw(at: NSPoint(x: f.midX - s.size().width / 2, y: f.midY - s.size().height / 2))
    }
}

final class StripedRowView: NSTableRowView {
    var index = 0
    override func drawBackground(in dirtyRect: NSRect) {
        (index % 2 == 0 ? Theme.rowOdd : Theme.rowEven).setFill()
        bounds.fill()
    }
    override func drawSelection(in dirtyRect: NSRect) {}
}

@MainActor func makeTable(columns: [(String, CGFloat?)], rowHeight: CGFloat) -> (NSScrollView, StripedTableView) {
    let t = StripedTableView()
    for (i, c) in columns.enumerated() {
        let col = NSTableColumn(identifier: .init("c\(i)"))
        let hc = HeaderCell(textCell: c.0)
        hc.alignment = .center
        col.headerCell = hc
        if let w = c.1 { col.width = w; col.minWidth = w; col.maxWidth = w; col.resizingMask = [] }
        else { col.resizingMask = .autoresizingMask; col.minWidth = 60 }
        t.addTableColumn(col)
    }
    t.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
    if columns.first?.1 == nil { t.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle }
    t.rowHeight = rowHeight
    t.intercellSpacing = .zero
    t.gridStyleMask = []
    t.selectionHighlightStyle = .none
    t.allowsColumnReordering = false
    t.allowsColumnResizing = false
    t.style = .plain
    t.focusRingType = .none
    let s = NSScrollView()
    s.documentView = t
    s.hasVerticalScroller = true
    s.autohidesScrollers = true
    s.borderType = .noBorder
    s.drawsBackground = false
    return (s, t)
}

@MainActor func label(_ text: String, size: CGFloat = 11, weight: NSFont.Weight = .regular, color: NSColor = Theme.text) -> NSTextField {
    let l = NSTextField(labelWithString: text)
    l.font = .systemFont(ofSize: size, weight: weight)
    l.textColor = color
    l.lineBreakMode = .byTruncatingTail
    return l
}

@MainActor func pin(_ v: NSView, in p: NSView, _ c: (NSView, NSView) -> [NSLayoutConstraint]) {
    v.translatesAutoresizingMaskIntoConstraints = false
    p.addSubview(v)
    NSLayoutConstraint.activate(c(v, p))
}

// MARK: Fan table

@MainActor final class FanTable: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let scroll: NSScrollView
    let table: StripedTableView
    var onCustom: (Int) -> Void = { _ in }

    override init() {
        (scroll, table) = makeTable(columns: [("Fan", 123), ("Min/Current/Max", 162), ("Control", nil)], rowHeight: 36)
        super.init()
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
    }

    func reload() { table.reloadData() }

    /// Refresh numbers in the existing cells; rebuild only if the row count changed.
    func update() {
        let st = AppState.shared
        guard table.numberOfRows == st.fans.count else { return reload() }
        for (row, fan) in st.fans.enumerated() {
            let mode = st.settings[fan.id].mode
            if let l = table.view(atColumn: 1, row: row, makeIfNecessary: false)?.subviews.first as? NSTextField {
                let s = rpmText(fan, mode)
                if l.attributedStringValue != s { l.attributedStringValue = s }
            }
            if let seg = table.view(atColumn: 2, row: row, makeIfNecessary: false)?.subviews.first as? NSSegmentedControl {
                let sel = mode == .auto ? 0 : 1, title = customTitle(mode)
                if seg.selectedSegment != sel { seg.selectedSegment = sel }
                if seg.label(forSegment: 1) != title { seg.setLabel(title, forSegment: 1) }
                if seg.isEnabled != st.daemon.isReady { seg.isEnabled = st.daemon.isReady }
            }
        }
    }

    private func rpmText(_ fan: FanInfo, _ mode: FanMode) -> NSAttributedString {
        let small: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular), .foregroundColor: Theme.text]
        let s = NSMutableAttributedString(string: "\(fan.min) — ", attributes: small)
        s.append(NSAttributedString(string: "\(fan.rpm)", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .bold),
                                                                       .foregroundColor: fan.rpm == 0 ? Theme.rpmAuto : Theme.text]))   // orange = fan stopped
        s.append(NSAttributedString(string: " — \(fan.max)", attributes: small))
        return s
    }

    private func customTitle(_ mode: FanMode) -> String {
        mode == .auto ? "Custom…" : mode == .constant ? "Constant value…" : "Sensor-based…"
    }

    func numberOfRows(in tableView: NSTableView) -> Int { AppState.shared.fans.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let r = StripedRowView(); r.index = row; return r
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let st = AppState.shared
        let fan = st.fans[row]
        let mode = st.settings[fan.id].mode
        let cell = NSView()
        switch column?.identifier.rawValue {
        case "c0":
            let img = NSImageView(image: NSImage(systemSymbolName: "fan", accessibilityDescription: nil)!)
            img.symbolConfiguration = .init(pointSize: 18, weight: .regular)
            img.contentTintColor = Theme.dimText
            let name = label(fan.name, size: 13)
            pin(img, in: cell) { v, p in [v.leadingAnchor.constraint(equalTo: p.leadingAnchor, constant: 8), v.centerYAnchor.constraint(equalTo: p.centerYAnchor)] }
            pin(name, in: cell) { v, p in [v.leadingAnchor.constraint(equalTo: img.trailingAnchor, constant: 8), v.centerYAnchor.constraint(equalTo: p.centerYAnchor), v.trailingAnchor.constraint(lessThanOrEqualTo: p.trailingAnchor)] }
        case "c1":
            let l = NSTextField(labelWithAttributedString: rpmText(fan, mode))
            pin(l, in: cell) { v, p in [v.centerXAnchor.constraint(equalTo: p.centerXAnchor), v.centerYAnchor.constraint(equalTo: p.centerYAnchor)] }
        default:
            let custom = customTitle(mode)
            let seg = NSSegmentedControl(labels: ["Auto", custom], trackingMode: .selectOne, target: self, action: #selector(segment(_:)))
            seg.tag = fan.id
            seg.selectedSegment = mode == .auto ? 0 : 1
            seg.controlSize = .small
            seg.segmentDistribution = .fillEqually
            seg.selectedSegmentBezelColor = Theme.segSelected      // grey like Macs Fan Control, not accent blue
            seg.isEnabled = st.daemon.isReady
            pin(seg, in: cell) { v, p in [v.centerXAnchor.constraint(equalTo: p.centerXAnchor), v.centerYAnchor.constraint(equalTo: p.centerYAnchor),
                                          v.widthAnchor.constraint(equalToConstant: 180)] }
        }
        return cell
    }

    @objc private func segment(_ s: NSSegmentedControl) {
        if s.selectedSegment == 0 { AppState.shared.setAuto(s.tag) } else { onCustom(s.tag); reload() }
    }
}

// MARK: Sensor table

@MainActor final class SensorTable: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let scroll: NSScrollView
    let table: StripedTableView
    private enum Row { case section(String), sensor(Sensor) }
    private var rows: [Row] = []

    override init() {
        (scroll, table) = makeTable(columns: [("Sensor", nil), ("Value °C", 66)], rowHeight: 21)
        super.init()
        table.dataSource = self
        table.delegate = self
    }

    private var unit = ""
    func reload() {
        unit = AppState.shared.prefs.unit
        table.tableColumns.last?.headerCell.stringValue = "Value \(unit)"
        table.headerView?.needsDisplay = true
        rows = []
        var drives = false
        for s in AppState.shared.temps {
            if s.kind == .drive && !drives { rows.append(.section("Drives:")); drives = true }
            rows.append(.sensor(s))
        }
        table.reloadData()
    }

    /// Refresh the values in place; rebuild only if the sensor list changed.
    func update() {
        let temps = AppState.shared.temps
        let names = rows.compactMap { if case .sensor(let s) = $0 { s.name } else { nil } }
        guard names == temps.map(\.name), unit == AppState.shared.prefs.unit else { return reload() }
        var i = 0
        for (row, r) in rows.enumerated() {
            guard case .sensor = r else { continue }
            let t = temps[i]; i += 1
            rows[row] = .sensor(t)
            let p = AppState.shared.prefs
            let text = p.format(t.value), color = p.isHot(t) ? Theme.hot : Theme.text
            if let l = table.view(atColumn: 1, row: row, makeIfNecessary: false)?.subviews.first as? NSTextField {
                if l.stringValue != text { l.stringValue = text }
                if l.textColor != color { l.textColor = color }
            }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let r = StripedRowView(); r.index = row; return r
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSView()
        switch rows[row] {
        case .section(let title):
            guard column?.identifier.rawValue == "c0" else { return nil }
            let l = label(title, size: 10, color: Theme.dimText)
            pin(l, in: cell) { v, p in [v.leadingAnchor.constraint(equalTo: p.leadingAnchor, constant: 31), v.centerYAnchor.constraint(equalTo: p.centerYAnchor)] }
        case .sensor(let s):
            if column?.identifier.rawValue == "c0" {
                let name = label(s.name)
                if let (sym, color) = icon(s.kind) {
                    let img = NSImageView(image: NSImage(systemSymbolName: sym, accessibilityDescription: nil)!)
                    img.symbolConfiguration = .init(pointSize: 11, weight: .regular)
                    img.contentTintColor = color
                    pin(img, in: cell) { v, p in [v.leadingAnchor.constraint(equalTo: p.leadingAnchor, constant: 7), v.centerYAnchor.constraint(equalTo: p.centerYAnchor)] }
                }
                pin(name, in: cell) { v, p in [v.leadingAnchor.constraint(equalTo: p.leadingAnchor, constant: 31), v.centerYAnchor.constraint(equalTo: p.centerYAnchor),
                                               v.trailingAnchor.constraint(lessThanOrEqualTo: p.trailingAnchor, constant: -4)] }
            } else {
                let p = AppState.shared.prefs
                let l = label(p.format(s.value), color: p.isHot(s) ? Theme.hot : Theme.text)
                l.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
                pin(l, in: cell) { v, p in [v.centerXAnchor.constraint(equalTo: p.centerXAnchor), v.centerYAnchor.constraint(equalTo: p.centerYAnchor)] }
            }
        }
        return cell
    }

    private func icon(_ k: SensorKind) -> (String, NSColor)? {
        switch k {
        case .cpu: return ("cpu", .systemGreen)
        case .gpu: return ("memorychip", .systemGreen)
        case .power: return ("bolt.fill", .systemYellow)
        case .wireless: return ("wifi", .systemBlue)
        case .drive: return ("internaldrive", .systemGreen)
        case .other: return nil
        }
    }
}
