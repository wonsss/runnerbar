import Foundation

struct AIHealthReport: Sendable, Identifiable {
    enum Status: Sendable { case ready, signedInButFailing, failing }

    var provider: AIProvider
    var status: Status
    var detail: String
    var id: String { provider.rawValue }
}

/// Asks each AI command line tool for one word, to see whether CI could use it now.
enum AIHealth {
    private static let timeout: TimeInterval = 90
    private static let claudeKeys = ["ANTHROPIC_API_KEY", "CLAUDE_API_KEY"]

    static func check(_ config: RunnerBarConfig) -> [AIHealthReport] {
        let folder = workingFolder(config)
        return config.effectiveAIFallbackOrder.map { check($0, in: folder) }
    }

    private static func check(_ provider: AIProvider, in folder: String) -> AIHealthReport {
        let result: ShellResult
        switch provider {
        case .codex:
            let first = Shell.run(["codex", "exec", provider.healthPrompt], cwd: folder, timeout: timeout)
            let untrusted = first.status != 0 && first.output.localizedCaseInsensitiveContains("trusted directory")
            result = untrusted
                ? Shell.run(["codex", "exec", "--skip-git-repo-check", provider.healthPrompt], cwd: folder, timeout: timeout)
                : first
        case .claude:
            result = Shell.run(["claude", "-p", provider.healthPrompt, "--max-turns", "1"], cwd: folder, unsetEnvironmentKeys: claudeKeys, timeout: timeout)
        }
        if result.status == 0, result.output.localizedCaseInsensitiveContains("READY") {
            return AIHealthReport(provider: provider, status: .ready, detail: "")
        }
        let detail = result.output.split(separator: "\n").prefix(6).joined(separator: "\n")
        if provider == .claude {
            let login = Shell.run(["claude", "auth", "status"], cwd: folder, unsetEnvironmentKeys: claudeKeys, timeout: 20)
            if login.status == 0, login.output.localizedCaseInsensitiveContains("\"loggedIn\": true") {
                return AIHealthReport(provider: provider, status: .signedInButFailing, detail: detail)
            }
        }
        return AIHealthReport(provider: provider, status: .failing, detail: detail)
    }

    /// A checked out repository if there is one: the tools behave differently outside of git.
    private static func workingFolder(_ config: RunnerBarConfig) -> String {
        config.runners.map { "\($0.runnerPath)/_work/\($0.repo)/\($0.repo)" }
            .first { FileManager.default.fileExists(atPath: $0 + "/.git") }
            ?? FileManager.default.homeDirectoryForCurrentUser.path
    }
}
