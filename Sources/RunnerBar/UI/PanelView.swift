import SwiftUI

/// Opens from the menu bar icon. Answers "is anything wrong, what is running".
struct PanelView: View {
    var model: DashboardModel
    var actions: Actions
    var configBroken = false
    var isRefreshing = false

    private var active: [GroupItem] { model.groups.filter { $0.state != .notRegistered && !$0.state.needsAttention } }
    private var gone: [GroupItem] { model.groups.filter { $0.state == .notRegistered } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if configBroken { brokenConfig }
            ForEach(model.problems) { problem($0) }
            VStack(spacing: 2) {
                ForEach(active) { row($0) }
            }
            .padding(.horizontal, 8)
            notices
            footer
        }
        .frame(width: 348)
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.headline).font(.system(size: 15, weight: .semibold))
                Text([model.subline, model.checkedAt.map { L("\(Format.when($0)) 확인", "checked \(Format.when($0))") }]
                    .compactMap(\.self).joined(separator: " · "))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
            Button(action: actions.refresh) { Label(L("지금 새로고침", "Refresh now"), systemImage: "arrow.clockwise").labelStyle(.iconOnly) }
                .buttonStyle(.borderless)
                .disabled(isRefreshing)
                .help(L("지금 새로고침", "Refresh now"))
        }
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 10)
    }

    private var brokenConfig: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red).font(.system(size: 15))
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("설정 파일을 읽을 수 없어요", "The config file can't be read")).font(.system(size: 13, weight: .medium))
                    Text(L("마지막으로 읽은 설정으로 계속 동작해요. 파일을 고치면 자동으로 다시 읽어요.",
                           "RunnerBar keeps using the last good one, and reads the file again once you fix it."))
                        .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Button(L("파일 열기", "Open file"), action: actions.openConfig).controlSize(.small)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 12).padding(.bottom, 8)
    }

    private func problem(_ g: GroupItem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: g.state.symbol).foregroundStyle(.red).font(.system(size: 15))
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(g.name) · \(g.state.title)").font(.system(size: 13, weight: .medium))
                    if let p = g.problem {
                        Text(p).font(.system(size: 12)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: 8) {
                    if g.state == .missingOnGitHub {
                        Button(L("GitHub에서 확인", "Check on GitHub")) { actions.openGitHub(g.id) }
                    } else {
                        Button(L("다시 시작", "Restart")) { actions.restart(g.id) }
                        Button(L("로그 보기", "View logs")) { actions.openLogs(g.id) }
                    }
                }
                .controlSize(.small)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 12).padding(.bottom, 8)
    }

    private func row(_ g: GroupItem) -> some View {
        Button { actions.openWindow(g.id) } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    StateDot(state: g.state)
                    Text(g.name).font(.system(size: 13, weight: .medium))
                    if g.instances.count > 1 { InstanceStrip(instances: g.instances) }
                    Spacer()
                    if g.jobs.isEmpty {
                        Text(g.state.title).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                ForEach(g.jobs) { job in
                    HStack(spacing: 8) {
                        Text(job.title).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        Elapsed(since: job.started)
                    }
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .padding(.leading, 16)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { GroupMenu(group: g, actions: actions) }
    }

    @ViewBuilder private var notices: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.groups.isEmpty && model.checkedAt != nil {
                Button(L("러너 추가", "Add runner"), action: actions.addRunner).buttonStyle(.borderedProminent)
            }
            ForEach(model.found) { f in
                notice(L("\(f.name) 러너가 목록에 없어요", "\(f.name) isn't in your list"), L("추가", "Add")) { actions.addFound(f) }
            }
            ForEach(gone) { g in
                notice(L("\(g.name) 러너는 이 맥에 없어요", "\(g.name) is not on this Mac"), L("제거", "Remove")) { actions.remove(g.id) }
            }
        }
        .padding(.horizontal, 16).padding(.top, 8)
    }

    private func notice(_ text: String, _ button: String, _ act: @escaping () -> Void) -> some View {
        HStack {
            Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
            Spacer()
            Button(button, action: act).controlSize(.small)
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            Button(L("전체 보기", "Open RunnerBar")) { actions.openWindow(nil) }
            Spacer()
            if model.machine.diskLow, let free = model.machine.diskFreeGB {
                Text(L("디스크 \(Int(free))GB 남음", "\(Int(free)) GB left")).font(.system(size: 12)).foregroundStyle(.red)
            }
            Button(action: actions.openSettings) { Label(L("설정", "Settings"), systemImage: "gearshape").labelStyle(.iconOnly) }
                .buttonStyle(.borderless).help(L("설정", "Settings"))
            Button(action: actions.quit) { Label(L("RunnerBar 종료", "Quit RunnerBar"), systemImage: "power").labelStyle(.iconOnly) }
                .buttonStyle(.borderless).help(L("RunnerBar 종료", "Quit RunnerBar"))
        }
        .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 14)
    }
}
