import AppKit
import Foundation

/// A small window over everything, covers included: the Mac shuts down when the count reaches zero
/// unless Cancel is pressed. Esc and Return both cancel, so a stray key never shuts down early.
@MainActor
final class ShutdownWarning: NSObject {
    var onCancel: (() -> Void)?
    var onShutDown: (() -> Void)?
    private var panel: NSPanel?
    private var timer: Timer?
    private var remaining = 0
    private let countLabel = NSTextField(labelWithString: "")

    var isVisible: Bool { panel != nil }

    func show(seconds: Int, reason: String) {
        guard panel == nil else { return }
        remaining = seconds
        let panel = WarningPanel(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 150),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        panel.title = "Scheduled shutdown"
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.onEscape = { [weak self] in self?.cancelPressed() }

        countLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        let detail = NSTextField(wrappingLabelWithString: "\(reason) Unsaved work in open apps can stop it.")
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = .secondaryLabelColor
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelPressed))
        cancel.keyEquivalent = "\r"
        let now = NSButton(title: "Shut Down Now", target: self, action: #selector(shutDownPressed))
        let buttons = NSStackView(views: [now, cancel])
        let stack = NSStackView(views: [countLabel, detail, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            detail.widthAnchor.constraint(equalToConstant: 340),
        ])
        panel.contentView = content
        panel.center()
        self.panel = panel
        render()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)

        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.second() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    @objc private func cancelPressed() {
        close()
        onCancel?()
    }

    @objc private func shutDownPressed() {
        close()
        onShutDown?()
    }

    private func second() {
        remaining -= 1
        if remaining <= 0 {
            shutDownPressed()
        } else {
            render()
        }
    }

    private func render() {
        countLabel.stringValue = "This Mac shuts down in \(remaining) s"
    }

    private func close() {
        timer?.invalidate()
        timer = nil
        panel?.orderOut(nil)
        panel = nil
    }
}

/// A panel with no close button still gets Esc as `cancelOperation`.
private final class WarningPanel: NSPanel {
    var onEscape: (() -> Void)?

    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) { onEscape?() }
}
