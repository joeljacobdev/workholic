import Foundation

/// The account's plan for the day, the same on every computer. Time blocks on chosen dates. Each date
/// says what its blocks mean: time off, when the day follows the daily limit and the screen is covered
/// inside a block; or time to work, when the screen is covered outside the blocks and only the blocks
/// count. `blocksAre` is the switch new dates take (time off by default). Times are minutes past local
/// midnight on this computer's clock; a block is `[start, end]`.
///
/// The shutdown is one for every computer (`scope` `.all`), or each one's own entry under `each`
/// (`.each`), with the same four fields either way. A plan from before `scope` reads as `.all`.
public struct AccountPlan: Sendable, Equatable, Codable {
    /// A plan saved before this reads as `.off`.
    public enum BlocksAre: String, Sendable, Codable { case off, work }
    public enum Outside: String, Sendable, Codable { case pause, none }
    public enum Shutdown: String, Sendable, Codable {
        case off, time
        /// Follows the day: when the last block ends on a block date, past the limit on any other.
        case planEnd = "plan_end"
    }
    public enum Scope: String, Sendable, Codable { case all, each }

    /// One Mac's own way of shutting down, under `each`.
    public struct MacShutdown: Sendable, Equatable, Codable {
        public var shutdown: Shutdown
        public var at: Int?
        public var delayMinutes: Int
        public var command: String?

        public init(shutdown: Shutdown = .off, at: Int? = nil, delayMinutes: Int = 0, command: String? = nil) {
            self.shutdown = shutdown
            self.at = at
            self.delayMinutes = delayMinutes
            self.command = command
        }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            shutdown = try values.decodeIfPresent(Shutdown.self, forKey: .shutdown) ?? .off
            at = try values.decodeIfPresent(Int.self, forKey: .at)
            delayMinutes = try values.decodeIfPresent(Int.self, forKey: .delayMinutes) ?? 0
            command = try values.decodeIfPresent(String.self, forKey: .command)
        }

        private enum CodingKeys: String, CodingKey {
            case shutdown, at, command
            case delayMinutes = "delay_minutes"
        }
    }

    /// One chosen date, "YYYY-MM-DD", what its blocks mean, its blocks, and when every computer shuts
    /// down that day. Each date keeps its own meaning, so flipping the switch changes no saved date;
    /// one sent without it takes the plan's.
    public struct DatedBlocks: Sendable, Equatable, Codable {
        public var day: String
        public var blocksAre: BlocksAre?
        public var blocks: [[Int]]
        /// Minutes past midnight. That day it replaces this computer's own shutdown, keeping its script.
        public var shutdownAt: Int?

        public init(day: String, blocksAre: BlocksAre? = nil, blocks: [[Int]], shutdownAt: Int? = nil) {
            self.day = day
            self.blocksAre = blocksAre
            self.blocks = blocks
            self.shutdownAt = shutdownAt
        }

        private enum CodingKeys: String, CodingKey {
            case day, blocks
            case blocksAre = "blocks_are"
            case shutdownAt = "shutdown_at"
        }
    }

    /// The switch: what the blocks of a new date mean.
    public var blocksAre: BlocksAre
    /// Soonest first, no date twice.
    public var dates: [DatedBlocks]
    /// During time off (or outside the blocks of work): cover the screen, or leave it alone.
    public var outside: Outside
    public var shutdown: Shutdown
    public var at: Int?
    public var delayMinutes: Int
    public var command: String?
    public var scope: Scope
    public var each: [String: MacShutdown]

    public init(
        blocksAre: BlocksAre = .off, dates: [DatedBlocks] = [],
        outside: Outside = .pause, shutdown: Shutdown = .off, at: Int? = nil, delayMinutes: Int = 0, command: String? = nil,
        scope: Scope = .all, each: [String: MacShutdown] = [:]
    ) {
        self.blocksAre = blocksAre
        self.dates = dates
        self.outside = outside
        self.shutdown = shutdown
        self.at = at
        self.delayMinutes = delayMinutes
        self.command = command
        self.scope = scope
        self.each = each
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        blocksAre = try values.decodeIfPresent(BlocksAre.self, forKey: .blocksAre) ?? .off
        dates = try values.decode([DatedBlocks].self, forKey: .dates)
        outside = try values.decodeIfPresent(Outside.self, forKey: .outside) ?? .pause
        shutdown = try values.decodeIfPresent(Shutdown.self, forKey: .shutdown) ?? .off
        at = try values.decodeIfPresent(Int.self, forKey: .at)
        delayMinutes = try values.decodeIfPresent(Int.self, forKey: .delayMinutes) ?? 0
        command = try values.decodeIfPresent(String.self, forKey: .command)
        scope = try values.decodeIfPresent(Scope.self, forKey: .scope) ?? .all
        each = try values.decodeIfPresent([String: MacShutdown].self, forKey: .each) ?? [:]
    }

    /// How this Mac shuts down: the plan's own way, or its entry, or not at all.
    public func shutdownFor(deviceId: String?) -> MacShutdown {
        guard scope == .each else { return MacShutdown(shutdown: shutdown, at: at, delayMinutes: delayMinutes, command: command) }
        guard let deviceId, let own = each[deviceId] else { return MacShutdown() }
        return own
    }

    private enum CodingKeys: String, CodingKey {
        case dates, outside, shutdown, at, command, scope, each
        case blocksAre = "blocks_are"
        case delayMinutes = "delay_minutes"
    }
}

private let dayMinutes = 24 * 60
/// The server's limit: twelve, so eight blocks of work still fit as the time off around them.
private let maxBlocks = 12

private func validBlocks(_ blocks: [[Int]]) -> Bool {
    guard blocks.count <= maxBlocks else { return false }
    var previousEnd = 0
    for block in blocks {
        guard block.count == 2, block[0] >= previousEnd, block[0] < block[1], block[1] <= dayMinutes else { return false }
        previousEnd = block[1]
    }
    return true
}

private func isDay(_ text: String) -> Bool {
    text.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil
}

/// Checked again on the Mac, whatever the server said. A plan that fails is no plan.
public func validAccountPlan(_ plan: AccountPlan) -> Bool {
    var previous = ""
    for entry in plan.dates {
        guard isDay(entry.day), entry.day > previous, !entry.blocks.isEmpty || entry.shutdownAt != nil, validBlocks(entry.blocks) else { return false }
        if let at = entry.shutdownAt, !(0..<dayMinutes).contains(at) { return false }
        previous = entry.day
    }
    guard validShutdown(plan.shutdownFor(deviceId: nil)) else { return false }
    return plan.each.values.allSatisfy(validShutdown)
}

private func validShutdown(_ own: AccountPlan.MacShutdown) -> Bool {
    switch own.shutdown {
    case .off: break
    case .time:
        guard let at = own.at, (0..<dayMinutes).contains(at) else { return false }
    case .planEnd:
        guard (0...720).contains(own.delayMinutes) else { return false }
    }
    if let command = own.command, !isScriptName(command) { return false }
    return true
}

/// `day` in the plan: its blocks and what they mean. A day that is no block date has no blocks and
/// follows the daily limit.
public func planDay(_ plan: AccountPlan, day: String) -> AccountPlan.DatedBlocks {
    let entry = plan.dates.first { $0.day == day }
    return AccountPlan.DatedBlocks(day: day, blocksAre: entry?.blocksAre ?? plan.blocksAre, blocks: entry?.blocks ?? [], shutdownAt: entry?.shutdownAt)
}

extension AccountPlan.DatedBlocks {
    /// Blocks of time to work, rather than time off.
    public var isWork: Bool { blocksAre == .work }
}

/// The daily limit, its wind-down reminder and its shutdown hold on a date of time off, and on a day
/// without blocks; on a date of work only the blocks count.
public func limitApplies(_ today: AccountPlan.DatedBlocks) -> Bool {
    !today.isWork || today.blocks.isEmpty
}

public func minuteText(_ minute: Int) -> String {
    String(format: "%02d:%02d", minute / 60, minute % 60)
}

/// The plan's shutdown for `deviceId` on `today`, as the rule the shutdown watch keeps. A date's own
/// shutdown time comes first, for every computer, with this one's script. Otherwise "plan_end" is
/// past the limit with its wait, except on a date of work: then the last block's end (ending at
/// midnight shuts down at 23:59). Nil when nothing is due that day.
public func planShutdownRule(_ plan: AccountPlan, today: AccountPlan.DatedBlocks, deviceId: String? = nil) -> ShutdownRule? {
    let own = plan.shutdownFor(deviceId: deviceId)
    if let at = today.shutdownAt {
        return ShutdownRule(when: .time, after: minuteText(at), command: own.command)
    }
    switch own.shutdown {
    case .off:
        return nil
    case .time:
        guard let at = own.at else { return nil }
        return ShutdownRule(when: .time, after: minuteText(at), command: own.command)
    case .planEnd:
        guard today.isWork, let last = today.blocks.last else {
            return ShutdownRule(when: .limit, delayMinutes: own.delayMinutes, command: own.command)
        }
        return ShutdownRule(when: .time, after: minuteText(min(last[1], dayMinutes - 1)), command: own.command)
    }
}

public func inBlock(_ blocks: [[Int]], minute: Int) -> Bool {
    blocks.contains { $0[0] <= minute && minute < $0[1] }
}

/// When the next block starts today, or nil when none is left.
public func nextBlockStart(_ blocks: [[Int]], minute: Int) -> Int? {
    blocks.first { $0[0] > minute }?[0]
}

/// The block `minute` is in, if any.
public func blockAt(_ blocks: [[Int]], minute: Int) -> [Int]? {
    blocks.first { $0[0] <= minute && minute < $0[1] }
}

/// Leave to use the computer while the plan covers it, on one day, until a minute of it.
public struct PlannerPass: Sendable, Equatable, Codable {
    public var day: String
    public var untilMinute: Int

    public init(day: String, untilMinute: Int) {
        self.day = day
        self.untilMinute = untilMinute
    }
}

/// "15 more minutes": that long from now, at most to midnight.
public func morePass(day: String, minute: Int, minutes: Int = 15) -> PlannerPass {
    PlannerPass(day: day, untilMinute: min(minute + minutes, dayMinutes))
}

/// Unlocked with the password: on a date of time off, until the block ends; on a date of work, until
/// the next block starts, or the end of the day.
public func unlockPass(_ today: AccountPlan.DatedBlocks, minute: Int) -> PlannerPass {
    guard today.isWork else {
        return PlannerPass(day: today.day, untilMinute: blockAt(today.blocks, minute: minute)?[1] ?? minute)
    }
    return PlannerPass(day: today.day, untilMinute: nextBlockStart(today.blocks, minute: minute) ?? dayMinutes)
}

/// The screen is covered when set to pause, no pass for this day is still running, and: on a date of
/// time off, inside a block; on a date of work, outside every block. A day without blocks is never
/// covered.
public func plannerCovers(_ plan: AccountPlan, today: AccountPlan.DatedBlocks, minute: Int, pass: PlannerPass? = nil) -> Bool {
    guard plan.outside == .pause, !today.blocks.isEmpty else { return false }
    guard inBlock(today.blocks, minute: minute) != today.isWork else { return false }
    if let pass, pass.day == today.day, minute < pass.untilMinute { return false }
    return true
}

/// Minutes planned for a day with these blocks.
public func plannedMinutes(_ blocks: [[Int]]) -> Int {
    blocks.reduce(0) { $0 + $1[1] - $1[0] }
}

/// The plan a computer keeps when it logs out: everything as it was, with this computer's own
/// shutdown as the one for all. The other computers' entries are no business of one on its own.
public func localPlan(from plan: AccountPlan, deviceId: String?) -> AccountPlan {
    let own = plan.shutdownFor(deviceId: deviceId)
    var local = plan
    local.scope = .all
    local.each = [:]
    local.shutdown = own.shutdown
    local.at = own.at
    local.delayMinutes = own.delayMinutes
    local.command = own.command
    return local
}

/// The most a cover's buttons can be made to wait, so a typo cannot keep Unpause dead for days.
public let longestButtonWaitSeconds = 3600

/// Seconds until the buttons of a cover shown at `shownAt` work, never below zero.
public func waitSecondsLeft(shownAt: Date, waitSeconds: Int, now: Date) -> Int {
    let wait = min(max(waitSeconds, 0), longestButtonWaitSeconds)
    let left = Double(wait) - now.timeIntervalSince(shownAt)
    return left <= 0 ? 0 : Int(left.rounded(.up))
}
