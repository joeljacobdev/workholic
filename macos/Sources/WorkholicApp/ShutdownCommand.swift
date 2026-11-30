import Foundation
import WorkholicCore

/// The daily scheduled shutdown comes from the account's day plan, kept by `PlanStore`.
enum ShutdownSchedule {
    /// Scripts the schedule may name. They live only on this Mac, with any credentials they need.
    static var commandsFolder: URL {
        LocalMachine.folder.appendingPathComponent("commands", isDirectory: true)
    }
}

enum ShutdownCommandResult: Sendable {
    case printed(String)
    case failed(String)
}

/// The login shell scripts run through: zsh on a Mac, the user's own shell on Linux.
private var loginShell: String {
    #if os(Linux)
    ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/sh"
    #else
    "/bin/zsh"
    #endif
}

/// Runs the named script from the commands folder through a login shell, so PATH matches Terminal's.
/// The path goes in as `$0`, never as shell text. It gets no input and only standard output is read.
/// Past the time limit it is stopped and counts as failed.
func runShutdownCommand(_ name: String, timeout: TimeInterval = 30) async -> ShutdownCommandResult {
    guard isScriptName(name) else { return .failed("\"\(name)\" is not a script name") }
    let folder = ShutdownSchedule.commandsFolder
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let script = folder.appendingPathComponent(name).path
    guard FileManager.default.isExecutableFile(atPath: script) else {
        return .failed("\"\(name)\" is missing or not executable in the commands folder")
    }
    let shell = loginShell
    return await withCheckedContinuation { continuation in
        DispatchQueue.global().async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: shell)
            process.arguments = ["-lc", "exec \"$0\"", script]
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                continuation.resume(returning: .failed("could not start"))
                return
            }
            let stop = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: stop)
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            stop.cancel()
            if process.terminationReason == .uncaughtSignal {
                continuation.resume(returning: .failed("timed out or was stopped"))
            } else if process.terminationStatus != 0 {
                continuation.resume(returning: .failed("exited with \(process.terminationStatus)"))
            } else {
                continuation.resume(returning: .printed(String(decoding: data, as: UTF8.self)))
            }
        }
    }
}
