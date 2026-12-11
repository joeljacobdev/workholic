import Foundation
import WorkholicCore

/// What `AppModel` asks of the computer it runs on. Each system supplies these: AppKit on macOS,
/// the GNOME Shell extension and system commands on Linux. Narrowed to what the model calls.
@MainActor
package struct Platform {
    package var system: any SystemHooks
    package var breakCover: any BreakCovering
    package var pauseCover: any PauseCovering
    package var breakEditor: any BreakEditing
    package var window: any AppWindowing
    package var dimming: any Dimming
    /// Held while paused; `breakPower` while a break covers the screen.
    package var power: any KeepingAwake
    package var breakPower: any KeepingAwake
    package var shutdownWarning: any ShutdownWarningShowing
    /// Settings on the computer itself while logged out. Nil asks for a login instead.
    package var localSettings: (any LocalSettingsShowing)?

    package init(
        system: any SystemHooks,
        breakCover: any BreakCovering,
        pauseCover: any PauseCovering,
        breakEditor: any BreakEditing,
        window: any AppWindowing,
        dimming: any Dimming,
        power: any KeepingAwake,
        breakPower: any KeepingAwake,
        shutdownWarning: any ShutdownWarningShowing,
        localSettings: (any LocalSettingsShowing)? = nil
    ) {
        self.localSettings = localSettings
        self.system = system
        self.breakCover = breakCover
        self.pauseCover = pauseCover
        self.breakEditor = breakEditor
        self.window = window
        self.dimming = dimming
        self.power = power
        self.breakPower = breakPower
        self.shutdownWarning = shutdownWarning
    }
}

/// Where this computer keeps Workholic's files and settings, and how it names itself.
package enum LocalMachine {
    #if os(Linux)
    /// "Mac" on a Mac, in the words on screen.
    package static let word = "computer"
    /// What the account records as the device's platform.
    package static let platform = "linux"
    /// `$XDG_CONFIG_HOME/workholic`, else `~/.config/workholic` (the home folder comes from the user
    /// database, not `$HOME`).
    package static var folder: URL {
        let config = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true) : nil }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config", isDirectory: true)
        return config.appendingPathComponent("workholic", isDirectory: true)
    }
    /// The settings file in the folder above, not one beside it named after the program.
    nonisolated(unsafe) package static let defaults: UserDefaults = {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return SavingDefaults(suiteName: folder.appendingPathComponent("settings").path) ?? .standard
    }()

    /// Foundation on Linux writes the settings file only on `synchronize()`, never by itself, so each
    /// change is written as it is made; otherwise a restart forgets this computer's device id.
    private final class SavingDefaults: UserDefaults {
        override func set(_ value: Any?, forKey defaultName: String) {
            super.set(value, forKey: defaultName)
            synchronize()
        }

        override func removeObject(forKey defaultName: String) {
            super.removeObject(forKey: defaultName)
            synchronize()
        }
    }
    #else
    package static let word = "Mac"
    package static let platform = "macos"
    package static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("tech.joeljacob.workholic", isDirectory: true)
    }
    nonisolated(unsafe) package static let defaults = UserDefaults.standard
    #endif
}

/// One look at the computer, every 20 seconds.
package struct MachineSample {
    package var wallMs: Int64
    package var uptimeMs: Int64
    package var idleMs: Int64
    package var onConsole: Bool
    package var displayAwake: Bool
    package var bundleId: String?
    package var displayName: String

    package init(
        wallMs: Int64, uptimeMs: Int64, idleMs: Int64, onConsole: Bool, displayAwake: Bool, bundleId: String?, displayName: String
    ) {
        self.wallMs = wallMs
        self.uptimeMs = uptimeMs
        self.idleMs = idleMs
        self.onConsole = onConsole
        self.displayAwake = displayAwake
        self.bundleId = bundleId
        self.displayName = displayName
    }
}

/// The words on the pause cover. The peek button is the outlined one, unpause the plain one below it.
package struct CoverFace: Equatable {
    package var title: String
    package var note: String
    /// Before the time the cover has been up, as in "Paused for 12m".
    package var elapsed: String
    package var peek: String
    package var unpause: String

    package init(title: String, note: String, elapsed: String, peek: String, unpause: String) {
        self.title = title
        self.note = note
        self.elapsed = elapsed
        self.peek = peek
        self.unpause = unpause
    }

    package static func pause(locked: Bool, device: String = LocalMachine.word) -> CoverFace {
        CoverFace(
            title: "Paused",
            note: locked
                ? "Locked. Your \(device) stays awake and this time is not counted. Unpausing asks for your \(device) password."
                : "Your \(device) stays awake. This time is not counted.",
            elapsed: "Paused for",
            peek: "Unpause for 5 minutes",
            unpause: "Unpause"
        )
    }
}

/// What the page asked the Mac to do.
package enum WindowRequest {
    case openAtLogin(Bool)
    case logOut
    /// The page saved something the Mac reads, such as breaks or the limit.
    case saved
    /// Unpausing asks for this Mac's password.
    case pauseLocks(Bool)
    /// Seconds the Pause screen's buttons stay greyed after it goes up.
    case pauseWait(Int)
}

/// What the logged-out Settings window edits. All of it lives on this computer.
package struct LocalSettingsValues: Equatable {
    /// Nil is no daily limit.
    package var limitMs: Int64?
    package var shutdown: AccountPlan.MacShutdown
    package var pauseLocks: Bool
    package var pauseWaitSeconds: Int
    package var openAtLogin: Bool

    package init(limitMs: Int64?, shutdown: AccountPlan.MacShutdown, pauseLocks: Bool, pauseWaitSeconds: Int, openAtLogin: Bool) {
        self.limitMs = limitMs
        self.shutdown = shutdown
        self.pauseLocks = pauseLocks
        self.pauseWaitSeconds = pauseWaitSeconds
        self.openAtLogin = openAtLogin
    }
}

/// Settings while logged out, when there is no account page.
@MainActor
package protocol LocalSettingsShowing: AnyObject {
    /// Returns why the values cannot be saved, or nil once saved.
    var onSave: ((LocalSettingsValues) -> String?)? { get set }
    var onBreakSettings: (() -> Void)? { get set }
    func show(_ values: LocalSettingsValues)
    func close()
}

/// The system did not take the shutdown request.
package struct ShutdownRefused {
    /// For the order's acknowledgement, as in "apple-event -128".
    package var code: String
    /// For the menu, as in "macOS said -128".
    package var said: String

    package init(code: String, said: String) {
        self.code = code
        self.said = said
    }
}

/// The computer itself: what it is doing, its password, power, login, and sleep.
@MainActor
package protocol SystemHooks: AnyObject {
    /// The name the account shows for this computer.
    var deviceName: String { get }
    var version: String { get }
    func sample() -> MachineSample
    func bootId() -> String
    func displayAwake() -> Bool
    /// A microphone or camera is in use by another program.
    func callInProgress() -> Bool
    /// The computer has an account to check a password against. One with none does not lock anyone out.
    func canCheckPassword() -> Bool
    func checkPassword(_ password: String) async -> Bool
    /// Nil when the system took the request.
    func requestShutdown() -> ShutdownRefused?
    var openAtLogin: Bool { get }
    var openAtLoginNeedsApproval: Bool { get }
    func setOpenAtLogin(_ on: Bool)
    /// Asks for a username and password, or to use the app on this computer alone. `done` runs only
    /// when the user chose to log in, `useHere` only when they chose this computer alone.
    func askLogin(username: String, done: @escaping @MainActor (String, String) -> Void, useHere: @escaping @MainActor () -> Void)
    func watchSleep(willSleep: @escaping @MainActor () -> Void, didWake: @escaping @MainActor () -> Void)
    /// On macOS, a Dock app while the dashboard is open and no cover is up; otherwise a menu bar app.
    func showInDock(_ shown: Bool)
    /// Lets the system shut down: a locked pause blocks it on macOS.
    func endKioskMode()
}

@MainActor
package protocol BreakCovering: AnyObject {
    var onSkip: (() -> Void)? { get set }
    var onSnooze: (() -> Void)? { get set }
    func show(message: String, remainingMs: Int64, snoozable: Bool)
    func update(message: String?, remainingMs: Int64)
    func hide()
}

@MainActor
package protocol PauseCovering: AnyObject {
    var onUnpause: (() -> Void)? { get set }
    var onPeek: (() -> Void)? { get set }
    var onPassword: ((String) -> Void)? { get set }
    var onCancelPassword: (() -> Void)? { get set }
    var isAskingPassword: Bool { get }
    func show(since: Date, locked: Bool, face: CoverFace?)
    /// The same, with the buttons greyed for `waitSeconds` each time the cover goes up anew.
    func show(since: Date, locked: Bool, face: CoverFace?, waitSeconds: Int)
    func hide()
    func askPassword(caption: String)
    func passwordWrong()
    func endPasswordPrompt()
}

extension PauseCovering {
    /// A cover that cannot grey its buttons yet (Linux) shows them at once.
    package func show(since: Date, locked: Bool, face: CoverFace?, waitSeconds: Int) {
        show(since: since, locked: locked, face: face)
    }
}

@MainActor
package protocol BreakEditing: AnyObject {
    var onSave: ((BreakPlan) -> Void)? { get set }
    func show(plan: BreakPlan)
}

/// The dashboard and settings: the web page, in a window or a browser.
@MainActor
package protocol AppWindowing: AnyObject {
    var onRequest: ((WindowRequest) -> Void)? { get set }
    var isVisible: Bool { get }
    func show(tab: String, token: String, state: [String: Any])
    func update(state: [String: Any])
    func close()
}

@MainActor
package protocol Dimming: AnyObject {
    func restoreAfterCrash()
    func restore(animated: Bool)
}

@MainActor
package protocol KeepingAwake: AnyObject {
    func hold(reason: String)
    func release()
}

@MainActor
package protocol ShutdownWarningShowing: AnyObject {
    var onCancel: (() -> Void)? { get set }
    var onShutDown: (() -> Void)? { get set }
    var isVisible: Bool { get }
    func show(seconds: Int, reason: String)
}
