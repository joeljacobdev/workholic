import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// Runs other programs with `posix_spawn`. Foundation's `Process` spins the run loop while it waits on
/// Linux, which would run the model's timers in the middle of a call.
enum Programs {
    /// Runs `argv` to the end and returns its exit status and standard output. Standard error is dropped.
    /// `input` goes to its standard input, which is otherwise empty.
    static func run(_ argv: [String], input: String? = nil) -> (status: Int32, output: String) {
        guard let child = spawn(argv, input: input) else { return (-1, "") }
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(child.output, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            if count <= 0 { break }
            output.append(buffer, count: count)
        }
        close(child.output)
        return (wait(child.pid), String(decoding: output, as: UTF8.self))
    }

    /// Starts `argv` and hands each line of its output to `line` on the main queue, until it exits.
    /// Returns its process id, to stop it with `stop`.
    @discardableResult
    static func watch(_ argv: [String], line: @escaping @MainActor @Sendable (String) -> Void) -> pid_t? {
        guard let child = spawn(argv, input: nil) else { return nil }
        let thread = Thread {
            let reader = FileHandle(fileDescriptor: child.output, closeOnDealloc: true)
            var pending = Data()
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { break }
                pending.append(chunk)
                while let end = pending.firstIndex(of: UInt8(ascii: "\n")) {
                    let text = String(decoding: pending[pending.startIndex..<end], as: UTF8.self)
                    pending.removeSubrange(pending.startIndex...end)
                    DispatchQueue.main.async { MainActor.assumeIsolated { line(text) } }
                }
            }
            _ = wait(child.pid)
        }
        thread.start()
        return child.pid
    }

    /// Asks a program started with `watch` or `start` to end. Its reader reaps it.
    static func stop(_ pid: pid_t) {
        kill(pid, SIGTERM)
    }

    /// Starts `argv` and leaves it running, with no input or output. The caller stops and reaps it.
    static func start(_ argv: [String]) -> pid_t? {
        guard let child = spawn(argv, input: nil) else { return nil }
        close(child.output)
        return child.pid
    }

    /// Waits for a program started with `start` after stopping it.
    @discardableResult
    static func wait(_ pid: pid_t) -> Int32 {
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 {
            if errno != EINTR { return -1 }
        }
        // Exited normally: the code. Killed by a signal: -1.
        return (status & 0x7f) == 0 ? (status >> 8) & 0xff : -1
    }

    /// A pipe whose ends other children do not inherit (`pipe2` is not visible to Swift here).
    private static func closingPipe(_ ends: inout [Int32]) -> Bool {
        guard pipe(&ends) == 0 else { return false }
        for fd in ends { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        return true
    }

    private static func spawn(_ argv: [String], input: String?) -> (pid: pid_t, output: Int32)? {
        var out: [Int32] = [0, 0]
        guard closingPipe(&out) else { return nil }
        var inPipe: [Int32] = [-1, -1]
        if input != nil, !closingPipe(&inPipe) {
            close(out[0]); close(out[1])
            return nil
        }
        var actions = posix_spawn_file_actions_t()
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        if input != nil {
            posix_spawn_file_actions_adddup2(&actions, inPipe[0], 0)
        } else {
            posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        }
        posix_spawn_file_actions_adddup2(&actions, out[1], 1)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)

        var cArgs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
        defer { for arg in cArgs { free(arg) } }
        var pid: pid_t = 0
        let result = posix_spawnp(&pid, argv[0], &actions, nil, &cArgs, environ)
        close(out[1])
        if input != nil { close(inPipe[0]) }
        guard result == 0 else {
            close(out[0])
            if input != nil { close(inPipe[1]) }
            return nil
        }
        if let input {
            // Small inputs only (a password): the pipe holds them without the child reading first.
            let bytes = Array(input.utf8)
            _ = bytes.withUnsafeBufferPointer { write(inPipe[1], $0.baseAddress, $0.count) }
            close(inPipe[1])
        }
        return (pid, out[0])
    }
}

/// The strings in a value `gdbus` printed, in order: `('a', "it's")` gives `["a", "it's"]`.
func printedStrings(_ text: String) -> [String] {
    var strings: [String] = []
    var chars = text.unicodeScalars.makeIterator()
    while let c = chars.next() {
        guard c == "'" || c == "\"" else { continue }
        var value = String.UnicodeScalarView()
        while let d = chars.next(), d != c {
            guard d == "\\", let e = chars.next() else {
                value.append(d)
                continue
            }
            switch e {
            case "n": value.append("\n")
            case "t": value.append("\t")
            case "r": value.append("\r")
            case "a": value.append("\u{07}")
            case "b": value.append("\u{08}")
            case "f": value.append("\u{0C}")
            case "v": value.append("\u{0B}")
            case "u", "U":
                var hex = ""
                for _ in 0..<(e == "u" ? 4 : 8) { if let h = chars.next() { hex.unicodeScalars.append(h) } }
                if let code = UInt32(hex, radix: 16), let scalar = Unicode.Scalar(code) { value.append(scalar) }
            default: value.append(e)
            }
        }
        strings.append(String(value))
    }
    return strings
}

/// A string as `gdbus` reads an argument: quoted, so text that happens to look like another value stays text.
func printedString(_ text: String) -> String {
    var out = "'"
    for scalar in text.unicodeScalars {
        switch scalar {
        case "\\": out += "\\\\"
        case "'": out += "\\'"
        case "\n": out += "\\n"
        default: out.unicodeScalars.append(scalar)
        }
    }
    return out + "'"
}
