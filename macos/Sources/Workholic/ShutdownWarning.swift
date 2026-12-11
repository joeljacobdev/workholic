import AppKit
import Foundation
import WorkholicApp

/// The scheduled shutdown's last minute: a black cover on every display, above the break and pause
/// covers, saying "Shutting down" with the seconds left. Shut Down Now goes at once; Keep working asks
/// for the Mac password in the cover and then cancels for today. A Mac with no password record to
/// check does not ask. While it is up the cover is locked: no app switching, Force Quit, Hide or
/// logging out. It is not dimmed, so it can be read.
@MainActor
final class ShutdownWarning: NSObject {
    var onCancel: (() -> Void)?
    var onShutDown: (() -> Void)?
    private let cover = PauseOverlay(level: NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1))
    private var timer: Timer?
    /// Keep working was pressed and the password is asked or being checked.
    private var asking = false
    private var checking = false

    var isVisible: Bool { timer != nil }

    override init() {
        super.init()
        cover.onPeek = { [weak self] in self?.shutDownNow() }
        cover.onUnpause = { [weak self] in self?.askToKeepWorking() }
        cover.onPassword = { [weak self] secret in self?.check(secret) }
        cover.onCancelPassword = { [weak self] in
            self?.asking = false
            self?.cover.endPasswordPrompt()
        }
    }

    func show(seconds: Int, reason: String) {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: TimeInterval(seconds), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.shutDownNow() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        cover.showCountdown(
            face: CoverFace(
                title: "Shutting down",
                note: "\(reason) Keep working asks for your Mac password.",
                elapsed: "Shuts down in",
                peek: "Shut Down Now",
                unpause: "Keep working"
            ),
            deadline: Date().addingTimeInterval(TimeInterval(seconds))
        )
    }

    private func askToKeepWorking() {
        guard MacPassword.canCheck() else { return keepWorking() }
        asking = true
        cover.askPassword(caption: "Enter your Mac password to keep working")
    }

    private func check(_ secret: String) {
        guard asking, !checking else { return }
        checking = true
        Task { @MainActor [weak self] in
            let ok = await MacPassword.check(secret)
            guard let self else { return }
            self.checking = false
            // The count may have run out, or the ask been cancelled, while checking.
            guard self.asking, self.isVisible, self.cover.isAskingPassword else { return }
            guard ok else { return self.cover.passwordWrong() }
            self.keepWorking()
        }
    }

    /// The cover is down before the model hears, so it can put its own cover back.
    private func keepWorking() {
        close()
        onCancel?()
    }

    private func shutDownNow() {
        guard isVisible else { return }
        close()
        onShutDown?()
    }

    private func close() {
        timer?.invalidate()
        timer = nil
        asking = false
        cover.hide()
    }
}
