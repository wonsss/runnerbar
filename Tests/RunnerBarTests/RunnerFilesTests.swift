import Foundation
import Testing
@testable import RunnerBar

@Suite struct RunnerDiscoveryTests {
    @Test func findsUnlistedRunnersAndFoldsReplicas() throws {
        let root = try TemporaryFolder()
        for (folder, name) in [("app", "mac"), ("app-2", "mac-2"), ("app-3", "mac-3"), ("listed", "listed")] {
            try root.addRunner(folder, name: name)
        }
        try root.addRunner("other", name: "other", repo: "site")
        try root.write("", to: "_toolcache/readme")

        let found = RunnerDiscovery.find(in: root.path, known: [runner(id: "listed", path: root.path + "/listed")])
        #expect(found.map(\.id) == ["app", "other"])
        #expect(found.first?.replicas == 3)
        #expect(found.first?.effectiveMode == .gui)
    }

    @Test func readsARegistrationWithAByteOrderMark() throws {
        let root = try TemporaryFolder()
        try root.write("\u{FEFF}" + #"{"agentName":"mac","gitHubUrl":"https://github.com/me/app"}"#, to: ".runner")
        #expect(RunnerFiles.registration(at: root.path) == .init(name: "mac", owner: "me", repo: "app"))
    }
}

@Suite struct ShellTests {
    @Test(.timeLimit(.minutes(1))) func readsMoreThanOnePipeBuffer() {
        let result = Shell.run(["head", "-c", "300000", "/dev/zero"], timeout: 20)
        #expect(result.status == 0)
        #expect(result.output.utf8.count == 300_000)
    }

    @Test(.timeLimit(.minutes(1))) func stopsACommandThatHangs() {
        let began = Date()
        #expect(Shell.run(["sleep", "30"], timeout: 1).status == Shell.timedOut)
        #expect(Date().timeIntervalSince(began) < 10)
    }
}

/// Uses a stand-in runner folder; no real runner is involved.
@Suite struct GUIRunnerSupervisorTests {
    private func fakeRunner(_ folder: TemporaryFolder) throws -> RunnerInstance {
        try folder.write("#!/bin/bash\n\"$(dirname \"$0\")/bin/Runner.Listener\" run\n", to: "run.sh", executable: true)
        // Ends by itself, so a failing test leaves nothing behind.
        try folder.write("#!/bin/bash\ntrap 'exit 0' INT\necho up\nfor _ in $(seq 100); do sleep 0.2; done\n", to: "bin/Runner.Listener", executable: true)
        return runner(path: folder.path, mode: .gui).instances()[0]
    }

    private func listener(_ path: String) -> Int32? {
        for _ in 0..<50 {
            if let pid = RunnerFiles.listenerPID(at: path) { return pid }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return nil
    }

    @Test(.timeLimit(.minutes(1))) func restartReplacesTheListenerAndStopEndsIt() throws {
        let folder = try TemporaryFolder()
        let instance = try fakeRunner(folder)
        try folder.addRunner(".", name: "mac")
        let supervisor = GUIRunnerSupervisor()

        #expect(supervisor.start(instance).status == 0)
        let first = try #require(listener(folder.path))
        #expect(supervisor.start(instance).output == "Already running.")

        #expect(supervisor.restart(instance).status == 0)
        let second = try #require(listener(folder.path))
        #expect(first != second)
        #expect(kill(first, 0) != 0)

        #expect(supervisor.stop(instance).status == 0)
        #expect(!RunnerFiles.isAlive(at: folder.path))
        #expect(supervisor.state(instance) == .stopped)
    }

    @Test(.timeLimit(.minutes(1))) func recognizesARunnerThroughASymlink() throws {
        let folder = try TemporaryFolder()
        _ = try fakeRunner(folder)
        try folder.addRunner(".", name: "mac")
        let links = try TemporaryFolder()
        let link = links.path + "/link"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: folder.path)
        let supervisor = GUIRunnerSupervisor()
        let direct = runner(path: folder.path, mode: .gui).instances()[0]
        let linked = runner(path: link + "/", mode: .gui).instances()[0]

        #expect(supervisor.start(direct).status == 0)
        _ = try #require(listener(folder.path))
        #expect(supervisor.start(linked).output == "Already running.")
        #expect(supervisor.stop(linked).status == 0)
        #expect(!RunnerFiles.isAlive(at: folder.path))
    }

    @Test func refusesAFolderWithoutARegisteredRunner() throws {
        let folder = try TemporaryFolder()
        let instance = try fakeRunner(folder)
        #expect(GUIRunnerSupervisor().start(instance).status != 0)
        #expect(!RunnerFiles.isAlive(at: folder.path))
    }
}
