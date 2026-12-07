import Darwin
import Foundation
import XCTest
@testable import AgySwitchCore

final class UsageQuotaTests: XCTestCase {
    func testParsesOfficialGroupsAndTreatsEpochAsNoReset() throws {
        let groups = try UsageQuota.parse(Self.response)
        XCTAssertEqual(groups.map(\.name), ["Gemini Models", "Claude and GPT models"])
        XCTAssertEqual(groups[0].buckets.map(\.id), ["gemini-5h", "gemini-weekly"])
        XCTAssertEqual(groups[0].buckets.map(\.name), ["Five Hour Limit Remaining", "Weekly Limit Remaining"])
        XCTAssertEqual(groups[0].buckets[0].remainingFraction, 0.9140927791595459)
        XCTAssertEqual(groups[0].buckets[0].reset?.timeIntervalSince1970,
                       ISO8601DateFormatter().date(from: "2026-12-07T16:02:45Z")?.timeIntervalSince1970)
        let weekly = try XCTUnwrap(groups[0].buckets[1].reset)
        XCTAssertEqual(weekly.timeIntervalSince1970.rounded(.down) + 0.125, weekly.timeIntervalSince1970)
        XCTAssertEqual(groups[1].buckets.map(\.window), ["5h", "weekly"])
        XCTAssertTrue(groups[1].buckets.allSatisfy { $0.reset == nil && $0.remainingFraction == 1 })
    }

    func testClampsFiniteFractionsAndFiltersNonFiniteBucketsInStableOrder() throws {
        func bucket(_ id: String, _ window: String, _ fraction: String) -> String {
            #"{"id":"\#(id)","name":"Limit","window":"\#(window)","remaining_fraction":\#(fraction),"reset_time":"1969-12-31T23:59:59Z"}"#
        }
        let buckets = [
            bucket("other", "daily", "0.5"), bucket("week", "weekly", "-0.4"),
            bucket("bad-a", "weekly", #""NaN""#), bucket("bad-b", "5h", #""Infinity""#),
            bucket("bad-c", "5h", #""-Infinity""#), bucket("bad-d", "5h", "1e309"),
            bucket("short", "5h", "1.2"), bucket("later", "monthly", "0.9")
        ].joined(separator: ",")
        let groups = try UsageQuota.parse(Data(Self.envelope(groups: #"[{"name":"Other","buckets":[\#(buckets)]}]"#).utf8))
        XCTAssertEqual(groups[0].buckets.map(\.id), ["short", "week", "other", "later"])
        XCTAssertEqual(groups[0].buckets.map(\.remainingFraction), [1, 0, 0.5, 0.9])
        XCTAssertTrue(groups[0].buckets.allSatisfy { $0.reset == nil })
    }

    func testRejectsMalformedResponsesAndChecksStatusCommandAndGroups() {
        let groups = #"[{"name":"Gemini Models","buckets":[]}]"#
        for output in ["{", Self.envelope(status: "FAILURE", groups: groups),
                       Self.envelope(command: "status", groups: groups), Self.envelope(groups: "[]"),
                       Self.envelope(groups: #"[{"name":"Gemini Models"}]"#)] {
            XCTAssertThrowsError(try UsageQuota.parse(Data(output.utf8))) {
                XCTAssertEqual($0 as? UsageQuotaError, .unavailable)
            }
        }
    }

    func testClassifiesCLIStderr() {
        for (message, error) in [
            (#"unexpected argument "usage" found"#, UsageQuotaError.updateRequired),
            ("Unknown command 'usage'", .updateRequired), ("unknown subcommand usage", .updateRequired),
            ("The usage command is not supported", .updateRequired), ("agy does not support usage", .updateRequired),
            ("Please sign in first", .signedOut), ("not signed in", .signedOut),
            ("not logged in", .signedOut), ("UNAUTHENTICATED", .signedOut),
            ("failed to read usage", .unavailable), ("", .unavailable)
        ] {
            XCTAssertEqual(UsageQuotaError.classify(Data(message.utf8)), error)
        }
    }

    func testMissingExecutableAndMissingOrInvalidSnapshot() async throws {
        let fixture = try Fixture()
        await expect(.agyNotFound) { try await fixture.load(nil) }
        await expect(.agyNotFound) { try await fixture.load(fixture.scratch) }
        let command = try fixture.command("exit 95")
        await expect(.signedOut) { try await fixture.load(command) }
        try fixture.writeVault(Data("bad login".utf8))
        await expect(.signedOut) { try await fixture.load(command) }
        try fixture.writeVault(Self.encoded(credential("someone@example.com")))
        await expect(.signedOut) { try await fixture.load(command) }
        try fixture.assertClean()
    }

    func testActiveAccountUsesInheritedHomeAndKeychainWithoutReadingItsVault() async throws {
        let fixture = try Fixture()
        fixture.usage.environment = [
            "HOME": fixture.root.path, "PATH": "/usr/bin:/bin", "TMPDIR": fixture.root.path,
            "XDG_CONFIG_HOME": "original-config", "XDG_CACHE_HOME": "original-cache",
            "ELECTRON_RUN_AS_NODE": "1", "AGY_CLI_FORCE_FILE_TOKEN_STORAGE": "1",
            "SSH_CONNECTION": "remote", "SSH_CLIENT": "remote", "SSH_TTY": "remote",
            "http_proxy": "proxy-value", "AGY_CLI_DISABLE_AUTO_UPDATE": "0"
        ]
        let childPID = fixture.root.appendingPathComponent("child-pid")
        let command = try fixture.command("""
            [ "$HOME" = \(Fixture.quote(fixture.root.path)) ]
            [ "$TMPDIR" = "$HOME" ]
            [ "$XDG_CONFIG_HOME" = original-config ]
            [ "$XDG_CACHE_HOME" = original-cache ]
            [ "$http_proxy" = proxy-value ]
            [ "$AGY_CLI_DISABLE_AUTO_UPDATE" = 1 ]
            [ -z "${ELECTRON_RUN_AS_NODE+x}${AGY_CLI_FORCE_FILE_TOKEN_STORAGE+x}${SSH_CONNECTION+x}${SSH_CLIENT+x}${SSH_TTY+x}" ]
            [ ! -e "$HOME/.gemini/antigravity-cli/antigravity-oauth-token" ]
            /bin/sleep 10 &
            printf '%s\\n' "$!" > \(Fixture.quote(childPID.path))
            \(fixture.printResponse)
            """)
        let groups = try await fixture.load(command, accountID: fixture.active.id)
        XCTAssertEqual(groups.count, 2)
        let pidText = try String(contentsOf: childPID, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let pid = try XCTUnwrap(pid_t(pidText))
        try await waitFor("child exited after successful quota lookup") { kill(pid, 0) == -1 && errno == ESRCH }
        XCTAssertEqual(fixture.keychain.vaultReads, 0)
        XCTAssertEqual(fixture.keychain.vaultWrites, 0)
        fixture.assertActiveUntouched()
        try fixture.assertClean()
    }

    func testInactiveAccountUsesPrivateFilesAndOnlyRefreshesAccessAndExpiryInVault() async throws {
        let fixture = try Fixture()
        let original = try credential(fixture.inactive.email, marker: "original")
        try fixture.writeVault(Self.encoded(original))
        fixture.usage.environment = [
            "HOME": "/old-home", "PATH": "/old-path", "ELECTRON_RUN_AS_NODE": "1",
            "SSH_TTY": "remote", "SSH_CLIENT": "remote", "UNRELATED_SECRET": "fixture",
            "http_proxy": "http-proxy", "HTTPS_PROXY": "https-proxy",
            "all_proxy": "all-proxy", "no_proxy": "no-proxy"
        ]
        let originalFile = try fixture.file("original", bytes: original)
        let freshFile = try fixture.file("fresh", bytes: Self.refreshed(email: fixture.inactive.email.uppercased()))
        let command = try fixture.command("""
            [ "$PWD" -ef "$HOME" ]
            [ "$TMPDIR" = "$HOME" ]
            case "${HOME##*/}" in AgySwitch-usage-??????) ;; *) exit 72 ;; esac
            [ "$PATH" = /usr/bin:/bin ]
            [ "$XDG_CONFIG_HOME" = "$HOME/.config" ]
            [ "$XDG_CACHE_HOME" = "$HOME/.cache" ]
            [ "$AGY_CLI_FORCE_FILE_TOKEN_STORAGE" = 1 ]
            [ "$SSH_CONNECTION" = '1 2 3 4' ]
            [ "$AGY_CLI_DISABLE_AUTO_UPDATE" = 1 ]
            [ "$http_proxy" = http-proxy ]
            [ "$https_proxy" = https-proxy ]
            [ "$all_proxy" = all-proxy ]
            [ "$no_proxy" = no-proxy ]
            [ -z "${ELECTRON_RUN_AS_NODE+x}${SSH_TTY+x}${SSH_CLIENT+x}${UNRELATED_SECRET+x}${HTTPS_PROXY+x}" ]
            for directory in "$HOME" "$HOME/.gemini" "$HOME/.gemini/antigravity-cli"; do
              [ "$(/usr/bin/stat -f %Lp "$directory")" = 700 ]
            done
            [ "$(/usr/bin/stat -f %Lp "$token")" = 600 ]
            /usr/bin/cmp -s \(Fixture.quote(originalFile.path)) "$token"
            /bin/cat \(Fixture.quote(freshFile.path)) > "$token"
            \(fixture.printResponse)
            """)
        let groups = try await fixture.load(command)
        XCTAssertEqual(groups.count, 2)
        let saved = try XCTUnwrap(fixture.readVault())
        XCTAssertTrue(saved.starts(with: Self.prefix))
        let object = try Identity.credentialObject(saved)
        let token = try XCTUnwrap(object["token"] as? [String: String])
        XCTAssertEqual(token["access_token"], "fresh")
        XCTAssertEqual(token["expiry"], Self.futureExpiry)
        XCTAssertEqual(token["refresh_token"], "original")
        XCTAssertEqual(object["writer_id"] as? String, "test")
        XCTAssertEqual(object["id_token_email"] as? String, fixture.inactive.email)
        XCTAssertEqual(fixture.keychain.vaultWrites, 2)
        fixture.assertActiveUntouched()
        try fixture.assertClean()
    }

    func testSkipsUnsafeRefreshAndCleansUpFailedCommands() async throws {
        let fixture = try Fixture()
        let original = try Self.encoded(credential(fixture.inactive.email, marker: "original"))
        try fixture.writeVault(original)
        let email = fixture.inactive.email
        for (data, status, error) in [
            (try Self.refreshed(email: "other@example.com"), 0, nil),
            (try Self.refreshed(email: email, expiry: "2027-01-15T08:00:00Z"), 0, nil),
            (try Self.refreshed(email: email, access: "original"), 0, nil),
            (try Self.refreshed(email: email), 1, UsageQuotaError.signedOut)
        ] {
            let fresh = try fixture.file("fresh", bytes: data)
            let command = try fixture.command("""
                /bin/cat \(Fixture.quote(fresh.path)) > "$token"
                \(fixture.printResponse)
                printf 'please sign in\n' >&2
                exit \(status)
                """)
            if let error {
                await expect(error) { try await fixture.load(command) }
            } else {
                _ = try await fixture.load(command)
            }
            XCTAssertEqual(try fixture.readVault(), original)
            try fixture.assertClean()
        }
        XCTAssertEqual(fixture.keychain.vaultWrites, 1)
        fixture.assertActiveUntouched()
    }

    func testConcurrentVaultChangeRemovalOrSwitchWinsOverRefresh() async throws {
        for change in ["replace", "remove", "activate"] {
            let fixture = try Fixture()
            let initial = try Self.encoded(credential(fixture.inactive.email))
            let replacement = try Self.encoded(credential(fixture.inactive.email, marker: "another-writer"))
            try fixture.writeVault(initial)
            let ready = fixture.root.appendingPathComponent("ready")
            let proceed = fixture.root.appendingPathComponent("proceed")
            let fresh = try fixture.file("fresh", bytes: Self.refreshed(email: fixture.inactive.email))
            let command = try fixture.command("""
                : > \(Fixture.quote(ready.path))
                while [ ! -f \(Fixture.quote(proceed.path)) ]; do /bin/sleep 0.01; done
                /bin/cat \(Fixture.quote(fresh.path)) > "$token"
                \(fixture.printResponse)
                """)
            let task = Task { try await fixture.load(command) }
            defer { task.cancel() }
            try await waitFor("fixture ready to mutate vault") { FileManager.default.fileExists(atPath: ready.path) }
            // The writer must acquire the lock while the CLI is still waiting for the release file.
            try fixture.store.locked(write: true) { registry in
                switch change {
                case "replace": try fixture.writeVault(replacement)
                case "remove":
                    registry.accounts.removeAll { $0.id == fixture.inactive.id }
                    try fixture.store.save(registry)
                    try fixture.keychain.delete(service: MacKeychain.vaultService, account: fixture.inactive.id)
                default:
                    fixture.keychain.active = initial
                }
                try Data().write(to: proceed)
            }
            let groups = try await task.value
            XCTAssertEqual(groups.count, 2)
            XCTAssertEqual(try fixture.readVault(), change == "replace" ? replacement : change == "remove" ? nil : initial)
            if change != "activate" { fixture.assertActiveUntouched() }
            XCTAssertEqual(fixture.keychain.activeWrites, 0)
            try fixture.assertClean()
        }
    }

    func testCancellationAndTimeoutTerminateTheCLIAndItsChildAndRemoveScratch() async throws {
        for cancel in [true, false] {
            let fixture = try Fixture()
            fixture.usage.timeout = cancel ? 20 : 2
            try fixture.writeVault(Self.encoded(credential(fixture.inactive.email)))
            let started = fixture.root.appendingPathComponent("started")
            let childReady = fixture.root.appendingPathComponent("child-ready")
            let term = fixture.root.appendingPathComponent("term")
            let command = try fixture.command("""
                trap 'printf TERM > "\(term.path)"' TERM
                (
                  trap '' TERM
                  : > \(Fixture.quote(childReady.path))
                  exec /bin/sleep 10
                ) &
                child=$!
                while [ ! -f \(Fixture.quote(childReady.path)) ]; do /bin/sleep 0.01; done
                printf '%s %s\\n' "$$" "$child" > \(Fixture.quote(started.path))
                while :; do wait "$child" || :; done
                """)
            let task = Task { try await fixture.load(command) }
            defer { task.cancel() }
            try await waitFor("fixture parent and child started") { FileManager.default.fileExists(atPath: started.path) }
            let pids = try String(contentsOf: started, encoding: .utf8)
                .split(whereSeparator: \.isWhitespace).compactMap { pid_t($0) }
            XCTAssertEqual(pids.count, 2)
            XCTAssertTrue(pids.allSatisfy { kill($0, 0) == 0 })
            let start = ProcessInfo.processInfo.systemUptime
            if cancel { task.cancel() }
            do {
                _ = try await task.value
                XCTFail("Expected cancellation or timeout")
            } catch {
                if cancel { XCTAssertTrue(error is CancellationError) }
                else { XCTAssertEqual(error as? UsageQuotaError, .unavailable) }
            }
            XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, cancel ? 1.5 : 3)
            XCTAssertEqual(try String(contentsOf: term, encoding: .utf8), "TERM")
            try await waitFor("fixture parent and child exited") { pids.allSatisfy { kill($0, 0) == -1 && errno == ESRCH } }
            try fixture.assertClean()
        }
    }

    private func expect(_ error: UsageQuotaError, _ action: () async throws -> [UsageQuotaGroup],
                        file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await action()
            XCTFail("Expected \(error)", file: file, line: line)
        } catch let actual {
            XCTAssertEqual(actual as? UsageQuotaError, error, file: file, line: line)
        }
    }

    private func waitFor(_ description: String, _ condition: () -> Bool,
                         file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 4
        while !condition() {
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                XCTFail("Timed out waiting for \(description)", file: file, line: line)
                throw UsageQuotaError.unavailable
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private static let prefix = Data("go-keyring-base64:".utf8)
    private static let futureExpiry = "2027-02-01T12:00:00.125Z"

    private static func encoded(_ data: Data) -> Data {
        prefix + data.base64EncodedData()
    }

    private static func refreshed(email: String, access: String = "fresh", expiry: String = futureExpiry) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "id_token_email": email, "writer_id": "cli-writer",
            "token": ["access_token": access, "refresh_token": "cli-refresh", "expiry": expiry]
        ])
    }

    private static func envelope(status: String = "SUCCESS", command: String = "usage", groups: String) -> String {
        #"{"status":"\#(status)","command":{"name":"\#(command)","data":{"groups":\#(groups)}}}"#
    }

    private static let response = Data(envelope(groups: #"""
        [
          {"name":"Gemini Models","buckets":[
            {"id":"gemini-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":0.7315797805786133,"reset_time":"2026-12-12T22:00:29.125Z"},
            {"id":"gemini-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":0.9140927791595459,"reset_time":"2026-12-07T16:02:45Z"}
          ]},
          {"name":"Claude and GPT models","buckets":[
            {"id":"3p-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"},
            {"id":"3p-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"}
          ]}
        ]
        """#).utf8)

    private final class Fixture {
        let root: URL
        let scratch: URL
        let store: RegistryStore
        let keychain = MemoryKeychain()
        let pool: AccountPool
        let queue = DispatchQueue(label: "UsageQuotaTests")
        let active = Account(accountID: String(repeating: "a", count: 64), alias: "primary", email: "active@example.com")
        let inactive = Account(accountID: String(repeating: "b", count: 64), alias: "backup", email: "inactive@example.com")
        let originalActive: Data
        let response: URL
        var usage: UsageQuota

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("UsageQuotaTests-\(UUID())")
            scratch = root.appendingPathComponent("scratch")
            usage = UsageQuota(temporaryDirectory: scratch, timeout: 5)
            store = RegistryStore(home: root.appendingPathComponent("registry"))
            pool = AccountPool(store: store, keychain: keychain, clock: { 1_800_000_000 })
            originalActive = try credential(active.email)
            response = root.appendingPathComponent("response")
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            keychain.active = originalActive
            try store.locked(write: true) { _ in try store.save(Registry(accounts: [active, inactive])) }
            try UsageQuotaTests.response.write(to: response)
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        func load(_ executable: URL?, accountID: String? = nil) async throws -> [UsageQuotaGroup] {
            try await pool.loadQuota(accountID: accountID ?? inactive.id, executable: executable, on: queue, using: usage)
        }

        var printResponse: String { "/bin/cat " + Self.quote(response.path) }

        func command(_ script: String) throws -> URL {
            let source = """
                #!/bin/sh
                set -eu
                [ "$#" = 2 ] && [ "$1" = usage ] && [ "$2" = --json ] || exit 71
                token="$HOME/.gemini/antigravity-cli/antigravity-oauth-token"
                \(script)

                """
            let url = try file("agy", bytes: Data(source.utf8))
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            return url
        }

        func file(_ name: String, bytes: Data) throws -> URL {
            let url = root.appendingPathComponent(name)
            try bytes.write(to: url)
            return url
        }

        func writeVault(_ bytes: Data) throws {
            try keychain.write(service: MacKeychain.vaultService, account: inactive.id, raw: bytes)
        }

        func readVault() throws -> Data? {
            try keychain.read(service: MacKeychain.vaultService, account: inactive.id)
        }

        func assertActiveUntouched(file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(keychain.active, originalActive, file: file, line: line)
            XCTAssertEqual(keychain.activeWrites, 0, file: file, line: line)
            XCTAssertEqual(keychain.activeClears, 0, file: file, line: line)
        }

        func assertClean(file: StaticString = #filePath, line: UInt = #line) throws {
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: scratch.path), [], file: file, line: line)
        }

        static func quote(_ value: String) -> String {
            "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
    }
}
