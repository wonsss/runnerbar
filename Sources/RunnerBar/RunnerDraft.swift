import Foundation

/// What the add-runner form holds. Everything but the repository has a default.
struct RunnerDraft: Equatable, Sendable {
    var repository = ""
    var displayName = ""
    var count = 1
    var mode = RunnerMode.service
    var labels = ""
    var runnerName = ""
    var folder = ""

    enum Problem: Equatable { case badRepository, alreadyListed, folderTaken }

    /// Accepts "owner/name" and any github.com URL of the repository.
    var ownerAndRepo: (owner: String, repo: String)? {
        var text = repository.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = text.range(of: #"^(https?://|git@)?(www\.)?github\.com[/:]"#, options: .regularExpression) {
            text.removeSubrange(range)
        }
        let parts = text.split(separator: "/").map(String.init)
        guard parts.count >= 2, parts.count == 2 || text != repository else { return nil }
        let repo = parts[1].hasSuffix(".git") ? String(parts[1].dropLast(4)) : parts[1]
        let allowed = #"^[A-Za-z0-9._-]+$"#
        guard [parts[0], repo].allSatisfy({ $0.range(of: allowed, options: .regularExpression) != nil && $0 != "." && $0 != ".." }) else { return nil }
        return (parts[0], repo)
    }

    private var repoID: String { (ownerAndRepo?.repo ?? "").lowercased() }

    var defaultLabel: String { repoID.isEmpty ? "" : "\(repoID)-runner" }

    var defaultRunnerName: String {
        guard !repoID.isEmpty else { return "" }
        let host = ProcessInfo.processInfo.hostName.lowercased().replacingOccurrences(of: ".local", with: "")
            .filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        return host.isEmpty ? "\(repoID)-runner" : "\(host)-\(repoID)"
    }

    var defaultFolder: String { repoID.isEmpty ? "" : "~/actions-runners/\(repoID)" }

    func config(id: String) -> RunnerConfig? {
        guard let (owner, repo) = ownerAndRepo else { return nil }
        let custom = labels.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return RunnerConfig(
            id: id,
            displayName: value(displayName) ?? repo,
            owner: owner,
            repo: repo,
            runnerName: value(runnerName) ?? defaultRunnerName,
            runnerPath: ((value(folder) ?? defaultFolder) as NSString).expandingTildeInPath,
            labels: custom.isEmpty ? [defaultLabel] : custom,
            replicas: count,
            mode: mode.rawValue
        )
    }

    func problem(existing: [RunnerConfig]) -> Problem? {
        guard let config = config(id: "new") else { return .badRepository }
        let mine = config.instances()
        let theirs = existing.flatMap { $0.instances() }
        if theirs.contains(where: { other in
            mine.contains { $0.owner == other.owner && $0.repo == other.repo && $0.runnerName == other.runnerName }
        }) { return .alreadyListed }
        if mine.contains(where: { RunnerFiles.isConfigured(at: $0.runnerPath) }) { return .folderTaken }
        return nil
    }

    private func value(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
