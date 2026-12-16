import AgySwitchCore
import Foundation

// agyswitch — CLI companion for AgySwitch (list / switch / usage).
// All account state lives in the same registry/vault the menu bar app uses.

@main
struct AgySwitchCLI {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        let usage = """
        用法 | Usage:
          agyswitch list                      列出所有已保存账号 | list saved accounts
          agyswitch switch <alias|email>      切换到指定账号 | switch to an account
          agyswitch usage [alias|email]       查询额度(默认当前账号) | plan-quota (default: active)
          agyswitch usage --all               查询所有账号额度 | quota for every account
        """
        guard let sub = args.first?.lowercased() else {
            FileHandle.standardError.write(Data((usage + "\n").utf8))
            exit(2)
        }
        switch sub {
        case "list": list()
        case "switch": switchAccount(args.dropFirst().first)
        case "usage": usageQuery(Array(args.dropFirst()))
        case "help", "--help", "-h": print(usage)
        default:
            FileHandle.standardError.write(Data(("unknown command: \(sub)\n\n" + usage + "\n").utf8))
            exit(2)
        }
    }

    private static let pool = AccountPool()

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }

    // MARK: - list

    private static func list() {
        let snapshot: PoolSnapshot
        do { snapshot = try pool.snapshot() }
        catch { fail("读取账号失败 | failed to read registry: \(describe(error))") }
        guard !snapshot.registry.accounts.isEmpty else {
            print("(无已保存账号 | no saved accounts)")
            return
        }
        let active = snapshot.currentEmail?.lowercased()
        let header = ["MARK", "ALIAS", "EMAIL", "AUTH", "LAST-USED", "STATUS"]
            .map { $0.padding(toLength: 8, withPad: " ", startingAt: 0) }
        print(header.joined())
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        formatter.timeZone = TimeZone.current
        for account in snapshot.registry.accounts {
            let isActive = account.email.lowercased() == active
            let lastUsed = formatter.string(from: Date(timeIntervalSince1970: account.lastUsedAt))
            var status = isActive ? "active" : ""
            if let until = account.cooldownUntil, until > Date().timeIntervalSince1970 {
                status += status.isEmpty ? "" : ","
                status += "cooldown"
            }
            let row = [
                (isActive ? "*" : "-").padding(toLength: 8, withPad: " ", startingAt: 0),
                account.alias.padding(toLength: 24, withPad: " ", startingAt: 0),
                account.email.padding(toLength: 34, withPad: " ", startingAt: 0),
                account.authMethod.padding(toLength: 9, withPad: " ", startingAt: 0),
                lastUsed.padding(toLength: 11, withPad: " ", startingAt: 0),
                status,
            ]
            print(row.joined())
        }
        if let email = active, snapshot.registry.publicIndex(email: email) == nil {
            print("\n当前登录账号 \(email) 尚未保存 | current login \(email) is not saved yet")
        }
    }

    // MARK: - switch

    private static func switchAccount(_ selector: String?) {
        guard let selector, !selector.isEmpty else {
            fail("请指定账号别名或邮箱 | specify an alias or email: agyswitch switch <alias|email>")
        }
        let snapshot: PoolSnapshot
        do { snapshot = try pool.snapshot() }
        catch { fail("读取账号失败 | failed to read registry: \(describe(error))") }
        guard let account = resolve(selector, in: snapshot) else {
            fail("找不到账号 | account not found: \(selector)\n" +
                 "可用 | available: " + snapshot.registry.accounts.map(\.alias).joined(separator: ", "))
        }
        if account.email.lowercased() == snapshot.currentEmail?.lowercased() {
            print("已在账号上 | already on: \(account.alias) (\(account.email))")
            return
        }
        do {
            let outcome = try pool.switchTo(accountID: account.accountID)
            print(outcome.changed
                ? "已切换 | switched to: \(account.alias) (\(account.email))"
                : "无需切换 | no change: \(account.alias)")
            print("提示: 重启 agy / Antigravity.app / T3 agy acp 后生效 | restart agy clients to apply")
        } catch {
            fail("切换失败 | switch failed: \(describe(error))")
        }
    }

    // MARK: - usage

    private static func usageQuery(_ args: [String]) {
        let snapshot: PoolSnapshot
        do { snapshot = try pool.snapshot() }
        catch { fail("读取账号失败 | failed to read registry: \(describe(error))") }

        var all = false
        var selector: String?
        for arg in args {
            if arg == "--all" { all = true }
            else if selector == nil { selector = arg }
            else { fail("参数过多 | too many arguments") }
        }

        let targets: [Account]
        if all {
            targets = snapshot.registry.accounts
        } else if let selector {
            guard let account = resolve(selector, in: snapshot) else {
                fail("找不到账号 | account not found: \(selector)")
            }
            targets = [account]
        } else if let email = snapshot.currentEmail?.lowercased(),
                  let index = snapshot.registry.publicIndex(email: email) {
            targets = [snapshot.registry.accounts[index]]
        } else if snapshot.registry.accounts.count == 1 {
            targets = [snapshot.registry.accounts[0]]
        } else {
            fail("请指定账号 | specify an account: agyswitch usage <alias|email> (或 --all)")
        }

        let executable = resolveAgyExecutable()
        for account in targets {
            let group = DispatchGroup()
            group.enter()
            Task {
                do {
                    let groups = try await pool.loadQuota(accountID: account.accountID,
                                                          executable: executable,
                                                          on: DispatchQueue(label: "agyswitch.cli.quota"))
                    printQuota(account: account, groups: groups)
                } catch {
                    print("\(account.alias): 额度查询失败 | quota failed: \(describe(error))")
                }
                group.leave()
            }
            group.wait()
        }
        if targets.isEmpty { fail("没有可查询的账号 | no accounts to query") }
    }

    private static func printQuota(account: Account, groups: [UsageQuotaGroup]) {
        let formatter = ISO8601DateFormatter()
        print("== \(account.alias) (\(account.email)) ==")
        for group in groups {
            print("  [\(group.name)]")
            for bucket in group.buckets {
                let percent = Int((bucket.remainingFraction * 100).rounded())
                let reset = bucket.reset.map { formatter.string(from: $0) } ?? "-"
                print("    \(bucket.name.padding(toLength: 26, withPad: " ", startingAt: 0)) \(String(format: "%3d", percent))%  重置 | reset: \(reset)")
            }
        }
    }

    // MARK: - helpers

    private static func resolve(_ selector: String, in snapshot: PoolSnapshot) -> Account? {
        let lowered = selector.lowercased()
        if let index = snapshot.registry.publicIndex(alias: selector) { return snapshot.registry.accounts[index] }
        if let index = snapshot.registry.publicIndex(email: selector) { return snapshot.registry.accounts[index] }
        if let index = snapshot.registry.publicIndex(email: lowered) { return snapshot.registry.accounts[index] }
        // prefix / substring match as a convenience
        let matches = snapshot.registry.accounts.filter {
            $0.alias.lowercased().hasPrefix(lowered) || $0.email.lowercased().hasPrefix(lowered)
        }
        return matches.count == 1 ? matches.first : nil
    }

    private static func resolveAgyExecutable() -> URL? {
        let candidates = [
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/agy").path,
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
        ] + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        for directory in candidates {
            let url = URL(fileURLWithPath: directory, isDirectory: !directory.hasSuffix("/agy"))
            let candidate = directory.hasSuffix("/agy") ? url : url.appendingPathComponent("agy")
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory),
               !isDirectory.boolValue {
                return candidate
            }
        }
        return nil
    }

    private static func describe(_ error: Error) -> String {
        if let appError = error as? AppError { return appError.localizedDescription }
        return error.localizedDescription
    }
}
