import Foundation
import UserNotifications

@MainActor
final class Watchdog {
    private let monitor: RunnerMonitor
    private var tracker = RecoveryTracker()
    private(set) var log: [WatchdogAlert] = []
    var onChange: (@MainActor () -> Void)?

    init(monitor: RunnerMonitor) {
        self.monitor = monitor
    }

    func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { @Sendable _, _ in }
    }

    func evaluate(report: MonitorReport, config: RunnerBarConfig) {
        let settings = config.effectiveWatchdog
        guard settings.isEnabled else { return }
        let hungLabels = report.hangs.map { QueueHangs.normalized($0.labels) }

        for snapshot in report.snapshots {
            let id = snapshot.instance.instanceID
            let name = snapshot.instance.displayName
            let mine = QueueHangs.normalized(snapshot.labels)
            let urgent = hungLabels.contains { $0.isSubset(of: mine) }

            switch tracker.observe(id, snapshot.condition, maxAttempts: settings.maxAttempts, urgent: urgent) {
            case .nothing:
                break
            case .reportDown:
                appendAlert(.offline, instanceID: id, displayName: name,
                            detail: "service=\(snapshot.serviceState.rawValue) github=\(snapshot.githubStatus ?? "unknown")")
            case .reportRecovered:
                appendAlert(.recoverySucceeded, instanceID: id, displayName: name, detail: "runner is online again")
            case .restart(let attempt):
                startRecovery(snapshot.instance, attempt: attempt, settings: settings)
            case .giveUp:
                appendAlert(.recoveryFailed, instanceID: id, displayName: name,
                            detail: "still offline after \(settings.maxAttempts) attempts — auto-recovery stopped")
                notify(title: "RunnerBar: \(name) is offline",
                       body: "Recovery failed after \(settings.maxAttempts) attempts.")
                if let slack = config.slackWebhookURL {
                    postSlack(url: slack, text: ":rotating_light: RunnerBar: \(name) recovery failed after \(settings.maxAttempts) attempts.")
                }
            }
        }

        // Hang alerts at the repo/label-group level (separate from instance log)
        for hang in report.hangs {
            let label = "\(hang.owner)/\(hang.repo)"
            let detail = "labels=[\(hang.labels.joined(separator: ","))] job=\(hang.jobName)"
            if !log.contains(where: { $0.kind == .hang && $0.displayName == label && $0.detail == detail }) {
                appendAlert(.hang, instanceID: nil, displayName: label, detail: detail)
            }
        }
    }

    /// The user took over (start/stop/restart): drop pending restarts and start counting afresh.
    func reset(_ instances: [RunnerInstance]) {
        for instance in instances { tracker.reset(instance.instanceID) }
    }

    func hasGivenUp(_ instance: RunnerInstance) -> Bool { tracker.hasGivenUp(instance.instanceID) }
    func restartAttempt(_ instance: RunnerInstance) -> Int? { tracker.restartAttempt(instance.instanceID) }

    private func startRecovery(_ instance: RunnerInstance, attempt: Int, settings: WatchdogConfig) {
        let id = instance.instanceID
        let delay = pow(2.0, Double(attempt - 1)) * settings.baseDelay
        appendAlert(.recoveryStarted, instanceID: id, displayName: instance.displayName,
                    detail: "attempt \(attempt)/\(settings.maxAttempts) in \(Int(delay))s")

        let monitor = monitor
        let startsColima = settings.shouldStartColima
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, self.tracker.isRestarting(id, attempt: attempt) else { return }
            let result = await Task.detached(priority: .userInitiated) { () -> ShellResult in
                if startsColima { _ = monitor.startColimaIfStopped() }
                return monitor.restartInstance(instance)
            }.value
            guard self.tracker.isRestarting(id, attempt: attempt) else { return }
            self.tracker.restartFinished(id, attempt: attempt)
            if result.status != 0 {
                self.appendAlert(.recoveryStarted, instanceID: id, displayName: instance.displayName,
                                 detail: "attempt \(attempt) failed: \(self.summarize(result.output))")
            }
        }
    }

    private func appendAlert(_ kind: WatchdogAlertKind, instanceID: String?, displayName: String, detail: String) {
        let alert = WatchdogAlert(timestamp: Date(), kind: kind, instanceID: instanceID, displayName: displayName, detail: detail)
        log.insert(alert, at: 0)
        if log.count > 100 { log.removeLast() }
        onChange?()
    }

    private func summarize(_ output: String) -> String {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "(no output)" }
        return String(trimmed.prefix(160))
    }

    private func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req) { @Sendable _ in }
    }

    private func postSlack(url: String, text: String) {
        guard let endpoint = URL(string: url) else { return }
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: Any] = ["text": text]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        URLSession.shared.dataTask(with: req).resume()
    }
}
