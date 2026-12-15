import Foundation
import UserNotifications

@MainActor
final class Watchdog {
    private let monitor: RunnerMonitor
    private var tracker = RecoveryTracker()
    private(set) var log: [WatchdogEvent] = []
    var onChange: (@MainActor () -> Void)?

    init(monitor: RunnerMonitor) {
        self.monitor = monitor
    }

    func requestNotificationPermission() {
        // Asking without an app bundle (`swift run`) crashes.
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { @Sendable _, _ in }
    }

    /// `skipping`: instances the user just started or restarted, which need a moment to connect.
    func evaluate(report: MonitorReport, config: RunnerBarConfig, skipping: Set<String> = []) {
        let settings = config.effectiveWatchdog
        guard settings.isEnabled else { return }
        let hungLabels = report.hangs.map { QueueHangs.normalized($0.labels) }

        for snapshot in report.snapshots where !skipping.contains(snapshot.instance.instanceID) {
            let id = snapshot.instance.instanceID
            let name = snapshot.instance.displayName
            let mine = QueueHangs.normalized(snapshot.labels)
            let urgent = hungLabels.contains { $0.isSubset(of: mine) }

            switch tracker.observe(id, snapshot.condition, maxAttempts: settings.maxAttempts, urgent: urgent) {
            case .nothing:
                break
            case .reportDown:
                record(.wentOffline, name)
            case .reportRecovered:
                record(.recovered, name)
            case .restart(let attempt):
                startRecovery(snapshot.instance, attempt: attempt, settings: settings)
            case .giveUp:
                record(.gaveUp(attempts: settings.maxAttempts), name)
                let title = L("\(name) 러너가 꺼져 있어요", "\(name) is offline")
                let body = L("\(settings.maxAttempts)번 다시 시작했지만 연결되지 않았어요. 직접 확인해 주세요.",
                             "Still offline after \(settings.maxAttempts) restarts. Please check it.")
                notify(title: title, body: body)
                if let slack = config.slackWebhookURL {
                    postSlack(url: slack, text: ":rotating_light: RunnerBar: \(title) \(body)")
                }
            }
        }

        for hang in report.hangs {
            let name = "\(hang.owner)/\(hang.repo)"
            let kind = WatchdogEvent.Kind.jobStuck(job: hang.jobName)
            if !log.contains(where: { $0.kind == kind && $0.name == name }) { record(kind, name) }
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
        record(.restarting(attempt: attempt, max: settings.maxAttempts), instance.displayName)

        let monitor = monitor
        let startsColima = settings.shouldStartColima
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, self.tracker.isRestarting(id, attempt: attempt) else { return }
            let result = await inBackground {
                if startsColima { _ = monitor.startColimaIfStopped() }
                return monitor.restartInstance(instance)
            }
            guard self.tracker.isRestarting(id, attempt: attempt) else { return }
            self.tracker.restartFinished(id, attempt: attempt)
            if result.status != 0 {
                let output = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
                self.record(.restartFailed(attempt: attempt, output: String(output.prefix(160))), instance.displayName)
            }
        }
    }

    private func record(_ kind: WatchdogEvent.Kind, _ name: String) {
        log.insert(WatchdogEvent(kind: kind, name: name), at: 0)
        if log.count > 100 { log.removeLast() }
        onChange?()
    }

    private func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        guard Bundle.main.bundleIdentifier != nil else { return }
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
