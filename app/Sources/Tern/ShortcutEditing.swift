import AppKit

/// Changing one command's shortcut by recording it, from the palette or the ⌘/ sheet. Works on
/// the App shortcuts text (`id or title = keys`, one per line) so the result is what someone
/// could have typed in Settings, and leaves every other line as it was.
enum ShortcutEditing {
    enum Change: Equatable {
        case set(KeyBinding)
        /// `= none`: the command keeps no shortcut.
        case remove
        /// The command's line goes, so its default keys come back.
        case reset
    }

    /// Whether `id` takes a recorded shortcut: macOS's standard items keep theirs, the global
    /// hotkey has its own setting, and reserved ids have no command yet.
    static func canRebind(_ id: String) -> Bool {
        guard let spec = ShortcutRegistry.spec(id) else { return false }
        return !spec.locked && !spec.global && !spec.reserved
    }

    /// Whether `text` has a line for `id`, by id or title.
    static func isOverridden(_ id: String, in text: String) -> Bool {
        guard let spec = ShortcutRegistry.spec(id) else { return false }
        return text.components(separatedBy: "\n").contains { name(of: $0, matching: spec) != nil }
    }

    /// The name a line gives `spec`, as written, when the line sets it. Read as `resolve` reads it.
    private static func name(of line: String, matching spec: ShortcutSpec) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#"), let eq = trimmed.firstIndex(of: "=") else { return nil }
        let name = trimmed[..<eq].trimmingCharacters(in: .whitespaces)
        return name == spec.id || name == spec.title ? name : nil
    }

    /// `text` with `change` made to `id`'s line. A line already there keeps its name (id or
    /// title) and later duplicates go; otherwise `title = keys` is added at the end.
    static func applying(_ change: Change, to id: String, in text: String) -> String {
        guard let spec = ShortcutRegistry.spec(id) else { return text }
        var lines = text.isEmpty ? [] : text.components(separatedBy: "\n")
        let matches = lines.indices.compactMap { i in name(of: lines[i], matching: spec).map { (i, $0) } }
        let value: String
        switch change {
        case .reset:
            for (i, _) in matches.reversed() { lines.remove(at: i) }
            return lines.joined(separator: "\n")
        case .remove: value = "none"
        case .set(let binding): value = binding.config
        }
        if let (first, written) = matches.first {
            for (i, _) in matches.dropFirst().reversed() { lines.remove(at: i) }
            lines[first] = "\(written) = \(value)"
        } else {
            // Before a final newline, so the text still ends the way it did.
            let at = lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true ? lines.count - 1 : lines.count
            lines.insert("\(spec.title) = \(value)", at: at)
        }
        return lines.joined(separator: "\n")
    }

    /// Recording the default key is a reset, so the default's hidden aliases stay.
    static func normalized(_ change: Change, for id: String) -> Change {
        if case .set(let binding) = change, ShortcutRegistry.defaults[id]?.first == binding { return .reset }
        return change
    }

    /// Why `change` can't be saved, in plain words, or nil when it can.
    static func problem(_ change: Change, for id: String, in text: String) -> String? {
        guard let spec = ShortcutRegistry.spec(id), canRebind(id) else { return "This command's shortcut can't be changed." }
        let before = ShortcutRegistry.resolve(text)
        var wanted = before.bindings
        switch change {
        case .set(let binding):
            if let rule = ShortcutRegistry.ruleProblem(binding) { return rule }
            wanted[id] = [binding]
        case .remove: wanted[id] = []
        case .reset: wanted[id] = ShortcutRegistry.defaults[id] ?? []
        }
        for (binding, ids) in ShortcutRegistry.clashes(wanted) where ids.contains(id) {
            guard let other = ids.first(where: { $0 != id }).flatMap({ ShortcutRegistry.spec($0) }) else { continue }
            if other.reserved { return "\(binding.label) is kept for a command that's coming." }
            if case .reset = change { return "\(binding.label) is \(other.title)'s shortcut now. Change that first." }
            return "\(binding.label) is \(other.title)'s shortcut."
        }
        // Whatever else the registry would refuse, it says so here.
        let after = ShortcutRegistry.resolve(applying(change, to: id, in: text))
        if let problem = after.problems.first(where: { !before.problems.contains($0) }) { return problem }
        if after.bindings[id] != wanted[id] { return "\(spec.title) can't take that shortcut." }
        return nil
    }

    /// The binding a key press makes, or nil for a key an override can't name (F-keys, ⌫ and
    /// other keys with no config name).
    static func binding(characters: String, modifiers: NSEvent.ModifierFlags) -> KeyBinding? {
        var key = characters
        var modifiers = modifiers
        switch key {
        case "\u{3}": key = "\r" // keypad Enter
        case "\u{19}": key = "\t"; modifiers.insert(.shift) // ⇧⇥ arrives as backtab
        default: break
        }
        guard key.count == 1, let scalar = key.unicodeScalars.first, key.unicodeScalars.count == 1 else { return nil }
        let arrows = [Key.left, Key.right, Key.up, Key.down]
        if (0xF700...0xF8FF).contains(scalar.value), !arrows.contains(key) { return nil }
        if scalar.properties.generalCategory == .control, !["\r", "\t", "\u{1b}"].contains(key) { return nil }
        // Caps Lock can make a letter uppercase without ⇧, which would read as ⇧ here.
        if !modifiers.contains(.shift), key.first?.isLetter == true { key = key.lowercased() }
        let binding = KeyBinding(key, modifiers)
        guard (try? KeyBinding(parsing: binding.config)) == binding else { return nil }
        return binding
    }
}
