import AppKit
import XCTest
@testable import Tern

/// The first-run Welcome: its steps, when it shows itself, and the pieces it shares with Settings.
@MainActor
final class WelcomeTests: XCTestCase {
    func testStepsGoForwardAndBackAndTheLastCloses() {
        let model = WelcomeModel()
        var closed = 0
        model.onClose = { closed += 1 }
        XCTAssertTrue(model.isFirst)
        model.back()
        XCTAssertEqual(model.step, .hello, "nothing before the first")
        model.next(); model.next()
        XCTAssertEqual(model.step, .agents)
        model.back()
        XCTAssertEqual(model.step, .look)
        model.next(); model.next()
        XCTAssertTrue(model.isLast)
        XCTAssertEqual(closed, 0)
        model.next()
        XCTAssertEqual(closed, 1, "↩ on the last step is Start")
        model.close()
        XCTAssertEqual(closed, 2)
    }

    func testShowsAtLaunchOnceAndNotForTestInstances() throws {
        let name = "tern-welcome-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        XCTAssertTrue(WelcomeModel.showsAtLaunch(environment: [:], defaults: defaults))
        XCTAssertTrue(WelcomeModel.showsAtLaunch(environment: ["TERN_DEBUG": "0"], defaults: defaults))
        XCTAssertFalse(WelcomeModel.showsAtLaunch(environment: ["TERN_RUNTIME_DIR": "/tmp/t"], defaults: defaults))
        XCTAssertFalse(WelcomeModel.showsAtLaunch(environment: ["TERN_DEBUG": "1"], defaults: defaults))
        defaults.set(true, forKey: Prefs.welcomeSeen)
        XCTAssertFalse(WelcomeModel.showsAtLaunch(environment: [:], defaults: defaults))
    }

    func testHelpMenuOpensIt() throws {
        let spec = try XCTUnwrap(ShortcutRegistry.specs.first { $0.id == "app.welcome" })
        XCTAssertFalse(spec.reserved)
        XCTAssertEqual(spec.menu, "Help")
        for id in ["folder.open", "attention.next", "palette.toggle"] {
            XCTAssertFalse(ShortcutRegistry.label(id).isEmpty, "\(id) has a key to show")
        }
    }

    func testThePreviewFallsBackToAMonospacedFontAndClampsItsSize() {
        let system = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        XCTAssertEqual(TerminalSample.font("", size: 13).fontName, system.fontName)
        XCTAssertEqual(TerminalSample.font("No Such Font Family", size: 13).fontName, system.fontName)
        XCTAssertEqual(TerminalSample.font("Menlo", size: 13).familyName, "Menlo")
        XCTAssertEqual(TerminalSample.font("", size: 500).pointSize, TerminalSample.sizes.upperBound)
        XCTAssertEqual(TerminalSample.font("", size: 0).pointSize, TerminalSample.sizes.lowerBound)
        XCTAssertEqual(TerminalSample.font("", size: .nan).pointSize, 13)
    }
}
