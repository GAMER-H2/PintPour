import AppKit
import Darwin

/// Answers sudo's request for a password with a native pop-up.
///
/// The design follows TopOff's AskpassServer (MIT, © 2025-2026 Thomas Haslam,
/// https://github.com/ihazgithub/TopOff; licence in THIRD_PARTY.md). sudo runs
/// a tiny script that connects to a private Unix socket. We ask the kernel who
/// connected and only answer /usr/bin/sudo running inside the pint process we
/// started. The password stays in memory, is never written to disk or passed
/// as an argument, and is wiped when the upgrade ends.
///
/// Unlike TopOff, the pop-up only appears once sudo really asks.
final class PasswordServer: @unchecked Sendable {
    let script: String
    /// Our pint process. Nobody gets an answer until this is set.
    var root: pid_t = 0
    private(set) var cancelled = false

    private let directory: String
    private let queue = DispatchQueue(label: "pintpour.password")
    private var source: DispatchSourceRead?
    private var password: [UInt8] = []
    private var answered = Set<pid_t>() // sudo asking twice means it was wrong
    private let ask: (_ wrong: Bool) -> String?

    /// Swapped out by the tests.
    static var prompt: (_ wrong: Bool) -> String? = popUp

    init(ask: ((_ wrong: Bool) -> String?)? = nil) throws {
        self.ask = ask ?? Self.prompt
        var template = Array((NSTemporaryDirectory() + "pintpour-XXXXXX").utf8CString)
        guard let made = mkdtemp(&template) else { throw POSIXError(.EIO) } // mode 0700
        directory = String(cString: made)
        script = directory + "/askpass"
        let path = directory + "/s"

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { close(fd); throw POSIXError(.ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, listen(fd, 8) == 0 else { close(fd); throw POSIXError(.EADDRNOTAVAIL) }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)

        try """
        #!/bin/sh
        answer=$(/usr/bin/nc -U '\(path)' </dev/null) || exit 1
        [ -n "$answer" ] || exit 1
        printf '%s\\n' "$answer"
        """.write(toFile: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script)

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            while true {
                let client = accept(fd, nil, nil)
                guard client >= 0 else { return }
                self?.answer(client)
                close(client)
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
    }

    deinit { stop() }

    func stop() {
        source?.cancel()
        source = nil
        wipe()
        try? FileManager.default.removeItem(atPath: directory)
    }

    private func wipe() {
        for n in password.indices { password[n] = 0 }
        password = []
    }

    private func answer(_ client: Int32) {
        var on: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var peer: pid_t = 0
        var length = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(client, SOL_LOCAL, LOCAL_PEERPID, &peer, &length) == 0,
              !cancelled, let sudo = Self.sudo(above: peer, inside: root) else { return }

        let wrong = !answered.insert(sudo).inserted
        if wrong { wipe() }
        if password.isEmpty {
            guard let typed = DispatchQueue.main.sync(execute: { ask(wrong) }) else {
                cancelled = true // closing without a reply makes sudo give up
                return
            }
            password = Array(typed.utf8)
        }
        var sent = 0
        password.withUnsafeBytes { bytes in
            while sent < bytes.count {
                let n = write(client, bytes.baseAddress! + sent, bytes.count - sent)
                if n <= 0 { break }
                sent += n
            }
        }
    }

    // MARK: Who is asking

    /// The sudo process that started `peer`, provided it runs inside `root`.
    static func sudo(above peer: pid_t, inside root: pid_t,
                     parent: (pid_t) -> pid_t? = PasswordServer.parent,
                     path: (pid_t) -> String? = PasswordServer.path) -> pid_t? {
        guard root > 1 else { return nil }
        var pid = peer, found: pid_t?
        for _ in 0..<4 {
            guard let up = parent(pid), up > 1 else { return nil }
            pid = up
            if path(pid) == "/usr/bin/sudo" { found = pid; break }
        }
        guard let found else { return nil }
        for _ in 0..<64 {
            guard let up = parent(pid), up > 1 else { return nil }
            if up == root { return found }
            pid = up
        }
        return nil
    }

    static func parent(_ pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    static func path(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : nil
    }

    // MARK: Pop-up

    static func alert(wrong: Bool) -> (NSAlert, NSSecureTextField) {
        let alert = NSAlert()
        alert.messageText = "PintPour needs administrator access"
        alert.informativeText = (wrong ? "That password was not right, please try again.\n\n" : "")
            + "Enter your Mac password to finish updating."
        alert.icon = NSApp.applicationIconImage
        alert.addButton(withTitle: "Update")
        alert.addButton(withTitle: "Cancel")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "Password"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        return (alert, field)
    }

    static func popUp(wrong: Bool) -> String? {
        let (alert, field) = alert(wrong: wrong)
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        defer { field.stringValue = "" }
        return field.stringValue
    }
}
