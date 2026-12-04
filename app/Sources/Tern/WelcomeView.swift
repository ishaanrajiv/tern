import AppKit
import SwiftUI

/// The first-run Welcome: a short card over the main window's content, shown once to anyone who
/// hasn't seen it and from Help → Welcome to tern any time. It changes nothing on its own: the
/// theme applies when picked, hooks install and macOS asks about notifications only on a click.
@Observable
final class WelcomeModel {
    enum Step: Int, CaseIterable {
        case hello, look, agents, keys
    }

    private(set) var step = Step.hello
    /// Back, forward, or the same step: for the transition's direction.
    private(set) var forward = true
    @ObservationIgnored var onClose: (() -> Void)?

    var isFirst: Bool { step == Step.allCases.first }
    var isLast: Bool { step == Step.allCases.last }

    /// ↩ and Continue: the next step, or close on the last.
    func next() {
        guard let following = Step(rawValue: step.rawValue + 1) else { return close() }
        forward = true
        step = following
    }

    func back() {
        guard let previous = Step(rawValue: step.rawValue - 1) else { return }
        forward = false
        step = previous
    }

    /// Esc, Skip and Start.
    func close() { onClose?() }

    /// Whether to show it at launch: once, and never for a private test instance (whose settings
    /// start empty at every launch) or the debug harness.
    static func showsAtLaunch(environment: [String: String], defaults: UserDefaults) -> Bool {
        environment["TERN_RUNTIME_DIR"] == nil && environment["TERN_DEBUG"] != "1" && !defaults.bool(forKey: Prefs.welcomeSeen)
    }
}

struct WelcomeView: View {
    let model: WelcomeModel
    let hooks: AgentHooks
    let updates: UpdateCenter

    static let width: CGFloat = 600

    var body: some View {
        ZStack {
            // Holds clicks, so the window behind waits; Esc or Skip closes.
            Color.black.opacity(0.25)
                .contentShape(Rectangle())
                .onTapGesture {}
                .accessibilityHidden(true)

            VStack(spacing: 0) {
                ZStack(alignment: .topLeading) {
                    page
                        .id(model.step)
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .offset(x: model.forward ? 16 : -16)),
                            removal: .opacity))
                }
                .padding(.horizontal, 32)
                .padding(.top, 30)
                .padding(.bottom, 22)
                .frame(maxWidth: .infinity, minHeight: 340, alignment: .topLeading)
                .clipped()

                Rectangle().fill(Palette.border).frame(height: 1)
                footer
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
            }
            .frame(width: Self.width)
            .background(Palette.sidebar, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.border))
            .shadow(color: .black.opacity(0.3), radius: 30, y: 12)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityLabel("Welcome to tern")
        }
        .animation(Motion.animation(), value: model.step)
        .toggleStyle(TernSwitchStyle())
        .buttonStyle(QuietButtonStyle())
        .tint(Palette.amber)
        .themedText()
    }

    @ViewBuilder private var page: some View {
        switch model.step {
        case .hello: HelloPage()
        case .look: LookPage()
        case .agents: AgentsPage(hooks: hooks, updates: updates)
        case .keys: KeysPage()
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            StepDots(step: model.step)
            Spacer(minLength: 12)
            if !model.isLast {
                Button("Skip") { model.close() }
                    .buttonStyle(LinkButtonStyle())
                    .help("Close the Welcome (Esc). Help → Welcome to tern brings it back.")
                    .padding(.trailing, 6)
            }
            if !model.isFirst {
                Button("Back") { model.back() }
            }
            Button(model.isLast ? "Start" : "Continue") { model.next() }
                .buttonStyle(AmberButtonStyle())
                .help(model.isLast ? "Close the Welcome (↩)" : "Next (↩)")
        }
    }
}

/// The Welcome's one way forward, in the accent.
private struct AmberButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Palette.onAmber)
            .padding(.horizontal, 14)
            .frame(minWidth: 84, minHeight: 26)
            .background(Palette.amber.opacity(configuration.isPressed ? 0.8 : 1), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
    }
}

/// Where you are: one short bar a step, the current one lit and longer.
private struct StepDots: View {
    let step: WelcomeModel.Step

    var body: some View {
        HStack(spacing: 5) {
            ForEach(WelcomeModel.Step.allCases, id: \.self) { s in
                Capsule(style: .continuous)
                    .fill(s == step ? Palette.lit : Palette.ring)
                    .frame(width: s == step ? 16 : 6, height: 6)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(step.rawValue + 1) of \(WelcomeModel.Step.allCases.count)")
    }
}

/// A step's title and a line under it.
private struct PageHeading: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 20, weight: .semibold))
                .kerning(-0.3)
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: Steps

private struct HelloPage: View {
    var body: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 0)
            TernLogo().frame(width: 72, height: 72)
            VStack(spacing: 8) {
                Text("Welcome to tern")
                    .font(.system(size: 22, weight: .semibold))
                    .kerning(-0.4)
                    .accessibilityAddTraits(.isHeader)
                Text("A terminal built around coding agents. The sidebar shows which agent needs you, and sessions survive quitting the app.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 400)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 288)
    }
}

private struct LookPage: View {
    @AppStorage(Prefs.theme, store: Prefs.defaults) private var theme = Theme.defaultID

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeading(title: "Pick a look", subtitle: "It applies to the sidebar and the terminal. Settings → Appearance changes it later.")
            ThemeGrid(selection: $theme)
            Text(ThemeGrid.note(for: theme))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }
    }
}

private struct AgentsPage: View {
    let hooks: AgentHooks
    let updates: UpdateCenter

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageHeading(title: "Connect your agents",
                        subtitle: "Hooks tell tern when Claude Code or Codex is working, waiting on you, or done. Nothing changes until you click Set Up.")
            HStack(alignment: .top, spacing: 12) {
                AgentCard(hooks: hooks, agent: "claude", updates: updates)
                AgentCard(hooks: hooks, agent: "codex", updates: updates)
            }
            if let error = hooks.error {
                Text(error).font(.system(size: 11.5)).foregroundStyle(Palette.errorText).textSelection(.enabled)
            }
            NotificationsCard()
        }
        .onAppear { hooks.refresh() }
    }
}

/// Whether tern may show banners, and the one button that changes it.
private struct NotificationsCard: View {
    private let permission = NotificationPermission.shared

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        HStack(spacing: 10) {
            Image(systemName: "bell")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.text2)
                .frame(width: 28, height: 28)
                .background(Palette.chip, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("Notifications").font(.system(size: 13, weight: .semibold))
                    HStack(spacing: 5) {
                        CursorPill().fill(permission.authorized ? Palette.fine : Palette.ring).frame(width: 8, height: 5)
                        Text(permission.authorized ? "On" : permission.denied ? "Off" : "Not asked yet")
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(permission.authorized ? Palette.fine : Palette.text2)
                }
                Text(permission.denied
                     ? "macOS has them off for tern. Turn them on in System Settings."
                     : "A banner when an agent needs you, fails or finishes in a tab you aren't looking at.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if permission.denied {
                Button("Open Notification Settings") { permission.openSystemSettings() }
            } else if !permission.authorized {
                Button("Turn On…") { permission.request() }
                    .buttonStyle(LitButtonStyle())
                    .help("macOS asks whether tern may show notifications")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.terminal.opacity(0.5), in: shape)
        .overlay(shape.strokeBorder(Palette.border))
        .onAppear { permission.refresh() }
    }
}

private struct KeysPage: View {
    /// Read so a changed shortcut shows.
    @State private var revision = 0

    private static let rows: [(id: String, title: String, detail: String)] = [
        ("folder.open", "Open a folder", "Recent folders and repositories, by name or path."),
        ("attention.next", "Next tab that needs you", "Jumps to an agent that's waiting, failed or done."),
        ("palette.toggle", "Command palette", "Every command, every tab, and quick settings."),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeading(title: "A few keys worth knowing")
            VStack(spacing: 0) {
                ForEach(Self.rows, id: \.id) { row in
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.title).font(.system(size: 13))
                            Text(row.detail).font(.system(size: 11.5)).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 12)
                        let label = ShortcutRegistry.label(row.id)
                        if label.isEmpty {
                            Text("No shortcut").font(.system(size: 11.5)).foregroundStyle(.tertiary)
                        } else {
                            KeyCaps(label: label, size: 12)
                        }
                    }
                    .padding(.vertical, 11)
                    .overlay(alignment: .top) { Rectangle().fill(Palette.border).frame(height: 1) }
                }
            }
            .id(revision)
            Text("Help → Welcome to tern opens this again.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }
        .onReceive(NotificationCenter.default.publisher(for: TerminalPreferences.didChange)) { _ in revision += 1 }
    }
}
