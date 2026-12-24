import AppKit

/// Standard About panel layout (icon, name, version, copyright) on a Liquid Glass background.
@MainActor final class AboutWindow: NSObject, NSWindowDelegate {
    static let shared = AboutWindow()
    private var window: NSWindow?
    private let tagline = NSTextField(labelWithString: "")
    private static let taglines = [
        "Keeps your Mac cool, one fan at a time.",
        "Your Mac knows when it's hot. Now you do too.",
        "Your Mac decides when to make noise. You should too.",
    ]

    /// A different tagline from the last one shown, remembered across launches.
    private func nextTagline() -> String {
        let key = "aboutTagline", last = UserDefaults.standard.integer(forKey: key)
        let i = Self.taglines.indices.filter { $0 != last }.randomElement() ?? 0
        UserDefaults.standard.set(i, forKey: key)
        return Self.taglines[i]
    }

    func show() {
        if window == nil { window = make() }
        tagline.stringValue = nextTagline()
        window?.center()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ n: Notification) { window = nil }   // rebuilt on demand, nothing kept

    private func make() -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 320),
                         styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = true
        w.isOpaque = false
        w.backgroundColor = .clear
        w.isReleasedWhenClosed = false
        w.delegate = self
        applyChrome(w)

        let info = Bundle.main.infoDictionary ?? [:]
        let name = info["CFBundleName"] as? String ?? "FanControl"
        let version = info["CFBundleShortVersionString"] as? String ?? "0.0.1"

        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([icon.widthAnchor.constraint(equalToConstant: 96), icon.heightAnchor.constraint(equalToConstant: 96)])

        let title = NSTextField(labelWithString: name)
        title.font = .boldSystemFont(ofSize: 17)
        let ver = NSTextField(labelWithString: "Version \(version)")
        ver.font = .systemFont(ofSize: 12)
        ver.textColor = .secondaryLabelColor
        let copy = tagline
        copy.font = .systemFont(ofSize: 11)
        copy.textColor = .tertiaryLabelColor

        let stack = NSStackView(views: [icon, title, ver, copy])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 6
        stack.setCustomSpacing(14, after: icon)
        stack.setCustomSpacing(12, after: ver)
        stack.edgeInsets = NSEdgeInsets(top: 52, left: 24, bottom: 28, right: 24)   // clears the title bar

        let glass = NSGlassEffectView()
        // No radius of its own: the glass fills the window and the window's corners clip it.
        glass.contentView = stack
        w.contentView = glass
        return w
    }
}
