import AppKit
import SwiftUI
import GhosttyKit

/// The terminal's settings, kept in the config file under Ghostty's own names (`font-size`,
/// `keybind`…), plus `shortcut` lines for app shortcuts. Only the keys the file gives override
/// your Ghostty config.
struct TerminalPreferences: Codable, Equatable {
    var font = ""
    var size = 13.0
    var scrollback = 10_000_000
    var cursor = "block"
    var option = "false"
    var bindings = ""
    var shortcuts = ""

    private(set) static var current = Self()
    /// The keys the config file sets, which are the ones passed on to Ghostty.
    private(set) static var given: Set<String> = []
    /// Where older terns kept these settings; read once, to migrate them.
    static var legacyURL: URL { Workspace.layoutURL.deletingLastPathComponent().appendingPathComponent("terminal-settings.json") }
    static let didChange = Notification.Name("tern.terminalSettingsChanged")
    static let configKeys = ["font-family", "font-size", "scrollback-limit", "cursor-style", "macos-option-as-alt", "keybind", "shortcut"]
    private static let cursors = ["block", "bar", "underline", "block_hollow"]
    private static let options = ["false", "true", "left", "right"]

    private static func lines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// As config lines, by key.
    var entries: [(key: String, values: [String])] {
        [("font-family", font.isEmpty ? [] : [font]),
         ("font-size", [size == size.rounded() && abs(size) < 1e6 ? String(Int(size)) : String(size)]),
         ("scrollback-limit", [String(scrollback)]),
         ("cursor-style", [cursor]),
         ("macos-option-as-alt", [option]),
         ("keybind", Self.lines(bindings)),
         ("shortcut", Self.lines(shortcuts))]
    }

    /// Ghostty config lines for `keys`.
    func ghostty(_ keys: Set<String>) -> String {
        entries.filter { $0.key != "shortcut" && keys.contains($0.key) }
            .flatMap { entry in entry.values.map { "\(entry.key) = \($0)" } }
            .joined(separator: "\n") + "\n"
    }

    var config: String { ghostty(Set(Self.configKeys)) }

    /// Changes the config file. Applying it, as for an edit to the file, updates the terminals.
    func save() throws {
        guard size.isFinite, (6...72).contains(size), (100_000...1_000_000_000).contains(scrollback),
              !font.contains(where: { $0.isNewline }), Self.cursors.contains(cursor), Self.options.contains(option) else {
            throw PreferencesError.invalid("Check the font size, scrollback limit, and font name.")
        }
        if let problem = ShortcutRegistry.resolve(shortcuts).problems.first { throw PreferencesError.invalid(problem) }
        if let problem = Self.ghosttyProblems(config) { throw PreferencesError.invalid(problem) }
        try ConfigStore.shared.write { file in
            for entry in entries { file.set(entry.key, entry.values) }
        }
    }

    /// What Ghostty says is wrong with these config lines, if anything.
    private static func ghosttyProblems(_ text: String) -> String? {
        let candidate = Workspace.layoutURL.deletingLastPathComponent().appendingPathComponent("terminal-settings-check")
        guard (try? text.write(to: candidate, atomically: true, encoding: .utf8)) != nil else { return nil }
        defer { try? FileManager.default.removeItem(at: candidate) }
        let c = ghostty_config_new()
        defer { ghostty_config_free(c) }
        candidate.path.withCString { ghostty_config_load_file(c, $0) }
        ghostty_config_finalize(c)
        let count = ghostty_config_diagnostics_count(c)
        guard count > 0 else { return nil }
        return (0..<count).compactMap { ghostty_config_get_diagnostic(c, $0).message.map { String(cString: $0) } }.joined(separator: "\n")
    }

    /// Takes the terminal settings from the config file. A bad value keeps the last good one;
    /// `check` asks Ghostty about changed key bindings too, once it's running.
    static func apply(_ file: ConfigText, check: Bool, problems: inout [String]) {
        let defaults = Self()
        var next = current
        var given: Set<String> = []
        func scalar(_ key: String, _ read: (String) -> Bool, reset: () -> Void, rule: String) {
            guard let value = file.all(key).last else { return reset() }
            given.insert(key)
            if !read(value) { problems.append("Line \(file.line(of: key) ?? 0): \(key) \(rule), not \(value). Keeping the last good value.") }
        }
        scalar("font-family", { next.font = $0; return true }, reset: { next.font = defaults.font }, rule: "is a font name")
        scalar("font-size", { v in
            guard let size = Double(v), size.isFinite, (6...72).contains(size) else { return false }
            next.size = size
            return true
        },
               reset: { next.size = defaults.size }, rule: "is a size from 6 to 72")
        scalar("scrollback-limit", { v in
            guard let bytes = Int(v), (100_000...1_000_000_000).contains(bytes) else { return false }
            next.scrollback = bytes
            return true
        },
               reset: { next.scrollback = defaults.scrollback }, rule: "is a number of bytes from 100000 to 1000000000")
        scalar("cursor-style", { v in
            guard cursors.contains(v) else { return false }
            next.cursor = v
            return true
        },
               reset: { next.cursor = defaults.cursor }, rule: "is one of \(cursors.joined(separator: ", "))")
        scalar("macos-option-as-alt", { v in
            guard options.contains(v) else { return false }
            next.option = v
            return true
        },
               reset: { next.option = defaults.option }, rule: "is one of \(options.joined(separator: ", "))")
        let bindings = file.all("keybind")
        if !bindings.isEmpty { given.insert("keybind") }
        next.bindings = bindings.joined(separator: "\n")
        if check, next.bindings != current.bindings,
           let problem = ghosttyProblems(next.ghostty(["keybind"])) {
            problems.append("Ghostty can't use a keybind line, so the last good ones stay: \(problem)")
            next.bindings = current.bindings
        }
        next.shortcuts = file.all("shortcut").joined(separator: "\n")
        problems += ShortcutRegistry.resolve(next.shortcuts).problems.map { "shortcut: \($0)" }

        guard next != current || given != Self.given else { return }
        let scrollback = current.scrollback
        current = next
        Self.given = given
        if next.scrollback != scrollback { TernClient.setScrollback(next.scrollback) }
        ShortcutRegistry.reload()
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// Moves settings an older tern saved into the config file, unless it already sets them.
    static func migrate(from url: URL, into file: inout ConfigText) {
        guard let data = try? Data(contentsOf: url), let old = try? JSONDecoder().decode(Self.self, from: data) else { return }
        for entry in old.entries where !file.has(entry.key) { file.set(entry.key, entry.values) }
    }

    enum PreferencesError: LocalizedError {
        case invalid(String)
        var errorDescription: String? { switch self { case .invalid(let text): text } }
    }
}

/// A few lines of terminal in the draft's font, size and cursor style, in the theme's terminal
/// colours, so a change shows before it's saved. Sizes past what fits are drawn at the largest
/// that does.
struct TerminalSample: View {
    let font: String
    let size: Double
    let cursor: String

    static let sizes = 6.0...24.0

    /// The family, as Ghostty looks it up; the system's monospaced font for the default or a
    /// name macOS doesn't know.
    static func font(_ family: String, size: Double) -> NSFont {
        let size = CGFloat(size.isFinite ? min(max(size, sizes.lowerBound), sizes.upperBound) : 13)
        let name = family.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty {
            if let font = NSFontManager.shared.font(withFamily: name, traits: [], weight: 5, size: size) { return font }
            if let font = NSFont(name: name, size: size) { return font }
        }
        return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    /// An ANSI colour from the theme, or `fallback` for the Ghostty theme, whose colours tern doesn't hold.
    private static func ansi(_ colors: Theme.TerminalColors?, _ i: Int, _ fallback: NSColor) -> Color {
        Color(nsColor: colors.map { NSColor(hex: $0.palette[i]) } ?? fallback)
    }

    var body: some View {
        let theme = ThemeStore.shared.theme
        let colors = theme.terminalColors
        let fg = Color(nsColor: colors.map { NSColor(hex: $0.foreground) } ?? theme.text)
        let dim = Self.ansi(colors, 8, theme.text2)
        let blue = Self.ansi(colors, 4, theme.text)
        let green = Self.ansi(colors, 2, theme.text)
        let red = Self.ansi(colors, 1, theme.failed)
        let caret = Color(nsColor: colors.map { NSColor(hex: $0.cursor) } ?? theme.text)
        let nsFont = Self.font(font, size: size)
        let cell = CGSize(width: ("M" as NSString).size(withAttributes: [.font: nsFont]).width,
                          height: ceil(nsFont.ascender - nsFont.descender + nsFont.leading))
        let text = Font(nsFont)
        let prompt = Text("~/dev/api").foregroundStyle(blue) + Text(" main").foregroundStyle(dim) + Text(" ❯ ").foregroundStyle(green)
        VStack(alignment: .leading, spacing: 0) {
            (prompt + Text("cargo build").foregroundStyle(fg)).frame(height: cell.height)
            (Text("   Compiling").foregroundStyle(green).bold() + Text(" api v0.4.0").foregroundStyle(fg)).frame(height: cell.height)
            Text("error[E0425]: cannot find value `port`").foregroundStyle(red).frame(height: cell.height)
            HStack(spacing: 0) {
                prompt
                CursorMark(style: cursor, color: caret).frame(width: cell.width, height: cell.height)
            }
            .frame(height: cell.height)
        }
        .font(text)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: cell.height * 4 + 20, alignment: .topLeading)
        .clipped()
        .background(Color(nsColor: theme.terminal), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.border))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preview of the terminal text and cursor")
    }

    /// The cursor in one cell: filled, a bar at its start, a line under it, or an outline.
    private struct CursorMark: View {
        let style: String
        let color: Color

        var body: some View {
            GeometryReader { box in
                let w = box.size.width, h = box.size.height
                switch style {
                case "bar": Rectangle().fill(color).frame(width: max(1.5, w / 6), height: h)
                case "underline": Rectangle().fill(color).frame(width: w, height: max(1.5, h / 10)).offset(y: h - max(1.5, h / 10))
                case "block_hollow": Rectangle().strokeBorder(color, lineWidth: 1).frame(width: w, height: h)
                default: Rectangle().fill(color).frame(width: w, height: h)
                }
            }
        }
    }
}

struct TerminalSettings: View {
    enum Page: String, CaseIterable, Identifiable {
        case text = "Text & input"
        case shortcuts = "App shortcuts"
        case bindings = "Terminal bindings"
        var id: Self { self }
    }

    @Bindable var model: SettingsModel
    @State private var draft = TerminalPreferences.current
    /// What the draft started from, to tell your edits from the file's.
    @State private var base = TerminalPreferences.current
    @State private var message = ""
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                SettingsHeader(pane: .terminal, subtitle: "These override your Ghostty config. Changes apply when you save.")
                SegmentedChoice(options: Page.allCases.map { ($0, $0.rawValue) }, selection: $model.terminalPage)
            }
            .padding(.horizontal, 32)
            .padding(.top, 40)
            .padding(.bottom, 12)

            if model.terminalPage == .text {
                SettingsPage(pane: .terminal, header: false) {
                    SettingsSection("Text") {
                        SettingsRow("font-family") {
                            TextField("", text: $draft.font, prompt: Text("Ghostty default")).fieldChrome().frame(width: 200)
                        }
                        SettingsRow("font-size") {
                            TextField("", value: $draft.size, format: .number).fieldChrome().frame(width: 64)
                        }
                        SettingsRow("cursor-style") {
                            ChoiceMenu(options: [("block", "Block"), ("bar", "Bar"), ("underline", "Underline"), ("block_hollow", "Hollow block")],
                                       selection: $draft.cursor)
                        }
                        TerminalSample(font: draft.font, size: draft.size, cursor: draft.cursor)
                            .settingsRow()
                    }
                    SettingsSection("Input and history") {
                        SettingsRow("macos-option-as-alt") {
                            ChoiceMenu(options: [("false", "Off"), ("true", "Both keys"), ("left", "Left only"), ("right", "Right only")],
                                       selection: $draft.option)
                        }
                        SettingsRow("scrollback-limit") {
                            TextField("", value: $draft.scrollback, format: .number).fieldChrome().frame(width: 120)
                        }
                    }
                }
            } else {
                let shortcuts = model.terminalPage == .shortcuts
                VStack(alignment: .leading, spacing: 10) {
                    SettingLabel(info: SettingsIndex[shortcuts ? "shortcut" : "keybind"],
                                 caption: shortcuts
                                 ? "Use command palette titles; none removes a shortcut. App shortcuts take priority."
                                 : "Use Ghostty key binding syntax, one binding per line.")
                    Text(shortcuts ? "New Tab = cmd+shift+y\nMove Tab Later = none" : "ctrl+shift+c=copy_to_clipboard")
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
                    TextEditor(text: shortcuts ? $draft.shortcuts : $draft.bindings)
                        .font(.system(size: 12.5, design: .monospaced))
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .background(Palette.sidebar, in: shape)
                        .overlay(shape.strokeBorder(Palette.border))
                        .accessibilityLabel(model.terminalPage.rawValue)
                        .id(shortcuts ? "shortcut" : "keybind")
                }
                .padding(.horizontal, 32)
                .padding(.top, 8)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }

            VStack(alignment: .leading, spacing: 8) {
                if !message.isEmpty {
                    ScrollView {
                        Text(message).font(.system(size: 11.5))
                            .foregroundStyle(failed ? Palette.errorText : Palette.text2)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(height: failed ? 42 : 16)
                }
                HStack {
                    Button("Reload Ghostty Config") {
                        GhosttyApp.shared.applyTheme()
                        failed = !GhosttyApp.shared.diagnostics.isEmpty
                        message = failed ? GhosttyApp.shared.diagnostics : "Reloaded."
                    }
                    Spacer()
                    Button("Save and Apply") {
                        do {
                            try draft.save()
                            // Saved: the draft is the file now, with nothing left to keep.
                            draft = TerminalPreferences.current
                            base = draft
                            failed = false
                            message = "Applied."
                        }
                        catch { failed = true; message = error.localizedDescription }
                    }
                    .buttonStyle(LitButtonStyle())
                    .keyboardShortcut("s", modifiers: .command)
                }
            }
            .padding(.horizontal, 32).padding(.vertical, 12)
            .overlay(alignment: .top) { Rectangle().fill(Palette.border).frame(height: 1) }
        }
        // An edit to the config file shows here.
        .onReceive(NotificationCenter.default.publisher(for: TerminalPreferences.didChange)) { _ in
            draft = draft.keepingEdits(since: base, over: TerminalPreferences.current)
            base = TerminalPreferences.current
        }
    }
}

extension TerminalPreferences {
    /// `new` (the file, just changed), with the fields this draft changed since `base` kept: a
    /// shortcut recorded elsewhere doesn't throw away a font you were typing.
    func keepingEdits(since base: Self, over new: Self) -> Self {
        var out = new
        if font != base.font { out.font = font }
        if size != base.size { out.size = size }
        if scrollback != base.scrollback { out.scrollback = scrollback }
        if cursor != base.cursor { out.cursor = cursor }
        if option != base.option { out.option = option }
        // Line lists compare as saved: a trailing newline isn't an edit.
        if Self.lines(bindings) != Self.lines(base.bindings) { out.bindings = bindings }
        if Self.lines(shortcuts) != Self.lines(base.shortcuts) { out.shortcuts = shortcuts }
        return out
    }

    /// Saves new App shortcuts text, as a recorded shortcut does. Only the `shortcut` lines are
    /// written, so the other settings keep coming from your Ghostty config unless the file sets
    /// them. Writing applies the file: the registry reloads and menus rebuild, as after Settings.
    static func saveShortcuts(_ text: String) throws {
        // Lines the file already had wrong stay its problem, not this change's.
        let old = Set(ShortcutRegistry.resolve(current.shortcuts).problems)
        if let problem = ShortcutRegistry.resolve(text).problems.first(where: { !old.contains($0) }) {
            throw PreferencesError.invalid(problem)
        }
        try ConfigStore.shared.write { $0.set("shortcut", lines(text)) }
    }
}
