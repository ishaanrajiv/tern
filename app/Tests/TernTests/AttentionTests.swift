import XCTest
@testable import Tern

/// Mute Tab, Mark as Unread and the names tabs go by.
@MainActor
final class AttentionTests: XCTestCase {
    private func session(_ pane: String, fields: String = "") throws -> SessionInfo {
        let json = """
        {"id":"\(pane)","pid":1,"cols":80,"rows":24,"clients":1,"process":"claude","title":"",
         "last_output_ms":0,"bells":0\(fields.isEmpty ? "" : "," + fields)}
        """
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(SessionInfo.self, from: Data(json.utf8))
    }

    func testMutedTabsKeepTheirStateButLeaveTheBadgeCount() throws {
        let w = Workspace()
        w.adoptsOrphans = false
        let waiting = w.newTab(projectPath: "/tmp", cwd: "/tmp")
        _ = w.newTab(projectPath: "/tmp", cwd: "/tmp")
        let now = UInt64(Date().timeIntervalSince1970 * 1000)
        w.update(sessions: [try session(waiting.focusedPane, fields: #""agent":"claude","agent_state":"needs_you","agent_state_ms":\#(now)"#)])
        XCTAssertEqual(w.needsYouCount, 1)
        w.setMuted(waiting.id, true)
        XCTAssertTrue(w.isMuted(waiting.id))
        XCTAssertEqual(w.status(for: w.allTabs.first { $0.id == waiting.id }!), .needsYou, "the sidebar still shows it")
        XCTAssertEqual(w.needsYouCount, 0)
        w.setMuted(waiting.id, false)
        XCTAssertEqual(w.needsYouCount, 1)
    }

    func testMuteSurvivesSavingAndOldLayoutsReadAsUnmuted() throws {
        var tab = Tab(id: "t1", root: .pane("p1"), focusedPane: "p1")
        tab.muted = true
        let data = try JSONEncoder().encode(tab)
        XCTAssertTrue(try JSONDecoder().decode(Tab.self, from: data).muted)
        let old = #"{"id":"t1","root":{"pane":{"_0":"p1"}},"focusedPane":"p1"}"#
        XCTAssertFalse(try JSONDecoder().decode(Tab.self, from: Data(old.utf8)).muted)
    }

    func testMarkedUnreadReadsAsDoneUntilShownAgain() throws {
        let w = Workspace()
        w.adoptsOrphans = false
        let first = w.newTab(projectPath: "/tmp", cwd: "/tmp")
        let second = w.newTab(projectPath: "/tmp", cwd: "/tmp")
        w.update(sessions: [try session(first.focusedPane), try session(second.focusedPane)])
        w.select(first.id)
        // Marking the tab on screen: nothing changes until you leave it.
        w.markUnread(first.id)
        XCTAssertNotEqual(w.status(for: first), .doneUnread)
        w.select(second.id)
        XCTAssertEqual(w.status(for: first), .doneUnread)
        XCTAssertTrue(w.isUnread(first))
        // ⌘J finds it, and showing it clears the mark.
        XCTAssertTrue(w.jumpToNextUnread())
        XCTAssertEqual(w.selectedTabID, first.id)
        w.select(second.id)
        XCTAssertNotEqual(w.status(for: first), .doneUnread)
        XCTAssertFalse(w.isUnread(first))
    }

    func testAOnlyPanesGivenNameNamesItsTab() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tern-names-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let layout = """
        {"projects":[{"path":"/tmp","tabs":[
          {"id":"t1","root":{"pane":{"_0":"p1"}},"focusedPane":"p1"},
          {"id":"t2","root":{"split":{"_0":"horizontal","ratio":0.5,"_2":{"pane":{"_0":"p2"}},"_3":{"pane":{"_0":"p3"}}}},"focusedPane":"p2"}]}],
         "paneCwd":{},"paneName":{"p1":"server","p2":"left"}}
        """
        try Data(layout.utf8).write(to: url)
        let w = Workspace(storageURL: url)
        w.adoptsOrphans = false
        w.load()
        let tabs = w.allTabs
        XCTAssertEqual(tabs.count, 2)
        XCTAssertEqual(w.title(for: tabs[0]), "server")
        XCTAssertNotEqual(w.title(for: tabs[1]), "left", "with splits, a pane's name stays on its own header")
        w.rename(tabs[0].id, to: "API")
        XCTAssertEqual(w.title(for: w.allTabs[0]), "API", "a rename still wins")
    }
}
