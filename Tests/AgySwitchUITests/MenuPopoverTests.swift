import AgySwitchCore
@testable import AgySwitchUI
import AppKit
import Combine
import SwiftUI
import XCTest

final class MenuPopoverTests: XCTestCase {
    @MainActor
    func testTwoSecondSignInPollStopsWhenHiddenAndAfterLogin() {
        let model = MenuModel()
        model.signInStarted = true
        model.showsAddAccount = true
        var polls = 0
        model.send = { [weak model] action in
            guard case .checkLogin = action else { return XCTFail("Expected a silent login check") }
            polls += 1
            XCTAssertEqual(model?.busy, false)
            model?.updatePool(PoolSnapshot(currentEmail: "new@example.com"))
        }
        model.setPopoverVisible(true)
        model.setPopoverVisible(false)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 2.4))
        XCTAssertEqual(polls, 0)
        model.setPopoverVisible(true)
        model.setPopoverVisible(true)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        XCTAssertEqual(polls, 0)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 2.2))
        XCTAssertEqual(polls, 1)
        XCTAssertEqual(model.unsavedEmail, "new@example.com")
        XCTAssertFalse(model.showsAddAccount)
        XCTAssertFalse(model.signInStarted)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 2.4))
        XCTAssertEqual(polls, 1)
    }

    @MainActor func testHoverOnlyHighlightsTheCurrentRow() {
        let model = MenuModel()
        model.send = { _ in XCTFail("Hover should not send a menu action") }
        model.hover("a", inside: true)
        XCTAssertEqual(model.hoveredAccount, "a")
        model.hover("b", inside: true)
        model.hover("a", inside: false)
        XCTAssertEqual(model.hoveredAccount, "b")
        model.hover("b", inside: false)
        XCTAssertNil(model.hoveredAccount)
        model.hover("a", inside: true)
        model.clearHover()
        XCTAssertNil(model.hoveredAccount)
        XCTAssertNil(model.feedback)
    }

    @MainActor func testReturningFromLoginShowsSaveEvenWhenSnapshotIsUnchangedAndErrorsRecover() {
        let signedOut = PoolSnapshot()
        let fresh = PoolSnapshot(currentEmail: "new@example.com")
        let model = MenuModel(pool: signedOut)
        for _ in 0..<2 {
            model.showsAddAccount = true
            model.signInStarted = true
            model.reportRefreshFailure(AppError.invalidCredential)
            XCTAssertEqual(model.refreshError, .invalidCredential)
            model.updatePool(fresh)
            XCTAssertNil(model.refreshError)
            XCTAssertEqual(model.unsavedEmail, fresh.currentEmail)
            XCTAssertFalse(model.showsAddAccount)
            XCTAssertFalse(model.signInStarted)
            XCTAssertFalse(model.busy)
        }
        model.reportRefreshFailure(AppError.keychainRead)
        XCTAssertEqual(model.pool, fresh)
        XCTAssertEqual(model.refreshError, .keychainRead)
    }

    @MainActor
    func testQuotaDebouncesAndCachesForFiveMinutesPerAccountAndRefreshClearsCache() async throws {
        let model = MenuModel()
        let groups = Self.quotaGroups
        var requests: [String] = []
        var now = 100.0
        var refreshes = 0
        model.quotaClock = { now }
        model.loadQuota = { id in
            requests.append(id)
            return groups
        }
        model.send = { action in
            guard case .refresh = action else { return XCTFail("Expected refresh") }
            refreshes += 1
        }

        model.hover("a", inside: true)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(requests, [])
        XCTAssertNil(model.quotaDisplay)
        model.hover("b", inside: true)
        model.hover("a", inside: false)
        try await waitFor { model.quotaDisplay == .ready(groups) }
        XCTAssertEqual(requests, ["b"])
        model.hover("b", inside: false)

        now += 299
        model.hover("b", inside: true)
        XCTAssertEqual(model.quotaDisplay, .ready(groups))
        XCTAssertEqual(requests, ["b"])
        model.hover("b", inside: false)
        now += 1
        model.hover("b", inside: true)
        XCTAssertNil(model.quotaDisplay)
        try await waitFor { model.quotaDisplay == .ready(groups) }
        XCTAssertEqual(requests, ["b", "b"])

        model.hover("a", inside: true)
        try await waitFor { model.quotaDisplay == .ready(groups) }
        XCTAssertEqual(requests, ["b", "b", "a"])
        model.refresh()
        XCTAssertEqual(refreshes, 1)
        XCTAssertNil(model.quotaDisplay)
        model.hover("a", inside: true)
        XCTAssertNil(model.quotaDisplay)
        try await waitFor { model.quotaDisplay == .ready(groups) }
        model.hover("b", inside: true)
        XCTAssertNil(model.quotaDisplay)
        try await waitFor { model.quotaDisplay == .ready(groups) }
        XCTAssertEqual(requests, ["b", "b", "a", "a", "b"])
    }

    @MainActor
    func testQuotaCancelsOnRowChangeLeaveCloseAndDisable() async throws {
        let model = MenuModel()
        var requests: [String] = []
        var cancellations: [String] = []
        model.loadQuota = { id in
            requests.append(id)
            do { try await Task.sleep(for: .seconds(20)) }
            catch { cancellations.append(id) }
            return Self.quotaGroups
        }
        XCTAssertTrue(model.quotaEnabled)
        model.setPopoverVisible(true)
        model.hover("debouncing", inside: true)
        model.hover("debouncing", inside: false)
        model.hover("a", inside: true)
        try await waitFor { requests == ["a"] }
        XCTAssertEqual(model.quotaDisplay, .loading)
        model.hover("b", inside: true)
        XCTAssertNil(model.quotaDisplay)
        try await waitFor { requests == ["a", "b"] && cancellations == ["a"] }
        model.hover("b", inside: false)
        try await waitFor { cancellations == ["a", "b"] }
        XCTAssertNil(model.quotaDisplay)

        model.hover("c", inside: true)
        try await waitFor { requests.last == "c" }
        model.setPopoverVisible(false)
        try await waitFor { cancellations.last == "c" }
        XCTAssertNil(model.quotaDisplay)
        XCTAssertNil(model.hoveredAccount)

        model.setPopoverVisible(true)
        model.hover("d", inside: true)
        try await waitFor { requests.last == "d" }
        model.setQuotaEnabled(false)
        try await waitFor { cancellations.last == "d" }
        XCTAssertNil(model.quotaDisplay)
        model.hover("disabled", inside: true)
        try await Task.sleep(for: .milliseconds(260))
        XCTAssertEqual(requests, ["a", "b", "c", "d"])
        model.hover("disabled", inside: false)

        model.setQuotaEnabled(true)
        model.hover("e", inside: true)
        try await waitFor { requests.last == "e" }
        model.clearHover()
        try await waitFor { cancellations == requests }
        XCTAssertNil(model.quotaDisplay)
    }

    @MainActor
    func testSwitchInvalidatesQuotaForThePreviousAndNewActiveAccounts() async throws {
        let a = Account(accountID: "a", alias: "first", email: "one@example.com")
        let b = Account(accountID: "b", alias: "second", email: "two@example.com")
        let c = Account(accountID: "c", alias: "third", email: "three@example.com")
        let registry = Registry(accounts: [a, b, c])
        let model = MenuModel(pool: PoolSnapshot(registry: registry, currentEmail: a.email))
        var requests: [String] = []
        model.loadQuota = { id in
            requests.append(id)
            return Self.quotaGroups
        }

        for account in [a, b, c] {
            model.hover(account.id, inside: true)
            try await waitFor { model.quotaDisplay == .ready(Self.quotaGroups) }
        }
        model.updatePool(PoolSnapshot(registry: registry, currentEmail: b.email))
        XCTAssertNil(model.quotaDisplay)
        model.hover(c.id, inside: true)
        XCTAssertEqual(model.quotaDisplay, .ready(Self.quotaGroups))
        for account in [a, b] {
            model.hover(account.id, inside: true)
            XCTAssertNil(model.quotaDisplay)
            try await waitFor { model.quotaDisplay == .ready(Self.quotaGroups) }
        }
        XCTAssertEqual(requests, ["a", "b", "c", "a", "b"])
    }

    @MainActor
    private func waitFor(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let start = ProcessInfo.processInfo.systemUptime
        while !condition(), ProcessInfo.processInfo.systemUptime - start < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition(), "Timed out waiting for quota state", file: file, line: line)
    }

    private static let quotaGroups: [UsageQuotaGroup] = ["Gemini Models", "Claude and GPT models"].map { name in
        UsageQuotaGroup(name: name, buckets: ["5h", "weekly"].map { window in
            UsageQuotaBucket(id: window, name: window, window: window,
                             remainingFraction: name == "Gemini Models" ? 0.73 : 1,
                             reset: name == "Gemini Models" ? Date().addingTimeInterval(7_200) : nil)
        })
    }

    @MainActor
    func testHostedPanelKeepsItsSizeThroughRefreshesBusyStatesAndFeedback() throws {
        _ = NSApplication.shared
        let anchor = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 32, height: 32),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        anchor.alphaValue = 0
        anchor.orderBack(nil)
        defer { anchor.orderOut(nil) }
        for language in [AppLanguage.en, .zhHans] {
            let account = Account(accountID: String(repeating: "a", count: 64), alias: "primary", email: "one@example.com")
            let registry = Registry(accounts: [account])
            let model = MenuModel(pool: PoolSnapshot(registry: registry, currentEmail: account.email), language: language)
            var updates = 0
            let observer = model.$pool.dropFirst().sink { _ in updates += 1 }
            let host = NSHostingController(rootView: MenuPopoverView(model: model))
            host.sizingOptions = .preferredContentSize
            let popover = NSPopover()
            popover.animates = false
            popover.contentViewController = host
            let view = anchor.contentView!
            popover.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
            host.view.window?.alphaValue = 0
            defer { popover.close() }
            XCTAssertTrue(popover.isShown)
            let compact = settledSize(popover, host: host)
            XCTAssertEqual(compact.width, MenuPopoverView.width, accuracy: 0.5)
            XCTAssertGreaterThan(compact.height, 100)

            for expanded in [false, true, false] {
                model.showsAddAccount = expanded
                let expected = settledSize(popover, host: host)
                if expanded {
                    XCTAssertGreaterThan(expected.height, compact.height)
                } else {
                    assertSize(expected, equals: compact)
                }

                for busy in [false, true, false, true, false] {
                    model.accountActionInProgress = busy
                    model.listening.toggle()
                    XCTAssertFalse(model.updatePool(PoolSnapshot(registry: registry, currentEmail: account.email)))
                    assertSize(settledSize(popover, host: host), equals: expected)
                }
            }
            XCTAssertEqual(updates, 0)
            withExtendedLifetime(observer) {}

            let windowSize = host.view.window?.frame.size
            XCTAssertNotNil(windowSize)
            func assertStable(file: StaticString = #filePath, line: UInt = #line) {
                XCTAssertEqual(settledSize(popover, host: host), compact, file: file, line: line)
                XCTAssertEqual(host.view.window?.frame.size, windowSize, file: file, line: line)
            }
            model.feedback = .switchResult(target: "primary", changed: true, offersReload: true)
            assertStable()
            model.feedback = .switchResult(target: String(repeating: "w", count: 48), changed: true, offersReload: true)
            assertStable()
            let displayLanguage = model.displayLanguage
            let menu = MoreButton(model: model).makeMenu()
            let autoReload = menu.indexOfItem(withTitle: displayLanguage[.autoReload])
            XCTAssertGreaterThan(autoReload, 0)
            let quotaItem = try XCTUnwrap(menu.item(withTitle: displayLanguage[.quotaOnHover]))
            XCTAssertEqual(menu.index(of: quotaItem), autoReload - 1)
            XCTAssertEqual(quotaItem.state, .on)

            for quota in [MenuModel.QuotaDisplay.loading, .ready(Self.quotaGroups), .failed(.signedOut)] {
                model.quotaDisplay = quota
                assertStable()
            }
            model.clearHover()
            assertStable()
            model.setQuotaEnabled(false)
            let reduced = settledSize(popover, host: host)
            XCTAssertEqual(reduced.width, compact.width)
            XCTAssertEqual(reduced.height, compact.height - 48)
            XCTAssertEqual(MoreButton(model: model).makeMenu().item(withTitle: displayLanguage[.quotaOnHover])?.state, .off)
            model.setQuotaEnabled(true)
            assertStable()

            model.feedback = nil
            assertStable()

            model.showsAddAccount = true
            model.signInStarted = true
            _ = settledSize(popover, host: host)
            XCTAssertTrue(model.updatePool(PoolSnapshot(registry: registry, currentEmail: "two@example.com")))
            XCTAssertFalse(model.showsAddAccount)
            XCTAssertFalse(model.signInStarted)
            XCTAssertEqual(model.unsavedEmail, "two@example.com")
            let withSave = settledSize(popover, host: host)
            XCTAssertGreaterThan(withSave.height, compact.height)
            assertSize(settledSize(popover, host: host), equals: withSave)
        }
    }

    @MainActor
    private func settledSize(_ popover: NSPopover, host: NSHostingController<MenuPopoverView>) -> NSSize {
        host.view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.025))
        host.view.layoutSubtreeIfNeeded()
        let size = popover.contentSize
        assertSize(size, equals: host.preferredContentSize)
        return size
    }

    private func assertSize(_ actual: NSSize, equals expected: NSSize,
                            file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.width, expected.width, accuracy: 0.5, file: file, line: line)
        XCTAssertEqual(actual.height, expected.height, accuracy: 0.5, file: file, line: line)
    }

    func testPopoverHasOneSizeSourceAndNoTooltipsOrHeightAnimation() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let view = try String(contentsOf: root.appendingPathComponent("Sources/AgySwitchUI/MenuPopoverView.swift"),
                              encoding: .utf8)
        let app = try String(contentsOf: root.appendingPathComponent("Sources/AgySwitch/Application.swift"),
                             encoding: .utf8)
        for removed in [".help(", "GeometryReader", "PopoverHeight", "onResize", ".animation("] {
            XCTAssertFalse(view.contains(removed), removed)
        }
        XCTAssertTrue(app.contains("host.sizingOptions = .preferredContentSize"))
        XCTAssertTrue(app.contains("popover.animates = false"))
        XCTAssertFalse(app.contains("popover.contentSize"))
    }
}
