import Darwin
import Foundation

public enum UsageQuotaError: Error, Equatable {
    case agyNotFound, updateRequired, signedOut, unavailable

    static func classify(_ stderr: Data) -> Self {
        let message = String(decoding: stderr, as: UTF8.self).lowercased()
        if message.contains("unexpected argument \"usage\"")
            || message.contains("unknown command") || message.contains("unknown subcommand")
            || message.range(of: #"\busage\b[^\r\n]{0,40}\b(?:unsupported|not supported|requires agy)\b|\b(?:unsupported|does not support|doesn't support)\b[^\r\n]{0,40}\busage\b"#,
                             options: .regularExpression) != nil {
            return .updateRequired
        }
        if ["please sign in", "not signed in", "not logged in", "unauthenticated"].contains(where: message.contains) {
            return .signedOut
        }
        return .unavailable
    }
}

public struct UsageQuotaGroup: Equatable {
    public let name: String
    public let buckets: [UsageQuotaBucket]

    public init(name: String, buckets: [UsageQuotaBucket]) {
        self.name = name
        self.buckets = buckets
    }
}

public struct UsageQuotaBucket: Equatable, Decodable {
    public let id: String
    public let name: String
    public let window: String
    public let remainingFraction: Double
    public let reset: Date?

    public init(id: String, name: String, window: String, remainingFraction: Double, reset: Date?) {
        self.id = id
        self.name = name
        self.window = window
        self.remainingFraction = remainingFraction
        self.reset = reset
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, window, remainingFraction = "remaining_fraction", reset = "reset_time"
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let fraction: Double
        do { fraction = try fields.decode(Double.self, forKey: .remainingFraction) }
        catch DecodingError.dataCorrupted { fraction = .nan }
        // Foundation can surface a number outside Double's range as an internal JSON error.
        catch where !(error is DecodingError) { fraction = .nan }
        let date = try fields.decodeIfPresent(String.self, forKey: .reset).flatMap(quotaDate)
        self.init(id: try fields.decode(String.self, forKey: .id),
                  name: try fields.decode(String.self, forKey: .name),
                  window: try fields.decode(String.self, forKey: .window),
                  remainingFraction: fraction.isFinite ? min(max(0, fraction), 1) : fraction,
                  reset: date.flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil })
    }
}

private func quotaDate(_ value: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions.insert(.withFractionalSeconds)
    if let date = formatter.date(from: value) { return date }
    formatter.formatOptions.remove(.withFractionalSeconds)
    return formatter.date(from: value)
}

struct UsageCredential {
    private static let prefix = Data("go-keyring-base64:".utf8)
    let bytes: Data
    private let object: [String: Any]
    private let token: [String: Any]

    init(_ raw: Data, email: String) throws {
        var bytes = raw
        if raw.starts(with: [48, 120]) || raw.starts(with: [48, 88]) {
            bytes = Data(hexBytes: raw.dropFirst(2)) ?? raw
        } else if let decoded = Data(hexBytes: raw) {
            bytes = decoded
        }
        if bytes.starts(with: Self.prefix) {
            guard let decoded = Data(base64Encoded: Data(bytes.dropFirst(Self.prefix.count))) else {
                throw UsageQuotaError.signedOut
            }
            bytes = decoded
        }
        guard let object = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any],
              let login = object["id_token_email"] as? String, login.lowercased() == email.lowercased(),
              let token = object["token"] as? [String: Any],
              ["access_token", "refresh_token"].contains(where: { (token[$0] as? String)?.isEmpty == false })
        else { throw UsageQuotaError.signedOut }
        self.bytes = bytes
        self.object = object
        self.token = token
    }

    func refreshedBytes(_ raw: Data, email: String, now: Double) throws -> Data? {
        guard let fresh = try? UsageCredential(raw, email: email),
              let access = fresh.token["access_token"] as? String, !access.isEmpty,
              access != token["access_token"] as? String,
              let expiry = fresh.token["expiry"] as? String,
              let date = quotaDate(expiry), date.timeIntervalSince1970 > now else { return nil }

        var updated = object
        var fields = token
        fields["access_token"] = access
        fields["expiry"] = expiry
        updated["token"] = fields
        let json = try JSONSerialization.data(withJSONObject: updated, options: [.sortedKeys])
        return Self.prefix + json.base64EncodedData()
    }
}

struct UsageQuota {
    var environment = ProcessInfo.processInfo.environment
    var temporaryDirectory = FileManager.default.temporaryDirectory
    var timeout: TimeInterval = 20

    private struct Envelope: Decodable {
        struct Command: Decodable {
            struct Payload: Decodable {
                struct Group: Decodable {
                    let name: String
                    let buckets: [UsageQuotaBucket]
                }
                let groups: [Group]
            }
            let name: String
            let data: Payload
        }
        let status: String
        let command: Command
    }

    static func parse(_ stdout: Data) throws -> [UsageQuotaGroup] {
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN")
        guard let response = try? decoder.decode(Envelope.self, from: stdout),
              response.status == "SUCCESS", response.command.name == "usage",
              !response.command.data.groups.isEmpty else { throw UsageQuotaError.unavailable }

        let windows = ["5h", "weekly"]
        return response.command.data.groups.map { group in
            let buckets = group.buckets.filter { $0.remainingFraction.isFinite }
            let known = windows.flatMap { window in buckets.filter { $0.window == window } }
            return UsageQuotaGroup(name: group.name, buckets: known + buckets.filter { !windows.contains($0.window) })
        }
    }

    static func perform<T>(on queue: DispatchQueue, _ work: @escaping (Cancellation) throws -> T) async throws -> T {
        let cancellation = Cancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    continuation.resume(with: Result {
                        try cancellation.check()
                        return try work(cancellation)
                    })
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    final class Cancellation: @unchecked Sendable {
        let wake = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var cancelled = false

        func cancel() {
            lock.lock()
            cancelled = true
            lock.unlock()
            wake.signal()
        }

        func check() throws {
            lock.lock()
            defer { lock.unlock() }
            if cancelled { throw CancellationError() }
        }
    }

    struct Output {
        let stdout: Data
        let stderr: Data
        let refreshedCredential: Data?
    }

    static func validateExecutable(_ executable: URL?) throws -> URL {
        guard let executable, executable.isFileURL else { throw UsageQuotaError.agyNotFound }
        var directory: ObjCBool = false
        let files = FileManager.default
        guard files.fileExists(atPath: executable.path, isDirectory: &directory), !directory.boolValue,
              files.isExecutableFile(atPath: executable.path) else { throw UsageQuotaError.agyNotFound }
        return executable
    }

    func run(executable: URL, credential: UsageCredential?, cancellation: Cancellation) throws -> Output {
        try cancellation.check()
        var template = temporaryDirectory.appendingPathComponent("AgySwitch-usage-XXXXXX").path.utf8CString
        let path = template.withUnsafeMutableBufferPointer { buffer in
            mkdtemp(buffer.baseAddress!).map { String(cString: $0) }
        }
        guard let path else { throw UsageQuotaError.unavailable }
        let scratch = URL(fileURLWithPath: path, isDirectory: true)
        let files = FileManager.default
        defer { try? files.removeItem(at: scratch) }

        var env = environment
        var tokenFile: URL?
        if let credential {
            let gemini = scratch.appendingPathComponent(".gemini", isDirectory: true)
            let config = gemini.appendingPathComponent("antigravity-cli", isDirectory: true)
            for directory in [gemini, config] {
                try files.createDirectory(at: directory, withIntermediateDirectories: false,
                                          attributes: [.posixPermissions: 0o700])
            }
            let file = config.appendingPathComponent("antigravity-oauth-token")
            try PrivateFiles.write(credential.bytes, to: file)
            tokenFile = file
            env = [:]
            for key in ["http_proxy", "https_proxy", "all_proxy", "no_proxy"] {
                env[key] = environment[key] ?? environment[key.uppercased()]
            }
            env["PATH"] = "/usr/bin:/bin"
            env["HOME"] = path
            env["TMPDIR"] = path
            env["XDG_CONFIG_HOME"] = scratch.appendingPathComponent(".config").path
            env["XDG_CACHE_HOME"] = scratch.appendingPathComponent(".cache").path
            env["AGY_CLI_FORCE_FILE_TOKEN_STORAGE"] = "1"
            env["SSH_CONNECTION"] = "1 2 3 4"
        } else {
            for key in ["ELECTRON_RUN_AS_NODE", "AGY_CLI_FORCE_FILE_TOKEN_STORAGE", "SSH_CONNECTION", "SSH_TTY", "SSH_CLIENT"] {
                env.removeValue(forKey: key)
            }
        }
        env["AGY_CLI_DISABLE_AUTO_UPDATE"] = "1"

        let stdout = scratch.appendingPathComponent("stdout")
        let stderr = scratch.appendingPathComponent("stderr")
        try PrivateFiles.write(Data(), to: stdout)
        try PrivateFiles.write(Data(), to: stderr)
        let output = try FileHandle(forWritingTo: stdout)
        defer { try? output.close() }
        let errors = try FileHandle(forWritingTo: stderr)
        defer { try? errors.close() }

        let process = Process()
        process.executableURL = executable
        process.arguments = ["usage", "--json"]
        process.environment = env
        if credential != nil { process.currentDirectoryURL = scratch }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        try run(process, cancellation: cancellation)

        let diagnostic = try Data(contentsOf: stderr)
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw UsageQuotaError.classify(diagnostic)
        }
        return Output(stdout: try Data(contentsOf: stdout), stderr: diagnostic,
                      refreshedCredential: tokenFile.flatMap { try? PrivateFiles.read($0) })
    }

    private func run(_ process: Process, cancellation: Cancellation) throws {
        let wake = cancellation.wake
        process.terminationHandler = { _ in wake.signal() }
        try cancellation.check()
        try process.run()
        let pid = process.processIdentifier
        // Foundation starts a separate group on Darwin. It can outlive a fast-exiting leader.
        let group = getpgid(pid)
        let grouped = group == pid || (group == -1 && errno == ESRCH)
        var descendants = [pid_t: Child]()
        defer {
            if process.isRunning { Child.collect(of: pid, into: &descendants) }
            var running: Bool {
                process.isRunning || (grouped && kill(-pid, 0) == 0) || descendants.values.contains(where: \.isRunning)
            }
            func signal(_ number: Int32) {
                if grouped { kill(-pid, number) }
                else if process.isRunning { kill(pid, number) }
                for child in descendants.values where !grouped || getpgid(child.pid) != pid {
                    child.signal(number)
                }
            }
            if running {
                signal(SIGTERM)
                let grace = DispatchTime.now() + .milliseconds(120)
                while running, DispatchTime.now() < grace {
                    _ = wake.wait(timeout: min(grace, .now() + .milliseconds(10)))
                }
                if running { signal(SIGKILL) }
            }
            process.waitUntilExit()
        }

        let deadline = DispatchTime.now() + timeout
        while process.isRunning {
            try cancellation.check()
            guard DispatchTime.now() < deadline else { throw UsageQuotaError.unavailable }
            Child.collect(of: pid, into: &descendants)
            _ = wake.wait(timeout: min(deadline, .now() + .milliseconds(40)))
        }
        try cancellation.check()
    }

    private struct Child {
        let pid: pid_t
        let seconds: UInt64
        let micros: UInt64

        static func info(_ pid: pid_t) -> proc_bsdinfo? {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout.size(ofValue: info))
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_uid == getuid() else {
                return nil
            }
            return info
        }

        static func collect(of parent: pid_t, into children: inout [pid_t: Child]) {
            var pids = [pid_t](repeating: 0, count: 8)
            let stride = MemoryLayout<pid_t>.stride
            var used = Int(proc_listchildpids(parent, &pids, Int32(pids.count * stride)))
            while used == pids.count {
                pids += Array(repeating: 0, count: pids.count)
                used = Int(proc_listchildpids(parent, &pids, Int32(pids.count * stride)))
            }
            for pid in pids.prefix(max(0, used)) where pid > 1 {
                guard let info = info(pid), info.pbi_ppid == UInt32(parent) else { continue }
                children[pid] = Child(pid: pid, seconds: info.pbi_start_tvsec, micros: info.pbi_start_tvusec)
                collect(of: pid, into: &children)
            }
        }

        var isRunning: Bool {
            guard let info = Self.info(pid) else { return false }
            return info.pbi_start_tvsec == seconds && info.pbi_start_tvusec == micros
        }

        func signal(_ number: Int32) {
            if isRunning { kill(pid, number) }
        }
    }
}
