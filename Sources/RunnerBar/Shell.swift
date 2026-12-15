import Foundation

enum Shell {
    /// Exit status reported when `timeout` expired and the command was killed.
    static let timedOut: Int32 = 124

    /// Output is drained while the command runs: waiting for exit first would
    /// deadlock as soon as the command writes more than one pipe buffer (64 KB).
    static func run(
        _ arguments: [String],
        cwd: String? = nil,
        unsetEnvironmentKeys: [String] = [],
        timeout: TimeInterval? = nil
    ) -> ShellResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = arguments
        var environment = childEnvironment()
        for key in unsetEnvironmentKeys {
            environment.removeValue(forKey: key)
        }
        process.environment = environment
        if let cwd {
            process.currentDirectoryURL = URL(fileURLWithPath: cwd)
        }

        let pipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe

        let output = OutputBuffer()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                output.finish()
            } else {
                output.append(chunk)
            }
        }
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }

        do {
            try process.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            return ShellResult(status: 127, output: error.localizedDescription)
        }

        var didTimeOut = false
        if let timeout, exited.wait(timeout: .now() + timeout) == .timedOut {
            didTimeOut = true
            process.terminate()
            if exited.wait(timeout: .now() + 3) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                exited.wait()
            }
        } else if timeout == nil {
            exited.wait()
        }

        // A daemon started by the command can keep the pipe open forever, so
        // give the remaining output a moment instead of waiting for EOF.
        output.waitForEnd(timeout: 1)
        pipe.fileHandleForReading.readabilityHandler = nil

        if didTimeOut {
            return ShellResult(status: timedOut, output: "Timed out after \(Int(timeout ?? 0))s: \(arguments.joined(separator: " "))")
        }
        return ShellResult(status: process.terminationStatus, output: output.text)
    }

    static func runScript(_ script: String, cwd: String? = nil) -> ShellResult {
        run(["bash", "-lc", script], cwd: cwd)
    }

    static func quote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    /// The app's own environment plus the places Homebrew and user tools live.
    static func childEnvironment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let fallbackPath = [
            "\(home)/.local/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin"
        ].joined(separator: ":")
        environment["PATH"] = [environment["PATH"], fallbackPath].compactMap(\.self).joined(separator: ":")
        environment["HOME"] = home
        return environment
    }
}

private final class OutputBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private let ended = DispatchSemaphore(value: 0)
    private var data = Data()

    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        lock.unlock()
    }

    func finish() { ended.signal() }

    func waitForEnd(timeout: TimeInterval) {
        _ = ended.wait(timeout: .now() + timeout)
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }
}
