import Foundation

/// What the GNOME Shell extension reports about the session.
struct ShellState: Decodable {
    var idleMs: Int64
    var locked: Bool
    var displayOn: Bool
    var appId: String?
    var appName: String?

    enum CodingKeys: String, CodingKey {
        case idleMs = "idle_ms"
        case locked
        case displayOn = "display_on"
        case appId = "app_id"
        case appName = "app_name"
    }
}

/// One thing the extension draws: a full-screen cover or a dialog. See `linux/extension/extension.js`.
struct ShellSpec: Encodable, Equatable {
    struct Field: Encodable, Equatable {
        var id: String
        var label: String
        var secret: Bool
    }
    struct Button: Encodable, Equatable {
        var id: String
        var label: String
        var `default` = false
    }
    var id: String
    var kind: String
    var title: String
    var lines: [String] = []
    var sinceMs: Int64? = nil
    var elapsedLabel: String? = nil
    var countdownMs: Int64? = nil
    var fields: [Field] = []
    var buttons: [Button] = []
    var error: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, kind, title, lines, fields, buttons, error
        case sinceMs = "since_ms"
        case elapsedLabel = "elapsed_label"
        case countdownMs = "countdown_ms"
    }

    /// Nil fields are sent as null, which the extension reads as "none".
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind, forKey: .kind)
        try c.encode(title, forKey: .title)
        try c.encode(lines, forKey: .lines)
        try c.encode(sinceMs, forKey: .sinceMs)
        try c.encode(elapsedLabel, forKey: .elapsedLabel)
        try c.encode(countdownMs, forKey: .countdownMs)
        try c.encode(fields, forKey: .fields)
        try c.encode(buttons, forKey: .buttons)
        try c.encode(error, forKey: .error)
    }
}

/// The top-bar menu. Items with `items` are submenus; `checked` nil means no check mark.
struct ShellMenu: Encodable, Equatable {
    struct Item: Encodable, Equatable {
        var id: String
        var label: String
        var checked: Bool? = nil
        var enabled = true
        var items: [Item]? = nil

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(label, forKey: .label)
            try c.encode(checked, forKey: .checked)
            try c.encode(enabled, forKey: .enabled)
            try c.encode(items, forKey: .items)
        }
        enum CodingKeys: String, CodingKey { case id, label, checked, enabled, items }
    }
    var label: String?
    var fraction: Double?
    var lines: [String]
    var items: [Item]
    var separatorsBefore: [String]

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(label, forKey: .label)
        try c.encode(fraction, forKey: .fraction)
        try c.encode(lines, forKey: .lines)
        try c.encode(items, forKey: .items)
        try c.encode(separatorsBefore, forKey: .separatorsBefore)
    }
    enum CodingKeys: String, CodingKey {
        case label, fraction, lines, items
        case separatorsBefore = "separators_before"
    }
}

/// Talks to the extension on the session bus through the `gdbus` command. The extension holds no rules:
/// it draws what it is sent and reports what was pressed. It clears everything when not called for
/// 90 seconds, so what is on the screen is sent again whenever it answers after not answering.
@MainActor
final class ShellBus {
    private static let name = "tech.joeljacob.Workholic.Shell"
    private static let path = "/tech/joeljacob/Workholic/Shell"

    /// Pressed buttons by the id of what they were on ("menu" for the top-bar menu): button id and typed fields.
    private var handlers: [String: (String, [String: String]) -> Void] = [:]
    private var shown: [String: ShellSpec] = [:]
    private var menu: ShellMenu?
    private var answered = false
    private var watcher: pid_t?

    /// The last state the extension reported. Nil while it does not answer.
    private(set) var lastState: ShellState?

    func onPressed(_ source: String, _ handler: @escaping (String, [String: String]) -> Void) {
        handlers[source] = handler
    }

    /// Listens for pressed buttons. The monitor waits for the extension when it is not running yet.
    func listen() {
        watcher = Programs.watch(["gdbus", "monitor", "--session", "--dest", Self.name]) { [weak self] line in
            self?.heard(line)
        }
    }

    func stop() {
        for id in shown.keys { _ = call("Hide", id) }
        shown = [:]
        if let watcher { Programs.stop(watcher) }
    }

    /// Asks the extension for the session's state. This call, every 20 seconds, also keeps its safety from
    /// clearing the screen.
    @discardableResult
    func state() -> ShellState? {
        guard let reply = call("State"), let json = printedStrings(reply).first,
              let state = try? JSONDecoder().decode(ShellState.self, from: Data(json.utf8)) else {
            answered = false
            lastState = nil
            return nil
        }
        lastState = state
        if !answered {
            answered = true
            sendAgain()
        }
        return state
    }

    func show(_ spec: ShellSpec) {
        guard shown[spec.id] != spec else { return }
        shown[spec.id] = spec
        send("Show", spec)
    }

    func hide(_ id: String) {
        guard shown.removeValue(forKey: id) != nil else { return }
        _ = call("Hide", id)
    }

    func setMenu(_ next: ShellMenu) {
        guard next != menu else { return }
        menu = next
        send("SetMenu", next)
    }

    private func sendAgain() {
        if let menu { send("SetMenu", menu) }
        for spec in shown.values { send("Show", spec) }
    }

    private func send(_ method: String, _ value: some Encodable) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        _ = call(method, String(decoding: data, as: UTF8.self))
    }

    /// The printed reply, or nil when the extension is not there or refused.
    private func call(_ method: String, _ args: String...) -> String? {
        let argv = [
            "gdbus", "call", "--session", "--timeout", "3", "--dest", Self.name, "--object-path", Self.path,
            "--method", "\(Self.name).\(method)",
        ] + args.map(printedString)
        let result = Programs.run(argv)
        return result.status == 0 ? result.output : nil
    }

    /// `/tech/...: tech.joeljacob.Workholic.Shell.Pressed ('menu', 'dashboard', '{}')`
    private func heard(_ line: String) {
        guard line.contains(".Pressed (") else { return }
        let parts = printedStrings(line)
        guard parts.count == 3 else { return }
        let fields = (try? JSONDecoder().decode([String: String].self, from: Data(parts[2].utf8))) ?? [:]
        handlers[parts[0]]?(parts[1], fields)
    }
}
