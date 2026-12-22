import AppKit

/// Menu bar item showing workspaces grouped by monitor, left to right ("1 [2] (3) 4": the focused
/// one in brackets, other visible ones in parentheses) and the binding mode. Each monitor's
/// workspaces share a color: red, green, blue from left to right, repeating past three monitors.
final class StatusBar: NSObject {
    private var item: NSStatusItem?
    private var lastSignature = ""
    private static let monitorColors: [NSColor] = [.systemRed, .systemGreen, .systemBlue]

    func setup() {
        guard item == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        item.button?.title = "i3"
        self.item = item
        rebuildMenu([])
    }

    /// `groups` holds one list of workspaces per monitor, in monitor order.
    func update(groups: [[Workspace]], focused: Workspace, visible: [Workspace], mode: String) {
        guard let item else { return }
        let label = { (ws: Workspace) -> String in
            if ws === focused { return "[\(ws.name)]" }
            if visible.contains(where: { $0 === ws }) { return "(\(ws.name))" }
            return ws.name
        }
        let font = item.button?.font ?? NSFont.menuBarFont(ofSize: 0)
        let title = NSMutableAttributedString()
        func append(_ text: String, _ color: NSColor) {
            if title.length > 0 { title.append(NSAttributedString(string: " ", attributes: [.font: font])) }
            title.append(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]))
        }
        if mode != "default" { append("‹\(mode)›", .labelColor) }
        for (i, group) in groups.enumerated() where !group.isEmpty {
            let color = Self.monitorColors[i % Self.monitorColors.count]
            for ws in group { append(label(ws), color) }
        }
        // Group boundaries are no longer visible in the text, so include them in the signature.
        let signature = "\(mode)|" + groups.map { $0.map(label).joined(separator: " ") }.joined(separator: "|")
        let workspaces = groups.flatMap { $0 }
        guard signature != lastSignature else { return }
        lastSignature = signature
        if title.length == 0 {
            item.button?.title = "i3"
        } else {
            item.button?.attributedTitle = title
        }
        rebuildMenu(workspaces.map { $0.name })
    }

    private func rebuildMenu(_ names: [String]) {
        let menu = NSMenu()
        let header = NSMenuItem(title: "staggerd \(staggerdVersion)", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())
        for name in names {
            let mi = NSMenuItem(title: "Workspace \(name)", action: #selector(switchWorkspace(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = name
            menu.addItem(mi)
        }
        if !names.isEmpty { menu.addItem(.separator()) }
        addItem(menu, "Reload Config", #selector(reloadConfig))
        addItem(menu, "Edit Config…", #selector(editConfig))
        addItem(menu, "Show Config Errors", #selector(showErrors))
        menu.addItem(.separator())
        addItem(menu, "Quit staggerd", #selector(quit))
        item?.menu = menu
    }

    private func addItem(_ menu: NSMenu, _ title: String, _ action: Selector) {
        let mi = NSMenuItem(title: title, action: action, keyEquivalent: "")
        mi.target = self
        menu.addItem(mi)
    }

    @objc private func switchWorkspace(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        WindowManager.shared.switchToWorkspace(name, allowBackAndForth: false)
    }

    @objc private func reloadConfig() {
        WindowManager.shared.run("reload")
    }

    @objc private func editConfig() {
        // No shell: the path is passed as one argument, whatever characters it contains.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-t", "--", Config.path.path]
        do { try p.run() } catch { logMsg("could not open the config:", error) }
    }

    @objc private func showErrors() {
        let errors = WindowManager.shared.config.errors
        let alert = NSAlert()
        alert.messageText = errors.isEmpty ? "No config errors" : "Config errors"
        alert.informativeText = errors.isEmpty ? Config.path.path : errors.joined(separator: "\n")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc private func quit() {
        WindowManager.shared.quit()
    }
}
