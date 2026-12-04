import XCTest
@testable import Tern

/// Edge cases in the attention work found in review: leaving and returning to a window, reports
/// without an app name, a Settings draft under a changing file, and commands without a key.
@MainActor
final class AttentionEdgeTests: XCTestCase {
    private func session(_ pane: String, process: String = "zsh", lastOutput: UInt64 = 0, fields: String = "") throws -> SessionInfo {
        let json = """
        {"id":"\(pane)","pid":1,"cols":80,"rows":24,"clients":1,"process":"\(process)","title":"",
         "last_output_ms":\(lastOutput),"bells":0\(fields.isEmpty ? "" : "," + fields)}
        """
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(SessionInfo.self, from: Data(json.utf8))
    }

    func testMarkedUnreadClearsWhenYouComeBackToTheWindow() throws {
        let w = Workspace()
        w.adoptsOrphans = false
        let only = w.newTab(projectPath: "/tmp", cwd: "/tmp")
        w.update(sessions: [try session(only.focusedPane)])
        w.select(only.id)
        w.markUnread(only.id)
        // Away from the window it reads unread; coming back shows it, which clears the mark.
        w.isActive = false
        XCTAssertEqual(w.status(for: only), .doneUnread)
        w.isActive = true
        w.isActive = false
        XCTAssertNotEqual(w.status(for: only), .doneUnread)
        XCTAssertFalse(w.isUnread(only))
    }

    func testBoardListsWorkingReportsWithoutAnAppName() throws {
        let w = Workspace()
        w.adoptsOrphans = false
        let script = w.newTab(projectPath: "/a", cwd: "/a")
        let other = w.newTab(projectPath: "/a", cwd: "/a")
        let now = UInt64(Date().timeIntervalSince1970 * 1000)
        // A script's OSC 7501 report with no `app`: no agent or program name, still working.
        w.update(sessions: [
            try session(script.focusedPane, process: "bash",
                        fields: #""agent_state":"working","agent_state_ms":\#(now),"agent_osc":true"#),
            try session(other.focusedPane),
        ])
        w.select(other.id)
        XCTAssertEqual(w.status(for: script), .working)
        XCTAssertEqual(w.boardGroups().map(\.status), [.working])
        XCTAssertEqual(w.boardGroups().first?.entries.map(\.id), [script.id])
    }

    func testSettingsDraftKeepsItsEditsWhenTheFileChanges() {
        var base = TerminalPreferences()
        base.shortcuts = "New Tab = cmd+shift+y"
        var draft = base
        draft.font = "Berkeley Mono"
        var file = base
        file.shortcuts = "New Tab = cmd+shift+y\nSplit Right = cmd+shift+e"
        file.size = 15
        let merged = draft.keepingEdits(since: base, over: file)
        XCTAssertEqual(merged.font, "Berkeley Mono", "the font being typed stays")
        XCTAssertEqual(merged.shortcuts, file.shortcuts, "the recorded shortcut arrives")
        XCTAssertEqual(merged.size, 15, "untouched fields follow the file")
    }

    func testTheSheetCanListCommandsWithoutAKey() {
        let rows = { (unbound: Bool) in
            ShortcutRegistry.cheatSheet(ShortcutRegistry.defaults, unbound: unbound).flatMap(\.rows)
        }
        XCTAssertNil(rows(false).first { $0.title == "Mute Tab" })
        XCTAssertEqual(rows(true).first { $0.title == "Mute Tab" }?.keys, [])
    }
}

extension AttentionEdgeTests {
    func testASavedDraftWithATrailingNewlineIsClean() {
        var base = TerminalPreferences()
        base.shortcuts = "New Tab = cmd+shift+y"
        var draft = base
        draft.shortcuts = "New Tab = cmd+shift+y\n"
        var file = base
        file.shortcuts = "New Tab = cmd+shift+y\nSplit Right = cmd+shift+e"
        XCTAssertEqual(draft.keepingEdits(since: base, over: file).shortcuts, file.shortcuts)
    }

    func testMarkedUnreadClearsAfterANewTabAndBack() throws {
        let w = Workspace()
        w.adoptsOrphans = false
        let first = w.newTab(projectPath: "/tmp", cwd: "/tmp")
        w.update(sessions: [try session(first.focusedPane)])
        w.select(first.id)
        w.markUnread(first.id)
        // A new tab takes the selection without a session update in between.
        let second = w.newTab(projectPath: "/tmp", cwd: "/tmp")
        XCTAssertEqual(w.selectedTabID, second.id)
        XCTAssertEqual(w.status(for: first), .doneUnread)
        w.select(first.id)
        w.select(second.id)
        XCTAssertFalse(w.isUnread(first))
    }

    func testASplitTabWithAWorkingAgentBesideABusyPaneIsListed() throws {
        let w = Workspace()
        w.adoptsOrphans = false
        let tab = w.newTab(projectPath: "/a", cwd: "/a")
        let other = w.newTab(projectPath: "/a", cwd: "/a")
        w.select(tab.id)
        w.split(.horizontal)
        let split = try XCTUnwrap(w.allTabs.first { $0.id == tab.id })
        let agentPane = try XCTUnwrap(split.root.panes.first { $0 != split.focusedPane })
        let now = UInt64(Date().timeIntervalSince1970 * 1000)
        // The focused pane prints logs (working, no report); the other has an agent at work.
        w.update(sessions: [
            try session(split.focusedPane, process: "node", lastOutput: now),
            try session(agentPane, process: "claude",
                        fields: #""agent":"claude","agent_state":"working","agent_state_ms":\#(now)"#),
            try session(other.focusedPane),
        ])
        w.select(other.id)
        XCTAssertEqual(w.boardGroups().first?.entries.map(\.id), [tab.id])
    }
}
