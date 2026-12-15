import SwiftUI

/// Only the repository is required; the rest has sensible defaults.
struct AddRunnerView: View {
    var model: AppModel
    var close: () -> Void
    var loadsRepositories = true
    @State private var draft = RunnerDraft()
    @State private var repositories: [String] = []
    @State private var isLoading = true
    @State private var showsMore = false
    @State private var installing: Int?
    @State private var failure: String?

    private var problem: RunnerDraft.Problem? { draft.problem(existing: model.config.runners) }

    private var suggestions: [String] {
        let query = draft.repository.trimmingCharacters(in: .whitespaces)
        guard !repositories.contains(query) else { return [] }
        return Array(repositories.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }.prefix(5))
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField(L("GitHub 저장소", "GitHub repository"), text: $draft.repository, prompt: Text(L("소유자/저장소", "owner/repository")))
                    if isLoading {
                        Label(L("저장소 목록을 불러오고 있어요", "Loading your repositories"), systemImage: "ellipsis").foregroundStyle(.secondary)
                    }
                    ForEach(suggestions, id: \.self) { name in
                        Button { draft.repository = name } label: {
                            Text(name).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if let message = message(problem) {
                        Text(message).foregroundStyle(.red)
                    }
                }
                Section {
                    Stepper(L("러너 \(draft.count)개", draft.count == 1 ? "1 runner" : "\(draft.count) runners"), value: $draft.count, in: 1...8)
                    Picker(L("실행 방식", "Runs as"), selection: $draft.mode) {
                        Text(L("백그라운드 서비스", "Background service")).tag(RunnerMode.service)
                        Text(L("화면 세션 (iOS 시뮬레이터용)", "GUI session (for iOS Simulator)")).tag(RunnerMode.gui)
                    }
                } footer: {
                    Text(L("러너 하나가 한 번에 작업 하나를 실행해요.", "Each runner runs one job at a time."))
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
                DisclosureGroup(L("세부 설정", "More options"), isExpanded: $showsMore) {
                    TextField(L("표시 이름", "Display name"), text: $draft.displayName, prompt: Text(draft.ownerAndRepo?.repo ?? ""))
                    TextField(L("라벨 (쉼표로 구분)", "Labels (comma separated)"), text: $draft.labels, prompt: Text(draft.defaultLabel))
                    TextField(L("러너 이름", "Runner name"), text: $draft.runnerName, prompt: Text(draft.defaultRunnerName))
                    TextField(L("폴더", "Folder"), text: $draft.folder, prompt: Text(draft.defaultFolder))
                }
                if let failure {
                    Section {
                        Label(L("등록하지 못했어요", "Couldn't register it"), systemImage: "exclamationmark.circle.fill").foregroundStyle(.red)
                        Text(failure).font(.system(size: 11)).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }
            .formStyle(.grouped)
            .disabled(installing != nil)
            Divider()
            HStack {
                if let installing {
                    ProgressView().controlSize(.small)
                    Text(L("\(draft.count)개 중 \(installing)번째 설치 중", "Installing \(installing) of \(draft.count)")).foregroundStyle(.secondary)
                } else {
                    Button(L("이미 설치한 러너 추가…", "Add an installed runner…")) { if model.addFromFolder() { finish() } }
                }
                Spacer()
                Button(L("취소", "Cancel"), action: close).keyboardShortcut(.cancelAction)
                Button(L("설치하고 시작", "Install and start"), action: install)
                    .keyboardShortcut(.defaultAction)
                    .disabled(problem != nil || installing != nil)
            }
            .padding(14)
        }
        .frame(width: 520, height: 520)
        .task {
            if loadsRepositories { repositories = await model.repositories() }
            isLoading = false
        }
    }

    private func install() {
        failure = nil
        installing = 1
        Task {
            failure = await model.register(draft) { installing = $0 }
            installing = nil
            if failure == nil { finish() }
        }
    }

    private func finish() {
        close()
        model.showWindow(.main)
    }

    private func message(_ problem: RunnerDraft.Problem?) -> String? {
        switch problem {
        case .alreadyListed: L("이 러너는 이미 목록에 있어요. 러너 개수를 바꾸거나 세부 설정에서 다른 이름을 써 주세요.",
                               "This runner is already in the list. Change its count, or use another name under More options.")
        case .folderTaken: L("이 폴더에는 이미 러너가 있어요. '이미 설치한 러너 추가'를 쓰거나 세부 설정에서 폴더를 바꿔 주세요.",
                             "This folder already has a runner. Use Add an installed runner, or pick another folder under More options.")
        case .badRepository where draft.repository.contains("/"): L("소유자/저장소 형식으로 적어 주세요", "Write it as owner/repository")
        default: nil
        }
    }
}
