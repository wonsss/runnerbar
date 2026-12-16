import AppKit
import Observation

/// Owns the app's state and everything the user can do. Views only read it and call it.
@MainActor
@Observable
final class AppModel {
    private(set) var dashboard = DashboardModel.empty
    private(set) var config: RunnerBarConfig
    /// Set while the config file cannot be read.
    private(set) var configError: String?
    private(set) var isRefreshing = false
    var selection = ""

    @ObservationIgnored var showWindow: (AppWindow) -> Void = { _ in }
    @ObservationIgnored var onUpdate: () -> Void = {}

    @ObservationIgnored private let store: ConfigStore
    @ObservationIgnored private let monitor = RunnerMonitor()
    @ObservationIgnored private let watchdog: Watchdog
    @ObservationIgnored private var report: MonitorReport?
    @ObservationIgnored private var checkedAt: Date?
    @ObservationIgnored private var refreshAgain = false
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var changing: Set<String> = []
    @ObservationIgnored private var startedByHand: [String: Date] = [:]

    var configURL: URL { store.url }

    init(store: ConfigStore = ConfigStore()) {
        self.store = store
        config = store.current
        configError = store.loadError
        watchdog = Watchdog(monitor: monitor)
        watchdog.onChange = { [weak self] in self?.rebuild() }
        L10n.language = config.appLanguage
    }

    func start() {
        watchdog.requestNotificationPermission()
        scheduleRefresh()
        startGUIRunners()
        refresh()
    }

    // MARK: - Refresh

    /// `force` also re-reads quiet repositories from GitHub instead of reusing the last answer.
    func refresh(force: Bool = false) {
        guard !isRefreshing else {
            // Something changed meanwhile; the running refresh may have missed it.
            if force { refreshAgain = true }
            return
        }
        isRefreshing = true
        pickUpConfigChanges()
        let monitor = monitor
        let config = config
        Task {
            let report = await inBackground { monitor.collect(config: config, force: force) }
            self.report = report
            for snapshot in report.snapshots where snapshot.isOnline { startedByHand[snapshot.instance.instanceID] = nil }
            checkedAt = Date()
            isRefreshing = false
            if refreshAgain {
                // This report may predate what the user just did, so don't act on it.
                refreshAgain = false
                refresh(force: true)
            } else {
                watchdog.evaluate(report: report, config: self.config, skipping: changing.union(connecting))
            }
            rebuild()
        }
    }

    private func rebuild() {
        if let report {
            dashboard = DashboardBuilder(
                config: config, report: report, log: watchdog.log, checkedAt: checkedAt,
                changing: changing, connecting: connecting,
                hasGivenUp: watchdog.hasGivenUp, restartAttempt: watchdog.restartAttempt
            ).build()
        }
        onUpdate()
    }

    /// A runner needs a moment to connect after it was started by hand.
    private var connecting: Set<String> {
        startedByHand = startedByHand.filter { Date().timeIntervalSince($0.value) < 60 }
        return Set(startedByHand.keys)
    }

    private func scheduleRefresh() {
        let interval = max(config.refreshIntervalSeconds, 5)
        guard timer?.timeInterval != interval else { return }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    // MARK: - Config

    /// Picks up edits made by scripts or by hand while the app is running.
    private func pickUpConfigChanges() {
        let known = Set(config.runners.map(\.id))
        store.reloadIfChanged()
        adoptConfig()
        if config.runners.contains(where: { !known.contains($0.id) && $0.effectiveMode == .gui }) { startGUIRunners() }
    }

    private func adoptConfig() {
        config = store.current
        configError = store.loadError
        L10n.language = config.appLanguage
        scheduleRefresh()
    }

    /// Saves a setting. Returns false, after telling the user, when the file could not be written.
    @discardableResult
    func update(_ change: (inout RunnerBarConfig) -> Void) -> Bool {
        do {
            try store.update(change)
        } catch {
            adoptConfig()
            Dialog.error(L("설정을 저장하지 못했어요", "Couldn't save the settings"), error.localizedDescription)
            return false
        }
        adoptConfig()
        rebuild()
        return true
    }

    private func updateRunner(_ id: String, _ change: (inout RunnerConfig) -> Void) {
        update { config in
            guard let index = config.runners.firstIndex(where: { $0.id == id }) else { return }
            change(&config.runners[index])
        }
    }

    // MARK: - Start, stop, restart

    enum ControlAction: Sendable { case start, stop, restart }

    /// Nothing starts `gui`-mode runners at login but RunnerBar. Running ones are left as they are.
    private func startGUIRunners() {
        let instances = config.runners.filter { $0.effectiveMode == .gui && !$0.isUserStopped }.flatMap { $0.instances() }
        guard !instances.isEmpty else { return }
        let monitor = monitor
        for instance in instances { startedByHand[instance.instanceID] = Date() }
        Task {
            await inBackground {
                for instance in instances where RunnerFiles.isConfigured(at: instance.runnerPath) {
                    _ = monitor.startInstance(instance)
                }
            }
            refresh(force: true)
        }
    }

    func controlAll(_ action: ControlAction) { control(config.runners.map(\.id), action) }

    func control(_ ids: [String], _ action: ControlAction) {
        // Leftover entries of moved runners have nothing to control.
        let runners = config.runners.filter { runner in
            ids.contains(runner.id) && runner.instances().contains { RunnerFiles.isConfigured(at: $0.runnerPath) }
        }
        let instances = runners.flatMap { $0.instances() }
        guard !instances.isEmpty else { return }
        let instanceIDs = Set(instances.map(\.instanceID))
        if action != .start, !mayInterrupt(instanceIDs) { return }

        // Remember the intent first, so the watchdog does not bring back a stopped runner.
        let saved = update { config in
            for index in config.runners.indices where runners.contains(where: { $0.id == config.runners[index].id }) {
                config.runners[index].userStopped = action == .stop ? true : nil
            }
        }
        guard saved else { return }
        watchdog.reset(instances)
        changing.formUnion(instanceIDs)
        rebuild()

        let monitor = monitor
        Task {
            let failures = await inBackground {
                runners.compactMap { runner -> String? in
                    let result = switch action {
                    case .start: monitor.start(runner)
                    case .stop: monitor.stop(runner)
                    case .restart: monitor.restart(runner)
                    }
                    return result.status == 0 ? nil : "\(runner.displayName)\n\(result.output)"
                }
            }
            changing.subtract(instanceIDs)
            for id in instanceIDs { startedByHand[id] = action == .stop ? nil : Date() }
            refresh(force: true)
            if !failures.isEmpty {
                Dialog.error(L("러너를 제어하지 못했어요", "Couldn't control the runner"), failures.joined(separator: "\n\n"))
            }
        }
    }

    /// Asks before a running job is cut off.
    private func mayInterrupt(_ instanceIDs: Set<String>) -> Bool {
        let busy = (report?.snapshots ?? []).filter { instanceIDs.contains($0.instance.instanceID) && $0.isBusy }
        guard !busy.isEmpty else { return true }
        let names = busy.map { snapshot in
            snapshot.instance.runnerName + (snapshot.currentRuns.first.map { ": \($0.jobName)" } ?? "")
        }
        return Dialog.confirm(
            L("실행 중인 작업이 중단돼요", "This cuts off a running job"),
            names.joined(separator: "\n"),
            action: L("작업 중단하고 계속", "Stop the job and continue")
        )
    }

    // MARK: - Runner list

    func setAutoRecover(_ id: String, _ on: Bool) {
        updateRunner(id) { $0.autoRecover = on ? nil : false }
        if !on, let runner = config.runners.first(where: { $0.id == id }) { watchdog.reset(runner.instances()) }
        rebuild()
    }

    func remove(_ id: String) {
        guard let runner = config.runners.first(where: { $0.id == id }) else { return }
        let instances = runner.instances()
        let present = instances.filter { FileManager.default.fileExists(atPath: $0.runnerPath) }
        guard !present.isEmpty else { return removeFromList(runner) }
        guard !RunnerRemoval.isDuplicate(runner, among: config.runners) else {
            if Dialog.confirm(
                L("\(runner.displayName) 항목을 목록에서 제거할까요?", "Remove the \(runner.displayName) entry from the list?"),
                L("다른 항목이 같은 러너 폴더를 쓰고 있어요. 이 항목만 목록에서 빠지고, 러너와 파일, GitHub 등록은 그대로예요.",
                  "Another entry uses the same runner folder. Only this entry leaves the list; the runner, its files and its GitHub registration stay."),
                action: L("제거", "Remove")
            ) { removeFromList(runner) }
            return
        }

        let registered = present.contains { RunnerFiles.isConfigured(at: $0.runnerPath) }
        let folders = present.map { ($0.runnerPath as NSString).abbreviatingWithTildeInPath }.joined(separator: "\n")
        let everything = registered
            ? L("완전히 제거하면 러너를 중지하고, GitHub 등록을 해제하고, 러너 폴더를 휴지통으로 옮겨요.",
                "Removing it completely stops the runner, deletes its registration on GitHub, and moves its folder to the Trash.")
            : L("완전히 제거하면 러너 폴더를 휴지통으로 옮겨요. 이 맥에 등록 정보가 없어서 GitHub은 건드리지 않아요.",
                "Removing it completely moves its folder to the Trash. Nothing changes on GitHub, because this Mac holds no registration.")
        let listOnly = L("목록에서만 제거하면 RunnerBar가 지켜보지 않을 뿐, 나머지는 그대로예요.",
                         "Removing it from the list only means RunnerBar stops watching it. Everything else stays.")
        let choice = Dialog.confirm(
            L("\(runner.displayName) 러너를 제거할까요?", "Remove \(runner.displayName)?"),
            "\(everything)\n\n\(folders)\n\n\(listOnly)",
            actions: (L("완전히 제거", "Remove completely"), L("목록에서만 제거", "Remove from list only"))
        )
        switch choice {
        case 0: removeInstances(of: runner, downTo: 0)
        case 1: removeFromList(runner, hiding: registered)
        default: break
        }
    }

    private func removeFromList(_ runner: RunnerConfig, hiding: Bool = false) {
        watchdog.reset(runner.instances())
        update { config in
            config.runners.removeAll { $0.id == runner.id }
            if hiding { config.hiddenRunnerPaths = (config.hiddenRunnerPaths ?? []) + [runner.runnerPath] }
        }
        refresh(force: true)
    }

    /// Removes runners from GitHub and this Mac until `target` are left.
    private func removeInstances(of runner: RunnerConfig, downTo target: Int) {
        let removed = Array(runner.instances().dropFirst(target))
        let ids = Set(removed.map(\.instanceID))
        let reasons = removed.filter { FileManager.default.fileExists(atPath: $0.runnerPath) }
            .compactMap { RunnerRemoval().reasonToKeepFolder($0.runnerPath) }
        guard reasons.isEmpty else {
            return Dialog.error(
                L("폴더를 지우면 안 될 것 같아 멈췄어요", "Stopped, because this folder may hold something else"),
                reasons.joined(separator: "\n") + "\n\n" + L("아무것도 바꾸지 않았어요.", "Nothing was changed.")
            )
        }
        guard mayInterrupt(ids) else { return }
        // If the removal stops halfway, the watchdog must not bring the runner back.
        if target == 0 {
            guard update({ config in
                for index in config.runners.indices where config.runners[index].id == runner.id { config.runners[index].userStopped = true }
            }) else { return }
        }
        watchdog.reset(removed)
        changing.formUnion(ids)
        rebuild()
        Task {
            // Last one first, so a failure leaves no gap in the numbering.
            var count = runner.instanceCount
            var failure: String?
            var unregister = true
            for instance in removed.reversed() {
                var result = await removeInstance(instance, unregister: unregister)
                if case .stillOnGitHub(let reason) = result, askToRemoveFromThisMacOnly(instance, reason) {
                    unregister = false
                    result = await removeInstance(instance, unregister: false)
                }
                if let result {
                    if case .notRemoved(let reason) = result { failure = "\(instance.runnerName): \(reason.suffix(400))" }
                    break
                }
                count = instance.index - 1
            }
            changing.subtract(ids)
            if count == 0 { removeFromList(runner) } else { finishScaling(runner, count: count) }
            if let failure { Dialog.error(L("러너를 다 제거하지 못했어요", "Couldn't finish removing the runner"), failure) }
        }
    }

    private func removeInstance(_ instance: RunnerInstance, unregister: Bool) async -> RunnerRemoval.Failure? {
        await inBackground {
            do {
                try RunnerRemoval().remove(instance, unregister: unregister)
                return nil
            } catch {
                return error as? RunnerRemoval.Failure ?? .notRemoved(error.localizedDescription)
            }
        }
    }

    private func askToRemoveFromThisMacOnly(_ instance: RunnerInstance, _ reason: String) -> Bool {
        Dialog.confirm(
            L("GitHub 등록을 해제하지 못했어요", "Couldn't delete the registration on GitHub"),
            L("\(instance.runnerName) 러너는 중지했고 파일은 그대로예요. 이 맥에서만 제거하면 GitHub에는 오프라인 러너로 남고, 나중에 저장소 설정에서 지울 수 있어요.",
              "\(instance.runnerName) is stopped and its files are still here. If you remove it from this Mac only, GitHub keeps listing it as offline until you delete it in the repository settings.")
                + "\n\n\(reason.suffix(400))",
            action: L("이 맥에서만 제거", "Remove from this Mac only")
        )
    }

    func addFound(_ path: String) {
        guard let runner = report?.found.first(where: { $0.runnerPath == path }) else { return }
        add(runner)
    }

    func hideFound(_ path: String) {
        update { $0.hiddenRunnerPaths = ($0.hiddenRunnerPaths ?? []) + [path] }
        refresh(force: true)
    }

    /// For runners installed somewhere else than `~/actions-runners`, and hidden ones.
    func addFromFolder() -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("actions-runners")
        panel.message = L("이미 등록한 러너의 폴더를 골라 주세요", "Choose the folder of a runner you already registered")
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        guard let info = RunnerFiles.registration(at: url.path) else {
            Dialog.error(L("이 폴더에는 러너가 없어요", "There is no runner in this folder"),
                         L("config.sh로 등록을 마친 러너 폴더를 골라 주세요.", "Choose a runner folder where config.sh has been run."))
            return false
        }
        guard !config.runners.contains(where: { $0.instances().contains { $0.runnerPath == url.path } }) else {
            Dialog.error(L("이미 목록에 있어요", "It is already in the list"), url.path)
            return false
        }
        add(RunnerConfig(id: url.lastPathComponent, displayName: info.repo, owner: info.owner, repo: info.repo,
                         runnerName: info.name, runnerPath: url.path, labels: [],
                         mode: (RunnerFiles.hasService(at: url.path) ? RunnerMode.service : .gui).rawValue))
        return true
    }

    private func add(_ runner: RunnerConfig) {
        var runner = runner
        runner.id = uniqueID(runner.id)
        update { config in
            config.runners.append(runner)
            config.hiddenRunnerPaths?.removeAll { $0 == runner.runnerPath }
        }
        selection = runner.id
        refresh(force: true)
    }

    private func uniqueID(_ base: String) -> String {
        let taken = Set(config.runners.map(\.id))
        guard taken.contains(base) else { return base }
        return (2...).lazy.map { "\(base)-\($0)" }.first { !taken.contains($0) }!
    }

    // MARK: - Register and scale

    func repositories() async -> [String] {
        await inBackground {
            let result = Shell.run(["gh", "repo", "list", "--limit", "200", "--json", "nameWithOwner", "--jq", ".[].nameWithOwner"], timeout: 30)
            return result.status == 0 ? result.output.split(separator: "\n").map(String.init) : []
        }
    }

    /// Returns what went wrong, or nil. Runners that did register are kept either way.
    func register(_ draft: RunnerDraft, progress: @escaping @MainActor (Int) -> Void) async -> String? {
        guard let first = draft.config(id: draft.ownerAndRepo?.repo.lowercased() ?? "") else { return nil }
        let (reached, failure) = await registerInstances(first.instances(), progress: progress)
        if reached > 0 {
            var runner = first
            runner.replicas = reached
            add(runner)
            for instance in runner.instances() { startedByHand[instance.instanceID] = Date() }
        }
        return failure
    }

    private func registerInstances(_ instances: [RunnerInstance], progress: @MainActor (Int) -> Void = { _ in }) async -> (done: Int, failure: String?) {
        let monitor = monitor
        for (index, instance) in instances.enumerated() {
            progress(index + 1)
            let result = await inBackground { monitor.registerInstance(instance) }
            if result.status != 0 {
                return (index, "\(instance.runnerName): \(String(result.output.trimmingCharacters(in: .whitespacesAndNewlines).suffix(400)))")
            }
        }
        return (instances.count, nil)
    }

    func scale(_ id: String) {
        guard let runner = config.runners.first(where: { $0.id == id }) else { return }
        let current = runner.instanceCount
        guard let target = Dialog.number(
            L("러너 개수 바꾸기", "Change runner count"),
            L("\(runner.displayName)에서 동시에 실행할 작업 수예요. 늘리면 GitHub에 새로 등록하고, 줄이면 뒤 번호부터 등록을 해제하고 폴더를 휴지통으로 옮겨요.",
              "How many jobs \(runner.displayName) can run at once. More runners are registered on GitHub; removing starts with the highest number, deletes its registration and moves its folder to the Trash."),
            value: current, range: 1...16, action: L("바꾸기", "Change")
        ), target != current else { return }

        if target > current {
            var scaled = runner
            scaled.replicas = target
            let added = Array(scaled.instances().dropFirst(current))
            Task {
                let (done, failure) = await registerInstances(added)
                finishScaling(runner, count: current + done, failure: failure)
                for instance in added.prefix(done) { startedByHand[instance.instanceID] = Date() }
            }
        } else {
            removeInstances(of: runner, downTo: target)
        }
    }

    private func finishScaling(_ runner: RunnerConfig, count: Int, failure: String? = nil) {
        // Keep the ones that did register, or they would run unmanaged.
        if count != runner.instanceCount { updateRunner(runner.id) { $0.replicas = count } }
        refresh(force: true)
        if let failure { Dialog.error(L("러너 개수를 다 바꾸지 못했어요", "Couldn't finish changing the count"), failure) }
    }

    // MARK: - Jobs and links

    func cancel(_ job: JobItem, of id: String) {
        guard let runID = job.runID, let runner = config.runners.first(where: { $0.id == id }) else { return }
        guard Dialog.confirm(
            L("이 작업을 취소할까요?", "Cancel this job?"),
            L("'\(job.detail)' 실행 전체가 취소돼요. 같은 실행의 다른 작업도 멈춰요.", "This cancels the whole run '\(job.detail)', including its other jobs."),
            action: L("실행 취소하기", "Cancel run"), cancel: L("그대로 두기", "Keep running")
        ) else { return }
        let monitor = monitor
        perform(L("취소하지 못했어요", "Couldn't cancel it")) { monitor.cancelRun(owner: runner.owner, repo: runner.repo, runID: runID) }
    }

    func openLogs(_ id: String) {
        guard let runner = config.runners.first(where: { $0.id == id }) else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: runner.runnerPath).appendingPathComponent("_diag"))
    }

    func openGitHub(_ id: String) {
        guard let runner = config.runners.first(where: { $0.id == id }) else { return }
        open("https://github.com/\(runner.owner)/\(runner.repo)/settings/actions/runners")
    }

    func open(_ address: String) {
        guard let url = URL(string: address), url.scheme == "https" else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - This Mac

    func setAwake(_ on: Bool) {
        let monitor = monitor
        perform(L("전원 설정을 바꾸지 못했어요", "Couldn't change the power settings")) {
            on ? monitor.applyRunnerPowerPolicy() : monitor.restoreDefaultPowerPolicy()
        }
    }

    func setColima(_ on: Bool) {
        let monitor = monitor
        perform(on ? L("Colima를 켜지 못했어요", "Couldn't start Colima") : L("Colima를 끄지 못했어요", "Couldn't stop Colima")) {
            on ? monitor.startColima() : monitor.stopColima()
        }
    }

    private func perform(_ failure: String, _ work: @escaping @Sendable () -> ShellResult) {
        Task {
            let result = await inBackground(work)
            refresh(force: true)
            // -128: the user dismissed the administrator prompt.
            if result.status != 0, !result.output.contains("(-128)") { Dialog.error(failure, result.output) }
        }
    }

    func cleanUp() {
        let options = [
            L("멈춘 러너의 임시 파일과 node_modules", "Temporary files and node_modules of stopped runners"),
            L("Docker에서 쓰지 않는 이미지, 컨테이너, 볼륨 전부", "All unused Docker images, containers and volumes"),
            L("로컬 Supabase 끄기", "Stop local Supabase"),
            L("쓸 수 없는 iOS 시뮬레이터", "Unavailable iOS simulators")
        ]
        guard let chosen = Dialog.choose(
            L("무엇을 정리할까요?", "What should be cleaned up?"),
            L("지운 파일은 되돌릴 수 없어요. 켜져 있는 러너는 건드리지 않아요.", "Deleted files can't be restored. Running runners are left alone."),
            options: options, on: [0], action: L("정리", "Clean up")
        ), !chosen.isEmpty else { return }

        let monitor = monitor
        let instances = config.runners.flatMap { $0.instances() }.filter { RunnerFiles.isConfigured(at: $0.runnerPath) }
        Task {
            let before = report?.health.diskFreeGB
            let (failures, skipped, after) = await inBackground { () -> ([String], [String], Double?) in
                var failures: [String] = []
                var skipped: [String] = []
                func note(_ name: String, _ result: ShellResult) {
                    if result.status != 0 { failures.append("\(name): \(result.output.prefix(200))") }
                }
                if chosen.contains(0) {
                    for instance in instances {
                        if monitor.isRunning(instance) { skipped.append(instance.runnerName) }
                        else { note(instance.runnerName, monitor.cleanupWork(instance: instance)) }
                    }
                }
                if chosen.contains(1) { note("Docker", monitor.dockerPrune()) }
                if chosen.contains(2) { note("Supabase", monitor.supabaseStop()) }
                if chosen.contains(3) { note("Simulator", monitor.cleanupSimulators()) }
                return (failures, skipped, monitor.machineHealth().diskFreeGB)
            }
            refresh(force: true)
            var lines: [String] = []
            if let before, let after, after - before >= 0.1 {
                lines.append(L("\(String(format: "%.1f", after - before))GB를 비웠어요.", "Freed \(String(format: "%.1f", after - before)) GB."))
            }
            if !skipped.isEmpty {
                lines.append(L("켜져 있어서 건너뛴 러너: ", "Skipped because they are running: ") + skipped.joined(separator: ", "))
            }
            lines += failures
            if failures.isEmpty { Dialog.info(L("정리했어요", "Cleaned up"), lines.joined(separator: "\n\n")) }
            else { Dialog.error(L("일부를 정리하지 못했어요", "Some things couldn't be cleaned up"), lines.joined(separator: "\n\n")) }
        }
    }

    func checkAI() async -> [AIHealthReport] {
        let config = config
        return await inBackground { AIHealth.check(config) }
    }
}
