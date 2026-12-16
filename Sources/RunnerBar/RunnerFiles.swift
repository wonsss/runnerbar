import Foundation

/// What the runner's own folder says about it.
enum RunnerFiles {
    struct Registration: Equatable, Sendable {
        var name: String
        var owner: String
        var repo: String
        /// GitHub's ID for this registration.
        var id: Int?
    }

    static func registration(at path: String) -> Registration? {
        guard var data = try? Data(contentsOf: URL(fileURLWithPath: path).appendingPathComponent(".runner")) else { return nil }
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { data = data.dropFirst(3) }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = json["agentName"] as? String,
              let gitHubURL = json["gitHubUrl"] as? String
        else { return nil }
        let parts = URL(string: gitHubURL)?.pathComponents.filter { $0 != "/" } ?? []
        guard parts.count == 2 else { return nil } // organization runners are not supported
        return Registration(name: name, owner: parts[0], repo: parts[1], id: json["agentId"] as? Int)
    }

    static func isConfigured(at path: String) -> Bool {
        FileManager.default.fileExists(atPath: path + "/.runner")
    }

    static func hasService(at path: String) -> Bool {
        FileManager.default.fileExists(atPath: path + "/.service")
    }

    /// The listener talks to GitHub; `run.sh` and `run-helper.sh` start it and wait for it.
    static func listenerPID(at path: String) -> Int32? {
        pid(of: "bin/Runner\\.Listener", at: path)
    }

    static func isAlive(at path: String) -> Bool {
        pid(of: "(bin/Runner\\.Listener|run\\.sh|run-helper\\.sh)", at: path) != nil
    }

    /// The worker process exists only while a job is running.
    static func isRunningJob(at path: String) -> Bool {
        pid(of: "bin/Runner\\.Worker", at: path) != nil
    }

    /// Anchored at the start of the command line, so an editor or `tail` that has one of
    /// the files open is not mistaken for the runner.
    private static func pid(of program: String, at path: String) -> Int32? {
        let folders = spellings(of: path).map(NSRegularExpression.escapedPattern).joined(separator: "|")
        let result = Shell.run(["pgrep", "-f", "^([^ ]*sh )?(\(folders))/\(program)( |$)"], timeout: 10)
        guard result.status == 0 else { return nil }
        return result.output.split(whereSeparator: \.isWhitespace).compactMap { Int32($0) }.first
    }

    /// A process shows the path it was started with, and `run.sh` resolves symlinks first,
    /// so one folder can appear under several names.
    static func spellings(of path: String) -> [String] {
        let given = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        var names: Set = [given, (given as NSString).standardizingPath]
        if let resolved = realpath(given, nil) {
            let real = String(cString: resolved)
            free(resolved)
            names.formUnion([real, (real as NSString).standardizingPath])
        }
        return names.sorted()
    }
}

/// Runners that are set up on this Mac but missing from the config.
enum RunnerDiscovery {
    static func find(
        in root: String = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("actions-runners").path,
        known runners: [RunnerConfig]
    ) -> [RunnerConfig] {
        let knownPaths = Set(runners.flatMap { $0.instances().map { standardized($0.runnerPath) } })
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
        var remaining: [(path: String, info: RunnerFiles.Registration)] = names.compactMap { name in
            let path = standardized("\(root)/\(name)")
            guard !knownPaths.contains(path), let info = RunnerFiles.registration(at: path) else { return nil }
            return (path, info)
        }

        var found: [RunnerConfig] = []
        while !remaining.isEmpty {
            let base = remaining.removeFirst()
            // Fold "<name>-2", "<name>-3"… into replicas of the same entry.
            var replicas = 1
            while let next = remaining.firstIndex(where: {
                $0.path == RunnerConfig.derivedRunnerPath(base: base.path, index: replicas + 1)
                    && $0.info.name == RunnerConfig.derivedRunnerName(base: base.info.name, index: replicas + 1)
                    && $0.info.owner == base.info.owner && $0.info.repo == base.info.repo
            }) {
                remaining.remove(at: next)
                replicas += 1
            }
            found.append(RunnerConfig(
                id: (base.path as NSString).lastPathComponent,
                displayName: base.info.repo,
                owner: base.info.owner,
                repo: base.info.repo,
                runnerName: base.info.name,
                runnerPath: base.path,
                labels: [],
                replicas: replicas,
                mode: (RunnerFiles.hasService(at: base.path) ? RunnerMode.service : .gui).rawValue
            ))
        }
        return found
    }

    private static func standardized(_ path: String) -> String {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
    }
}
