import Foundation
#if canImport(Glibc)
import Glibc
#endif
import WorkholicApp

/// This Linux computer: the session as the GNOME Shell extension sees it, the password helper,
/// logind for sleep and shutdown, and the systemd user service for opening at login.
@MainActor
final class LinuxSystem: SystemHooks {
    private let shell: ShellBus
    private var sleepWatcher: pid_t?

    init(shell: ShellBus) {
        self.shell = shell
    }

    var deviceName: String { ProcessInfo.processInfo.hostName }
    /// Written into the service by `make install`.
    var version: String { ProcessInfo.processInfo.environment["WORKHOLIC_VERSION"] ?? "dev" }

    /// Without the extension nothing is known, so nothing counts: not on the console, display off.
    func sample() -> MachineSample {
        let state = shell.state()
        return MachineSample(
            wallMs: Int64(Date().timeIntervalSince1970 * 1000),
            uptimeMs: Self.uptimeMs(),
            idleMs: state?.idleMs ?? Int64(Int32.max),
            onConsole: state.map { !$0.locked } ?? false,
            displayAwake: state?.displayOn ?? false,
            bundleId: state?.appId,
            displayName: state?.appName ?? "Unknown"
        )
    }

    /// Time since boot without time asleep, like the Mac's.
    static func uptimeMs() -> Int64 {
        var time = timespec()
        clock_gettime(CLOCK_MONOTONIC, &time)
        return Int64(time.tv_sec) * 1000 + Int64(time.tv_nsec) / 1_000_000
    }

    func bootId() -> String {
        let text = (try? String(contentsOfFile: "/proc/sys/kernel/random/boot_id", encoding: .utf8)) ?? ""
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func displayAwake() -> Bool { shell.lastState?.displayOn ?? false }

    /// A microphone recording (an ALSA capture device running) or a camera open in any of this user's programs.
    func callInProgress() -> Bool {
        microphoneInUse() || cameraInUse()
    }

    private func microphoneInUse() -> Bool {
        let manager = FileManager.default
        guard let cards = try? manager.contentsOfDirectory(atPath: "/proc/asound") else { return false }
        for card in cards where card.hasPrefix("card") {
            let cardPath = "/proc/asound/\(card)"
            for device in (try? manager.contentsOfDirectory(atPath: cardPath)) ?? [] where device.hasPrefix("pcm") && device.hasSuffix("c") {
                let devicePath = "\(cardPath)/\(device)"
                for sub in (try? manager.contentsOfDirectory(atPath: devicePath)) ?? [] where sub.hasPrefix("sub") {
                    let status = (try? String(contentsOfFile: "\(devicePath)/\(sub)/status", encoding: .utf8)) ?? ""
                    if status.contains("state: RUNNING") { return true }
                }
            }
        }
        return false
    }

    private func cameraInUse() -> Bool {
        let manager = FileManager.default
        guard let processes = try? manager.contentsOfDirectory(atPath: "/proc") else { return false }
        for pid in processes where pid.first?.isNumber == true {
            // Only this user's programs can be read, which is where a call runs.
            guard let fds = try? manager.contentsOfDirectory(atPath: "/proc/\(pid)/fd") else { continue }
            for fd in fds {
                if let target = try? manager.destinationOfSymbolicLink(atPath: "/proc/\(pid)/fd/\(fd)"),
                   target.hasPrefix("/dev/video") {
                    return true
                }
            }
        }
        return false
    }

    /// The system's helper for checking one's own password, the one the lock screen uses.
    private nonisolated static let passwordHelper = "/usr/sbin/unix_chkpwd"

    func canCheckPassword() -> Bool {
        FileManager.default.isExecutableFile(atPath: Self.passwordHelper)
    }

    func checkPassword(_ password: String) async -> Bool {
        let user = Self.userName()
        return await Task.detached(priority: .userInitiated) {
            Programs.run([Self.passwordHelper, user, "nullok"], input: password + "\0").status == 0
        }.value
    }

    private nonisolated static func userName() -> String {
        guard let entry = getpwuid(getuid()), let name = entry.pointee.pw_name else { return NSUserName() }
        return String(cString: name)
    }

    func requestShutdown() -> ShutdownRefused? {
        let status = Programs.run(["systemctl", "poweroff"]).status
        guard status != 0 else { return nil }
        return ShutdownRefused(code: "systemctl \(status)", said: "systemctl poweroff exited with \(status)")
    }

    var openAtLogin: Bool {
        Programs.run(["systemctl", "--user", "is-enabled", "--quiet", "workholic.service"]).status == 0
    }

    var openAtLoginNeedsApproval: Bool { false }

    func setOpenAtLogin(_ on: Bool) {
        _ = Programs.run(["systemctl", "--user", on ? "enable" : "disable", "workholic.service"])
    }

    func askLogin(username: String, done: @escaping @MainActor (String, String) -> Void, useHere: @escaping @MainActor () -> Void) {
        shell.onPressed("login") { [weak self] button, fields in
            self?.shell.hide("login")
            switch button {
            case "login": done(fields["username"] ?? "", fields["password"] ?? "")
            case "here": useHere()
            default: break
            }
        }
        shell.show(ShellSpec(
            id: "login",
            kind: "dialog",
            title: "Log in to Workholic",
            lines: ["Log in to share your plan and history with your other computers, or use Workholic on this computer only: the limit, breaks, Pause and the shutdown all work here, and nothing leaves this computer. You can log in later from the menu."],
            fields: [
                .init(id: "username", label: "Username", secret: false),
                .init(id: "password", label: "Password", secret: true),
            ],
            buttons: [
                .init(id: "cancel", label: "Cancel"),
                .init(id: "here", label: "Use on This Computer Only"),
                .init(id: "login", label: "Log In", default: true),
            ]
        ))
    }

    /// logind says `PrepareForSleep (true,)` before sleeping and `(false,)` after waking.
    func watchSleep(willSleep: @escaping @MainActor () -> Void, didWake: @escaping @MainActor () -> Void) {
        sleepWatcher = Programs.watch([
            "gdbus", "monitor", "--system", "--dest", "org.freedesktop.login1", "--object-path", "/org/freedesktop/login1",
        ]) { line in
            guard line.contains(".PrepareForSleep (") else { return }
            if line.contains("(true") { willSleep() } else { didWake() }
        }
    }

    func stop() {
        if let sleepWatcher { Programs.stop(sleepWatcher) }
    }

    /// No Dock on GNOME, and no kiosk mode to leave: the covers are the extension's.
    func showInDock(_ shown: Bool) {}
    func endKioskMode() {}
}
