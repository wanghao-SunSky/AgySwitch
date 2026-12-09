import Darwin
import Foundation

struct QuotaEvent: Equatable {
    let reason: ExhaustionReason
    var resetAt: Double?
    let email: String?
}

enum QuotaParser {
    static let minimumResetDuration: Double = 60

    // Logs may include arbitrary prompt text and credentials. Only typed event fields leave this parser.
    private static let glog = regex(#"^([IWEF])\d{4}\s+\d{2}:\d{2}:\d{2}(?:\.\d+)?\s+\d+\s+([^:\]\r\n]+):\d+\]\s*"#)
    private static let signals: [(ExhaustionReason, String)] = [
        (.stopReason, "STOP_REASON_QUOTA_EXHAUSTED"),
        (.errorCode, "ERROR_CODE_RESOURCE_EXHAUSTED"),
        (.capacity, "MODEL_CAPACITY_EXHAUSTED"),
        (.resource, "RESOURCE_EXHAUSTED|ResourceExhausted"),
        (.quota, #"QUOTA_EXHAUSTED|out\s+of\s+quota|quota\s+(?:exhausted|exceeded)|individual\s+quota\s+reached"#),
        (.http429, #"(?:HTTP(?:/\d+(?:\.\d+)?)?\s+|(?:status(?:[ _-]code)?|code)["']?\s*(?:[=:]\s*|\s+)["']?)429|Too\s+Many\s+Requests"#)
    ]
    private static let signal = regex(#"(?<!\w)(?:"# + signals.map { "(" + $0.1 + ")" }.joined(separator: "|") + #")(?!\w)"#, insensitive: true)
    private static let errorContext = regex(#"\b(?:error|failed|failure|exception|denied|rejected|returned|request|response|status|rate[ -]limit(?:ed)?)\b"#, insensitive: true)
    private static let nonError = regex(
        #"\b(?:retry_model_capacity_exhausted|model[ _-]config(?:uration)?|feature[ _-]flag|loaded\s+config|retry[ _-]policy|example\s+(?:error|status)|expected\s+status|oauth\s+setup\s+failed|dynamic\s+client\s+registration|client\s+registration\s+failed|invalid_client_metadata|mcp\s+server)\b|^(?:user\s+prompt|model\s+output|prompt\s+text|response\s+text)\s*[:=]|^Monitor\s+\S+\s+FINISHED\b"#,
        insensitive: true
    )
    private static let inFlightRetry = regex(
        #"\b(?:CallWithRetry|Run):\s*attempt\s+\d+(?:/\d+)?\s+failed\b|\battempt\s+\d+(?:/\d+)?\s+failed\b.*\bretrying\s+in\b|\bretrying\s+in\s+[0-9]+(?:\.[0-9]+)?\s*(?:ns|µs|us|ms|[smh])\b|\bwill\s+retry\b"#,
        insensitive: true
    )
    private static let ignoredSource = regex(
        #"^(?:mcp[_a-z0-9-]*|.*_mcp(?:_.*)?|.*plugin.*|runner|browser|web[_a-z0-9-]*|fetch[_a-z0-9-]*|extract_searchable_content|reconcile_summaries|cache)\.go$"#,
        insensitive: true
    )
    private static let googleQuotaContext = regex(
        #"\b(?:cloudcode-pa\.googleapis\.com|aicode\.googleapis\.com|STOP_REASON_QUOTA_EXHAUSTED|ERROR_CODE_RESOURCE_EXHAUSTED|MODEL_CAPACITY_EXHAUSTED|RESOURCE_EXHAUSTED|ResourceExhausted|QUOTA_EXHAUSTED|out\s+of\s+quota|quota\s+(?:exhausted|exceeded|will\s+reset)|individual\s+quota\s+reached)\b"#,
        insensitive: true
    )
    private static let resetField = #"(?:reset[_ -]?time|quota[_ -]?reset[_ -]?time)"#
    private static let relativeField = #"(?:try\s+again\s+in|retry[ _-]*after|(?:quota\s+(?:will\s+)?)?resets?\s+(?:in|after))"#
    private static let absolute = regex(#"\b"# + resetField + #"["']?\s*[:=]\s*["']?(\d{4}-\d{2}-\d{2}[Tt ]\d{2}:\d{2}:\d{2})(\.\d+)?([Zz]|[+-]\d{2}:?\d{2})?"#, insensitive: true)
    private static let relative = regex(#"\b"# + relativeField + #"(?:["']?\s*[:=])?\s*["']?((?:[0-9]{1,8}[ \t\r\n\f\x0B]*[dhms][ \t\r\n\f\x0B]*)+)(?![A-Za-z0-9_])"#, insensitive: true)
    private static let durationPart = regex(#"([0-9]{1,8})\s*([dhms])"#, insensitive: true)
    private static let precisePart = #"([0-9]+(?:\.[0-9]+)?)\s*(ns|µs|us|ms|[dhms])"#
    private static let preciseDurationPart = regex(precisePart, insensitive: true)
    private static let preciseRelative = regex(
        #"\b(?:"# + relativeField + #"|retryDelay|quotaResetDelay)(?:["']?\s*[:=])?\s*["']?((?:"# +
        precisePart + #"\s*)+)\b"#, insensitive: true
    )
    private static let resetContinuation = regex(#"^[\s{"']*(?:"# + resetField + "|" + relativeField + #")\b"#, insensitive: true)
    private static let account = regex(#"\b(?:id_token_email|idTokenEmail|account_email|accountEmail)["']?\s*[:=]\s*["']?("# + Validation.emailPattern + ")", insensitive: true)
    private static let authResult = regex(#"\bapplyAuthResult:\s*email=("# + Validation.emailPattern + ")", insensitive: true)

    static func event(in lines: [String], now: Double, owner: String?) -> QuotaEvent? {
        var ignoringContinuation = false
        return event(in: lines, now: now, owner: owner, ignoringContinuation: &ignoringContinuation)
    }

    static func event(in lines: [String], now: Double, owner: String?,
                      ignoringContinuation: inout Bool) -> QuotaEvent? {
        for (index, line) in lines.enumerated() {
            let (body, severity, source) = split(line)
            if severity != nil {
                ignoringContinuation = isIgnoredEntry(source: source, body: body)
            } else if first(inFlightRetry, in: body) != nil {
                ignoringContinuation = true
            }
            guard !ignoringContinuation, first(nonError, in: body) == nil,
                  let matched = first(signal, in: body), let range = Range(matched.range, in: body) else {
                continue
            }
            if severity == "I", first(errorContext, in: body) == nil,
               !body[..<range.lowerBound].trimmingCharacters(in: CharacterSet(charactersIn: " {\"'")).isEmpty {
                continue
            }
            guard let reasonIndex = signals.indices.first(where: { matched.range(at: $0 + 1).location != NSNotFound })
            else { continue }
            let reason = signals[reasonIndex].0
            let before = lines[max(index - 4, 0)..<index].reversed().map(split)
                .prefix { $0.1 == nil }.map { $0.0 }.reversed()
            let after = continuation(lines[(index + 1)..<min(lines.count, index + 12)])
            let context = ([body] + before + after).joined(separator: "\n")
            if reason == .http429, severity == "W" || severity == "I", first(googleQuotaContext, in: context) == nil {
                continue
            }
            let parsedReset = resetAt(in: context, now: now)
            if isTransientReset(in: context, resetAt: parsedReset, now: now) {
                ignoringContinuation = true
                continue
            }
            let email = first(account, in: context).flatMap { capture($0, at: 1, in: context)?.lowercased() } ?? owner
            return QuotaEvent(reason: reason, resetAt: parsedReset, email: email)
        }
        return nil
    }

    static func authEmail(in lines: [String]) -> String? {
        var latest: String?
        for line in lines {
            let (body, _, source) = split(line)
            if let source, source.lowercased() != "server_oauth.go" { continue }
            if let match = first(authResult, in: body), let email = capture(match, at: 1, in: body) {
                latest = email.lowercased()
            }
        }
        return latest
    }

    static func continuation<S: Sequence>(_ lines: S) -> [String] where S.Element == String {
        lines.map(split).prefix { body, severity, _ in
            severity == nil || first(resetContinuation, in: body) != nil
        }.map { $0.0 }
    }

    static func resetAt(in text: String, now: Double) -> Double? {
        for match in absolute.matches(in: text, range: fullRange(text)) {
            guard let stamp = capture(match, at: 1, in: text) else { continue }
            let base = stamp.uppercased().replacingOccurrences(of: " ", with: "T")
            let zone = capture(match, at: 3, in: text)?.uppercased()
            let parser = DateFormatter()
            parser.locale = Locale(identifier: "en_US_POSIX")
            parser.calendar = Calendar(identifier: .iso8601)
            parser.isLenient = false
            parser.dateFormat = zone == nil ? "yyyy-MM-dd'T'HH:mm:ss" : "yyyy-MM-dd'T'HH:mm:ssXXXXX"
            let normalized = zone.map {
                $0.count == 5 ? String($0.prefix(3)) + ":" + String($0.suffix(2)) : $0
            } ?? ""
            guard let date = parser.date(from: base + normalized) else { continue }
            let fraction = capture(match, at: 2, in: text).flatMap { Double("0" + $0) } ?? 0
            let time = date.timeIntervalSince1970 + fraction
            if Validation.timestamp(time), time > now { return time }
        }
        for match in relative.matches(in: text, range: fullRange(text)) {
            guard let duration = capture(match, at: 1, in: text) else { continue }
            let total = durationPart.matches(in: duration, range: fullRange(duration)).reduce(0.0) { total, part in
                let number = capture(part, at: 1, in: duration).flatMap(Double.init) ?? 0
                let unit = capture(part, at: 2, in: duration)?.lowercased()
                let seconds: Double = unit == "d" ? 86_400 : unit == "h" ? 3600 : unit == "m" ? 60 : 1
                return total + number * seconds
            }
            if total > 0, total <= 253_402_300 { return now + total }
        }
        return nil
    }

    static func isTransientReset(in text: String, resetAt: Double?, now: Double) -> Bool {
        if let resetAt { return resetAt - now < minimumResetDuration }

        let unitSeconds: [String: Double] = [
            "d": 86_400, "h": 3600, "m": 60, "s": 1, "ms": 1e-3, "us": 1e-6, "µs": 1e-6, "ns": 1e-9
        ]
        for match in preciseRelative.matches(in: text, range: fullRange(text)) {
            guard let duration = capture(match, at: 1, in: text) else { continue }
            let total = preciseDurationPart.matches(in: duration, range: fullRange(duration)).reduce(0.0) { total, part in
                let number = capture(part, at: 1, in: duration).flatMap(Double.init) ?? 0
                let unit = capture(part, at: 2, in: duration)?.lowercased() ?? ""
                return total + number * (unitSeconds[unit] ?? 0)
            }
            if total > 0, total < minimumResetDuration { return true }
        }
        return false
    }

    private static func isIgnoredEntry(source: String?, body: String) -> Bool {
        if let source, first(ignoredSource, in: source) != nil { return true }
        return first(nonError, in: body) != nil || first(inFlightRetry, in: body) != nil
    }

    private static func split(_ line: String) -> (String, String?, String?) {
        guard let prefix = first(glog, in: line), let range = Range(prefix.range, in: line) else {
            return (String(line.drop(while: \.isWhitespace)), nil, nil)
        }
        let rawSource = capture(prefix, at: 2, in: line)
        let source = rawSource?.split(separator: "/").last.map(String.init)
        return (String(line[range.upperBound...]), capture(prefix, at: 1, in: line), source)
    }

    private static func regex(_ pattern: String, insensitive: Bool = false) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: insensitive ? .caseInsensitive : [])
    }
    private static func fullRange(_ value: String) -> NSRange { NSRange(value.startIndex..., in: value) }
    private static func first(_ regex: NSRegularExpression, in text: String) -> NSTextCheckingResult? {
        regex.firstMatch(in: text, range: fullRange(text))
    }
    private static func capture(_ match: NSTextCheckingResult, at index: Int, in text: String) -> String? {
        Range(match.range(at: index), in: text).map { String(text[$0]) }
    }
}

final class LogTail {
    private struct FileID: Hashable {
        let device: dev_t
        let inode: ino_t
        let birthSeconds: Int
        let birthNanoseconds: Int

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            birthSeconds = info.st_birthtimespec.tv_sec
            birthNanoseconds = info.st_birthtimespec.tv_nsec
        }
    }

    private struct DirStamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let changedSeconds: Int
        let changedNanoseconds: Int
        let size: off_t

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanoseconds = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec
            changedNanoseconds = info.st_ctimespec.tv_nsec
            size = info.st_size
        }
    }

    private struct TrackedEntry {
        let cName: [CChar]
        var id: FileID
        var hotUntil: Double
    }

    private struct Cursor {
        var owner: String?
        var offset: off_t = 0
        var fragment = Data()
        var discarding = false
        var ignoringContinuation = false
        var needsHeaderOwner = false
        var needsDiscardCheck = false
        var pending: QuotaEvent?
        var retired = false

        mutating func read(fd: Int32, size: off_t) throws -> [String] {
            if size < offset {
                offset = 0
                fragment = Data()
                discarding = false
                ignoringContinuation = false
                needsHeaderOwner = false
                needsDiscardCheck = false
                pending = nil
            }
            guard size > offset else { return [] }
            if needsDiscardCheck {
                var last: UInt8 = 0
                discarding = pread(fd, &last, 1, offset - 1) != 1 || last != 10
                needsDiscardCheck = false
            }
            var buffer = [UInt8](repeating: 0, count: 256 * 1024)
            let count = pread(fd, &buffer, buffer.count, offset)
            guard count >= 0 else { throw LogTail.unreadable }
            offset += off_t(count)
            var chunk = Data(buffer.prefix(count))
            if discarding {
                guard let newline = chunk.firstIndex(of: 10) else { return [] }
                chunk = Data(chunk.suffix(from: newline + 1))
                discarding = false
            }
            let maxLine = 128 * 1024
            fragment.append(chunk)
            let lines = fragment.split(separator: 10, omittingEmptySubsequences: false)
            fragment = Data(lines.last ?? Data())
            if fragment.count > maxLine {
                fragment = Data()
                discarding = true
            }
            return lines.dropLast().compactMap {
                $0.count <= maxLine ? String(decoding: $0, as: UTF8.self) : nil
            }
        }
    }

    let directory: URL
    private let directoryPath: String
    private let monotonic: () -> Double
    private let hotWindow: Double
    private let coldSweepInterval: Double
    private var cursors: [FileID: Cursor] = [:]
    private var entries: [String: TrackedEntry] = [:]
    private var lastDirStamp: DirStamp?
    private var nextColdSweep = -Double.infinity
    static let unreadable = AppError.watchUnreadable

    init(directory: URL, monotonic: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime },
         hotWindow: Double = 900, coldSweepInterval: Double = 30) {
        self.directory = directory
        directoryPath = directory.path
        self.monotonic = monotonic
        self.hotWindow = hotWindow
        self.coldSweepInterval = coldSweepInterval
    }

    func start(owner: String?) throws {
        entries.removeAll()
        cursors.removeAll()
        lastDirStamp = nil
        let mono = monotonic()
        nextColdSweep = mono + coldSweepInterval
        let recentSince = time(nil) - Int(hotWindow)
        try withLogDirectory { stream, dfd, stamp in
            var times: [(name: String, seconds: Int, nanoseconds: Int)] = []
            entries = try scanEntries(in: stream, dfd: dfd, hotUntil: -.infinity, recheckExisting: true) { name, id, info in
                let size = info.st_size
                cursors[id] = Cursor(owner: owner, offset: size, needsHeaderOwner: size > 0, needsDiscardCheck: size > 0)
                times.append((name, info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec))
            }
            let newest = times.sorted {
                let lhs = ($0.seconds, $0.nanoseconds)
                let rhs = ($1.seconds, $1.nanoseconds)
                return lhs == rhs ? $0.name < $1.name : lhs > rhs
            }
            for (index, file) in newest.enumerated() where index < 16 || file.seconds >= recentSince {
                entries[file.name]?.hotUntil = mono + hotWindow
            }
            lastDirStamp = stamp
        }
    }

    func poll(owner: () throws -> String?, now: Double, detect: Bool) throws -> [QuotaEvent] {
        let dfd = open(directoryPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard dfd >= 0 else {
            guard errno == ENOENT else { throw Self.unreadable }
            lastDirStamp = nil
            entries.removeAll()
            cursors.removeAll()
            return []
        }
        defer { close(dfd) }
        let currentStamp = try Self.directoryStamp(dfd)
        let mono = monotonic()
        let dirChanged = lastDirStamp != currentStamp
        let doColdSweep = mono >= nextColdSweep
        let hotUntil = mono + hotWindow

        var newOwner: String?
        var didReadOwner = false
        func register(_ id: FileID) throws {
            guard cursors[id] == nil else { return }
            if !didReadOwner {
                newOwner = try owner()
                didReadOwner = true
            }
            cursors[id] = Cursor(owner: newOwner)
        }

        if dirChanged || doColdSweep {
            // Enumerate the same directory inode even if its path is replaced during this poll.
            let scanFD = fcntl(dfd, F_DUPFD_CLOEXEC, 0)
            guard scanFD >= 0 else { throw Self.unreadable }
            guard let stream = fdopendir(scanFD) else {
                close(scanFD)
                throw Self.unreadable
            }
            defer { closedir(stream) }
            entries = try scanEntries(in: stream, dfd: dfd, hotUntil: hotUntil, recheckExisting: dirChanged) { _, id, _ in
                try register(id)
            }
            pruneCursors()
            lastDirStamp = currentStamp
            if doColdSweep { nextColdSweep = mono + coldSweepInterval }
        }

        let candidates = entries.compactMap { name, entry -> String? in
            guard doColdSweep || entry.hotUntil >= mono || cursors[entry.id]?.pending != nil,
                  cursors[entry.id]?.retired == false else { return nil }
            return name
        }.sorted()
        var visible: Set<FileID> = []
        var replacedEntry = false
        defer { if replacedEntry { pruneCursors() } }
        var events: [QuotaEvent] = []
        for name in candidates {
            guard let entry = entries[name], let info = Self.fileInfo(dfd, entry.cName) else { continue }
            let id = FileID(info)
            if id != entry.id {
                try register(id)
                entries[name] = TrackedEntry(cName: entry.cName, id: id, hotUntil: hotUntil)
                replacedEntry = true
            }
            guard visible.insert(id).inserted, var cursor = cursors[id], !cursor.retired else { continue }
            let lines: [String]
            if info.st_size == cursor.offset {
                guard cursor.pending != nil else { continue }
                lines = []
            } else {
                entries[name]?.hotUntil = hotUntil
                let fd = openat(dfd, entry.cName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                guard fd >= 0 else {
                    visible.remove(id)
                    continue
                }
                defer { close(fd) }
                var fdInfo = stat()
                guard fstat(fd, &fdInfo) == 0, fdInfo.st_mode & S_IFMT == S_IFREG, FileID(fdInfo) == id else {
                    visible.remove(id)
                    continue
                }
                lines = try cursor.read(fd: fd, size: fdInfo.st_size)
                if !lines.isEmpty {
                    if cursor.needsHeaderOwner {
                        cursor.needsHeaderOwner = false
                        if let headerEmail = Self.readHeaderAuthEmail(fd: fd, limit: min(fdInfo.st_size, 64 * 1024)) {
                            cursor.owner = headerEmail
                        }
                    }
                    if let lineEmail = QuotaParser.authEmail(in: lines) {
                        cursor.owner = lineEmail
                    }
                }
            }
            if var pending = cursor.pending {
                if detect {
                    let continuationText = QuotaParser.continuation(lines.prefix(6)).joined(separator: "\n")
                    let parsedReset = QuotaParser.resetAt(in: continuationText, now: now)
                    if QuotaParser.isTransientReset(in: continuationText, resetAt: parsedReset, now: now) {
                        cursor.ignoringContinuation = true
                    } else {
                        pending.resetAt = parsedReset
                        events.append(pending)
                    }
                }
                cursor.pending = nil
            }
            if detect, let event = QuotaParser.event(in: lines, now: now, owner: cursor.owner,
                                                     ignoringContinuation: &cursor.ignoringContinuation) {
                if event.resetAt != nil { events.append(event) }
                else { cursor.pending = event }
            }
            cursors[id] = cursor
        }
        return events
    }

    private static func readHeaderAuthEmail(fd: Int32, limit: off_t) -> String? {
        guard limit > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: Int(limit))
        let count = pread(fd, &buffer, buffer.count, 0)
        guard count > 0 else { return nil }
        let text = String(decoding: buffer.prefix(count), as: UTF8.self)
        return QuotaParser.authEmail(in: text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init))
    }

    func retireExisting() {
        for key in Array(cursors.keys) { cursors[key] = Cursor(owner: nil, retired: true) }
        // A file can appear between the last poll and the switch.
        try? withLogDirectory { stream, dfd, stamp in
            entries = try scanEntries(in: stream, dfd: dfd, hotUntil: -.infinity, recheckExisting: true) { _, id, _ in
                cursors[id] = Cursor(owner: nil, retired: true)
            }
            pruneCursors()
            lastDirStamp = stamp
        }
    }

    private func withLogDirectory(_ body: (UnsafeMutablePointer<DIR>, Int32, DirStamp) throws -> Void) throws {
        guard let stream = opendir(directoryPath) else {
            if errno == ENOENT { return }
            throw Self.unreadable
        }
        defer { closedir(stream) }
        let dfd = dirfd(stream)
        try body(stream, dfd, Self.directoryStamp(dfd))
    }

    private static func directoryStamp(_ dfd: Int32) throws -> DirStamp {
        var info = stat()
        guard fstat(dfd, &info) == 0 else { throw Self.unreadable }
        return DirStamp(info)
    }

    private func scanEntries(in stream: UnsafeMutablePointer<DIR>, dfd: Int32, hotUntil: Double, recheckExisting: Bool,
                             observe: (String, FileID, stat) throws -> Void) throws -> [String: TrackedEntry] {
        var scanned: [String: TrackedEntry] = [:]
        while true {
            errno = 0
            guard let record = readdir(stream) else {
                guard errno == 0 else { throw Self.unreadable }
                return scanned
            }
            let length = Int(record.pointee.d_namlen)
            try withUnsafeBytes(of: &record.pointee.d_name) { bytes in
                guard Self.isLogName(bytes, length: length), let base = bytes.bindMemory(to: CChar.self).baseAddress,
                      let name = String(validatingCString: base) else { return }
                let existing = entries[name]
                if let existing, !recheckExisting {
                    scanned[name] = existing
                    return
                }
                let cName = existing?.cName ?? Array(UnsafeBufferPointer(start: base, count: length + 1))
                guard let info = Self.fileInfo(dfd, cName) else { return }
                let id = FileID(info)
                try observe(name, id, info)
                scanned[name] = existing?.id == id ? existing : TrackedEntry(cName: cName, id: id, hotUntil: hotUntil)
            }
        }
    }

    private static func isLogName(_ bytes: UnsafeRawBufferPointer, length: Int) -> Bool {
        let cli: StaticString = "cli-"
        let acp: StaticString = "acp-server-"
        let suffix: StaticString = ".log"
        guard length >= cli.utf8CodeUnitCount + suffix.utf8CodeUnitCount, length < bytes.count,
              let base = bytes.baseAddress else { return false }
        let suffixStart = length - suffix.utf8CodeUnitCount
        guard memcmp(base + suffixStart, suffix.utf8Start, suffix.utf8CodeUnitCount) == 0 else { return false }
        return memcmp(base, cli.utf8Start, cli.utf8CodeUnitCount) == 0
            || (suffixStart >= acp.utf8CodeUnitCount && memcmp(base, acp.utf8Start, acp.utf8CodeUnitCount) == 0)
    }

    private static func fileInfo(_ dfd: Int32, _ cName: [CChar]) -> stat? {
        var info = stat()
        guard fstatat(dfd, cName, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return info
    }

    private func pruneCursors() {
        let referenced = Set(entries.values.map(\.id))
        cursors = cursors.filter { referenced.contains($0.key) }
    }
}

public final class AutoSwitchWatcher {
    private let tail: LogTail
    private let pool: AccountPool
    private let clock: () -> Double
    private let monotonic: () -> Double
    private let debounce: Double
    private var nextAttempt = -Double.infinity

    public init(pool: AccountPool, directory: URL, debounce: Double = 30,
                clock: @escaping () -> Double = { Date().timeIntervalSince1970 },
                monotonic: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) throws {
        self.pool = pool
        self.clock = clock
        self.monotonic = monotonic
        self.debounce = debounce
        tail = LogTail(directory: directory, monotonic: monotonic)
        try tail.start(owner: pool.currentEmail())
    }

    public func poll(cooldown: Double) throws -> SwitchOutcome? {
        let now = clock()
        let events = try tail.poll(owner: pool.currentEmail, now: now, detect: monotonic() >= nextAttempt)
        for event in events {
            guard let email = event.email, monotonic() >= nextAttempt else { continue }
            if let resetAt = event.resetAt, resetAt - now < QuotaParser.minimumResetDuration { continue }
            do {
                let until = event.resetAt ?? now + cooldown
                guard let result = try pool.onQuota(email: email, until: until, reason: event.reason) else { continue }
                tail.retireExisting()
                nextAttempt = monotonic() + debounce
                return result
            } catch {
                nextAttempt = monotonic() + debounce
                throw error
            }
        }
        return nil
    }

    public func didSwitchManually() {
        tail.retireExisting()
        nextAttempt = monotonic() + debounce
    }
}
