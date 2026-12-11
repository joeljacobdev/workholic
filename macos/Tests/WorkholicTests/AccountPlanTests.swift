import WorkholicCore
import XCTest

final class AccountPlanTests: XCTestCase {
    private let workday: [[Int]] = [[540, 720], [780, 1080]]
    private let day = "2026-10-26"

    private func decode(_ json: String) -> AccountPlan? {
        try? JSONDecoder().decode(AccountPlan.self, from: Data(json.utf8))
    }

    private func dated(_ blocks: [[Int]], on day: String = "2026-10-26") -> [AccountPlan.DatedBlocks] {
        [AccountPlan.DatedBlocks(day: day, blocks: blocks)]
    }

    /// A date of work, or of time off, with these blocks.
    private func work(_ blocks: [[Int]], on day: String = "2026-10-26") -> AccountPlan.DatedBlocks {
        AccountPlan.DatedBlocks(day: day, blocksAre: .work, blocks: blocks)
    }

    private func off(_ blocks: [[Int]], on day: String = "2026-10-26") -> AccountPlan.DatedBlocks {
        AccountPlan.DatedBlocks(day: day, blocksAre: .off, blocks: blocks)
    }

    /// Blocks of work, the way plans behaved before time off. The time-off rules are tested at the end.
    private var planner: AccountPlan {
        AccountPlan(blocksAre: .work, dates: [work(workday)], shutdown: .planEnd)
    }

    /// Time off: the same date, but the blocks are the time not worked.
    private var timeOff: AccountPlan {
        AccountPlan(blocksAre: .off, dates: [off(workday)], shutdown: .planEnd)
    }

    func testReadsTheServersShape() {
        let json = #"{"dates":[{"day":"2026-10-26","blocks_are":"work","blocks":[[540,720],[780,1080]]},{"day":"2026-10-31","blocks_are":"off","blocks":[[600,660]]}],"outside":"pause","shutdown":"plan_end","at":null,"delay_minutes":0,"command":"cal"}"#
        let plan = decode(json)
        XCTAssertEqual(plan?.dates.map(\.day), ["2026-10-26", "2026-10-31"])
        XCTAssertEqual(plan?.dates.map(\.blocksAre), [.work, .off])
        XCTAssertEqual(plan?.dates.first?.blocks, workday)
        XCTAssertEqual(plan?.shutdown, .planEnd)
        XCTAssertEqual(plan?.command, "cal")
        XCTAssertNil(decode(#"{"mode":"limit"}"#), "the old shape is no plan")
    }

    func testPlanIsCheckedAgainOnTheMac() {
        XCTAssertTrue(validAccountPlan(planner))
        XCTAssertTrue(validAccountPlan(AccountPlan(shutdown: .planEnd, delayMinutes: 30)))
        XCTAssertFalse(validAccountPlan(AccountPlan(shutdown: .planEnd, delayMinutes: 721)))
        XCTAssertFalse(validAccountPlan(AccountPlan(dates: dated([[720, 540]]))))
        XCTAssertFalse(validAccountPlan(AccountPlan(dates: dated([[540, 720], [700, 800]]))), "blocks do not overlap")
        XCTAssertFalse(validAccountPlan(AccountPlan(dates: dated([[0, 1441]]))))
        XCTAssertFalse(validAccountPlan(AccountPlan(dates: dated([]))), "a date without blocks is not entered")
        XCTAssertFalse(validAccountPlan(AccountPlan(dates: dated(workday, on: "26/10/2026"))))
        XCTAssertFalse(validAccountPlan(AccountPlan(dates: dated(workday, on: "2026-10-27") + dated(workday))), "soonest first")
        XCTAssertFalse(validAccountPlan(AccountPlan(dates: dated(workday) + dated(workday))), "no date twice")
        XCTAssertFalse(validAccountPlan(AccountPlan(shutdown: .time)), "a set time needs its time")
        XCTAssertFalse(validAccountPlan(AccountPlan(shutdown: .time, at: 600, command: "../x")))
    }

    func testShutdownRuleFromThePlan() {
        XCTAssertEqual(planShutdownRule(planner, today: work(workday)), ShutdownRule(when: .time, after: "18:00"))
        XCTAssertEqual(planShutdownRule(planner, today: work([])), ShutdownRule(when: .limit), "no blocks that day, after the limit")
        XCTAssertEqual(planShutdownRule(planner, today: work([[1200, 1440]]))?.after, "23:59")
        XCTAssertEqual(planShutdownRule(AccountPlan(shutdown: .time, at: 1290, command: "cal"), today: work([])),
                       ShutdownRule(when: .time, after: "21:30", command: "cal"))
        XCTAssertEqual(planShutdownRule(AccountPlan(shutdown: .planEnd, delayMinutes: 30), today: work([])),
                       ShutdownRule(when: .limit, delayMinutes: 30))
        XCTAssertNil(planShutdownRule(AccountPlan(), today: work(workday)))
    }

    func testEachMacCanHaveItsOwnShutdown() {
        let macA = "8b6c1c0e-3a1a-4e0a-9f1a-0c2b7a6d5e11"
        let macB = "1f0e2d3c-4b5a-4968-8776-655443322110"
        let json = #"{"dates":[],"outside":"pause","shutdown":"time","at":600,"delay_minutes":0,"command":null,"scope":"each","each":{"\#(macA)":{"shutdown":"time","at":1290,"delay_minutes":0,"command":"cal"},"\#(macB)":{"shutdown":"plan_end","at":null,"delay_minutes":30,"command":null}}}"#
        guard let plan = decode(json) else { return XCTFail("a plan with entries per Mac decodes") }
        let free = planDay(plan, day: day)
        XCTAssertEqual(plan.scope, .each)
        XCTAssertTrue(validAccountPlan(plan))
        XCTAssertEqual(planShutdownRule(plan, today: free, deviceId: macA), ShutdownRule(when: .time, after: "21:30", command: "cal"))
        XCTAssertEqual(planShutdownRule(plan, today: free, deviceId: macB), ShutdownRule(when: .limit, delayMinutes: 30))
        XCTAssertNil(planShutdownRule(plan, today: free, deviceId: "00000000-0000-4000-8000-000000000000"), "a Mac not listed does not shut down")
        XCTAssertNil(planShutdownRule(plan, today: free), "no Mac named, no shutdown under each")

        var shared = plan
        shared.scope = .all
        XCTAssertEqual(planShutdownRule(shared, today: free, deviceId: macB)?.after, "10:00", "under all, every Mac follows the plan's own shutdown")

        let old = decode(#"{"dates":[],"shutdown":"time","at":600,"delay_minutes":0}"#)
        XCTAssertEqual(old?.scope, .all, "a plan from before scope is the same on every Mac")
        XCTAssertEqual(old?.each, [:])

        var bad = plan
        bad.each[macA] = AccountPlan.MacShutdown(shutdown: .time)
        XCTAssertFalse(validAccountPlan(bad), "an entry follows the plan's own rules")
        bad.each[macA] = AccountPlan.MacShutdown(shutdown: .time, at: 600, command: "../x")
        XCTAssertFalse(validAccountPlan(bad))
    }

    func testADateCanSayWhenEveryComputerShutsDown() {
        let macA = "8b6c1c0e-3a1a-4e0a-9f1a-0c2b7a6d5e11"
        let json = #"{"dates":[{"day":"2026-10-26","blocks_are":"off","blocks":[],"shutdown_at":1320},{"day":"2026-10-27","blocks_are":"off","blocks":[[600,660]]}],"shutdown":"off","scope":"each","each":{"\#(macA)":{"shutdown":"plan_end","delay_minutes":10,"command":"cal"}}}"#
        guard let plan = decode(json) else { return XCTFail("a date with only a shutdown decodes") }
        XCTAssertTrue(validAccountPlan(plan), "a date may hold only a shutdown")
        let today = planDay(plan, day: "2026-10-26")
        XCTAssertEqual(today.shutdownAt, 1320)
        XCTAssertTrue(today.blocks.isEmpty)
        XCTAssertEqual(planShutdownRule(plan, today: today, deviceId: macA), ShutdownRule(when: .time, after: "22:00", command: "cal"),
                       "it replaces this computer's own shutdown that day, keeping its script")
        XCTAssertEqual(planShutdownRule(plan, today: today, deviceId: nil), ShutdownRule(when: .time, after: "22:00"),
                       "a computer with no shutdown of its own shuts down too")
        XCTAssertEqual(planShutdownRule(plan, today: planDay(plan, day: "2026-10-27"), deviceId: macA), ShutdownRule(when: .limit, delayMinutes: 10, command: "cal"),
                       "another date follows the usual shutdown")

        var bad = plan
        bad.dates[0].shutdownAt = 1440
        XCTAssertFalse(validAccountPlan(bad), "the last minute is 23:59")
    }

    func testCoversOutsideTheBlocksOnly() {
        XCTAssertTrue(plannerCovers(planner, today: work(workday), minute: 480), "before the first block")
        XCTAssertFalse(plannerCovers(planner, today: work(workday), minute: 540), "a block starts on its minute")
        XCTAssertTrue(plannerCovers(planner, today: work(workday), minute: 720), "and ends on its last")
        XCTAssertTrue(plannerCovers(planner, today: work(workday), minute: 1200), "after the last block")
        XCTAssertFalse(plannerCovers(planner, today: work([]), minute: 600), "a day without blocks follows the limit")
    }

    func testNothingIsCoveredWhenTheGapsAreLeftAlone() {
        var plan = planner
        plan.outside = .none
        XCTAssertFalse(plannerCovers(plan, today: work(workday), minute: 480))
    }

    func testFifteenMoreMinutes() {
        let pass = morePass(day: day, minute: 730)
        XCTAssertEqual(pass, PlannerPass(day: day, untilMinute: 745))
        XCTAssertFalse(plannerCovers(planner, today: work(workday), minute: 744, pass: pass))
        XCTAssertTrue(plannerCovers(planner, today: work(workday), minute: 745, pass: pass))
        XCTAssertEqual(morePass(day: day, minute: 1435).untilMinute, 1440)
    }

    func testUnlockLastsUntilTheNextBlock() {
        let pass = unlockPass(work(workday), minute: 730)
        XCTAssertEqual(pass.untilMinute, 780)
        XCTAssertFalse(plannerCovers(planner, today: work(workday), minute: 779, pass: pass))
        XCTAssertFalse(plannerCovers(planner, today: work(workday), minute: 800, pass: pass), "inside the block")
        XCTAssertTrue(plannerCovers(planner, today: work(workday), minute: 1100, pass: pass), "the next gap covers again")
        XCTAssertEqual(unlockPass(work(workday), minute: 1100).untilMinute, 1440, "after the last block, for the rest of the day")
        XCTAssertTrue(plannerCovers(planner, today: work(workday, on: "2026-10-27"), minute: 480, pass: unlockPass(work(workday), minute: 1100)),
                      "a pass ends with its day")
    }

    func testPlannedMinutes() {
        XCTAssertEqual(plannedMinutes(workday), 480)
        XCTAssertEqual(plannedMinutes([]), 0)
    }

    // Blocks on chosen dates; every other day follows the daily limit. The plan is read from the
    // server's shape, which has no mode, weekdays, weekends or today.
    private let blockDay = "2026-12-01"
    private let freeDay = "2026-12-02"

    private func datesPlan(outside: String = "pause", shutdown: String = "plan_end", delay: Int = 30, blocksAre: String = "work") -> AccountPlan? {
        decode(#"{"dates":[{"day":"2026-12-01","blocks_are":"\#(blocksAre)","blocks":[[540,720],[780,1080]]}],"blocks_are":"\#(blocksAre)","outside":"\#(outside)","shutdown":"\#(shutdown)","at":null,"delay_minutes":\#(delay),"command":null,"scope":"all","each":{}}"#)
    }

    func testPlanWithOnlyDatesIsRead() {
        XCTAssertNotNil(datesPlan(), "no mode needed")
        XCTAssertNotNil(decode(#"{"dates":[]}"#), "no dates is a plan")
        XCTAssertEqual(datesPlan()?.shutdown, .planEnd)
        if let plan = datesPlan() { XCTAssertTrue(validAccountPlan(plan)) }
    }

    func testBlocksOnlyOnTheirDate() {
        guard let plan = datesPlan() else { return XCTFail("a plan with dates decodes") }
        XCTAssertEqual(planDay(plan, day: blockDay).blocks, workday)
        XCTAssertEqual(planDay(plan, day: freeDay).blocks, [])
        XCTAssertEqual(planDay(plan, day: "2026-11-30").blocks, [])
    }

    func testABlockDateCoversOutsideItsBlocksAndAFreeDateIsNeverCovered() {
        guard let plan = datesPlan() else { return XCTFail("a plan with dates decodes") }
        let onBlockDay = planDay(plan, day: blockDay)
        let onFreeDay = planDay(plan, day: freeDay)
        XCTAssertTrue(plannerCovers(plan, today: onBlockDay, minute: 480), "before the first block")
        XCTAssertFalse(plannerCovers(plan, today: onBlockDay, minute: 600), "inside a block")
        XCTAssertTrue(plannerCovers(plan, today: onBlockDay, minute: 1200), "after the last block")
        XCTAssertFalse(plannerCovers(plan, today: onFreeDay, minute: 600), "a day without blocks is not covered")
        XCTAssertFalse(plannerCovers(plan, today: onFreeDay, minute: 1200))
    }

    func testTheLimitAppliesOnlyOnDaysWithoutBlocks() {
        guard let plan = datesPlan() else { return XCTFail("a plan with dates decodes") }
        XCTAssertFalse(limitApplies(planDay(plan, day: blockDay)), "on a block date only the blocks count")
        XCTAssertTrue(limitApplies(planDay(plan, day: freeDay)))
        XCTAssertTrue(limitApplies(work([])))
    }

    func testLeavingTheGapsAloneStillNeverCoversOnABlockDate() {
        guard let plan = datesPlan(outside: "none") else { return XCTFail("a plan with dates decodes") }
        XCTAssertFalse(plannerCovers(plan, today: planDay(plan, day: blockDay), minute: 480))
    }

    func testPlanEndFollowsTheDay() {
        guard let plan = datesPlan(delay: 30) else { return XCTFail("a plan with dates decodes") }
        XCTAssertEqual(planShutdownRule(plan, today: planDay(plan, day: blockDay)), ShutdownRule(when: .time, after: "18:00"),
                       "on a block date, the last block's end")
        XCTAssertEqual(planShutdownRule(plan, today: planDay(plan, day: freeDay)), ShutdownRule(when: .limit, delayMinutes: 30),
                       "on any other day, after the limit")
        guard let midnight = decode(#"{"dates":[{"day":"2026-12-01","blocks_are":"work","blocks":[[1200,1440]]}],"blocks_are":"work","shutdown":"plan_end"}"#) else { return XCTFail("decodes") }
        XCTAssertEqual(planShutdownRule(midnight, today: planDay(midnight, day: blockDay))?.after, "23:59")
    }

    func testASetTimeAndOffDoNotDependOnTheDay() {
        guard let timed = decode(#"{"dates":[{"day":"2026-12-01","blocks_are":"work","blocks":[[540,720]]}],"shutdown":"time","at":1290}"#),
              let off = datesPlan(shutdown: "off") else { return XCTFail("decodes") }
        XCTAssertEqual(planShutdownRule(timed, today: planDay(timed, day: blockDay)), ShutdownRule(when: .time, after: "21:30"))
        XCTAssertEqual(planShutdownRule(timed, today: planDay(timed, day: freeDay)), ShutdownRule(when: .time, after: "21:30"))
        XCTAssertNil(planShutdownRule(off, today: planDay(off, day: blockDay)))
    }

    // Time off: the blocks are the time not worked. That day follows the daily limit, the screen is
    // covered during a block (when set to pause), and a password unlock lasts to the end of the block.
    func testWhatTheBlocksMeanIsRead() {
        XCTAssertEqual(decode(#"{"dates":[],"blocks_are":"off"}"#)?.blocksAre, .off)
        XCTAssertEqual(decode(#"{"dates":[],"blocks_are":"work"}"#)?.blocksAre, .work)
        XCTAssertEqual(decode(#"{"dates":[]}"#)?.blocksAre, .off, "a plan without it is time off")
        XCTAssertNil(decode(#"{"dates":[],"blocks_are":"both"}"#), "anything else is no plan")
    }

    // Each date keeps what its blocks mean, so flipping the switch loses nothing already planned.
    func testEachDateKeepsItsOwnMeaning() {
        guard let mixed = decode(#"{"dates":[{"day":"2026-12-01","blocks_are":"work","blocks":[[540,1080]]},{"day":"2026-12-02","blocks_are":"off","blocks":[[1200,1440]]}],"blocks_are":"off","outside":"pause","shutdown":"plan_end","delay_minutes":30}"#)
        else { return XCTFail("a plan with both kinds decodes") }
        let workDate = planDay(mixed, day: blockDay)
        let offDate = planDay(mixed, day: freeDay)
        XCTAssertTrue(workDate.isWork, "the date's own meaning, not the switch")
        XCTAssertFalse(offDate.isWork)
        XCTAssertFalse(limitApplies(workDate))
        XCTAssertTrue(limitApplies(offDate))
        XCTAssertTrue(plannerCovers(mixed, today: workDate, minute: 480), "outside the blocks of work")
        XCTAssertTrue(plannerCovers(mixed, today: offDate, minute: 1300), "inside the time off")
        XCTAssertEqual(planShutdownRule(mixed, today: workDate), ShutdownRule(when: .time, after: "18:00"))
        XCTAssertEqual(planShutdownRule(mixed, today: offDate), ShutdownRule(when: .limit, delayMinutes: 30))
        XCTAssertFalse(planDay(mixed, day: "2026-12-03").isWork, "a day without blocks takes the switch")

        guard let older = decode(#"{"dates":[{"day":"2026-12-01","blocks":[[540,1080]]}],"blocks_are":"work"}"#)
        else { return XCTFail("a date without its own meaning decodes") }
        XCTAssertTrue(planDay(older, day: blockDay).isWork, "and takes the plan's")

        guard let again = try? JSONDecoder().decode(AccountPlan.self, from: JSONEncoder().encode(mixed)) else { return XCTFail("round trip") }
        XCTAssertEqual(again, mixed, "a kept copy keeps each date's meaning")
    }

    func testInTimeOffTheLimitAppliesEveryDay() {
        XCTAssertEqual(timeOff.blocksAre, .off)
        XCTAssertTrue(limitApplies(off(workday)), "even on a date with blocks")
        XCTAssertTrue(limitApplies(off([])))
        XCTAssertFalse(limitApplies(work(workday)), "while blocks of work still replace the limit")
    }

    func testInTimeOffTheScreenIsCoveredInsideABlockOnly() {
        XCTAssertTrue(plannerCovers(timeOff, today: off(workday), minute: 540), "a block starts on its minute")
        XCTAssertTrue(plannerCovers(timeOff, today: off(workday), minute: 600))
        XCTAssertFalse(plannerCovers(timeOff, today: off(workday), minute: 720), "and ends on its last")
        XCTAssertFalse(plannerCovers(timeOff, today: off(workday), minute: 750), "between blocks")
        XCTAssertFalse(plannerCovers(timeOff, today: off(workday), minute: 480), "before the first block")
        XCTAssertFalse(plannerCovers(timeOff, today: off(workday), minute: 1200), "after the last")
        XCTAssertFalse(plannerCovers(timeOff, today: off([]), minute: 600), "a day without blocks has no time off")
        var leftAlone = timeOff
        leftAlone.outside = .none
        XCTAssertFalse(plannerCovers(leftAlone, today: off(workday), minute: 600), "not covering during time off")
    }

    func testInTimeOffAPassUncoversTheBlock() {
        let pass = morePass(day: day, minute: 600)
        XCTAssertFalse(plannerCovers(timeOff, today: off(workday), minute: 614, pass: pass))
        XCTAssertTrue(plannerCovers(timeOff, today: off(workday), minute: 615, pass: pass))
        XCTAssertTrue(plannerCovers(timeOff, today: off(workday, on: "2026-10-27"), minute: 600, pass: pass), "a pass ends with its day")
    }

    func testInTimeOffUnlockLastsUntilTheBlockEnds() {
        let pass = unlockPass(off(workday), minute: 600)
        XCTAssertEqual(pass.untilMinute, 720, "the end of the current block, not the start of the next")
        XCTAssertFalse(plannerCovers(timeOff, today: off(workday), minute: 719, pass: pass))
        XCTAssertEqual(unlockPass(off(workday), minute: 800).untilMinute, 1080, "in the second block")
        XCTAssertEqual(unlockPass(off([[0, 1440]]), minute: 600).untilMinute, 1440)
    }

    func testInTimeOffTheShutdownAfterThePlanIsTheLimitEveryDay() {
        var plan = timeOff
        plan.delayMinutes = 30
        XCTAssertEqual(planShutdownRule(plan, today: off(workday)), ShutdownRule(when: .limit, delayMinutes: 30), "even on a date with blocks")
        XCTAssertEqual(planShutdownRule(plan, today: off([])), ShutdownRule(when: .limit, delayMinutes: 30))
        XCTAssertEqual(planShutdownRule(plan, today: off([[1200, 1440]])), ShutdownRule(when: .limit, delayMinutes: 30))
        plan.shutdown = .time
        plan.at = 1290
        XCTAssertEqual(planShutdownRule(plan, today: off(workday)), ShutdownRule(when: .time, after: "21:30"), "a set time is a set time")
    }

    func testTwelveBlocksOnADate() {
        func blocks(_ count: Int) -> [[Int]] { (0..<count).map { [$0 * 100, $0 * 100 + 50] } }
        XCTAssertTrue(validAccountPlan(AccountPlan(dates: dated(blocks(12)))))
        XCTAssertFalse(validAccountPlan(AccountPlan(dates: dated(blocks(13)))))
    }

    func testDatesAreCheckedAgainOnTheMac() {
        XCTAssertNil(decode(#"{"dates":[{"day":"2026-12-01","blocks":[[540,720]]}],"shutdown":"limit"}"#), "limit is no longer a choice; plan_end replaces it")
        XCTAssertNil(decode(#"{"dates":[{"day":"2026-12-01","blocks":[[540,720]]}],"shutdown":"last_block"}"#))
        if let bad = decode(#"{"dates":[{"day":"2026-12-01","blocks":[[720,540]]}]}"#) {
            XCTAssertFalse(validAccountPlan(bad), "a backwards block")
        } else { XCTFail("the shape decodes; the check refuses it") }
        if let overlap = decode(#"{"dates":[{"day":"2026-12-01","blocks":[[540,720],[700,800]]}]}"#) {
            XCTAssertFalse(validAccountPlan(overlap), "blocks do not overlap")
        } else { XCTFail("the shape decodes; the check refuses it") }
    }
}
