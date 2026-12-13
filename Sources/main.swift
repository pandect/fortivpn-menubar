// FortiVPN menu bar app for macOS — shows the openfortivpn tunnel state and
// toggles it.
//
// The VPN runs as a launchd daemon (see scripts/install-system); this app only
// starts and stops it through two sudo commands the sudoers rule allows without
// a password, and reads the state the daemon writes to /var/run/fortivpn-bar.
// So the tunnel survives quitting the app, and the app never runs as root.
//
//   click             connect (opens the SAML login page) / disconnect
//   right/⌃/⌥-click   menu: open login page again, open at login, quit

import AppKit
import ServiceManagement

let daemonLabel = "com.github.pandect.fortivpn-bar"
let daemonPlist = "/Library/LaunchDaemons/\(daemonLabel).plist"
let runDir = "/var/run/fortivpn-bar"

enum VPNState: String {
    case disconnected, connecting, connected, disconnecting, failed, missing

    var busy: Bool { self == .connecting || self == .disconnecting }
}

// MARK: - Reading the daemon's state

func readState() -> VPNState {
    guard FileManager.default.fileExists(atPath: daemonPlist) else { return .missing }
    guard let text = try? String(contentsOfFile: runDir + "/status", encoding: .utf8) else { return .disconnected }
    let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\t")
    let state = VPNState(rawValue: parts.first ?? "") ?? .disconnected
    switch state {
    case .connecting, .connected, .disconnecting:
        // A daemon that died without cleaning up leaves a stale status behind.
        // It runs as root, so kill(pid, 0) answers EPERM while it is alive.
        if parts.count > 1, let pid = Int32(parts[1]), pid > 0, kill(pid, 0) == 0 || errno == EPERM {
            return state
        }
        return .disconnected
    case .failed:
        return .failed
    default:
        return .disconnected
    }
}

/// The IPv4 address of the first ppp interface, which is the tunnel.
func tunnelAddress() -> String {
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0 else { return "" }
    defer { freeifaddrs(head) }
    var cursor = head
    while let entry = cursor {
        let ifa = entry.pointee
        cursor = ifa.ifa_next
        guard String(cString: ifa.ifa_name).hasPrefix("ppp"),
              let addr = ifa.ifa_addr,
              addr.pointee.sa_family == UInt8(AF_INET) else { continue }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
            return String(cString: host)
        }
    }
    return ""
}

/// This run's SAML login URL. The daemon writes it fresh for every run and
/// deletes it afterwards, so an old run's URL is never reused. Only http(s).
func loginURL() -> URL? {
    guard let text = try? String(contentsOfFile: runDir + "/login-url", encoding: .utf8),
          let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return nil }
    return url
}

/// Runs one of the two commands the sudoers rule allows. -n: never prompt.
func sudoLaunchctl(_ args: [String]) -> Bool {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
    process.arguments = ["-n", "/bin/launchctl"] + args
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return false }
    process.waitUntilExit()
    return process.terminationStatus == 0
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private let stateItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private var toggleItem: NSMenuItem!
    private var loginItem: NSMenuItem!
    private var openAtLoginItem: NSMenuItem?

    private var state: VPNState = .disconnected
    private var address = ""
    private var problem = ""            // last thing that went wrong, shown in tooltip and menu

    private var pollTimer: Timer?
    private var pulseTimer: Timer?
    private var pulseDim = false

    // Set when you connect: open the login page as soon as the daemon has it.
    private var loginRequestedAt: Date?
    private let loginWait: TimeInterval = 30

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(clicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        buildMenu()
        refresh()
        schedulePoll()
    }

    // MARK: Actions

    @objc private func clicked(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else { return }
        let wantsMenu = event.type == .rightMouseUp
            || event.modifierFlags.contains(.control)
            || event.modifierFlags.contains(.option)
        if wantsMenu {
            updateMenu()
            statusItem.menu = menu
            statusItem.button?.performClick(nil)   // shows the menu and returns when it closes
            statusItem.menu = nil
        } else {
            toggle()
        }
    }

    @objc private func toggle() {
        if state == .connected || state == .connecting {
            disconnect()
        } else {
            connect()
        }
    }

    private func connect() {
        if state == .missing {
            alert("FortiVPN is not set up yet",
                  "Run this once in a terminal, from the project folder:\n\nsudo ./scripts/install-system")
            return
        }
        problem = ""
        loginRequestedAt = Date()
        if !sudoLaunchctl(["kickstart", "system/\(daemonLabel)"]) {
            loginRequestedAt = nil
            problem = "Could not start the VPN"
            alert("Could not start the VPN",
                  "sudo refused to run launchctl without a password. Run scripts/install-system again with sudo.")
        }
        refresh()
        schedulePoll()
    }

    private func disconnect() {
        loginRequestedAt = nil
        _ = sudoLaunchctl(["kill", "SIGTERM", "system/\(daemonLabel)"])
        refresh()
        schedulePoll()
    }

    @objc private func openLoginPage() {
        if let url = loginURL() {
            NSWorkspace.shared.open(url)
        } else {
            alert("No login page yet", "openfortivpn has not offered a login URL for this connection.")
        }
    }

    @objc private func toggleOpenAtLogin() {
        guard #available(macOS 13.0, *) else { return }
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch {
            alert("Could not change Open at Login", error.localizedDescription)
        }
    }

    // MARK: State

    @objc private func pollTick() {
        refresh()
        schedulePoll()
    }

    /// Poll quickly while something is changing, slowly otherwise.
    private func schedulePoll() {
        pollTimer?.invalidate()
        let fast = state.busy || loginRequestedAt != nil
        pollTimer = Timer.scheduledTimer(timeInterval: fast ? 1 : 3, target: self,
                                         selector: #selector(pollTick), userInfo: nil, repeats: false)
    }

    private func refresh() {
        state = readState()
        address = state == .connected ? tunnelAddress() : ""

        if let requested = loginRequestedAt {
            let waited = Date().timeIntervalSince(requested)
            if state == .connecting, let url = loginURL() {
                NSWorkspace.shared.open(url)
                loginRequestedAt = nil
            } else if state == .connected {
                loginRequestedAt = nil
            } else if (state == .failed || state == .disconnected) && waited > 3 {
                // Give the daemon a moment to replace the previous run's status.
                loginRequestedAt = nil
            } else if waited > loginWait {
                loginRequestedAt = nil
                problem = "No login page was offered"
            }
        }
        if state == .connected { problem = "" }
        updateButton()
    }

    private func describe() -> String {
        switch state {
        case .connected: return "FortiVPN connected" + (address.isEmpty ? "" : " — " + address)
        case .connecting: return "FortiVPN waiting for login…"
        case .disconnecting: return "FortiVPN disconnecting…"
        case .failed: return "FortiVPN failed"
        case .missing: return "FortiVPN not set up"
        case .disconnected: return "FortiVPN disconnected"
        }
    }

    private func tooltip() -> String {
        var lines = [describe()]
        if !problem.isEmpty { lines.append(problem) }
        switch state {
        case .connected: lines.append("Click to disconnect")
        case .connecting: lines.append("Click to cancel · right-click to reopen the login page")
        case .failed: lines.append("Click to retry · log: sudo cat \(runDir)/openfortivpn.log")
        case .missing: lines.append("Run scripts/install-system with sudo")
        case .disconnected: lines.append("Click to connect")
        case .disconnecting: break
        }
        return lines.joined(separator: "\n")
    }

    // MARK: UI

    private func updateButton() {
        guard let button = statusItem.button else { return }
        // Shape alone says the state, in the menu bar's own colour so it reads
        // in light and dark mode: filled shield when connected, outline when
        // down, half-filled while changing.
        let symbol: String
        switch state {
        case .connected:
            symbol = "shield.fill"
        case .connecting, .disconnecting:
            symbol = "shield.lefthalf.filled"
        case .failed:
            symbol = "exclamationmark.shield"
        case .disconnected:
            symbol = "shield"
        case .missing:
            symbol = "shield.slash"
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: describe())
        image?.isTemplate = true
        button.image = image
        button.contentTintColor = nil
        button.appearsDisabled = false
        button.toolTip = tooltip()
        setPulsing(state.busy)
    }

    /// Breathe while waiting for login or tearing down.
    private func setPulsing(_ on: Bool) {
        if on && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            guard pulseTimer == nil else { return }
            pulseTimer = Timer.scheduledTimer(timeInterval: 0.7, target: self,
                                              selector: #selector(pulseTick), userInfo: nil, repeats: true)
        } else {
            pulseTimer?.invalidate()
            pulseTimer = nil
            pulseDim = false
            statusItem.button?.alphaValue = 1
        }
    }

    @objc private func pulseTick() {
        pulseDim.toggle()
        let target: CGFloat = pulseDim ? 0.35 : 1
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.7
            self.statusItem.button?.animator().alphaValue = target
        }
    }

    private func buildMenu() {
        menu.autoenablesItems = false
        stateItem.isEnabled = false
        menu.addItem(stateItem)
        menu.addItem(NSMenuItem.separator())

        toggleItem = menu.addItem(withTitle: "Connect", action: #selector(toggle), keyEquivalent: "")
        toggleItem.target = self
        loginItem = menu.addItem(withTitle: "Open Login Page", action: #selector(openLoginPage), keyEquivalent: "")
        loginItem.target = self
        menu.addItem(NSMenuItem.separator())

        if #available(macOS 13.0, *) {
            let item = menu.addItem(withTitle: "Open at Login", action: #selector(toggleOpenAtLogin), keyEquivalent: "")
            item.target = self
            openAtLoginItem = item
        }
        menu.addItem(withTitle: "Quit FortiVPN", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    private func updateMenu() {
        stateItem.title = problem.isEmpty ? describe() : describe() + " — " + problem
        switch state {
        case .connected: toggleItem.title = "Disconnect"
        case .connecting: toggleItem.title = "Cancel"
        default: toggleItem.title = "Connect"
        }
        toggleItem.isEnabled = state != .disconnecting
        loginItem.isEnabled = state == .connecting
        if #available(macOS 13.0, *) {
            openAtLoginItem?.state = SMAppService.mainApp.status == .enabled ? .on : .off
        }
    }

    private func alert(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // menu bar only, no Dock icon
app.run()
