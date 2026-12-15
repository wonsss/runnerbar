import SwiftUI

struct MainView: View {
    var model: DashboardModel
    var actions: Actions
    @Binding var selection: String

    static let machineID = "@machine"
    static let historyID = "@history"

    /// Opens on the runner that needs attention, if nothing was picked yet.
    private var shown: String {
        if [Self.machineID, Self.historyID].contains(selection) || model.groups.contains(where: { $0.id == selection }) { return selection }
        return (model.problems.first ?? model.groups.first)?.id ?? ""
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 232)
            Divider()
            ScrollView { detail.padding(24).frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 760, minHeight: 480)
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                sideTitle(L("러너", "Runners"))
                Spacer()
                if model.groups.count > 1 {
                    Menu {
                        Button(L("모두 시작", "Start all")) { actions.controlAll(.start) }
                        Button(L("모두 중지", "Stop all")) { actions.controlAll(.stop) }
                        Button(L("모두 다시 시작", "Restart all")) { actions.controlAll(.restart) }
                    } label: { Label(L("모든 러너", "All runners"), systemImage: "ellipsis").labelStyle(.iconOnly) }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().padding(.trailing, 8).padding(.bottom, 4)
                }
            }
            ForEach(model.groups) { g in
                sideRow(g.id) {
                    StateDot(state: g.state)
                    Text(g.name).lineLimit(1)
                    Spacer(minLength: 6)
                    if g.instances.count > 1 {
                        InstanceStrip(instances: g.instances)
                    } else {
                        Text(g.state.title).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
            ForEach(model.found) { f in
                HStack(spacing: 8) {
                    Image(systemName: "plus.circle.dashed").foregroundStyle(.secondary).frame(width: 8)
                    Text(f.name).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Button(L("추가", "Add")) { actions.addFound(f) }.controlSize(.mini)
                }
                .font(.system(size: 13)).padding(.horizontal, 10).frame(height: 30)
                .help(L("이 맥에서 찾았지만 RunnerBar 목록에 없는 러너예요: \(f.path)", "Found on this Mac but not in your list: \(f.path)"))
                .contextMenu { Button(L("숨기기", "Hide")) { actions.hideFound(f) } }
            }
            sideTitle(L("맥", "Mac")).padding(.top, 14)
            sideRow(Self.machineID) {
                Image(systemName: "laptopcomputer").frame(width: 16)
                Text(L("이 맥 상태", "This Mac"))
                Spacer()
                if model.machine.diskLow || model.machine.staysAwake == false {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
            sideRow(Self.historyID) {
                Image(systemName: "clock.arrow.circlepath").frame(width: 16)
                Text(L("복구 기록", "Recovery log"))
                Spacer()
            }
            Spacer()
            HStack {
                Button { actions.addRunner() } label: { Label(L("러너 추가", "Add runner"), systemImage: "plus") }
                Spacer()
                Button(action: actions.openSettings) { Label(L("설정", "Settings"), systemImage: "gearshape").labelStyle(.iconOnly) }.help(L("설정", "Settings"))
            }
            .buttonStyle(.borderless).padding(10)
        }
        .padding(.horizontal, 8).padding(.top, 12)
        .background(Color.primary.opacity(0.03))
    }

    private func sideTitle(_ s: String) -> some View {
        Text(s).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.bottom, 4)
    }

    private func sideRow<C: View>(_ id: String, @ViewBuilder _ content: () -> C) -> some View {
        Button { selection = id } label: {
            HStack(spacing: 8) { content() }
                .font(.system(size: 13))
                .padding(.horizontal, 10).frame(height: 30)
                .background(shown == id ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Detail

    @ViewBuilder private var detail: some View {
        if shown == Self.machineID { machine }
        else if shown == Self.historyID { history }
        else if let g = model.groups.first(where: { $0.id == shown }) { runner(g) }
        else { empty }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("등록된 러너가 없어요", "No runners yet")).font(.system(size: 20, weight: .semibold))
            Text(L("GitHub 저장소를 고르면 이 맥에 러너를 설치하고 바로 시작해요.", "Pick a GitHub repository and RunnerBar installs and starts a runner on this Mac.")).foregroundStyle(.secondary)
            Button(L("러너 추가", "Add runner"), action: actions.addRunner).buttonStyle(.borderedProminent)
        }
    }

    private func runner(_ g: GroupItem) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(g.name).font(.system(size: 22, weight: .semibold))
                    HStack(spacing: 6) {
                        Image(systemName: g.state.symbol).foregroundStyle(g.state.color)
                        Text(g.state.title)
                        Text("·").foregroundStyle(.secondary)
                        Button(g.repo) { actions.openURL("https://github.com/\(g.repo)") }.buttonStyle(.link)
                    }
                    .font(.system(size: 13))
                }
                Spacer()
                if g.state == .notRegistered {
                    Button(L("목록에서 제거", "Remove from list")) { actions.remove(g.id) }
                } else {
                    if g.state == .stopped {
                        Button(L("시작", "Start")) { actions.start(g.id) }.buttonStyle(.borderedProminent)
                    } else {
                        Button(L("중지", "Stop")) { actions.stop(g.id) }.disabled(g.state == .changing)
                        Button(L("다시 시작", "Restart")) { actions.restart(g.id) }.disabled(g.state == .changing)
                    }
                    Menu { GroupMenu(group: g, actions: actions) } label: { Label(L("더 보기", "More"), systemImage: "ellipsis").labelStyle(.iconOnly) }
                        .menuIndicator(.hidden).fixedSize()
                }
            }

            if let p = g.problem {
                Label(p, systemImage: g.state.needsAttention ? "exclamationmark.circle.fill" : "info.circle")
                    .font(.system(size: 13))
                    .foregroundStyle(g.state.needsAttention ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
            }

            if g.state != .notRegistered {
                Face(title: L("지금", "Now")) {
                    ForEach(g.instances) { i in instanceRow(i, g) }
                }
                Face(title: L("최근 작업", "Recent jobs")) {
                    if g.recent.isEmpty {
                        Text(L("아직 실행한 작업이 없어요", "No jobs have run yet")).font(.system(size: 13)).foregroundStyle(.secondary).padding(12)
                    }
                    ForEach(g.recent) { jobRow($0, showsInstance: g.instances.count > 1) }
                }
                Face(title: L("이 러너 설정", "Runner settings")) {
                    setting(L("자동 복구", "Auto-recover"), L("꺼지면 다시 시작하고, 실패하면 한 번만 알려요", "Restarts it when it drops and notifies you once if that fails")) {
                        Toggle("", isOn: Binding(get: { g.autoRecover }, set: { actions.setAutoRecover(g.id, $0) })).labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                    setting(L("러너 개수", "Runner count"), L("동시에 실행할 수 있는 작업 수예요", "How many jobs can run at once")) {
                        Button(L("\(g.instances.count)개 · 바꾸기", "\(g.instances.count) · Change")) { actions.scale(g.id) }.controlSize(.small)
                    }
                    setting(L("실행 방식", "Runs as"), g.runsInGUI
                        ? L("로그인한 화면에서 실행해요. iOS 시뮬레이터를 쓸 수 있어요", "In your login session, so iOS Simulator jobs work")
                        : L("백그라운드 서비스로 실행해요", "As a background service")) {
                        Text(g.runsInGUI ? L("화면 세션", "GUI session") : L("서비스", "Service")).foregroundStyle(.secondary)
                    }
                    setting(L("라벨", "Labels"), g.labels.joined(separator: ", ")) { EmptyView() }
                    setting(L("폴더", "Folder"), g.path) {
                        Button(L("로그 열기", "Open logs")) { actions.openLogs(g.id) }.controlSize(.small)
                    }
                }
            }
        }
    }

    private func instanceRow(_ i: InstanceItem, _ g: GroupItem) -> some View {
        HStack(spacing: 10) {
            Image(systemName: i.state.symbol).foregroundStyle(i.state.color)
            if let job = i.job {
                VStack(alignment: .leading, spacing: 1) {
                    Text(job.title).lineLimit(1)
                    Text([job.detail, i.name].filter { !$0.isEmpty }.joined(separator: " · ")).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Elapsed(since: job.started).foregroundStyle(.secondary)
                if let url = job.url {
                    Button(L("보기", "View")) { actions.openURL(url) }.controlSize(.small)
                    Button(L("취소", "Cancel")) { actions.cancelJob(g.id, job) }.controlSize(.small)
                }
            } else {
                Text(i.name)
                Spacer()
                Text(i.state.title).foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 13)).padding(.horizontal, 12).frame(minHeight: 40)
    }

    private func jobRow(_ j: JobItem, showsInstance: Bool) -> some View {
        HStack(spacing: 10) {
            JobIcon(result: j.result)
            Text(j.title).lineLimit(1)
            if showsInstance, let i = j.instance { Text(i).font(.system(size: 11)).foregroundStyle(.secondary) }
            Spacer(minLength: 8)
            if let e = j.ended, e > j.started { Text(Format.elapsed(j.started, e)).monospacedDigit().foregroundStyle(.secondary) }
            Text(Format.when(j.ended ?? j.started)).foregroundStyle(.secondary).frame(width: 120, alignment: .trailing)
        }
        .font(.system(size: 13)).padding(.horizontal, 12).frame(height: 32)
    }

    private func setting<C: View>(_ title: String, _ detail: String, @ViewBuilder _ control: () -> C) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13))
                Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
            }
            Spacer()
            control().font(.system(size: 12))
        }
        .padding(.horizontal, 12).frame(minHeight: 46)
    }

    private var machine: some View {
        let m = model.machine
        return VStack(alignment: .leading, spacing: 22) {
            Text(L("이 맥 상태", "This Mac")).font(.system(size: 22, weight: .semibold))
            if let free = m.diskFreeGB, let total = m.diskTotalGB, total > 0 {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(L("디스크 \(Int(free))GB 남음", "\(Int(free)) GB free")).font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(m.diskLow ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                        Text(L("전체 \(Int(total))GB", "of \(Int(total)) GB")).foregroundStyle(.secondary)
                        Spacer()
                        Button(L("공간 정리…", "Free up space…"), action: actions.cleanUp)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.10))
                            Capsule().fill(m.diskLow ? Color.red : Color.blue).frame(width: geo.size.width * (1 - free / total))
                        }
                    }
                    .frame(height: 8)
                }
            }
            Face {
                setting(L("전원 연결 중 잠자지 않기", "Stay awake on power"),
                        m.staysAwake == true ? L("맥이 잠들지 않아 작업이 끊기지 않아요", "Jobs won't be cut off by sleep")
                                             : L("꺼져 있으면 맥이 잠들 때 작업이 끊겨요. 바꿀 때 관리자 암호가 필요해요", "Off: sleep will cut jobs off. Changing it asks for an admin password")) {
                    Toggle("", isOn: Binding(get: { m.staysAwake == true }, set: { actions.setAwake($0) })).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                setting("Docker", m.docker == true ? L("실행 중", "Running") : L("꺼져 있거나 설치되어 있지 않아요", "Not running or not installed")) { EmptyView() }
                if m.colimaInstalled {
                    setting("Colima", m.colima == true ? L("실행 중", "Running") : L("꺼져 있음", "Not running")) {
                        Toggle("", isOn: Binding(get: { m.colima == true }, set: { actions.setColima($0) })).labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                }
            }
        }
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("복구 기록", "Recovery log")).font(.system(size: 22, weight: .semibold))
                Text(model.autoRecoveryOn ? L("러너가 꺼지면 자동으로 다시 시작해요", "Runners are restarted when they drop")
                                          : L("자동 복구가 꺼져 있어요. 설정에서 켤 수 있어요", "Auto-recovery is off. Turn it on in Settings"))
                    .font(.system(size: 13)).foregroundStyle(.secondary)
            }
            Face {
                if model.history.isEmpty {
                    Text(L("아직 기록이 없어요", "Nothing yet")).font(.system(size: 13)).foregroundStyle(.secondary).padding(12)
                }
                ForEach(model.history) { h in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: h.state.symbol).foregroundStyle(h.state.color)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(h.title)
                            Text(h.detail).font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(Format.when(h.date)).foregroundStyle(.secondary)
                    }
                    .font(.system(size: 13)).padding(.horizontal, 12).padding(.vertical, 8)
                }
            }
        }
    }
}
