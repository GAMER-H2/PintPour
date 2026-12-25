import AppKit
import Network
import UserNotifications
import notify

#if !TESTING
@main
#endif
final class App: NSObject, NSApplicationDelegate, NSMenuDelegate, UNUserNotificationCenterDelegate {
    private static let shared = App() // NSApplication holds its delegate weakly

    static func main() {
        let app = NSApplication.shared
        app.delegate = shared
        app.setActivationPolicy(.accessory)
        app.run()
    }

    private var status: NSStatusItem!
    let menu = NSMenu()
    private let network = NWPathMonitor()

    var report: Report?
    private var online = false
    private var checking = false
    private(set) var upgrade: Upgrade?
    private var step = "Starting…"
    private var stepItem: NSMenuItem?
    private var lastAttempt = Date.distantPast
    private var lastChecked: Date?
    private var checkError: String?
    private var terminalNote: String?
    var pintMissing = false
    private(set) var failure: (lines: [String], log: URL?)?
    private(set) var lastUpdate: [String]?
    private var announced = Set<String>()
    private var pour: Timer?

    // MARK: Life cycle

    func applicationDidFinishLaunching(_ note: Notification) {
        Settings.register()
        Settings.firstLaunch()
        lastUpdate = Settings.updateBeforeRestart
        Settings.updateBeforeRestart = nil
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.autosaveName = "PintPour"
        menu.delegate = self
        menu.autoenablesItems = false
        status.menu = menu
        refreshIcon()
        if Bundle.main.bundleIdentifier != nil { UNUserNotificationCenter.current().delegate = self }

        network.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async {
                guard let self else { return }
                let before = self.online
                self.online = path.status == .satisfied
                if self.online && !before { self.checkIfDue() }
            }
        }
        network.start(queue: DispatchQueue(label: "pintpour.network"))

        // A short tick against the clock keeps time across sleep.
        let tick = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            self?.restartIfReplaced()
            self?.checkIfDue()
        }
        tick.tolerance = 20
        RunLoop.main.add(tick, forMode: .common)

        var token: Int32 = 0
        notify_register_dispatch("pint.changed", &token, .main) { [weak self] _ in
            // pint was used somewhere else
            guard let self, self.upgrade == nil else { return }
            self.check(refresh: false)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard upgrade != nil else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "An update is still running"
        alert.informativeText = "It will carry on if you quit, but PintPour cannot ask for your password or tell you how it went."
        alert.addButton(withTitle: "Keep Open")
        alert.addButton(withTitle: "Quit Anyway")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow
    }

    // MARK: Checking

    private func checkIfDue() {
        guard online, !checking, upgrade == nil else { return }
        let interval = Settings.interval
        // the first check always happens; a failed one is retried sooner
        let wait = lastChecked == nil || checkError != nil ? (lastAttempt == .distantPast ? 0 : 900) : interval
        guard interval > 0 || lastAttempt == .distantPast, Date().timeIntervalSince(lastAttempt) >= wait else { return }
        check(refresh: true)
    }

    private func check(refresh: Bool, animated: Bool = false) {
        guard !checking, upgrade == nil else { return }
        checking = true
        if refresh { lastAttempt = Date() }
        if animated { startPouring() }
        rebuildIfOpen()
        Pint.report(refresh: refresh, greedy: Settings.bool("greedy")) { [weak self] result in
            guard let self else { return }
            self.checking = false
            self.stopPouring()
            self.pintMissing = Pint.locate() == nil
            switch result {
            case .success(let r):
                self.report = r
                self.checkError = r.errors.first
                if refresh && r.errors.isEmpty { self.lastChecked = Date() }
                self.announce(r)
            case .failure(let error):
                self.checkError = error.localizedDescription
            }
            self.refreshIcon()
            self.rebuildIfOpen()
            self.restartIfReplaced()
        }
    }

    /// Moves to the new version after PintPour itself was upgraded, unless
    /// something is going on or waiting to be read.
    private func restartIfReplaced() {
        guard upgrade == nil, !checking, !menuIsOpen, failure == nil, terminalNote == nil else { return }
        let newer = Installed.newer()
        guard newer != nil && Settings.isFirstTry(copying: newer) || Installed.isReplaced() else { return }
        Settings.updateBeforeRestart = lastUpdate
        do { try Installed.swap(with: newer) } catch { return }
        NSApp.terminate(nil)
    }

    // MARK: Updating

    func update(_ packages: [Package] = []) {
        guard upgrade == nil, !checking else { return }
        let open = (report?.running ?? []).filter { $0 != "PintPour" } // it restarts itself
        if !open.isEmpty {
            let alert = NSAlert()
            alert.messageText = "\(ListFormatter.localizedString(byJoining: open)) \(open.count == 1 ? "is" : "are") open"
            alert.informativeText = "Updating may close \(open.count == 1 ? "it" : "them"). Save your work first."
            alert.addButton(withTitle: "Update")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        failure = nil
        step = "Starting…"
        do {
            let run = try Upgrade(packages: packages, greedy: Settings.bool("greedy"), clean: Settings.bool("clean"),
                                  onLine: { [weak self] line in
                                      self?.step = line
                                      self?.stepItem?.title = Self.short(line)
                                  }, done: { [weak self] ok, cancelled in self?.finished(ok: ok, cancelled: cancelled) })
            upgrade = run
            startPouring()
        } catch {
            failure = ([error.localizedDescription], nil)
        }
        rebuildIfOpen()
    }

    private func finished(ok: Bool, cancelled: Bool) {
        guard let run = upgrade else { return }
        upgrade = nil
        stopPouring()
        let done = Pint.upgraded(since: run.started)
        if ok || !done.isEmpty { lastUpdate = done }
        if cancelled {
            failure = (["You cancelled the password request, so some packages were left alone"], run.log)
        } else if !ok {
            let lines = Upgrade.problems(in: run.log)
            failure = (lines.isEmpty ? ["pint stopped before it was done"] : lines, run.log)
        }
        if Settings.bool("notifyDone"), !cancelled {
            if ok {
                post("Cheers, all topped up", done.isEmpty ? "Everything was already up to date." : Self.count(done.count, "package") + " updated.")
            } else {
                post("The update did not finish", failure?.lines.first ?? "")
            }
        }
        check(refresh: false)
    }

    private func updateInTerminal() {
        TerminalApp.update(greedy: Settings.bool("greedy"), clean: Settings.bool("clean")) { [weak self] message in
            self?.terminalNote = message
        }
    }

    // MARK: Notifications

    private func announce(_ r: Report) {
        let names = Set(r.upgrades.map { $0.spec + $0.new })
        let fresh = names.subtracting(announced)
        announced = names
        guard Settings.bool("notifyNew"), !fresh.isEmpty else { return }
        post("Time for a refill", "\(Self.count(r.upgrades.count, "update")) available: " + r.upgrades.prefix(4).map(\.name).joined(separator: ", ")
             + (r.upgrades.count > 4 ? " and more" : ""))
    }

    private func post(_ title: String, _ body: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .list] }

    // MARK: Icon

    private func refreshIcon() {
        guard pour == nil, let button = status.button else { return }
        let level: CGFloat, text: String
        if let r = report {
            level = r.upgrades.isEmpty ? 1 : 0.5
            text = r.upgrades.isEmpty ? "Everything is up to date" : Self.count(r.upgrades.count, "update") + " available"
        } else {
            level = 0
            text = "Not checked yet"
        }
        button.image = Glass.menuBarImage(level: level)
        button.toolTip = "PintPour: " + text
        button.setAccessibilityLabel("PintPour, " + text)
    }

    private func startPouring() {
        guard pour == nil else { return }
        status.button?.toolTip = "PintPour: working"
        status.button?.setAccessibilityLabel("PintPour, working")
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            status.button?.image = Glass.menuBarImage(level: 0.25)
            return
        }
        // fill the glass, pause when full, start again
        let frames = (0...20).map { Glass.menuBarImage(level: CGFloat($0) / 20) }
        var n = 0
        let timer = Timer(timeInterval: 0.09, repeats: true) { [weak self] _ in
            self?.status.button?.image = frames[min(n, frames.count - 1)]
            n = (n + 1) % (frames.count + 6)
        }
        RunLoop.main.add(timer, forMode: .common)
        pour = timer
    }

    private func stopPouring() {
        pour?.invalidate()
        pour = nil
        refreshIcon()
    }

    // MARK: Menu

    private var menuIsOpen = false
    func menuWillOpen(_ m: NSMenu) { if m === menu { menuIsOpen = true } }
    func menuDidClose(_ m: NSMenu) { if m === menu { menuIsOpen = false } }
    func menuNeedsUpdate(_ m: NSMenu) {
        guard m === menu else { return }
        if pintMissing, Pint.locate() != nil { // installed since the last check
            pintMissing = false
            check(refresh: true)
        }
        rebuild()
    }
    private func rebuildIfOpen() { if menuIsOpen { rebuild() } }

    static func count(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }
    static func short(_ s: String, _ n: Int = 48) -> String { s.count > n ? s.prefix(n - 1) + "…" : s }

    @discardableResult
    private func add(_ title: String, to m: NSMenu, on: Bool? = nil, enabled: Bool = true, symbol: String? = nil,
                     action: (() -> Void)? = nil) -> NSMenuItem {
        let item = ActionItem(title, action)
        item.isEnabled = enabled
        if let on { item.state = on ? .on : .off }
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        m.addItem(item)
        return item
    }

    @discardableResult
    private func submenu(_ title: String, of m: NSMenu, symbol: String? = nil, fill: (NSMenu) -> Void) -> NSMenuItem {
        let item = add(title, to: m, symbol: symbol)
        let sub = NSMenu(title: title)
        sub.autoenablesItems = false
        fill(sub)
        item.submenu = sub
        return item
    }

    func rebuild() {
        menu.removeAllItems()
        stepItem = nil
        let busy = checking || upgrade != nil

        if upgrade != nil {
            add("Updating in the Background", to: menu, enabled: false)
            stepItem = add(Self.short(step), to: menu, enabled: false)
        } else if checking {
            add("Checking for Updates…", to: menu, enabled: false)
        } else if pintMissing {
            add("pint Is Not Installed", to: menu, enabled: false)
            add("How to Install pint…", to: menu) { NSWorkspace.shared.open(Pint.website) }
        } else {
            addPackages()
        }
        if let terminalNote {
            submenu("Update in Terminal", of: menu, symbol: "exclamationmark.triangle") { m in
                add(Self.short(terminalNote, 90), to: m, enabled: false).toolTip = terminalNote
                m.addItem(.separator())
                add("Dismiss", to: m) { [weak self] in self?.terminalNote = nil }
            }
        }
        if let failure, upgrade == nil {
            submenu("Last Update Did Not Finish", of: menu, symbol: "exclamationmark.triangle") { m in
                for l in failure.lines { add(Self.short(l, 90), to: m, enabled: false).toolTip = l }
                m.addItem(.separator())
                if let log = failure.log { add("Show Log", to: m) { NSWorkspace.shared.open(log) } }
                add("Dismiss", to: m) { [weak self] in self?.failure = nil }
            }
        }
        menu.addItem(.separator())

        add("Update in Background", to: menu, enabled: !busy && !pintMissing) { [weak self] in self?.update() }
        add("Update in Terminal…", to: menu, enabled: !busy && !pintMissing) { [weak self] in self?.updateInTerminal() }
        add("Check for Updates", to: menu, enabled: !busy) { [weak self] in self?.check(refresh: true, animated: true) }
        menu.addItem(.separator())

        if let done = lastUpdate, upgrade == nil {
            if done.isEmpty {
                add("Last Update: No Changes", to: menu, enabled: false)
            } else {
                submenu("Last Update: \(Self.count(done.count, "Package"))", of: menu) { m in for p in done { add(p, to: m) } }
            }
        }
        add(checkedText(), to: menu, enabled: false).toolTip = checkError
        menu.addItem(.separator())

        submenu("Options", of: menu, fill: fillOptions)
        menu.addItem(.separator())
        add("About PintPour", to: menu) {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.orderFrontStandardAboutPanel(nil)
        }
        add("Quit PintPour", to: menu) { NSApp.terminate(nil) }.keyEquivalent = "q"
    }

    private func checkedText() -> String {
        if !online && lastChecked == nil { return "Waiting for an Internet Connection" }
        if checkError != nil { return "Last Check Failed" }
        guard let lastChecked else { return "Not Checked Yet" }
        if Date().timeIntervalSince(lastChecked) < 60 { return "Checked Just Now" }
        let f = RelativeDateTimeFormatter()
        f.dateTimeStyle = .named
        return "Checked " + f.localizedString(for: lastChecked, relativeTo: Date())
    }

    private func addPackages() {
        guard let r = report else { return }
        if r.upgrades.isEmpty {
            add("Everything Is Up to Date", to: menu, enabled: false)
        } else {
            submenu("\(Self.count(r.upgrades.count, "Update")) Available", of: menu) { m in
                for p in r.upgrades {
                    let item = submenu(p.name, of: m) { s in
                        add("\(p.old) → \(p.new)", to: s, enabled: false)
                        s.addItem(.separator())
                        add("Update Only This", to: s) { [weak self] in self?.update([p]) }
                        add("Hold at \(p.old)", to: s) { [weak self] in self?.hold(p, true) }
                    }
                    let text = NSMutableAttributedString(string: p.name, attributes: [.font: NSFont.menuFont(ofSize: 0)])
                    text.append(NSAttributedString(string: "  \(Self.short(p.old, 16)) → \(Self.short(p.new, 16))",
                                                   attributes: [.font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.secondaryLabelColor]))
                    item.attributedTitle = text
                    item.toolTip = "\(p.source): \(p.old) → \(p.new)"
                }
                if !r.selfUpdating.isEmpty {
                    m.addItem(.separator())
                    add("Skipping \(Self.count(r.selfUpdating.count, "Self-Updating App"))", to: m, enabled: false)
                }
            }
        }
        if !r.held.isEmpty {
            submenu("\(r.held.count) Held Back", of: menu) { m in
                for p in r.held {
                    submenu(p.name, of: m) { s in
                        add("Staying at \(p.old), \(p.new) is out", to: s, enabled: false)
                        add("Allow Updates Again", to: s) { [weak self] in self?.hold(p, false) }
                    }
                }
            }
        }
    }

    private func hold(_ p: Package, _ on: Bool) {
        Pint.run([on ? "hold" : "unhold", p.spec]) { [weak self] result in
            if case .failure(let e) = result { self?.failure = ([e.localizedDescription], nil) }
            self?.check(refresh: false)
        }
    }

    private func fillOptions(_ m: NSMenu) {
        func toggle(_ title: String, _ key: String, _ tip: String, then: (() -> Void)? = nil) {
            add(title, to: m, on: Settings.bool(key)) { Settings.toggle(key); then?() }.toolTip = tip
        }
        add("Start at Login", to: m, on: Settings.startsAtLogin) { [weak self] in
            do { try Settings.setStartsAtLogin(!Settings.startsAtLogin) } catch { self?.failure = ([error.localizedDescription], nil) }
        }
        m.addItem(.separator())
        toggle("Greedy Mode", "greedy", "Also update apps that normally update themselves, such as Chrome or Slack") { [weak self] in
            self?.check(refresh: false)
        }
        toggle("Clean Up After Updating", "clean", "Remove caches, old versions and unused dependencies once an update finishes")
        m.addItem(.separator())
        toggle("Notify When Updates Are Available", "notifyNew", "Show a banner when a check finds something new")
        toggle("Notify When an Update Finishes", "notifyDone", "Show a banner when a background update ends")
        m.addItem(.separator())
        submenu("Check Automatically", of: m) { s in
            for (title, hours) in [("Every Hour", 1.0), ("Every 4 Hours", 4), ("Every 12 Hours", 12), ("Every Day", 24), ("Only at Login", 0)] {
                add(title, to: s, on: Settings.interval == hours * 3600) { [weak self] in
                    Settings.interval = hours * 3600
                    self?.checkIfDue()
                }
            }
        }
        submenu("Update in Terminal With", of: m) { s in
            let standard = TerminalApp.systemDefault.map(TerminalApp.name) ?? "Terminal"
            add("System Default (\(standard))", to: s, on: Settings.terminal == nil) { Settings.terminal = nil }
            s.addItem(.separator())
            for app in TerminalApp.installed {
                add(TerminalApp.name(app.url), to: s, on: Settings.terminal == app.id) { Settings.terminal = app.id }
            }
        }
        m.addItem(.separator())
        add("Show Logs in Finder", to: m) {
            try? FileManager.default.createDirectory(at: Pint.logs, withIntermediateDirectories: true)
            NSWorkspace.shared.open(Pint.logs)
        }
    }
}

/// A menu item that runs a closure.
final class ActionItem: NSMenuItem {
    private let run: (() -> Void)?

    init(_ title: String, _ run: (() -> Void)?) {
        self.run = run
        super.init(title: title, action: run == nil ? nil : #selector(fire), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() { run?() }
}
