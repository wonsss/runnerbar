import Foundation

/// How the watchdog should read one runner at one moment.
enum RunnerCondition: Equatable, Sendable {
    case healthy
    case down
    /// Not enough information, or a job is running: leave it alone, forget nothing.
    case unclear
    /// Stopped on purpose, auto-recovery off, or not registered on this Mac.
    case excluded
}

/// Decides when to restart a runner and when to stop trying. No I/O.
struct RecoveryTracker {
    enum Decision: Equatable {
        case nothing
        case reportDown
        case restart(attempt: Int)
        /// Returned once per outage.
        case giveUp
        case reportRecovered
    }

    private enum Phase: Equatable {
        case suspect
        case restarting(attempt: Int)
        case settling(attempt: Int, until: Date)
        case gaveUp
    }

    /// Time a restarted runner gets to show up as online on GitHub.
    var settleTime: TimeInterval = 60
    private var phases: [String: Phase] = [:]

    init(settleTime: TimeInterval = 60) {
        self.settleTime = settleTime
    }

    mutating func observe(_ id: String, _ condition: RunnerCondition, maxAttempts: Int, urgent: Bool, now: Date = Date()) -> Decision {
        switch condition {
        case .unclear:
            return .nothing
        case .excluded:
            phases[id] = nil
            return .nothing
        case .healthy:
            guard let phase = phases[id] else { return .nothing }
            if case .restarting = phase { return .nothing }
            phases[id] = nil
            return .reportRecovered
        case .down:
            break
        }

        switch phases[id] {
        case nil where !urgent:
            phases[id] = .suspect
            return .reportDown
        case nil, .suspect:
            return attempt(1, id, maxAttempts)
        case .restarting, .gaveUp:
            return .nothing
        case .settling(let done, let until):
            return now < until ? .nothing : attempt(done + 1, id, maxAttempts)
        }
    }

    mutating func restartFinished(_ id: String, attempt: Int, now: Date = Date()) {
        guard isRestarting(id, attempt: attempt) else { return }
        phases[id] = .settling(attempt: attempt, until: now.addingTimeInterval(settleTime))
    }

    /// False once someone stopped or restarted the runner by hand meanwhile.
    func isRestarting(_ id: String, attempt: Int) -> Bool {
        phases[id] == .restarting(attempt: attempt)
    }

    func restartAttempt(_ id: String) -> Int? {
        switch phases[id] {
        case .restarting(let n), .settling(let n, _): n
        default: nil
        }
    }

    func hasGivenUp(_ id: String) -> Bool { phases[id] == .gaveUp }

    mutating func reset(_ id: String) { phases[id] = nil }

    private mutating func attempt(_ n: Int, _ id: String, _ maxAttempts: Int) -> Decision {
        if n > maxAttempts {
            phases[id] = .gaveUp
            return .giveUp
        }
        phases[id] = .restarting(attempt: n)
        return .restart(attempt: n)
    }
}
