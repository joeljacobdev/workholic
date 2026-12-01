import Foundation
import WorkholicApp

/// The break: the user's sentence and a countdown the extension runs, with a way out.
@MainActor
final class ShellBreakCover: BreakCovering {
    var onSkip: (() -> Void)?
    var onSnooze: (() -> Void)?
    private let shell: ShellBus
    private var spec: ShellSpec?
    /// When the shown countdown reaches zero, to send it again only when the model's count drifts from it.
    private var endsAt = Date()

    init(shell: ShellBus) {
        self.shell = shell
        shell.onPressed("break") { [weak self] button, _ in
            if button == "snooze" { self?.onSnooze?() } else if button == "cancel" { self?.onSkip?() }
        }
    }

    func show(message: String, remainingMs: Int64, snoozable: Bool) {
        var buttons: [ShellSpec.Button] = []
        if snoozable { buttons.append(.init(id: "snooze", label: "5 more minutes")) }
        // Escape presses the button with id "cancel".
        buttons.append(.init(id: "cancel", label: "Skip this break  (esc)"))
        spec = ShellSpec(id: "break", kind: "cover", title: message, countdownMs: remainingMs, buttons: buttons)
        send(remainingMs)
    }

    /// Every second while the break runs. The extension counts down by itself, so this sends only a new
    /// message or a count that stopped (a dark display, a call) or jumped.
    func update(message: String?, remainingMs: Int64) {
        guard var next = spec else { return }
        let drift = abs(endsAt.timeIntervalSinceNow * 1000 - Double(remainingMs))
        guard (message != nil && message != next.title) || drift > 1500 else { return }
        if let message { next.title = message }
        spec = next
        send(remainingMs)
    }

    func hide() {
        spec = nil
        shell.hide("break")
    }

    private func send(_ remainingMs: Int64) {
        guard var next = spec else { return }
        next.countdownMs = remainingMs
        endsAt = Date().addingTimeInterval(Double(remainingMs) / 1000)
        shell.show(next)
    }
}

/// The pause cover, and the plan's cover, which shares it. The password is asked in the cover itself.
@MainActor
final class ShellPauseCover: PauseCovering {
    var onUnpause: (() -> Void)?
    var onPeek: (() -> Void)?
    var onPassword: ((String) -> Void)?
    var onCancelPassword: (() -> Void)?
    private let shell: ShellBus
    private var since: Date?
    private var face = CoverFace.pause(locked: false)
    private var caption: String?
    private var error: String?

    init(shell: ShellBus) {
        self.shell = shell
        shell.onPressed("pause") { [weak self] button, fields in
            guard let self else { return }
            switch button {
            case "peek": self.onPeek?()
            case "unpause": self.onUnpause?()
            case "unlock": self.onPassword?(fields["password"] ?? "")
            case "cancel": self.onCancelPassword?()
            default: break
            }
        }
    }

    var isAskingPassword: Bool { since != nil && caption != nil }

    func show(since: Date, locked: Bool, face: CoverFace?) {
        self.since = since
        self.face = face ?? .pause(locked: locked)
        caption = nil
        error = nil
        send()
    }

    func hide() {
        since = nil
        caption = nil
        error = nil
        shell.hide("pause")
    }

    func askPassword(caption: String) {
        self.caption = caption
        error = nil
        send()
    }

    func passwordWrong() {
        error = "Wrong password. Try again."
        send()
    }

    func endPasswordPrompt() {
        caption = nil
        error = nil
        send()
    }

    private func send() {
        guard let since else { return }
        var spec = ShellSpec(
            id: "pause",
            kind: "cover",
            title: face.title,
            lines: [face.note],
            sinceMs: Int64(since.timeIntervalSince1970 * 1000),
            elapsedLabel: face.elapsed
        )
        if let caption {
            spec.fields = [.init(id: "password", label: caption, secret: true)]
            spec.buttons = [.init(id: "unlock", label: "Unlock", default: true), .init(id: "cancel", label: "Cancel  (esc)")]
            spec.error = error
        } else {
            spec.buttons = [.init(id: "peek", label: face.peek), .init(id: "unpause", label: face.unpause)]
        }
        shell.show(spec)
    }
}

/// A dialog over everything: the computer shuts down when the count reaches zero unless Cancel is pressed.
/// Enter and Escape both cancel, so a stray key never shuts down early.
@MainActor
final class ShellShutdownWarning: ShutdownWarningShowing {
    var onCancel: (() -> Void)?
    var onShutDown: (() -> Void)?
    private let shell: ShellBus
    private var timer: Timer?

    init(shell: ShellBus) {
        self.shell = shell
        shell.onPressed("shutdown") { [weak self] button, _ in
            guard let self, self.isVisible else { return }
            self.close()
            if button == "now" { self.onShutDown?() } else { self.onCancel?() }
        }
    }

    var isVisible: Bool { timer != nil }

    func show(seconds: Int, reason: String) {
        guard timer == nil else { return }
        shell.show(ShellSpec(
            id: "shutdown",
            kind: "dialog",
            title: "Scheduled shutdown",
            lines: ["This computer shuts down when the count reaches zero.", "\(reason) Unsaved work in open apps can stop it."],
            countdownMs: Int64(seconds) * 1000,
            buttons: [.init(id: "now", label: "Shut Down Now"), .init(id: "cancel", label: "Cancel", default: true)]
        ))
        timer = Timer.scheduledTimer(withTimeInterval: TimeInterval(seconds), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isVisible else { return }
                self.close()
                self.onShutDown?()
            }
        }
    }

    private func close() {
        timer?.invalidate()
        timer = nil
        shell.hide("shutdown")
    }
}

/// The dashboard, settings and break settings: the web page in the default browser.
@MainActor
final class BrowserWindow: AppWindowing, BreakEditing {
    /// The page in a browser cannot ask the app anything.
    var onRequest: ((WindowRequest) -> Void)?
    var onSave: ((BreakPlan) -> Void)?
    var isVisible: Bool { false }

    func show(tab: String, token: String, state: [String: Any]) {
        open(tab: tab)
    }

    func show(plan: BreakPlan) {
        open(tab: "settings")
    }

    func update(state: [String: Any]) {}
    func close() {}

    private func open(tab: String) {
        guard var components = URLComponents(url: ApiOrigin.baseURL, resolvingAgainstBaseURL: false) else { return }
        components.path = "/"
        components.fragment = tab
        guard let url = components.url else { return }
        _ = Programs.start(["xdg-open", url.absoluteString]).map { pid in
            // xdg-open hands the page to the browser and exits; reap it off the main thread.
            Thread { Programs.wait(pid) }.start()
        }
    }
}

/// The extension's covers are fully dark already, so the backlight is left alone.
@MainActor
final class NoDimming: Dimming {
    func restoreAfterCrash() {}
    func restore(animated: Bool) {}
}

/// Keeps GNOME from blanking the screen and idling to sleep while held. Closing a laptop's lid still sleeps it.
@MainActor
final class IdleInhibitor: KeepingAwake {
    private var pid: pid_t?

    func hold(reason: String) {
        guard pid == nil else { return }
        pid = Programs.start(["gnome-session-inhibit", "--inhibit", "idle", "--reason", reason, "--inhibit-only"])
    }

    func release() {
        guard let pid else { return }
        self.pid = nil
        Programs.stop(pid)
        Programs.wait(pid)
    }
}
