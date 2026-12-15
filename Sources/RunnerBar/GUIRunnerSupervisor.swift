import Foundation

/// Runs `gui`-mode runners by launching `./run.sh` from RunnerBar.
///
/// Why: RunnerBar is a menu-bar app, so it runs in the logged-in **GUI (Aqua) session**.
/// A process it spawns inherits that session — which iOS Simulator / UI test jobs
/// require. GitHub's `svc.sh` LaunchAgent instead creates its own session without GUI
/// access, where Simulator apps mis-initialize (e.g. New Architecture TurboModules don't
/// register → "RNGoogleSignin could not be found"). See `RunnerMode`.
///
/// The runner outlives RunnerBar: `run.sh` gets its own process group, nothing is stopped
/// on quit, and the next launch finds the running listener again by its path. Restarting or
/// updating RunnerBar therefore never cuts off a job.
final class GUIRunnerSupervisor: @unchecked Sendable {
    static let shared = GUIRunnerSupervisor()

    /// Serialises start/stop so a double click cannot launch a runner twice.
    private let lock = NSLock()

    /// How long a listener gets to cancel its job and say goodbye to GitHub.
    private let stopTimeout: TimeInterval = 30

    func start(_ instance: RunnerInstance) -> ShellResult {
        lock.lock()
        defer { lock.unlock() }
        return launch(instance)
    }

    func stop(_ instance: RunnerInstance) -> ShellResult {
        lock.lock()
        defer { lock.unlock() }
        return shutDown(instance)
    }

    func restart(_ instance: RunnerInstance) -> ShellResult {
        lock.lock()
        defer { lock.unlock() }
        let stopped = shutDown(instance)
        guard stopped.status == 0 else { return stopped }
        return launch(instance)
    }

    func state(_ instance: RunnerInstance) -> ServiceState {
        RunnerFiles.isAlive(at: instance.runnerPath) ? .started : .stopped
    }

    static func logPath(for runnerPath: String) -> String {
        runnerPath + "/_diag/runnerbar-gui.log"
    }

    // MARK: - Helpers

    private func launch(_ instance: RunnerInstance) -> ShellResult {
        if RunnerFiles.isAlive(at: instance.runnerPath) {
            return ShellResult(status: 0, output: "Already running.")
        }
        let runScript = instance.runnerPath + "/run.sh"
        guard FileManager.default.isExecutableFile(atPath: runScript) else {
            return ShellResult(status: 127, output: "run.sh not found or not executable at \(runScript)")
        }
        guard RunnerFiles.isConfigured(at: instance.runnerPath) else {
            return ShellResult(status: 126, output: "No runner is registered in \(instance.runnerPath).")
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: runScript)
        process.currentDirectoryURL = URL(fileURLWithPath: instance.runnerPath)
        var environment = Shell.childEnvironment()
        // The runner's actions/checkout configures git auth via a token header; make sure
        // git never falls back to an interactive credential prompt (which would fail headless).
        environment["GIT_TERMINAL_PROMPT"] = "0"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        if let log = openLog(for: instance) {
            process.standardOutput = log
            process.standardError = log
        }
        do {
            try process.run()
        } catch {
            return ShellResult(status: 127, output: "Failed to launch run.sh: \(error.localizedDescription)")
        }
        return ShellResult(status: 0, output: "Started (pid \(process.processIdentifier)).")
    }

    /// Signals the listener itself. `run.sh` does not pass SIGINT on, so signalling only the
    /// script would leave the listener running. Once the listener exits, the scripts follow.
    private func shutDown(_ instance: RunnerInstance) -> ShellResult {
        let path = instance.runnerPath
        guard RunnerFiles.isAlive(at: path) else { return ShellResult(status: 0, output: "Not running.") }
        for signal in [SIGINT, SIGTERM, SIGKILL] {
            if let pid = RunnerFiles.listenerPID(at: path) { kill(pid, signal) }
            let deadline = Date().addingTimeInterval(signal == SIGINT ? stopTimeout : 8)
            while Date() < deadline {
                if !RunnerFiles.isAlive(at: path) { return ShellResult(status: 0, output: "Stopped.") }
                Thread.sleep(forTimeInterval: 0.3)
            }
        }
        return ShellResult(status: 1, output: "The runner at \(path) did not stop.")
    }

    private func openLog(for instance: RunnerInstance) -> FileHandle? {
        let path = Self.logPath(for: instance.runnerPath)
        let files = FileManager.default
        try? files.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        // Keep history across restarts; start over once it gets large.
        let size = (try? files.attributesOfItem(atPath: path))?[.size] as? Int ?? 0
        if !files.fileExists(atPath: path) || size > 5_000_000 {
            files.createFile(atPath: path, contents: nil)
        }
        // O_APPEND: the previous listener may still be writing its last lines.
        let descriptor = open(path, O_WRONLY | O_APPEND | O_CLOEXEC)
        return descriptor < 0 ? nil : FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }
}
