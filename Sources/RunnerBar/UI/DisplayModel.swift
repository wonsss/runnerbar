import SwiftUI

/// Everything the views need, already decided. Views never interpret raw
/// service/GitHub states themselves.
enum RunnerState: Equatable, Sendable {
    case busy
    case idle
    case stopped
    case recovering(attempt: Int, max: Int)
    case offline
    /// A start, stop or restart is on its way, or the runner has not connected yet.
    case changing
    /// No runner in the folder: removed, or moved to another Mac.
    case notRegistered
    /// Set up here, but GitHub no longer lists it.
    case missingOnGitHub
    case unknown

    var title: String {
        switch self {
        case .busy: L("작업 중", "Running")
        case .idle: L("대기 중", "Idle")
        case .stopped: L("중지됨", "Stopped")
        case .recovering(let a, let m): L("복구 중 \(a)/\(m)", "Recovering \(a)/\(m)")
        case .offline: L("응답 없음", "Offline")
        case .changing: L("연결 중", "Connecting")
        case .notRegistered: L("이 맥에 없음", "Not on this Mac")
        case .missingOnGitHub: L("GitHub에 없음", "Not on GitHub")
        case .unknown: L("확인 불가", "Unknown")
        }
    }

    var color: Color {
        switch self {
        case .busy: .blue
        case .idle: .green
        case .recovering: .orange
        case .offline, .missingOnGitHub: .red
        case .stopped, .changing, .notRegistered, .unknown: .secondary
        }
    }

    var symbol: String {
        switch self {
        case .busy: "play.circle.fill"
        case .idle: "checkmark.circle.fill"
        case .stopped: "pause.circle.fill"
        case .recovering: "arrow.clockwise.circle.fill"
        case .offline: "exclamationmark.circle.fill"
        case .changing: "ellipsis.circle.fill"
        case .notRegistered: "minus.circle"
        case .missingOnGitHub: "exclamationmark.circle.fill"
        case .unknown: "questionmark.circle"
        }
    }

    var isOnline: Bool { self == .busy || self == .idle }
    var needsAttention: Bool { self == .offline || self == .missingOnGitHub }

    /// Higher wins when a group is summarised by one state.
    var severity: Int {
        switch self {
        case .offline: 8
        case .missingOnGitHub: 7
        case .recovering: 6
        case .busy: 5
        case .changing: 4
        case .unknown: 3
        case .idle: 2
        case .stopped: 1
        case .notRegistered: 0
        }
    }
}

enum JobResult: Sendable { case running, succeeded, failed, canceled }

struct JobItem: Identifiable, Sendable {
    var id: String
    var title: String
    var detail: String
    var started: Date
    var ended: Date?
    var result: JobResult
    var url: String?
    var instance: String?
    var runID: Int64?
}

struct InstanceItem: Identifiable, Sendable {
    var id: String
    var name: String
    var state: RunnerState
    var job: JobItem?
}

struct GroupItem: Identifiable, Sendable {
    var id: String
    var name: String
    var repo: String
    var labels: [String]
    var path: String
    var runsInGUI: Bool
    var autoRecover: Bool
    var instances: [InstanceItem]
    var recent: [JobItem]
    var problem: String?

    var state: RunnerState {
        instances.map(\.state).max { $0.severity < $1.severity } ?? .unknown
    }
    var jobs: [JobItem] { instances.compactMap(\.job) }
}

struct FoundRunner: Identifiable, Sendable {
    var id: String { path }
    var name: String
    var repo: String
    var path: String
}

struct HistoryItem: Identifiable, Sendable {
    var id: String
    var date: Date
    var title: String
    var detail: String
    var state: RunnerState
}

struct MachineItem: Sendable {
    var diskFreeGB: Double?
    var diskTotalGB: Double?
    var diskLow: Bool
    var staysAwake: Bool?
    var docker: Bool?
    var colimaInstalled: Bool
    var colima: Bool?
}

struct DashboardModel: Sendable {
    var groups: [GroupItem]
    var found: [FoundRunner]
    var history: [HistoryItem]
    var machine: MachineItem
    var checkedAt: Date?
    var autoRecoveryOn: Bool

    static let empty = DashboardModel(
        groups: [], found: [], history: [],
        machine: MachineItem(diskLow: false, colimaInstalled: false), checkedAt: nil, autoRecoveryOn: true
    )

    var instances: [InstanceItem] { groups.flatMap(\.instances) }
    var busyCount: Int { instances.filter { $0.state == .busy }.count }
    var problems: [GroupItem] { groups.filter { $0.state.needsAttention } }

    var headline: String {
        if checkedAt == nil { return L("확인하고 있어요", "Checking…") }
        if groups.isEmpty { return L("등록된 러너가 없어요", "No runners yet") }
        if !problems.isEmpty {
            return problems.count == 1
                ? L("\(problems[0].name) 러너를 확인해 주세요", "Check the \(problems[0].name) runner")
                : L("러너 \(problems.count)곳을 확인해 주세요", "\(problems.count) runners need attention")
        }
        if busyCount > 0 { return L("\(busyCount)개 작업 실행 중", busyCount == 1 ? "1 job running" : "\(busyCount) jobs running") }
        if instances.contains(where: { if case .recovering = $0.state { true } else { false } }) {
            return L("러너를 다시 시작하고 있어요", "Restarting a runner")
        }
        if instances.contains(where: { $0.state == .unknown }) { return L("GitHub에 연결할 수 없어요", "Can't reach GitHub") }
        if instances.contains(where: { $0.state == .idle }) { return L("실행 중인 작업이 없어요", "No jobs running") }
        return L("실행 중인 러너가 없어요", "No runners online")
    }

    var subline: String {
        let instances = instances.filter { $0.state != .notRegistered }
        let online = instances.filter(\.state.isOnline).count
        return L("러너 \(instances.count)개 중 \(online)개 온라인", "\(online) of \(instances.count) online")
    }
}

enum Format {
    /// GitHub writes "2026-10-12T08:45:26Z", runner logs "2026-10-12 08:45:26Z".
    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        return try? Date(text.replacingOccurrences(of: " ", with: "T"), strategy: .iso8601)
    }

    static func elapsed(_ from: Date, _ to: Date) -> String {
        let s = max(0, Int(to.timeIntervalSince(from)))
        if s < 60 { return L("\(s)초", "\(s)s") }
        if s < 3600 { return L("\(s / 60)분 \(s % 60)초", "\(s / 60)m \(s % 60)s") }
        return L("\(s / 3600)시간 \(s % 3600 / 60)분", "\(s / 3600)h \(s % 3600 / 60)m")
    }

    static func when(_ date: Date, now: Date = Date()) -> String {
        let s = now.timeIntervalSince(date)
        if s < 60 { return L("방금", "just now") }
        if s < 3600 { return L("\(Int(s / 60))분 전", "\(Int(s / 60))m ago") }
        let f = DateFormatter()
        f.locale = Locale(identifier: L("ko_KR", "en_US"))
        f.setLocalizedDateFormatFromTemplate(Calendar.current.isDate(date, inSameDayAs: now) ? "jm" : "MMMdjm")
        return f.string(from: date)
    }
}
