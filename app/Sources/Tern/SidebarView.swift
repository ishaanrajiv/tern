import SwiftUI

struct SidebarActions {
    var newTab: (String) -> Void
    var newWorktreeTab: (String) -> Void
    var closeFolder: (String) -> Void
    var setUpHooks: () -> Void
    var rename: (String) -> Void
    var close: (String) -> Void
    /// Back from the Status Board to the folders.
    var closeBoard: () -> Void = {}
}

/// Number badges shown while ⌘ (folders) or ⌃⌘ (tabs) is held.
@Observable
final class ShortcutHints {
    enum Kind { case folders, tabs }
    var kind: Kind?
}

/// A header per folder, its tabs under it: status (the agent's logo for an agent), name, and
/// the age of what wants you. Or, with the Status Board on, every tab that wants attention.
struct SidebarView: View {
    @Bindable var workspace: Workspace
    let hooks: AgentHooks
    let usage: AgentUsage
    let updates: UpdateCenter
    let hints: ShortcutHints
    let layout: HeaderLayout
    let mode: SidebarMode
    let actions: SidebarActions
    @AppStorage(Prefs.hooksPromptDismissed, store: Prefs.defaults) private var hooksPromptDismissed = false
    // Read so a change in Settings re-sorts the sidebar.
    @AppStorage(Prefs.folderOrder, store: Prefs.defaults) private var folderOrder = FolderOrder.manual.rawValue

    var body: some View {
        // Status depends on how long a session has been quiet, so re-evaluate every second.
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let manual = folderOrder == FolderOrder.manual.rawValue
            Group {
                if mode.board {
                    StatusBoard(workspace: workspace, now: context.date, layout: layout, close: actions.closeBoard)
                        .transition(.opacity)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 22) {
                            let current = workspace.currentProject?.path
                            ForEach(Array(workspace.orderedProjects.enumerated()), id: \.element.id) { index, project in
                                FolderSection(workspace: workspace, project: project, now: context.date,
                                              reorderable: manual, actions: actions,
                                              folderHint: hints.kind == .folders && index < 9 ? index + 1 : nil,
                                              tabHints: hints.kind == .tabs && project.path == current)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.top, layout.titlebarHeight + 6)
                        .padding(.bottom, 16)
                        // Full width even with no folders, or the sidebar shrinks to its padding.
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .scrollIndicators(.never)
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Clear the titlebar with padding, not the safe area: with the safe-area inset, rows
            // were drawn a titlebar lower than where clicks and hovers landed.
            .ignoresSafeArea(.container, edges: .top)
            // One dark surface with the terminal, as in harp, instead of the system's grey material.
            .background(Palette.sidebar.ignoresSafeArea())
            .themedText()
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    if hooks.anyMissing && !hooksPromptDismissed {
                        HooksPrompt(setUp: actions.setUpHooks, dismiss: { hooksPromptDismissed = true })
                    }
                    UpdateCard(center: updates)
                    UsageFooter(usage: usage, now: context.date)
                }
                .themedText()
            }
        }
    }
}

/// Without hooks tern guesses agent state from output; this offers the real thing once.
private struct HooksPrompt: View {
    let setUp: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "sparkles").foregroundStyle(Palette.amber)
            VStack(alignment: .leading, spacing: 4) {
                Text("See when Claude Code or Codex needs you")
                    .font(.system(size: 11, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button("Set Up…", action: setUp)
                    Button("Not Now", action: dismiss).foregroundStyle(.secondary)
                }
                .buttonStyle(.link)
                .font(.system(size: 11))
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(Palette.hover, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(8)
    }
}

private struct FolderSection: View {
    let workspace: Workspace
    let project: Project
    let now: Date
    let reorderable: Bool
    let actions: SidebarActions
    let folderHint: Int?
    let tabHints: Bool
    @State private var dropTarget = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            FolderHeader(workspace: workspace, project: project, now: now, actions: actions, hint: folderHint)
                .overlay(alignment: .top) {
                    // Where a dragged folder will land.
                    if dropTarget {
                        Rectangle().fill(Palette.amber).frame(height: 2).offset(y: -12)
                    }
                }
                .draggable(project.path) {
                    Text(project.name).font(.system(size: 13, weight: .semibold)).padding(6)
                }
                .dropDestination(for: String.self) { paths, _ in
                    guard let path = paths.first else { return false }
                    if path.hasPrefix("tern-tab:") {
                        workspace.moveTab(String(path.dropFirst(9)), to: project.path)
                        return true
                    }
                    guard reorderable else { return false }
                    workspace.moveProject(path, before: project.path)
                    return true
                } isTargeted: { dropTarget = reorderable && $0 }
            if !project.collapsed {
                ForEach(Array(project.tabs.enumerated()), id: \.element.id) { index, tab in
                    TabRow(workspace: workspace, tab: tab, now: now, actions: actions,
                           hint: tabHints && index < 9 ? ShortcutRegistry.label("tab.select.\(index + 1)") : nil)
                        .draggable("tern-tab:" + tab.id)
                        .dropDestination(for: String.self) { items, _ in
                            guard let item = items.first, item.hasPrefix("tern-tab:") else { return false }
                            workspace.moveTab(String(item.dropFirst(9)), to: project.path, before: tab.id)
                            return true
                        }
                        .contextMenu {
                            Button("Rename…") { actions.rename(tab.id) }
                            Button("Mark as Unread") { workspace.markUnread(tab.id) }
                            Button(tab.muted ? "Unmute Tab" : "Mute Tab") { workspace.setMuted(tab.id, !tab.muted) }
                            Menu("Move to Folder") {
                                // Only folders on the same machine: the tab's sessions stay where they run.
                                ForEach(workspace.projects.filter { $0.host == project.host }) { folder in
                                    Button(folder.name) { workspace.moveTab(tab.id, to: folder.path) }
                                }
                            }
                            Button("Close Tab") { actions.close(tab.id) }
                        }
                }
            }
        }
    }
}

private struct FolderHeader: View {
    let workspace: Workspace
    let project: Project
    let now: Date
    let actions: SidebarActions
    let hint: Int?
    @AppStorage(Prefs.workingIndicator, store: Prefs.defaults) private var indicator = WorkingIndicator.trailing
    @State private var hovering = false

    var body: some View {
        let statuses = project.tabs.map { workspace.status(for: $0, now: now) }
        let waiting = statuses.filter { $0 == .needsYou }.count
        let host = project.host
        // A device's folder can't be read from here; its sessions say which branch they're on.
        let branch = host == nil ? Worktree.headBranch(at: project.path)
            : project.tabs.lazy.compactMap { workspace.sessions[$0.focusedPane]?.branch }.first
        let place = branch ?? project.location.shortPath
        HStack(spacing: 7) {
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(project.collapsed ? 0 : 90))
                .frame(width: 10)
            Text(project.name)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .layoutPriority(1)
            if let host { DeviceChip(host: host) }
            Text(project.collapsed ? "\(place) · \(project.tabs.count) tab\(project.tabs.count == 1 ? "" : "s")" : place)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)
            Spacer(minLength: 4)
            // What's inside, at a glance: the most urgent tab, as its row shows it.
            if project.collapsed, let worst = zip(project.tabs, statuses).min(by: { $0.1 < $1.1 }) {
                if indicator == .trailing, worst.1 == .working || worst.1 == .starting {
                    Spinner(color: worst.1 == .working ? Palette.working : Palette.ring)
                        .frame(width: 12, height: 12)
                } else {
                    StatusIcon(status: worst.1, agent: workspace.agent(for: worst.0), program: workspace.program(for: worst.0),
                               turning: indicator == .turning)
                }
            }
            if waiting > 0 {
                Text("\(waiting)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Palette.amberText)
                    .help("\(waiting) need\(waiting == 1 ? "s" : "") you")
            }
            if let hint {
                KeyBadge(text: ShortcutRegistry.label("folder.select.\(hint)"))
            } else if hovering {
                Button { actions.newTab(project.path) } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 22, height: 22)
                        .background(Palette.selection, in: RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .shortcutHelp("New Tab in \(project.name)", "tab.new")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 30)
        .background(hovering ? Palette.hover : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { workspace.setCollapsed(project.path, !project.collapsed) }
        .help(project.location.label)
        .contextMenu {
            Button("New Tab") { actions.newTab(project.path) }
            if let host {
                let status = DeviceCenter.shared.statuses[host]
                Divider()
                if status?.needsSignIn == true {
                    Button("Sign In to \(host)…") { workspace.run(DeviceCenter.shared.signInCommand(host), in: NSHomeDirectory()) }
                }
                Button("Reconnect to \(host)") { DeviceCenter.shared.reconnect(host) }
            } else {
                Button("New Tab in Worktree") { actions.newWorktreeTab(project.path) }
                Divider()
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: project.path)]) }
            }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(project.path, forType: .string)
            }
            Divider()
            Button("Close Folder") { actions.closeFolder(project.path) }
        }
    }
}

private struct TabRow: View {
    let workspace: Workspace
    let tab: Tab
    let now: Date
    let actions: SidebarActions
    let hint: String?
    @AppStorage(Prefs.workingIndicator, store: Prefs.defaults) private var indicator = WorkingIndicator.trailing
    @State private var hovering = false

    var body: some View {
        let status = workspace.status(for: tab, now: now)
        // The selected tab is lit, and everything in it takes the ink that reads on the lit fill.
        let selected = tab.id == workspace.selectedTabID
        let amber = selected ? Palette.onLitAmber : Palette.amberText
        let working = selected ? Palette.onLit.opacity(Ink.mid) : Palette.working
        let ink = selected ? Palette.onLit : Palette.text
        let ink2 = selected ? Palette.onLit.opacity(Ink.mid) : Palette.text2
        // Weight is for what wants you; selection shows in the background alone.
        let emphasized = status == .needsYou || status == .failed || status == .doneUnread
        let busy = status == .working || status == .starting
        let progress = busy ? workspace.urgentSession(tab, now: now)?.agentProgress : nil
        HStack(spacing: 8) {
            StatusIcon(status: status, agent: workspace.agent(for: tab), program: workspace.program(for: tab),
                       turning: indicator == .turning)
            let title = workspace.title(for: tab)
            if workspace.renamingTabID == tab.id {
                RenameField(initial: tab.name ?? title) { workspace.finishRename(tab.id, name: $0) }
            } else {
                Text(title)
                    .font(.system(size: 13, weight: emphasized ? .semibold : .regular))
                    .foregroundStyle(status == .dormant || status == .starting || workspace.hasPlaceholderTitle(tab) ? ink2 : ink)
                    .lineLimit(1)
                    // Short names never truncate; long ones give way last.
                    .fixedSize(horizontal: title.count <= 14, vertical: false)
                    .layoutPriority(1)
            }
            if let worktree = tab.worktree {
                Chip(text: (worktree as NSString).lastPathComponent)
                    .help("Worktree \(abbreviateHome(worktree))")
            }
            if let stray = workspace.strayCwd(tab), stray != title {
                Text(stray)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            if tab.root.panes.count > 1 {
                Image(systemName: "rectangle.split.2x1")
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                    .help("\(tab.root.panes.count) panes")
            }
            if tab.muted {
                Image(systemName: "bell.slash")
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                    .help("Muted: no notifications")
                    .accessibilityLabel("Muted")
            }
            Spacer(minLength: 4)
            if let hint {
                KeyBadge(text: hint)
            } else if hovering {
                Button { actions.close(tab.id) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .background(selected ? Palette.onLit.opacity(0.1) : Palette.selection,
                                    in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
                .buttonStyle(.plain)
                .frame(minWidth: 22, alignment: .trailing)
                .shortcutHelp("Close Tab", "tab.close")
            } else if let progress {
                ProgressRing(progress: progress, color: working)
                    .frame(width: 12, height: 12)
                    .frame(minWidth: 22, alignment: .trailing)
                    .help("\(status.label) · \(progress)%")
            } else if indicator == .trailing, busy {
                Spinner(color: status == .working ? working : selected ? Palette.onLit.opacity(Ink.faint) : Palette.ring)
                    .frame(width: 12, height: 12)
                    .frame(minWidth: 22, alignment: .trailing)
                    .help(status.label)
            } else if emphasized {
                // The age only when it tells you something: how long it has waited, failed or sat unread.
                Text(relativeAge(workspace.attentionSince(tab), now: now))
                    .font(.system(size: 11, weight: status == .needsYou ? .semibold : .regular).monospacedDigit())
                    .foregroundStyle(status == .needsYou ? amber : ink2)
                    .frame(minWidth: 22, alignment: .trailing)
            }
        }
        .padding(.leading, 24)
        .padding(.trailing, 8)
        .frame(height: 28)
        .environment(\.onLit, selected)
        .foregroundStyle(selected ? AnyShapeStyle(Palette.onLit) : AnyShapeStyle(Palette.text),
                         selected ? AnyShapeStyle(Palette.onLit.opacity(Ink.mid)) : AnyShapeStyle(Palette.text2),
                         selected ? AnyShapeStyle(Palette.onLit.opacity(Ink.faint)) : AnyShapeStyle(Palette.text3))
        .background {
            let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
            ZStack {
                shape.fill(selected ? Palette.lit : hovering ? Palette.hover : .clear)
                if status == .needsYou, !selected { shape.fill(Palette.amber.opacity(0.1)) }
            }
        }
        .overlay(alignment: .leading) {
            // Needs you is the one state that also marks the row's edge.
            if status == .needsYou {
                RoundedRectangle(cornerRadius: 1.5).fill(selected ? Palette.onLitAmber : Palette.amber)
                    .frame(width: 3, height: 16).padding(.leading, 8)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        // The first click selects at once; the second of a double-click renames.
        .onTapGesture(count: 2) { actions.rename(tab.id) }
        .simultaneousGesture(TapGesture().onEnded { workspace.select(tab.id) })
        .help(helpText)
    }

    private var helpText: String {
        let s = workspace.sessions[tab.focusedPane]
        let facts = [s?.process, s?.place, s?.branch].compactMap { $0 }.joined(separator: " · ")
        return [workspace.agentMessage(tab), facts].compactMap { $0 }.joined(separator: "\n")
    }
}

/// A tab's name being edited in place: ↩ saves, Esc cancels, clicking elsewhere saves.
/// Saving it empty names the tab after what runs in it again.
private struct RenameField: View {
    let finish: (String?) -> Void
    @State private var text: String
    @State private var done = false
    @FocusState private var focused: Bool

    init(initial: String, finish: @escaping (String?) -> Void) {
        self.finish = finish
        _text = State(initialValue: initial)
    }

    var body: some View {
        TextField("Name after what's running", text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 4)
            .frame(height: 22)
            .foregroundStyle(Palette.text)
            .background(Palette.sidebar, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Palette.amber, lineWidth: 1))
            .focused($focused)
            .onSubmit { end(text) }
            .onExitCommand { end(nil) }
            .onChange(of: focused) { _, now in if !now { end(text) } }
            // Wait a turn: the click that started this may still be handing focus to the terminal.
            .onAppear { DispatchQueue.main.async { focused = true } }
    }

    private func end(_ name: String?) {
        guard !done else { return }
        done = true
        finish(name)
    }
}

/// A shortcut shown while its modifier is held.
private struct KeyBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .foregroundStyle(.primary)
            .padding(.horizontal, 5)
            .frame(height: 18)
            .background(Palette.chip, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Palette.border))
            .fixedSize()
    }
}

/// Session state as one glyph. Its shape says who: the agent's mark on a rounded tile, a small
/// rounded square for another program that reports its own status (OSC 7501), or the logo's
/// cursor for a shell. Colour says what: amber when it needs you, critical red when it failed,
/// the working ink while it works, and the mark's ink ladder for the rest: full when done and
/// unread, faint when idle, fainter when dormant. Inside the lit (selected) row it takes the
/// lit fill's inks.
struct StatusIcon: View {
    let status: SessionStatus
    var agent: String?
    /// The program that reported its status, shown when no agent runs.
    var program: String?
    /// Turn while working; otherwise the glyph holds still and a Spinner shows elsewhere.
    var turning = false
    @Environment(\.onLit) private var onLit

    var body: some View {
        let ownStatus = program != nil && agent == nil
        Group {
            if let agent, status != .starting {
                AgentGlyph(agent: agent, color: color, turning: turning && status == .working)
                    .frame(width: 11, height: 11)
                    .frame(width: 16, height: 16)
                    .background(onLit ? Palette.onLit.opacity(0.1) : Palette.chip,
                                in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
            } else {
                let mark = ownStatus ? AnyShape(RoundedRectangle(cornerRadius: 2, style: .continuous)) : AnyShape(CursorPill())
                let size = ownStatus ? CGSize(width: 8, height: 8) : CGSize(width: 10, height: 6)
                switch status {
                case .working, .starting:
                    if turning {
                        Spinner(color: color).frame(width: 12, height: 12)
                    } else {
                        mark.stroke(color, lineWidth: 1.25).frame(width: size.width - 1, height: size.height - 1)
                    }
                case .needsYou, .failed, .doneUnread, .idle, .dormant:
                    mark.fill(color).frame(width: size.width, height: size.height)
                }
            }
        }
        .frame(width: 16, height: 16)
        .help((agent.map(agentName) ?? program).map { "\($0) · \(status.label)" } ?? status.label)
    }

    private var color: Color {
        let ink = onLit ? Palette.onLit : Palette.lit
        switch status {
        case .needsYou: return onLit ? Palette.onLitAmber : Palette.amber
        case .failed: return onLit ? Palette.onLitFailed : Palette.failed
        case .working: return onLit ? Palette.onLit.opacity(Ink.mid) : Palette.working
        case .doneUnread: return ink
        case .starting, .idle: return ink.opacity(Ink.faint)
        case .dormant: return ink.opacity(Ink.faintest)
        }
    }
}

/// A ring filled to the percentage a program reported, in place of a Spinner.
struct ProgressRing: View {
    let progress: Int
    let color: Color
    @Environment(\.onLit) private var onLit

    var body: some View {
        ZStack {
            Circle().stroke(onLit ? Palette.onLit.opacity(0.15) : Palette.border, lineWidth: 1.5)
            Circle().trim(from: 0, to: CGFloat(min(max(progress, 0), 100)) / 100)
                .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .padding(0.75)
        .animation(Motion.animation(), value: progress)
    }
}

/// A turning arc on a faint ring, filling its frame.
struct Spinner: View {
    let color: Color
    @State private var turning = false
    @Environment(\.onLit) private var onLit

    var body: some View {
        ZStack {
            Circle().stroke(onLit ? Palette.onLit.opacity(0.15) : Palette.border, lineWidth: 1.5)
            Circle().trim(from: 0, to: 0.28)
                .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .rotationEffect(.degrees(turning ? 360 : 0))
                .animation(.linear(duration: 1).repeatForever(autoreverses: false), value: turning)
        }
        .padding(0.75)
        .onAppear { turning = true }
    }
}

/// The device a folder is on, with how its connection is doing: no dot while connected,
/// a ring while connecting, amber when it needs you, red when it can't connect.
struct DeviceChip: View {
    let host: String

    var body: some View {
        let status = DeviceCenter.shared.statuses[host] ?? .stopped
        HStack(spacing: 4) {
            if !status.connected {
                CursorPill()
                    .fill(status.needsSignIn || status.state == "incompatible" ? Palette.amber : status.failed ? Palette.failed : Palette.ring)
                    .frame(width: 8, height: 5)
            }
            Text(host)
        }
        .font(.system(size: 10.5))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 5)
        .padding(.vertical, 1)
        .background(Palette.chip, in: RoundedRectangle(cornerRadius: 4))
        .fixedSize()
        .help("\(host): \(status.summary)")
    }
}

nonisolated func abbreviateHome(_ path: String) -> String {
    let home = NSHomeDirectory()
    if path == home { return "~" }
    if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
    return path
}
