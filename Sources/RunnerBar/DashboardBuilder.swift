import Foundation

/// Turns raw readings into what the screens show. No I/O.
struct DashboardBuilder {
    var config: RunnerBarConfig
    var report: MonitorReport
    var log: [WatchdogEvent] = []
    var checkedAt: Date?
    /// Instances with a start, stop or restart on its way.
    var changing: Set<String> = []
    /// Instances started by hand a moment ago, which may still be connecting.
    var connecting: Set<String> = []
    var hasGivenUp: (RunnerInstance) -> Bool = { _ in false }
    var restartAttempt: (RunnerInstance) -> Int? = { _ in nil }

    func build() -> DashboardModel {
        // The config may have changed after the report was taken.
        let byParent = Dictionary(grouping: report.snapshots, by: \.parent.id)
        return DashboardModel(
            groups: config.runners.compactMap { runner in byParent[runner.id].map { group(runner, $0) } },
            found: report.found.map {
                FoundRunner(name: $0.displayName, repo: "\($0.owner)/\($0.repo)", path: $0.runnerPath)
            },
            history: log.map(historyItem),
            machine: MachineItem(
                diskFreeGB: report.health.diskFreeGB,
                diskTotalGB: report.health.diskTotalGB,
                diskLow: report.health.isLowDisk(thresholdPercent: config.effectiveDiskWarnThreshold),
                staysAwake: report.power.acSleep == nil ? nil : report.power.isRunnerFriendly,
                docker: report.health.dockerRunning,
                colimaInstalled: report.health.colimaInstalled,
                colima: report.health.colimaRunning
            ),
            checkedAt: checkedAt,
            autoRecoveryOn: config.effectiveWatchdog.isEnabled
        )
    }

    func state(_ snapshot: RunnerSnapshot) -> RunnerState {
        let id = snapshot.instance.instanceID
        switch snapshot.registration {
        case .missingOnThisMac: return .notRegistered
        case .missingOnGitHub: return .missingOnGitHub
        case .registered: break
        }
        if changing.contains(id) { return .changing }
        if snapshot.isBusy { return .busy }
        if snapshot.isOnline { return .idle }
        if hasGivenUp(snapshot.instance) { return .offline }
        if let attempt = restartAttempt(snapshot.instance) {
            return .recovering(attempt: attempt, max: config.effectiveWatchdog.maxAttempts)
        }
        if connecting.contains(id) { return .changing }
        if snapshot.serviceState == .stopped || snapshot.serviceState == .notInstalled { return .stopped }
        if snapshot.serviceState == .started && !snapshot.githubReachable { return .unknown }
        return .offline
    }

    private func group(_ runner: RunnerConfig, _ snapshots: [RunnerSnapshot]) -> GroupItem {
        let finished = snapshots.flatMap { Self.finishedJobs($0.recentEvents, instance: $0.instance.runnerName) }
            .sorted { ($0.ended ?? $0.started) > ($1.ended ?? $1.started) }
        var item = GroupItem(
            id: runner.id,
            name: runner.displayName,
            repo: "\(runner.owner)/\(runner.repo)",
            labels: snapshots.first?.labels ?? runner.labels,
            path: (runner.runnerPath as NSString).abbreviatingWithTildeInPath,
            runsInGUI: runner.effectiveMode == .gui,
            autoRecover: runner.recoversAutomatically,
            instances: snapshots.map {
                InstanceItem(id: $0.instance.instanceID, name: $0.instance.runnerName, state: state($0), job: currentJob($0))
            },
            recent: Array(finished.prefix(8))
        )
        item.problem = problem(runner, item, snapshots)
        return item
    }

    private func problem(_ runner: RunnerConfig, _ item: GroupItem, _ snapshots: [RunnerSnapshot]) -> String? {
        switch item.state {
        case .offline:
            if snapshots.contains(where: { hasGivenUp($0.instance) }) {
                let attempts = config.effectiveWatchdog.maxAttempts
                return L("\(attempts)번 다시 시작했지만 연결되지 않았어요. 자동 복구를 멈췄어요.",
                         "Still offline after \(attempts) restarts. Auto-recovery has stopped.")
            }
            return runner.recoversAutomatically && config.effectiveWatchdog.isEnabled
                ? L("GitHub에 연결되어 있지 않아요. 곧 자동으로 다시 시작해요.", "Not connected to GitHub. It will be restarted shortly.")
                : L("GitHub에 연결되어 있지 않아요. 자동 복구가 꺼져 있어요.", "Not connected to GitHub. Auto-recovery is off.")
        case .missingOnGitHub:
            return L("이 맥에는 있지만 GitHub 저장소에는 등록되어 있지 않아요.", "It is set up on this Mac, but the GitHub repository no longer lists it.")
        case .notRegistered:
            return L("이 폴더에 러너가 없어요. 다른 맥으로 옮겼다면 목록에서 제거해도 돼요.",
                     "There is no runner in this folder. If you moved it to another Mac, you can remove it from the list.")
        case .unknown:
            let reason = snapshots.compactMap(\.error).first?.split(separator: "\n").first.map(String.init)
            return [L("GitHub에서 상태를 읽지 못했어요.", "Couldn't read the status from GitHub."), reason].compactMap(\.self).joined(separator: " ")
        default:
            break
        }
        let mine = snapshots.map { QueueHangs.normalized($0.labels) }
        if let stuck = report.hangs.first(where: { hang in
            hang.owner == runner.owner && hang.repo == runner.repo
                && mine.contains { QueueHangs.normalized(hang.labels).isSubset(of: $0) }
        }) {
            return L("'\(stuck.jobName)' 작업이 기다리고 있지만 켜져 있는 러너가 없어요.", "'\(stuck.jobName)' is waiting, but no runner is online to take it.")
        }
        return nil
    }

    private func currentJob(_ snapshot: RunnerSnapshot) -> JobItem? {
        guard snapshot.isBusy else { return nil }
        if let run = snapshot.currentRuns.first {
            return JobItem(id: "\(run.runID)-\(run.jobName)", title: run.jobName, detail: run.runName,
                           started: Format.date(run.startedAt) ?? checkedAt ?? Date(), result: .running,
                           url: run.htmlURL, instance: snapshot.instance.runnerName, runID: run.runID)
        }
        // GitHub is slow to say, but the runner's own log already knows.
        guard snapshot.runsJobLocally, let event = snapshot.recentEvents.last, event.status == "Running" else { return nil }
        return JobItem(id: event.timestamp, title: event.jobName, detail: "", started: Format.date(event.timestamp) ?? Date(),
                       result: .running, instance: snapshot.instance.runnerName)
    }

    /// Pairs "Running job" with the completion that follows it. `events` are oldest first.
    static func finishedJobs(_ events: [RunnerLogEvent], instance: String) -> [JobItem] {
        var running: RunnerLogEvent?
        var jobs: [JobItem] = []
        for event in events {
            if event.status == "Running" {
                running = event
                continue
            }
            guard let ended = Format.date(event.timestamp) else { continue }
            let started = running?.jobName == event.jobName ? Format.date(running?.timestamp) : nil
            let result: JobResult = switch event.status.lowercased() {
            case "succeeded": .succeeded
            case "canceled", "cancelled": .canceled
            default: .failed
            }
            jobs.append(JobItem(id: "\(instance)-\(event.timestamp)", title: event.jobName, detail: "",
                                started: started ?? ended, ended: ended, result: result, instance: instance))
            running = nil
        }
        return jobs
    }

    private func historyItem(_ event: WatchdogEvent) -> HistoryItem {
        let name = event.name
        let (title, detail, state): (String, String, RunnerState) = switch event.kind {
        case .wentOffline:
            (L("\(name) 연결 끊김", "\(name) went offline"), L("한 번 더 확인한 뒤 다시 시작해요", "Restarts after a second look"), .offline)
        case .restarting(let attempt, let max):
            (L("\(name) 다시 시작", "Restarting \(name)"), L("\(max)번 중 \(attempt)번째 시도", "Attempt \(attempt) of \(max)"), .recovering(attempt: attempt, max: max))
        case .restartFailed(let attempt, let output):
            (L("\(name) 다시 시작 실패", "Couldn't restart \(name)"),
             output.isEmpty ? L("\(attempt)번째 시도", "Attempt \(attempt)") : output, .offline)
        case .recovered:
            (L("\(name) 복구됨", "\(name) recovered"), L("다시 연결됐어요", "Back online"), .idle)
        case .gaveUp(let attempts):
            (L("\(name) 복구 실패", "\(name) recovery failed"), L("\(attempts)번 시도한 뒤 멈추고 알림을 보냈어요", "Stopped after \(attempts) attempts and notified you"), .offline)
        case .jobStuck(let job):
            (L("\(name) 작업 대기", "Job waiting in \(name)"), L("'\(job)' 작업을 받을 러너가 없어요", "No runner is online to take '\(job)'"), .unknown)
        }
        return HistoryItem(id: event.id.uuidString, date: event.date, title: title, detail: detail, state: state)
    }
}
