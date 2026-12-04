import AppKit
import XCTest
@testable import Tern

/// Recording a shortcut edits the App shortcuts text; these never touch the config file.
@MainActor
final class ShortcutEditingTests: XCTestCase {
    private typealias E = ShortcutEditing
    private let shiftCmdY = KeyBinding("y", [.shift, .command])

    func testReplacesALineWrittenByID() {
        let text = "tab.new = cmd+shift+u\nSplit Down = none"
        XCTAssertEqual(E.applying(.set(shiftCmdY), to: "tab.new", in: text), "tab.new = shift+cmd+y\nSplit Down = none")
    }

    func testReplacesALineWrittenByTitle() {
        let text = "# mine\n  New Tab=cmd+shift+u  \nSplit Down = none\n"
        XCTAssertEqual(E.applying(.set(shiftCmdY), to: "tab.new", in: text), "# mine\nNew Tab = shift+cmd+y\nSplit Down = none\n")
    }

    func testAppendsByTitleKeepingOtherLines() {
        XCTAssertEqual(E.applying(.set(shiftCmdY), to: "tab.new", in: ""), "New Tab = shift+cmd+y")
        XCTAssertEqual(E.applying(.set(shiftCmdY), to: "tab.new", in: "# keys\nSplit Down = none"),
                       "# keys\nSplit Down = none\nNew Tab = shift+cmd+y")
        // A trailing newline stays the last thing in the text.
        XCTAssertEqual(E.applying(.set(shiftCmdY), to: "tab.new", in: "Split Down = none\n"),
                       "Split Down = none\nNew Tab = shift+cmd+y\n")
    }

    func testCommentsNamingTheCommandAreLeftAlone() {
        let text = "# New Tab = cmd+t was the old one\ntab.new = cmd+shift+u"
        XCTAssertEqual(E.applying(.remove, to: "tab.new", in: text), "# New Tab = cmd+t was the old one\ntab.new = none")
        XCTAssertEqual(E.applying(.reset, to: "tab.new", in: text), "# New Tab = cmd+t was the old one")
    }

    func testRemoveWritesNone() {
        XCTAssertEqual(E.applying(.remove, to: "pane.splitRight", in: "Split Down = none"), "Split Down = none\nSplit Right = none")
        XCTAssertEqual(ShortcutRegistry.resolve("Split Right = none").bindings["pane.splitRight"], [])
    }

    func testResetDeletesEveryLineForTheCommand() {
        let text = "New Tab = cmd+shift+u\nSplit Down = none\ntab.new = cmd+shift+i"
        XCTAssertEqual(E.applying(.reset, to: "tab.new", in: text), "Split Down = none")
        XCTAssertTrue(E.isOverridden("tab.new", in: text))
        XCTAssertFalse(E.isOverridden("tab.new", in: "Split Down = none\n# New Tab = cmd+y"))
    }

    func testDuplicateLinesCollapseToOne() {
        let text = "New Tab = cmd+shift+u\ntab.new = cmd+shift+i"
        XCTAssertEqual(E.applying(.set(shiftCmdY), to: "tab.new", in: text), "New Tab = shift+cmd+y")
    }

    func testWrittenTextResolvesToTheRecordedKey() {
        for binding in [shiftCmdY, KeyBinding("=", [.option, .shift, .command]), KeyBinding(Key.left, [.option, .shift, .command]),
                        KeyBinding("\r", [.option, .command]), KeyBinding(" ", [.control, .shift, .command])] {
            let text = E.applying(.set(binding), to: "tab.rename", in: "")
            let result = ShortcutRegistry.resolve(text)
            XCTAssertEqual(result.problems, [], text)
            XCTAssertEqual(result.bindings["tab.rename"], [binding], text)
        }
    }

    func testRuleProblemsAreRefused() {
        XCTAssertNotNil(E.problem(.set(KeyBinding("r", .control)), for: "tab.rename", in: ""))
        XCTAssertNotNil(E.problem(.set(KeyBinding("7", [.shift, .command])), for: "tab.rename", in: ""))
        XCTAssertNotNil(E.problem(.set(KeyBinding("s", .command)), for: "tab.rename", in: ""))
        XCTAssertNil(E.problem(.set(shiftCmdY), for: "tab.rename", in: ""))
    }

    func testClashNamesTheOwner() {
        XCTAssertEqual(E.problem(.set(KeyBinding("d", .command)), for: "tab.new", in: ""), "⌘D is Split Right's shortcut.")
        // A hidden alias counts.
        XCTAssertEqual(E.problem(.set(KeyBinding("\\", .command)), for: "tab.new", in: ""), "⌘\\ is Toggle Sidebar's shortcut.")
        // So does another command's override, and a key it gave up is free.
        let text = "Split Right = cmd+shift+y"
        XCTAssertEqual(E.problem(.set(shiftCmdY), for: "tab.new", in: text), "⇧⌘Y is Split Right's shortcut.")
        XCTAssertNil(E.problem(.set(KeyBinding("d", .command)), for: "tab.new", in: text))
        // macOS's standard items keep theirs.
        XCTAssertEqual(E.problem(.set(KeyBinding("c", .command)), for: "tab.new", in: ""), "⌘C is Copy's shortcut.")
    }

    func testTakingYourOwnAliasIsFine() {
        // Zoom Pane's ⌘↩ alias becomes its only key.
        XCTAssertNil(E.problem(.set(KeyBinding("\r", .command)), for: "pane.zoom", in: ""))
    }

    func testResetRefusedWhenTheDefaultWasTaken() {
        let text = "Split Right = none\nNew Tab = cmd+d"
        XCTAssertEqual(E.problem(.reset, for: "pane.splitRight", in: text), "⌘D is New Tab's shortcut now. Change that first.")
        XCTAssertNil(E.problem(.reset, for: "tab.new", in: text))
    }

    func testRecordingTheDefaultIsAReset() {
        XCTAssertEqual(E.normalized(.set(KeyBinding("s", [.control, .command])), for: "view.sidebar"), .reset)
        XCTAssertEqual(E.normalized(.set(shiftCmdY), for: "view.sidebar"), .set(shiftCmdY))
    }

    func testOnlyOrdinaryCommandsRebind() {
        XCTAssertTrue(E.canRebind("tab.new"))
        XCTAssertFalse(E.canRebind("edit.copy"))
        XCTAssertFalse(E.canRebind("app.globalHotkey"))
        XCTAssertFalse(E.canRebind("tab.markUnread"))
        XCTAssertFalse(E.canRebind("nope"))
        XCTAssertNotNil(E.problem(.set(shiftCmdY), for: "edit.copy", in: ""))
    }

    func testKeyPressesBecomeBindings() {
        XCTAssertEqual(E.binding(characters: "D", modifiers: [.shift, .command]), KeyBinding("d", [.shift, .command]))
        XCTAssertEqual(E.binding(characters: "}", modifiers: [.shift, .command]), KeyBinding("]", [.shift, .command]))
        XCTAssertEqual(E.binding(characters: "D", modifiers: [.command, .capsLock]), KeyBinding("d", .command))
        XCTAssertEqual(E.binding(characters: "\u{3}", modifiers: .command), KeyBinding("\r", .command))
        XCTAssertEqual(E.binding(characters: "\u{19}", modifiers: .control), KeyBinding("\t", [.control, .shift]))
        XCTAssertEqual(E.binding(characters: Key.up, modifiers: [.command, .numericPad, .function]), KeyBinding(Key.up, .command))
        // ⌫, F1 and other keys an override can't name.
        XCTAssertNil(E.binding(characters: "\u{7f}", modifiers: .command))
        XCTAssertNil(E.binding(characters: String(UnicodeScalar(NSF1FunctionKey)!), modifiers: .command))
        XCTAssertNil(E.binding(characters: "", modifiers: .command))
    }
}
