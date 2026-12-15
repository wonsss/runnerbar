import Foundation

struct RunnerBarConfig: Codable, Sendable {
    var language: String?
    var defaultAIProvider: String?
    var aiProviderFallbackOrder: [String]?
    var refreshIntervalSeconds: TimeInterval
    var runners: [RunnerConfig]
    var slackWebhookURL: String?
    var watchdog: WatchdogConfig?
    var diskWarnThresholdPercent: Int?
    /// Runners on this Mac the user does not want in RunnerBar; they are not offered again.
    var hiddenRunnerPaths: [String]?

    // When the config is edited by hand or by scripts, missing optional keys
    // must not fail the whole decode and fall back to defaultConfig — fill
    // defaults for absent keys instead.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        language = try c.decodeIfPresent(String.self, forKey: .language)
        defaultAIProvider = try c.decodeIfPresent(String.self, forKey: .defaultAIProvider)
        aiProviderFallbackOrder = try c.decodeIfPresent([String].self, forKey: .aiProviderFallbackOrder)
        refreshIntervalSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .refreshIntervalSeconds) ?? 20
        runners = try c.decodeIfPresent([RunnerConfig].self, forKey: .runners) ?? []
        slackWebhookURL = try c.decodeIfPresent(String.self, forKey: .slackWebhookURL)
        watchdog = try c.decodeIfPresent(WatchdogConfig.self, forKey: .watchdog)
        diskWarnThresholdPercent = try c.decodeIfPresent(Int.self, forKey: .diskWarnThresholdPercent)
        hiddenRunnerPaths = try c.decodeIfPresent([String].self, forKey: .hiddenRunnerPaths)
    }

    init(
        language: String? = nil,
        defaultAIProvider: String? = nil,
        aiProviderFallbackOrder: [String]? = nil,
        refreshIntervalSeconds: TimeInterval,
        runners: [RunnerConfig],
        slackWebhookURL: String? = nil,
        watchdog: WatchdogConfig? = nil,
        diskWarnThresholdPercent: Int? = nil
    ) {
        self.language = language
        self.defaultAIProvider = defaultAIProvider
        self.aiProviderFallbackOrder = aiProviderFallbackOrder
        self.refreshIntervalSeconds = refreshIntervalSeconds
        self.runners = runners
        self.slackWebhookURL = slackWebhookURL
        self.watchdog = watchdog
        self.diskWarnThresholdPercent = diskWarnThresholdPercent
    }

    static let initial = RunnerBarConfig(
        language: AppLanguage.english.rawValue,
        defaultAIProvider: AIProvider.codex.rawValue,
        aiProviderFallbackOrder: AIProvider.allCases.map(\.rawValue),
        refreshIntervalSeconds: 20,
        runners: [],
        slackWebhookURL: nil,
        watchdog: WatchdogConfig.defaults,
        diskWarnThresholdPercent: 15
    )

    var appLanguage: AppLanguage {
        AppLanguage(rawValue: language ?? "") ?? .english
    }

    var selectedAIProvider: AIProvider {
        AIProvider(rawValue: defaultAIProvider ?? "") ?? .codex
    }

    var effectiveAIFallbackOrder: [AIProvider] {
        let configured = aiProviderFallbackOrder?
            .compactMap(AIProvider.init(rawValue:)) ?? []
        if configured.isEmpty {
            return AIProvider.allCases
        }
        let missing = AIProvider.allCases.filter { !configured.contains($0) }
        return configured + missing
    }

    var effectiveWatchdog: WatchdogConfig {
        watchdog ?? .defaults
    }

    var effectiveDiskWarnThreshold: Int {
        diskWarnThresholdPercent ?? 15
    }
}

struct WatchdogConfig: Codable, Sendable {
    var enabled: Bool?
    var recoveryAttempts: Int?
    var recoveryBaseDelaySeconds: Double?
    var autoStartColima: Bool?

    static let defaults = WatchdogConfig(
        enabled: true,
        recoveryAttempts: 3,
        recoveryBaseDelaySeconds: 8,
        autoStartColima: true
    )

    var isEnabled: Bool { enabled ?? true }
    var maxAttempts: Int { recoveryAttempts ?? 3 }
    var baseDelay: Double { recoveryBaseDelaySeconds ?? 8 }
    var shouldStartColima: Bool { autoStartColima ?? true }
}

enum AppLanguage: String, Sendable {
    case english = "en"
    case korean = "ko"
}

enum AIProvider: String, CaseIterable, Sendable {
    case codex
    case claude

    var displayName: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude Code"
        }
    }

    var healthPrompt: String { "Say READY in one word." }
}

/// How RunnerBar starts/supervises a runner.
/// - `service`: GitHub's `svc.sh` LaunchAgent. Robust & independent, but runs in a
///   background launchd session (no GUI/Aqua session) — iOS Simulator / UI test jobs
///   fail there (e.g. New Architecture TurboModule registration breaks → app crashes
///   with "RNGoogleSignin could not be found").
/// - `gui`: RunnerBar launches `./run.sh` itself, so the runner inherits RunnerBar's GUI
///   (Aqua) session — required for Simulator/UI tests. It keeps running when RunnerBar
///   quits, but starts after a reboot only once RunnerBar does.
enum RunnerMode: String, Codable, Sendable {
    case service
    case gui
}

struct RunnerConfig: Codable, Identifiable, Sendable {
    var id: String
    var displayName: String
    var owner: String
    var repo: String
    var runnerName: String
    var runnerPath: String
    var labels: [String]
    var replicas: Int?
    /// "service" (default) or "gui". See `RunnerMode`.
    var mode: String?
    /// Restart this runner when it drops. Default true.
    var autoRecover: Bool?
    /// The user stopped it in RunnerBar, so it stays stopped until they start it.
    var userStopped: Bool?

    var recoversAutomatically: Bool { autoRecover ?? true }
    var isUserStopped: Bool { userStopped ?? false }

    var instanceCount: Int { max(1, replicas ?? 1) }

    var effectiveMode: RunnerMode { RunnerMode(rawValue: mode ?? "") ?? .service }

    func instances() -> [RunnerInstance] {
        (1...instanceCount).map { index in
            RunnerInstance(
                parentID: id,
                index: index,
                displayName: index == 1 ? displayName : "\(displayName) #\(index)",
                owner: owner,
                repo: repo,
                runnerName: Self.derivedRunnerName(base: runnerName, index: index),
                runnerPath: Self.derivedRunnerPath(base: runnerPath, index: index),
                labels: labels,
                mode: effectiveMode
            )
        }
    }

    static func derivedRunnerName(base: String, index: Int) -> String {
        index == 1 ? base : "\(base)-\(index)"
    }

    static func derivedRunnerPath(base: String, index: Int) -> String {
        index == 1 ? base : "\(base)-\(index)"
    }
}

struct RunnerInstance: Sendable, Hashable {
    var parentID: String
    var index: Int
    var displayName: String
    var owner: String
    var repo: String
    var runnerName: String
    var runnerPath: String
    var labels: [String]
    var mode: RunnerMode = .service

    var instanceID: String { "\(parentID)#\(index)" }
    var isGUI: Bool { mode == .gui }
}
