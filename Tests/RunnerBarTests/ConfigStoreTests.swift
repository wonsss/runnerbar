import Foundation
import Testing
@testable import RunnerBar

@Suite struct ConfigStoreTests {
    private func url(_ folder: TemporaryFolder) -> URL {
        URL(fileURLWithPath: folder.path).appendingPathComponent("config.json")
    }

    @Test func createsAPrivateFileOnFirstLaunch() throws {
        let folder = try TemporaryFolder()
        let store = ConfigStore(url: url(folder))
        #expect(store.loadError == nil)
        let mode = try FileManager.default.attributesOfItem(atPath: store.url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func neverOverwritesAFileItCannotRead() throws {
        let folder = try TemporaryFolder()
        let broken = #"{"runners": [ {"id": "app", } ]"#
        try broken.write(to: url(folder), atomically: true, encoding: .utf8)
        let store = ConfigStore(url: url(folder))
        #expect(store.loadError != nil)
        #expect(throws: ConfigError.self) { try store.update { $0.language = "ko" } }
        #expect(try String(contentsOf: url(folder), encoding: .utf8) == broken)
    }

    @Test func keepsTheLastGoodConfigWhenTheFileBreaks() throws {
        let folder = try TemporaryFolder()
        let store = ConfigStore(url: url(folder))
        try store.update { $0.runners = [runner(path: "/tmp/a")] }
        try "{".write(to: url(folder), atomically: true, encoding: .utf8)
        #expect(!store.reloadIfChanged())
        #expect(store.loadError != nil)
        #expect(store.current.runners.count == 1)
    }

    @Test func savingKeepsWhatAScriptAdded() throws {
        let folder = try TemporaryFolder()
        let store = ConfigStore(url: url(folder))
        let script = ConfigStore(url: url(folder))
        try script.update { $0.runners.append(runner(path: "/tmp/a")) }
        try store.update { $0.language = "ko" }
        #expect(store.current.runners.map(\.id) == ["app"])
        #expect(ConfigStore(url: url(folder)).current.language == "ko")
    }

    @Test func honoursTheEnvironmentOverride() {
        #expect(ConfigStore.defaultURL(environment: ["RUNNERBAR_CONFIG": "/tmp/x.json"]).path == "/tmp/x.json")
        #expect(ConfigStore.defaultURL(environment: [:]).path.hasSuffix("/.runnerbar/config.json"))
    }
}
