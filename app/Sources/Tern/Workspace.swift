import CoreGraphics
import Foundation
import Observation

enum SplitAxis: String, Codable {
    /// Panes side by side (split right).
    case horizontal
    /// Panes stacked (split down).
    case vertical
}

/// A tab's pane layout. Each leaf is a ternd session id.
indirect enum SplitNode: Codable, Equatable {
    case pane(String)
    case split(SplitAxis, ratio: Double, SplitNode, SplitNode)

    var panes: [String] {
        switch self {
        case .pane(let id): [id]
        case .split(_, _, let a, let b): a.panes + b.panes
        }
    }

    func replacing(_ id: String, with node: SplitNode) -> SplitNode {
        switch self {
        case .pane(let p): p == id ? node : self
        case .split(let axis, let ratio, let a, let b):
            .split(axis, ratio: ratio, a.replacing(id, with: node), b.replacing(id, with: node))
        }
    }

    /// The tree without `id`, or nil if nothing is left.
    func removing(_ id: String) -> SplitNode? {
        switch self {
        case .pane(let p): return p == id ? nil : self
        case .split(let axis, let ratio, let a, let b):
            let a2 = a.removing(id), b2 = b.removing(id)
            switch (a2, b2) {
            case let (a2?, b2?): return .split(axis, ratio: ratio, a2, b2)
            case let (a2?, nil): return a2
            case let (nil, b2?): return b2
            case (nil, nil): return nil
            }
        }
    }

    /// Who takes focus when `id` closes: the pane before it, as Ghostty does, so closing the
    /// newest split returns to the one it came from. The first pane hands over to the next.
    func focusAfterRemoving(_ id: String) -> String? {
        let all = panes
        guard let i = all.firstIndex(of: id), all.count > 1 else { return nil }
        return all[i > 0 ? i - 1 : 1]
    }

    func mapPanes(_ transform: (String) -> String) -> SplitNode {
        switch self {
        case .pane(let id): return .pane(transform(id))
        case .split(let axis, let ratio, let a, let b):
            return .split(axis, ratio: ratio, a.mapPanes(transform), b.mapPanes(transform))
        }
    }

    func equalized() -> SplitNode {
        switch self {
        case .pane: return self
        case .split(let axis, _, let a, let b):
            return .split(axis, ratio: 0.5, a.equalized(), b.equalized())
        }
    }

    /// Resize the nearest divider on this axis, growing or shrinking the focused pane.
    func resizing(_ pane: String, axis wanted: SplitAxis, delta: Double) -> SplitNode? {
        guard case .split(let axis, let ratio, let a, let b) = self else { return nil }
        let first = a.panes.contains(pane)
        guard first || b.panes.contains(pane) else { return nil }
        if let child = (first ? a : b).resizing(pane, axis: wanted, delta: delta) {
            return .split(axis, ratio: ratio, first ? child : a, first ? b : child)
        }
        guard axis == wanted else { return nil }
        return .split(axis, ratio: min(0.9, max(0.1, ratio + (first ? delta : -delta))), a, b)
    }

    /// Frames of every pane inside `rect`.
    func frames(in rect: CGRect) -> [(String, CGRect)] {
        switch self {
        case .pane(let id): return [(id, rect)]
        case .split(let axis, let ratio, let a, let b):
            let (ra, rb) = Self.divide(rect, axis: axis, ratio: ratio)
            return a.frames(in: ra) + b.frames(in: rb)
        }
    }

    static func divide(_ rect: CGRect, axis: SplitAxis, ratio: Double) -> (CGRect, CGRect) {
        switch axis {
        case .horizontal:
            let w = (rect.width * ratio).rounded()
            return (CGRect(x: rect.minX, y: rect.minY, width: w, height: rect.height),
                    CGRect(x: rect.minX + w, y: rect.minY, width: rect.width - w, height: rect.height))
        case .vertical:
            // AppKit's y axis points up: the first pane goes on top.
            let h = (rect.height * ratio).rounded()
            return (CGRect(x: rect.minX, y: rect.maxY - h, width: rect.width, height: h),
                    CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height - h))
        }
    }
}

struct Tab: Codable, Identifiable, Equatable {
    var id: String
    /// Set by the user with Rename; otherwise the title is derived from the session.
    var name: String?
    var root: SplitNode
    var focusedPane: String
    var zoomed = false
    /// The worktree tern made for this tab, offered for removal when the tab closes.
    var worktree: String?
    /// The lowest number free in its folder when it opened, kept for life: "Shell 3" while
    /// another tab there is unnamed too.
    var number: Int?
    /// Muted with Mute Tab: it still shows its state in the sidebar, but posts no notifications,
    /// doesn't bounce the Dock and isn't counted in the Dock badge.
    var muted = false
}

/// A folder header in the sidebar. Its tabs start in the folder; it goes away with its last tab.
struct Project: Codable, Identifiable, Equatable {
    var id: String { path }
    var path: String
    var tabs: [Tab]
    var collapsed = false
    /// The tab last selected here, which ⌘1–9 and reopening the folder return to.
    var lastTab: String?

    var name: String { location.name }

    /// Where the folder is: on this Mac, or on a device (`host:/path`).
    var location: FolderLocation { FolderLocation(path) }
    /// The device the folder is on; nil on this Mac.
    var host: String? { location.host }

    /// The lowest tab number not in use here.
    var freeNumber: Int {
        let used = Set(tabs.compactMap(\.number))
        return (1...).first { !used.contains($0) }!
    }

    /// Numbers tabs saved before tabs had them.
    mutating func numberTabs() {
        for i in tabs.indices where tabs[i].number == nil { tabs[i].number = freeNumber }
    }
}

/// How the sidebar orders folders.
enum FolderOrder: String {
    /// As opened, then dragged: positions stay put, for muscle memory.
    case manual
    /// The folder used last on top.
    case recent
}

/// How the sidebar shows a session at work.
enum WorkingIndicator: String {
    /// The glyph holds still; a spinner takes the age's place at the row's end.
    case trailing
    /// The glyph itself turns, and the age stays.
    case turning
}

enum FocusDirection { case left, right, up, down }

/// Ordered by urgency: a tab shows its most urgent pane.
enum SessionStatus: Int, Comparable {
    case needsYou, failed, working, doneUnread, starting, idle, dormant

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    var label: String {
        switch self {
        case .needsYou: "Needs you"
        case .failed: "Failed"
        case .working: "Working"
        case .doneUnread: "Done"
        case .starting: "Starting"
        case .idle: "Idle"
        case .dormant: "Dormant"
        }
    }
}

/// "now", "4m", "2h", "3d".
func relativeAge(_ date: Date?, now: Date) -> String {
    guard let date else { return "" }
    let s = max(0, now.timeIntervalSince(date))
    if s < 60 { return "now" }
    if s < 3600 { return "\(Int(s / 60))m" }
    if s < 86400 { return "\(Int(s / 3600))h" }
    return "\(Int(s / 86400))d"
}

/// An agent conversation: which agent, and its own session id.
nonisolated struct AgentRef: Codable, Equatable, Sendable {
    var agent: String
    var session: String
}

/// UserDefaults keys for the settings window.
enum Prefs {
    /// Where settings live while tern runs. The config file is their source (see ConfigStore), copied
    /// here so the app reads them as it always has. A private instance (`TERN_RUNTIME_DIR`) keeps
    /// its own, emptied at launch, so its config never changes the installed app's settings.
    /// UserDefaults is thread-safe, though not marked Sendable.
    nonisolated(unsafe) static let defaults: UserDefaults = {
        guard ProcessInfo.processInfo.environment["TERN_RUNTIME_DIR"] != nil,
              let suite = UserDefaults(suiteName: privateSuite) else { return .standard }
        suite.removePersistentDomain(forName: privateSuite)
        return suite
    }()
    nonisolated static let privateSuite = "dev.tern.Tern.private"
    /// The persistent domain `defaults` writes to, which settings are migrated from.
    nonisolated static var domain: String {
        defaults == .standard ? Bundle.main.bundleIdentifier ?? "dev.tern.Tern" : privateSuite
    }

    static let globalHotkey = "globalHotkey"
    static let fileEditor = "fileEditor"
    static let notifyNeedsYou = "notifyNeedsYou"
    static let notifyCommandDone = "notifyCommandDone"
    static let notifyDone = "notifyDone"
    /// An agent failed; `notify-failed`, which an older tern folded into `notify-done`.
    static let notifyFailed = "notifyFailed"
    /// The first-run Welcome has been shown (or skipped). Not a config key.
    static let welcomeSeen = "welcomeSeen"
    static let worktrees = "worktreePerSession"
    static let resumeAgents = "resumeAgents"
    static let hooksPromptDismissed = "hooksPromptDismissed"
    static let folderOrder = "folderOrder"
    /// Folders searched for git repositories to offer in the folder picker, comma-separated.
    static let repoRoots = "repoRoots"
    /// SSH destinations whose folders tern offers, one per line (`device =` in the config file).
    static let devices = "devices"
    static let theme = "theme"
    /// Read Claude Code's usage limits from the account (needs Claude Code's Keychain item). Off until
    /// the user turns it on: it reads a credential and sends it to Anthropic.
    static let claudeAccountUsage = "claudeAccountUsage"
    static let workingIndicator = "workingIndicator"
    /// tern's own updates: check GitHub every few hours, download and verify quietly, install on quit.
    static let checkAppUpdates = "checkAppUpdates"
    static let downloadAppUpdates = "downloadAppUpdates"
    static let installAppUpdatesOnQuit = "installAppUpdatesOnQuit"
    static let includePrereleases = "includePrereleases"
    /// Offer Claude Code and Codex updates in the sidebar.
    static let offerAgentUpdates = "offerAgentUpdates"

    static func registerDefaults() {
        defaults.register(defaults: [
            globalHotkey: false, fileEditor: "system", notifyNeedsYou: true, notifyDone: true, notifyFailed: true, notifyCommandDone: true, worktrees: false, resumeAgents: true,
            folderOrder: FolderOrder.manual.rawValue, repoRoots: "~/dev", theme: Theme.defaultID,
            claudeAccountUsage: false, workingIndicator: WorkingIndicator.trailing.rawValue,
            // Every release is an alpha prerelease for now.
            checkAppUpdates: true, downloadAppUpdates: true, installAppUpdatesOnQuit: true, includePrereleases: true,
            offerAgentUpdates: true,
        ])
    }

    /// The repository folders, one per line (older builds separated them with commas).
    static var repoRootList: [String] {
        get { parseRoots(Prefs.defaults.string(forKey: repoRoots) ?? "") }
        set { Prefs.defaults.set(joinRoots(newValue), forKey: repoRoots) }
    }

    static func parseRoots(_ text: String) -> [String] {
        text.split(whereSeparator: text.contains("\n") ? { $0 == "\n" } : { $0 == "," })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Always ends in a newline, so a single folder with a comma in its name reads back whole.
    static func joinRoots(_ roots: [String]) -> String {
        roots.map { $0 + "\n" }.joined()
    }

    /// Devices from Settings → Devices, in the order added.
    static var deviceList: [String] {
        get { parseRoots(Prefs.defaults.string(forKey: devices) ?? "").filter(Device.validHost) }
        set { Prefs.defaults.set(joinRoots(newValue), forKey: devices) }
    }

    static var order: FolderOrder {
        FolderOrder(rawValue: Prefs.defaults.string(forKey: folderOrder) ?? "") ?? .manual
    }
}

@Observable
final class Workspace {
    let storageURL: URL
    /// The window whose layout this is. ternd keeps it (in `storageURL`) and applies the CLI's
    /// changes to it; without one, as in tests, the layout is only ever the file.
    let window: String?
    /// The revision of ternd's layout this one is based on. Only touched on `saveQueue`.
    private let revision = LayoutRevision()
    init(storageURL: URL = Workspace.layoutURL, window: String? = nil) { self.storageURL = storageURL; self.window = window }
    nonisolated private static let saveQueue = DispatchQueue(label: "tern.layout-save")
    private(set) var projects: [Project] = []
    var selectedTabID: String? {
        // Moving to another tab is leaving this one: a tab marked unread clears when you come back.
        didSet { if selectedTabID != oldValue { lastShown = nil } }
    }
    /// Live session state from ternd, keyed by pane (session) id.
    private(set) var sessions: [String: SessionInfo] = [:]
    /// Last known working directory per pane, so a pane whose session is gone
    /// (after a reboot) starts a fresh shell in the same place.
    private var paneCwd: [String: String] = [:]
    /// Output, bell and agent-report times already seen per pane, for unread marks.
    private var seen: [String: Seen] = [:]
    private struct Seen {
        var output: UInt64
        var bells: UInt64
        var agent: UInt64
        var finished: UInt64

        init(_ s: SessionInfo) {
            output = s.lastOutputMs; bells = s.bells; agent = s.agentStateMs ?? 0; finished = s.finishedMs ?? 0
        }
    }
    /// The agent conversation last seen in each pane, so it can be resumed after a reboot.
    private var paneAgent: [String: AgentRef] = [:]
    private var paneRemote: [String: RemoteConnection] = [:]
    /// Names given with `tern split --name`, which the CLI addresses panes by.
    private var paneName: [String: String] = [:]
    /// The agent or program that opened a pane from the CLI.
    private var paneOpener: [String: String] = [:]
    /// Lines to type into a new pane's shell when it starts (`codex update`).
    @ObservationIgnored private var pendingLines: [String: String] = [:]
    /// When each folder was last used in tern, for the folder picker and recent-first order.
    private(set) var recents: [String: Date] = [:]
    /// When each pane was last resized: the shell redraws its prompt then, which isn't news.
    @ObservationIgnored private var resizedAt: [String: Date] = [:]
    /// Folder paths with symlinks resolved, as ternd reports a cwd ("/tmp" is "/private/tmp").
    @ObservationIgnored private var resolvedPaths: [String: String] = [:]
    /// Conversation names from the agents' own files, by agent session id (see AgentNames).
    private(set) var agentNames: [String: String] = [:]
    @ObservationIgnored private var agentNameCache = AgentNames.Cache()
    @ObservationIgnored private var agentNamesAsked = Date.distantPast
    @ObservationIgnored private var askingAgentNames = false
    /// Each pane's terminal title while its shell was in front ("zsh in tern"), which an agent
    /// started there inherits until it sets its own.
    @ObservationIgnored private var shellTitles: [String: String] = [:]
    private var adoptedOrphans = false
    var adoptsOrphans = true
    var keepsEmptyWindow = false
    private(set) var detachedPanes: Set<String> = []
    /// Tabs marked unread with Mark as Unread: they read as done-and-unread until next shown.
    private(set) var markedUnread: Set<String> = []
    /// The tab `markSeen` last treated as on screen.
    @ObservationIgnored private var lastShown: String?
    private(set) var closedTabs: [ClosedTab] = []
    /// Whether the user can see the window; nothing is "seen" while tern is in the background.
    var isActive = true {
        // Leaving counts as moving away, so coming back shows a tab marked unread again.
        didSet { if isActive { markSeen() } else { lastShown = nil } }
    }

    /// An agent in a pane changed state: (tab, pane, session info).
    @ObservationIgnored var onCommandEvent: ((Tab, SessionInfo) -> Void)?
    @ObservationIgnored var onAgentEvent: ((Tab, SessionInfo) -> Void)?

    @ObservationIgnored var onChange: (() -> Void)?

    /// A tab that had its own worktree is gone; the worktree may be left behind.
    @ObservationIgnored var onWorktreeClosed: ((String) -> Void)?

    // MARK: Lookup

    /// Folders in sidebar order.
    var orderedProjects: [Project] {
        guard Prefs.order == .recent else { return projects }
        let indexed = projects.enumerated().map { ($0.offset, $0.element) }
        return indexed.sorted { a, b in
            let ra = recents[a.1.path] ?? .distantPast, rb = recents[b.1.path] ?? .distantPast
            return ra != rb ? ra > rb : a.0 < b.0
        }.map(\.1)
    }

    var allTabs: [Tab] { orderedProjects.flatMap(\.tabs) }

    func usesWorktree(_ path: String) -> Bool {
        allTabs.contains { $0.worktree == path }
            || closedTabs.contains { $0.detached && $0.tab.worktree == path }
    }

    var selectedTab: Tab? { allTabs.first { $0.id == selectedTabID } }

    func project(containing tabID: String) -> Project? {
        projects.first { $0.tabs.contains { $0.id == tabID } }
    }

    func project(at path: String) -> Project? {
        projects.first { $0.path == path }
    }

    /// The device a pane's session runs on, from its folder; nil on this Mac.
    func host(pane: String) -> String? {
        projects.first { $0.tabs.contains { $0.root.panes.contains(pane) } }?.host
    }

    /// The devices whose folders this window shows, or whose tabs it could reopen.
    var hosts: Set<String> {
        Set(projects.compactMap(\.host) + closedTabs.compactMap { FolderLocation($0.project).host })
    }

    /// The agent a tab runs (or ran, if it hasn't been reopened since a restart).
    func agent(for tab: Tab) -> String? {
        let panes = [tab.focusedPane] + tab.root.panes.filter { $0 != tab.focusedPane }
        return panes.lazy.compactMap { self.sessions[$0]?.agent }.first
            ?? panes.lazy.compactMap { self.sessions[$0] == nil ? self.paneAgent[$0]?.agent : nil }.first
    }

    /// Where the tab is, when that's not the folder (or worktree) it started in:
    /// relative inside the folder, otherwise from home.
    func strayCwd(_ tab: Tab) -> String? {
        guard let cwd = sessions[tab.focusedPane]?.cwd, let project = project(containing: tab.id) else { return nil }
        if project.host != nil {
            let base = project.location.path
            if cwd == base { return nil }
            if cwd.hasPrefix(base + "/") { return String(cwd.dropFirst(base.count + 1)) }
            return Device.abbreviate(cwd, home: project.host.flatMap(Device.home))
        }
        let base = tab.worktree ?? project.path
        for root in [base, resolved(base)] {
            if cwd == root { return nil }
            if cwd.hasPrefix(root + "/") { return String(cwd.dropFirst(root.count + 1)) }
        }
        return abbreviateHome(cwd)
    }

    private func resolved(_ path: String) -> String {
        if let known = resolvedPaths[path] { return known }
        // realpath(3), not resolvingSymlinksInPath, which strips "/private" again.
        let real = realpath(path, nil).map { p in defer { free(p) }; return String(cString: p) } ?? path
        resolvedPaths[path] = real
        return real
    }

    /// Whether a pane sits at the root of its folder (or its tab's worktree), which the folder
    /// header already names. Compared as `strayCwd` does: "/tmp" is "/private/tmp".
    func isAtRoot(pane: String) -> Bool {
        guard let cwd = sessions[pane]?.cwd,
              let project = projects.first(where: { $0.tabs.contains { $0.root.panes.contains(pane) } }),
              let tab = project.tabs.first(where: { $0.root.panes.contains(pane) }) else { return false }
        if let host = project.host {
            let base = project.location.path
            return cwd == base || Device.abbreviate(cwd, home: Device.home(host)) == base
        }
        let base = tab.worktree ?? project.path
        return cwd == base || cwd == resolved(base)
    }

    /// Where a pane is, on the device its folder is on.
    func cwd(for pane: String) -> String {
        sessions[pane]?.cwd ?? paneCwd[pane] ?? projects.first { $0.tabs.contains { $0.root.panes.contains(pane) } }
            .map { $0.host == nil ? NSHomeDirectory() : $0.location.path } ?? NSHomeDirectory()
    }

    func isUnread(_ tab: Tab) -> Bool {
        guard !isVisible(tab) else { return false }
        if markedUnread.contains(tab.id) { return true }
        return tab.root.panes.contains { pane in
            guard let s = sessions[pane], let seen = seen[pane] else { return false }
            return s.lastOutputMs > seen.output || s.bells > seen.bells
        }
    }

    func isVisible(_ tab: Tab) -> Bool { isActive && tab.id == selectedTabID }

    /// What a session is doing, most urgent across its panes.
    func status(for tab: Tab, now: Date = Date()) -> SessionStatus {
        let status = tab.root.panes.map { status(pane: $0, visible: isVisible(tab), now: now) }.min() ?? .starting
        // Marked unread: at least as urgent as a finished turn you haven't looked at.
        if markedUnread.contains(tab.id), !isVisible(tab), status > .doneUnread { return .doneUnread }
        return status
    }

    /// One pane's state, as its header shows it.
    func status(pane: String, now: Date = Date()) -> SessionStatus {
        let tab = allTabs.first { $0.root.panes.contains(pane) }
        return status(pane: pane, visible: tab.map(isVisible) ?? false, now: now)
    }

    /// The program in a tab that reported its own status (OSC 7501), when no agent runs there.
    func program(for tab: Tab) -> String? {
        guard agent(for: tab) == nil else { return nil }
        let panes = [tab.focusedPane] + tab.root.panes.filter { $0 != tab.focusedPane }
        return panes.lazy.compactMap { self.sessions[$0]?.program }.first
    }

    func program(pane: String) -> String? {
        agent(pane: pane) == nil ? sessions[pane]?.program : nil
    }

    /// The session of the tab's most urgent pane, which says what the tab shows.
    func urgentSession(_ tab: Tab, now: Date = Date()) -> SessionInfo? {
        let panes = [tab.focusedPane] + tab.root.panes.filter { $0 != tab.focusedPane }
        return panes.min { status(pane: $0, now: now) < status(pane: $1, now: now) }.flatMap { sessions[$0] }
    }

    /// The agent in one pane, or the one it ran before a restart.
    func agent(pane: String) -> String? {
        sessions[pane]?.agent ?? (sessions[pane] == nil ? paneAgent[pane]?.agent : nil)
    }

    private func status(pane: String, visible: Bool, now: Date) -> SessionStatus {
        // No session: being started if it's on screen, otherwise waiting to be opened.
        guard let s = sessions[pane] else { return selectedTab?.root.panes.contains(pane) == true ? .starting : .dormant }
        let seen = seen[pane]
        let nowMs = UInt64(max(0, now.timeIntervalSince1970 * 1000))
        let quiet = Double(nowMs &- min(nowMs, s.lastOutputMs)) / 1000

        // Agents with hooks, and programs speaking OSC 7501, say what they're doing.
        if let state = s.agentState, let at = s.agentStateMs {
            let unseen = !visible && (seen.map { at > $0.agent } ?? false)
            switch state {
            case "needs_you":
                return .needsYou
            case "working":
                // A program's own report isn't repeated while it works. A hook turn that ends
                // without a Stop hook (an error, an interrupt) goes quiet: trust the silence.
                if s.agentOsc == true || quiet < 5 || Double(nowMs &- min(nowMs, at)) / 1000 < 5 { return .working }
                return unseen ? .doneUnread : .idle
            case "done":
                return unseen ? .doneUnread : .idle
            case "failed":
                return unseen ? .failed : .idle
            default:
                return .idle
            }
        }

        if !visible, let seen, s.bells > seen.bells { return .needsYou }
        if !Self.shells.contains(s.process), quiet < 4 { return .working }
        // Done when a command finishes, not on any output: a dev server's logs aren't news.
        if !visible, let seen, s.finishedMs ?? 0 > seen.finished { return .doneUnread }
        if quiet > 24 * 3600 { return .dormant }
        return .idle
    }

    /// Since when the tab's agent has been in its current state (working, waiting).
    func stateSince(_ tab: Tab) -> Date? {
        tab.root.panes.compactMap { sessions[$0]?.agentStateMs }.max()
            .map { Date(timeIntervalSince1970: Double($0) / 1000) }
    }

    func noteResize(_ pane: String) { resizedAt[pane] = Date() }

    /// What the agent in this tab last said, if it's waiting on you or just finished.
    func agentMessage(_ tab: Tab) -> String? {
        // The pane that gives the tab its status says why, not an older report in another pane.
        if let urgent = urgentSession(tab) {
            if urgent.agentState == "needs_you" || urgent.agentState == "failed" { return urgent.agentMessage }
            // Waiting for another reason (a bell): no other pane's old report explains it.
            let status = status(for: tab)
            if status == .needsYou || status == .failed { return nil }
        }
        let infos = tab.root.panes.compactMap { sessions[$0] }
        return (infos.first { $0.agentState == "needs_you" } ?? infos.first { $0.agentState == "failed" }
            ?? infos.first { $0.id == tab.focusedPane })?.agentMessage
    }

    /// Time of the latest output in any of the tab's panes.
    func lastActivity(_ tab: Tab) -> Date? {
        tab.root.panes.compactMap { sessions[$0]?.lastOutputMs }.max()
            .map { Date(timeIntervalSince1970: Double($0) / 1000) }
    }

    /// The session's name. A tab goes by what it runs: an agent's task, the command in the
    /// foreground, or the last one that ran long enough to say what the tab is for ("npm run
    /// dev"; ternd ignores a quick `git status`). Failing that, where it is when that isn't the
    /// folder, and last a placeholder: "Shell".
    func title(for tab: Tab) -> String {
        derivedTitle(tab) ?? placeholderTitle(tab)
    }

    /// Nothing names the tab yet; its "Shell" title is drawn dimmed.
    func hasPlaceholderTitle(_ tab: Tab) -> Bool {
        derivedTitle(tab) == nil
    }

    private func derivedTitle(_ tab: Tab) -> String? {
        if let name = tab.name, !name.isEmpty { return name }
        // A name given to the tab's only pane (`tern tab --name`) is the name someone chose for it.
        if tab.root.panes.count == 1, let given = paneName[tab.focusedPane], !given.isEmpty { return given }
        let ref = paneAgent[tab.focusedPane]
        guard let s = sessions[tab.focusedPane] else {
            // Not running yet (say, after a reboot): name it after what it was.
            return ref.flatMap { agentNames[$0.session] } ?? ref?.agent
        }
        // The conversation's own name ("Fix login redirect", or what `/rename` set) names it best.
        if s.agent != nil, let id = s.agentSession ?? ref?.session, let name = agentNames[id] { return name }
        // Next, the task agents put in the terminal title ("✳ Fix login redirect"), once the
        // title is the agent's and not still the shell's.
        if s.agent != nil, s.title != shellTitles[tab.focusedPane], let task = Self.cleanTitle(s.title),
           !task.isEmpty, !Self.agents.contains(task.lowercased()) {
            return task
        }
        if let agent = s.agent { return agent }
        if let command = s.command, !command.isEmpty { return command }
        if !Self.shells.contains(s.process) { return s.process }
        // The folder header says where the folder is; a subfolder or another place says more.
        if let stray = strayCwd(tab) { return stray }
        // A worktree branch someone renamed from tern's own "tern/session-2".
        if let worktree = tab.worktree, let branch = s.branch,
           branch != "tern/" + (worktree as NSString).lastPathComponent {
            return branch
        }
        return nil
    }

    /// "Shell", numbered only while another tab in the folder has no name either.
    private func placeholderTitle(_ tab: Tab) -> String {
        let alone = project(containing: tab.id)?.tabs.allSatisfy { $0.id == tab.id || derivedTitle($0) != nil } ?? true
        return alone ? "Shell" : "Shell \(tab.number ?? 1)"
    }

    /// Drops the spinner or status glyphs agents put in front of the title.
    static func cleanTitle(_ title: String) -> String? {
        let t = title.drop { !($0.isLetter || $0.isNumber) }.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("Claude Code") || t == "Codex" { return nil }
        return t.isEmpty ? nil : t
    }

    static let shells: Set<String> = ["zsh", "bash", "fish", "sh", "nu", "login", "tern"]
    static let agents: Set<String> = ["claude", "codex"]

    // MARK: Mutations

    private func mutateTab(_ id: String, _ body: (inout Tab) -> Void) {
        for p in projects.indices {
            if let t = projects[p].tabs.firstIndex(where: { $0.id == id }) {
                body(&projects[p].tabs[t])
                changed()
                return
            }
        }
    }

    private var batching = false
    private func changed() { if !batching { onChange?() } }
    var panesNeedingLaunch: Set<String> { Set(pendingLines.keys).intersection(allTabs.flatMap { $0.root.panes }) }

    static func newID(_ prefix: String) -> String {
        prefix + "-" + UUID().uuidString.prefix(8).lowercased()
    }

    /// Adds a tab with one fresh pane to the project at `path` (created if needed).
    @discardableResult
    func newTab(projectPath: String, cwd: String, paneID: String? = nil) -> Tab {
        keepsEmptyWindow = false
        let pane = paneID ?? Self.newID("p")
        paneCwd[pane] = cwd
        var tab = Tab(id: Self.newID("t"), root: .pane(pane), focusedPane: pane, number: 1)
        if let i = projects.firstIndex(where: { $0.path == projectPath }) {
            tab.number = projects[i].freeNumber
            projects[i].tabs.append(tab)
            projects[i].collapsed = false
            projects[i].lastTab = tab.id
        } else {
            projects.append(Project(path: projectPath, tabs: [tab], lastTab: tab.id))
        }
        selectedTabID = tab.id
        recents[projectPath] = Date()
        changed()
        return tab
    }

    /// Opens a folder: back to it if it's already in the sidebar, otherwise a new header
    /// with one tab there (in a fresh worktree with `worktree`).
    @discardableResult
    func openFolder(_ path: String, worktree: Bool = false) -> Worktree.Failure? {
        let path = Self.normalize(path)
        if !worktree, let project = project(at: path) {
            if project.collapsed { setCollapsed(path, false) }
            if let id = project.lastTab ?? project.tabs.first?.id { select(id) }
            return nil
        }
        return newSession(projectPath: path, cwd: path, worktree: worktree)
    }

    nonisolated static func normalize(_ path: String) -> String {
        let location = FolderLocation(path)
        if let host = location.host { return FolderLocation(host: host, path: FolderLocation.normalizeRemote(location.path)).string }
        let p = ((path as NSString).expandingTildeInPath as NSString).standardizingPath
        return p.count > 1 && p.hasSuffix("/") ? String(p.dropLast()) : p
    }

    /// The folder of the selected tab.
    var currentProject: Project? { selectedTabID.flatMap { project(containing: $0) } }

    /// A new tab in the current folder, starting in the folder itself. With `worktree`
    /// (or the setting on, in a git project) it gets its own worktree; failures come back
    /// for the caller to show.
    @discardableResult
    func newTabInCurrentProject(worktree: Bool? = nil, projectRoot: Bool = false) -> Worktree.Failure? {
        guard let project = currentProject else { return nil }
        let directory = projectRoot || worktree == true ? project.path : selectedTab.map { cwd(for: $0.focusedPane) } ?? project.path
        return newSession(projectPath: project.path, cwd: directory, worktree: worktree)
    }

    @discardableResult
    func newSession(projectPath: String, cwd: String, worktree: Bool? = nil) -> Worktree.Failure? {
        let wanted = worktree ?? Prefs.defaults.bool(forKey: Prefs.worktrees)
        // Worktrees are made on this Mac; a folder on a device gets a plain tab.
        if FolderLocation(projectPath).host != nil {
            if worktree == true { return .unsupported("tern can't make worktrees on a device yet.") }
            // Callers pass the folder itself as where to start: on the device, that's its path.
            newTab(projectPath: projectPath, cwd: FolderLocation(cwd).path)
            return nil
        }
        // The setting applies only where it can: inside a git repository.
        guard wanted, worktree == true || Worktree.mainRoot(of: cwd) != nil else {
            newTab(projectPath: projectPath, cwd: cwd)
            return nil
        }
        switch Worktree.create(from: cwd) {
        case .success(let created):
            let tab = newTab(projectPath: projectPath, cwd: created.path)
            mutateTab(tab.id) { $0.worktree = created.path }
            return nil
        case .failure(let failure):
            return failure
        }
    }

    /// Opens a tab in `folder` that runs `line` in its shell, so its output stays in view.
    func run(_ line: String, in folder: String) {
        let pane = Self.newID("p")
        pendingLines[pane] = line
        newTab(projectPath: folder, cwd: folder, paneID: pane)
    }

    func split(_ axis: SplitAxis, directory: String? = nil, command: String? = nil) {
        guard let tab = selectedTab else { return }
        let pane = Self.newID("p")
        paneCwd[pane] = directory ?? cwd(for: tab.focusedPane)
        if let command { pendingLines[pane] = command }
        if directory == nil, command == nil, let remote = paneRemote[tab.focusedPane] {
            paneRemote[pane] = remote
            pendingLines[pane] = remote.command()
        }
        mutateTab(tab.id) { t in
            t.root = t.root.replacing(t.focusedPane, with: .split(axis, ratio: 0.5, .pane(t.focusedPane), .pane(pane)))
            t.focusedPane = pane
            t.zoomed = false
        }
    }

    func setRatio(tabID: String, path: [Bool], ratio: Double) {
        func update(_ node: SplitNode, _ path: ArraySlice<Bool>) -> SplitNode {
            guard case .split(let axis, let r, let a, let b) = node else { return node }
            guard let first = path.first else { return .split(axis, ratio: ratio, a, b) }
            return first ? .split(axis, ratio: r, a, update(b, path.dropFirst()))
                         : .split(axis, ratio: r, update(a, path.dropFirst()), b)
        }
        mutateTab(tabID) { $0.root = update($0.root, path[...]) }
    }

    /// Removes a pane from the layout (its session has ended or is being closed).
    func removePane(_ pane: String) {
        for p in projects.indices {
            guard let t = projects[p].tabs.firstIndex(where: { $0.root.panes.contains(pane) }) else { continue }
            let tabID = projects[p].tabs[t].id
            if let root = projects[p].tabs[t].root.removing(pane) {
                if projects[p].tabs[t].focusedPane == pane {
                    projects[p].tabs[t].focusedPane = projects[p].tabs[t].root.focusAfterRemoving(pane) ?? root.panes[0]
                }
                projects[p].tabs[t].root = root
                projects[p].tabs[t].zoomed = false
            } else {
                let order = allTabs.map(\.id)
                let worktree = projects[p].tabs[t].worktree
                projects[p].tabs.remove(at: t)
                if projects[p].lastTab == tabID { projects[p].lastTab = nil }
                if let worktree { DispatchQueue.main.async { self.onWorktreeClosed?(worktree) } }
                // The neighbour in the same folder takes over, else the next tab in the sidebar.
                let sibling = projects[p].tabs.isEmpty ? nil : projects[p].tabs[min(t, projects[p].tabs.count - 1)].id
                // A folder lasts as long as its tabs.
                if projects[p].tabs.isEmpty { projects.remove(at: p) }
                if selectedTabID == tabID {
                    let i = order.firstIndex(of: tabID) ?? 0
                    let remaining = allTabs.map(\.id)
                    selectedTabID = sibling ?? (remaining.isEmpty ? nil : remaining[min(i, remaining.count - 1)])
                    if let id = selectedTabID, let q = projects.firstIndex(where: { $0.tabs.contains { $0.id == id } }) {
                        projects[q].lastTab = id
                    }
                }
            }
            paneCwd[pane] = nil
            paneAgent[pane] = nil
            paneRemote[pane] = nil
            paneName[pane] = nil
            paneOpener[pane] = nil
            seen[pane] = nil
            changed()
            return
        }
    }

    func rememberClosedTab(_ id: String, detached: Bool = false) {
        guard let tab = allTabs.first(where: { $0.id == id }), let project = project(containing: id) else { return }
        let panes = Set(tab.root.panes)
        closedTabs.removeAll { $0.id == id }
        closedTabs.insert(ClosedTab(project: project.path, tab: tab,
            directories: Dictionary(uniqueKeysWithValues: panes.map { ($0, cwd(for: $0)) }),
            remotes: paneRemote.filter { panes.contains($0.key) }, detached: detached), at: 0)
        closedTabs = Array(closedTabs.prefix(20))
        save()
    }

    func detachTab(_ id: String) {
        keepsEmptyWindow = true
        guard let tab = allTabs.first(where: { $0.id == id }) else { return }
        rememberClosedTab(id, detached: true)
        detachedPanes.formUnion(tab.root.panes)
        _ = takeTab(id)
        save()
    }

    /// Removes ownership from this workspace without ending any process.
    func takeTab(_ id: String) -> TabTransfer? {
        guard let p = projects.firstIndex(where: { $0.tabs.contains { $0.id == id } }),
              let t = projects[p].tabs.firstIndex(where: { $0.id == id }) else { return nil }
        let tab = projects[p].tabs[t], panes = Set(tab.root.panes)
        let transfer = TabTransfer(project: projects[p].path, tab: tab,
            directories: Dictionary(uniqueKeysWithValues: panes.map { ($0, cwd(for: $0)) }),
            agents: paneAgent.filter { panes.contains($0.key) }, remotes: paneRemote.filter { panes.contains($0.key) },
            pending: pendingLines.filter { panes.contains($0.key) })
        projects[p].tabs.remove(at: t)
        if projects[p].lastTab == id { projects[p].lastTab = projects[p].tabs.first?.id }
        if projects[p].tabs.isEmpty { projects.remove(at: p) }
        if selectedTabID == id { selectedTabID = allTabs.first?.id }
        for pane in panes { paneCwd[pane] = nil; paneAgent[pane] = nil; paneRemote[pane] = nil; pendingLines[pane] = nil; seen[pane] = nil }
        changed()
        return transfer
    }

    func insertTab(_ transfer: TabTransfer) {
        keepsEmptyWindow = false
        guard !allTabs.contains(where: { $0.id == transfer.tab.id }),
              Set(allTabs.flatMap { $0.root.panes }).isDisjoint(with: transfer.tab.root.panes) else { return }
        var tab = transfer.tab
        if let p = projects.firstIndex(where: { $0.path == transfer.project }) {
            tab.number = projects[p].freeNumber
            projects[p].tabs.append(tab); projects[p].lastTab = tab.id; projects[p].collapsed = false
        } else { projects.append(Project(path: transfer.project, tabs: [tab], lastTab: tab.id)) }
        paneCwd.merge(transfer.directories) { _, new in new }
        paneAgent.merge(transfer.agents) { _, new in new }
        paneRemote.merge(transfer.remotes) { _, new in new }
        pendingLines.merge(transfer.pending) { _, new in new }
        detachedPanes.subtract(tab.root.panes)
        selectedTabID = tab.id
        changed()
    }

    func rememberDetached(_ transfer: TabTransfer) {
        detachedPanes.formUnion(transfer.tab.root.panes)
        closedTabs.removeAll { $0.id == transfer.tab.id }
        closedTabs.insert(ClosedTab(project: transfer.project, tab: transfer.tab, directories: transfer.directories, remotes: transfer.remotes, detached: true), at: 0)
        closedTabs = Array(closedTabs.prefix(20))
        changed()
        save()
    }

    func absorbRecovery(from other: Workspace) {
        detachedPanes.formUnion(other.detachedPanes)
        let known = Set(closedTabs.map(\.id))
        closedTabs += other.closedTabs.filter { !known.contains($0.id) }
        closedTabs.sort { ($0.closedAt ?? .distantPast) > ($1.closedAt ?? .distantPast) }
        closedTabs = Array(closedTabs.prefix(20))
        changed()
        save()
    }

    func forgetDetached(_ ids: Set<String>) {
        detachedPanes.subtract(ids)
        closedTabs.removeAll { $0.detached && !Set($0.tab.root.panes).isDisjoint(with: ids) }
        save()
    }

    func reattach(_ id: String) {
        guard let session = sessions[id], !allTabs.contains(where: { $0.root.panes.contains(id) }) else { return }
        if let record = closedTabs.first(where: { $0.detached && $0.tab.root.panes.contains(id) }) {
            restore(record)
            closedTabs.removeAll { $0.id == record.id }
        } else {
            detachedPanes.remove(id)
            newTab(projectPath: Self.folder(of: session), cwd: session.startDirectory, paneID: id)
        }
        save()
    }

    func reopenClosedTab() {
        guard !closedTabs.isEmpty else { return }
        let record = closedTabs.removeFirst()
        restore(record)
        save()
    }

    private func restore(_ record: ClosedTab) {
        var directories: [String: String] = [:], remotes: [String: RemoteConnection] = [:]
        let occupied = Set(allTabs.flatMap { $0.root.panes })
        let mapping = Dictionary(uniqueKeysWithValues: record.tab.root.panes.map { old in
            let id = record.detached && sessions[old] != nil && !occupied.contains(old) ? old : Self.newID("p")
            directories[id] = record.directories[old] ?? record.project
            remotes[id] = record.remotes[old]
            return (old, id)
        })
        var tab = record.tab
        tab.id = Self.newID("t")
        tab.root = tab.root.mapPanes { mapping[$0]! }
        tab.focusedPane = mapping[tab.focusedPane] ?? tab.root.panes[0]
        tab.zoomed = false
        // Closing a process cannot undo its termination. Reopened panes are fresh
        // shells unless the original session was explicitly detached and is alive.
        insertTab(TabTransfer(project: record.project, tab: tab, directories: directories, agents: [:], remotes: remotes, pending: [:]))
        detachedPanes.subtract(record.tab.root.panes)
    }

    func focus(pane: String) {
        guard let tab = allTabs.first(where: { $0.root.panes.contains(pane) }) else { return }
        if tab.focusedPane != pane { mutateTab(tab.id) { $0.focusedPane = pane } }
        if selectedTabID != tab.id { select(tab.id) }
    }

    func select(_ tabID: String) {
        selectedTabID = tabID
        if let p = projects.firstIndex(where: { $0.tabs.contains { $0.id == tabID } }) {
            projects[p].lastTab = tabID
            recents[projects[p].path] = Date()
        }
        markSeen()
        changed()
    }

    /// ⌘1–9: the nth folder, at the tab last used there.
    func selectFolder(index: Int) {
        let folders = orderedProjects
        guard folders.indices.contains(index) else { return }
        let folder = folders[index]
        if folder.collapsed { setCollapsed(folder.path, false) }
        if let id = folder.lastTab ?? folder.tabs.first?.id { select(id) }
    }

    /// ⌃⌘1–9: the nth tab in the current folder.
    func selectTabInFolder(index: Int) {
        guard let tabs = currentProject?.tabs, tabs.indices.contains(index) else { return }
        select(tabs[index].id)
    }

    /// Drag to reorder: puts the folder at `path` just before `target` (or last).
    func moveProject(_ path: String, before target: String?) {
        guard path != target, let from = projects.firstIndex(where: { $0.path == path }) else { return }
        let project = projects.remove(at: from)
        let to = target.flatMap { t in projects.firstIndex { $0.path == t } } ?? projects.endIndex
        projects.insert(project, at: to)
        changed()
    }

    func moveTab(_ id: String, to project: String, before target: String? = nil) {
        guard id != target,
              let source = projects.firstIndex(where: { $0.tabs.contains(where: { $0.id == id }) }),
              let index = projects[source].tabs.firstIndex(where: { $0.id == id }),
              projects.contains(where: { $0.path == project }),
              // A tab's sessions run where its folder is: it can't move to another machine's folder.
              projects[source].host == FolderLocation(project).host else { return }
        var tab = projects[source].tabs.remove(at: index)
        if projects[source].lastTab == id { projects[source].lastTab = projects[source].tabs.first?.id }
        guard let destination = projects.firstIndex(where: { $0.path == project }) else { return }
        if source != destination { tab.number = projects[destination].freeNumber }
        let at = target.flatMap { target in projects[destination].tabs.firstIndex(where: { $0.id == target }) } ?? projects[destination].tabs.count
        projects[destination].tabs.insert(tab, at: at)
        projects[destination].collapsed = false
        if selectedTabID == id { projects[destination].lastTab = id }
        projects.removeAll { $0.tabs.isEmpty }
        changed()
    }

    func shiftTab(_ delta: Int) {
        guard let tab = selectedTab, let project = currentProject,
              let index = project.tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        let next = index + delta
        guard project.tabs.indices.contains(next) else { return }
        let target = delta < 0 ? project.tabs[next].id : (next + 1 < project.tabs.count ? project.tabs[next + 1].id : nil)
        moveTab(tab.id, to: project.path, before: target)
    }

    func swapPane(_ delta: Int) {
        guard let tab = selectedTab, tab.root.panes.count > 1,
              let index = tab.root.panes.firstIndex(of: tab.focusedPane) else { return }
        let other = tab.root.panes[(index + delta + tab.root.panes.count) % tab.root.panes.count]
        mutateTab(tab.id) { t in
            t.root = t.root.mapPanes { $0 == tab.focusedPane ? other : $0 == other ? tab.focusedPane : $0 }
        }
    }

    func equalizePanes() {
        guard let tab = selectedTab else { return }
        mutateTab(tab.id) { $0.root = $0.root.equalized(); $0.zoomed = false }
    }

    func resizePane(axis: SplitAxis, delta: Double) {
        guard let tab = selectedTab, let root = tab.root.resizing(tab.focusedPane, axis: axis, delta: delta) else { return }
        mutateTab(tab.id) { $0.root = root; $0.zoomed = false }
    }

    func detachPane() {
        guard let tab = selectedTab, let project = currentProject,
              let root = tab.root.removing(tab.focusedPane) else { return }
        mutateTab(tab.id) { $0.root = root; $0.focusedPane = tab.root.focusAfterRemoving(tab.focusedPane) ?? root.panes[0]; $0.zoomed = false }
        let created = newTab(projectPath: project.path, cwd: cwd(for: tab.focusedPane), paneID: tab.focusedPane)
        mutateTab(created.id) { $0.worktree = tab.worktree }
    }

    func movePaneToNextTab() {
        guard let tab = selectedTab, let project = currentProject, project.tabs.count > 1,
              let index = project.tabs.firstIndex(where: { $0.id == tab.id }),
              let root = tab.root.removing(tab.focusedPane) else { return }
        let next = project.tabs[(index + 1) % project.tabs.count]
        // A worktree remains owned by its tabs, so moves across worktree boundaries use Detach instead.
        guard tab.worktree == next.worktree else { return }
        mutateTab(tab.id) { $0.root = root; $0.focusedPane = tab.root.focusAfterRemoving(tab.focusedPane) ?? root.panes[0]; $0.zoomed = false }
        mutateTab(next.id) { t in
            t.root = .split(.horizontal, ratio: 0.5, t.root, .pane(tab.focusedPane))
            t.focusedPane = tab.focusedPane; t.zoomed = false
        }
        select(next.id)
    }

    func cycleTab(_ delta: Int) {
        let tabs = allTabs
        guard !tabs.isEmpty else { return }
        let i = tabs.firstIndex { $0.id == selectedTabID } ?? 0
        select(tabs[(i + delta + tabs.count) % tabs.count].id)
    }

    /// ⌥⌘[ / ⌥⌘]: the folder before or after the current one, wrapping past folders without tabs.
    func cycleFolder(_ delta: Int) {
        let folders = orderedProjects
        guard !folders.isEmpty else { return }
        let start = folders.firstIndex { $0.path == currentProject?.path } ?? (delta > 0 ? -1 : 0)
        let step = delta > 0 ? 1 : -1
        for offset in 1...folders.count {
            let i = ((start + step * offset) % folders.count + folders.count) % folders.count
            if !folders[i].tabs.isEmpty { return selectFolder(index: i) }
        }
    }

    /// Selects the next tab that wants attention: an agent waiting on you first,
    /// then one that finished, then any unread output. Searches after the current tab
    /// (before it, `backward`), wrapping.
    @discardableResult
    func jumpToNextUnread(backward: Bool = false) -> Bool {
        let tabs = allTabs
        guard !tabs.isEmpty else { return false }
        let step = backward ? -1 : 1
        let start = tabs.firstIndex { $0.id == selectedTabID } ?? (backward ? tabs.count : -1)
        let order = (1...tabs.count).map { tabs[((start + step * $0) % tabs.count + tabs.count) % tabs.count] }
            .filter { $0.id != selectedTabID }
        let now = Date()
        let pick = order.first { status(for: $0, now: now) == .needsYou }
            ?? order.first { status(for: $0, now: now) == .failed }
            ?? order.first { status(for: $0, now: now) == .doneUnread }
            ?? order.first { isUnread($0) }
        guard let pick else { return false }
        select(pick.id)
        return true
    }

    var needsYouCount: Int {
        let now = Date()
        return allTabs.filter { !$0.muted && status(for: $0, now: now) == .needsYou }.count
    }

    /// Mute Tab: keeps its state in the sidebar but stops its notifications and Dock badge.
    func setMuted(_ tabID: String, _ muted: Bool) {
        mutateTab(tabID) { $0.muted = muted }
    }

    func isMuted(_ tabID: String) -> Bool {
        allTabs.first { $0.id == tabID }?.muted ?? false
    }

    /// Mark as Unread: the tab reads as finished-and-unread (bold, found by ⌘J) until it's next
    /// shown. Marking the tab on screen leaves it marked once you move away.
    func markUnread(_ tabID: String) {
        guard allTabs.contains(where: { $0.id == tabID }) else { return }
        markedUnread.insert(tabID)
        // Marked while on screen: it stays marked until you leave it and come back.
        if isActive, selectedTabID == tabID { lastShown = tabID }
        changed()
    }

    func cyclePane(_ delta: Int) {
        guard let tab = selectedTab else { return }
        let panes = tab.root.panes
        let i = panes.firstIndex(of: tab.focusedPane) ?? 0
        mutateTab(tab.id) { $0.focusedPane = panes[(i + delta + panes.count) % panes.count] }
    }

    func moveFocus(_ dir: FocusDirection) {
        guard let tab = selectedTab else { return }
        let frames = tab.root.frames(in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let current = frames.first(where: { $0.0 == tab.focusedPane })?.1 else { return }
        let candidates = frames.filter { id, r in
            guard id != tab.focusedPane else { return false }
            switch dir {
            case .left: return r.maxX <= current.minX + 0.001 && r.maxY > current.minY && r.minY < current.maxY
            case .right: return r.minX >= current.maxX - 0.001 && r.maxY > current.minY && r.minY < current.maxY
            case .up: return r.minY >= current.maxY - 0.001 && r.maxX > current.minX && r.minX < current.maxX
            case .down: return r.maxY <= current.minY + 0.001 && r.maxX > current.minX && r.minX < current.maxX
            }
        }
        let best = candidates.min { a, b in
            hypot(a.1.midX - current.midX, a.1.midY - current.midY) < hypot(b.1.midX - current.midX, b.1.midY - current.midY)
        }
        if let best { mutateTab(tab.id) { $0.focusedPane = best.0 } }
    }

    func toggleZoom() {
        guard let tab = selectedTab, tab.root.panes.count > 1 else { return }
        mutateTab(tab.id) { $0.zoomed.toggle() }
    }

    func rename(_ tabID: String, to name: String) {
        mutateTab(tabID) { $0.name = name.isEmpty ? nil : name }
    }

    /// The tab whose name is being edited in the sidebar.
    var renamingTabID: String?

    /// Ends an inline rename, saving `name` unless it's nil (cancelled).
    func finishRename(_ tabID: String, name: String?) {
        guard renamingTabID == tabID else { return }
        if let name { rename(tabID, to: name.trimmingCharacters(in: .whitespaces)) }
        renamingTabID = nil
    }

    func setCollapsed(_ path: String, _ collapsed: Bool) {
        guard let i = projects.firstIndex(where: { $0.path == path }) else { return }
        projects[i].collapsed = collapsed
        changed()
    }

    // MARK: Live session updates

    func update(sessions list: [SessionInfo]) {
        let previous = sessions
        let agentsBefore = paneAgent
        defer { if paneAgent != agentsBefore { save() } }
        sessions = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let owned = Set(allTabs.flatMap { $0.root.panes })
        for s in list where owned.contains(s.id) {
            pendingLines[s.id] = nil
            if let cwd = s.cwd { paneCwd[s.id] = cwd }
            if seen[s.id] == nil { seen[s.id] = Seen(s) }
            if let at = resizedAt[s.id], -at.timeIntervalSinceNow < 2, var mark = seen[s.id] {
                mark.output = max(mark.output, s.lastOutputMs)
                seen[s.id] = mark
            }
            if let agent = s.agent, let id = s.agentSession { paneAgent[s.id] = AgentRef(agent: agent, session: id) }
            if s.agent == nil { shellTitles[s.id] = s.title }
            if s.agent == nil, s.agentState == nil, previous[s.id]?.agentState != nil { paneAgent[s.id] = nil }
            if let old = previous[s.id], let finished = s.finishedMs, finished > (old.finishedMs ?? 0),
               s.agent == nil, let tab = allTabs.first(where: { $0.root.panes.contains(s.id) }) {
                onCommandEvent?(tab, s)
            }
            if let old = previous[s.id], s.agentStateMs != old.agentStateMs, s.agentState != old.agentState,
               let tab = allTabs.first(where: { $0.root.panes.contains(s.id) }) {
                onAgentEvent?(tab, s)
            }
        }
        markSeen()
        refreshAgentNames()
        if !adoptedOrphans && adoptsOrphans {
            adoptedOrphans = true
            adoptOrphans(list.filter { !detachedPanes.contains($0.id) })
        }
    }

    /// Every few seconds, off the main thread: agents name a conversation after its first
    /// prompt and rename it later.
    private func refreshAgentNames() {
        let refs = Array(paneAgent.values)
        guard !refs.isEmpty, !askingAgentNames, -agentNamesAsked.timeIntervalSinceNow >= 5 else { return }
        (agentNamesAsked, askingAgentNames) = (Date(), true)
        let cache = agentNameCache
        DispatchQueue.global(qos: .utility).async {
            let (names, cache) = AgentNames.lookup(refs, cache: cache)
            DispatchQueue.main.async {
                (self.agentNameCache, self.askingAgentNames) = (cache, false)
                if self.agentNames != names { self.agentNames = names }
            }
        }
    }

    /// Visible panes are always "seen".
    private func markSeen() {
        if !markedUnread.isEmpty { markedUnread.formIntersection(allTabs.map(\.id)) }
        guard isActive, let tab = selectedTab else { return }
        // Marked on screen, it stays marked until shown again after you leave it.
        if markedUnread.contains(tab.id), lastShown != tab.id { markedUnread.remove(tab.id) }
        lastShown = tab.id
        for pane in tab.root.panes {
            if let s = sessions[pane] { seen[pane] = Seen(s) }
        }
    }

    /// The command that resumes the agent conversation a pane had before its session ended
    /// (after a reboot), typed into the fresh shell.
    func resumeCommand(for pane: String) -> String? {
        // Keep startup input until the daemon acknowledges the session. Moving a
        // pane can destroy its first relay before that relay has sent the attach.
        if sessions[pane] == nil, let line = pendingLines[pane] { return line }
        if sessions[pane] == nil, let remote = paneRemote[pane] { return remote.command() }
        guard sessions[pane] == nil, let ref = paneAgent[pane], Prefs.defaults.bool(forKey: Prefs.resumeAgents) else { return nil }
        return Self.resumeCommand(agent: ref.agent, session: ref.session)
    }

    /// The agent's session id comes from its hooks and the saved layout, so it's typed as data.
    nonisolated static func resumeCommand(agent: String, session: String) -> String? {
        switch agent {
        case "claude": return "claude --resume \(quoteShell(session))"
        case "codex": return "codex resume \(quoteShell(session))"
        default: return nil
        }
    }

    /// Sessions running in ternd that no tab knows about (started from the CLI,
    /// or left from an older layout) become tabs, grouped by git root.
    private func adoptOrphans(_ list: [SessionInfo]) {
        let known = Set(allTabs.flatMap { $0.root.panes })
        let selected = selectedTabID
        for s in list where !known.contains(s.id) && Self.adoptable(s) {
            newTab(projectPath: Self.folder(of: s), cwd: s.startDirectory, paneID: s.id)
        }
        if let selected { selectedTabID = selected }
        if selectedTabID == nil { selectedTabID = allTabs.first?.id }
    }

    /// A session no tab has that may become one: not a benchmark's or an updater's, nor one
    /// another Mac started on a ternd it shares. On a device, only those this Mac started:
    /// the rest belong to whoever uses that machine.
    static func adoptable(_ s: SessionInfo) -> Bool {
        guard !s.id.hasPrefix("bench-"), !UpdateRunner.isRunSession(s.id) else { return false }
        return s.host == nil ? Device.isOurs(s) : s.owner == Device.clientID
    }

    /// The sidebar folder for a session found running: its repository, or where it is.
    static func folder(of s: SessionInfo) -> String {
        let path = s.gitRoot ?? s.cwd ?? (s.host == nil ? NSHomeDirectory() : "~")
        return FolderLocation(host: s.host, path: path).string
    }

    func remote(for pane: String) -> RemoteConnection? { paneRemote[pane] }
    /// The name a pane was given from the CLI.
    func name(pane: String) -> String? { paneName[pane] }
    /// Who opened a pane from the CLI: "claude", "codex" or a program's name.
    func opener(pane: String) -> String? { paneOpener[pane] }

    func openRemote(_ remote: RemoteConnection) throws {
        try remote.validate()
        let folder = currentProject?.path ?? NSHomeDirectory()
        let id = Self.newID("p")
        paneRemote[id] = remote
        pendingLines[id] = remote.command()
        let tab = newTab(projectPath: folder, cwd: folder, paneID: id)
        rename(tab.id, to: remote.host + (remote.tmuxSession.isEmpty ? "" : " · " + remote.tmuxSession))
    }

    func capturePreset(name: String) -> LaunchPreset {
        let folder = currentProject?.path ?? NSHomeDirectory()
        let tabs = (currentProject?.tabs ?? []).map { tab in
            LaunchTab(name: tab.name, root: tab.root, panes: Dictionary(uniqueKeysWithValues: tab.root.panes.map {
                ($0, LaunchPane(directory: cwd(for: $0), remote: paneRemote[$0]))
            }))
        }
        return LaunchPreset(name: name, project: folder, tabs: tabs.isEmpty ? [LaunchTab(root: .pane("shell"), panes: ["shell": LaunchPane(directory: folder)])] : tabs)
    }

    func launch(_ preset: LaunchPreset) throws {
        try preset.validate() // Validate every pane before changing anything.
        batching = true
        defer { batching = false; changed() }
        for template in preset.tabs {
            var mapping: [String: String] = [:]
            for old in template.root.panes {
                let id = Self.newID("p")
                mapping[old] = id
                let pane = template.panes[old]!
                paneCwd[id] = pane.directory
                paneRemote[id] = pane.remote
                if !pane.startup.isEmpty { pendingLines[id] = pane.startup }
            }
            let root = template.root.mapPanes { mapping[$0]! }
            let first = root.panes[0]
            let tab = newTab(projectPath: preset.project, cwd: paneCwd[first]!, paneID: first)
            mutateTab(tab.id) { $0.root = root; $0.name = template.name }
        }
    }

    // MARK: Persistence

    /// Bumped when the saved layout changes shape. A file from another version is kept
    /// aside before this one overwrites it.
    static let layoutVersion = 1

    struct Saved: Codable {
        var version: Int?
        var projects: [Project]
        var selectedTabID: String?
        var paneCwd: [String: String]
        var paneAgent: [String: AgentRef]?
        var recents: [String: Date]?
        var paneRemote: [String: RemoteConnection]? = nil
        var detachedPanes: [String]? = nil
        var closedTabs: [ClosedTab]? = nil
        var paneName: [String: String]? = nil
        var paneOpener: [String: String]? = nil
    }

    /// With TERN_RUNTIME_DIR set (a private ternd for testing), everything tern keeps goes there instead.
    nonisolated static let layoutURL: URL = {
        let dir = ProcessInfo.processInfo.environment["TERN_RUNTIME_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/tern", isDirectory: true)
        // Private, like ternd keeps it: it holds the layout, launch presets and terminal output.
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return dir.appendingPathComponent("layout.json")
    }()

    /// Reads what it can: a folder, tab or field that doesn't decode is skipped, not the
    /// whole file. Anything lost that way is kept aside first, since the next save overwrites it.
    func load(excluding occupied: Set<String> = []) {
        guard let data = readLayout() else { return }
        let (saved, dropped) = Self.decodeLayout(data)
        if saved == nil || dropped > 0 || saved?.version != Self.layoutVersion {
            Self.keepAside(data, url: storageURL, reason: saved == nil ? "unreadable" : "v\(saved?.version ?? 0)")
        }
        guard let saved else { return }
        if apply(saved, excluding: occupied) { Self.keepAside(data, url: storageURL, reason: "duplicate-sessions") }
    }

    /// The window's layout from ternd, or from the file while ternd isn't running. A file
    /// ternd couldn't parse is read here too, so it's kept aside before being replaced.
    private func readLayout() -> Data? {
        if let window, let (doc, rev) = TernClient.layout(window: window) {
            let revision = revision
            Self.saveQueue.sync { revision.rev = rev }
            if let doc { return doc }
        }
        return try? Data(contentsOf: storageURL)
    }

    /// Takes on a layout; true if a tab was dropped for sharing panes with another.
    private func apply(_ saved: Saved, excluding occupied: Set<String>) -> Bool {
        var owned = occupied, tabIDs = Set<String>(), skipped = false
        projects = saved.projects.compactMap { project in
            var project = project
            project.tabs = project.tabs.compactMap { tab in
                let panes = Set(tab.root.panes)
                guard panes.count == tab.root.panes.count, owned.isDisjoint(with: panes), tabIDs.insert(tab.id).inserted else { skipped = true; return nil }
                owned.formUnion(panes)
                return tab
            }
            return project.tabs.isEmpty ? nil : project
        }
        for i in projects.indices { projects[i].numberTabs() }
        detachedPanes = Set(saved.detachedPanes ?? [])
        closedTabs = Array((saved.closedTabs ?? []).prefix(20))
        let panes = Set(allTabs.flatMap { $0.root.panes })
        let tabs = Set(allTabs.map(\.id))
        selectedTabID = saved.selectedTabID.flatMap { tabs.contains($0) ? $0 : nil } ?? projects.first?.tabs.first?.id
        // Records for panes no tab has any more go.
        paneCwd = saved.paneCwd.filter { panes.contains($0.key) }
        paneAgent = (saved.paneAgent ?? [:]).filter { panes.contains($0.key) }
        paneRemote = (saved.paneRemote ?? [:]).filter { panes.contains($0.key) }
        paneName = (saved.paneName ?? [:]).filter { panes.contains($0.key) }
        paneOpener = (saved.paneOpener ?? [:]).filter { panes.contains($0.key) }
        // Folders not used for 90 days drop out of the picker's recents.
        recents = (saved.recents ?? [:]).filter { $0.value.timeIntervalSinceNow > -90 * 86400 }
        for p in projects.indices {
            for t in projects[p].tabs.indices { projects[p].tabs[t].zoomed = false }
        }
        return skipped
    }

    /// ternd says this window's layout changed: the CLI split a pane, opened a tab or closed one.
    func layoutChanged(rev: UInt64, doc: Data, by writer: String) {
        guard writer != Self.writer else { return }
        let revision = revision
        Self.saveQueue.async { [weak self] in
            guard rev > revision.rev else { return }
            revision.rev = rev
            DispatchQueue.main.async { [weak self] in self?.adopt(doc) }
        }
    }

    /// After (re)connecting to ternd, catches up on changes made while it was out of reach.
    func refreshLayout() {
        guard let window else { return }
        let revision = revision
        Self.saveQueue.async { [weak self] in
            guard let (doc, rev) = TernClient.layout(window: window), rev != revision.rev else { return }
            revision.rev = rev
            if let doc { DispatchQueue.main.async { [weak self] in self?.adopt(doc) } }
        }
    }

    /// Shows a layout someone else wrote, keeping what only this window knows: which tabs are zoomed.
    private func adopt(_ doc: Data) {
        guard let saved = Self.decodeLayout(doc).0 else { return }
        let zoomed = Set(allTabs.filter(\.zoomed).map(\.id))
        _ = apply(saved, excluding: [])
        for p in projects.indices {
            for t in projects[p].tabs.indices where zoomed.contains(projects[p].tabs[t].id) { projects[p].tabs[t].zoomed = true }
        }
        changed()
    }

    /// Who this app is in ternd's layout updates, to skip its own.
    nonisolated static let writer = "app-\(getpid())"

    /// The saved layout, and how many folders, tabs or fields in it didn't decode.
    static func decodeLayout(_ data: Data) -> (Saved?, dropped: Int) {
        let log = DecodeLog()
        let decoder = JSONDecoder()
        decoder.userInfo[.decodeLog] = log
        let saved = try? decoder.decode(Saved.self, from: data)
        return (saved, log.dropped)
    }

    /// Copies a layout this build can't fully read to layout-<reason>-<time>.json, keeping the last five.
    private static func keepAside(_ data: Data, url: URL, reason: String) {
        let dir = url.deletingLastPathComponent()
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        let stem = url.deletingPathExtension().lastPathComponent
        let prefix = stem == "layout" ? "layout-" : "layout-" + stem + "-"
        try? data.write(to: dir.appendingPathComponent("\(prefix)\(reason)-\(stamp).json"))
        NSLog("tern: kept the saved layout aside (\(reason)) before replacing it")
        let fm = FileManager.default
        let old = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasPrefix(prefix) && $0.hasSuffix(".json") }
            .sorted { a, b in
                let date = { (name: String) in
                    (try? fm.attributesOfItem(atPath: dir.appendingPathComponent(name).path)[.modificationDate] as? Date) ?? .distantPast
                }
                return date(a) > date(b)
            }
            .dropFirst(5)
        for name in old { try? fm.removeItem(at: dir.appendingPathComponent(name)) }
    }

    nonisolated static func finishSaving() { saveQueue.sync {} }

    func save() {
        let saved = Saved(version: Self.layoutVersion, projects: projects, selectedTabID: selectedTabID, paneCwd: paneCwd,
                          paneAgent: paneAgent, recents: recents, paneRemote: paneRemote, detachedPanes: Array(detachedPanes).sorted(), closedTabs: closedTabs,
                          paneName: paneName.isEmpty ? nil : paneName, paneOpener: paneOpener.isEmpty ? nil : paneOpener)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(saved) else { return }
        let url = storageURL, window = window, revision = revision
        Self.saveQueue.async { [weak self] in
            if let window {
                switch TernClient.putLayout(window: window, base: revision.rev, doc: data, by: Self.writer) {
                case .saved(let rev):
                    revision.rev = rev
                    return
                case .changed(let rev, let doc):
                    // The CLI got there first; its change stands and this one is dropped.
                    revision.rev = rev
                    NSLog("tern: the layout changed in ternd; showing its version")
                    if let doc { DispatchQueue.main.async { [weak self] in self?.adopt(doc) } }
                    return
                case .failed(let error):
                    NSLog("tern: couldn't save layout: %@", error)
                    return
                case .unreachable:
                    break // ternd isn't running, so the file is ours to write.
                }
            }
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try data.write(to: url, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            } catch { NSLog("tern: couldn't save layout: %@", error.localizedDescription) }
        }
    }
}

/// Which of ternd's layout revisions a workspace's layout is based on.
nonisolated final class LayoutRevision: @unchecked Sendable {
    var rev: UInt64 = 0
}

// MARK: Forgiving decoding

/// Counts what a decode skipped.
final class DecodeLog {
    var dropped = 0
}

extension CodingUserInfoKey {
    static let decodeLog = CodingUserInfoKey(rawValue: "tern.decodeLog")!
}

/// One element of an array that may not decode; it's skipped, and counted, rather than failing the array.
private struct Lossy<T: Decodable>: Decodable {
    let value: T?

    init(from decoder: Decoder) throws {
        value = try? T(from: decoder)
        if value == nil { (decoder.userInfo[.decodeLog] as? DecodeLog)?.dropped += 1 }
    }
}

private extension KeyedDecodingContainer {
    /// The value, or nil (counted as dropped) if it's there but doesn't decode.
    func lenient<T: Decodable>(_ type: T.Type, _ key: Key, decoder: Decoder) -> T? {
        do { return try decodeIfPresent(type, forKey: key) } catch {
            (decoder.userInfo[.decodeLog] as? DecodeLog)?.dropped += 1
            return nil
        }
    }

    func lossyArray<T: Decodable>(_ type: T.Type, _ key: Key, decoder: Decoder) -> [T] {
        (lenient([Lossy<T>].self, key, decoder: decoder) ?? []).compactMap(\.value)
    }
}

// Fields with a sensible default don't have to be in the file, so a layout from a build
// before they existed loads, and one that's mangled loses only what's mangled.

extension Tab {
    private enum CodingKeys: String, CodingKey { case id, name, root, focusedPane, zoomed, worktree, number, muted }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        root = try c.decode(SplitNode.self, forKey: .root)
        let panes = root.panes
        focusedPane = c.lenient(String.self, .focusedPane, decoder: decoder).flatMap { panes.contains($0) ? $0 : nil } ?? panes[0]
        name = c.lenient(String.self, .name, decoder: decoder)
        zoomed = false
        worktree = c.lenient(String.self, .worktree, decoder: decoder)
        number = c.lenient(Int.self, .number, decoder: decoder)
        muted = c.lenient(Bool.self, .muted, decoder: decoder) ?? false
    }
}

extension Project {
    private enum CodingKeys: String, CodingKey { case path, tabs, collapsed, lastTab }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        tabs = c.lossyArray(Tab.self, .tabs, decoder: decoder)
        collapsed = c.lenient(Bool.self, .collapsed, decoder: decoder) ?? false
        lastTab = c.lenient(String.self, .lastTab, decoder: decoder)
    }
}

extension Workspace.Saved {
    private enum CodingKeys: String, CodingKey { case version, projects, selectedTabID, paneCwd, paneAgent, recents, paneRemote, detachedPanes, closedTabs, paneName, paneOpener }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = c.lenient(Int.self, .version, decoder: decoder)
        projects = c.lossyArray(Project.self, .projects, decoder: decoder)
        selectedTabID = c.lenient(String.self, .selectedTabID, decoder: decoder)
        paneCwd = c.lenient([String: String].self, .paneCwd, decoder: decoder) ?? [:]
        paneAgent = c.lenient([String: AgentRef].self, .paneAgent, decoder: decoder)
        paneRemote = c.lenient([String: RemoteConnection].self, .paneRemote, decoder: decoder)
        recents = c.lenient([String: Date].self, .recents, decoder: decoder)
        detachedPanes = c.lenient([String].self, .detachedPanes, decoder: decoder)
        closedTabs = c.lossyArray(ClosedTab.self, .closedTabs, decoder: decoder)
        paneName = c.lenient([String: String].self, .paneName, decoder: decoder)
        paneOpener = c.lenient([String: String].self, .paneOpener, decoder: decoder)
    }
}
