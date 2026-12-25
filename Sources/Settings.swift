import AppKit
import UniformTypeIdentifiers

enum Settings {
    private static let store = UserDefaults.standard

    static func register() {
        store.register(defaults: ["interval": 4 * 3600.0, "greedy": false, "clean": true, "notifyDone": true, "notifyNew": false])
    }

    static var interval: TimeInterval {
        get { store.double(forKey: "interval") } // 0 means only when asked
        set { store.set(newValue, forKey: "interval") }
    }
    static var terminal: String? {
        get { store.string(forKey: "terminal") } // nil means the system default
        set { store.set(newValue, forKey: "terminal") }
    }
    static func bool(_ key: String) -> Bool { store.bool(forKey: key) }
    static func toggle(_ key: String) { store.set(!store.bool(forKey: key), forKey: key) }

    static var startsAtLogin: Bool { Installed.startsAtLogin }
    static func setStartsAtLogin(_ on: Bool) throws {
        try Installed.setStartsAtLogin(on)
        store.set(on, forKey: "startAtLogin")
    }

    /// The first launch turns on starting at login. Moving to another way of
    /// installing keeps the choice. Copies run from elsewhere are left out.
    static func firstLaunch() {
        guard Installed.isSettled else { return }
        let here = Installed.path, before = store.string(forKey: "launchedFrom")
        guard before != here else { return }
        store.set(here, forKey: "launchedFrom")
        if before == nil, store.bool(forKey: "launchedBefore"), here == "/Applications/PintPour.app" { // 0.1.0, still in place
            store.set(startsAtLogin, forKey: "startAtLogin")
            return
        }
        store.set(true, forKey: "launchedBefore")
        try? setStartsAtLogin(store.object(forKey: "startAtLogin") as? Bool ?? true)
    }

    /// Each new copy is tried once, or a folder that cannot be written to
    /// would make the app restart for ever.
    static func isFirstTry(copying app: String?) -> Bool {
        let real = app.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
        defer { store.set(real, forKey: "lastCopied") }
        return store.string(forKey: "lastCopied") != real
    }

    /// What the last update did, kept over a restart into a new version.
    static var updateBeforeRestart: [String]? {
        get { store.stringArray(forKey: "updateBeforeRestart") }
        set { store.set(newValue, forKey: "updateBeforeRestart") }
    }
}

enum TerminalApp {
    private static let known = ["com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "net.kovidgoyal.kitty",
                                "dev.warp.Warp-Stable", "com.github.wez.wezterm", "org.alacritty"]

    static func name(_ url: URL) -> String { FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "") }

    static var installed: [(id: String, url: URL)] {
        known.compactMap { id in NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { (id, $0) } }
    }

    static var systemDefault: URL? {
        UTType(filenameExtension: "command").flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) }
    }

    static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    static func script(tool: String, arguments: [String], freshTerminal: Bool = false) -> String {
        """
        #!/bin/zsh
        # Written by PintPour each time you choose Update in Terminal.
        mine=$(tty)
        \(leave)
        \(freshTerminal ? tidyTerminal : "")
        clear
        cd ~
        \(([tool] + arguments).map(shellQuote).joined(separator: " "))
        /usr/bin/notifyutil -p pint.changed
        trap 'leave; exit 0' HUP  # the window was closed instead of pressing Enter
        echo
        printf 'Press Enter to close this window '
        read -r
        leave
        exit 0

        """
    }

    /// Closes this window where the terminal would keep it (Terminal), then quits
    /// the app if that was its last session. Ignores the
    /// hangup that closing the window sends, as it has to outlive it. kitty needs neither: its instance was started to quit by itself.
    private static let leave = #"""
    leave() {
      case $TERM_PROGRAM in
      Apple_Terminal)
        (trap '' HUP; sleep 0.5; /usr/bin/osascript -e 'on run argv
          tell application "Terminal"
            repeat with w in windows
              if (count of tabs of w) is 1 and tty of tab 1 of w is item 1 of argv then
                close w saving no
                exit repeat
              end if
            end repeat
            repeat 12 times
              delay 0.25
              if (count of windows) is 0 then
                quit
                return
              end if
            end repeat
          end tell
        end run' "$mine") </dev/null >/dev/null 2>&1 &! ;;
      ghostty)
        (trap '' HUP; /usr/bin/osascript -e 'tell application id "com.mitchellh.ghostty"
          repeat 12 times
            delay 0.25
            if (count of windows) is 0 and (count of terminals) is 0 then
              quit
              return
            end if
          end repeat
        end tell') </dev/null >/dev/null 2>&1 &! ;;
      esac
    }
    """#

    /// When Terminal was not running, macOS also brings up an empty or restored
    /// window. This closes those that hold nothing but a prompt, and leaves any
    /// with a command, output, a second tab or something running.
    private static let tidyTerminal = #"""
    if [[ $TERM_PROGRAM == Apple_Terminal ]]; then
      (/usr/bin/osascript -e 'on run argv
        tell application "Terminal"
          set others to id of windows
          repeat 12 times
            repeat with i in others
              if application "Terminal" is not running then return -- asking would start it again
              try
                set w to window id i
                if (count of tabs of w) is 1 and tty of tab 1 of w is not item 1 of argv and not (busy of tab 1 of w) then
                  if my unused(history of tab 1 of w) then close w saving no
                end if
              end try
            end repeat
            delay 0.25
          end repeat
        end tell
      end run
      on unused(t)
        set prompts to 0
        repeat with p in paragraphs of t
          set l to contents of p
          repeat while l ends with " "
            if length of l is 1 then
              set l to ""
            else
              set l to text 1 thru -2 of l
            end if
          end repeat
          if l is not "" and l does not start with "Last login: " and l does not start with "Restored session: " and l does not start with "  [Restored " then
            if (last character of l) is not in {"%", "$", "#", ">", "❯"} then return false
            set prompts to prompts + 1
          end if
        end repeat
        return prompts > 0
      end unused' "$mine") </dev/null >/dev/null 2>&1 &!
    fi
    """#

    /// Ghostty asks before running an opened file, and holds a window whose
    /// command has ended. A scripted window that types the command does neither.
    /// After a cold start, windows Ghostty restored are closed if they are a
    /// lone shell in the home folder.
    private static let ghosttyScript = """
    on run argv
      with timeout of 600 seconds
        tell application id "com.mitchellh.ghostty"
          set c to new surface configuration
          set initial input of c to " exec " & item 1 of argv & linefeed
          set mine to id of (new window with configuration c)
          activate
          if item 2 of argv is "fresh" then
            set others to id of windows
            repeat 12 times
              repeat with i in others
                if application id "com.mitchellh.ghostty" is not running then return -- asking would start it again
                try
                  set w to window id i
                  if (contents of i) is not mine and (count of terminals of w) is 1 and working directory of terminal 1 of w is item 3 of argv then close window w
                end try
              end repeat
              delay 0.25
            end repeat
          end if
        end tell
      end timeout
    end run
    """

    /// Opens `pint up` in the chosen terminal. `done` gets a message if something needs saying.
    static func update(greedy: Bool, clean: Bool, done: @escaping (String?) -> Void) {
        guard let tool = Pint.locate() else { return done(Pint.missing.errorDescription) }
        let app = Settings.terminal.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) } ?? systemDefault
            ?? URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        open(app, tool: tool.path, arguments: ["up"] + (greedy ? ["--greedy"] : []) + (clean ? [] : ["--no-clean"]), done: done)
    }

    static func open(_ app: URL, tool: String, arguments: [String], edit: (String) -> String = { $0 }, done: @escaping (String?) -> Void) {
        let id = Bundle(url: app)?.bundleIdentifier ?? ""
        let fresh = NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
        let home = FileManager.default.homeDirectoryForCurrentUser
        let file = home.appendingPathComponent("Library/Application Support/PintPour/Update with pint.command")
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try edit(script(tool: tool, arguments: arguments, freshTerminal: fresh && id == "com.apple.Terminal"))
                .write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        } catch { return done("The terminal could not be opened: \(error.localizedDescription)") }

        let configuration = NSWorkspace.OpenConfiguration()
        let finish: (Error?) -> Void = { error in
            DispatchQueue.main.async { done(error.map { "The terminal could not be opened: \($0.localizedDescription)" }) }
        }
        switch id {
        case "com.mitchellh.ghostty":
            let p = Process()
            let errors = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", ghosttyScript, shellQuote(file.path), fresh ? "fresh" : "running", home.path]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = errors
            p.terminationHandler = { p in
                guard p.terminationStatus != 0 else { return finish(nil) }
                let why = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                // Refused, or scripting is off in Ghostty's config: open the file, which still works after a question.
                NSWorkspace.shared.open([file], withApplicationAt: app, configuration: configuration) { _, error in
                    if error != nil { return finish(error) }
                    DispatchQueue.main.async {
                        done(why.contains("-1743")
                            ? "Allow PintPour to control Ghostty in Privacy & Security > Automation to skip its question"
                            : nil)
                    }
                }
            }
            do { try p.run() } catch { finish(error) }
        case "net.kovidgoyal.kitty":
            // kitty holds the window of an opened file after it ends, so start it on the script instead.
            configuration.createsNewApplicationInstance = true
            configuration.arguments = ["-o", "macos_quit_when_last_window_closed=yes", "-o", "confirm_os_window_close=0", file.path]
            NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, error in finish(error) }
        default:
            NSWorkspace.shared.open([file], withApplicationAt: app, configuration: configuration) { _, error in finish(error) }
        }
    }
}
