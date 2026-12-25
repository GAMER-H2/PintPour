import AppKit
import ServiceManagement

/// Where this copy of the app lives, and whether a package manager has
/// replaced it while it was running.
enum Installed {
    static let path = Bundle.main.bundlePath
    private static let running = Bundle.main.infoDictionary.flatMap(version) // read at launch

    static var isSettled: Bool { path.hasPrefix("/Applications/") || path.hasPrefix(NSHomeDirectory() + "/Applications/") }

    /// Where Homebrew keeps the version it installed. It cannot write to
    /// Applications, so the `pintpour` command copies the app there.
    static let homebrew = ["/opt/homebrew", "/usr/local"].map { $0 + "/opt/pintpour/PintPour.app" }

    private static func info(_ app: String) -> [String: Any]? {
        FileManager.default.contents(atPath: app + "/Contents/Info.plist")
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
    }

    private static func version(_ info: [String: Any]) -> String? {
        guard let short = info["CFBundleShortVersionString"] as? String, let build = info["CFBundleVersion"] as? String else { return nil }
        return short + " " + build
    }

    private static func build(_ info: [String: Any]?) -> Int { (info?["CFBundleVersion"] as? String).flatMap(Int.init) ?? 0 }

    /// True if another version is now at `path`. A missing app is not one.
    static func isReplaced(_ path: String = path, running: String? = running) -> Bool {
        guard let version = info(path).flatMap(version) else { return false }
        return version != running
    }

    /// Homebrew's copy, if it is newer than the one at `path`.
    static func newer(than path: String = path, in places: [String] = homebrew) -> String? {
        guard !places.contains(path), let here = info(path) else { return nil }
        return places.first { build(info($0)) > build(here) }
    }

    /// Opens the app at `path` once process `pid` has quit, first replacing it
    /// with `source` if given. The old copy stays if that goes wrong.
    static func swap(_ path: String = path, with source: String?, after pid: pid_t = getpid()) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", """
            while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
            if [ -n "$3" ]; then
              rm -rf "$2.new" "$2.old"
              if /usr/bin/ditto "$3" "$2.new" && mv "$2" "$2.old"; then
                mv "$2.new" "$2" || mv "$2.old" "$2"
              fi
              rm -rf "$2.new" "$2.old"
            fi
            # another installer may still be putting it in place
            for n in 1 2 3 4 5; do /usr/bin/open -g "$2" && exit; sleep 2; done
            """, "sh", String(pid), path, source ?? ""]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
    }

    static var startsAtLogin: Bool { SMAppService.mainApp.status == .enabled }
    static func setStartsAtLogin(_ on: Bool) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }
}
