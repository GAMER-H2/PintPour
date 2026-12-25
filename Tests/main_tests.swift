import AppKit

@main
enum Tests {
    static var failed = 0
    static func expect(_ ok: Bool, _ what: String) {
        print((ok ? "ok    " : "FAIL  ") + what)
        if !ok { failed += 1 }
    }

    static func shell(_ command: String, env: [String: String] = [:]) -> (Process, Pipe) {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", command]
        p.environment = ProcessInfo.processInfo.environment.merging(env) { $1 }
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        return (p, out)
    }

    /// Runs off the main thread so pop-ups can use it, as in the app.
    static func finish(_ p: Process, _ out: Pipe) -> String {
        var text: String?
        DispatchQueue.global().async {
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            DispatchQueue.main.async { text = String(decoding: data, as: UTF8.self) }
        }
        while text == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        return text!
    }

    static func main() {
        _ = NSApplication.shared
        Settings.register()
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "open" { return live(CommandLine.arguments[2]) }
        ancestry()
        try! passwords()
        parsing()
        menus()
        script()
        finding()
        try! installed()
        backgroundUpdate()
        print(failed == 0 ? "all passed" : "\(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }

    static func ancestry() {
        // 10 pint > 20 sudo > 30 askpass > 40 nc
        let up: [pid_t: pid_t] = [40: 30, 30: 20, 20: 10, 10: 1, 60: 50, 50: 1, 80: 70, 70: 10]
        let path: (pid_t) -> String? = { [20: "/usr/bin/sudo", 50: "/usr/bin/sudo", 70: "/tmp/sudo"][$0] }
        func who(_ peer: pid_t, _ root: pid_t) -> pid_t? {
            PasswordServer.sudo(above: peer, inside: root, parent: { up[$0] }, path: path)
        }
        expect(who(40, 10) == 20, "sudo inside pint gets an answer")
        expect(who(60, 10) == nil, "sudo outside pint is refused")
        expect(who(80, 10) == nil, "something merely called sudo is refused")
        expect(who(40, 0) == nil, "nobody is answered before pint starts")
    }

    static func passwords() throws {
        var asked = 0
        let server = try PasswordServer { _ in asked += 1; return "secret" }
        let (p, out) = shell("\"$S\"; echo \"exit $?\"", env: ["S": server.script])
        try p.run()
        server.root = p.processIdentifier
        let text = finish(p, out)
        expect(text.contains("exit 1") && !text.contains("secret") && asked == 0, "running the script directly reveals nothing")
        let folder = URL(fileURLWithPath: server.script).deletingLastPathComponent().path
        let mode = (try FileManager.default.attributesOfItem(atPath: folder)[.posixPermissions] as! NSNumber).intValue
        expect(mode == 0o700, "the socket folder is private")
        server.stop()
        expect(!FileManager.default.fileExists(atPath: folder), "stopping removes the folder")

        // The real sudo, with a wrong password and then Cancel. Never succeeds.
        var calls: [Bool] = []
        let real = try PasswordServer { wrong in calls.append(wrong); return calls.count == 1 ? "certainly-not-it-\(getpid())" : nil }
        let (q, qout) = shell("sleep 0.3; /usr/bin/sudo -k -A true; echo \"exit $?\"", env: ["SUDO_ASKPASS": real.script])
        try q.run()
        real.root = q.processIdentifier
        let said = finish(q, qout)
        expect(calls == [false, true], "sudo asks, then asks again marked as wrong \(calls)")
        expect(real.cancelled && said.contains("exit 1"), "cancelling makes sudo give up")
        real.stop()

        let (alert, field) = PasswordServer.alert(wrong: true)
        expect(alert.accessoryView === field && alert.informativeText.contains("not right") && alert.buttons.count == 2, "password pop-up")
    }

    static func parsing() {
        let json = #"{"upgrades":[{"source":"brew","name":"a","old":"1","new":"2"},{"source":"me/tap","name":"b","old":"1","new":"2"}],"held":[],"selfUpdating":[],"running":[],"errors":[]}"#
        let r = try? JSONDecoder().decode(Report.self, from: Data(json.utf8))
        expect(r?.upgrades.map(\.spec) == ["brew/a", "me/tap/b"], "report decodes")
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("pintpour-test.log")
        try? " → Upgrading tree\n   detail\n:: Proceed with upgrade? [Y/n] y\n".write(to: log, atomically: true, encoding: .utf8)
        expect(Upgrade.lastStep(in: log) == "Upgrading tree", "progress line")
        try? " ✗ brew/bat was not upgraded\nerror: no network\n".write(to: log, atomically: true, encoding: .utf8)
        expect(Upgrade.problems(in: log) == ["brew/bat was not upgraded", "no network"], "error lines")
        try? FileManager.default.removeItem(at: log)
    }

    static func dump(_ m: NSMenu, _ indent: String = "") -> [String] {
        m.items.flatMap { i -> [String] in
            [indent + (i.isSeparatorItem ? "—" : (i.state == .on ? "✓ " : "") + (i.attributedTitle?.string ?? i.title))]
                + (i.submenu.map { dump($0, indent + "    ") } ?? [])
        }
    }

    static func menus() {
        let app = App()
        app.report = Report(upgrades: [Package(source: "brew", name: "ffmpeg", old: "9.0", new: "9.1"), Package(source: "cask", name: "firefox", old: "161", new: "162")],
                            held: [Package(source: "brew", name: "node", old: "24", new: "25")], selfUpdating: [], running: [], errors: [])
        app.rebuild()
        let lines = dump(app.menu)
        expect(lines.contains("2 Updates Available") && lines.contains("    ffmpeg  9.0 → 9.1"), "menu lists updates")
        expect(lines.contains("            ✓ Every 4 Hours") || lines.contains("        ✓ Every 4 Hours"), "four hours is the default")
        if CommandLine.arguments.contains("-v") { print(lines.joined(separator: "\n")) }
    }

    static func finding() {
        guard let real = Pint.locate() else { return expect(false, "these tests need pint installed: \(Pint.website)") }
        let fake = FileManager.default.temporaryDirectory.appendingPathComponent("pintpour-fake-\(getpid())")
        defer { try? FileManager.default.removeItem(at: fake) }
        try? "#!/bin/sh\necho 'pint - Prometheus rule linter'\n".write(to: fake, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        expect(Pint.search(["/nowhere/pint", fake.path]) == nil, "another program called pint is not used")
        expect(Pint.search([fake.path, real.path]) == real, "finds the right pint")
        let app = App()
        app.pintMissing = true
        app.rebuild()
        expect(dump(app.menu).contains("How to Install pint…")
            && app.menu.items.first { $0.title == "Update in Background" }?.isEnabled == false, "menu explains when pint is missing")
    }

    static func installed() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("pintpour-installed-\(getpid())")
        defer { try? fm.removeItem(at: root) }
        func put(_ path: String, _ version: String) throws -> String {
            let app = root.appendingPathComponent(path + "/PintPour.app")
            try fm.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleShortVersionString": version, "CFBundleVersion": "1"], format: .xml, options: 0)
                .write(to: app.appendingPathComponent("Contents/Info.plist"))
            return app.path
        }
        let plain = try put("Applications", "1.0")
        expect(!Installed.isReplaced(plain, running: "1.0 1"), "the same version is not a replacement")
        expect(Installed.isReplaced(plain, running: "0.9 1"), "a new version in the same place is noticed")
        expect(!Installed.isReplaced(root.path + "/gone/PintPour.app", running: "1.0 1"), "an uninstalled app is not a replacement")

        let old = try put("Cellar/pintpour/1.0", "1.0")
        let link = root.appendingPathComponent("opt/pintpour")
        try fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("Cellar/pintpour/1.0"))
        expect(Installed.lasting(old) == link.path + "/PintPour.app" && Installed.lasting(plain) == plain, "finds Homebrew's lasting path")
        expect(!Installed.isReplaced(old, running: "1.0 1"), "Homebrew: current version stays")
        _ = try put("Cellar/pintpour/1.0_1", "1.0")
        try fm.removeItem(at: link)
        try fm.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("Cellar/pintpour/1.0_1"))
        try fm.removeItem(at: root.appendingPathComponent("Cellar/pintpour/1.0"))
        expect(Installed.isReplaced(old, running: "1.0 1"), "Homebrew: a rebuilt package is noticed after the old folder is gone")

        Installed.agents = root.appendingPathComponent("agents")
        let agent = Installed.agents.appendingPathComponent("local.pintpour.login.plist")
        try Installed.setAgent("/some/PintPour.app")
        let (p, out) = shell("/usr/bin/plutil -lint \"$A\"", env: ["A": agent.path])
        try p.run()
        expect(finish(p, out).contains("OK"), "login agent is valid")
        try Installed.setAgent(nil)
        expect(!fm.fileExists(atPath: agent.path), "login agent can be removed")
    }

    static func script() {
        let s = TerminalApp.script(tool: "/tmp/it's here/pint", arguments: ["up", "--greedy"])
        expect(s.contains(#"'/tmp/it'\''s here/pint' 'up' '--greedy'"#), "terminal script quotes paths")
        expect(!s.contains("on unused"), "leaves other windows alone when Terminal was already open")
        for (fresh, what) in [(false, "terminal script parses"), (true, "terminal script parses after a cold start")] {
            let t = TerminalApp.script(tool: "/tmp/it's here/pint", arguments: ["up"], freshTerminal: fresh)
            let (p, out) = shell("printf '%s' \"$T\" | /bin/zsh -n && echo fine", env: ["T": t])
            try? p.run()
            expect(finish(p, out).contains("fine"), what)
        }
    }

    /// `build/tests open <bundle id>`: opens a real terminal on a harmless
    /// command, with a two second wait in place of Enter. Not part of a normal run.
    static func live(_ id: String) {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return print("not installed: \(id)") }
        var message: String??
        TerminalApp.open(app, tool: "/bin/echo", arguments: ["it's", "up"], edit: { $0.replacingOccurrences(of: "read -r", with: "sleep 2") }) { message = $0 }
        while message == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        print("opened \(id): \((message ?? nil) ?? "no message")")
    }

    /// The whole chain with a stand-in brew: check, update, password, result.
    static func backgroundUpdate() {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("pintpour-e2e-\(getpid())")
        defer { try? fm.removeItem(at: root) }
        let brew = root.appendingPathComponent("bin/brew")
        let keg = root.appendingPathComponent("Cellar/tree")
        let api = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/Homebrew/api")
        do {
            for d in ["bin", "Cellar/tree/1.0", "cache"] { try fm.createDirectory(at: root.appendingPathComponent(d), withIntermediateDirectories: true) }
            try fm.createSymbolicLink(at: root.appendingPathComponent("cache/api"), withDestinationURL: api)
            try #"{"installed_on_request":true}"#.write(to: keg.appendingPathComponent("1.0/INSTALL_RECEIPT.json"), atomically: true, encoding: .utf8)
            try """
            #!/bin/sh
            cd "\(root.path)"
            case "$1" in
              outdated) if [ -d Cellar/tree/1.0 ]; then echo '{"formulae":[{"name":"tree","installed_versions":["1.0"],"current_version":"9.9"}],"casks":[]}'
                        else echo '{"formulae":[],"casks":[]}'; fi ;;
              upgrade) echo "==> Upgrading tree"; sleep 1.5
                       if [ -f sudo ]; then /usr/bin/sudo -k -A true || { echo "Error: needs a password" >&2; exit 1; }; fi
                       mv Cellar/tree/1.0 Cellar/tree/9.9 ;;
            esac
            """.write(to: brew, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: brew.path)
            try Data().write(to: root.appendingPathComponent("sudo"))
        } catch { return expect(false, "set-up: \(error)") }
        for (k, v) in ["PINT_BREW": brew.path, "PINT_PORT": "none", "PINT_STATE": root.path + "/state", "PINT_CACHE": root.path + "/pc", "HOMEBREW_CACHE": root.path + "/cache"] { setenv(k, v, 1) }
        Pint.logs = root.appendingPathComponent("logs")

        func wait(_ seconds: Double = 40, until ok: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while !ok() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            return ok()
        }
        let app = App()
        app.applicationDidFinishLaunching(Notification(name: .init("test")))
        expect(wait { app.report?.upgrades.first?.name == "tree" }, "checks by itself at start")

        // cancelled password: reported, nothing changed
        var prompts = 0
        PasswordServer.prompt = { _ in prompts += 1; return nil }
        app.update()
        expect(app.upgrade != nil, "background update starts")
        expect(wait { app.rebuild(); return dump(app.menu).contains("Upgrading tree") }, "menu shows live progress")
        expect(wait { app.upgrade == nil }, "update ends")
        expect(prompts == 1 && app.failure?.lines.first?.contains("cancelled") == true, "sudo inside brew reaches the pop-up once, cancel is explained")

        // no password needed: succeeds and the glass is full again
        try? fm.removeItem(at: root.appendingPathComponent("sudo"))
        _ = wait(1) { false } // let the follow-up check finish
        app.update()
        expect(wait { app.upgrade == nil && app.report?.upgrades.isEmpty == true }, "update succeeds and the list empties")
        expect(app.lastUpdate == ["brew/tree 1.0 → 9.9"] && app.failure == nil, "result is shown: \(app.lastUpdate ?? [])")
        if app.failure != nil { print(app.failure!.lines) }
    }
}
