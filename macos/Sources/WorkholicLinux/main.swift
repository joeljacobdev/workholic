import Foundation
#if canImport(Glibc)
import Glibc
#endif
import WorkholicApp

/// Workholic on Linux: the shared model, with the GNOME Shell extension drawing its menu and covers.
@MainActor
final class LinuxApp {
    private let shell = ShellBus()
    private let system: LinuxSystem
    private let power = IdleInhibitor()
    private let breakPower = IdleInhibitor()
    private let model: AppModel
    private var signals: [DispatchSourceSignal] = []

    init() throws {
        system = LinuxSystem(shell: shell)
        let browser = BrowserWindow()
        model = AppModel(store: try LocalStore(), platform: Platform(
            system: system,
            breakCover: ShellBreakCover(shell: shell),
            pauseCover: ShellPauseCover(shell: shell),
            breakEditor: browser,
            window: browser,
            dimming: NoDimming(),
            power: power,
            breakPower: breakPower,
            shutdownWarning: ShellShutdownWarning(shell: shell)
        ))
    }

    func run() {
        shell.onPressed("menu") { [weak self] id, _ in self?.menuPressed(id) }
        shell.listen()
        model.onChange = { [weak self] in self?.rebuildMenu() }
        // Logging out or stopping the service ends the app; the covers go with it.
        for number in [SIGTERM, SIGINT, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.quit() } }
            source.resume()
            signals.append(source)
        }
        model.start()
        rebuildMenu()
        if !model.signedIn, !model.usesHereOnly { model.promptLogin() }
    }

    private func quit() {
        model.stop()
        shell.stop()
        system.stop()
        exit(0)
    }

    /// Today's lines, then Dashboard, Breaks, Settings, the pause lock, and the account. The same as the
    /// Mac's menu bar menu, with the pause lock here because the browser page cannot set it on this computer.
    private func rebuildMenu() {
        typealias Item = ShellMenu.Item
        var breaks: [Item] = [
            Item(id: "breaks-on", label: "Breaks on", checked: model.breaksEnabled),
            Item(id: "take", label: "Take a break now", items: [5, 10, 15, 30].map {
                Item(id: "take-\($0)", label: "\($0) minutes", enabled: model.canTakeBreak)
            }),
        ]
        if model.isPaused {
            breaks.append(Item(id: "unpause", label: "Unpause"))
        } else {
            let title = model.pauseLocks ? "Pause and lock (keep awake, not counted)" : "Pause (keep awake, not counted)"
            breaks.append(Item(id: "pause", label: title))
        }
        let account = model.signedIn ? Item(id: "logout", label: "Log Out") : Item(id: "login", label: "Log In…")
        shell.setMenu(ShellMenu(
            label: model.statusBadge,
            fraction: model.usageFraction,
            lines: model.menuLines(),
            items: [
                Item(id: "dashboard", label: "Dashboard…"),
                Item(id: "breaks", label: "Breaks", items: breaks),
                Item(id: "settings", label: "Settings…"),
                Item(id: "lock", label: "Lock Pause with password", checked: model.pauseLocks),
                account,
                Item(id: "quit", label: "Quit Workholic"),
            ],
            separatorsBefore: [account.id]
        ))
    }

    private func menuPressed(_ id: String) {
        switch id {
        case "dashboard": model.openWindow(tab: "today")
        case "settings": model.openWindow(tab: "settings")
        case "breaks-on": model.toggleBreaks()
        case "pause": model.pause()
        case "unpause": model.unpause()
        case "lock": model.setPauseLocks(!model.pauseLocks)
        case "login": model.promptLogin()
        case "logout": model.logout()
        // A locked pause cover stays up: quitting would be a way around the password.
        case "quit": if !model.blocksQuit { quit() }
        default:
            if id.hasPrefix("take-"), let minutes = Int(id.dropFirst(5)) { model.takeBreak(minutes: minutes) }
        }
        model.checkSoon()
    }
}

MainActor.assumeIsolated {
    do {
        let app = try LinuxApp()
        app.run()
        // Kept for the life of the process.
        withExtendedLifetime(app) { RunLoop.main.run() }
    } catch {
        FileHandle.standardError.write(Data("Workholic could not open its database: \(error)\n".utf8))
        exit(1)
    }
}
