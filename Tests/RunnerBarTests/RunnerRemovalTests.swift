import Foundation
import Testing
@testable import RunnerBar

/// Everything happens in scratch folders: a stand-in runner, GitHub and Trash.
@Suite struct RunnerRemovalTests {
    /// Records what was asked of GitHub and moved to the Trash.
    private final class Log: @unchecked Sendable {
        var gitHub: [String] = []
        var trashed: [String] = []
    }

    private let root: TemporaryFolder
    private let log = Log()
    private var path: String { root.path + "/runners/app" }

    init() throws {
        root = try TemporaryFolder()
        try root.write("#!/bin/bash\n\"$(dirname \"$0\")/bin/Runner.Listener\" run\n", to: "runners/app/run.sh", executable: true)
        try root.write("#!/bin/bash\ntrap 'exit 0' INT\nfor _ in $(seq 100); do sleep 0.2; done\n", to: "runners/app/bin/Runner.Listener", executable: true)
        try root.write("", to: "runners/app/config.sh")
        try root.write(#"{"agentId":7,"agentName":"mac","gitHubUrl":"https://github.com/me/app"}"#, to: "runners/app/.runner")
    }

    private func removal(_ answer: @escaping @Sendable ([String]) -> ShellResult = { _ in ShellResult(status: 0, output: "") }) -> RunnerRemoval {
        let log = log
        return RunnerRemoval(
            gitHub: { log.gitHub.append($0.joined(separator: " ")); return answer($0) },
            trash: { log.trashed.append($0.lastPathComponent); try FileManager.default.removeItem(at: $0) },
            home: root.path, retryDelay: 0
        )
    }

    private func instance(_ path: String? = nil) -> RunnerInstance { runner(path: path ?? self.path, mode: .gui).instances()[0] }
    private func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    @Test(.timeLimit(.minutes(1))) func stopsUnregistersAndTrashes() throws {
        #expect(GUIRunnerSupervisor.shared.start(instance()).status == 0)
        for _ in 0..<50 where RunnerFiles.listenerPID(at: path) == nil { Thread.sleep(forTimeInterval: 0.1) }
        #expect(RunnerFiles.isAlive(at: path))

        try removal().remove(instance())
        #expect(!RunnerFiles.isAlive(at: path))
        #expect(log.gitHub == ["-X DELETE repos/me/app/actions/runners/7"])
        #expect(log.trashed == ["app"])
        #expect(!exists(path))
    }

    @Test func waitsWhileGitHubStillSeesAJob() throws {
        let log = log
        try removal { _ in
            log.gitHub.count < 3 ? ShellResult(status: 1, output: "gh: is currently running a job (HTTP 422)") : ShellResult(status: 0, output: "")
        }.remove(instance())
        #expect(log.gitHub.count == 3)
        #expect(!exists(path))
    }

    @Test func keepsTheFilesWhenGitHubRefuses() throws {
        // 404: the repository is gone or this account may not see it.
        for answer in ["gh: Not Found (HTTP 404)", "gh: Forbidden (HTTP 403)", "error connecting to api.github.com"] {
            let error = #expect(throws: RunnerRemoval.Failure.self) {
                try removal { _ in ShellResult(status: 1, output: answer) }.remove(instance())
            }
            guard case .stillOnGitHub = error else { Issue.record("\(String(describing: error))"); continue }
            #expect(exists(path + "/.runner"))
        }
        #expect(log.trashed.isEmpty)

        let asked = log.gitHub.count
        try removal().remove(instance(), unregister: false)
        #expect(log.gitHub.count == asked)
        #expect(!exists(path))
    }

    @Test func leavesGitHubAloneWithoutARegistration() throws {
        try FileManager.default.removeItem(atPath: path + "/.runner")
        try removal().remove(instance())
        #expect(log.gitHub.isEmpty)
        #expect(!exists(path))
        try removal().remove(instance()) // nothing left: fine
    }

    @Test func removesTheLoginServiceAndItsLogs() throws {
        let plist = root.path + "/Library/LaunchAgents/actions.runner.me-app.mac.plist"
        try root.write("", to: "Library/LaunchAgents/actions.runner.me-app.mac.plist")
        try root.write("", to: "Library/Logs/actions.runner.me-app.mac/stdout.log")
        try root.write(plist + "\n", to: "runners/app/.service")
        try root.write("#!/bin/bash\n", to: "runners/app/svc.sh", executable: true)
        try removal().remove(instance())
        #expect(!exists(plist))
        #expect(log.trashed == ["actions.runner.me-app.mac", "app"])
    }

    @Test func doesNotDeleteAnUnrelatedServiceFile() throws {
        try root.write("", to: "Library/LaunchAgents/com.example.plist")
        try root.write(root.path + "/Library/LaunchAgents/com.example.plist", to: "runners/app/.service")
        try removal().remove(instance())
        #expect(exists(root.path + "/Library/LaunchAgents/com.example.plist"))
    }

    @Test func removesALinkTogetherWithItsFolder() throws {
        let link = root.path + "/link"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: path)
        try removal().remove(instance(link))
        #expect(!exists(path))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link)) == nil)
    }

    @Test func refusesFoldersThatHoldMoreThanARunner() throws {
        try root.write("", to: "config.sh")
        try root.write("", to: "bin/Runner.Listener")
        try root.write("", to: "runners/config.sh")
        try root.write("", to: "runners/bin/Runner.Listener")
        try root.write("", to: "runners/app/.git/HEAD")
        // The home folder, a folder with another runner in it, a checkout, and some other folder.
        for folder in [root.path, root.path + "/runners", path, path + "/bin", "/"] {
            #expect(throws: RunnerRemoval.Failure.self) { try removal().remove(instance(folder)) }
        }
        #expect(log.gitHub.isEmpty)
        #expect(log.trashed.isEmpty)
    }

    @Test func findsAnEntryThatOnlyRepeatsAnother() {
        let group = runner(id: "app", path: root.path + "/runners/app", replicas: 3)
        let repeated = runner(id: "app-2", path: root.path + "/runners/app-2")
        let all = [group, repeated]
        #expect(RunnerRemoval.isDuplicate(repeated, among: all))
        #expect(!RunnerRemoval.isDuplicate(group, among: all))
        #expect(!RunnerRemoval.isDuplicate(repeated, among: [repeated]))
    }
}
