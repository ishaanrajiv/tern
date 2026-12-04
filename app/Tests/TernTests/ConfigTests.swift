import Foundation
import XCTest
@testable import Tern

/// The config file is where settings live: Settings writes to it, edits to it apply, and a bad
/// line keeps the last good value. ternd reads the same file, so its lines must survive.
@MainActor
final class ConfigTests: XCTestCase {
    private let nowhere = URL(fileURLWithPath: "/nonexistent/tern-legacy")

    private func store(_ text: String? = nil) throws -> (store: ConfigStore, defaults: UserDefaults, url: URL) {
        let name = "tern-config-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.register(defaults: [Prefs.notifyDone: true, Prefs.notifyFailed: true, Prefs.theme: Theme.defaultID, Prefs.repoRoots: "~/dev"])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        addTeardownBlock {
            UserDefaults.standard.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: dir)
        }
        let url = dir.appendingPathComponent("config")
        if let text { try ConfigStore.writePrivate(Data(text.utf8), to: url) }
        return (ConfigStore(url: url, defaults: defaults, domain: name), defaults, url)
    }

    private func read(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }

    func testSettingAKeyKeepsCommentsAndOtherLines() {
        var c = ConfigText("# mine\non-done = say hi\ntheme = paper\n\nrepo-root = ~/a\nrepo-root = ~/b\n")
        XCTAssertEqual(c.all("repo-root"), ["~/a", "~/b"])
        c.set("theme", ["midnight"])
        c.set("repo-root", ["~/c"])
        c.set("notify-done", [])
        c.set("file-editor", ["zed"])
        XCTAssertEqual(c.text, "# mine\non-done = say hi\ntheme = midnight\n\nrepo-root = ~/c\nfile-editor = zed\n")
        c.set("repo-root", [])
        XCTAssertFalse(c.has("repo-root"))
    }

    func testValuesParseAsTernReadsThem() {
        let c = ConfigText("a = 1\na =\na = \"  2  \"\nnot a setting\nb key = x\n")
        XCTAssertEqual(c.all("a"), ["  2  "])
        XCTAssertEqual(c.invalid, [4, 5])
        XCTAssertEqual(ConfigText.quoted("  x"), "\"  x\"")
        XCTAssertEqual(ConfigText.quoted("\"x\""), "\"\"x\"\"")
        XCTAssertEqual(ConfigText.quoted("cmd+t"), "cmd+t")
        var round = ConfigText("")
        round.set("shortcut", ["New Tab = cmd+shift+y"])
        XCTAssertEqual(round.all("shortcut"), ["New Tab = cmd+shift+y"])
    }

    func testMigratesOnlyTheSettingsYouChangedAndOnlyOnce() throws {
        let (store, defaults, url) = try store("on-done = say done\n")
        defaults.set(false, forKey: Prefs.notifyDone)
        defaults.set("ember", forKey: Prefs.theme)
        store.migrate(terminal: nowhere, presets: nowhere)
        let text = read(url)
        XCTAssertTrue(text.hasPrefix("on-done = say done\n"))
        XCTAssertTrue(text.contains("notify-done = false\n"))
        XCTAssertTrue(text.contains("theme = ember\n"))
        XCTAssertFalse(text.contains("resume-agents"))
        try ConfigStore.writePrivate(Data("on-done = say done\n".utf8), to: url)
        store.migrate(terminal: nowhere, presets: nowhere)
        XCTAssertEqual(read(url), "on-done = say done\n")
    }

    func testANewFileStartsWithTheHeader() throws {
        let (store, _, url) = try store()
        store.migrate(terminal: nowhere, presets: nowhere)
        XCTAssertEqual(read(url), ConfigStore.header)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    func testEditsApplyAndABadValueKeepsTheLastGood() throws {
        let (store, defaults, url) = try store("notify-done = false\ntheme = midnight\nrepo-root = ~/a\nrepo-root = ~/b\n")
        store.reload(force: true)
        XCTAssertFalse(defaults.bool(forKey: Prefs.notifyDone))
        XCTAssertEqual(defaults.string(forKey: Prefs.theme), "midnight")
        XCTAssertEqual(Prefs.parseRoots(defaults.string(forKey: Prefs.repoRoots) ?? ""), ["~/a", "~/b"])
        XCTAssertTrue(store.problems.isEmpty, "\(store.problems)")

        try ConfigStore.writePrivate(Data("notify-done = maybe\ntheme = paper\nbogus = 1\non-done = say hi\n".utf8), to: url)
        store.reload()
        XCTAssertFalse(defaults.bool(forKey: Prefs.notifyDone), "keeps the last good value")
        XCTAssertEqual(defaults.string(forKey: Prefs.theme), "paper")
        XCTAssertEqual(store.problems.count, 2, "\(store.problems)")
        XCTAssertTrue(store.problems.contains { $0.hasPrefix("Line 1: notify-done is true or false") })
        XCTAssertTrue(store.problems.contains { $0.contains("no setting called bogus") })

        try ConfigStore.writePrivate(Data("".utf8), to: url)
        store.reload()
        XCTAssertTrue(defaults.bool(forKey: Prefs.notifyDone), "a removed line goes back to the default")
        XCTAssertEqual(defaults.string(forKey: Prefs.theme), Theme.defaultID)
        XCTAssertTrue(store.problems.isEmpty)
    }

    func testChangesInTheAppAreWrittenInPlace() throws {
        let (store, defaults, url) = try store("# mine\ntheme = midnight\non-bell = afplay x\n")
        store.reload(force: true)
        defaults.set("paper", forKey: Prefs.theme)
        defaults.set(false, forKey: Prefs.notifyDone)
        defaults.set(true, forKey: Prefs.resumeAgents) // Unregistered here, so true isn't its default.
        defaults.set(true, forKey: Prefs.notifyDone)
        store.flush()
        XCTAssertEqual(read(url), "# mine\ntheme = paper\non-bell = afplay x\nresume-agents = true\n",
                       "notify-done went back to its default, so it isn't added")
    }

    func testAnEmptyListIsWrittenAsAClearedKey() throws {
        let (store, defaults, url) = try store("")
        store.reload(force: true)
        defaults.set("", forKey: Prefs.repoRoots)
        store.flush()
        XCTAssertEqual(read(url), "repo-root =\n")
        store.reload(force: true)
        XCTAssertEqual(defaults.string(forKey: Prefs.repoRoots), "", "not the ~/dev default")
    }

    func testABadLineIsNotOverwrittenByAnotherChange() throws {
        let (store, defaults, url) = try store("notify-done = maybe\n")
        store.reload(force: true)
        defaults.set("ember", forKey: Prefs.theme)
        store.flush()
        XCTAssertEqual(read(url), "notify-done = maybe\ntheme = ember\n")
    }

    func testTerminalSettingsKeepTheLastGoodValueAndOverrideOnlyWhatsGiven() {
        defer {
            var none: [String] = []
            TerminalPreferences.apply(ConfigText(""), check: false, problems: &none)
        }
        var problems: [String] = []
        TerminalPreferences.apply(ConfigText("font-size = 15\ncursor-style = bar\n"), check: false, problems: &problems)
        XCTAssertEqual(TerminalPreferences.current.size, 15)
        XCTAssertEqual(TerminalPreferences.given, ["font-size", "cursor-style"])
        XCTAssertEqual(TerminalPreferences.current.ghostty(TerminalPreferences.given), "font-size = 15\ncursor-style = bar\n")
        XCTAssertTrue(problems.isEmpty)

        TerminalPreferences.apply(ConfigText("font-size = huge\ncursor-style = bar\n"), check: false, problems: &problems)
        XCTAssertEqual(TerminalPreferences.current.size, 15)
        XCTAssertEqual(problems.count, 1)

        problems = []
        TerminalPreferences.apply(ConfigText(""), check: false, problems: &problems)
        XCTAssertEqual(TerminalPreferences.current, TerminalPreferences())
        XCTAssertTrue(TerminalPreferences.given.isEmpty)
    }

    func testAPresetSavedInTheSheetCanBeDeletedThere() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tern-presets-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let draft = LaunchPreset(name: "Web", project: "/tmp", tabs: [LaunchTab(root: .pane("shell"), panes: ["shell": LaunchPane(directory: "/tmp")])])
        // As the sheet does: Save on a fresh file, then Delete.
        var file = try LaunchPresetFile.load(from: dir)
        var next = file
        next.presets.append(draft)
        try next.save(to: dir)
        file = next
        XCTAssertEqual(try LaunchPresetFile.load(from: dir).presets.map(\.id), [draft.id])
        next = file
        next.presets.removeAll { $0.id == draft.id }
        try next.save(to: dir)
        XCTAssertTrue(try LaunchPresetFile.load(from: dir).presets.isEmpty, "the file is gone, so it doesn't come back")
        XCTAssertTrue(next.files.isEmpty)
    }

    /// `notify-failed` is newer than `notify-done`, which used to cover failures: someone who had
    /// turned that off keeps failures quiet too, once, and the file says so.
    func testNotifyFailedStartsFromNotifyDone() throws {
        let (store, defaults, url) = try store("notify-done = false\n")
        store.reload(force: true)
        store.migrateNotifyFailed()
        XCTAssertFalse(defaults.bool(forKey: Prefs.notifyFailed))
        XCTAssertEqual(read(url), "notify-done = false\nnotify-failed = false\n")
        store.reload(force: true)
        XCTAssertFalse(defaults.bool(forKey: Prefs.notifyFailed), "the file keeps it off")

        // Only once: a line removed afterwards goes back to the default and isn't added again.
        try ConfigStore.writePrivate(Data("notify-done = false\n".utf8), to: url)
        store.reload()
        store.migrateNotifyFailed()
        XCTAssertTrue(defaults.bool(forKey: Prefs.notifyFailed))
        XCTAssertEqual(read(url), "notify-done = false\n")
    }

    func testNotifyFailedDefaultsOnAndAnExplicitValueWins() throws {
        let (fresh, freshDefaults, freshURL) = try store("")
        fresh.reload(force: true)
        fresh.migrateNotifyFailed()
        XCTAssertTrue(freshDefaults.bool(forKey: Prefs.notifyFailed))
        XCTAssertEqual(read(freshURL), "", "nothing to write for the default")

        let (given, givenDefaults, givenURL) = try store("notify-done = false\nnotify-failed = true\n")
        given.reload(force: true)
        given.migrateNotifyFailed()
        XCTAssertTrue(givenDefaults.bool(forKey: Prefs.notifyFailed))
        XCTAssertFalse(givenDefaults.bool(forKey: Prefs.notifyDone))
        XCTAssertEqual(read(givenURL), "notify-done = false\nnotify-failed = true\n")

        // Settings' Failed switch writes its own line.
        givenDefaults.set(false, forKey: Prefs.notifyFailed)
        given.flush()
        XCTAssertEqual(read(givenURL), "notify-done = false\nnotify-failed = false\n")
    }

    /// The Phone column edits `notify-events`, which ternd reads: absent means needs-you, done and
    /// failed; an empty value would mean the same, so none is written `none`.
    func testPhoneColumnEditsNotifyEvents() {
        var file = ConfigText("# mine\n")
        XCTAssertEqual(NotifyEvents.parse(nil), ["needs-you", "done", "failed"])
        XCTAssertTrue(NotifyEvents.contains("done", in: file))

        NotifyEvents.set("done", false, in: &file)
        XCTAssertEqual(file.text, "# mine\nnotify-events = needs-you, failed\n")
        XCTAssertFalse(NotifyEvents.contains("done", in: file))
        NotifyEvents.set("needs-you", false, in: &file)
        NotifyEvents.set("failed", false, in: &file)
        XCTAssertEqual(file.all("notify-events"), ["none"])
        XCTAssertEqual(NotifyEvents.parse("none"), [])
        for event in ["failed", "done", "needs-you"] { NotifyEvents.set(event, true, in: &file) }
        XCTAssertEqual(file.text, "# mine\n", "all three is the default, so the key goes")

        // Events Settings doesn't show stay listed.
        var custom = ConfigText("notify-events = command-failed, needs-you\n")
        NotifyEvents.set("needs-you", false, in: &custom)
        XCTAssertEqual(custom.all("notify-events"), ["command-failed"])
        NotifyEvents.set("done", true, in: &custom)
        XCTAssertEqual(custom.all("notify-events"), ["done, command-failed"])
        NotifyEvents.set("done", false, in: &custom)
        NotifyEvents.set("needs-you", true, in: &custom)
        NotifyEvents.set("failed", true, in: &custom)
        NotifyEvents.set("done", true, in: &custom)
        XCTAssertEqual(custom.all("notify-events"), ["needs-you, done, failed, command-failed"], "not the default, so it stays")
    }

    func testTheReadmeExampleHasNoProblems() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("README.md")
        let readme = try String(contentsOf: url, encoding: .utf8)
        let section = try XCTUnwrap(readme.range(of: "### Config file"))
        let start = try XCTUnwrap(readme.range(of: "```sh\n", range: section.upperBound..<readme.endIndex))
        let end = try XCTUnwrap(readme.range(of: "```", range: start.upperBound..<readme.endIndex))
        let example = String(readme[start.upperBound..<end.lowerBound])
        XCTAssertTrue(example.contains("shortcut = "))
        defer {
            var none: [String] = []
            TerminalPreferences.apply(ConfigText(""), check: false, problems: &none)
        }
        let (store, _, _) = try store(example)
        store.reload(force: true)
        XCTAssertEqual(store.problems, [])
        XCTAssertEqual(Set(ConfigText(example).entries.map(\.key)),
                       Set(ConfigStore.settings.map(\.key) + TerminalPreferences.configKeys), "the example shows every key")
    }

    func testPresetsAreFilesAndOnlyTheOnesYouRemoveAreDeleted() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tern-presets-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        func preset(_ name: String) -> LaunchPreset {
            LaunchPreset(name: name, project: "/tmp", tabs: [LaunchTab(root: .pane("shell"), panes: ["shell": LaunchPane(directory: "/tmp")])])
        }
        let a = preset("API"), b = preset("API"), c = preset("../web: dev")
        var first = LaunchPresetFile(presets: [a, b, c])
        try first.save(to: dir)
        var loaded = try LaunchPresetFile.load(from: dir)
        XCTAssertEqual(Set(loaded.files.values.map(\.lastPathComponent)), ["API.json", "API 2.json", "-web- dev.json"])
        XCTAssertEqual(Set(loaded.presets.map(\.id)), [a.id, b.id, c.id])

        // A preset added to the folder after loading survives a save that doesn't know it.
        var later = LaunchPresetFile(presets: [preset("Later")])
        try later.save(to: dir)
        try Data("not json".utf8).write(to: dir.appendingPathComponent("broken.json"))
        loaded.presets.removeAll { $0.id == b.id }
        try loaded.save(to: dir)
        let after = try LaunchPresetFile.load(from: dir)
        XCTAssertEqual(Set(after.presets.map(\.name)), ["API", "../web: dev", "Later"])
        XCTAssertFalse(after.presets.contains { $0.id == b.id })
        XCTAssertEqual(after.unreadable, ["broken.json"])
    }
}

/// Writes start from the file on disk, and never from a file they couldn't read.
extension ConfigTests {
    func testAWriteKeepsAnEditorsNewerLines() throws {
        let (store, _, url) = try store("theme = paper\n")
        store.reload(force: true)
        // An editor saves; the watcher hasn't told the store yet.
        try ConfigStore.writePrivate(Data("theme = paper\non-done = say hi\n".utf8), to: url)
        try store.write { $0.set("notify-events", ["none"]) }
        XCTAssertEqual(read(url), "theme = paper\non-done = say hi\nnotify-events = none\n")
    }

    func testAWriteRefusesAFileItCantRead() throws {
        let (store, _, url) = try store("theme = paper\n")
        store.reload(force: true)
        // Saved as UTF-16 by an editor: unreadable as UTF-8, and not to be replaced.
        let utf16 = try XCTUnwrap("theme = paper\non-done = say hi\n".data(using: .utf16))
        try ConfigStore.writePrivate(utf16, to: url)
        XCTAssertThrowsError(try store.write { $0.set("notify-events", ["none"]) })
        XCTAssertEqual(try Data(contentsOf: url), utf16)
    }

    func testFailuresFollowNotifyDoneUntilTheirLineIsWritten() throws {
        let (store, defaults, _) = try store("notify-done = false\n")
        store.reload(force: true)
        // The one-time write hasn't happened (say, a read-only file): failures stay quiet.
        XCTAssertFalse(store.notifiesFailures)
        store.migrateNotifyFailed()
        XCTAssertFalse(store.notifiesFailures)
        defaults.set(true, forKey: Prefs.notifyFailed)
        XCTAssertTrue(store.notifiesFailures, "after that, the Failed switch decides")
    }
}
