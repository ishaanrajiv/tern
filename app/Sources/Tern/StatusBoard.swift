import SwiftUI

/// What the sidebar shows: the folders, or the Status Board in their place.
@Observable
final class SidebarMode {
    var board = false
}

/// A tab on the Status Board, with the folder it's in.
struct BoardEntry: Identifiable, Equatable {
    let tab: Tab
    let folder: String
    var id: String { tab.id }
}

/// One of the board's groups: every tab in one state, in sidebar order.
struct BoardGroup: Identifiable, Equatable {
    let status: SessionStatus
    let entries: [BoardEntry]
    var id: Int { status.rawValue }
}

extension Workspace {
    /// The states the board lists, most urgent first. Idle, dormant and starting tabs want nothing.
    static let boardStatuses: [SessionStatus] = [.needsYou, .failed, .working, .doneUnread]

    /// Every tab that wants attention, grouped by state in urgency order, each group in sidebar
    /// order. Empty groups are left out. Muted tabs are listed: muting stops notifications, not
    /// the tab's state. Working means an agent or a program that reports its status, as in the
    /// header: a dev server printing logs isn't news.
    func boardGroups(now: Date = Date()) -> [BoardGroup] {
        var buckets: [SessionStatus: [BoardEntry]] = [:]
        for project in orderedProjects {
            for tab in project.tabs {
                let status = status(for: tab, now: now)
                guard Self.boardStatuses.contains(status) else { continue }
                if status == .working, !tab.root.panes.contains(where: { pane in
                    self.status(pane: pane, now: now) == .working && (sessions[pane]?.agentState != nil || agent(pane: pane) != nil)
                }) { continue }
                buckets[status, default: []].append(BoardEntry(tab: tab, folder: project.name))
            }
        }
        return Self.boardStatuses.compactMap { status in
            buckets[status].map { BoardGroup(status: status, entries: $0) }
        }
    }

    /// How long a tab has been in the state it shows: since an agent's or program's last report,
    /// otherwise since its last output (a bell, a finished command).
    func attentionSince(_ tab: Tab) -> Date? {
        // From the pane that gives the tab its status, so activity elsewhere doesn't reset it.
        if let urgent = urgentSession(tab) {
            // ternd sends 0 for a pane that never reported.
            let ms = urgent.agentState != nil ? (urgent.agentStateMs ?? 0) : 0
            return Date(timeIntervalSince1970: Double(ms > 0 ? ms : urgent.lastOutputMs) / 1000)
        }
        return stateSince(tab) ?? lastActivity(tab)
    }
}

/// An overview of every tab that wants attention across the window's folders, in place of the
/// folder list. Clicking a card shows its tab; the board stays open.
struct StatusBoard: View {
    let workspace: Workspace
    let now: Date
    let layout: HeaderLayout
    let close: () -> Void

    var body: some View {
        let groups = workspace.boardGroups(now: now)
        VStack(alignment: .leading, spacing: 0) {
            BoardHeading(close: close)
                .padding(.horizontal, 8)
                .padding(.top, layout.titlebarHeight + 6)
            if groups.isEmpty {
                VStack(spacing: 4) {
                    Text("Nothing needs you")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("Agents and programs that report their status appear here.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(groups) { group in
                            BoardSection(workspace: workspace, group: group, now: now)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 10)
                    .padding(.bottom, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.never)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// "Status Board", with the way back to the folders.
private struct BoardHeading: View {
    let close: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 7) {
            Text("Status Board")
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
            Spacer(minLength: 4)
            Button(action: close) {
                Image(systemName: "folder")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .background(hovering ? Palette.selection : .clear, in: RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .shortcutHelp("Show Folders", "view.statusBoard")
            .accessibilityLabel("Show Folders")
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .frame(height: 30)
    }
}

/// A group's heading and count, then its cards.
private struct BoardSection: View {
    let workspace: Workspace
    let group: BoardGroup
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(group.status.label)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("\(group.entries.count)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(group.status == .needsYou ? AnyShapeStyle(Palette.amberText) : AnyShapeStyle(.tertiary))
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 2)
            .accessibilityElement(children: .combine)
            ForEach(group.entries) { entry in
                BoardCard(workspace: workspace, entry: entry, status: group.status, now: now)
            }
        }
    }
}

/// One tab: its glyph, title and age, the folder it's in, and what it's waiting for.
private struct BoardCard: View {
    let workspace: Workspace
    let entry: BoardEntry
    let status: SessionStatus
    let now: Date
    @AppStorage(Prefs.workingIndicator, store: Prefs.defaults) private var indicator = WorkingIndicator.trailing
    @State private var hovering = false

    var body: some View {
        let tab = entry.tab
        let selected = tab.id == workspace.selectedTabID
        let ink = selected ? Palette.onLit : Palette.text
        let ink2 = selected ? Palette.onLit.opacity(Ink.mid) : Palette.text2
        let amber = selected ? Palette.onLitAmber : Palette.amberText
        let blocked = status == .needsYou || status == .failed
        let message = blocked ? workspace.agentMessage(tab) : nil
        let kind = blockKindLabel(workspace.urgentSession(tab, now: now)?.agentKind)
        let age = relativeAge(workspace.attentionSince(tab), now: now)
        HStack(alignment: .top, spacing: 8) {
            StatusIcon(status: status, agent: workspace.agent(for: tab), program: workspace.program(for: tab),
                       turning: indicator == .turning)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(workspace.title(for: tab))
                        .font(.system(size: 13, weight: status == .working ? .regular : .semibold))
                        .foregroundStyle(workspace.hasPlaceholderTitle(tab) ? ink2 : ink)
                        .lineLimit(1)
                        .layoutPriority(1)
                    if tab.muted {
                        Image(systemName: "bell.slash")
                            .font(.system(size: 9))
                            .foregroundStyle(.tertiary)
                            .help("Muted")
                            .accessibilityLabel("Muted")
                    }
                    Spacer(minLength: 4)
                    Text(age)
                        .font(.system(size: 11, weight: status == .needsYou ? .semibold : .regular).monospacedDigit())
                        .foregroundStyle(status == .needsYou ? amber : ink2)
                }
                .frame(height: 16)
                Text(entry.folder)
                    .font(.system(size: 11.5))
                    .foregroundStyle(ink2)
                    .lineLimit(1)
                if let message {
                    Text([kind, message].compactMap { $0 }.joined(separator: ": "))
                        .font(.system(size: 11.5))
                        .foregroundStyle(ink2)
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.onLit, selected)
        .foregroundStyle(selected ? AnyShapeStyle(Palette.onLit) : AnyShapeStyle(Palette.text),
                         selected ? AnyShapeStyle(Palette.onLit.opacity(Ink.mid)) : AnyShapeStyle(Palette.text2),
                         selected ? AnyShapeStyle(Palette.onLit.opacity(Ink.faint)) : AnyShapeStyle(Palette.text3))
        .background {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            ZStack {
                shape.fill(selected ? Palette.lit : hovering ? Palette.selection : Palette.hover)
                if status == .needsYou, !selected { shape.fill(Palette.amber.opacity(0.1)) }
            }
        }
        .overlay(alignment: .leading) {
            // As in the sidebar, needs you also marks the edge.
            if status == .needsYou {
                RoundedRectangle(cornerRadius: 1.5).fill(selected ? Palette.onLitAmber : Palette.amber)
                    .frame(width: 3, height: 16).padding(.leading, 3).padding(.top, 7)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { workspace.select(tab.id) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .help(entry.folder + " › " + workspace.title(for: tab))
    }
}
