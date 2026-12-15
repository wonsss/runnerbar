import Foundation
import Testing
@testable import RunnerBar

@Suite struct DashboardBuilderTests {
    private func builder(_ snapshots: [RunnerSnapshot] = [], hangs: [QueueHang] = []) -> DashboardBuilder {
        var config = RunnerBarConfig.initial
        config.runners = snapshots.map(\.parent)
        let report = MonitorReport(
            snapshots: snapshots,
            power: PowerSnapshot(),
            health: MachineHealth(colimaInstalled: false),
            hangs: hangs, found: []
        )
        return DashboardBuilder(config: config, report: report, checkedAt: Date())
    }

    @Test func showsTheStateAPersonWouldExpect() {
        let b = builder()
        #expect(b.state(snapshot()) == .idle)
        #expect(b.state(snapshot(github: "offline", runsJob: true)) == .busy)
        #expect(b.state(snapshot(service: .stopped, github: "offline")) == .stopped)
        #expect(b.state(snapshot(github: "offline")) == .offline)
        #expect(b.state(snapshot(github: nil, reachable: false)) == .unknown)
        #expect(b.state(snapshot(service: .notInstalled, github: nil, registration: .missingOnThisMac)) == .notRegistered)
        #expect(b.state(snapshot(github: nil, registration: .missingOnGitHub)) == .missingOnGitHub)
    }

    @Test func aRunnerStartedByHandIsNotAProblemYet() {
        var b = builder()
        b.connecting = ["app#1"]
        #expect(b.state(snapshot(github: "offline")) == .changing)
        b.hasGivenUp = { _ in true }
        #expect(b.state(snapshot(github: "offline")) == .offline)
        #expect(b.state(snapshot()) == .idle)
    }

    @Test func recoveryShowsTheAttempt() {
        var b = builder()
        b.restartAttempt = { _ in 2 }
        #expect(b.state(snapshot(github: "offline")) == .recovering(attempt: 2, max: 3))
    }

    @Test func runnersMovedToAnotherMacAreNotCounted() {
        let model = builder([
            snapshot(),
            snapshot(service: .notInstalled, github: nil, registration: .missingOnThisMac) { $0.id = "moved" }
        ]).build()
        #expect(model.problems.isEmpty)
        #expect(model.subline == L("러너 1개 중 1개 온라인", "1 of 1 online"))
    }

    @Test func pairsJobsWithTheirCompletion() {
        let jobs = DashboardBuilder.finishedJobs([
            RunnerLogEvent(timestamp: "2026-12-15 15:00:00Z", status: "Succeeded", jobName: "cut off", detail: ""),
            RunnerLogEvent(timestamp: "2026-12-15 15:01:00Z", status: "Running", jobName: "build", detail: ""),
            RunnerLogEvent(timestamp: "2026-12-15 15:02:30Z", status: "Failed", jobName: "build", detail: ""),
            RunnerLogEvent(timestamp: "2026-12-15 15:03:00Z", status: "Running", jobName: "still going", detail: "")
        ], instance: "mac")
        #expect(jobs.map(\.title) == ["cut off", "build"])
        #expect(jobs[0].started == jobs[0].ended)
        #expect(jobs[1].ended?.timeIntervalSince(jobs[1].started) == 90)
        #expect(jobs[1].result == .failed)
    }
}

@Suite struct RunnerDraftTests {
    private func parsed(_ text: String) -> String? {
        RunnerDraft(repository: text).ownerAndRepo.map { "\($0.owner)/\($0.repo)" }
    }

    @Test func understandsNamesAndLinks() {
        #expect(parsed("me/app") == "me/app")
        #expect(parsed(" https://github.com/me/app.git ") == "me/app")
        #expect(parsed("https://github.com/me/app/settings/actions") == "me/app")
        #expect(parsed("git@github.com:me/app.git") == "me/app")
        #expect(parsed("app") == nil)
        #expect(parsed("me/app/extra") == nil)
        #expect(parsed("me/a b") == nil)
        #expect(parsed("me/..") == nil)
    }

    @Test func fillsInDefaults() throws {
        let config = try #require(RunnerDraft(repository: "me/App", count: 2, mode: .gui).config(id: "app"))
        #expect(config.displayName == "App")
        #expect(config.labels == ["app-runner"])
        #expect(config.runnerPath.hasSuffix("/actions-runners/app"))
        #expect(!config.runnerPath.hasPrefix("~"))
        #expect(config.instances().count == 2)
        #expect(config.effectiveMode == .gui)
    }

    @Test func refusesARunnerThatIsAlreadyThere() throws {
        let folder = try TemporaryFolder()
        try folder.addRunner("app", name: "other")
        var draft = RunnerDraft(repository: "me/app", runnerName: "mac", folder: folder.path + "/app")
        #expect(draft.problem(existing: []) == .folderTaken)
        draft.folder = folder.path + "/new"
        #expect(draft.problem(existing: []) == nil)
        #expect(draft.problem(existing: [runner(path: "/tmp/x")]) == .alreadyListed)
    }
}

@Suite struct MachineHealthTests {
    /// `df /` reports a used size without any user data, which hid a nearly full disk.
    @Test func diskPercentCountsTheWholeDisk() throws {
        let health = RunnerMonitor().machineHealth()
        let used = try #require(Shell.run(["df", "-k", NSHomeDirectory()]).output
            .split(separator: "\n").last?.split(separator: " ").dropFirst(2).first.flatMap { Double($0) })
        let total = try #require(health.diskTotalGB)
        let free = try #require(health.diskFreeGB)
        #expect(total - free >= used * 1024 / 1e9 * 0.9)
    }
}
