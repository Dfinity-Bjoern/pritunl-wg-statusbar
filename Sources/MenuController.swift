import AppKit
import ServiceManagement

class MenuController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let statusManager: StatusManager
    private let vpnController: VPNController
    private let menu = NSMenu()
    private var logViewer: LogViewer?

    // Menu items we update dynamically
    private let headerItem       = NSMenuItem()
    private let stepsItem        = NSMenuItem()   // connecting-phase steps visualization
    private let toggleItem       = NSMenuItem()
    private let statsItem        = NSMenuItem()
    private let passwordlessItem = NSMenuItem()
    private let loginItem        = NSMenuItem()

    // Connecting animation state
    private var connectingPhase      = false
    private var connectingTimer: Timer?
    private var connectingStartTime: Date?

    init(statusItem: NSStatusItem, statusManager: StatusManager, vpnController: VPNController) {
        self.statusItem = statusItem
        self.statusManager = statusManager
        self.vpnController = vpnController
        super.init()
        buildMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    private func buildMenu() {
        headerItem.isEnabled = false
        headerItem.attributedTitle = styledHeader("Disconnected")
        menu.addItem(headerItem)

        stepsItem.isEnabled = false
        stepsItem.isHidden = true
        menu.addItem(stepsItem)

        menu.addItem(.separator())

        toggleItem.title = "Connect"
        toggleItem.target = self
        toggleItem.action = #selector(toggleConnection)
        menu.addItem(toggleItem)

        statsItem.isEnabled = false
        statsItem.isHidden = true
        menu.addItem(statsItem)

        menu.addItem(.separator())

        let importItem = NSMenuItem(title: "Import Profile…", action: #selector(importProfile), keyEquivalent: "")
        importItem.target = self
        menu.addItem(importItem)

        let logItem = NSMenuItem(title: "Show Logs", action: #selector(showLogs), keyEquivalent: "")
        logItem.target = self
        menu.addItem(logItem)

        passwordlessItem.target = self
        passwordlessItem.action = #selector(enablePasswordless)
        menu.addItem(passwordlessItem)

        loginItem.target = self
        loginItem.action = #selector(toggleLaunchAtLogin)
        menu.addItem(loginItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quitItem)
    }

    func update(status: VPNStatus) {
        switch status.state {
        case .connected:
            stopConnectingAnimation()
            statusItem.button?.image = StatusIcon.image(for: .connected)
            let uptime = status.uptimeString.map { " · \($0)" } ?? ""
            let addr = status.address.map { " · \($0)" } ?? ""
            headerItem.attributedTitle = styledHeader("Connected\(uptime)\(addr)")
            toggleItem.title = "Disconnect"
            statsItem.isHidden = false
            stepsItem.isHidden = true
            if let kp = status.lastKeepalive {
                let ago = Int(-kp.timeIntervalSinceNow)
                statsItem.title = "  Last ping: \(ago)s ago"
            }

        case .connecting:
            if connectingStartTime == nil { connectingStartTime = Date() }
            statusItem.button?.image = StatusIcon.image(for: .connecting)
            let serverShort = status.server.components(separatedBy: ".").first.flatMap { $0.isEmpty ? nil : $0 }
            let serverSuffix = serverShort.map { " to \($0)" } ?? ""
            headerItem.attributedTitle = styledHeader("Connecting\(serverSuffix)…")
            toggleItem.title = "Disconnect"
            statsItem.isHidden = true
            stepsItem.isHidden = false
            updateConnectingSteps(isRetrying: status.rawState == "retrying")
            if connectingTimer == nil { startConnectingAnimation() }

        case .disconnected:
            stopConnectingAnimation()
            statusItem.button?.image = StatusIcon.image(for: .disconnected)
            headerItem.attributedTitle = styledHeader("Disconnected")
            toggleItem.title = "Connect"
            statsItem.isHidden = true
            stepsItem.isHidden = true

        case .error:
            stopConnectingAnimation()
            statusItem.button?.image = StatusIcon.image(for: .error)
            let msg = status.errorMsg ?? "Error"
            headerItem.attributedTitle = styledHeader("Error: \(msg)")
            toggleItem.title = "Reconnect"
            statsItem.isHidden = true
            stepsItem.isHidden = true
        }

        if !status.server.isEmpty {
            statusItem.button?.toolTip = "Pritunl WG · \(status.server)"
        }
    }

    // MARK: - Connecting animation

    private func startConnectingAnimation() {
        connectingPhase = false
        // Schedule on .common so the timer fires even while the menu is open
        // (NSMenu puts the run loop in .eventTracking mode, which skips .default timers).
        let t = Timer(timeInterval: 0.6, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.connectingPhase.toggle()
            let alpha: CGFloat = self.connectingPhase ? 1.0 : 0.35
            self.statusItem.button?.image = StatusIcon.image(for: .connecting, alpha: alpha)
            self.updateConnectingSteps(isRetrying: self.statusManager.status.rawState == "retrying")
        }
        RunLoop.main.add(t, forMode: .common)
        connectingTimer = t
    }

    private func stopConnectingAnimation() {
        connectingTimer?.invalidate()
        connectingTimer = nil
        connectingPhase = false
        connectingStartTime = nil
    }

    private func updateConnectingSteps(isRetrying: Bool) {
        let elapsed = connectingStartTime.map { -$0.timeIntervalSinceNow } ?? 0

        // Steps and the elapsed-time threshold at which we advance to that step.
        // Thresholds based on observed log data: total connect time is 11–18s.
        let steps: [(label: String, after: TimeInterval)] = [
            ("Key exchange",       0),
            ("Server provisioning", 5),
            ("Interface up",       12),
        ]

        var currentStep = 0
        for (i, step) in steps.enumerated() where elapsed >= step.after {
            currentStep = i
        }

        let secs = Int(elapsed)
        let elapsedStr = secs < 60 ? "\(secs)s" : "\(secs / 60)m \(secs % 60)s"

        let smallFont    = NSFont.systemFont(ofSize: 11, weight: .regular)
        let activeFont   = NSFont.systemFont(ofSize: 11, weight: .medium)
        let dimColor     = NSColor.tertiaryLabelColor
        let activeColor  = NSColor.secondaryLabelColor
        let doneColor    = NSColor.systemGreen.withAlphaComponent(0.65)
        let retryColor   = NSColor.systemOrange

        let result = NSMutableAttributedString()

        for (i, step) in steps.enumerated() {
            if i > 0 {
                result.append(NSAttributedString(string: "\n",
                    attributes: [.font: smallFont, .foregroundColor: dimColor]))
            }

            let isDone   = i < currentStep
            let isActive = i == currentStep && !isRetrying

            let (bullet, bulletColor): (String, NSColor)
            if isDone {
                (bullet, bulletColor) = ("✓", doneColor)
            } else if isActive {
                (bullet, bulletColor) = ("›", activeColor)
            } else {
                (bullet, bulletColor) = ("○", dimColor)
            }

            result.append(NSAttributedString(string: "  \(bullet)  ",
                attributes: [.font: smallFont, .foregroundColor: bulletColor]))

            let labelSuffix = isActive ? "  \(elapsedStr)" : ""
            result.append(NSAttributedString(string: step.label + labelSuffix,
                attributes: [
                    .font: isActive ? activeFont : smallFont,
                    .foregroundColor: isActive ? activeColor : (isDone ? doneColor : dimColor),
                ]))
        }

        if isRetrying {
            result.append(NSAttributedString(string: "\n  ↺  Retrying…",
                attributes: [.font: smallFont, .foregroundColor: retryColor]))
        }

        stepsItem.attributedTitle = result
    }

    // MARK: - Actions

    @objc private func toggleConnection() {
        switch statusManager.status.state {
        case .connected, .connecting:
            vpnController.disconnect()
        default:
            vpnController.connect()
        }
    }

    @objc private func importProfile() {
        let panel = NSOpenPanel()
        panel.title = "Select Pritunl Profile"
        panel.message = "Choose a .tar or .ovpn file exported from Pritunl"
        panel.allowedContentTypes = []
        panel.allowsOtherFileTypes = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false

        if #available(macOS 14, *) {
            NSApplication.shared.activate()
        } else {
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let ext = url.pathExtension.lowercased()
        guard ext == "tar" || ext == "ovpn" else {
            alert("Profile must be a .tar or .ovpn file.")
            return
        }

        vpnController.installProfile(url) { err in
            if let err {
                self.alert("Installation failed: \(err.localizedDescription)")
            } else {
                self.alert("Profile installed. You can now connect.")
            }
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        if vpnController.isPasswordlessEnabled() {
            passwordlessItem.title = "Passwordless Connect Enabled"
            passwordlessItem.isEnabled = false
            passwordlessItem.action = nil
        } else {
            passwordlessItem.title = "Enable Passwordless Connect…"
            passwordlessItem.isEnabled = true
            passwordlessItem.action = #selector(enablePasswordless)
        }

        let enabled = SMAppService.mainApp.status == .enabled
        loginItem.title = "Launch at Login"
        loginItem.state = enabled ? .on : .off
    }

    @objc private func toggleLaunchAtLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch {
            alert("Could not change login item: \(error.localizedDescription)")
        }
    }

    @objc private func enablePasswordless() {
        vpnController.enablePasswordless { err in
            if let err {
                self.alert("Setup failed: \(err.localizedDescription)")
            } else {
                self.alert("Done. Connect and disconnect no longer require a password.")
            }
        }
    }

    @objc private func showLogs() {
        if logViewer == nil {
            logViewer = LogViewer()
        }
        logViewer?.show()
    }

    private func styledHeader(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.labelColor,
        ])
    }

    private func alert(_ msg: String) {
        DispatchQueue.main.async {
            let a = NSAlert()
            a.messageText = msg
            a.addButton(withTitle: "OK")
            if #available(macOS 14, *) {
                NSApplication.shared.activate()
            } else {
                NSApplication.shared.activate(ignoringOtherApps: true)
            }
            a.runModal()
        }
    }
}
