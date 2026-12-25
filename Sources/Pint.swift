import Foundation

struct Package: Codable, Equatable {
    let source, name, old, new: String

    /// How pint wants this package named so that only this one matches.
    var spec: String { source + "/" + name }
}

struct Report: Codable {
    var upgrades, held, selfUpdating: [Package]
    var running, errors: [String]
}

struct PintError: LocalizedError {
    let errorDescription: String?
}

/// Runs the installed pint.
enum Pint {
    static let website = URL(string: "https://github.com/GAMER-H2/pint")!
    static let missing = PintError(errorDescription: "pint is not installed")
    private static let lock = NSLock()
    private static var found: URL?

    /// Where pint is, looking again if it is not where it was. A path set with
    /// `defaults write local.pintpour pintPath /some/dir/pint` comes first.
    static func locate() -> URL? {
        lock.lock()
        defer { lock.unlock() }
        if let found, FileManager.default.isExecutableFile(atPath: found.path) { return found }
        let home = NSHomeDirectory()
        found = search([UserDefaults.standard.string(forKey: "pintPath")].compactMap { $0 }
            + ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", home + "/.local/bin", home + "/bin", home + "/go/bin"].map { $0 + "/pint" })
        return found
    }

    static func search(_ paths: [String]) -> URL? {
        paths.first { FileManager.default.isExecutableFile(atPath: $0) && isOurs($0) }.map { URL(fileURLWithPath: $0) }
    }

    /// Homebrew has an unrelated formula that is also called pint.
    private static func isOurs(_ path: String) -> Bool {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["help"]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        let watchdog = DispatchWorkItem { p.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: watchdog)
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        watchdog.cancel()
        return text.contains("one front end for Homebrew and MacPorts")
    }

    static var logs = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/PintPour")

    static func process(_ arguments: [String]) throws -> Process {
        guard let tool = locate() else { throw missing }
        let p = Process()
        p.executableURL = tool
        p.arguments = arguments
        p.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        p.standardInput = FileHandle.nullDevice
        var env = ProcessInfo.processInfo.environment
        // apps start with a bare PATH
        env["PATH"] = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/opt/local/bin:/opt/local/sbin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["NO_COLOR"] = "1"
        env["COLUMNS"] = "100"
        env["LANG"] = env["LANG"] ?? "en_GB.UTF-8"
        p.environment = env
        return p
    }

    /// Runs a quick command and returns what it printed. Calls back on main.
    static func run(_ arguments: [String], timeout: TimeInterval = 600, done: @escaping (Result<Data, Error>) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let result: Result<Data, Error>
            do {
                let p = try process(arguments)
                let out = Pipe(), err = Pipe()
                p.standardOutput = out
                p.standardError = err
                try p.run()
                let watchdog = DispatchWorkItem { p.terminate() }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
                // read both, or a full pipe would block pint
                var problems = Data()
                let group = DispatchGroup()
                DispatchQueue.global().async(group: group) { problems = err.fileHandleForReading.readDataToEndOfFile() }
                let data = out.fileHandleForReading.readDataToEndOfFile()
                group.wait()
                p.waitUntilExit()
                watchdog.cancel()
                if p.terminationStatus == 0 {
                    result = .success(data)
                } else {
                    let text = String(decoding: problems, as: UTF8.self).replacingOccurrences(of: "error: ", with: "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    result = .failure(PintError(errorDescription: text.isEmpty ? "pint stopped unexpectedly" : text))
                }
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async { done(result) }
        }
    }

    static func report(refresh: Bool, greedy: Bool, done: @escaping (Result<Report, Error>) -> Void) {
        run([refresh ? "check" : "out", "--json"] + (greedy ? ["--greedy"] : [])) { result in
            done(result.flatMap { data in Result { try JSONDecoder().decode(Report.self, from: data) } })
        }
    }

    /// What pint recorded for an upgrade that began after `date`.
    static func upgraded(since date: Date) -> [String] {
        struct Event: Decodable { let time, action: String; let packages: [String] }
        let folder = ProcessInfo.processInfo.environment["PINT_STATE"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/pint")
        let file = folder.appendingPathComponent("history.jsonl")
        guard let text = try? String(contentsOf: file, encoding: .utf8),
              let line = text.split(separator: "\n").last,
              let event = try? JSONDecoder().decode(Event.self, from: Data(line.utf8)),
              event.action == "upgrade" else { return [] }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime]
        // Go writes microseconds, which ISO8601DateFormatter rejects
        let plain = event.time.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        guard let when = parser.date(from: plain), when >= date.addingTimeInterval(-1) else { return [] }
        return event.packages
    }
}

/// A background upgrade. Output goes to a log file, so the upgrade survives
/// even if the app quits halfway.
final class Upgrade {
    let started = Date()
    let log: URL
    private let process: Process
    private let password: PasswordServer
    private var timer: Timer?

    init(packages: [Package], greedy: Bool, clean: Bool, onLine: @escaping (String) -> Void,
         done: @escaping (_ ok: Bool, _ cancelled: Bool) -> Void) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: Pint.logs, withIntermediateDirectories: true)
        let old = ((try? fm.contentsOfDirectory(at: Pint.logs, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("update-") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for file in old.dropLast(9) { try? fm.removeItem(at: file) }
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd-HHmmss"
        log = Pint.logs.appendingPathComponent("update-\(stamp.string(from: started)).log")
        fm.createFile(atPath: log.path, contents: nil)
        let handle = try FileHandle(forWritingTo: log)

        process = try Pint.process(["up", "--unattended"] + (greedy ? ["--greedy"] : []) + (clean ? [] : ["--no-clean"]) + packages.map(\.spec))
        process.standardOutput = handle
        process.standardError = handle
        password = try PasswordServer()
        process.environment?["SUDO_ASKPASS"] = password.script

        let password = self.password, log = self.log
        process.terminationHandler = { [weak self] p in
            DispatchQueue.main.async {
                self?.timer?.invalidate()
                try? handle.close()
                password.stop()
                done(p.terminationStatus == 0, password.cancelled)
            }
        }
        try process.run()
        password.root = process.processIdentifier

        var last = ""
        let timer = Timer(timeInterval: 0.5, repeats: true) { _ in
            let line = Upgrade.lastStep(in: log)
            if !line.isEmpty, line != last { last = line; onLine(line) }
        }
        RunLoop.main.add(timer, forMode: .common) // keeps going while the menu is open
        self.timer = timer
    }

    /// The most recent step pint announced, without its marker.
    static func lastStep(in log: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: log) else { return "" }
        defer { try? handle.close() }
        let end = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: end > 4096 ? end - 4096 : 0)
        let text = String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
        for line in text.split(separator: "\n").reversed() {
            let t = line.trimmingCharacters(in: .whitespaces)
            for mark in ["→ ", "• ", ":: "] where t.hasPrefix(mark) && !t.contains("[Y/n]") {
                return String(t.dropFirst(mark.count))
            }
        }
        return ""
    }

    /// The error lines worth showing in the menu.
    static func problems(in log: URL) -> [String] {
        let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let bad = lines.filter { $0.hasPrefix("error:") || $0.hasPrefix("✗") }
            .map { $0.replacingOccurrences(of: "error: ", with: "").replacingOccurrences(of: "✗ ", with: "") }
        return Array(bad.suffix(4))
    }
}
