import WorkholicCore
import XCTest

final class LocalModeTests: XCTestCase {
    private let dates = [AccountPlan.DatedBlocks(day: "2026-12-11", blocks: [[540, 720]])]

    func testLoggingOutKeepsThisMacsOwnShutdown() {
        let own = AccountPlan.MacShutdown(shutdown: .time, at: 1290, command: "late")
        let other = AccountPlan.MacShutdown(shutdown: .planEnd, delayMinutes: 30)
        let account = AccountPlan(dates: dates, scope: .each, each: ["this": own, "other": other])
        let local = localPlan(from: account, deviceId: "this")
        XCTAssertEqual(local.dates, dates)
        XCTAssertEqual(local.scope, .all)
        XCTAssertTrue(local.each.isEmpty)
        XCTAssertEqual(local.shutdownFor(deviceId: nil), own)
        XCTAssertTrue(validAccountPlan(local))
    }

    func testAMacWithNoEntryOfItsOwnKeepsNoShutdown() {
        let account = AccountPlan(scope: .each, each: ["other": AccountPlan.MacShutdown(shutdown: .time, at: 600)])
        XCTAssertEqual(localPlan(from: account, deviceId: "this").shutdown, .off)
    }

    func testOnePlanForAllIsKeptAsItIs() {
        let account = AccountPlan(dates: dates, shutdown: .planEnd, delayMinutes: 15)
        XCTAssertEqual(localPlan(from: account, deviceId: "this"), account)
    }

    func testButtonsWaitThenWork() {
        let shown = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(waitSecondsLeft(shownAt: shown, waitSeconds: 30, now: shown), 30)
        XCTAssertEqual(waitSecondsLeft(shownAt: shown, waitSeconds: 30, now: shown.addingTimeInterval(4.2)), 26)
        XCTAssertEqual(waitSecondsLeft(shownAt: shown, waitSeconds: 30, now: shown.addingTimeInterval(30)), 0)
        XCTAssertEqual(waitSecondsLeft(shownAt: shown, waitSeconds: 30, now: shown.addingTimeInterval(90)), 0)
        XCTAssertEqual(waitSecondsLeft(shownAt: shown, waitSeconds: 0, now: shown), 0)
        XCTAssertEqual(waitSecondsLeft(shownAt: shown, waitSeconds: -5, now: shown), 0)
    }

    func testTheWaitHasACeiling() {
        let shown = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(waitSecondsLeft(shownAt: shown, waitSeconds: 1_000_000, now: shown), longestButtonWaitSeconds)
    }
}
