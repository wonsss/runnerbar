import Foundation
import Testing
@testable import RunnerBar

@Suite struct RecoveryTests {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    @Test func waitsForASecondLookBeforeRestarting() {
        var tracker = RecoveryTracker()
        #expect(tracker.observe("a", .down, maxAttempts: 3, urgent: false, now: at(0)) == .reportDown)
        #expect(tracker.observe("a", .down, maxAttempts: 3, urgent: false, now: at(20)) == .restart(attempt: 1))
    }

    @Test func waitingJobSkipsTheSecondLook() {
        var tracker = RecoveryTracker()
        #expect(tracker.observe("a", .down, maxAttempts: 3, urgent: true, now: at(0)) == .restart(attempt: 1))
    }

    @Test func givesARestartedRunnerTimeToComeOnline() {
        var tracker = RecoveryTracker(settleTime: 60)
        _ = tracker.observe("a", .down, maxAttempts: 3, urgent: true, now: at(0))
        tracker.restartFinished("a", attempt: 1, now: at(10))
        #expect(tracker.observe("a", .down, maxAttempts: 3, urgent: false, now: at(30)) == .nothing)
        #expect(tracker.observe("a", .down, maxAttempts: 3, urgent: false, now: at(71)) == .restart(attempt: 2))
    }

    @Test func givesUpOnceAndReportsTheNextOutageAgain() {
        var tracker = RecoveryTracker(settleTime: 0)
        #expect(tracker.observe("a", .down, maxAttempts: 1, urgent: true, now: at(0)) == .restart(attempt: 1))
        tracker.restartFinished("a", attempt: 1, now: at(1))
        #expect(tracker.observe("a", .down, maxAttempts: 1, urgent: false, now: at(2)) == .giveUp)
        #expect(tracker.hasGivenUp("a"))
        #expect(tracker.observe("a", .down, maxAttempts: 1, urgent: false, now: at(3)) == .nothing)
        #expect(tracker.observe("a", .healthy, maxAttempts: 1, urgent: false, now: at(4)) == .reportRecovered)
        #expect(tracker.observe("a", .down, maxAttempts: 1, urgent: false, now: at(5)) == .reportDown)
    }

    @Test func manualActionCancelsAPendingRestart() {
        var tracker = RecoveryTracker()
        _ = tracker.observe("a", .down, maxAttempts: 3, urgent: true, now: at(0))
        #expect(tracker.isRestarting("a", attempt: 1))
        tracker.reset("a")
        #expect(!tracker.isRestarting("a", attempt: 1))
        tracker.restartFinished("a", attempt: 1, now: at(5))
        #expect(tracker.restartAttempt("a") == nil)
    }

    @Test func conditionNeverCallsAHealthyRunnerDown() {
        #expect(snapshot().condition == .healthy)
        #expect(snapshot(github: "offline").condition == .down)
        #expect(snapshot(service: .stopped, github: "offline").condition == .down)
        // No connection to GitHub says nothing about the runner.
        #expect(snapshot(github: nil, reachable: false).condition == .unclear)
        // A job is running here, so a restart would kill it.
        #expect(snapshot(github: "offline", runsJob: true).condition == .unclear)
    }

    @Test func conditionLeavesDeliberatelyStoppedRunnersAlone() {
        #expect(snapshot(service: .stopped, github: "offline") { $0.userStopped = true }.condition == .excluded)
        #expect(snapshot(service: .stopped, github: "offline") { $0.autoRecover = false }.condition == .excluded)
        #expect(snapshot(service: .notInstalled, github: nil, registration: .missingOnThisMac).condition == .excluded)
    }
}

@Suite struct QueueHangTests {
    private func job(_ labels: [String], status: String = "queued") throws -> GitHubJob {
        let quoted = labels.map { "\"\($0)\"" }.joined(separator: ",")
        return try JSONDecoder().decode(GitHubJob.self, from: Data(#"{"id":1,"run_id":2,"name":"test","status":"\#(status)","labels":[\#(quoted)]}"#.utf8))
    }

    private func gitHubRunner(_ labels: [String], status: String) -> GitHubRunner {
        GitHubRunner(name: "r", status: status, busy: false, labels: labels.map(GitHubRunnerLabel.init))
    }

    private func hangs(_ job: GitHubJob, _ runners: [GitHubRunner]) -> Int {
        QueueHangs.compute(owner: "me", repo: "app", jobs: [job], ourLabels: [["self-hosted", "macOS", "ios"]], repoRunners: runners).count
    }

    @Test func reportsAJobNobodyCanTake() throws {
        #expect(hangs(try job(["self-hosted", "ios"]), [gitHubRunner(["self-hosted", "ios"], status: "offline")]) == 1)
    }

    @Test func ignoresCaseInLabels() throws {
        #expect(hangs(try job(["self-hosted", "macos"]), [gitHubRunner(["self-hosted", "macOS"], status: "online")]) == 0)
        #expect(hangs(try job(["Self-Hosted", "macos"]), []) == 1)
    }

    @Test func ignoresJobsForOtherRunners() throws {
        #expect(hangs(try job(["ubuntu-latest"]), []) == 0)
        #expect(hangs(try job(["self-hosted", "ios"], status: "in_progress"), []) == 0)
    }

    @Test func countsRunnersOnOtherMachines() throws {
        #expect(hangs(try job(["self-hosted", "ios"]), [gitHubRunner(["self-hosted", "ios", "air"], status: "online")]) == 0)
    }
}
