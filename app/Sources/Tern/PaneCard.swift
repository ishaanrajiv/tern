import AppKit
import SwiftUI

/// One split pane: a rounded card with a header line over the terminal, and a veil that
/// dims it while another pane has focus.
final class PaneCard: NSView {
    let terminal: TerminalView
    private let header: NSHostingView<PaneHeader>
    private let veil = DimView()
    /// Where layout last put the card. An animation already heading there is left to finish.
    var target: CGRect?

    static let headerHeight: CGFloat = 28
    static let radius: CGFloat = 10

    init(terminal: TerminalView, header: PaneHeader) {
        self.terminal = terminal
        self.header = NSHostingView(rootView: header)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Self.radius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        // The contents are placed at their final size once, so an animated frame only moves the
        // clip: the terminal (and the PTY behind it) resizes once, not every frame.
        autoresizesSubviews = false
        addSubview(self.header)
        addSubview(terminal)
        addSubview(veil)
        veil.alphaValue = 0
        recolor()
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override var isFlipped: Bool { true }

    func recolor() {
        let theme = ThemeStore.shared.theme
        layer?.backgroundColor = theme.terminal.cgColor
        layer?.borderColor = theme.border.cgColor
        veil.recolor()
    }

    func place(size: CGSize) {
        let h = Self.headerHeight
        header.frame = CGRect(x: 0, y: 0, width: size.width, height: h)
        // Inside the 1px outline on three sides; the header already clears the top.
        terminal.frame = CGRect(x: 1, y: h, width: max(0, size.width - 2), height: max(0, size.height - h - 1))
        veil.frame = CGRect(origin: .zero, size: size)
    }

    func setDimmed(_ dimmed: Bool, animated: Bool) {
        let alpha: CGFloat = dimmed ? 1 : 0
        guard veil.alphaValue != alpha else { return }
        if animated {
            Motion.animate(0.16) { veil.animator().alphaValue = alpha }
        } else {
            veil.alphaValue = alpha
        }
    }
}

/// Veil over an unfocused pane, in the terminal's own background colour so it fades the text
/// on dark and light themes alike.
private final class DimView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        recolor()
    }

    func recolor() {
        layer?.backgroundColor = ThemeStore.shared.theme.terminal.withAlphaComponent(0.45).cgColor
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    // Clicks go through to the terminal underneath, which focuses it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The line at the top of a pane: its status glyph, what runs there and where, and split and
/// close (dimmed while the pane has focus, full on hover).
struct PaneHeader: View {
    let workspace: Workspace
    let pane: String
    let split: (SplitAxis) -> Void
    let close: () -> Void
    @AppStorage(Prefs.workingIndicator, store: Prefs.defaults) private var indicator = WorkingIndicator.trailing
    @State private var hovering = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let s = workspace.sessions[pane]
            let focused = workspace.selectedTab?.focusedPane == pane
            let status = workspace.status(pane: pane, now: context.date)
            let agent = workspace.agent(pane: pane)
            HStack(spacing: 7) {
                StatusIcon(status: status, agent: agent, program: workspace.program(pane: pane), turning: indicator == .turning)
                Text(name(s, agent: agent))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(focused ? .primary : .secondary)
                    .lineLimit(1)
                    .layoutPriority(1)
                if let opener = workspace.opener(pane: pane) {
                    // Opened from the CLI by an agent, which may be in another pane.
                    Text("by " + agentName(opener))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .help("\(agentName(opener)) opened this pane")
                }
                if let place = place(s) {
                    // The middle goes first, keeping where it starts and the folder it ends in.
                    Text(place)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 4)
                // Quiet while the pane merely has focus, full under the pointer.
                let chrome = hovering ? 1 : focused ? 0.45 : 0
                if chrome > 0 {
                    HStack(spacing: 2) {
                        PaneButton(symbol: "rectangle.split.2x1", help: ShortcutRegistry.hint("Split Right", "pane.splitRight")) { split(.horizontal) }
                        PaneButton(symbol: "rectangle.split.1x2", help: ShortcutRegistry.hint("Split Down", "pane.splitDown")) { split(.vertical) }
                        PaneButton(symbol: "xmark", help: ShortcutRegistry.hint("Close Pane", "pane.close")) { close() }
                    }
                    .opacity(chrome)
                    .transition(.opacity)
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 5)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { workspace.focus(pane: pane) }
            .animation(.easeOut(duration: 0.16), value: hovering ? 2 : focused ? 1 : 0)
        }
        .onHover { hovering = $0 }
        .themedText()
    }

    private func name(_ s: SessionInfo?, agent: String?) -> String {
        let panes = workspace.allTabs.first { $0.root.panes.contains(pane) }?.root.panes.count ?? 1
        return PaneLabel.title(given: workspace.name(pane: pane), panes: panes, agent: agent, session: s)
    }

    /// Where the pane is, unless that's its folder's root, which the breadcrumb already says.
    private func place(_ s: SessionInfo?) -> String? {
        if let remote = workspace.remote(for: pane) { return remote.host + ":" + remote.directory }
        guard let s, let cwd = s.cwd, !workspace.isAtRoot(pane: pane) else { return nil }
        guard let host = s.host else { return PaneLabel.place(cwd, home: NSHomeDirectory()) }
        return host + ":" + PaneLabel.place(cwd, home: Device.home(host))
    }
}

/// The words a pane's header shows, apart from the view so tests can read them.
enum PaneLabel {
    /// A name given to a pane (`tern tab --name`) tells splits apart. A tab's only pane leaves
    /// that name to the sidebar and breadcrumb and says what runs: "Claude Code", "npm run dev", "zsh".
    static func title(given: String?, panes: Int, agent: String?, session s: SessionInfo?) -> String {
        if panes > 1, let given, !given.isEmpty { return given }
        if let agent { return agentName(agent) }
        guard let s else { return "Starting…" }
        if !Workspace.shells.contains(s.process), let command = s.command, !command.isEmpty { return command }
        return s.process
    }

    /// A path as the header shows it: home as `~`, and macOS's `/private/tmp` and `/private/var`
    /// as the `/tmp` and `/var` people type.
    nonisolated static func place(_ path: String, home: String?) -> String {
        var p = path
        if let home, home != "/" {
            if p == home { return "~" }
            if p.hasPrefix(home + "/") { p = "~" + p.dropFirst(home.count) }
        }
        for real in ["/private/tmp", "/private/var"] where p == real || p.hasPrefix(real + "/") {
            return String(p.dropFirst("/private".count))
        }
        return p
    }
}

private struct PaneButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(hovering ? .primary : .secondary)
                .frame(width: 22, height: 20)
                .background(hovering ? Palette.hover : .clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}
