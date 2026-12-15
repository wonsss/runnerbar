import AppKit
import SwiftUI

enum AppWindow: Hashable { case main, settings, addRunner }

/// The menu bar icon and the windows. Everything else lives in `AppModel`.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let model = AppModel()
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private var windows: [AppWindow: NSWindow] = [:]

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        NSApp.mainMenu = Self.mainMenu()

        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePanel)
        popover.behavior = .transient
        let panel = NSHostingController(rootView: PanelRoot(model: model, actions: actions))
        panel.sizingOptions = .preferredContentSize
        popover.contentViewController = panel

        model.showWindow = { [weak self] in self?.show($0) }
        model.onUpdate = { [weak self] in
            guard let self else { return }
            updateIcon()
            // The language may have changed.
            for (kind, window) in windows { window.title = title(kind) }
        }
        updateIcon()
        model.start()
    }

    /// Double-clicking the app while it runs: there is no Dock icon, so show something.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { show(.main) }
        return true
    }

    // MARK: - Menu bar

    @objc private func togglePanel() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            model.refresh()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func updateIcon() {
        guard let button = statusItem.button else { return }
        let dashboard = model.dashboard
        let broken = model.configError != nil || !dashboard.problems.isEmpty
        let image = NSImage(systemSymbolName: broken ? "exclamationmark.triangle.fill" : "server.rack", accessibilityDescription: "RunnerBar")
        // A template image follows the menu bar's own colour; only trouble is coloured.
        image?.isTemplate = !broken
        button.image = broken ? image?.withSymbolConfiguration(.init(paletteColors: [.systemRed])) : image
        button.imagePosition = .imageLeading
        button.title = !broken && dashboard.busyCount > 0 ? " \(dashboard.busyCount)" : ""
        button.toolTip = "RunnerBar: " + (model.configError == nil ? dashboard.headline : L("설정 파일을 읽을 수 없어요", "The config file can't be read"))
        button.setAccessibilityLabel(button.toolTip)
    }

    // MARK: - Windows

    private func show(_ kind: AppWindow) {
        popover.performClose(nil)
        let window = windows[kind] ?? make(kind)
        windows[kind] = window
        window.title = title(kind)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func title(_ kind: AppWindow) -> String {
        switch kind {
        case .main: "RunnerBar"
        case .settings: L("RunnerBar 설정", "RunnerBar Settings")
        case .addRunner: L("러너 추가", "Add Runner")
        }
    }

    private func make(_ kind: AppWindow) -> NSWindow {
        let close: () -> Void = { [weak self] in self?.windows[kind]?.close() }
        let content: NSViewController = switch kind {
        case .main: NSHostingController(rootView: MainRoot(model: model, actions: actions))
        case .settings: NSHostingController(rootView: SettingsView(model: model))
        case .addRunner: NSHostingController(rootView: AddRunnerView(model: model, close: close))
        }
        let window = NSWindow(contentViewController: content)
        window.styleMask = kind == .main ? [.titled, .closable, .miniaturizable, .resizable] : [.titled, .closable]
        window.isReleasedWhenClosed = false
        if kind == .main { window.setContentSize(NSSize(width: 960, height: 680)) }
        window.center()
        if kind == .main { window.setFrameAutosaveName("main") }
        if kind == .addRunner {
            // Start with an empty form next time.
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.windows[kind] = nil }
            }
        }
        return window
    }

    private var actions: Actions {
        let model = model
        return Actions(
            refresh: { model.refresh(force: true) },
            openWindow: { id in
                if let id { model.selection = id }
                model.showWindow(.main)
            },
            openSettings: { model.showWindow(.settings) },
            start: { [weak self] in self?.closePanel(); model.control([$0], .start) },
            stop: { [weak self] in self?.closePanel(); model.control([$0], .stop) },
            restart: { [weak self] in self?.closePanel(); model.control([$0], .restart) },
            controlAll: { model.controlAll($0) },
            remove: { [weak self] in self?.closePanel(); model.remove($0) },
            setAutoRecover: { model.setAutoRecover($0, $1) },
            scale: { [weak self] in self?.closePanel(); model.scale($0) },
            openLogs: { model.openLogs($0) },
            openGitHub: { model.openGitHub($0) },
            openURL: { model.open($0) },
            cancelJob: { model.cancel($1, of: $0) },
            addFound: { model.addFound($0.path) },
            hideFound: { model.hideFound($0.path) },
            addRunner: { model.showWindow(.addRunner) },
            cleanUp: { model.cleanUp() },
            setAwake: { model.setAwake($0) },
            setColima: { model.setColima($0) },
            openConfig: { NSWorkspace.shared.open(model.configURL) },
            quit: { NSApp.terminate(nil) }
        )
    }

    /// A dialog would otherwise open underneath the panel.
    private func closePanel() { popover.performClose(nil) }

    /// Never visible, but without it ⌘V, ⌘W and the like do nothing in our windows.
    private static func mainMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ items: [(String, Selector, String)]) {
            let submenu = NSMenu()
            for (title, action, key) in items { submenu.addItem(withTitle: title, action: action, keyEquivalent: key) }
            let item = NSMenuItem()
            item.submenu = submenu
            menu.addItem(item)
        }
        add([("Quit", #selector(NSApplication.terminate(_:)), "q")])
        add([("Undo", Selector(("undo:")), "z"), ("Redo", Selector(("redo:")), "Z"),
             ("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"),
             ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")])
        add([("Close", #selector(NSWindow.performClose(_:)), "w"), ("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")])
        return menu
    }
}
