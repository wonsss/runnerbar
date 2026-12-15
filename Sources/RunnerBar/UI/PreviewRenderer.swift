import AppKit
import SwiftUI

/// `RunnerBar --render-previews <dir>`: draws every screen with sample data and
/// exits. Reads no config and touches no runner.
@MainActor
enum PreviewRenderer {
    static func run(directory: String) {
        NSApplication.shared.setActivationPolicy(.prohibited)
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let now = Date()
        // Never the user's own config.
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("runnerbar-preview-\(UUID().uuidString)/config.json")
        defer { try? FileManager.default.removeItem(at: scratch.deletingLastPathComponent()) }
        let app = AppModel(store: ConfigStore(url: scratch))
        for (lang, suffix) in [(AppLanguage.korean, "ko"), (.english, "en")] {
            L10n.language = lang
            let m = sample(now), calm = sampleCalm(now)
            for dark in [false, true] {
                app.update { $0.language = lang.rawValue }
                let tail = "\(suffix)-\(dark ? "dark" : "light")"
                render(PanelView(model: m, actions: Actions()), "panel-\(tail)", dark, directory)
                render(PanelView(model: calm, actions: Actions()), "panel-calm-\(tail)", dark, directory)
                render(SettingsView(model: app), "settings-\(tail)", dark, directory)
                render(AddRunnerView(model: app, close: {}, loadsRepositories: false), "add-\(tail)", dark, directory)
                render(Hero(panel: m), "hero-\(tail)", dark, directory)
                for (name, sel) in [("runner", "web-app"), ("machine", MainView.machineID), ("history", MainView.historyID)] {
                    render(MainView(model: m, actions: Actions(), selection: .constant(sel)).frame(width: 960, height: 700),
                           "\(name)-\(tail)", dark, directory)
                }
            }
        }
    }

    private static func render<V: View>(_ view: V, _ name: String, _ dark: Bool, _ dir: String) {
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        let s = host.bounds.size
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(s.width * 2), pixelsHigh: Int(s.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = s
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
    }

    private static func job(_ t: String, _ d: String, _ now: Date, ago: Double, took: Double? = nil, _ r: JobResult = .running, on i: String? = nil) -> JobItem {
        let start = now.addingTimeInterval(-ago)
        return JobItem(id: "\(t)\(ago)", title: t, detail: d, started: start, ended: took.map { start.addingTimeInterval($0) }, result: r, url: "https://github.com", instance: i)
    }

    static func sample(_ now: Date) -> DashboardModel {
        DashboardModel(
            groups: [
                GroupItem(id: "docs", name: "docs", repo: "acme/docs", labels: ["docs-runner"], path: "~/actions-runners/docs", runsInGUI: false, autoRecover: true,
                          instances: [InstanceItem(id: "r1", name: "docs-mac", state: .offline)], recent: [],
                          problem: L("3번 다시 시작했지만 연결되지 않았어요. 자동 복구를 멈췄어요.", "Still offline after 3 restarts. Auto-recovery has stopped.")),
                GroupItem(id: "web-app", name: "web-app", repo: "acme/web-app", labels: ["web-app-runner"], path: "~/actions-runners/web-app", runsInGUI: false, autoRecover: true,
                          instances: [
                            InstanceItem(id: "h1", name: "web-app-mac", state: .busy, job: job("Web deploy", "feat: recently viewed list", now, ago: 252)),
                            InstanceItem(id: "h2", name: "web-app-mac-2", state: .busy, job: job("API tests", "fix: empty cart total", now, ago: 71)),
                            InstanceItem(id: "h3", name: "web-app-mac-3", state: .idle),
                            InstanceItem(id: "h4", name: "web-app-mac-4", state: .idle)
                          ],
                          recent: [
                            job("ESLint all workspaces", "", now, ago: 700, took: 48, .succeeded, on: "web-app-mac-3"),
                            job("Prettier format check", "", now, ago: 760, took: 31, .succeeded, on: "web-app-mac-4"),
                            job("Worker build", "", now, ago: 1900, took: 104, .failed, on: "web-app-mac"),
                            job("Web deploy", "", now, ago: 9100, took: 476, .succeeded, on: "web-app-mac-2"),
                            job("Admin tests", "", now, ago: 9400, took: 43, .canceled, on: "web-app-mac")
                          ]),
                GroupItem(id: "ios-app", name: "ios-app", repo: "acme/ios-app", labels: ["ios-app-runner"], path: "~/actions-runners/ios-app", runsInGUI: true, autoRecover: true,
                          instances: [InstanceItem(id: "s1", name: "ios-app-mac", state: .busy, job: job("iOS build and test", "", now, ago: 395))], recent: []),
                GroupItem(id: "api", name: "api", repo: "acme/api", labels: ["api-runner"], path: "~/actions-runners/api", runsInGUI: false, autoRecover: false,
                          instances: [InstanceItem(id: "d1", name: "api-mac", state: .idle)], recent: [])
            ],
            found: [FoundRunner(name: "design-system", repo: "acme/design-system", path: "~/actions-runners/design-system")],
            history: [
                HistoryItem(id: "1", date: now.addingTimeInterval(-840), title: L("docs 복구 실패", "docs recovery failed"), detail: L("3번 시도했고 알림을 한 번 보냈어요", "3 attempts, one notification sent"), state: .offline),
                HistoryItem(id: "2", date: now.addingTimeInterval(-900), title: L("docs 응답 없음", "docs went offline"), detail: L("다시 시작을 시도했어요", "Tried to restart it"), state: .recovering(attempt: 1, max: 3)),
                HistoryItem(id: "3", date: now.addingTimeInterval(-40000), title: L("web-app 복구됨", "web-app recovered"), detail: L("1번째 시도에서 다시 연결됐어요", "Back online on the first attempt"), state: .idle)
            ],
            machine: MachineItem(diskFreeGB: 173, diskTotalGB: 460, diskLow: false, staysAwake: false, docker: true, colimaInstalled: false, colima: nil),
            checkedAt: now.addingTimeInterval(-8), autoRecoveryOn: true)
    }

    static func sampleCalm(_ now: Date) -> DashboardModel {
        var m = sample(now)
        m.groups = m.groups.filter { $0.id != "docs" }.map { g in
            var g = g
            if g.id == "web-app" { g.instances = g.instances.map { var i = $0; i.state = .idle; i.job = nil; return i } }
            return g
        }
        m.found = []
        return m
    }
}

/// The README screenshot: the panel next to the window.
private struct Hero: View {
    var panel: DashboardModel
    var body: some View {
        HStack(alignment: .top, spacing: 28) {
            card(PanelView(model: panel, actions: Actions()))
            card(MainView(model: panel, actions: Actions(), selection: .constant("web-app")).frame(width: 860, height: 640))
        }
        .padding(28)
        .background(Color(red: 0.36, green: 0.44, blue: 0.56))
    }

    private func card(_ view: some View) -> some View {
        view.background(Color(nsColor: .windowBackgroundColor)).clipShape(RoundedRectangle(cornerRadius: 12))
    }
}
