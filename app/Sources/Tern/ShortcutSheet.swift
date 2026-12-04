import SwiftUI

/// Help → Keyboard Shortcuts: every app shortcut as it's bound now, overrides included,
/// with a filter. Keys the terminal keeps (⌃ and ⌥ without ⌘) aren't app shortcuts, so
/// they aren't listed. Hovering a row offers to record a new shortcut for it.
struct ShortcutSheet: View {
    let close: () -> Void
    @State private var query = ""
    @State private var recording: String?
    /// Why the last reset couldn't be saved, shown in that row's recorder.
    @State private var resetProblem: String?
    /// Counts resets, so each one rebuilds an open recorder to show its own outcome.
    @State private var resets = 0
    /// Bumped when the shortcuts change, so the rows read the registry again.
    @State private var revision = 0
    @FocusState private var searching: Bool

    private var sections: [ShortcutRegistry.Section] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        // A command without a key shows when you search for it, or when you took its key away
        // (so Reset is there), never as a page of blanks.
        let all = ShortcutRegistry.cheatSheet(globalHotkey: Prefs.defaults.bool(forKey: Prefs.globalHotkey), unbound: true)
            .compactMap { section -> ShortcutRegistry.Section? in
                let rows = section.rows.filter { row in
                    !row.keys.isEmpty || !q.isEmpty || ShortcutRegistry.spec(titled: row.title).map {
                        ShortcutEditing.isOverridden($0.id, in: TerminalPreferences.current.shortcuts)
                    } == true
                }
                return rows.isEmpty ? nil : ShortcutRegistry.Section(category: section.category, rows: rows)
            }
        guard !q.isEmpty else { return all }
        return all.compactMap { section in
            let rows = section.rows.filter {
                $0.title.lowercased().contains(q) || section.category.rawValue.lowercased().contains(q)
                    || $0.keys.contains { $0.lowercased().contains(q) }
            }
            return rows.isEmpty ? nil : ShortcutRegistry.Section(category: section.category, rows: rows)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Filter shortcuts", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searching)
            }
            .padding(10)
            Divider()
            ScrollView {
                let _ = revision
                let sections = sections
                // Two columns, filled down then across, so each category stays together.
                let half = split(sections)
                HStack(alignment: .top, spacing: 28) {
                    column(half.left)
                    column(half.right)
                }
                .padding(20)
                if sections.isEmpty {
                    Text("No shortcuts match “\(query)”.").foregroundStyle(.secondary).padding(.bottom, 20)
                }
            }
            Divider()
            HStack {
                Text("Hover a shortcut to change it, or edit them all in Settings → Terminal → App shortcuts.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Done", action: close).keyboardShortcut(.cancelAction)
            }
            .padding(10)
        }
        .frame(width: 720, height: 600)
        .onAppear { searching = true }
        .onChange(of: query) { _, _ in recording = nil }
        .onReceive(NotificationCenter.default.publisher(for: TerminalPreferences.didChange)) { _ in revision += 1 }
    }

    private func column(_ sections: [ShortcutRegistry.Section]) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(sections, id: \.category) { section in
                VStack(alignment: .leading, spacing: 5) {
                    Text(section.category.rawValue)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                        .padding(.bottom, 2)
                    ForEach(section.rows, id: \.self) { row in
                        // "Folder by Number" and the like stand for several commands: no single key to change.
                        let id = ShortcutRegistry.spec(titled: row.title).map(\.id).flatMap { ShortcutEditing.canRebind($0) ? $0 : nil }
                        SheetRow(row: row, id: id, revision: revision,
                                 change: { recording = id; resetProblem = nil },
                                 reset: {
                                     guard let id else { return }
                                     resets += 1
                                     if let problem = ShortcutRecorder.commit(.reset, for: id) {
                                         recording = id
                                         resetProblem = problem
                                     } else if recording == id {
                                         recording = nil
                                     }
                                 })
                        if let id, recording == id {
                            ShortcutRecorder(id: id, problem: resetProblem) {
                                recording = nil
                                revision += 1
                            }
                            // A new reset problem rebuilds an open recorder, which reads it once.
                            .id("\(id)|\(resets)")
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    /// Splits whole sections into two columns of about the same height.
    private func split(_ sections: [ShortcutRegistry.Section]) -> (left: [ShortcutRegistry.Section], right: [ShortcutRegistry.Section]) {
        let height = { (section: ShortcutRegistry.Section) in section.rows.count + 2 }
        let total = sections.map(height).reduce(0, +)
        var count = 0
        let left = Array(sections.prefix { section in
            defer { count += height(section) }
            return count < total / 2
        })
        return (left, Array(sections.dropFirst(left.count)))
    }
}

private struct SheetRow: View {
    let row: ShortcutRegistry.Section.Row
    /// The command to record for, when the row is one command that can change.
    let id: String?
    /// Not shown: a save makes the row check for an override again.
    let revision: Int
    let change: () -> Void
    let reset: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Text(row.title).font(.system(size: 12.5)).lineLimit(1)
            Spacer(minLength: 8)
            if hovering, let id {
                if ShortcutEditing.isOverridden(id, in: TerminalPreferences.current.shortcuts) {
                    Button("Reset", action: reset).buttonStyle(QuietLinkStyle())
                }
                Button("Change…", action: change).buttonStyle(QuietLinkStyle())
            }
            if row.keys.isEmpty {
                Text("No shortcut").font(.system(size: 11.5)).foregroundStyle(.tertiary)
            }
            ForEach(row.keys, id: \.self) { KeyCap(text: $0) }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

/// A small grey text button that doesn't compete with the keys beside it.
private struct QuietLinkStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5))
            .foregroundStyle(Palette.text2)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
    }
}

private struct KeyCap: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
            .padding(.horizontal, 6)
            .frame(height: 20)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .fixedSize()
    }
}

// MARK: Recording

/// Records a new shortcut for one command, from the palette or the sheet: the next key pressed
/// with ⌘ becomes its shortcut, written to the App shortcuts setting. Esc cancels, ⌫ removes the
/// shortcut, and an overridden one can go back to its default. A key that breaks a rule or
/// belongs to another command is refused, saying why.
struct ShortcutRecorder: View {
    let id: String
    /// The palette shows Esc and ⌫ in its own footer.
    var hints = true
    /// Called when recording ends, saved or cancelled.
    let finish: () -> Void
    @State private var problem: String?
    @State private var held: NSEvent.ModifierFlags = []

    init(id: String, hints: Bool = true, problem: String? = nil, finish: @escaping () -> Void) {
        self.id = id
        self.hints = hints
        self.finish = finish
        _problem = State(initialValue: problem)
    }

    private static let modifiers: NSEvent.ModifierFlags = [.command, .shift, .option, .control]

    var body: some View {
        let title = ShortcutRegistry.spec(id)?.title ?? id
        let current = ShortcutRegistry.label(id)
        let overridden = ShortcutEditing.isOverridden(id, in: TerminalPreferences.current.shortcuts)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("Press the new shortcut for \(title)")
                    .font(.system(size: 12.5, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if !held.isEmpty {
                    KeyCaps(label: KeyBinding("", held).label, size: 12)
                } else if !current.isEmpty {
                    KeyCaps(label: current, size: 12).opacity(0.6)
                } else {
                    Text("No shortcut").font(.system(size: 11.5)).foregroundStyle(.tertiary)
                }
            }
            if let problem {
                Text(problem)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Palette.errorText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if hints || overridden {
                HStack(spacing: 14) {
                    if hints {
                        KeyHintLabel(key: "esc", label: "Cancel")
                        KeyHintLabel(key: "⌫", label: "Remove Shortcut")
                    }
                    Spacer(minLength: 0)
                    if overridden {
                        let original = ShortcutRegistry.defaults[id]?.first?.label
                        Button(original.map { "Reset to \($0)" } ?? "Reset to Default") { save(.reset) }
                            .buttonStyle(LinkButtonStyle())
                    }
                }
            }
        }
        .padding(10)
        .background(Palette.chip, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.amber.opacity(0.6)))
        .background(KeyCatcher(events: [.keyDown, .flagsChanged], handle: key))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Press the new shortcut for \(title)")
    }

    /// Takes every key press in the window while recording, before the menus see it.
    private func key(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(Self.modifiers)
        if event.type == .flagsChanged {
            held = mods
            return false
        }
        guard !event.isARepeat else { return true }
        if mods.isEmpty, event.keyCode == 53 { finish(); return true } // Esc
        if mods.isEmpty, event.keyCode == 51 || event.keyCode == 117 { save(.remove); return true } // ⌫, ⌦
        guard let characters = event.charactersIgnoringModifiers,
              let binding = ShortcutEditing.binding(characters: characters, modifiers: mods) else {
            problem = "That key can't be a shortcut. Use ⌘ with a letter, digit, punctuation, Space, Return, Tab, Esc or an arrow."
            return true
        }
        save(.set(binding))
        return true
    }

    private func save(_ change: ShortcutEditing.Change) {
        if let problem = Self.commit(change, for: id) { self.problem = problem } else { finish() }
    }

    /// Saves `change` to `id`'s shortcut, or says why it can't.
    static func commit(_ change: ShortcutEditing.Change, for id: String) -> String? {
        // Checked against the file as it is now, not as last read.
        ConfigStore.shared.reload()
        let text = TerminalPreferences.current.shortcuts
        let change = ShortcutEditing.normalized(change, for: id)
        if case .reset = change, !ShortcutEditing.isOverridden(id, in: text) { return nil }
        if let problem = ShortcutEditing.problem(change, for: id, in: text) { return problem }
        do {
            try TerminalPreferences.saveShortcuts(ShortcutEditing.applying(change, to: id, in: text))
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

/// A key and what it does, as the palette's footer lists them.
struct KeyHintLabel: View {
    let key: String
    let label: String

    var body: some View {
        HStack(spacing: 5) {
            KeyCaps(label: key, size: 10)
            Text(label)
        }
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
    }
}

/// Sees this window's key presses before the menu bar does, so the palette and the recorder
/// can take ⌘-keys a menu item would otherwise run. `handle` returns true to keep the event.
struct KeyCatcher: NSViewRepresentable {
    var events: NSEvent.EventTypeMask = [.keyDown]
    let handle: (NSEvent) -> Bool

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.events = events
        view.handle = handle
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) { view.handle = handle }

    final class CatcherView: NSView {
        var events: NSEvent.EventTypeMask = [.keyDown]
        var handle: ((NSEvent) -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
                guard let self, event.window === self.window, self.shown, let handle = self.handle else { return event }
                return handle(event) ? nil : event
            }
        }

        /// False while the palette fades out, so a closing palette doesn't keep the keys.
        private var shown: Bool {
            var view: NSView? = self
            while let v = view {
                if v.isHidden || v.alphaValue == 0 { return false }
                view = v.superview
            }
            return true
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        isolated deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}
