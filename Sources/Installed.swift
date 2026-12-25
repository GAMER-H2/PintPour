import AppKit
import ServiceManagement

/// Where this copy of the app lives, and whether a package manager has
/// replaced it while it was running.
enum Installed {
    static let path = Bundle.main.bundlePath
    private static let running = Bundle.main.infoDictionary.flatMap(version) // read at launch
    static var agents = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")

    /// Homebrew gives each version its own folder and keeps a link to the
    /// current one. Anywhere else the path is already lasting.
    static func lasting(_ path: String) -> String {
        path.replacingOccurrences(of: #"/Cellar/pintpour/[^/]+/"#, with: "/opt/pintpour/", options: .regularExpression)
    }

    static var fromHomebrew: Bool { lasting(path) != path }
    static var isSettled: Bool { fromHomebrew || path.hasPrefix("/Applications/") || path.hasPrefix(NSHomeDirectory() + "/Applications/") }

    private static func version(_ info: [String: Any]) -> String? {
        guard let short = info["CFBundleShortVersionString"] as? String, let build = info["CFBundleVersion"] as? String else { return nil }
        return short + " " + build
    }

    /// True if a different copy is now where `path` was. A missing one is not.
    static func isReplaced(_ path: String = path, running: String? = running) -> Bool {
        let now = lasting(path)
        guard let data = FileManager.default.contents(atPath: now + "/Contents/Info.plist"),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let version = version(info) else { return false }
        func real(_ p: String) -> String { URL(fileURLWithPath: p).resolvingSymlinksInPath().path }
        return version != running || (now != path && real(now) != real(path))
    }

    /// Opens the new copy once this one has quit.
    static func restart() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        // the new copy may still be on its way into place, so try more than once
        p.arguments = ["-c", "while kill -0 $1 2>/dev/null; do sleep 0.2; done; for n in 1 2 3 4 5; do /usr/bin/open -g \"$2\" && exit; sleep 2; done",
                       "sh", String(getpid()), lasting(path)]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return }
        NSApp.terminate(nil)
    }

    // MARK: Starting at login

    private static var agent: URL { agents.appendingPathComponent("local.pintpour.login.plist") }

    static var startsAtLogin: Bool {
        fromHomebrew ? FileManager.default.fileExists(atPath: agent.path) : SMAppService.mainApp.status == .enabled
    }

    /// macOS ties a login item to one version's folder, which Homebrew deletes
    /// on upgrade, so there a small launch agent opens the lasting path.
    static func setStartsAtLogin(_ on: Bool) throws {
        if fromHomebrew {
            try setAgent(on ? lasting(path) : nil)
        } else {
            try? setAgent(nil)
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        }
    }

    static func setAgent(_ app: String?) throws {
        guard let app else {
            if FileManager.default.fileExists(atPath: agent.path) { try FileManager.default.removeItem(at: agent) }
            return
        }
        let job: [String: Any] = ["Label": "local.pintpour.login", "ProgramArguments": ["/usr/bin/open", "-g", app], "RunAtLoad": true,
                                  "AssociatedBundleIdentifiers": "local.pintpour"]
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0).write(to: agent, options: .atomic)
    }
}
