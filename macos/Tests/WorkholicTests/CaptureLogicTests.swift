import WorkholicCore
import XCTest

final class CaptureLogicTests: XCTestCase {
    private let config = CaptureConfig()

    func testGapDoesNotBackfill() {
        let open = OpenSlice(appKey: "com.apple.Terminal", startWallMs: 1_000, durationMs: 20_000, uptimeMs: 20_000)
        let step = captureStep(
            open: open,
            sample: SampleTick(wallMs: 1_000 + 80_000, uptimeMs: 100_000, attending: true, appKey: "com.apple.Terminal"),
            config: config
        )
        XCTAssertEqual(step, .sealAndStart(appKey: "com.apple.Terminal", wallMs: 81_000, uptimeMs: 100_000))
    }

    func testUptimeDeltaExtendsAndWallSlackDoesNotInventTime() {
        let open = OpenSlice(appKey: "Mail", startWallMs: 0, durationMs: 0, uptimeMs: 1_000)
        let step = captureStep(
            open: open,
            sample: SampleTick(wallMs: 24_000, uptimeMs: 21_000, attending: true, appKey: "Mail"),
            config: config
        )
        XCTAssertEqual(step, .extend(addMs: 20_000))
    }

    func testSleepDoesNotExtendTheOpenSlice() {
        let open = OpenSlice(appKey: "Mail", startWallMs: 0, durationMs: 40_000, uptimeMs: 40_000)
        let step = captureStep(
            open: open,
            sample: SampleTick(wallMs: 90_000, uptimeMs: 40_500, attending: true, appKey: "Mail", brokeContinuity: true),
            config: config
        )
        XCTAssertEqual(step, .sealAndStart(appKey: "Mail", wallMs: 90_000, uptimeMs: 40_500))
    }

    func testIdleSealsWithoutStarting() {
        let open = OpenSlice(appKey: "Mail", startWallMs: 0, durationMs: 20_000, uptimeMs: 20_000)
        let step = captureStep(
            open: open,
            sample: SampleTick(wallMs: 40_000, uptimeMs: 40_000, attending: false, appKey: "Mail"),
            config: config
        )
        XCTAssertEqual(step, .seal)
    }

    func testSealCapStartsTheNextSlice() {
        let open = OpenSlice(appKey: "Mail", startWallMs: 0, durationMs: 290_000, uptimeMs: 290_000)
        let step = captureStep(
            open: open,
            sample: SampleTick(wallMs: 310_000, uptimeMs: 310_000, attending: true, appKey: "Mail"),
            config: config
        )
        XCTAssertEqual(
            step,
            .fillSeal(fillMs: 10_000, restartWallMs: 300_000, restartUptimeMs: 300_000, carryMs: 10_000, appKey: "Mail"),
            "the next slice holds the 10 seconds past the cap"
        )
        let full = OpenSlice(appKey: "Mail", startWallMs: 0, durationMs: 300_000, uptimeMs: 300_000)
        XCTAssertEqual(
            captureStep(open: full, sample: SampleTick(wallMs: 320_000, uptimeMs: 320_000, attending: true, appKey: "Mail"), config: config),
            .fillSeal(fillMs: 0, restartWallMs: 300_000, restartUptimeMs: 300_000, carryMs: 20_000, appKey: "Mail"),
            "a slice exactly at the cap hands the whole gap to the next"
        )
    }

    func testAppChangeGivesTheTimeBetweenSamplesToTheAppLeft() {
        let open = OpenSlice(appKey: "Mail", startWallMs: 0, durationMs: 20_000, uptimeMs: 20_000)
        let step = captureStep(
            open: open,
            sample: SampleTick(wallMs: 41_000, uptimeMs: 40_000, attending: true, appKey: "Safari"),
            config: config
        )
        XCTAssertEqual(step, .fillSeal(fillMs: 20_000, restartWallMs: 40_000, restartUptimeMs: 40_000, carryMs: 0, appKey: "Safari"),
                       "Mail keeps the 20 seconds; Safari starts where Mail ends")
        let atCap = OpenSlice(appKey: "Mail", startWallMs: 0, durationMs: 290_000, uptimeMs: 290_000)
        XCTAssertEqual(
            captureStep(open: atCap, sample: SampleTick(wallMs: 310_000, uptimeMs: 310_000, attending: true, appKey: "Safari"), config: config),
            .fillSeal(fillMs: 10_000, restartWallMs: 300_000, restartUptimeMs: 300_000, carryMs: 10_000, appKey: "Safari"),
            "a slice never passes the seal cap; the rest goes to the next app"
        )
    }

    /// An hour at the computer counts as an hour, slice after slice, however often the app changes and
    /// whether the samples land on the 5-minute cap or a little either side of it. Slices touch end to end.
    func testAnHourAtTheComputerCountsAsAnHour() {
        let jitters: [[Int64]] = [[0], [7, -7], [3, -1, -2], [12, -12, 0, 5, -5]]
        for appsInTurn in [["Mail"], ["Mail", "Safari"], ["Mail", "Mail", "Safari", "Terminal", "Terminal", "Terminal"]] {
            for jitter in jitters {
                var open: OpenSlice?
                var slices: [OpenSlice] = []
                for index in 0...180 {
                    let at = Int64(index) * 20_000 + (index == 0 || index == 180 ? 0 : jitter[index % jitter.count])
                    let sample = SampleTick(wallMs: at, uptimeMs: at, attending: true, appKey: appsInTurn[index % appsInTurn.count])
                    switch captureStep(open: open, sample: sample, config: config) {
                    case .start(let app, let wall, let uptime), .sealAndStart(let app, let wall, let uptime):
                        open.map { slices.append($0) }
                        open = OpenSlice(appKey: app, startWallMs: wall, durationMs: 0, uptimeMs: uptime)
                    case .extend(let add):
                        open?.durationMs += add
                        open?.uptimeMs += add
                    case .fillSeal(let fill, let wall, let uptime, let carry, let app):
                        open?.durationMs += fill
                        open.map { slices.append($0) }
                        open = OpenSlice(appKey: app, startWallMs: wall, durationMs: carry, uptimeMs: uptime + carry)
                    case .seal:
                        open.map { slices.append($0) }
                        open = nil
                    case .hold:
                        break
                    }
                }
                open.map { slices.append($0) }
                let label = "apps \(appsInTurn), jitter \(jitter)"
                XCTAssertEqual(slices.reduce(0) { $0 + $1.durationMs }, 3_600_000, label)
                XCTAssertTrue(slices.allSatisfy { $0.durationMs <= config.sealMs }, label)
                XCTAssertTrue(zip(slices, slices.dropFirst()).allSatisfy { $0.endWallMs == $1.startWallMs }, label)
            }
        }
    }

    func testLockScreenIsNotAttention() {
        XCTAssertFalse(
            attending(
                sample: GateSample(onConsole: true, displayAwake: true, idleMs: 0, bundleId: "com.apple.loginwindow"),
                idleThresholdMs: 120_000
            )
        )
    }

    func testIdlePastTheThresholdIsNotAttention() {
        XCTAssertFalse(
            attending(
                sample: GateSample(onConsole: true, displayAwake: true, idleMs: 120_000, bundleId: "com.apple.Terminal"),
                idleThresholdMs: 120_000
            )
        )
    }

    func testAsleepDisplayIsNotAttention() {
        XCTAssertFalse(
            attending(
                sample: GateSample(onConsole: true, displayAwake: false, idleMs: 10, bundleId: "com.apple.Terminal"),
                idleThresholdMs: 120_000
            )
        )
    }

    func testOddBundleIdBecomesUnattributed() {
        XCTAssertEqual(sanitizedAppKey("has space"), "unattributed")
        XCTAssertEqual(sanitizedAppKey("com.apple.Terminal"), "com.apple.Terminal")
    }
}
