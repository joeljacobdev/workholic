import AppKit
import WorkholicApp
import WorkholicCore

/// Settings while logged out, when there is no account page: the daily limit, the shutdown, and
/// this Mac's Pause settings. Nothing is stored until Save, since a wrong shutdown does harm.
@MainActor
final class LocalSettingsWindow: NSObject, NSWindowDelegate, LocalSettingsShowing {
    /// Returns why the values cannot be saved, or nil once saved.
    var onSave: ((LocalSettingsValues) -> String?)?
    var onBreakSettings: (() -> Void)?
    private var window: NSWindow?
    private let limitHours = NSTextField(string: "")
    private let limitMinutes = NSTextField(string: "")
    private let shutdownPopUp = NSPopUpButton()
    private let timePicker = NSDatePicker()
    private let delayField = NSTextField(string: "")
    private let scriptField = NSTextField(string: "")
    private let lockBox = NSButton(checkboxWithTitle: "Lock Pause with this Mac’s password", target: nil, action: nil)
    private let waitField = NSTextField(string: "")
    private let loginBox = NSButton(checkboxWithTitle: "Open Workholic at login", target: nil, action: nil)
    private let status = NSTextField(wrappingLabelWithString: "")
    private var timeRow: NSGridRow?
    private var delayRow: NSGridRow?
    private var scriptRow: NSGridRow?

    private static let kinds: [(String, AccountPlan.Shutdown)] = [
        ("Off", .off), ("After the limit", .planEnd), ("At a set time", .time),
    ]

    func show(_ values: LocalSettingsValues) {
        if window == nil { build() }
        fill(values)
        window?.center()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }

    private func fill(_ values: LocalSettingsValues) {
        let minutes = (values.limitMs ?? 0) / 60_000
        limitHours.stringValue = String(minutes / 60)
        limitMinutes.stringValue = String(minutes % 60)
        let index = Self.kinds.firstIndex { $0.1 == values.shutdown.shutdown } ?? 0
        shutdownPopUp.selectItem(at: index)
        let at = values.shutdown.at ?? 21 * 60
        timePicker.dateValue = Calendar.current.date(bySettingHour: at / 60, minute: at % 60, second: 0, of: Date()) ?? Date()
        delayField.stringValue = String(values.shutdown.delayMinutes)
        scriptField.stringValue = values.shutdown.command ?? ""
        lockBox.state = values.pauseLocks ? .on : .off
        waitField.stringValue = String(values.pauseWaitSeconds)
        loginBox.state = values.openAtLogin ? .on : .off
        status.stringValue = ""
        showShutdownRows()
    }

    private func build() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 400),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Workholic Settings"
        window.delegate = self
        window.isReleasedWhenClosed = false

        let top = NSTextField(wrappingLabelWithString: "Not logged in. These settings stay on this Mac.")
        top.textColor = .secondaryLabelColor

        for field in [limitHours, limitMinutes, delayField] {
            field.alignment = .right
            field.widthAnchor.constraint(equalToConstant: 48).isActive = true
        }
        waitField.alignment = .right
        waitField.widthAnchor.constraint(equalToConstant: 64).isActive = true
        scriptField.placeholderString = "Script name"
        scriptField.widthAnchor.constraint(equalToConstant: 200).isActive = true
        let limit = row([limitHours, label("h"), limitMinutes, label("m"), note("0 h 0 m is no limit")])

        shutdownPopUp.addItems(withTitles: Self.kinds.map(\.0))
        shutdownPopUp.target = self
        shutdownPopUp.action = #selector(showShutdownRows)
        timePicker.datePickerElements = .hourMinute
        timePicker.datePickerStyle = .textFieldAndStepper
        let delay = row([delayField, label("minutes")])
        let wait = row([waitField, label("seconds")])

        let grid = NSGridView(views: [
            [label("Daily limit"), limit],
            [label("Shut down"), shutdownPopUp],
            [label("Time"), timePicker],
            [label("Wait after the limit"), delay],
            [label("Script (optional)"), scriptField],
            [NSGridCell.emptyContentView, lockBox],
            [label("Pause buttons wait"), wait],
            [NSGridCell.emptyContentView, loginBox],
        ])
        grid.rowSpacing = 12
        grid.columnSpacing = 10
        grid.column(at: 0).xPlacement = .trailing
        for index in 0..<grid.numberOfRows {
            grid.row(at: index).yPlacement = .center
        }
        timeRow = grid.row(at: 2)
        delayRow = grid.row(at: 3)
        scriptRow = grid.row(at: 4)

        status.textColor = .systemRed
        let breaks = NSButton(title: "Break settings…", target: self, action: #selector(openBreaks))
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel))
        cancel.keyEquivalent = "\u{1b}"
        let save = NSButton(title: "Save", target: self, action: #selector(save))
        save.keyEquivalent = "\r"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [breaks, spacer, cancel, save])
        buttons.orientation = .horizontal

        let stack = NSStackView(views: [top, grid, status, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 18, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -48),
            status.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -48),
            content.widthAnchor.constraint(equalToConstant: 480),
        ])
        window.contentView = content
        self.window = window
    }

    /// The time shows for a set time, the wait for after the limit, the script for either.
    @objc private func showShutdownRows() {
        let kind = Self.kinds[max(0, shutdownPopUp.indexOfSelectedItem)].1
        timeRow?.isHidden = kind != .time
        delayRow?.isHidden = kind != .planEnd
        scriptRow?.isHidden = kind == .off
    }

    @objc private func save() {
        guard let values = read() else { return }
        if let problem = onSave?(values) {
            status.stringValue = problem
            return
        }
        close()
    }

    @objc private func cancel() {
        close()
    }

    @objc private func openBreaks() {
        onBreakSettings?()
    }

    /// The form's values, or nil with the reason shown when a number does not read.
    private func read() -> LocalSettingsValues? {
        guard let hours = Int(limitHours.stringValue.trimmed), let minutes = Int(limitMinutes.stringValue.trimmed),
              hours >= 0, (0..<60).contains(minutes), hours * 60 + minutes <= 24 * 60 else {
            status.stringValue = "The daily limit is hours (0–24) and minutes (0–59)."
            return nil
        }
        guard let wait = Int(waitField.stringValue.trimmed), (0...longestButtonWaitSeconds).contains(wait) else {
            status.stringValue = "Pause buttons wait 0 to \(longestButtonWaitSeconds) seconds."
            return nil
        }
        let kind = Self.kinds[max(0, shutdownPopUp.indexOfSelectedItem)].1
        var shutdown = AccountPlan.MacShutdown(shutdown: kind)
        switch kind {
        case .off:
            break
        case .time:
            let parts = Calendar.current.dateComponents([.hour, .minute], from: timePicker.dateValue)
            shutdown.at = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        case .planEnd:
            guard let delay = Int(delayField.stringValue.trimmed), (0...720).contains(delay) else {
                status.stringValue = "The wait after the limit is 0 to 720 minutes."
                return nil
            }
            shutdown.delayMinutes = delay
        }
        let script = scriptField.stringValue.trimmed
        if kind != .off, !script.isEmpty {
            guard isScriptName(script) else {
                status.stringValue = "The script is a file name in the commands folder, such as last-meeting-end."
                return nil
            }
            shutdown.command = script
        }
        let total = hours * 60 + minutes
        return LocalSettingsValues(
            limitMs: total > 0 ? Int64(total) * 60_000 : nil,
            shutdown: shutdown,
            pauseLocks: lockBox.state == .on,
            pauseWaitSeconds: wait,
            openAtLogin: loginBox.state == .on
        )
    }

    private func label(_ text: String) -> NSTextField {
        NSTextField(labelWithString: text)
    }

    private func note(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.textColor = .secondaryLabelColor
        return field
    }

    private func row(_ views: [NSView]) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.spacing = 6
        return stack
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
