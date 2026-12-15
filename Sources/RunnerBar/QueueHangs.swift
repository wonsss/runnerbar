import Foundation

enum QueueHangs {
    /// Queued jobs that only our runners are meant to take, while no online
    /// runner of the repository (on this Mac or any other) can take them.
    static func compute(
        owner: String,
        repo: String,
        jobs: [GitHubJob],
        ourLabels: [[String]],
        repoRunners: [GitHubRunner]
    ) -> [QueueHang] {
        let ours = ourLabels.map(normalized)
        let online = repoRunners.filter { $0.status == "online" }.map { normalized($0.labels.map(\.name)) }
        return jobs.compactMap { job in
            guard job.status == "queued", let labels = job.labels, !labels.isEmpty else { return nil }
            let wanted = normalized(labels)
            guard ours.contains(where: wanted.isSubset), !online.contains(where: wanted.isSubset) else { return nil }
            return QueueHang(owner: owner, repo: repo, labels: labels, jobName: job.name, runID: job.runID ?? 0, htmlURL: job.htmlURL)
        }
    }

    /// GitHub matches labels without regard to case.
    static func normalized(_ labels: [String]) -> Set<String> {
        Set(labels.map { $0.lowercased() })
    }
}
