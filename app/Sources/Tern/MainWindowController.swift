import AppKit
import SwiftUI

final class MainWindowController: NSWindowController, NSToolbarDelegate, NSWindowDelegate {
    let windowID: String
    let workspace: Workspace
    private let terminalArea: TerminalArea
    private let splitController = NSSplitViewController()
    var outputDocuments: [OutputDocumentController] = []
    private var workflowWindow: NSWindowController?
    private var paletteHost: NSView?
    private var pickerHost: NSView?
    private var picker: FolderPickerModel?
    private var welcomeHost: NSView?
    private var welcome: WelcomeModel?
    /// ↩ closed the Welcome and may still be held: its repeats mustn't open a folder in the picker.
    private var welcomeReturnHeld = false
    private var emptyState: NSView?
    private var emptyHost: NSHostingView<EmptyState>?
    private var contentView: NSView?
    private var settingsObserver: Any?
    private var themeObserver: Any?
    private var keyMonitor: Any?
    /// The window closes when its last tab does, not when it starts out empty.
    private var hadTabs = false
    private var lastFocusKey = ""
    private var wasRenaming = false
    private let headerLayout = HeaderLayout()
    private let hints = ShortcutHints()
    private let sidebarMode = SidebarMode()
    private weak var boardItem: NSToolbarItem?
    private var boardItemState: (open: Bool, waiting: Bool)?
    private var collapseObservation: NSKeyValueObservation?
    private var saveScheduled = false
    private var savedLayout: ([Project], String?)?
    private(set) var commands: [Command] = []
    var paletteSessions: (() -> [PaletteItem])?
    /// Jumps to the next tab needing attention in any window; true goes backward.
    var onNextAttention: ((Bool) -> Void)?
    var onNewWindow: (() -> Void)?
    var onMoveTab: ((Bool) -> Void)?
    var onFocusWindow: (() -> Void)?
    var onWindowClosed: (() -> Void)?
    var onGeometryChanged: (() -> Void)?
    var ownedPanes: () -> Set<String> = { [] }
    var worktreeInUse: ((String) -> Bool)?
    var onReattach: ((String) -> Void)?
    var onOpenSettings: (() -> Void)?
    var onOpenUpdates: (() -> Void)?
    /// Runs after every model change (the Dock badge follows it).
    var onSync: (() -> Void)?

    private let updates: UpdateCenter
    private let hooks: AgentHooks
    private let ternBinary: String

    init(workspace: Workspace, ternBinary: String, hooks: AgentHooks, usage: AgentUsage, updates: UpdateCenter, windowID: String = "main", restoredFrame: NSRect? = nil) {
        self.windowID = windowID
        self.workspace = workspace
        self.updates = updates
        self.hooks = hooks
        self.ternBinary = ternBinary
        self.terminalArea = TerminalArea(workspace: workspace, ternBinary: ternBinary)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false)
        window.identifier = NSUserInterfaceItemIdentifier("tern.window." + windowID)
        window.title = "tern"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unifiedCompact
        window.titlebarSeparatorStyle = .none
        window.tabbingMode = .disallowed
        window.minSize = NSSize(width: 560, height: 320)
        super.init(window: window)
        window.delegate = self
        workspace.onWorktreeClosed = { [weak self] path in self?.offerWorktreeRemoval(path) }

        let sidebar = NSHostingController(rootView: SidebarView(workspace: workspace, hooks: hooks, usage: usage, updates: updates, hints: hints, layout: headerLayout, mode: sidebarMode, actions: SidebarActions(
            newTab: { [weak self] path in self?.newSession { $0.newSession(projectPath: path, cwd: path) } },
            newWorktreeTab: { [weak self] path in self?.newSession { $0.newSession(projectPath: path, cwd: path, worktree: true) } },
            closeFolder: { [weak self] path in self?.closeFolder(path) },
            setUpHooks: { [weak self] in self?.onOpenSettings?() },
            rename: { [weak self] id in self?.rename(tabID: id) },
            close: { [weak self] id in self?.closeTab(id) },
            closeBoard: { [weak self] in self?.toggleStatusBoard() }
        )))
        let split = ThemedSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        splitController.splitView = split
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 200
        sidebarItem.maximumThickness = 420
        sidebarItem.canCollapse = true
        splitController.addSplitViewItem(sidebarItem)

        let content = NSViewController()
        content.view = NSView()
        content.view.wantsLayer = true
        contentView = content.view
        terminalArea.onSplit = { [weak self] pane, axis in
            self?.workspace.focus(pane: pane)
            self?.workspace.split(axis)
        }
        terminalArea.onClosePane = { [weak self] pane in
            self?.workspace.focus(pane: pane)
            self?.closeFocusedPane()
        }
        let header = DraggableHostingView(rootView: ContentHeader(workspace: workspace, layout: headerLayout))
        // It lives in the titlebar strip; without this SwiftUI pushes it below the strip, out of sight.
        header.safeAreaRegions = []
        header.translatesAutoresizingMaskIntoConstraints = false
        content.view.addSubview(header)
        terminalArea.translatesAutoresizingMaskIntoConstraints = false
        content.view.addSubview(terminalArea)
        let empty = NSHostingView(rootView: EmptyState())
        emptyHost = empty
        terminalArea.emptyView = empty
        emptyState = empty
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: content.view.topAnchor),
            header.bottomAnchor.constraint(equalTo: content.view.safeAreaLayoutGuide.topAnchor),
            header.trailingAnchor.constraint(equalTo: content.view.trailingAnchor),
            // Below the titlebar, not under it.
            terminalArea.topAnchor.constraint(equalTo: content.view.safeAreaLayoutGuide.topAnchor),
            terminalArea.bottomAnchor.constraint(equalTo: content.view.bottomAnchor),
            terminalArea.leadingAnchor.constraint(equalTo: content.view.leadingAnchor),
            terminalArea.trailingAnchor.constraint(equalTo: content.view.trailingAnchor),
        ])
        header.leadingAnchor.constraint(equalTo: content.view.leadingAnchor).isActive = true
        // With the sidebar hidden, the traffic lights and sidebar buttons sit over the header's left end.
        collapseObservation = sidebarItem.observe(\.isCollapsed, options: [.initial, .new]) { [weak self] _, change in
            let collapsed = change.newValue ?? false
            DispatchQueue.main.async {
                // Traffic lights, then the sidebar, Open Folder and Status Board buttons.
                self?.headerLayout.leadingInset = collapsed ? 184 : 0
                self?.terminalArea.leadingPadding = collapsed ? TerminalArea.padding : 0
            }
        }

        let contentItem = NSSplitViewItem(viewController: content)
        contentItem.minimumThickness = 320
        splitController.addSplitViewItem(contentItem)
        splitController.splitView.autosaveName = "tern.split"

        window.contentViewController = splitController
        let toolbar = NSToolbar(identifier: "tern.toolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        if let frame = restoredFrame, let screen = NSScreen.screens.first(where: { $0.visibleFrame.intersects(frame) }) {
            window.setFrame(window.constrainFrameRect(frame, to: screen), display: false)
        } else {
            let available = (window.screen ?? NSScreen.main)?.visibleFrame.size ?? NSSize(width: 1180, height: 760)
            window.setContentSize(NSSize(width: min(1180, available.width), height: min(760, max(320, available.height - 40))))
            window.center()
        }

        commands = makeCommands()
        updateEmptyState()
        settingsObserver = NotificationCenter.default.addObserver(forName: TerminalPreferences.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                GhosttyApp.shared.applyTheme()
                self.commands = self.makeCommands()
                self.updateEmptyState()
                // The frontmost main window rebuilds the menu when another window (Settings, the
                // shortcuts sheet) is key, so a new key works before you click back.
                let keyIsMain = NSApp.keyWindow?.windowController is MainWindowController
                let front = NSApp.orderedWindows.first { $0.windowController is MainWindowController }
                if self.window?.isKeyWindow == true || (!keyIsMain && front === self.window) {
                    NSApp.mainMenu = MenuBuilder.build(commands: self.commands)
                }
            }
        }
        applyTheme()
        themeObserver = NotificationCenter.default.addObserver(forName: ThemeStore.didChange, object: nil, queue: .main) {
            [weak self] _ in MainActor.assumeIsolated { self?.applyTheme() }
        }
        measureTitlebar()
        installKeyMonitor()
        observe()
        sync()
    }

    /// Watches modifiers for the number hints. Number keys themselves are menu items.
    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self else { return event }
            if event.type == .flagsChanged {
                self.modifiersChanged(event.modifierFlags.intersection(.deviceIndependentFlagsMask))
                return event
            }
            if self.welcomeKey(event) { return nil }
            // Any key press means the user knows what they want; the hints go.
            self.setHints(nil)
            return event
        }
    }

    isolated deinit {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        if let themeObserver { NotificationCenter.default.removeObserver(themeObserver) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    /// Holding Folder 1's modifiers (⌘) numbers the folders; Tab 1's (⌃⌘) numbers the current folder's tabs.
    private func modifiersChanged(_ flags: NSEvent.ModifierFlags) {
        let folders = ShortcutRegistry.primary("folder.select.1")?.modifiers
        let tabs = ShortcutRegistry.primary("tab.select.1")?.modifiers
        let held = flags.intersection([.command, .shift, .option, .control])
        let kind: ShortcutHints.Kind? = held == folders ? .folders : held == tabs ? .tabs : nil
        guard window?.isKeyWindow == true else { return setHints(nil) }
        setHints(kind)
    }

    private func setHints(_ kind: ShortcutHints.Kind?) {
        guard hints.kind != kind else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { hints.kind = kind }
    }

    func windowDidResignKey(_ notification: Notification) { setHints(nil); workspace.isActive = false; updateBoardItem() }

    /// The AppKit side of the theme; SwiftUI views read it themselves.
    private func applyTheme() {
        let theme = ThemeStore.shared.theme
        window?.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
        window?.backgroundColor = theme.sidebar
        // Sidebar, header and the ground under the panes are one surface; the panes sit on it as cards.
        contentView?.layer?.backgroundColor = theme.sidebar.cgColor
        (splitController.splitView as? ThemedSplitView)?.needsDisplay = true
        terminalArea.themeChanged()
        // The board button's dot is drawn in the theme's amber.
        boardItemState = nil
        updateBoardItem()
    }

    private func measureTitlebar() {
        guard let window else { return }
        let height = window.frame.height - window.contentLayoutRect.height
        if headerLayout.titlebarHeight != height { headerLayout.titlebarHeight = height }
    }

    func windowDidResize(_ notification: Notification) { measureTitlebar(); onGeometryChanged?() }
    func windowDidMove(_ notification: Notification) { onGeometryChanged?() }
    func windowDidBecomeKey(_ notification: Notification) { onFocusWindow?(); updateBoardItem() }
    func windowDidEnterFullScreen(_ notification: Notification) { measureTitlebar() }
    func windowDidExitFullScreen(_ notification: Notification) { measureTitlebar() }

    // MARK: Model -> views

    private func observe() {
        withObservationTracking {
            _ = workspace.projects
            _ = workspace.selectedTabID
            _ = workspace.sessions
            _ = workspace.renamingTabID
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                self?.sync()
                self?.observe()
            }
        }
    }

    private func sync() {
        let tab = workspace.selectedTab
        // Renaming in the sidebar holds the focus; the terminal gets it back afterwards.
        let renaming = workspace.renamingTabID != nil
        let focusKey = renaming ? lastFocusKey : "\(tab?.id ?? "")/\(tab?.focusedPane ?? "")/\(tab?.zoomed ?? false)"
        let focusChanged = focusKey != lastFocusKey || (wasRenaming && !renaming)
        lastFocusKey = focusKey
        wasRenaming = renaming
        terminalArea.refresh(focus: focusChanged && paletteHost == nil && pickerHost == nil && welcomeHost == nil)

        if let tab {
            window?.title = workspace.title(for: tab)
            let s = workspace.sessions[tab.focusedPane]
            let dir = s?.place ?? ""
            window?.subtitle = [dir, s?.branch].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        } else {
            window?.title = "tern"
            window?.subtitle = ""
        }

        let empty = workspace.allTabs.isEmpty
        emptyState?.isHidden = !empty
        if empty && hadTabs && !workspace.keepsEmptyWindow {
            // Last pane closed: like any terminal, the window goes with it.
            window?.close()
        }
        hadTabs = !empty
        updateBoardItem()
        scheduleSave()
        onSync?()
    }

    private func scheduleSave() {
        // Session updates arrive several times a second; only layout changes need a write.
        // It goes out at once, to leave the CLI little room to change the layout meanwhile.
        if let saved = savedLayout, saved.0 == workspace.projects, saved.1 == workspace.selectedTabID { return }
        savedLayout = (workspace.projects, workspace.selectedTabID)
        guard !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.saveScheduled = false
            self?.workspace.save()
        }
    }

    func windowWillClose(_ notification: Notification) {
        for document in outputDocuments { document.close() }
        workspace.save()
        onWindowClosed?()
    }

    // MARK: Toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, .toggleSidebar, .init("new"), .init("board"), .sidebarTrackingSeparator]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if id.rawValue == "board" {
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Status Board"
            item.toolTip = ShortcutRegistry.hint("Status Board", "view.statusBoard")
            item.isBordered = true
            item.target = self
            item.action = #selector(statusBoardAction)
            boardItem = item
            boardItemState = nil
            updateBoardItem()
            return item
        }
        guard id.rawValue == "new" else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        item.image = NSImage(systemSymbolName: "folder.badge.plus", accessibilityDescription: "Open Folder")
        item.label = "Open Folder"
        item.toolTip = ShortcutRegistry.hint("Open Folder", "folder.open")
        item.isBordered = true
        item.target = self
        item.action = #selector(openFolderAction)
        return item
    }

    /// The system's sidebar button never reaches the delegate above; it gets its tooltip here.
    func toolbarWillAddItem(_ notification: Notification) {
        guard let item = notification.userInfo?["item"] as? NSToolbarItem else { return }
        retitle(item)
    }

    /// Tooltips that name the current keys, read again when a shortcut changes.
    private func retitle(_ item: NSToolbarItem) {
        switch item.itemIdentifier {
        case .toggleSidebar: item.toolTip = ShortcutRegistry.hint("Toggle Sidebar", "view.sidebar")
        case .init("new"): item.toolTip = ShortcutRegistry.hint("Open Folder", "folder.open")
        case .init("board"): boardItemState = nil; updateBoardItem()
        default: break
        }
    }

    @objc private func openFolderAction() { toggleFolderPicker() }
    @objc private func statusBoardAction() { toggleStatusBoard() }

    /// The Status Board in place of the folders, or back. With the sidebar hidden it shows the
    /// sidebar with the board in it rather than turning the board off out of sight.
    private func toggleStatusBoard() {
        guard let item = splitController.splitViewItems.first else { return }
        if item.isCollapsed {
            sidebarMode.board = true
            splitController.toggleSidebar(nil)
        } else {
            withAnimation(Motion.animation()) { sidebarMode.board.toggle() }
        }
        updateBoardItem()
    }

    /// The board's button: filled while the board is open, with an amber dot while a tab that
    /// isn't muted needs you.
    private func updateBoardItem() {
        guard let item = boardItem else { return }
        let state = (open: sidebarMode.board, waiting: workspace.needsYouCount > 0)
        if let last = boardItemState, last == state { return }
        boardItemState = state
        item.image = Self.boardImage(open: state.open, waiting: state.waiting)
        item.toolTip = ShortcutRegistry.hint(state.open ? "Show Folders" : "Status Board", "view.statusBoard")
            + (state.waiting ? "\nSomething needs you" : "")
    }

    /// The board icon with its dot, drawn wherever AppKit draws it: made outside the main actor,
    /// so it reads nothing of the app's state.
    nonisolated private static func dotted(_ symbol: NSImage, size: NSSize, dot: CGFloat, amber: NSColor) -> (NSRect) -> Bool {
        { rect in
            symbol.draw(in: NSRect(origin: .zero, size: size))
            amber.setFill()
            NSBezierPath(ovalIn: NSRect(x: rect.maxX - dot, y: rect.maxY - dot, width: dot, height: dot)).fill()
            return true
        }
    }

    static func boardImage(open: Bool, waiting: Bool) -> NSImage? {
        let name = open ? "rectangle.grid.1x2.fill" : "rectangle.grid.1x2"
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: "Status Board") else { return nil }
        guard waiting else { return symbol }
        // A template image can't keep the amber, so draw the symbol in the toolbar's ink and the
        // dot over its corner. The ink follows light and dark as it draws; the amber is the theme's now.
        let tinted = symbol.withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [.secondaryLabelColor])) ?? symbol
        let dot: CGFloat = 6
        let size = NSSize(width: symbol.size.width + dot / 2, height: symbol.size.height + dot / 2)
        let image = NSImage(size: size, flipped: false,
                            drawingHandler: dotted(tinted, size: symbol.size, dot: dot, amber: ThemeStore.shared.theme.amber))
        image.isTemplate = false
        image.accessibilityDescription = "Status Board, something needs you"
        return image
    }

    /// ⌘T: a tab in the current folder, or the picker when there's no folder yet.
    private func newTab(worktree: Bool? = nil) {
        guard workspace.currentProject != nil else { return showFolderPicker() }
        newSession { $0.newTabInCurrentProject(worktree: worktree) }
    }

    /// Creates a session, explaining if its worktree couldn't be made.
    private func newSession(_ make: (Workspace) -> Worktree.Failure?) {
        guard let failure = make(workspace), let window else { return }
        let alert = NSAlert()
        alert.messageText = "Couldn't create a worktree"
        alert.informativeText = failure.description
        alert.beginSheetModal(for: window)
    }

    private func showPresets() {
        showWorkflow(title: "Project Launch Presets", view: LaunchPresetsView(workspace: workspace) { [weak self] in self?.workflowWindow?.close() })
    }

    private func showRemote() {
        showWorkflow(title: "SSH Connection", view: RemoteSessionView(workspace: workspace) { [weak self] in self?.workflowWindow?.close() })
    }

    func showWorkflow<V: View>(title: String, view: V) {
        workflowWindow?.close()
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = title
        window.identifier = NSUserInterfaceItemIdentifier("tern.workflow")
        window.styleMask = [.titled, .closable]
        workflowWindow = NSWindowController(window: window)
        window.center()
        workflowWindow?.showWindow(nil)
    }

    // MARK: Commands (the keymap)

    /// Actions for the shortcuts declared in `ShortcutRegistry`, in menu order.
    private func makeCommands() -> [Command] {
        let w = workspace
        return [
            Command("app.secureKeyboard") {
                SecureKeyboard.shared.toggle()
                for item in NSApp.mainMenu?.items.first?.submenu?.items ?? [] where (item.representedObject as? Command)?.id == "app.secureKeyboard" {
                    item.state = SecureKeyboard.shared.enabled ? .on : .off
                }
            },
            Command("app.checkUpdates") { [weak self] in
                self?.onOpenUpdates?()
                self?.updates.checkAll()
            },
            Command("app.settings") { [weak self] in self?.onOpenSettings?() },
            Command("settings.quick") { [weak self] in self?.showQuickSettings() },
            Command("app.welcome") { [weak self] in self?.showWelcome() },
            Command("help.shortcuts") { [weak self] in
                self?.showWorkflow(title: "Keyboard Shortcuts", view: ShortcutSheet { [weak self] in self?.workflowWindow?.close() })
            },
            Command("window.new") { [weak self] in self?.onNewWindow?() },
            Command("window.close") { [weak self] in self?.window?.performClose(nil) },
            Command("tab.toNewWindow") { [weak self] in self?.onMoveTab?(true) },
            Command("tab.toNextWindow") { [weak self] in self?.onMoveTab?(false) },
            Command("pane.toNewWindow") { [weak self] in
                self?.workspace.detachPane(); self?.onMoveTab?(true)
            },
            Command("folder.open") { [weak self] in self?.toggleFolderPicker() },
            Command("folder.presets") { [weak self] in self?.showPresets() },
            Command("remote.ssh") { [weak self] in self?.showRemote() },
            Command("tab.new") { [weak self] in self?.newTab() },
            Command("tab.newAtRoot") { [weak self] in
                self?.newSession { $0.newTabInCurrentProject(worktree: false, projectRoot: true) }
            },
            Command("edit.pasteImagePath") { [weak self] in self?.terminalArea.focusedTerminal()?.pasteImagePath(nil) },
            Command("file.openSelected") { [weak self] in self?.terminalArea.focusedTerminal()?.openSelectedFile(nil) },
            Command("tab.newWorktree") { [weak self] in self?.newTab(worktree: true) },
            Command("folder.browse") { [weak self] in self?.browseForFolder() },
            Command("pane.splitRight") { w.split(.horizontal) },
            Command("pane.splitDown") { w.split(.vertical) },
            Command("tab.markUnread") {
                if let tab = w.selectedTab { w.markUnread(tab.id) }
            },
            {
                let mute = Command("tab.mute") {
                    if let tab = w.selectedTab { w.setMuted(tab.id, !tab.muted) }
                }
                mute.currentTitle = { w.selectedTab?.muted == true ? "Unmute Tab" : "Mute Tab" }
                return mute
            }(),
            Command("tab.rename") { [weak self] in
                if let id = w.selectedTabID { self?.rename(tabID: id) }
            },
            Command("tab.detach") { [weak self] in
                guard let self, let id = self.workspace.selectedTabID else { return }
                self.workspace.detachTab(id)
            },
            Command("tab.detached") { [weak self] in
                guard let self else { return }
                let owned = self.ownedPanes()
                self.showWorkflow(title: "Detached Sessions", view: DetachedSessionsView(sessions: self.workspace.sessions.values.filter { !owned.contains($0.id) }.sorted { $0.id < $1.id }) { [weak self] id in self?.onReattach?(id) })
            },
            Command("tab.reopen") { w.reopenClosedTab() },
            Command("pane.close") { [weak self] in self?.closeFocusedPane() },
            Command("tab.close") { [weak self] in
                if let id = w.selectedTabID { self?.closeTab(id) }
            },
            Command("folder.close") { [weak self] in
                if let path = w.currentProject?.path { self?.closeFolder(path) }
            },

            Command("app.reloadConfig") { ConfigStore.shared.reload(force: true); GhosttyApp.shared.applyTheme() },
            Command("daemon.restart") { [weak self] in self?.confirmDaemonRestart(force: true) },

            Command("prompt.previous") { [weak self] in self?.terminalArea.focusedTerminal()?.performBinding("jump_to_prompt:-1") },
            Command("prompt.next") { [weak self] in self?.terminalArea.focusedTerminal()?.performBinding("jump_to_prompt:1") },
            Command("output.copyLast") { [weak self] in self?.showOutput(lastCommand: true, copy: true) },
            Command("output.selectLast") { [weak self] in self?.showOutput(lastCommand: true) },
            Command("output.export") { [weak self] in self?.showOutput(lastCommand: false) },
            Command("search.advanced") { [weak self] in self?.searchOutput(all: false) },
            Command("search.all") { [weak self] in self?.searchOutput(all: true) },
            Command("search.find") { [weak self] in self?.terminalArea.find() },
            Command("search.next") { [weak self] in self?.terminalArea.findNext() },
            Command("search.previous") { [weak self] in self?.terminalArea.findNext(previous: true) },
            Command("search.useSelection") { [weak self] in
                self?.terminalArea.focusedTerminal()?.performBinding("search_selection")
            },
            Command("terminal.clear") { [weak self] in
                self?.terminalArea.focusedTerminal()?.performBinding("clear_screen")
            },

            Command("palette.toggle") { [weak self] in self?.togglePalette() },
            Command("view.sidebar") { [weak self] in
                self?.splitController.toggleSidebar(nil)
            },
            Command("view.statusBoard") { [weak self] in self?.toggleStatusBoard() },
            Command("tab.moveEarlier") { w.shiftTab(-1) },
            Command("tab.moveLater") { w.shiftTab(1) },
            Command("pane.swapPrevious") { w.swapPane(-1) },
            Command("pane.swapNext") { w.swapPane(1) },
            Command("pane.toNewTab") { w.detachPane() },
            Command("pane.toNextTab") { w.movePaneToNextTab() },
            Command("pane.equalize") { w.equalizePanes() },
            Command("pane.widen") { w.resizePane(axis: .horizontal, delta: 0.05) },
            Command("pane.narrow") { w.resizePane(axis: .horizontal, delta: -0.05) },
            Command("pane.taller") { w.resizePane(axis: .vertical, delta: 0.05) },
            Command("pane.shorter") { w.resizePane(axis: .vertical, delta: -0.05) },
            // ⌘↩ also opens the picker's choice in a worktree: the menu sees the key before the picker does.
            Command("pane.zoom") { [weak self] in
                if let picker = self?.picker { picker.submit(worktree: true) } else { w.toggleZoom() }
            },
            Command("text.bigger") { [weak self] in
                self?.terminalArea.focusedTerminal()?.performBinding("increase_font_size:1")
            },
            Command("text.smaller") { [weak self] in
                self?.terminalArea.focusedTerminal()?.performBinding("decrease_font_size:1")
            },
            Command("text.reset") { [weak self] in
                self?.terminalArea.focusedTerminal()?.performBinding("reset_font_size")
            },

            Command("attention.next") { [weak self] in
                if let jump = self?.onNextAttention { jump(false) }
                else if !w.jumpToNextUnread() { NSSound.beep() }
            },
            Command("attention.previous") { [weak self] in
                if let jump = self?.onNextAttention { jump(true) }
                else if !w.jumpToNextUnread(backward: true) { NSSound.beep() }
            },
            Command("tab.next") { w.cycleTab(1) },
            Command("tab.previous") { w.cycleTab(-1) },
            Command("folder.next") { w.cycleFolder(1) },
            Command("folder.previous") { w.cycleFolder(-1) },
        ]
        + (1...9).map { n in Command("folder.select.\(n)") { w.selectFolder(index: n - 1) } }
        + (1...9).map { n in Command("tab.select.\(n)") { w.selectTabInFolder(index: n - 1) } }
        + [
            Command("pane.focusLeft") { w.moveFocus(.left) },
            Command("pane.focusRight") { w.moveFocus(.right) },
            Command("pane.focusUp") { w.moveFocus(.up) },
            Command("pane.focusDown") { w.moveFocus(.down) },
            Command("pane.next") { w.cyclePane(1) },
            Command("pane.previous") { w.cyclePane(-1) },
        ]
        // Palette-only: "theme" finds them all.
        + (Theme.builtIn(dark: ThemeStore.systemIsDark).map { ($0.id, $0.name) } + [("ghostty", "Ghostty Colours")]).map { id, name in
            Command(id: "theme.\(id)", title: "Theme: \(name)", menu: "View", inMenu: false) {
                Prefs.defaults.set(id, forKey: Prefs.theme)
            }
        }
        // Each agent's own updater, whether or not tern has seen a newer version yet.
        + [("claude", "Claude Code"), ("codex", "Codex")].map { agent, name in
            Command(id: "agent.update.\(agent)", title: "Update \(name)", menu: "tern", inMenu: false) { [weak self] in
                self?.updates.runAgent(agent)
            }
        }
        + [
            Command(id: "app.installUpdate", title: "Restart to Update tern", menu: "tern", inMenu: false) { [weak self] in
                guard let self else { return }
                if self.updates.app.phase == .ready { self.updates.perform(.installApp) }
                else { self.onOpenUpdates?(); self.updates.checkAll() }
            },
        ]
        // For the debug harness, which can't hold a modifier down.
        + (ProcessInfo.processInfo.environment["TERN_DEBUG"] == "1" ? [
            Command(id: "debug.hints.folders", title: "Debug Hints Folders", menu: "Navigate", inMenu: false, inPalette: false) { [weak self] in self?.setHints(.folders) },
            Command(id: "debug.hints.tabs", title: "Debug Hints Tabs", menu: "Navigate", inMenu: false, inPalette: false) { [weak self] in self?.setHints(.tabs) },
            Command(id: "debug.hints.off", title: "Debug Hints Off", menu: "Navigate", inMenu: false, inPalette: false) { [weak self] in self?.setHints(nil) },
            // Stand-in updaters, so the update rows can be tried without touching the real agents.
            Command(id: "debug.update.ok", title: "Debug Update OK", menu: "tern", inMenu: false, inPalette: false) { [weak self] in
                self?.updates.runner.start(agent: "codex", command: "echo Updating Codex; sleep 8; echo Done")
            },
            Command(id: "debug.update.fail", title: "Debug Update Fail", menu: "tern", inMenu: false, inPalette: false) { [weak self] in
                self?.updates.runner.start(agent: "claude", command: "echo 'Error: permission denied'; exit 2")
            },
            Command(id: "debug.update.prompt", title: "Debug Update Prompt", menu: "tern", inMenu: false, inPalette: false) { [weak self] in
                self?.updates.runner.start(agent: "codex", command: "printf 'Replace the existing install? [y/N] '; read answer; echo \"got $answer\"")
            },
        ] : [])
    }

    /// The empty card names the Open Folder shortcut as it's currently bound, and steps back
    /// while the picker is over it. Toolbar tooltips follow the same bindings.
    private func updateEmptyState() {
        emptyHost?.rootView = EmptyState(shortcut: ShortcutRegistry.label("folder.open"), quiet: pickerHost != nil)
        for item in window?.toolbar?.items ?? [] { retitle(item) }
    }

    // MARK: Palette

    /// The palette in its settings mode: theme, text size, cursor and the rest, changed in place.
    func showQuickSettings() {
        if paletteHost != nil { closePalette() }
        togglePalette(settings: true)
    }

    func togglePalette(settings: Bool = false) {
        if paletteHost != nil {
            closePalette()
            return
        }
        closeFolderPicker()
        removeWelcome()
        guard let contentView = window?.contentView else { return }
        var items = commands.filter(\.inPalette).map { c in
            PaletteItem(title: c.title, subtitle: "", shortcut: c.shortcutLabel, symbol: c.symbol, action: c.action,
                        commandID: ShortcutRegistry.spec(c.id) == nil ? nil : c.id)
        }
        let tabs = workspace.allTabs
        let sessions = paletteSessions?() ?? tabs.map { tab in
            let s = workspace.sessions[tab.focusedPane]
            let folder = workspace.project(containing: tab.id)?.name
            let where_ = [folder, workspace.strayCwd(tab), s?.branch].compactMap { $0 }.joined(separator: " · ")
            return PaletteItem.session(
                tab, in: workspace, subtitle: where_,
                symbol: Workspace.agents.contains(s?.process ?? "") ? "sparkles" : "terminal",
                action: { [weak self] in self?.workspace.select(tab.id) })
        }
        items = sessions + items

        let quick = QuickSetting.all(
            openSettings: { [weak self] in self?.onOpenSettings?() },
            settingsShortcut: commands.first { $0.title == "Settings…" }?.shortcutLabel ?? "")
        let host = NSHostingView(rootView: CommandPaletteView(items: items, settings: quick, startInSettings: settings,
                                                              dismiss: { [weak self] in self?.closePalette() }))
        window?.makeFirstResponder(nil)
        host.frame = contentView.bounds
        host.autoresizingMask = [.width, .height]
        contentView.addSubview(host)
        paletteHost = host
    }

    private func closePalette() {
        if let host = paletteHost {
            Motion.animate(0.12, { host.animator().alphaValue = 0 }) { host.removeFromSuperview() }
        }
        paletteHost = nil
        lastFocusKey = ""
        sync()
    }

    // MARK: Folder picker

    func toggleFolderPicker() {
        if pickerHost != nil { closeFolderPicker() } else { showFolderPicker() }
    }

    func showFolderPicker() {
        guard pickerHost == nil, let contentView = window?.contentView else { return }
        if paletteHost != nil { closePalette() }
        removeWelcome()
        let model = FolderPickerModel(workspace: workspace)
        model.onDismiss = { [weak self] in self?.closeFolderPicker() }
        model.onOpen = { [weak self] path, worktree in
            self?.closeFolderPicker()
            self?.newSession { $0.openFolder(path, worktree: worktree) }
        }
        model.onSignIn = { [weak self] host in
            self?.closeFolderPicker()
            self?.workspace.run(DeviceCenter.shared.signInCommand(host), in: NSHomeDirectory())
        }
        let host = NSHostingView(rootView: FolderPickerView(model: model))
        // The terminal lets go of the keyboard, or it can keep it from the picker's field.
        window?.makeFirstResponder(nil)
        host.frame = contentView.bounds
        host.autoresizingMask = [.width, .height]
        contentView.addSubview(host)
        pickerHost = host
        picker = model
        updateEmptyState()
    }

    private func closeFolderPicker() {
        guard pickerHost != nil else { return }
        pickerHost?.removeFromSuperview()
        pickerHost = nil
        picker = nil
        updateEmptyState()
        lastFocusKey = ""
        sync()
    }

    // MARK: Welcome

    /// The Welcome, over the content as the picker is. Closing it opens the picker when the
    /// window has no tabs yet, as launch would have.
    func showWelcome() {
        guard welcomeHost == nil, let contentView = window?.contentView else { return }
        if paletteHost != nil { closePalette() }
        closeFolderPicker()
        let model = WelcomeModel()
        model.onClose = { [weak self] in
            guard let self else { return }
            self.removeWelcome()
            if self.workspace.allTabs.isEmpty { self.showFolderPicker() }
        }
        let host = NSHostingView(rootView: WelcomeView(model: model, hooks: hooks, updates: updates))
        window?.makeFirstResponder(nil)
        host.frame = contentView.bounds
        host.autoresizingMask = [.width, .height]
        contentView.addSubview(host)
        welcomeHost = host
        welcome = model
    }

    private func removeWelcome() {
        guard let host = welcomeHost else { return }
        Motion.animate(0.12, { host.animator().alphaValue = 0 }) { host.removeFromSuperview() }
        welcomeHost = nil
        welcome = nil
        lastFocusKey = ""
        sync()
    }

    /// ↩ continues and Esc closes while the Welcome is up; it has no field to take them. ⌘W
    /// closes only the card. Another ⌘ or ⌃ key closes it and goes on to its command, so nothing
    /// changes out of sight behind the card.
    private func welcomeKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.window === window else { return false }
        if welcomeReturnHeld {
            if event.isARepeat, event.keyCode == 36 || event.keyCode == 76 { return true }
            welcomeReturnHeld = false
        }
        guard let welcome else { return false }
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        if mods == .command, event.charactersIgnoringModifiers?.lowercased() == "w" {
            if !event.isARepeat { welcome.close() }
            return true
        }
        guard mods.isEmpty else {
            if !mods.isDisjoint(with: [.command, .control]) { removeWelcome() }
            return false
        }
        switch event.keyCode {
        // A held key doesn't run through the steps and into the folder picker.
        case 36, 76:
            guard !event.isARepeat else { return true }
            if welcome.isLast { welcomeReturnHeld = true }
            welcome.next()
        case 53: if !event.isARepeat { welcome.close() }
        default: return false
        }
        return true
    }

    // MARK: Actions

    private func browseForFolder() {
        closeFolderPicker()
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Open"
        panel.message = "Choose a folder"
        guard let window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.workspace.openFolder(url.path)
        }
    }

    private func closeFolder(_ path: String) {
        guard let project = workspace.project(at: path) else { return }
        confirmClose(panes: project.tabs.flatMap(\.root.panes))
    }

    /// Edits the tab's name in place in the sidebar.
    private func rename(tabID: String) {
        guard let tab = workspace.allTabs.first(where: { $0.id == tabID }) else { return }
        if splitController.splitViewItems.first?.isCollapsed == true { splitController.toggleSidebar(nil) }
        // The name is edited in the tab's sidebar row, which the Status Board hides.
        if sidebarMode.board {
            sidebarMode.board = false
            updateBoardItem()
        }
        if let project = workspace.projects.first(where: { $0.tabs.contains { $0.id == tab.id } }), project.collapsed {
            workspace.setCollapsed(project.path, false)
        }
        workspace.select(tab.id)
        workspace.renamingTabID = tab.id
    }

    // MARK: ternd

    /// After installing a new build, the old ternd keeps running under launchd until
    /// it's restarted: offer that, since restarting ends what runs in the tabs.
    /// An incompatible ternd gets a sheet as well as the sidebar row: tabs can misbehave until it restarts.
    func checkDaemon() {
        updates.checkDaemon { [weak self] status in
            guard status.running, !status.compatible else { return }
            self?.offerDaemonRestart()
        }
    }

    private func offerDaemonRestart() {
        let alert = NSAlert()
        alert.messageText = "ternd needs a restart"
        alert.informativeText = "tern's background service is from an older tern and may not understand this one, so tabs can misbehave until it restarts."
            + " Restarting ends the programs running in your tabs. Their screens come back, and Claude Code and Codex conversations resume."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Restart")
        alert.addButton(withTitle: "Later")
        presentSheet(alert) { [weak self] response in
            if response == .alertFirstButtonReturn { self?.updates.restartDaemonNow() }
        }
    }

    /// Restart ternd from the card or the palette. With programs running, the sheet names them.
    func confirmDaemonRestart(force: Bool = false, then restart: (() -> Void)? = nil) {
        let programs = updates.busy
        let restart = restart ?? { [weak self] in self?.updates.restartDaemonNow() }
        guard !programs.isEmpty else {
            if force || updates.daemon?.current == false { restart() }
            return
        }
        let alert = NSAlert()
        alert.messageText = "Restart ternd?"
        alert.informativeText = "This ends \(programs.count == 1 ? "1 running program" : "\(programs.count) running programs"): "
            + programs.formatted(.list(type: .and)) + ". Their screens come back, and Claude Code and Codex conversations resume."
        alert.addButton(withTitle: "Restart")
        alert.addButton(withTitle: "Cancel")
        presentSheet(alert) { response in
            if response == .alertFirstButtonReturn { restart() }
        }
    }

    /// A closed tab leaves its worktree behind: offer to remove it, branch kept.
    func offerWorktreeRemoval(_ path: String) {
        guard !(worktreeInUse?(path) ?? workspace.usesWorktree(path)) else { return }
        guard FileManager.default.fileExists(atPath: path) else { return }
        let name = URL(fileURLWithPath: path).lastPathComponent
        let changes = Worktree.changes(in: path)
        let branch = Worktree.branch(of: path).map { "Branch \($0) is kept." } ?? ""
        let alert = NSAlert()
        alert.messageText = "Remove worktree \(name)?"
        if changes.isEmpty {
            alert.informativeText = "It has no uncommitted changes. \(branch)"
            alert.addButton(withTitle: "Remove")
            alert.addButton(withTitle: "Keep")
        } else {
            let n = changes.count
            alert.informativeText = "It has \(n) uncommitted change\(n == 1 ? "" : "s"), which removing it deletes. \(branch)"
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Keep")
            alert.addButton(withTitle: "Remove Anyway")
            alert.buttons[1].hasDestructiveAction = true
        }
        let removeButton: NSApplication.ModalResponse = changes.isEmpty ? .alertFirstButtonReturn : .alertSecondButtonReturn
        presentSheet(alert) { [weak self] response in
            guard response == removeButton, let self,
                  !(self.worktreeInUse?(path) ?? self.workspace.usesWorktree(path)) else { return }
            if let failure = Worktree.remove(path, force: !changes.isEmpty) {
                self.showError("Couldn't remove the worktree", failure.description)
            }
        }
    }

    /// Shows an alert once any sheet already up (say, the close confirmation) has gone.
    private func presentSheet(_ alert: NSAlert, then handler: @escaping (NSApplication.ModalResponse) -> Void) {
        // The last tab closing takes the window with it, so there's nothing to attach to.
        guard let window, !workspace.allTabs.isEmpty else {
            NSApp.activate()
            return handler(alert.runModal())
        }
        guard window.attachedSheet == nil else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.presentSheet(alert, then: handler) }
            return
        }
        alert.beginSheetModal(for: window, completionHandler: handler)
    }

    func showError(_ title: String, _ detail: String) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.beginSheetModal(for: window)
    }

    private func closeFocusedPane() {
        guard let tab = workspace.selectedTab else { return }
        confirmClose(panes: [tab.focusedPane])
    }

    private func closeTab(_ id: String) {
        guard let tab = workspace.allTabs.first(where: { $0.id == id }) else { return }
        confirmClose(panes: tab.root.panes, tabID: id)
    }

    /// Ends sessions, asking first if any of them is running something.
    private func confirmClose(panes: [String], tabID: String? = nil) {
        let busy = panes.compactMap { workspace.sessions[$0]?.process }.filter { !Workspace.shells.contains($0) }
        let close = { [weak self] in
            if let tabID { self?.workspace.rememberClosedTab(tabID) }
            else if let tab = self?.workspace.selectedTab, tab.root.panes == panes { self?.workspace.rememberClosedTab(tab.id) }
            for pane in panes {
                TernClient.kill(pane, host: self?.workspace.host(pane: pane))
                self?.workspace.removePane(pane)
            }
        }
        guard !busy.isEmpty, let window else { return close() }
        let alert = NSAlert()
        alert.messageText = panes.count == 1 ? "Close this pane?" : "Close \(panes.count) panes?"
        alert.informativeText = "\(busy.joined(separator: ", ")) is still running and will be stopped."
        alert.addButton(withTitle: "Close")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn { close() }
        }
    }
}

/// The card shown with no tabs: tern's mark, dimmed with its cursor lit, and the way to start.
/// With the folder picker open over it, only the card stays, so the hint isn't said twice.
private struct EmptyState: View {
    var shortcut = ""
    var quiet = false

    var body: some View {
        VStack(spacing: 14) {
            TernLogo(unitsOpacity: Ink.faint)
                .frame(width: 64, height: 64)
            VStack(spacing: 8) {
                Text("Open a folder to start")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
                if !shortcut.isEmpty {
                    HStack(spacing: 6) {
                        KeyCaps(label: shortcut)
                        Text("open a folder")
                    }
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                }
            }
        }
        .opacity(quiet ? 0 : 1)
        .accessibilityHidden(quiet)
        .animation(Motion.animation(), value: quiet)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            let card = RoundedRectangle(cornerRadius: PaneCard.radius, style: .continuous)
            card.fill(Palette.terminal).overlay(card.strokeBorder(Palette.border))
        }
        .themedText()
    }
}

/// Sidebar and content share one ground, so the divider takes its colour and the pane cards'
/// outlines draw the edge.
final class ThemedSplitView: NSSplitView {
    override var dividerColor: NSColor { ThemeStore.shared.theme.sidebar }

    override func drawDivider(in rect: NSRect) {
        dividerColor.setFill()
        rect.fill()
    }
}
