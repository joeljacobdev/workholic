import AppKit
import WorkholicApp

/// The Mac's side of `Platform`: today's AppKit classes, each answering for its protocol.
@MainActor
func macPlatform() -> Platform {
    // Shared by the break and pause covers, which never show together.
    let backlight = Backlight()
    let breakCover = BreakOverlay()
    let pauseCover = PauseOverlay()
    breakCover.backlight = backlight
    pauseCover.backlight = backlight
    return Platform(
        system: MacSystem(),
        breakCover: breakCover,
        pauseCover: pauseCover,
        breakEditor: BreakEditor(),
        window: AppWindow(),
        dimming: backlight,
        power: PowerAssertion(),
        breakPower: PowerAssertion(),
        shutdownWarning: ShutdownWarning(),
        localSettings: LocalSettingsWindow()
    )
}

extension BreakOverlay: BreakCovering {}
extension PauseOverlay: PauseCovering {}
extension BreakEditor: BreakEditing {}
extension AppWindow: AppWindowing {}
extension Backlight: Dimming {}
extension PowerAssertion: KeepingAwake {}
extension ShutdownWarning: ShutdownWarningShowing {}

/// The Mac itself: what it is doing, its password, power, login item, and sleep.
@MainActor
final class MacSystem: NSObject, SystemHooks {
    private var willSleep: (@MainActor () -> Void)?
    private var didWake: (@MainActor () -> Void)?

    var deviceName: String { Host.current().localizedName ?? "Mac" }
    var version: String { appVersion() }

    func sample() -> MachineSample { machineSample() }
    func bootId() -> String { bootIdentifier() }
    func displayAwake() -> Bool { CGDisplayIsAsleep(CGMainDisplayID()) == 0 }
    func callInProgress() -> Bool { Workholic.callInProgress() }
    func canCheckPassword() -> Bool { MacPassword.canCheck() }
    func checkPassword(_ password: String) async -> Bool { await MacPassword.check(password) }

    func requestShutdown() -> ShutdownRefused? {
        let status = SystemShutdown.request()
        guard status != noErr else { return nil }
        return ShutdownRefused(code: "apple-event \(status)", said: "macOS said \(status)")
    }

    var openAtLogin: Bool { LoginItem.isOn }
    var openAtLoginNeedsApproval: Bool { LoginItem.needsApproval }
    func setOpenAtLogin(_ on: Bool) { LoginItem.set(on) }

    func askLogin(username: String, done: @escaping @MainActor (String, String) -> Void, useHere: @escaping @MainActor () -> Void) {
        let name = NSTextField(string: username)
        let password = NSSecureTextField(string: "")
        name.placeholderString = "Username"
        password.placeholderString = "Password"
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 56))
        for (field, y) in [(name, 32.0), (password, 0.0)] {
            field.frame = NSRect(x: 0, y: y, width: 280, height: 24)
            box.addSubview(field)
        }
        let alert = NSAlert()
        alert.messageText = "Log in to Workholic"
        alert.informativeText = "Log in to share your plan and history with your other computers, or use Workholic on this Mac only: the limit, breaks, Pause and the shutdown all work here, and nothing leaves this Mac. You can log in later from the menu."
        alert.addButton(withTitle: "Log In")
        alert.addButton(withTitle: "Use on This Mac Only")
        alert.addButton(withTitle: "Cancel")
        alert.accessoryView = box
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn: done(name.stringValue, password.stringValue)
        case .alertSecondButtonReturn: useHere()
        default: break
        }
    }

    func watchSleep(willSleep: @escaping @MainActor () -> Void, didWake: @escaping @MainActor () -> Void) {
        self.willSleep = willSleep
        self.didWake = didWake
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(sleeping), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(woke), name: NSWorkspace.didWakeNotification, object: nil)
    }

    @objc private func sleeping() { willSleep?() }
    @objc private func woke() { didWake?() }

    /// With the dashboard open the app is a Dock app, and a Dock app's windows cannot cover
    /// another app's full-screen Space: the break would only dim the screen. So while a cover
    /// is up the app is a menu bar app again, and the Dock icon comes back after.
    func showInDock(_ shown: Bool) {
        let policy: NSApplication.ActivationPolicy = shown ? .regular : .accessory
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }

    func endKioskMode() {
        NSApp.presentationOptions = []
    }
}
