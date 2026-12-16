import Foundation

/// Takes one runner off GitHub and off this Mac: stop it, delete its GitHub registration,
/// remove its login service, move its folder to the Trash.
///
/// The folder goes last because it holds the registration's ID. When a step fails,
/// everything after it is untouched and the removal can simply be run again.
struct RunnerRemoval: Sendable {
    enum Failure: Error {
        /// Nothing was changed, or the runner is still running.
        case notRemoved(String)
        /// Stopped, but GitHub did not confirm that the registration is gone.
        case stillOnGitHub(String)
    }

    var gitHub: @Sendable ([String]) -> ShellResult = { Shell.run(["gh", "api"] + $0, timeout: 30) }
    var trash: @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    var home = FileManager.default.homeDirectoryForCurrentUser.path
    var retryDelay: TimeInterval = 3

    func remove(_ instance: RunnerInstance, unregister: Bool = true) throws {
        let path = instance.runnerPath
        guard FileManager.default.fileExists(atPath: path) else { return }
        if let reason = reasonToKeepFolder(path) { throw Failure.notRemoved(reason) }

        try stop(instance)
        if unregister, RunnerFiles.isConfigured(at: path) {
            guard let registration = RunnerFiles.registration(at: path) else {
                throw Failure.stillOnGitHub("The registration in \(path)/.runner cannot be read.")
            }
            try deleteFromGitHub(registration)
        }
        do {
            try removeService(at: path)
            let folder = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            try trash(folder)
            // A link to the folder would be left pointing nowhere.
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil {
                try FileManager.default.removeItem(atPath: path)
            }
        } catch {
            throw Failure.notRemoved(error.localizedDescription)
        }
    }

    /// True when every folder of `runner` also belongs to another entry, so removing its
    /// files would take away a runner that entry still manages.
    static func isDuplicate(_ runner: RunnerConfig, among runners: [RunnerConfig]) -> Bool {
        func folders(_ runner: RunnerConfig) -> [String] {
            runner.instances().map { URL(fileURLWithPath: $0.runnerPath).resolvingSymlinksInPath().path }
        }
        let others = Set(runners.filter { $0.id != runner.id }.flatMap(folders))
        return folders(runner).allSatisfy(others.contains)
    }

    /// The path comes from a config file people edit by hand, so look before moving it.
    func reasonToKeepFolder(_ path: String) -> String? {
        let files = FileManager.default
        let folder = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let homeFolder = URL(fileURLWithPath: home).resolvingSymlinksInPath().path
        if (homeFolder + "/").hasPrefix(folder == "/" ? "/" : folder + "/") {
            return L("\(path)에는 홈 폴더가 들어 있어요.", "\(path) contains your home folder.")
        }
        guard files.fileExists(atPath: folder + "/config.sh"), files.fileExists(atPath: folder + "/bin/Runner.Listener") else {
            return L("\(path)은(는) 러너 폴더가 아닌 것 같아요.", "\(path) does not look like a runner folder.")
        }
        if files.fileExists(atPath: folder + "/.git") {
            return L("\(path)은(는) Git 저장소이기도 해요.", "\(path) is also a Git repository.")
        }
        let children = (try? files.contentsOfDirectory(atPath: folder)) ?? []
        if let nested = children.first(where: { files.fileExists(atPath: "\(folder)/\($0)/config.sh") }) {
            return L("\(path) 안에 다른 러너(\(nested))가 있어요.", "\(path) contains another runner (\(nested)).")
        }
        return nil
    }

    // MARK: - Steps

    private func stop(_ instance: RunnerInstance) throws {
        let path = instance.runnerPath
        // Unload the service first, or launchd could start the runner again.
        if RunnerFiles.hasService(at: path) { _ = Shell.run(["./svc.sh", "stop"], cwd: path, timeout: 60) }
        let stopped = GUIRunnerSupervisor.shared.stop(instance)
        guard stopped.status == 0 else { throw Failure.notRemoved(stopped.output) }
        // A job may need a moment to wind down after its listener is gone.
        let deadline = Date().addingTimeInterval(30)
        while RunnerFiles.isRunningJob(at: path) {
            guard Date() < deadline else {
                throw Failure.notRemoved(L("실행 중이던 작업이 아직 끝나지 않았어요.", "The job it was running has not ended yet."))
            }
            Thread.sleep(forTimeInterval: 0.3)
        }
    }

    /// Deletes by ID, never by name: another Mac may have registered the same name since.
    private func deleteFromGitHub(_ registration: RunnerFiles.Registration) throws {
        guard let id = registration.id else { throw Failure.stillOnGitHub("No runner ID in .runner.") }
        var output = ""
        for attempt in 0..<10 {
            if attempt > 0 { Thread.sleep(forTimeInterval: retryDelay) }
            let result = gitHub(["-X", "DELETE", "repos/\(registration.owner)/\(registration.repo)/actions/runners/\(id)"])
            // Also succeeds when the registration was already gone.
            if result.status == 0 { return }
            output = result.output
            // 422: GitHub still thinks the runner is busy with the job that was just stopped.
            guard output.contains("HTTP 422") else { break }
        }
        throw Failure.stillOnGitHub(output)
    }

    private func removeService(at path: String) throws {
        guard let text = try? String(contentsOfFile: path + "/.service", encoding: .utf8) else { return }
        let plist = URL(fileURLWithPath: text.trimmingCharacters(in: .whitespacesAndNewlines))
        let name = plist.deletingPathExtension().lastPathComponent
        guard name.hasPrefix("actions.runner."), plist.pathExtension == "plist",
              plist.deletingLastPathComponent().path == home + "/Library/LaunchAgents" else { return }
        let files = FileManager.default
        if files.fileExists(atPath: plist.path) { try files.removeItem(at: plist) }
        let logs = URL(fileURLWithPath: "\(home)/Library/Logs/\(name)")
        if files.fileExists(atPath: logs.path) { try trash(logs) }
    }
}
