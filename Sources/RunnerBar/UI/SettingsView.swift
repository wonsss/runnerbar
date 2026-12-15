import SwiftUI

/// Every change is saved right away.
struct SettingsView: View {
    var model: AppModel
    @State private var slack = ""
    @State private var reports: [AIHealthReport] = []
    @State private var isChecking = false

    private var config: RunnerBarConfig { model.config }

    var body: some View {
        Form {
            if model.configError != nil {
                Label(L("설정 파일을 읽을 수 없어서 바꿔도 저장되지 않아요.", "The config file can't be read, so changes are not saved."), systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(.red)
            }
            Section(L("일반", "General")) {
                Picker(L("언어", "Language"), selection: setting(\.appLanguage) { $0.language = $1.rawValue }) {
                    Text("한국어").tag(AppLanguage.korean)
                    Text("English").tag(AppLanguage.english)
                }
                Picker(L("확인 주기", "Check every"), selection: setting(\.refreshIntervalSeconds) { $0.refreshIntervalSeconds = $1 }) {
                    ForEach(intervals, id: \.self) { Text(L("\(Int($0))초", "\(Int($0)) seconds")).tag($0) }
                }
                Picker(L("디스크 부족 경고", "Warn about disk space"), selection: setting(\.effectiveDiskWarnThreshold) { $0.diskWarnThresholdPercent = $1 }) {
                    ForEach(thresholds, id: \.self) { Text(L("\($0)% 아래로 남으면", "Below \($0)% free")).tag($0) }
                }
            }
            Section {
                Toggle(L("꺼진 러너를 자동으로 다시 시작", "Restart runners that drop"), isOn: watchdog(\.isEnabled) { $0.enabled = $1 })
                Group {
                    Stepper(L("\(config.effectiveWatchdog.maxAttempts)번까지 시도", "Try up to \(config.effectiveWatchdog.maxAttempts) times"),
                            value: watchdog(\.maxAttempts) { $0.recoveryAttempts = $1 }, in: 1...10)
                    Toggle(L("다시 시작할 때 Colima도 켜기", "Start Colima too"), isOn: watchdog(\.shouldStartColima) { $0.autoStartColima = $1 })
                }
                .disabled(!config.effectiveWatchdog.isEnabled)
                HStack {
                    SecureField("Slack webhook", text: $slack, prompt: Text("https://hooks.slack.com/services/…"))
                        .onSubmit(saveSlack)
                    Button(L("저장", "Save"), action: saveSlack).disabled(slack == (config.slackWebhookURL ?? ""))
                }
            } header: {
                Text(L("자동 복구", "Auto-recovery"))
            } footer: {
                Text(L("복구에 실패하면 맥 알림을 한 번 보내요. Slack 주소를 넣으면 Slack에도 보내요.",
                       "If that fails you get one notification, and one Slack message if you set a webhook."))
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                Picker(L("먼저 쓸 도구", "Use first"), selection: setting(\.selectedAIProvider) { config, provider in
                    config.defaultAIProvider = provider.rawValue
                    let others = config.effectiveAIFallbackOrder.filter { $0 != provider }
                    config.aiProviderFallbackOrder = ([provider] + others).map(\.rawValue)
                }) {
                    ForEach(AIProvider.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                ForEach(reports) { report in
                    VStack(alignment: .leading, spacing: 2) {
                        Label(title(report), systemImage: report.status == .ready ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                            .foregroundStyle(report.status == .ready ? .green : .red)
                        if !report.detail.isEmpty {
                            Text(report.detail).font(.system(size: 11)).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                }
                HStack {
                    Button(L("지금 쓸 수 있는지 확인", "Check now")) {
                        isChecking = true
                        Task {
                            reports = await model.checkAI()
                            isChecking = false
                        }
                    }
                    .disabled(isChecking)
                    if isChecking { ProgressView().controlSize(.small) }
                }
            } header: {
                Text(L("CI에서 쓰는 AI", "AI for CI scripts"))
            } footer: {
                Text(L("run-ai-analysis.sh가 쓰는 순서예요. 먼저 쓸 도구가 한도에 걸리면 다른 도구로 넘어가요.",
                       "The order run-ai-analysis.sh uses. It moves on when a tool hits its limit."))
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
            Section(L("설정 파일", "Config file")) {
                HStack {
                    Text((model.configURL.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button(L("열기", "Open")) { NSWorkspace.shared.open(model.configURL) }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 640)
        .onAppear { slack = config.slackWebhookURL ?? "" }
    }

    /// Keeps a value that was set by hand in the list.
    private var intervals: [TimeInterval] { Array(Set([10, 20, 30, 60, config.refreshIntervalSeconds])).sorted() }
    private var thresholds: [Int] { Array(Set([5, 10, 15, 20, 30, config.effectiveDiskWarnThreshold])).sorted() }

    private func saveSlack() {
        slack = slack.trimmingCharacters(in: .whitespacesAndNewlines)
        guard slack.isEmpty || URL(string: slack)?.scheme == "https" else {
            Dialog.error(L("주소를 확인해 주세요", "Check the address"), L("https://로 시작하는 Slack webhook 주소를 넣어 주세요.", "Enter a Slack webhook address that starts with https://."))
            return
        }
        model.update { $0.slackWebhookURL = slack.isEmpty ? nil : slack }
    }

    private func title(_ report: AIHealthReport) -> String {
        let name = report.provider.displayName
        return switch report.status {
        case .ready: L("\(name): 쓸 수 있어요", "\(name): ready")
        case .signedInButFailing: L("\(name): 로그인은 됐지만 실행하지 못했어요", "\(name): signed in, but it didn't run")
        case .failing: L("\(name): 쓸 수 없어요", "\(name): not available")
        }
    }

    private func setting<V>(_ read: KeyPath<RunnerBarConfig, V>, _ write: @escaping (inout RunnerBarConfig, V) -> Void) -> Binding<V> {
        Binding(get: { model.config[keyPath: read] }, set: { value in model.update { write(&$0, value) } })
    }

    private func watchdog<V>(_ read: KeyPath<WatchdogConfig, V>, _ write: @escaping (inout WatchdogConfig, V) -> Void) -> Binding<V> {
        Binding(get: { model.config.effectiveWatchdog[keyPath: read] }, set: { value in
            model.update { config in
                var watchdog = config.effectiveWatchdog
                write(&watchdog, value)
                config.watchdog = watchdog
            }
        })
    }
}
