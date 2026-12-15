import Foundation

enum ConfigError: LocalizedError {
    case unreadable(path: String, reason: String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let path, let reason):
            "\(path) could not be read, so nothing was saved over it. Fix the file and try again.\n\n\(reason)"
        }
    }
}

/// Single owner of the config file. Scripts and people edit the same file, so
/// the store notices outside changes, and it never writes over a file it could
/// not read.
final class ConfigStore {
    let url: URL
    private(set) var current: RunnerBarConfig
    private(set) var loadError: String?
    private var stamp: Stamp?

    private struct Stamp: Equatable {
        var modified: Date?
        var size: Int?
    }

    init(url: URL = ConfigStore.defaultURL()) {
        self.url = url
        current = .initial
        if FileManager.default.fileExists(atPath: url.path) {
            load()
        } else {
            try? write(current)
        }
    }

    static func defaultURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let custom = environment["RUNNERBAR_CONFIG"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".runnerbar/config.json")
    }

    /// Reads the file again if it changed on disk. Returns whether `current` changed.
    @discardableResult
    func reloadIfChanged() -> Bool {
        guard FileManager.default.fileExists(atPath: url.path), diskStamp() != stamp else { return false }
        return load()
    }

    /// Applies `change` on top of what is on disk now, then saves.
    func update(_ change: (inout RunnerBarConfig) -> Void) throws {
        reloadIfChanged()
        if let loadError {
            throw ConfigError.unreadable(path: url.path, reason: loadError)
        }
        var next = current
        change(&next)
        try write(next)
        current = next
    }

    @discardableResult
    private func load() -> Bool {
        stamp = diskStamp()
        do {
            current = try JSONDecoder().decode(RunnerBarConfig.self, from: Data(contentsOf: url))
            loadError = nil
            return true
        } catch {
            // Keep the last good config in memory.
            loadError = String(describing: error)
            return false
        }
    }

    private func write(_ config: RunnerBarConfig) throws {
        let target = url.resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder.prettyPrinted.encode(config).write(to: target, options: .atomic)
        // The file can hold a Slack webhook URL, which is a secret.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        stamp = diskStamp()
    }

    private func diskStamp() -> Stamp {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)
        return Stamp(modified: attributes?[.modificationDate] as? Date, size: attributes?[.size] as? Int)
    }
}
