import Foundation
@testable import RunnerBar

/// A scratch folder that disappears with the test.
final class TemporaryFolder {
    let path: String

    init() throws {
        path = FileManager.default.temporaryDirectory.appendingPathComponent("runnerbar-tests-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(atPath: path) }

    func write(_ text: String, to name: String, executable: Bool = false) throws {
        let url = URL(fileURLWithPath: path).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        if executable {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
    }

    func addRunner(_ folder: String, name: String, repo: String = "app") throws {
        try write(#"{"agentName":"\#(name)","gitHubUrl":"https://github.com/me/\#(repo)"}"#, to: "\(folder)/.runner")
    }
}

func runner(id: String = "app", name: String = "mac", path: String, replicas: Int? = nil, mode: RunnerMode = .service) -> RunnerConfig {
    RunnerConfig(id: id, displayName: id, owner: "me", repo: "app", runnerName: name, runnerPath: path,
                 labels: ["self-hosted"], replicas: replicas, mode: mode.rawValue)
}

func snapshot(
    service: ServiceState = .started,
    github: String? = "online",
    reachable: Bool = true,
    runsJob: Bool = false,
    registration: RegistrationState = .registered,
    change: (inout RunnerConfig) -> Void = { _ in }
) -> RunnerSnapshot {
    var config = runner(path: "/tmp/none")
    change(&config)
    return RunnerSnapshot(
        parent: config, instance: config.instances()[0], serviceState: service, registration: registration,
        githubReachable: reachable, runsJobLocally: runsJob, githubStatus: github, busy: false,
        labels: [], error: nil, currentRuns: [], recentEvents: []
    )
}
