import XCTest
@testable import Tern

/// The Status Board's groups, Mute Tab's effect on alerts, and the Mute / Unmute title.
@MainActor
final class StatusBoardTests: XCTestCase {
    private func session(_ pane: String, process: String = "claude", lastOutput: UInt64 = 0, fields: String = "") throws -> SessionInfo {
        let json = """
        {"id":"\(pane)","pid":1,"cols":80,"rows":24,"clients":1,"process":"\(process)","title":"",
         "last_output_ms":\(lastOutput),"bells":0\(fields.isEmpty ? "" : "," + fields)}
        """
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(SessionInfo.self, from: Data(json.utf8))
    }

    private func agent(_ pane: String, _ state: String, at ms: UInt64, osc: Bool = false) throws -> SessionInfo {
        try session(pane, fields: #""agent":"claude","agent_state":"\#(state)","agent_state_ms":\#(ms)\#(osc ? #","agent_osc":true"# : "")"#)
    }

    func testBoardGroupsTabsByUrgencyAcrossFolders() throws {
        let w = Workspace()
        w.adoptsOrphans = false
        let done = w.newTab(projectPath: "/a", cwd: "/a")
        let waiting = w.newTab(projectPath: "/b", cwd: "/b")
        let failed = w.newTab(projectPath: "/a", cwd: "/a")
        let working = w.newTab(projectPath: "/b", cwd: "/b")
        let waiting2 = w.newTab(projectPath: "/a", cwd: "/a")
        let idle = w.newTab(projectPath: "/b", cwd: "/b")
        w.setMuted(waiting2.id, true)
        let t0 = UInt64(Date().timeIntervalSince1970 * 1000) - 60_000
        // First sight of each session is what counts as seen; the later reports are news.
        w.update(sessions: [
            try agent(done.focusedPane, "working", at: t0), try agent(failed.focusedPane, "working", at: t0),
            try agent(waiting.focusedPane, "working", at: t0), try agent(waiting2.focusedPane, "working", at: t0),
            try agent(working.focusedPane, "working", at: t0, osc: true), try session(idle.focusedPane, process: "zsh"),
        ])
        w.update(sessions: [
            try agent(done.focusedPane, "done", at: t0 + 1000), try agent(failed.focusedPane, "failed", at: t0 + 1000),
            try agent(waiting.focusedPane, "needs_you", at: t0 + 1000), try agent(waiting2.focusedPane, "needs_you", at: t0 + 1000),
            try agent(working.focusedPane, "working", at: t0, osc: true), try session(idle.focusedPane, process: "zsh"),
        ])
        w.select(idle.id)

        let groups = w.boardGroups()
        XCTAssertEqual(groups.map(\.status), [.needsYou, .failed, .working, .doneUnread])
        // Within a group, sidebar order: folder /a before /b. Muted tabs are still listed.
        XCTAssertEqual(groups[0].entries.map(\.id), [waiting2.id, waiting.id])
        XCTAssertEqual(groups[0].entries.map(\.folder), ["a", "b"])
        XCTAssertEqual(groups[1].entries.map(\.id), [failed.id])
        XCTAssertEqual(groups[2].entries.map(\.id), [working.id])
        XCTAssertEqual(groups[3].entries.map(\.id), [done.id])
        XCTAssertFalse(groups.flatMap(\.entries).contains { $0.id == idle.id }, "idle tabs aren't listed")

        // Showing a finished tab marks it seen, and it leaves the board; the rest stay.
        w.select(done.id)
        w.select(idle.id)
        XCTAssertEqual(w.boardGroups().map(\.status), [.needsYou, .failed, .working])
        // The muted tab doesn't count towards the Dock badge or the toolbar dot.
        XCTAssertEqual(w.needsYouCount, 1)
    }

    func testBoardIsEmptyWhenNothingWantsAttention() throws {
        let w = Workspace()
        w.adoptsOrphans = false
        let tab = w.newTab(projectPath: "/a", cwd: "/a")
        let server = w.newTab(projectPath: "/a", cwd: "/a")
        let now = UInt64(Date().timeIntervalSince1970 * 1000)
        // A dev server printing logs reads as working in its row, but it reports nothing.
        w.update(sessions: [try session(tab.focusedPane, process: "zsh"),
                            try session(server.focusedPane, process: "node", lastOutput: now)])
        w.select(tab.id)
        XCTAssertEqual(w.status(for: server), .working)
        XCTAssertEqual(w.boardGroups(), [])
    }

    func testBoardButtonSymbolsExist() {
        for open in [false, true] {
            for waiting in [false, true] {
                XCTAssertNotNil(MainWindowController.boardImage(open: open, waiting: waiting))
            }
        }
    }

    func testMarkedUnreadTabsJoinTheDoneGroup() throws {
        let w = Workspace()
        w.adoptsOrphans = false
        let first = w.newTab(projectPath: "/a", cwd: "/a")
        let second = w.newTab(projectPath: "/a", cwd: "/a")
        w.update(sessions: [try session(first.focusedPane, process: "zsh"), try session(second.focusedPane, process: "zsh")])
        w.markUnread(first.id)
        XCTAssertEqual(w.boardGroups().map(\.status), [.doneUnread])
        XCTAssertEqual(w.boardGroups().first?.entries.map(\.id), [first.id])
    }

    func testMutedTabsNeverAlert() throws {
        let w = Workspace()
        w.adoptsOrphans = false
        let quiet = w.newTab(projectPath: "/a", cwd: "/a")
        let shown = w.newTab(projectPath: "/a", cwd: "/a")
        XCTAssertTrue(AgentNotifier.alerts(for: quiet, in: w), "a tab you aren't looking at may alert")
        XCTAssertFalse(AgentNotifier.alerts(for: shown, in: w), "the tab on screen doesn't")
        // The passed tab can be a stale copy; the workspace's mute wins.
        w.setMuted(quiet.id, true)
        XCTAssertFalse(AgentNotifier.alerts(for: quiet, in: w))
        w.setMuted(quiet.id, false)
        XCTAssertTrue(AgentNotifier.alerts(for: quiet, in: w))
    }

    func testMuteCommandTitleFollowsTheSelectedTab() {
        let w = Workspace()
        w.adoptsOrphans = false
        let tab = w.newTab(projectPath: "/a", cwd: "/a")
        let mute = Command("tab.mute") {}
        mute.currentTitle = { w.selectedTab?.muted == true ? "Unmute Tab" : "Mute Tab" }
        XCTAssertEqual(mute.title, "Mute Tab")
        w.setMuted(tab.id, true)
        XCTAssertEqual(mute.title, "Unmute Tab")

        let item = NSMenuItem(title: "Mute Tab", action: nil, keyEquivalent: "")
        item.representedObject = mute
        XCTAssertTrue(CommandRunner.shared.validateMenuItem(item))
        XCTAssertEqual(item.title, "Unmute Tab", "the menu item is renamed as its menu opens")
    }
}
