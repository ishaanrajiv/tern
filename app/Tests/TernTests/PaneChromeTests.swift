import XCTest
@testable import Tern

/// What pane headers say, and the folder picker's typed paths.
@MainActor
final class PaneChromeTests: XCTestCase {
    private func session(_ pane: String, process: String = "zsh", fields: String = "") throws -> SessionInfo {
        let json = """
        {"id":"\(pane)","pid":1,"cols":80,"rows":24,"clients":1,"process":"\(process)","title":"",
         "last_output_ms":0,"bells":0\(fields.isEmpty ? "" : "," + fields)}
        """
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(SessionInfo.self, from: Data(json.utf8))
    }

    private func tempDir() throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tern-picker-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir.path
    }

    // MARK: Pane header

    func testAGivenNameTellsSplitsApartButALonePaneSaysWhatRuns() throws {
        let claude = try session("p1", process: "claude", fields: #""agent":"claude""#)
        // The sidebar and breadcrumb carry a lone pane's given name.
        XCTAssertEqual(PaneLabel.title(given: "Hi greeting", panes: 1, agent: "claude", session: claude), agentName("claude"))
        XCTAssertEqual(PaneLabel.title(given: "Hi greeting", panes: 2, agent: "claude", session: claude), "Hi greeting")
        XCTAssertEqual(PaneLabel.title(given: "", panes: 2, agent: "claude", session: claude), agentName("claude"))
        let dev = try session("p2", process: "node", fields: #""command":"npm run dev""#)
        XCTAssertEqual(PaneLabel.title(given: nil, panes: 3, agent: nil, session: dev), "npm run dev")
        XCTAssertEqual(PaneLabel.title(given: nil, panes: 1, agent: nil, session: try session("p3")), "zsh")
        XCTAssertEqual(PaneLabel.title(given: nil, panes: 1, agent: nil, session: nil), "Starting…")
    }

    func testPlacesReadAsPeopleTypeThem() {
        let home = "/Users/me"
        XCTAssertEqual(PaneLabel.place("/Users/me", home: home), "~")
        XCTAssertEqual(PaneLabel.place("/Users/me/dev/tern", home: home), "~/dev/tern")
        XCTAssertEqual(PaneLabel.place("/Users/meow", home: home), "/Users/meow")
        XCTAssertEqual(PaneLabel.place("/private/tmp", home: home), "/tmp")
        XCTAssertEqual(PaneLabel.place("/private/tmp/scratchpad/demo", home: home), "/tmp/scratchpad/demo")
        XCTAssertEqual(PaneLabel.place("/private/var/folders/x", home: home), "/var/folders/x")
        XCTAssertEqual(PaneLabel.place("/private/tmpfiles", home: home), "/private/tmpfiles")
        XCTAssertEqual(PaneLabel.place("/private/etc", home: home), "/private/etc")
        // A device whose home isn't known yet, or is the root, keeps the full path.
        XCTAssertEqual(PaneLabel.place("/home/me/dev", home: nil), "/home/me/dev")
        XCTAssertEqual(PaneLabel.place("/srv", home: "/"), "/srv")
    }

    func testAPaneAtItsFolderRootSaysNothingOfWhereItIs() throws {
        let w = Workspace()
        w.adoptsOrphans = false
        // The folder as opened ("/tmp"); the shell reports where it really is ("/private/tmp").
        let tab = w.newTab(projectPath: "/tmp", cwd: "/tmp")
        w.update(sessions: [try session(tab.focusedPane, fields: #""cwd":"/private/tmp""#)])
        XCTAssertTrue(w.isAtRoot(pane: tab.focusedPane))
        w.update(sessions: [try session(tab.focusedPane, fields: #""cwd":"/tmp""#)])
        XCTAssertTrue(w.isAtRoot(pane: tab.focusedPane))
        w.update(sessions: [try session(tab.focusedPane, fields: #""cwd":"/private/tmp/sub""#)])
        XCTAssertFalse(w.isAtRoot(pane: tab.focusedPane))
        XCTAssertFalse(w.isAtRoot(pane: "nowhere"))
    }

    // MARK: Folder picker

    func testATypedFolderOffersItselfWithOrWithoutTheSlash() throws {
        let dir = try tempDir()
        let empty = dir + "/empty"
        try FileManager.default.createDirectory(atPath: empty, withIntermediateDirectories: true)
        // The dead end: a folder with no subfolders, typed with its slash.
        for q in [empty + "/", empty] {
            let rows = FolderSources.pathMatches(q, base: dir)
            XCTAssertEqual(rows.first?.path, Workspace.normalize(empty), q)
            XCTAssertTrue(rows.first?.typed ?? false, q)
        }
        // Subfolders follow the folder itself.
        try FileManager.default.createDirectory(atPath: dir + "/b", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: dir + "/a", withIntermediateDirectories: true)
        let rows = FolderSources.pathMatches(dir + "/", base: dir)
        XCTAssertEqual(rows.map(\.path), [dir, dir + "/a", dir + "/b", dir + "/empty"].map(Workspace.normalize))
        XCTAssertEqual(rows.map(\.typed), [true, false, false, false])
        // Relative to the current folder.
        XCTAssertEqual(FolderSources.pathMatches("./empty/", base: dir).first?.path, Workspace.normalize(empty))
        // Nothing there: no rows, so the picker says so.
        XCTAssertTrue(FolderSources.pathMatches(dir + "/missing/", base: dir).isEmpty)
    }

    func testATypedDeviceFolderOffersItselfWithItsSlash() throws {
        func listing(_ path: String, _ dirs: [String]) throws -> RemoteDirs {
            let json = try JSONSerialization.data(withJSONObject: ["ok": true, "path": path, "dirs": dirs])
            return try JSONDecoder().decode(RemoteDirs.self, from: json)
        }
        let leaf = try listing("/home/me/dev/leaf", [])
        let rows = FolderSources.remotePathMatches("devbox", "~/dev/leaf/", listing: leaf)
        XCTAssertEqual(rows.map(\.path), ["devbox:/home/me/dev/leaf"])
        XCTAssertEqual(rows.map(\.typed), [true])
        let dev = try listing("/home/me/dev", ["tern", "api"])
        XCTAssertEqual(FolderSources.remotePathMatches("devbox", "~/dev/", listing: dev).map(\.path),
                       ["devbox:/home/me/dev", "devbox:/home/me/dev/api", "devbox:/home/me/dev/tern"])
        // Without the slash, the exact name is the folder itself.
        let home = try listing("/home/me", ["dev", "devices"])
        let named = FolderSources.remotePathMatches("devbox", "~/dev", listing: home)
        XCTAssertEqual(named.map(\.path), ["devbox:/home/me/dev", "devbox:/home/me/devices"])
        XCTAssertEqual(named.map(\.typed), [true, false])
    }

    func testNoMatchesLeaveNoSectionsSoThePickerSaysSo() throws {
        let dir = try tempDir()
        let model = FolderPickerModel(workspace: Workspace())
        model.query = dir + "/missing/"
        XCTAssertTrue(model.sections.isEmpty)
        model.query = "zzqqxxjj-no-folder-has-this-name"
        XCTAssertTrue(model.sections.isEmpty)
        model.query = dir + "/"
        XCTAssertEqual(model.results.first?.path, Workspace.normalize(dir))
    }

    func testTabFromATypedFolderGoesIntoTheFirstOneInside() throws {
        let dir = try tempDir()
        try FileManager.default.createDirectory(atPath: dir + "/sub", withIntermediateDirectories: true)
        let model = FolderPickerModel(workspace: Workspace())
        model.query = dir + "/"
        XCTAssertTrue(model.results.first?.typed ?? false)
        model.complete()
        XCTAssertTrue(model.query.hasSuffix("/sub/"), model.query)
        // Without the slash, ⇥ fills in the typed folder's own slash.
        model.query = dir + "/sub"
        model.complete()
        XCTAssertTrue(model.query.hasSuffix("/sub/"), model.query)
    }
}
