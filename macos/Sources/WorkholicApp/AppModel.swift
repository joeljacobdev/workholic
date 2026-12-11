import Foundation
import WorkholicCore

@MainActor
package final class AppModel {
    package let store: LocalStore
    /// The computer itself: samples, password, power, login, sleep. See `Platform`.
    private let system: any SystemHooks
    private var config = CaptureConfig()
    private var timer: Timer?
    private var syncTimer: Timer?
    /// Asks the account every few seconds whether settings changed elsewhere.
    private var settingsTimer: Timer?
    /// A break push or pull is in flight, so a second one does not race it.
    private var breaksBusy = false
    /// A check for web orders is in flight.
    private var commandsBusy = false
    /// A shutdown from the web is under way; nothing more is asked of the server.
    private var shuttingDown = false
    private var lastSample: MachineSample?
    /// Something that needs the user: a failed login or sync. Nil when all is well.
    private(set) var problem: String?
    private(set) var reminder = ReminderState()
    private(set) var onCall = false
    /// Kept on this computer, so a restart without the server, or logged out, still has the limit.
    private var ceilingMs: Int64? = PlanStore.limitMs() {
        didSet { if ceilingMs != oldValue { PlanStore.saveLimit(ceilingMs) } }
    }
    /// Today's total across every device as the account last merged it, with the day it is for.
    private var synced: (day: String, ms: Int64)? = PlanStore.syncedTotalMs(day: civilDay(Date())).map { (civilDay(Date()), $0) } {
        didSet { PlanStore.saveSyncedTotal(synced?.ms, day: synced?.day ?? "") }
    }

    /// The account's total for the day of `now`, or nil when it has not been heard that day.
    private func syncedTotal(_ now: Date = Date()) -> Int64? {
        guard let synced, synced.day == civilDay(now) else { return nil }
        return synced.ms
    }
    private var plan = BreakPlan.load()
    private var reminderConfig = ReminderConfig()
    private let overlay: any BreakCovering
    private let editor: any BreakEditing
    /// The account's day plan, the same on every Mac, and its version as last heard.
    private var accountPlan = PlanStore.plan()
    private var accountPlanAt = PlanStore.updatedAt()
    /// "15 more minutes" or an unlock, outside the plan's blocks.
    private var plannerPass = PlanStore.pass()
    /// Set while the cover for outside the blocks is up. It shares the pause cover, never at the same time.
    private var planCoverSince: Date?
    private let appWindow: any AppWindowing
    private var countdownTimer: Timer?
    private var covering = false
    /// When the last countdown second ran. A scheduled pause counts down by the wall clock, sleep included.
    private var lastCountdownAt: Date?
    /// Past the daily limit with overtime pauses on, as of the last sample.
    /// The overtime stretch then replaces the every-few-minutes one.
    private var overtimeInCharge = false
    /// When today's limit was crossed, for the past-the-limit pause that comes as it is crossed.
    private var overtimeCrossing = LimitCrossing()
    /// Scheduled entries already shown or skipped, by id, with the civil day they were handled on.
    private var scheduledHandled: [String: String]
    private let pauseOverlay: any PauseCovering
    /// Shared by the break and pause covers, which never show together.
    private let backlight: any Dimming
    /// What the password being asked for in the cover will unlock. Nil when nothing is asked.
    private var pendingUnlock: Unlocked?
    /// A password is being checked; typing meanwhile waits for the answer.
    private var checkingPassword = false
    private static let pauseLocksKey = "pauseNeedsPassword"
    private static let pauseWaitKey = "pauseButtonsWaitSeconds"
    private let power: any KeepingAwake
    /// Keeps the display on while a break covers it, so the break is a dark screen, not a sleeping one.
    private let breakPower: any KeepingAwake
    /// Set while pause mode is on, including a five-minute peek.
    private var pausedSince: Date?
    /// Runs during "Unpause for 5 minutes", then brings the pause cover back.
    private var peekTimer: Timer?
    package var onChange: (() -> Void)?
    /// Today's scheduled shutdown from the plan, as of the last tick. A change re-arms the watch.
    private var shutdownRule: ShutdownRule?
    /// Where today's scheduled shutdown stands. Only the done day outlives a restart.
    private var shutdownWatch = ShutdownWatch(doneDay: LocalMachine.defaults.string(forKey: AppModel.shutdownDoneKey))
    private let shutdownWarning: any ShutdownWarningShowing
    /// Settings on this computer while logged out. Nil where the system has none (Linux, for now).
    private let localSettings: (any LocalSettingsShowing)?
    /// When today's limit was crossed, for a shutdown set to come a delay after it.
    private var limitCrossing = LimitCrossing()
    /// The command's last run. `time` is nil when it failed or printed no time.
    private var shutdownCommandRan: (at: Date, command: String, time: Date?)?
    private var shutdownCommandBusy = false
    /// The menu's line about the scheduled shutdown. Nil when there is no schedule.
    private var shutdownNote: String?

    private let defaults = LocalMachine.defaults

    /// Break edits made while signed in that the account has not stored yet.
    private static let breaksDirtyKey = "breakPlanDirty"
    /// The account's `updated_at_ms` for the break settings this Mac last stored or adopted.
    private static let breaksSyncedAtKey = "breakPlanSyncedAt"
    /// When this Mac's unsent break edit was made, to compare with an edit made elsewhere.
    private static let breaksEditedAtKey = "breakPlanEditedAt"
    /// The order and settings check: every minute, or every five while someone is at this Mac.
    private static let checkEverySeconds: TimeInterval = 60
    private static let attendedCheckEverySeconds: TimeInterval = 300
    /// Opening the menu twice in a row checks once.
    private static let checkAtMostEverySeconds: TimeInterval = 15
    /// When the last check went out, so the timer and the menu do not repeat one too soon.
    private var lastCheckAt: Date?
    /// Whether someone was at this Mac on the last tick.
    private var attendingNow = false
    private static let scheduledHandledKey = "scheduledHandled"
    private static let shutdownDoneKey = "scheduledShutdownDoneDay"

    package init(store: LocalStore, platform: Platform) {
        self.store = store
        system = platform.system
        overlay = platform.breakCover
        editor = platform.breakEditor
        appWindow = platform.window
        pauseOverlay = platform.pauseCover
        backlight = platform.dimming
        power = platform.power
        breakPower = platform.breakPower
        shutdownWarning = platform.shutdownWarning
        localSettings = platform.localSettings
        scheduledHandled = LocalMachine.defaults.dictionary(forKey: Self.scheduledHandledKey) as? [String: String] ?? [:]
        reminderConfig.breakAfterMs = plan.breakAfterMs
        editor.onSave = { [weak self] saved in self?.replacePlan(saved) }
        overlay.onSkip = { [weak self] in self?.skipActiveBreak() }
        overlay.onSnooze = { [weak self] in self?.snoozeActiveBreak() }
        pauseOverlay.onUnpause = { [weak self] in
            guard let self else { return }
            self.unlock(then: self.planCovering ? .planUnlock : .unpause)
        }
        pauseOverlay.onPeek = { [weak self] in
            guard let self else { return }
            if self.planCovering { self.planMore() } else { self.unlock(then: .peek) }
        }
        pauseOverlay.onPassword = { [weak self] secret in self?.checkPassword(secret) }
        pauseOverlay.onCancelPassword = { [weak self] in
            self?.pendingUnlock = nil
            self?.pauseOverlay.endPasswordPrompt()
        }
        backlight.restoreAfterCrash()
        PlanStore.dropOldKeys()
        shutdownRule = todayShutdownRule(now: Date())
        appWindow.onRequest = { [weak self] request in self?.handle(request) }
        localSettings?.onSave = { [weak self] values in self?.saveLocal(values) }
        localSettings?.onBreakSettings = { [weak self] in self?.editBreaks() }
        shutdownWarning.onCancel = { [weak self] in
            self?.putBackCoverAfterWarning()
            self?.noteShutdown("Scheduled shutdown cancelled for today.")
        }
        shutdownWarning.onShutDown = { [weak self] in self?.runScheduledShutdown() }
        store.setBootId(system.bootId())
        store.closeOpenAtLaunch()
        system.watchSleep(
            willSleep: { [weak self] in self?.willSleep() },
            didWake: { [weak self] in self?.didWake() }
        )
    }

    package func start() {
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        syncTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleSync() }
        }
        settingsTimer = Timer.scheduledTimer(withTimeInterval: Self.checkEverySeconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIfDue() }
        }
        scheduleSync()
    }

    package func stop() {
        timer?.invalidate()
        syncTimer?.invalidate()
        settingsTimer?.invalidate()
        countdownTimer?.invalidate()
        peekTimer?.invalidate()
        overlay.hide()
        pauseOverlay.hide()
        power.release()
        breakPower.release()
        store.seal()
        onChange?()
    }

    package var signedIn: Bool { TokenStore.get("session") != nil }

    /// Short text beside the menu bar icon. Nil shows the icon alone.
    package var statusBadge: String? {
        if isPaused { return "Paused" }
        if covering { return "Break" }
        if planCovering { return today(Date()).isWork ? "Off plan" : "Time off" }
        return nil
    }

    /// Today's looking, across every device: the account's last merge, or this computer if it is ahead.
    /// It counts against the daily limit, or on a date of work, the time its blocks add up to.
    package func todayUsage(now: Date = Date()) -> (usedMs: Int64, ceilingMs: Int64?) {
        let range = dayRange(now)
        let local = store.attendedMs(dayStart: range.start, dayEnd: range.end)
        let day = today(now)
        let ceiling = limitApplies(day) ? ceilingMs : Int64(plannedMinutes(day.blocks)) * 60_000
        return (max(syncedTotal(now) ?? 0, local), ceiling)
    }

    /// Today in the plan on this computer's calendar: its blocks, none when it is no block date, and what they mean.
    private func today(_ now: Date) -> AccountPlan.DatedBlocks {
        planDay(accountPlan, day: civilDay(now))
    }

    private func todayShutdownRule(now: Date) -> ShutdownRule? {
        planShutdownRule(accountPlan, today: today(now), deviceId: deviceId)
    }

    private func minuteOfDay(_ now: Date) -> Int {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: now)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    /// How much of today's budget is used, for the menu bar gauge. Nil when no budget is set.
    package var usageFraction: Double? {
        let usage = todayUsage()
        guard let ceiling = usage.ceilingMs else { return nil }
        guard ceiling > 0 else { return usage.usedMs > 0 ? 1 : 0 }
        return Double(usage.usedMs) / Double(ceiling)
    }

    /// Chose to use the app on this computer alone, by the login box's button or by logging out, so
    /// it is not asked to log in at launch. Logging in clears it.
    package var usesHereOnly: Bool { defaults.bool(forKey: Self.usesHereOnlyKey) }
    private static let usesHereOnlyKey = "usesHereOnly"

    /// Logs in, then runs `then` once this Mac is enrolled. Cancelling skips it. Using it on this
    /// computer alone opens its own Settings where it has them.
    package func promptLogin(then: (() -> Void)? = nil) {
        system.askLogin(username: defaults.string(forKey: "username") ?? "", done: { [weak self] typed, secret in
            guard let self else { return }
            let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, secret.count >= 8 else {
                self.problem = "Need a username and a password of at least 8 characters."
                self.onChange?()
                return
            }
            self.defaults.set(name, forKey: "username")
            Task {
                await self.login(username: name, password: secret)
                if self.signedIn { then?() }
            }
        }, useHere: { [weak self] in
            guard let self else { return }
            self.defaults.set(true, forKey: Self.usesHereOnlyKey)
            self.problem = nil
            self.onChange?()
            // Only where there is a Settings of its own: elsewhere Settings would ask to log in again.
            if self.localSettings != nil { self.openWindow(tab: "settings") }
        })
    }

    package func logout() {
        let tokens = ["session", "device"].compactMap { TokenStore.get($0) }
        if !tokens.isEmpty {
            let api = ApiClient(baseURL: ApiOrigin.baseURL)
            Task.detached { for token in tokens { try? await api.logout(token: token) } }
        }
        TokenStore.delete("session")
        TokenStore.delete("device")
        defaults.removeObject(forKey: Self.breaksDirtyKey)
        defaults.removeObject(forKey: Self.breaksSyncedAtKey)
        defaults.removeObject(forKey: Self.breaksEditedAtKey)
        // The computer carries on alone with the plan and limit it had, this computer's own shutdown
        // as the one for all. The next login fetches the account's plan, which replaces this one.
        accountPlan = localPlan(from: accountPlan, deviceId: deviceId)
        PlanStore.saveLocal(accountPlan)
        accountPlanAt = nil
        defaults.set(true, forKey: Self.usesHereOnlyKey)
        // Logged out only this computer counts.
        synced = nil
        problem = nil
        appWindow.close()
        onChange?()
    }

    /// The dashboard or settings window. Logged out, Settings is this computer's own window where it has
    /// one, and the dashboard, the account's view of every device, asks for a login first.
    package func openWindow(tab: String) {
        // It would open behind the cover and put the app back in the Dock, where it cannot cover full-screen apps.
        guard !coverIsUp else { return }
        if !signedIn, tab == "settings", let localSettings {
            localSettings.show(localValues)
            return
        }
        guard let token = TokenStore.get("session") else {
            promptLogin { [weak self] in self?.openWindow(tab: tab) }
            return
        }
        appWindow.show(tab: tab, token: token, state: macState)
        checkSoon()
    }

    private var localValues: LocalSettingsValues {
        LocalSettingsValues(
            limitMs: ceilingMs,
            shutdown: accountPlan.shutdownFor(deviceId: deviceId),
            pauseLocks: pauseLocks,
            pauseWaitSeconds: pauseWaitSeconds,
            openAtLogin: system.openAtLogin
        )
    }

    /// Logged out, the plan and limit are this computer's own. A changed shutdown arms anew on the next
    /// tick, so a time already past does not shut down today. Returns why it was not saved, or nil.
    private func saveLocal(_ values: LocalSettingsValues) -> String? {
        guard !signedIn else { return "Logged in, these are set in your account's Settings." }
        var next = accountPlan
        next.scope = .all
        next.each = [:]
        next.shutdown = values.shutdown.shutdown
        next.at = values.shutdown.at
        next.delayMinutes = values.shutdown.delayMinutes
        next.command = values.shutdown.command
        guard validAccountPlan(next) else { return "These shutdown settings do not read. Check the time and the script name." }
        accountPlan = next
        PlanStore.saveLocal(next)
        ceilingMs = values.limitMs
        defaults.set(values.pauseLocks, forKey: Self.pauseLocksKey)
        pauseWaitSeconds = values.pauseWaitSeconds
        if values.openAtLogin != system.openAtLogin { system.setOpenAtLogin(values.openAtLogin) }
        tick()
        return nil
    }

    /// What the page's "This Mac" panel shows. These settings live on this Mac, not in the account.
    private var macState: [String: Any] {
        [
            "version": system.version,
            "openAtLogin": system.openAtLogin,
            "openAtLoginNeedsApproval": system.openAtLoginNeedsApproval,
            "pauseLocks": pauseLocks,
            "pauseWait": pauseWaitSeconds,
            "deviceId": deviceId,
        ]
    }

    private func handle(_ request: WindowRequest) {
        switch request {
        case .openAtLogin(let on):
            system.setOpenAtLogin(on)
        case .logOut:
            logout()
            return
        case .saved:
            pullSettingsNow()
        case .pauseLocks(let on):
            setPauseLocks(on)
        case .pauseWait(let seconds):
            pauseWaitSeconds = seconds
        }
        appWindow.update(state: macState)
    }

    /// The pause cover asks for the password before unpausing. Set from the Settings window, or the Linux menu.
    package func setPauseLocks(_ on: Bool) {
        defaults.set(on, forKey: Self.pauseLocksKey)
        onChange?()
    }

    /// What the menu says before its commands: today's looking, the next break, and a problem if there is one.
    /// Upload bookkeeping stays out of it: the count already includes time not yet uploaded.
    package func menuLines() -> [String] {
        var lines: [String] = []
        let usage = todayUsage()
        if !limitApplies(today(Date())) {
            lines.append("Today: \(formatDuration(usage.usedMs)) of \(formatDuration(usage.ceilingMs ?? 0)) planned")
            lines.append(planLine(now: Date()))
        } else if let ceiling = usage.ceilingMs {
            var line = "Today: \(formatDuration(usage.usedMs)) of \(formatDuration(ceiling))"
            if usage.usedMs > ceiling { line += ", \(formatDuration(usage.usedMs - ceiling)) over" }
            lines.append(line)
        } else {
            lines.append("Today: \(formatDuration(usage.usedMs))")
        }
        if let line = timeOffLine(now: Date()) { lines.append(line) }
        if let line = breakLine() { lines.append(line) }
        if let shutdownNote { lines.append(shutdownNote) }
        if !signedIn {
            lines.append("Not logged in. Time stays on this \(LocalMachine.word).")
        } else if let problem {
            lines.append(problem)
        }
        return lines
    }

    private func breakLine() -> String? {
        if isPaused {
            return pauseCovering ? "Paused. Not counted, and this \(LocalMachine.word) stays awake." : "Unpaused for 5 minutes."
        }
        // The past-the-limit pause is part of the day plan, so it holds with breaks off.
        guard plan.enabled || overtimeInCharge else { return "Breaks are off." }
        if let active = reminder.activeBreak {
            return active.paused ? "Break waits until the call ends." : "On a break."
        }
        if reminder.snoozed != nil { return "Break back in under 5 minutes." }
        if onCall && (reminder.heldBreak || reminder.extraDue != nil) { return "Break waits until the call ends." }
        if reminder.extraDue != nil { return "Break coming up." }
        if overtimeInCharge {
            return "Past the limit. Next break in \(within(plan.overtimeAfterMs - reminder.overtimeMs))."
        }
        if plan.recurringEnabled, plan.upcoming != nil {
            return "Next break in \(within(plan.everyMs - reminder.stretchMs))."
        }
        return nil
    }

    private func within(_ ms: Int64) -> String {
        ms < 60_000 ? "less than a minute" : formatDuration(ms)
    }

    /// Where today's plan stands: in a block, between them, or done.
    private func planLine(now: Date) -> String {
        let blocks = today(now).blocks
        let minute = minuteOfDay(now)
        if let block = blockAt(blocks, minute: minute) {
            return "In a block until \(minuteText(block[1]))."
        }
        let next = nextBlockStart(blocks, minute: minute)
        if let pass = plannerPass, pass.day == civilDay(now), minute < pass.untilMinute {
            return "Outside your plan, unlocked until \(minuteText(min(pass.untilMinute, 1439)))."
        }
        if let next { return "Next block at \(minuteText(next))." }
        return blocks.isEmpty ? "No blocks planned today." : "Today's blocks are done."
    }

    /// On a date of time off, its time off: now, or the next one. Nil when none is left today.
    private func timeOffLine(now: Date) -> String? {
        let day = today(now)
        guard !day.isWork else { return nil }
        let blocks = day.blocks
        let minute = minuteOfDay(now)
        if let block = blockAt(blocks, minute: minute) {
            if let pass = plannerPass, pass.day == civilDay(now), minute < pass.untilMinute {
                return "Time off until \(minuteText(block[1])), unlocked until \(minuteText(min(pass.untilMinute, 1439)))."
            }
            return "Time off until \(minuteText(block[1]))."
        }
        return nextBlockStart(blocks, minute: minute).map { "Time off at \(minuteText($0))." }
    }

    /// The plan's cover. On a date of time off its plain button unlocks with the password until the
    /// block ends; on a date of work, until the next block.
    private func planFace(now: Date) -> CoverFace {
        let day = today(now)
        if !day.isWork {
            let end = blockAt(day.blocks, minute: minuteOfDay(now)).map { min($0[1], 1439) } ?? 1439
            return CoverFace(
                title: "Time off",
                note: "Time off until \(minuteText(end)). This time is not counted.",
                elapsed: "Covered for",
                peek: "15 more minutes",
                unpause: "Unlock until \(minuteText(end))"
            )
        }
        let next = nextBlockStart(day.blocks, minute: minuteOfDay(now))
        return CoverFace(
            title: "Outside your plan",
            note: next.map { "Next block at \(minuteText($0)). This time is not counted." }
                ?? "Today's blocks are done. This time is not counted.",
            elapsed: "Covered for",
            peek: "15 more minutes",
            unpause: next.map { "Unlock until \(minuteText($0))" } ?? "Unlock for today"
        )
    }

    /// The plan's cover is on the screen.
    private var planCovering: Bool { planCoverSince != nil }

    /// Raised inside a block of time off (or outside the blocks of work), lowered after it or with a pass.
    /// A break, a call, or a pause of one's own comes first; the cover waits for them. It does not keep
    /// the computer awake or lock the keyboard.
    private func checkPlanCover(now: Date) {
        let covers = plannerCovers(accountPlan, today: today(now), minute: minuteOfDay(now), pass: plannerPass)
        if !covers {
            lowerPlanCover()
            return
        }
        guard !planCovering, !covering, !onCall, !isPaused, !shuttingDown, !shutdownWarning.isVisible else { return }
        store.seal()
        planCoverSince = now
        fitActivationPolicy()
        pauseOverlay.show(since: now, locked: false, face: planFace(now: now))
    }

    private func lowerPlanCover() {
        guard planCovering else { return }
        planCoverSince = nil
        pendingUnlock = nil
        pauseOverlay.hide()
        fitActivationPolicy()
    }

    private func grantPass(_ pass: PlannerPass) {
        plannerPass = pass
        PlanStore.savePass(pass)
        lowerPlanCover()
        tick()
    }

    /// "15 more minutes" outside the blocks. No password: it is short and comes back on its own.
    private func planMore() {
        let now = Date()
        grantPass(morePass(day: civilDay(now), minute: minuteOfDay(now)))
    }

    package func editBreaks() {
        editor.show(plan: plan)
    }

    package var breaksEnabled: Bool { plan.enabled }

    package func skipActiveBreak() {
        guard reminder.activeBreak != nil else { return }
        reminder = skipBreak(state: reminder)
        endBreak()
        onChange?()
    }

    /// "5 more minutes" on an automatic pause. It comes back with the time it had left.
    package func snoozeActiveBreak() {
        let (next, held) = snoozeBreak(state: reminder)
        guard held != nil else { return }
        reminder = next
        endBreak()
        onChange?()
    }

    package var canTakeBreak: Bool { reminder.activeBreak == nil && !pauseCovering && !planCovering }

    /// A pause started from the menu bar. It covers the screen like any other and cannot be put off.
    package func takeBreak(minutes: Int) {
        guard canTakeBreak else { return }
        let (next, notices) = beginManualBreak(
            state: reminder,
            message: "Break. Step away from the screen.",
            durationMs: Int64(minutes) * 60_000
        )
        reminder = next
        deliver(notices)
        onChange?()
    }

    package var isPaused: Bool { pausedSince != nil }

    /// The pause cover is locked with this computer's password. Set from the Settings window.
    package var pauseLocks: Bool { defaults.bool(forKey: Self.pauseLocksKey) }

    /// A locked pause cover is up, so quitting the app must not take it down. Nor the shutdown warning:
    /// quitting would be a way around its password.
    package var blocksQuit: Bool { (pauseCovering && pauseLocks) || shutdownWarning.isVisible }

    /// How long the Pause screen's buttons stay greyed after it goes up. Set on this computer; 30 seconds unless changed.
    package var pauseWaitSeconds: Int {
        get { (defaults.object(forKey: Self.pauseWaitKey) as? NSNumber)?.intValue ?? 30 }
        set { defaults.set(min(max(newValue, 0), longestButtonWaitSeconds), forKey: Self.pauseWaitKey) }
    }

    /// A break or the pause cover is on the screen. Hiding the app would take it down and leave only the dimmed backlight.
    package var coverIsUp: Bool { covering || pauseCovering || planCovering || shutdownWarning.isVisible }

    enum Unlocked: Sendable { case unpause, peek, planUnlock }

    private func proceed(_ next: Unlocked) {
        switch next {
        case .unpause: unpause()
        case .peek: peek()
        case .planUnlock:
            let now = Date()
            grantPass(unlockPass(today(now), minute: minuteOfDay(now)))
        }
    }

    /// Asks for the computer's password, in the cover, before leaving a locked pause, and always before
    /// unlocking outside the plan. A computer with no account to check against does not lock anyone out.
    /// The field is on every display, so a click on another display's button just moves the typing there.
    private func unlock(then next: Unlocked) {
        guard pauseLocks || next == .planUnlock else { return proceed(next) }
        guard system.canCheckPassword() else { return proceed(next) }
        pendingUnlock = next
        let word = LocalMachine.word
        let during = today(Date()).isWork ? "outside your plan" : "during time off"
        let caption = next == .planUnlock ? "Enter your \(word) password to use it \(during)" : "Enter your \(word) password to unlock"
        pauseOverlay.askPassword(caption: caption)
    }

    private func checkPassword(_ secret: String) {
        guard let next = pendingUnlock, !checkingPassword else { return }
        checkingPassword = true
        Task { @MainActor [weak self] in
            let ok = await self?.system.checkPassword(secret) ?? false
            guard let self else { return }
            self.checkingPassword = false
            // The ask may have been cancelled, or the cover lowered (at a block's start, say), while checking.
            guard self.pendingUnlock == next, self.pauseOverlay.isAskingPassword else { return }
            guard ok else { return self.pauseOverlay.passwordWrong() }
            self.pendingUnlock = nil
            self.pauseOverlay.endPasswordPrompt()
            self.proceed(next)
        }
    }

    /// The pause cover is up: pause mode is on and this is not a five-minute peek.
    private var pauseCovering: Bool { pausedSince != nil && peekTimer == nil }

    /// Away while an agent works: the Mac stays awake, the screen is covered, and nothing counts.
    package func pause() {
        guard pausedSince == nil else { return }
        // A pause of one's own takes the cover over; the plan's comes back after the unpause if still due.
        lowerPlanCover()
        pausedSince = Date()
        power.hold(reason: "Workholic is paused while you are away.")
        coverForPause()
    }

    /// Five minutes of normal use. Time counts again until the cover comes back.
    package func peek() {
        guard pausedSince != nil, peekTimer == nil else { return }
        pauseOverlay.hide()
        fitActivationPolicy()
        peekTimer = Timer.scheduledTimer(withTimeInterval: 5 * 60, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.peekTimer = nil
                self?.coverForPause()
            }
        }
        onChange?()
    }

    package func unpause() {
        guard pausedSince != nil else { return }
        pausedSince = nil
        peekTimer?.invalidate()
        peekTimer = nil
        pauseOverlay.hide()
        power.release()
        fitActivationPolicy()
        tick()
    }

    /// A pause visible when the cover goes up counts as taken: the user is stepping away anyway.
    private func coverForPause() {
        guard let since = pausedSince else { return }
        store.seal()
        if reminder.activeBreak != nil {
            reminder = skipBreak(state: reminder)
            endBreak()
        }
        // pauseCovering is already true here, so this steps out of the Dock before the cover goes up.
        fitActivationPolicy()
        // Under the shutdown warning the pause waits; "Keep working" puts it back.
        if !shutdownWarning.isVisible {
            pauseOverlay.show(since: since, locked: pauseLocks, face: nil, waitSeconds: pauseWaitSeconds)
        }
        onChange?()
    }

    /// The pause or plan cover goes back up after the shutdown warning that stood over it is gone.
    private func putBackCoverAfterWarning() {
        if pauseCovering {
            coverForPause()
        } else if let since = planCoverSince {
            pauseOverlay.show(since: since, locked: false, face: planFace(now: Date()))
        }
        fitActivationPolicy()
    }

    package func toggleBreaks() {
        var next = plan
        next.enabled.toggle()
        replacePlan(next)
    }

    /// A local edit. Signed in, it goes to the account right away; signed out, it stays on this Mac.
    package func replacePlan(_ saved: BreakPlan) {
        applyPlan(saved)
        if signedIn {
            defaults.set(true, forKey: Self.breaksDirtyKey)
            defaults.set(NSNumber(value: Int64(Date().timeIntervalSince1970 * 1000)), forKey: Self.breaksEditedAtKey)
            pullSettingsNow()
        }
    }

    /// A break edit to push, or one saved in the window to take, goes at once.
    private func pullSettingsNow() {
        Task { await self.pullSettings() }
    }

    /// Every minute when nobody is at this Mac, such as one left running an agent, so a shutdown
    /// from the web lands quickly. Every five minutes while someone is: they can shut it down themselves.
    private func checkIfDue() {
        let every = attendingNow ? Self.attendedCheckEverySeconds : Self.checkEverySeconds
        // A few seconds early is fine: the timer and the last check never line up exactly.
        if let last = lastCheckAt, Date().timeIntervalSince(last) < every - 5 { return }
        checkIn()
    }

    /// Opening the menu or a window, or waking, checks at once instead of waiting for the timer.
    package func checkSoon() {
        if let last = lastCheckAt, Date().timeIntervalSince(last) < Self.checkAtMostEverySeconds { return }
        checkIn()
    }

    private func checkIn() {
        lastCheckAt = Date()
        Task {
            if await !self.checkCommands() { await self.pullSettings() }
        }
    }

    /// Orders from the web for this Mac, read with its device token, so only this Mac's own.
    /// Each is acknowledged before it runs: a restart cannot run it twice, and one cancelled
    /// in the meantime comes back with `go` false and is dropped.
    /// The same answer carries the settings check. False when it did not, so they still need asking.
    private func checkCommands() async -> Bool {
        guard !commandsBusy, !shuttingDown else { return true }
        guard let device = TokenStore.get("device") else { return false }
        commandsBusy = true
        defer { commandsBusy = false }
        let api = ApiClient(baseURL: ApiOrigin.baseURL)
        // A failed check is retried with the next one. It never signs out: that is the session's job.
        let pending: CommandsResponse
        do {
            pending = try await api.commands(deviceToken: device, deviceId: deviceId, planAt: accountPlanAt)
        } catch {
            adoptOwnDeviceId(error)
            return true
        }
        if let at = pending.dayPlanUpdatedAtMs, let sent = pending.dayPlan {
            adoptPlan(sent.flatMap { validAccountPlan($0) ? $0 : nil } ?? AccountPlan(), at: at)
        }
        for command in pending.commands where command.kind == "shutdown" {
            guard let ack = try? await api.ackCommand(
                deviceToken: device, deviceId: deviceId, commandId: command.commandId, result: "delivered"
            ), ack.go else { continue }
            shutDown(api: api, deviceToken: device, commandId: command.commandId)
            return true
        }
        guard let settings = pending.settings else { return false }
        await adoptSettings(
            idleThresholdMs: settings.idleThresholdMs,
            limitMs: settings.limitMs,
            breaksUpdatedAtMs: settings.breaksUpdatedAtMs,
            api: api
        )
        return true
    }

    /// A plan that fails the Mac's own checks counts as none: a limit, no blocks, no shutdown.
    private func adoptPlan(_ next: AccountPlan, at: Int64) {
        accountPlanAt = at
        PlanStore.save(next, updatedAt: at)
        guard next != accountPlan else { return }
        accountPlan = next
        tick()
    }

    /// Clears everything of Workholic's that would stand in the way: the covers, the locked pause's
    /// kiosk mode that blocks shutting down, and the quit guard. Then asks the system to shut down.
    private func shutDown(api: ApiClient, deviceToken: String, commandId: String) {
        guard let refused = clearAndShutDown() else { return }
        let deviceId = deviceId
        Task {
            _ = try? await api.ackCommand(
                deviceToken: deviceToken, deviceId: deviceId, commandId: commandId, result: "failed:\(refused.code)"
            )
        }
    }

    /// Nil when the system took the request. On a refusal Workholic carries on as before.
    private func clearAndShutDown() -> ShutdownRefused? {
        shuttingDown = true
        if reminder.activeBreak != nil {
            reminder = skipBreak(state: reminder)
        }
        endBreak()
        pausedSince = nil
        planCoverSince = nil
        peekTimer?.invalidate()
        peekTimer = nil
        pauseOverlay.hide()
        power.release()
        system.endKioskMode()
        store.seal()
        onChange?()
        let refused = system.requestShutdown()
        if refused != nil { shuttingDown = false }
        return refused
    }

    /// The settings check on its own: one small request for the limit and when breaks last changed.
    /// For a break edit, and for a server whose order check does not carry it.
    private func pullSettings() async {
        guard let session = TokenStore.get("session") else { return }
        let api = ApiClient(baseURL: ApiOrigin.baseURL)
        do {
            let settings = try await api.settings(token: session)
            await adoptSettings(
                idleThresholdMs: settings.idleThresholdMs,
                limitMs: settings.limitMs,
                breaksUpdatedAtMs: settings.breaksUpdatedAtMs,
                api: api
            )
        } catch {
            if ApiError.isSignedOut(error) { logout() }
            // Anything else is a missed check. The next one tries again.
        }
    }

    /// Breaks are fetched or pushed only when one side moved. Readings still upload on the slower sync.
    private func adoptSettings(idleThresholdMs: Int64, limitMs: Int64?, breaksUpdatedAtMs: Int64?, api: ApiClient) async {
        guard let session = TokenStore.get("session") else { return }
        config.idleThresholdMs = idleThresholdMs
        // An older server sends neither field; then the limit waits for the full sync.
        if let breaksAt = breaksUpdatedAtMs {
            ceilingMs = limitMs
            if defaults.bool(forKey: Self.breaksDirtyKey) || breaksAt != syncedBreaksAt {
                do {
                    try await syncBreaks(api: api, session: session)
                } catch {
                    if ApiError.isSignedOut(error) { logout() }
                    return
                }
            }
        }
        onChange?()
    }

    private var syncedBreaksAt: Int64 {
        (defaults.object(forKey: Self.breaksSyncedAtKey) as? NSNumber)?.int64Value ?? 0
    }

    private func applyPlan(_ next: BreakPlan) {
        plan = next
        plan.save()
        reminderConfig.breakAfterMs = plan.breakAfterMs
        if !plan.enabled {
            reminder.activeBreak = nil
            reminder.heldBreak = false
            reminder.breakNotified = false
            reminder.stretchMs = 0
            endBreak()
        }
        if let waiting = reminder.extraDue {
            if waiting.kind == .overtime, plan.overtimeDue == nil { reminder.extraDue = nil }
        }
        if plan.overtimeAfterMs == 0 {
            reminder.overtimeMs = 0
        }
        if let held = reminder.snoozed {
            let kept: Bool
            switch held.kind {
            case .recurring: kept = plan.due != nil
            case .overtime: kept = plan.overtimeDue != nil
            case .scheduled: kept = plan.scheduledEntries.contains { $0.id == held.scheduleId }
            case .manual: kept = true
            }
            if !kept {
                reminder.snoozed = nil
                reminder.snoozeLeftMs = 0
                if held.kind == .recurring {
                    reminder.breakNotified = false
                    reminder.stretchMs = 0
                }
            }
        }
        onChange?()
    }

    /// The latest edit wins. An unsent edit here goes up unless the account changed after it was made;
    /// then the account's newer copy replaces it. With no edit here, a changed account copy is adopted.
    private func syncBreaks(api: ApiClient, session: String) async throws {
        guard !breaksBusy else { return }
        breaksBusy = true
        defer { breaksBusy = false }
        let remote = try await api.breaks(token: session)
        let remoteAt = remote.updatedAtMs ?? 0
        let syncedAt = syncedBreaksAt
        let editedAt = (defaults.object(forKey: Self.breaksEditedAtKey) as? NSNumber)?.int64Value ?? 0
        let dirty = defaults.bool(forKey: Self.breaksDirtyKey)
        let remoteIsNewer = remoteAt > syncedAt && remoteAt > editedAt
        if remoteAt == 0 || (dirty && !remoteIsNewer) {
            let saved = try await api.saveBreaks(sessionToken: session, settings: plan.payload)
            defaults.set(NSNumber(value: saved.updatedAtMs ?? 0), forKey: Self.breaksSyncedAtKey)
        } else if remoteAt > syncedAt {
            applyPlan(plan.adopting(remote))
            defaults.set(NSNumber(value: remoteAt), forKey: Self.breaksSyncedAtKey)
        }
        // Another edit made while this one was in flight stays marked for the next check.
        if ((defaults.object(forKey: Self.breaksEditedAtKey) as? NSNumber)?.int64Value ?? 0) == editedAt {
            defaults.set(false, forKey: Self.breaksDirtyKey)
        }
    }

    private var deviceId: String {
        if let existing = defaults.string(forKey: "deviceId") { return existing }
        let created = UUID().uuidString.lowercased()
        defaults.set(created, forKey: "deviceId")
        return created
    }

    /// The device token outlives a lost id: the id the server names for the token is this computer's.
    private func adoptOwnDeviceId(_ error: Error) {
        guard let own = ApiError.ownDeviceId(error) else { return }
        defaults.set(own, forKey: "deviceId")
    }

    private func willSleep() {
        store.seal()
        let (next, notices) = reminderStep(
            state: reminder,
            tick: ReminderTick(slept: true, onCall: onCall || pauseCovering || planCovering, displayAwake: false, dueBreak: plan.due),
            config: reminderConfig
        )
        reminder = next
        deliver(notices)
        onChange?()
    }

    private func didWake() {
        tick()
        checkSoon()
    }

    private func tick() {
        let sample = system.sample()
        let previous = lastSample
        lastSample = sample
        let broke = previous.map { sample.uptimeMs + 2_000 < $0.uptimeMs } ?? false
        let gap = previous.map { max(0, sample.uptimeMs - $0.uptimeMs) } ?? 0
        let isAttending = attending(
            sample: GateSample(
                onConsole: sample.onConsole,
                displayAwake: sample.displayAwake,
                idleMs: sample.idleMs,
                bundleId: sample.bundleId,
                covered: covering || pauseCovering || planCovering
            ),
            idleThresholdMs: config.idleThresholdMs
        )
        attendingNow = isAttending
        let step = captureStep(
            open: store.open,
            sample: SampleTick(
                wallMs: sample.wallMs,
                uptimeMs: sample.uptimeMs,
                attending: isAttending,
                appKey: sanitizedAppKey(sample.bundleId),
                brokeContinuity: broke
            ),
            config: config
        )
        store.apply(step: step, displayName: sample.displayName, idleMs: sample.idleMs)
        onCall = system.callInProgress()
        let now = Date()
        let over = overLimit(now: now)
        // Past the limit, the overtime stretch replaces the every-few-minutes one.
        overtimeInCharge = over && plan.overtimeAfterMs > 0
        // The first past-the-limit pause comes as the limit is crossed, the rest every few minutes after.
        // Signed in, the total is not known until the first sync, and a low local count is not "under".
        if !signedIn || syncedTotal(now) != nil {
            let crossing = limitCrossingStep(overtimeCrossing, day: civilDay(now), over: over, now: now)
            if crossing.crossedAt != nil, overtimeCrossing.crossedAt == nil, reminder.extraDue == nil, let due = plan.overtimeDue {
                reminder.extraDue = due
            }
            overtimeCrossing = crossing
        }
        var stepConfig = reminderConfig
        if overtimeInCharge { stepConfig.breakAfterMs = 0 }
        // The pause and plan covers hold every break the way a call does.
        let (next, notices) = reminderStep(
            state: reminder,
            tick: ReminderTick(
                attendedAddMs: attendedAddMs(step),
                gapMs: gap,
                slept: broke,
                onCall: onCall || pauseCovering || planCovering,
                displayAwake: sample.displayAwake,
                dueBreak: overtimeInCharge ? nil : plan.due,
                overLimit: over,
                overtimeAfterMs: plan.overtimeAfterMs,
                overtimeBreak: plan.overtimeDue
            ),
            config: stepConfig
        )
        reminder = next
        deliver(notices)
        openScheduled(now: now, displayAwake: sample.displayAwake)
        checkPlanCover(now: now)
        // The plan, or the day and so its blocks, may have changed the shutdown since the last tick.
        let rule = todayShutdownRule(now: now)
        if rule != shutdownRule {
            shutdownRule = rule
            shutdownWatch = shutdownRuleChanged(shutdownWatch)
        }
        checkScheduledShutdown(now: now)
        onChange?()
    }

    /// Anything unclear means no shutdown: a rule that fails the checks, a failed script, output that is
    /// not a time, or a total not known yet. A call holds it. When everything holds, a 60-second warning can cancel it.
    private func checkScheduledShutdown(now: Date) {
        guard !shuttingDown, !shutdownWarning.isVisible else { return }
        guard let rule = shutdownRule else {
            shutdownNote = nil
            return
        }
        guard validShutdownRule(rule) else {
            shutdownNote = "Scheduled shutdown is off: its settings do not read."
            return
        }
        let day = civilDay(now)
        var over = false
        if rule.when == .limit {
            let usage = todayUsage(now: now)
            guard let ceiling = committedMs(now: now) else {
                shutdownNote = "Scheduled shutdown waits for a daily limit."
                return
            }
            // Signed in, other devices count. Until the first sync that total is not known, and
            // arming on a low local count could shut down right after launch.
            if signedIn, syncedTotal(now) == nil {
                shutdownNote = "Scheduled shutdown waits for today's total."
                return
            }
            over = usage.usedMs >= ceiling
            limitCrossing = limitCrossingStep(limitCrossing, day: day, over: over, now: now)
        }
        let gate = shutdownGateOpen(
            rule, msIntoDay: msIntoDay(now), overLimit: over, crossedAt: limitCrossing.crossedAt, now: now
        )
        let (watch, status) = shutdownStep(shutdownWatch, day: day, gateOpen: gate)
        shutdownWatch = watch
        switch status {
        case .waiting:
            shutdownNote = "Shuts down \(describeShutdown(rule))."
        case .missed:
            shutdownNote = "No scheduled shutdown today: it was already due when Workholic started."
        case .done:
            if shutdownNote == nil || shutdownNote?.hasPrefix("Shuts down") == true {
                shutdownNote = "Scheduled shutdown done for today."
            }
        case .ready:
            if onCall {
                shutdownNote = "Scheduled shutdown waits until the call ends."
                return
            }
            guard let command = rule.command else {
                warnShutdown(day: day, reason: "Scheduled \(describeShutdown(rule)).")
                return
            }
            askShutdownCommand(command, rule: rule, day: day, now: now)
        }
    }

    /// The script says when shutting down is fine; the later of its time and the set time wins, since
    /// the gate already held the set time. A printed time that has passed is trusted only from a run
    /// in the last minute, so the warning always rests on a fresh answer.
    private func askShutdownCommand(_ command: String, rule: ShutdownRule, day: String, now: Date) {
        if let ran = shutdownCommandRan, ran.command == command, now.timeIntervalSince(ran.at) < 300 {
            guard let time = ran.time else { return }
            if time > now {
                shutdownNote = "Shuts down after \(clockText(time)), from \(command)."
                return
            }
            if now.timeIntervalSince(ran.at) < 60 {
                warnShutdown(day: day, reason: "Scheduled \(describeShutdown(rule)); \(command) said after \(clockText(time)).")
                return
            }
        }
        guard !shutdownCommandBusy else { return }
        shutdownCommandBusy = true
        shutdownNote = "Asking \(command) when to shut down…"
        Task {
            let result = await runShutdownCommand(command)
            let ranAt = Date()
            self.shutdownCommandBusy = false
            switch result {
            case .failed(let why):
                self.shutdownCommandRan = (ranAt, command, nil)
                self.shutdownNote = "Shutdown script \(why). Not shutting down; trying again in 5 minutes."
            case .printed(let text):
                let time = readShutdownTime(text, now: ranAt)
                self.shutdownCommandRan = (ranAt, command, time)
                if time == nil {
                    self.shutdownNote = "\(command) printed no time. Not shutting down; trying again in 5 minutes."
                } else {
                    // Everything is looked at again: the day, the schedule, or a call may have changed meanwhile.
                    self.checkScheduledShutdown(now: Date())
                }
            }
            self.onChange?()
        }
    }

    /// The day is done once warned, so a cancel or a refusal is not tried again until tomorrow.
    private func warnShutdown(day: String, reason: String) {
        shutdownWatch.doneDay = day
        defaults.set(day, forKey: Self.shutdownDoneKey)
        shutdownNote = "Scheduled shutdown in 60 seconds."
        // The computer is going off, so a break on the screen ends; the pause or plan cover steps aside
        // for the warning and comes back if it is cancelled.
        if reminder.activeBreak != nil {
            reminder = skipBreak(state: reminder)
        }
        endBreak()
        pendingUnlock = nil
        pauseOverlay.hide()
        shutdownWarning.show(seconds: 60, reason: reason)
        fitActivationPolicy()
    }

    private func runScheduledShutdown() {
        // A call that started during the countdown wins.
        if system.callInProgress() {
            putBackCoverAfterWarning()
            noteShutdown("Scheduled shutdown skipped today: a call was going.")
            return
        }
        let refused = clearAndShutDown()
        noteShutdown(refused.map { "Scheduled shutdown did not go through (\($0.said))." } ?? "Shutting down…")
    }

    private func noteShutdown(_ note: String) {
        shutdownNote = note
        onChange?()
    }

    private func describeShutdown(_ rule: ShutdownRule) -> String {
        var text: String
        switch rule.when {
        case .time:
            text = "after \(rule.after ?? "")"
        case .limit:
            text = rule.delayMinutes > 0 ? "\(formatDuration(Int64(rule.delayMinutes) * 60_000)) after today's limit" : "once past today's limit"
        }
        if let command = rule.command { text += ", or later if \(command) says so" }
        return text
    }

    private func clockText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = Calendar.current.isDateInToday(date) ? .none : .short
        return formatter.string(from: date)
    }

    /// Only asked when overtime pauses are on, since it reads today's total.
    private func overLimit(now: Date) -> Bool {
        guard plan.overtimeAfterMs > 0, let ceiling = committedMs(now: now) else { return false }
        let range = dayRange(now)
        let local = store.attendedMs(dayStart: range.start, dayEnd: range.end)
        return max(local, syncedTotal(now) ?? 0) >= ceiling
    }

    /// A scheduled entry whose window is open now shows what is left of it. It does not open over
    /// another pause, while one is snoozed, on a call, under a cover, or on a dark screen.
    private func openScheduled(now: Date, displayAwake: Bool) {
        guard reminder.activeBreak == nil, reminder.snoozed == nil, !onCall, !pauseCovering, !planCovering,
              displayAwake else { return }
        let entries = plan.scheduledEntries
        guard !entries.isEmpty else { return }
        let today = civilDay(now)
        guard let due = dueScheduled(entries, msIntoDay: msIntoDay(now), day: today, handled: scheduledHandled) else { return }
        scheduledHandled = scheduledHandled.filter { $0.value == today }
        scheduledHandled[due.entry.id] = today
        defaults.set(scheduledHandled, forKey: Self.scheduledHandledKey)
        let (next, notices) = beginScheduledBreak(state: reminder, entry: due.entry, remainingMs: due.remainingMs)
        reminder = next
        deliver(notices)
    }

    private func msIntoDay(_ date: Date) -> Int64 {
        let parts = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
        let seconds = (parts.hour ?? 0) * 3_600 + (parts.minute ?? 0) * 60 + (parts.second ?? 0)
        return Int64(seconds) * 1_000
    }

    /// The daily limit: on a date of time off and on a day without blocks; not on a date of work.
    private func committedMs(now: Date) -> Int64? {
        limitApplies(today(now)) ? ceilingMs : nil
    }

    package func scheduleSync() {
        Task { await self.sync() }
    }

    private func login(username: String, password: String) async {
        do {
            let api = ApiClient(baseURL: ApiOrigin.baseURL)
            let session = try await api.login(username: username, password: password)
            TokenStore.set("session", session.sessionToken)
            let enrolled = try await api.enroll(
                sessionToken: session.sessionToken,
                deviceId: deviceId,
                displayName: system.deviceName
            )
            TokenStore.set("device", enrolled.deviceToken)
            // Logged in, the account's Settings take over from this computer's own.
            localSettings?.close()
            defaults.removeObject(forKey: Self.usesHereOnlyKey)
            problem = nil
            await sync()
        } catch {
            problem = "Login failed. \(error)"
            onChange?()
        }
    }

    private func sync() async {
        guard let session = TokenStore.get("session") else { return }
        let api = ApiClient(baseURL: ApiOrigin.baseURL)
        do {
            let settings = try await api.settings(token: session)
            config.idleThresholdMs = settings.idleThresholdMs
            var breakNote: String?
            do {
                try await syncBreaks(api: api, session: session)
            } catch {
                if ApiError.isSignedOut(error) { throw error }
                breakNote = "Break settings did not sync. \(error)"
            }
            if let device = TokenStore.get("device") {
                try await upload(api: api, deviceToken: device)
            }
            let stats = try await api.stats(token: session)
            if let today = stats.days.first {
                ceilingMs = today.ceilingMs
                synced = (civilDay(Date()), today.creditedMs)
            }
            problem = breakNote
        } catch {
            if ApiError.isSignedOut(error) {
                logout()
            } else {
                problem = "Not syncing. Today may be missing other devices. \(error)"
            }
        }
        onChange?()
    }

    private func upload(api: ApiClient, deviceToken: String) async throws {
        let rows = store.pending(limit: 200)
        if rows.isEmpty { return }
        let intervals: [[String: Any]] = rows.compactMap { row in
            guard let all = try? JSONSerialization.jsonObject(with: Data(row.marksJson.utf8)) as? [[String: Any]] else { return nil }
            // The server uses only a piece's latest input time, so only that mark is sent.
            let inputMs = { (mark: [String: Any]) in (mark["input_ms"] as? NSNumber)?.int64Value ?? 0 }
            let marks = all.max { inputMs($0) < inputMs($1) }.map { [$0] } ?? []
            return [
                "interval_id": row.intervalId,
                "start_wall_ms": row.startWallMs,
                "end_wall_ms": row.endWallMs,
                "duration_ms": row.durationMs,
                "app_key": row.appKey,
                "app_display_name": row.displayName,
                "source": "os-window",
                "browser_family": NSNull(),
                "attendance": "input",
                "input_marks": marks,
                "media_bout_start_ms": NSNull(),
                "site_unknown": 0,
                "audible": NSNull(),
                "boot_id": row.bootId,
            ]
        }
        if intervals.isEmpty { return }
        let payload: [String: Any] = [
            "batch_id": UUID().uuidString.lowercased(),
            "device_wall_at_send": Int64(Date().timeIntervalSince1970 * 1000),
            "upload_period_ms": 300_000,
            "intervals": intervals,
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        do {
            _ = try await api.upload(deviceToken: deviceToken, deviceId: deviceId, body: body)
            store.markUploaded(rows.map(\.intervalId))
        } catch {
            let text = String(describing: error)
            if text.contains("clock_offset") {
                store.markIneligible(rows.map(\.intervalId))
            }
            adoptOwnDeviceId(error)
            throw error
        }
    }

    private func deliver(_ notices: [ReminderNotice]) {
        for notice in notices {
            switch notice {
            case .beginBreak(let active):
                if active.kind == .recurring {
                    plan.advance()
                    plan.save()
                }
                present(active)
            case .resumeBreak(let active):
                present(active)
            case .hideBreak:
                uncover()
            case .breakFinished:
                endBreak()
            }
        }
    }

    private func present(_ active: ActiveBreak) {
        // Time behind the cover is not counted, starting now rather than at the next sample.
        if !covering { store.seal() }
        covering = true
        breakPower.hold(reason: "A Workholic break is on the screen.")
        fitActivationPolicy()
        overlay.show(message: active.message, remainingMs: active.remainingMs, snoozable: active.kind != .manual)
        guard countdownTimer == nil else { return }
        lastCountdownAt = Date()
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.countdownTick() }
        }
    }

    /// Takes the cover down. The break itself may still be held for a call.
    private func uncover() {
        overlay.hide()
        covering = false
        breakPower.release()
        fitActivationPolicy()
    }

    /// With the dashboard open the app is a Dock app, and a Dock app's windows cannot cover
    /// another app's full-screen Space: the break would only dim the screen. So while a cover
    /// is up the app is a menu bar app again, and the Dock icon comes back after.
    private func fitActivationPolicy() {
        system.showInDock(!coverIsUp && appWindow.isVisible)
    }

    private func endBreak() {
        uncover()
        // Whatever path ended the break, the screen comes back to full brightness unless the pause cover has it.
        if !pauseCovering { backlight.restore(animated: true) }
        countdownTimer?.invalidate()
        countdownTimer = nil
        lastCountdownAt = nil
    }

    private func countdownTick() {
        let awake = system.displayAwake()
        let call = system.callInProgress()
        onCall = call
        let now = Date()
        var elapsedMs: Int64 = 1_000
        // Scheduled and hand-started pauses end on the clock, so lunch is over on time even after the Mac slept.
        let kind = reminder.activeBreak?.kind
        if kind == .scheduled || kind == .manual, let last = lastCountdownAt {
            elapsedMs = max(0, Int64(now.timeIntervalSince(last) * 1000))
        }
        lastCountdownAt = now
        let (next, effect) = countdownBreak(state: reminder, elapsedMs: elapsedMs, displayAwake: awake, onCall: call)
        reminder = next
        switch effect {
        case .running(let remaining):
            overlay.update(message: nil, remainingMs: remaining)
        case .finished:
            endBreak()
            onChange?()
        case .hideForCall:
            uncover()
            onChange?()
        case .resume(let active):
            present(active)
            onChange?()
        case nil:
            break
        }
    }

    private func dayRange(_ date: Date) -> (start: Int64, end: Int64) {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: date)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        return (Int64(start.timeIntervalSince1970 * 1000), Int64(end.timeIntervalSince1970 * 1000))
    }
}

package func formatDuration(_ ms: Int64) -> String {
    let minutes = max(0, ms) / 60_000
    let hours = minutes / 60
    let rest = minutes % 60
    if hours > 0 && rest == 0 { return "\(hours)h" }
    if hours > 0 { return "\(hours)h \(rest)m" }
    return "\(rest)m"
}

/// A break's countdown, as in "4:05".
package func formatCountdown(_ ms: Int64) -> String {
    let total = max(0, ms) / 1000
    let minutes = total / 60
    let seconds = total % 60
    return String(format: "%d:%02d", minutes, seconds)
}
