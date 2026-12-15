import SwiftUI

struct StateDot: View {
    var state: RunnerState
    var size: CGFloat = 8
    var body: some View {
        Circle()
            .fill(state.color)
            .frame(width: size, height: size)
            .accessibilityLabel(state.title)
    }
}

/// One square per instance, so "2 of 4 busy" is visible without reading.
struct InstanceStrip: View {
    var instances: [InstanceItem]
    var body: some View {
        HStack(spacing: 3) {
            ForEach(instances) { i in
                RoundedRectangle(cornerRadius: 2)
                    .fill(i.state.color.opacity(i.state == .idle ? 0.55 : 1))
                    .frame(width: 10, height: 10)
                    .help("\(i.name): \(i.state.title)")
            }
        }
    }
}

/// Ticks by itself, so the rest of the screen is not redrawn every second.
struct Elapsed: View {
    var since: Date
    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { context in
            Text(Format.elapsed(since, context.date)).monospacedDigit()
        }
    }
}

struct Face<Content: View>: View {
    var title: String?
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title).font(.system(size: 13, weight: .semibold))
            }
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

struct JobIcon: View {
    var result: JobResult
    var body: some View {
        switch result {
        case .running: Image(systemName: "play.circle.fill").foregroundStyle(.blue)
        case .succeeded: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        case .canceled: Image(systemName: "slash.circle").foregroundStyle(.secondary)
        }
    }
}

@MainActor
struct Actions {
    var refresh: () -> Void = {}
    var openWindow: (String?) -> Void = { _ in }
    var openSettings: () -> Void = {}
    var start: (String) -> Void = { _ in }
    var stop: (String) -> Void = { _ in }
    var restart: (String) -> Void = { _ in }
    var controlAll: (AppModel.ControlAction) -> Void = { _ in }
    var remove: (String) -> Void = { _ in }
    var setAutoRecover: (String, Bool) -> Void = { _, _ in }
    var scale: (String) -> Void = { _ in }
    var openLogs: (String) -> Void = { _ in }
    var openGitHub: (String) -> Void = { _ in }
    var openURL: (String) -> Void = { _ in }
    var cancelJob: (String, JobItem) -> Void = { _, _ in }
    var addFound: (FoundRunner) -> Void = { _ in }
    var hideFound: (FoundRunner) -> Void = { _ in }
    var addRunner: () -> Void = {}
    var cleanUp: () -> Void = {}
    var setAwake: (Bool) -> Void = { _ in }
    var setColima: (Bool) -> Void = { _ in }
    var openConfig: () -> Void = {}
    var quit: () -> Void = {}
}

struct GroupMenu: View {
    var group: GroupItem
    var actions: Actions
    var body: some View {
        if group.state == .notRegistered {
            Button(L("목록에서 제거", "Remove from list")) { actions.remove(group.id) }
        } else {
            Button(L("시작", "Start")) { actions.start(group.id) }
            Button(L("중지", "Stop")) { actions.stop(group.id) }
            Button(L("다시 시작", "Restart")) { actions.restart(group.id) }
            Divider()
            Button(L("러너 개수 바꾸기…", "Change runner count…")) { actions.scale(group.id) }
            Button(L("로그 폴더 열기", "Open log folder")) { actions.openLogs(group.id) }
            Button(L("GitHub 러너 설정 열기", "Open runner settings on GitHub")) { actions.openGitHub(group.id) }
            Divider()
            Button(L("목록에서 제거…", "Remove from list…")) { actions.remove(group.id) }
        }
    }
}
