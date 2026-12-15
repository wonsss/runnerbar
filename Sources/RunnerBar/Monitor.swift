import Foundation

struct MonitorReport: Sendable {
    var snapshots: [RunnerSnapshot]
    var power: PowerSnapshot
    var health: MachineHealth
    var hangs: [QueueHang]
    var found: [RunnerConfig]
}

/// What GitHub says about one repository.
private struct RepoState {
    var runners: [GitHubRunner]?
    var error: String?
    var activeRuns: [(run: GitHubRun, jobs: [GitHubJob])] = []
    var fetchedAt = Date()

    var isQuiet: Bool {
        error == nil && activeRuns.isEmpty && !(runners ?? []).contains(where: \.busy)
    }
}

final class RunnerMonitor: @unchecked Sendable {
    /// Runs `gui`-mode runners in RunnerBar's GUI session.
    let guiSupervisor = GUIRunnerSupervisor.shared

    /// Reads must never hang a refresh, or the app stops updating for good.
    private static let readTimeout: TimeInterval = 20
    /// Quiet repositories are asked less often to stay well under GitHub's hourly limit.
    private static let quietInterval: TimeInterval = 60

    private let cacheLock = NSLock()
    private var repoCache: [String: RepoState] = [:]

    func collect(config: RunnerBarConfig, force: Bool = false) -> MonitorReport {
        var snapshots: [RunnerSnapshot] = []
        var hangs: [QueueHang] = []

        let byRepo = Dictionary(grouping: config.runners) { "\($0.owner)/\($0.repo)" }
        var states: [String: RepoState] = [:]
        for (key, runners) in byRepo {
            let configured = runners.flatMap { $0.instances() }.filter { RunnerFiles.isConfigured(at: $0.runnerPath) }
            // Nothing here runs on this Mac: no reason to ask GitHub.
            guard !configured.isEmpty else { continue }
            states[key] = repoState(owner: runners[0].owner, repo: runners[0].repo, expected: configured.map(\.runnerName), force: force)
        }

        for runner in config.runners {
            let state = states["\(runner.owner)/\(runner.repo)"]
            for instance in runner.instances() {
                snapshots.append(snapshot(runner, instance, state))
            }
        }

        for (key, state) in states {
            let mine = snapshots.filter { "\($0.parent.owner)/\($0.parent.repo)" == key && $0.registration == .registered }
            guard let first = mine.first, let runners = state.runners else { continue }
            hangs += QueueHangs.compute(
                owner: first.parent.owner, repo: first.parent.repo,
                jobs: state.activeRuns.flatMap(\.jobs), ourLabels: mine.map(\.labels), repoRunners: runners
            )
        }

        return MonitorReport(
            snapshots: snapshots,
            power: powerState(),
            health: machineHealth(),
            hangs: hangs,
            found: RunnerDiscovery.find(known: config.runners)
        )
    }

    private func snapshot(_ runner: RunnerConfig, _ instance: RunnerInstance, _ state: RepoState?) -> RunnerSnapshot {
        let configured = RunnerFiles.isConfigured(at: instance.runnerPath)
        let github = configured ? state?.runners?.first { $0.name == instance.runnerName } : nil
        let registration: RegistrationState = !configured ? .missingOnThisMac
            : (state?.runners != nil && github == nil) ? .missingOnGitHub : .registered
        let service: ServiceState = !configured ? .notInstalled
            : instance.isGUI ? guiSupervisor.state(instance) : serviceState(at: instance.runnerPath)
        return RunnerSnapshot(
            parent: runner,
            instance: instance,
            serviceState: service,
            registration: registration,
            githubReachable: state?.runners != nil,
            runsJobLocally: configured && RunnerFiles.isRunningJob(at: instance.runnerPath),
            githubStatus: github?.status,
            busy: github?.busy,
            labels: github?.labels.map(\.name) ?? instance.labels,
            error: configured ? state?.error : nil,
            currentRuns: configured ? currentRuns(for: instance, in: state) : [],
            recentEvents: configured ? recentEvents(for: instance) : []
        )
    }

    private func repoState(owner: String, repo: String, expected: [String], force: Bool) -> RepoState {
        let key = "\(owner)/\(repo)"
        cacheLock.lock()
        let cached = repoCache[key]
        cacheLock.unlock()
        if !force, let cached, cached.isQuiet, Date().timeIntervalSince(cached.fetchedAt) < Self.quietInterval,
           expected.allSatisfy({ name in cached.runners?.contains { $0.name == name && $0.status == "online" } == true }) {
            return cached
        }

        var state = RepoState()
        let response = fetchGitHubRunners(owner: owner, repo: repo)
        state.runners = response.runners
        state.error = response.error
        if response.error == nil {
            let runs = workflowRuns(owner: owner, repo: repo, status: "in_progress") + workflowRuns(owner: owner, repo: repo, status: "queued")
            state.activeRuns = runs.prefix(12).map { ($0, jobs(owner: owner, repo: repo, runID: $0.id)) }
        }
        cacheLock.lock()
        repoCache[key] = state
        cacheLock.unlock()
        return state
    }

    /// True while the runner's processes exist, whichever way it was started.
    func isRunning(_ instance: RunnerInstance) -> Bool {
        RunnerFiles.isAlive(at: instance.runnerPath)
            || (!instance.isGUI && serviceState(at: instance.runnerPath) == .started)
    }

    // MARK: - Lifecycle (parent-level — acts on all instances)

    func start(_ runner: RunnerConfig) -> ShellResult { forEachInstance(of: runner, startInstance) }
    func stop(_ runner: RunnerConfig) -> ShellResult { forEachInstance(of: runner, stopInstance) }
    func restart(_ runner: RunnerConfig) -> ShellResult { forEachInstance(of: runner, restartInstance) }

    private func forEachInstance(of runner: RunnerConfig, _ action: (RunnerInstance) -> ShellResult) -> ShellResult {
        let failures = runner.instances().compactMap { instance -> String? in
            let result = action(instance)
            return result.status == 0 ? nil : "\(instance.runnerName): \(result.output.trimmingCharacters(in: .whitespacesAndNewlines))"
        }
        return ShellResult(status: failures.isEmpty ? 0 : 1, output: failures.joined(separator: "\n\n"))
    }

    // MARK: - Per-instance lifecycle

    func startInstance(_ instance: RunnerInstance) -> ShellResult {
        if instance.isGUI {
            return guiSupervisor.start(instance)
        }
        return Shell.run(["./svc.sh", "start"], cwd: instance.runnerPath)
    }

    func stopInstance(_ instance: RunnerInstance) -> ShellResult {
        if instance.isGUI {
            return guiSupervisor.stop(instance)
        }
        return Shell.run(["./svc.sh", "stop"], cwd: instance.runnerPath)
    }

    func restartInstance(_ instance: RunnerInstance) -> ShellResult {
        if instance.isGUI {
            return guiSupervisor.restart(instance)
        }
        _ = stopInstance(instance)
        return startInstance(instance)
    }

    // MARK: - Power

    func applyRunnerPowerPolicy() -> ShellResult {
        let command = "pmset -c sleep 0 displaysleep 30 disksleep 0 powernap 1 womp 1"
        let script = """
        do shell script "\(command)" with administrator privileges
        """
        return Shell.run(["osascript", "-e", script])
    }

    func restoreDefaultPowerPolicy() -> ShellResult {
        let command = "pmset -c sleep 1 displaysleep 10 disksleep 10 powernap 1 womp 1"
        let script = """
        do shell script "\(command)" with administrator privileges
        """
        return Shell.run(["osascript", "-e", script])
    }

    // MARK: - GitHub Runs

    func cancelRun(owner: String, repo: String, runID: Int64) -> ShellResult {
        Shell.run(["gh", "api", "-X", "POST", "repos/\(owner)/\(repo)/actions/runs/\(runID)/cancel"])
    }

    // MARK: - Registration / Removal

    func registerInstance(_ instance: RunnerInstance) -> ShellResult {
        let owner = Shell.quote(instance.owner)
        let repo = Shell.quote(instance.repo)
        let runnerName = Shell.quote(instance.runnerName)
        let runnerPath = Shell.quote(instance.runnerPath)
        let labels = Shell.quote(instance.labels.joined(separator: ","))
        let mode = Shell.quote(instance.mode.rawValue)

        let script = """
        set -euo pipefail

        OWNER=\(owner)
        REPO=\(repo)
        RUNNER_NAME=\(runnerName)
        RUNNER_DIR=\(runnerPath)
        LABELS=\(labels)
        MODE=\(mode)

        mkdir -p "$RUNNER_DIR"
        cd "$RUNNER_DIR"

        if [ -f .runner ]; then
          echo "Runner is already configured at $RUNNER_DIR"
          exit 2
        fi

        if [ ! -x ./config.sh ]; then
          if [ -n "$(find . -mindepth 1 -maxdepth 1 -not -name '*.tar.gz' 2>/dev/null | head -n 1)" ]; then
            echo "Runner directory is not empty and does not contain config.sh: $RUNNER_DIR"
            exit 3
          fi

          TAG="$(gh api repos/actions/runner/releases/latest --jq '.tag_name')"
          ASSET="$(gh api repos/actions/runner/releases/latest --jq '.assets[] | select(.name | test("osx-arm64.*tar.gz$")) | .name' | head -n 1)"
          if [ -z "$TAG" ] || [ -z "$ASSET" ]; then
            echo "Could not resolve latest macOS arm64 runner release"
            exit 4
          fi

          gh release download "$TAG" --repo actions/runner --pattern "$ASSET" --clobber
          tar xzf "$ASSET"
        fi

        TOKEN="$(gh api -X POST "repos/$OWNER/$REPO/actions/runners/registration-token" --jq .token)"
        ./config.sh \
          --url "https://github.com/$OWNER/$REPO" \
          --token "$TOKEN" \
          --name "$RUNNER_NAME" \
          --labels "$LABELS" \
          --work _work \
          --unattended

        # LaunchAgent runners inherit launchd's minimal PATH — pin one that
        # covers Homebrew so workflow steps can find gh/rg/etc.
        cat > .env <<ENV
        PATH=/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin
        ENV

        # gui runners are launched by RunnerBar itself, never as a service.
        if [ "$MODE" = "gui" ]; then
          echo "Registered $RUNNER_NAME"
          exit 0
        fi

        ./svc.sh install

        # setup-* actions' toolcache is a runner-managed env that overrides
        # .env and step env — inject RUNNER_TOOL_CACHE into the LaunchAgent
        # plist so the listener itself exports a writable shared location
        # (the default resolves to the hosted image's /Users/runner path and
        # fails with Permission denied).
        PLIST="$HOME/Library/LaunchAgents/actions.runner.$OWNER-$REPO.$RUNNER_NAME.plist"
        if [ -f "$PLIST" ]; then
          plutil -insert EnvironmentVariables.RUNNER_TOOL_CACHE -string "$HOME/actions-runners/_toolcache" "$PLIST" 2>/dev/null \
            || plutil -replace EnvironmentVariables.RUNNER_TOOL_CACHE -string "$HOME/actions-runners/_toolcache" "$PLIST"
          plutil -insert EnvironmentVariables.AGENT_TOOLSDIRECTORY -string "$HOME/actions-runners/_toolcache" "$PLIST" 2>/dev/null \
            || plutil -replace EnvironmentVariables.AGENT_TOOLSDIRECTORY -string "$HOME/actions-runners/_toolcache" "$PLIST"
        fi
        mkdir -p "$HOME/actions-runners/_toolcache"

        ./svc.sh start
        ./svc.sh status
        """

        let result = Shell.runScript(script)
        guard result.status == 0, instance.isGUI else { return result }
        return guiSupervisor.start(instance)
    }

    func removeInstance(_ instance: RunnerInstance) -> ShellResult {
        if instance.isGUI {
            let stopped = guiSupervisor.stop(instance)
            guard stopped.status == 0 else { return stopped }
        }
        let owner = Shell.quote(instance.owner)
        let repo = Shell.quote(instance.repo)
        let runnerPath = Shell.quote(instance.runnerPath)

        let script = """
        set -euo pipefail

        OWNER=\(owner)
        REPO=\(repo)
        RUNNER_DIR=\(runnerPath)

        cd "$RUNNER_DIR"

        if [ -x ./svc.sh ]; then
          ./svc.sh stop || true
          ./svc.sh uninstall || true
        fi

        if [ -f .runner ]; then
          TOKEN="$(gh api -X POST "repos/$OWNER/$REPO/actions/runners/remove-token" --jq .token)"
          ./config.sh remove --unattended --token "$TOKEN" || true
        fi

        echo "Instance removed."
        """

        return Shell.runScript(script)
    }

    // MARK: - Machine Health

    func machineHealth() -> MachineHealth {
        var disk: (free: Double?, total: Double?, percent: Double?) = (nil, nil, nil)
        let df = Shell.run(["df", "-k", "/"], timeout: Self.readTimeout)
        if df.status == 0 {
            let lines = df.output.split(separator: "\n").map(String.init)
            if lines.count >= 2 {
                let parts = lines[1].split(whereSeparator: { $0.isWhitespace }).map(String.init)
                if parts.count >= 4, let used1k = Double(parts[2]), let avail1k = Double(parts[3]) {
                    let total = used1k + avail1k
                    let freeGB = avail1k / 1024.0 / 1024.0
                    let totalGB = total / 1024.0 / 1024.0
                    let pct = total > 0 ? (avail1k / total) * 100.0 : 0
                    disk = (freeGB, totalGB, pct)
                }
            }
        }

        let colimaInstalled = Shell.run(["which", "colima"], timeout: Self.readTimeout).status == 0
        var colimaRunning: Bool? = nil
        if colimaInstalled {
            let result = Shell.run(["colima", "status"], timeout: Self.readTimeout)
            if result.status == 0 {
                colimaRunning = result.output.localizedCaseInsensitiveContains("running")
            } else {
                colimaRunning = false
            }
        }

        let dockerInfo = Shell.run(["docker", "info"], timeout: Self.readTimeout)
        let dockerRunning = dockerInfo.status == 0 ? true : (dockerInfo.output.isEmpty ? nil : false)

        return MachineHealth(
            diskFreePercent: disk.percent,
            diskFreeGB: disk.free,
            diskTotalGB: disk.total,
            colimaRunning: colimaRunning,
            colimaInstalled: colimaInstalled,
            dockerRunning: dockerRunning,
            error: nil
        )
    }

    func startColimaIfStopped() -> ShellResult? {
        guard Shell.run(["which", "colima"], timeout: Self.readTimeout).status == 0,
              Shell.run(["colima", "status"], timeout: Self.readTimeout).status != 0
        else { return nil }
        return startColima()
    }

    func startColima() -> ShellResult {
        Shell.run(["colima", "start"])
    }

    func stopColima() -> ShellResult {
        Shell.run(["colima", "stop"])
    }

    func cleanupWork(instance: RunnerInstance) -> ShellResult {
        Shell.runScript("""
        set -e
        DIR=\(Shell.quote(instance.runnerPath))/_work
        if [ -d "$DIR" ]; then
          rm -rf "$DIR"/_temp "$DIR"/_tool 2>/dev/null || true
          find "$DIR" -type d -name node_modules -prune -exec rm -rf {} + 2>/dev/null || true
          echo "Cleaned $DIR"
        else
          echo "No _work directory at $DIR"
        fi
        """)
    }

    func dockerPrune() -> ShellResult {
        Shell.run(["docker", "system", "prune", "-af", "--volumes"])
    }

    func supabaseStop() -> ShellResult {
        Shell.run(["supabase", "stop"])
    }

    func cleanupSimulators() -> ShellResult {
        Shell.run(["xcrun", "simctl", "delete", "unavailable"])
    }

    // MARK: - Internal helpers

    private func fetchGitHubRunners(owner: String, repo: String) -> (runners: [GitHubRunner]?, error: String?) {
        let path = "repos/\(owner)/\(repo)/actions/runners?per_page=100"
        let result = Shell.run(["gh", "api", path], timeout: Self.readTimeout)
        if result.status != 0 {
            return (nil, result.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        do {
            let response = try JSONDecoder().decode(GitHubRunnersResponse.self, from: Data(result.output.utf8))
            return (response.runners, nil)
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    private func serviceState(at runnerPath: String) -> ServiceState {
        let result = Shell.run(["./svc.sh", "status"], cwd: runnerPath, timeout: Self.readTimeout)
        if result.status != 0 {
            return .error
        }
        if result.output.contains("Started:") {
            return .started
        }
        if result.output.contains("Stopped") {
            return .stopped
        }
        if result.output.contains("not installed") {
            return .notInstalled
        }
        return .error
    }

    private func currentRuns(for instance: RunnerInstance, in state: RepoState?) -> [RunnerRunActivity] {
        (state?.activeRuns ?? []).flatMap { run, jobs in
            jobs.filter { $0.status == "in_progress" && $0.runnerName == instance.runnerName }.map { job in
                RunnerRunActivity(
                    runID: run.id,
                    runName: run.displayTitle ?? run.name ?? "Workflow run",
                    jobName: job.name,
                    status: job.status,
                    runnerName: job.runnerName,
                    htmlURL: job.htmlURL ?? run.htmlURL,
                    startedAt: job.startedAt
                )
            }
        }
    }

    // Parameters go in the URL: `gh api -f` would silently turn the request into a POST.
    private func workflowRuns(owner: String, repo: String, status: String) -> [GitHubRun] {
        let result = Shell.run(["gh", "api", "repos/\(owner)/\(repo)/actions/runs?status=\(status)&per_page=10"], timeout: Self.readTimeout)
        guard result.status == 0 else { return [] }
        do {
            return try JSONDecoder().decode(GitHubRunsResponse.self, from: Data(result.output.utf8)).workflowRuns
        } catch {
            return []
        }
    }

    private func jobs(owner: String, repo: String, runID: Int64) -> [GitHubJob] {
        let result = Shell.run(["gh", "api", "repos/\(owner)/\(repo)/actions/runs/\(runID)/jobs?per_page=100"], timeout: Self.readTimeout)
        guard result.status == 0 else { return [] }
        do {
            return try JSONDecoder().decode(GitHubJobsResponse.self, from: Data(result.output.utf8)).jobs
        } catch {
            return []
        }
    }

    private func recentEvents(for instance: RunnerInstance) -> [RunnerLogEvent] {
        let path = instance.isGUI ? GUIRunnerSupervisor.logPath(for: instance.runnerPath) : serviceStdoutLogPath(at: instance.runnerPath)
        guard let logPath = path else {
            return []
        }
        let result = Shell.run(["tail", "-n", "160", logPath], timeout: Self.readTimeout)
        guard result.status == 0 else { return [] }
        let events = result.output
            .split(separator: "\n")
            .map(String.init)
            .compactMap(parseRunnerEvent)
        return Array(events.suffix(8).reversed())
    }

    private func parseRunnerEvent(_ line: String) -> RunnerLogEvent? {
        guard let separatorRange = line.range(of: ": ") else { return nil }
        let timestamp = String(line[..<separatorRange.lowerBound])
        let message = String(line[separatorRange.upperBound...])

        if let range = message.range(of: "Running job: ") {
            return RunnerLogEvent(
                timestamp: timestamp,
                status: "Running",
                jobName: String(message[range.upperBound...]),
                detail: "Job assigned to runner"
            )
        }

        if message.hasPrefix("Job "), let resultRange = message.range(of: " completed with result: ") {
            let start = message.index(message.startIndex, offsetBy: 4)
            return RunnerLogEvent(
                timestamp: timestamp,
                status: String(message[resultRange.upperBound...]),
                jobName: String(message[start..<resultRange.lowerBound]),
                detail: "Completed"
            )
        }

        return nil
    }

    private func serviceStdoutLogPath(at runnerPath: String) -> String? {
        let serviceFile = URL(fileURLWithPath: runnerPath).appendingPathComponent(".service").path
        guard let plistPath = try? String(contentsOfFile: serviceFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !plistPath.isEmpty
        else {
            return nil
        }
        let serviceName = URL(fileURLWithPath: plistPath).deletingPathExtension().lastPathComponent
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs")
            .appendingPathComponent(serviceName)
            .appendingPathComponent("stdout.log")
            .path
    }

    private func powerState() -> PowerSnapshot {
        let result = Shell.run(["pmset", "-g", "custom"], timeout: Self.readTimeout)
        guard result.status == 0 else {
            return PowerSnapshot(acSleep: nil, acDisplaySleep: nil, acDiskSleep: nil, acWakeOnNetwork: nil)
        }

        var inAC = false
        var values: [String: String] = [:]
        for rawLine in result.output.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line == "AC Power:" {
                inAC = true
                continue
            }
            if line == "Battery Power:" {
                inAC = false
                continue
            }
            guard inAC else { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            if parts.count >= 2 {
                values[parts[0]] = parts[1]
            }
        }

        return PowerSnapshot(
            acSleep: values["sleep"],
            acDisplaySleep: values["displaysleep"],
            acDiskSleep: values["disksleep"],
            acWakeOnNetwork: values["womp"]
        )
    }
}

extension JSONEncoder {
    static var prettyPrinted: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}
