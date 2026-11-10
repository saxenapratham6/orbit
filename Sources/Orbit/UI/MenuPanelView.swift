import SwiftUI
import AppKit

/// The panel that drops down from the menu-bar icon.
struct MenuPanelView: View {
    @EnvironmentObject var state: PanelState
    @EnvironmentObject var engine: ReminderEngine
    @EnvironmentObject var vault: VaultModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 8) {
                tile("Files", "doc.zipper", Tab.files.tint) { go(.files) }
                tile(vault.state == .unlocked ? "Unlocked" : "Vault", vault.state == .unlocked ? "lock.open" : "lock.shield", Tab.vault.tint) { go(.vault) }
                tile("Reminders", "checklist", Tab.reminders.tint) { go(.reminders) }
                tile("Jobs", "briefcase", Tab.jobs.tint) { go(.jobs) }
                tile("Settings", "gearshape", Color(white: 0.75)) { go(.settings) }
            }
            HStack(spacing: 8) {
                Button { state.actions.syncNow() } label: {
                    HStack(spacing: 8) {
                        if engine.syncing { ProgressView().controlSize(.small).tint(.black) } else { Image(systemName: "sparkles") }
                        Text(engine.syncing ? "Syncing…" : "Sync Reminders").fontWeight(.bold)
                    }
                    .frame(maxWidth: .infinity).frame(height: 44)
                    .background(Capsule().fill(LinearGradient(colors: [Color(red: 0.45, green: 0.9, blue: 0.55), Color(red: 0.3, green: 0.78, blue: 0.42)],
                                                              startPoint: .top, endPoint: .bottom)))
                    .foregroundStyle(Color.black)
                }
                .buttonStyle(.plain)
                .disabled(engine.syncing)
                Button { vault.state == .unlocked ? vault.lock() : go(.vault) } label: {
                    Label(vault.state == .unlocked ? "Lock" : "Unlock", systemImage: vault.state == .unlocked ? "lock" : "touchid")
                        .fontWeight(.semibold)
                        .frame(width: 110, height: 44)
                        .background(Capsule().fill(Color.white.opacity(0.1)))
                }
                .buttonStyle(.plain)
            }
            Divider().overlay(Color.white.opacity(0.2))
            VStack(alignment: .leading, spacing: 2) {
                row(state.visible ? "Hide Widget" : "Show Widget", state.visible ? "rectangle.bottomhalf.inset.filled" : "rectangle.inset.filled", "⌥⌘O") {
                    state.actions.toggleVisible()
                }
                row(state.collapsedStyle == .bubble ? "Show as Pill" : "Shrink to Bubble",
                    state.collapsedStyle == .bubble ? "capsule" : "circle.dashed", nil) {
                    state.collapsedStyle = state.collapsedStyle == .bubble ? .pill : .bubble
                    state.collapse()
                }
                row("Open Full Panel", "macwindow", "⌥⌘E") { go(state.tab) }
                row("Reset Widget Position", "arrow.down.to.line", nil) { state.actions.resetPosition() }
                row("Open Reminders App", "list.bullet", nil) {
                    NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Reminders.app"))
                }
                row("Settings…", "gearshape", nil) { go(.settings) }
                row("Quit Orbit", "power", "⌘Q") { state.actions.quit() }
            }
        }
        .padding(16)
        .frame(width: 340)
        .background(Color(red: 0.09, green: 0.09, blue: 0.11))
        .foregroundStyle(Color.white)
        .environment(\.colorScheme, .dark)
    }

    private var header: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(AngularGradient(colors: [Tab.reminders.tint, Tab.vault.tint, Tab.files.tint, Tab.reminders.tint], center: .center))
                Image(systemName: "circle.circle").font(.system(size: 30, weight: .bold))
            }
            .frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 4) {
                Text(engine.nextUp?.title ?? "All caught up").font(.system(size: 15, weight: .bold)).lineLimit(2)
                Text(engine.nextUp?.due.map { "Due " + $0.formatted(.relative(presentation: .named)) }
                     ?? engine.lastSync.map { "Checked " + $0.formatted(.relative(presentation: .named)) } ?? "Orbit")
                    .font(.system(size: 12)).foregroundStyle(Color.dim)
                HStack(spacing: 6) {
                    chip(vault.state == .unlocked ? "Vault open" : "Vault locked", vault.state == .unlocked ? .orange : Tab.vault.tint)
                    chip("\(engine.recent.count) reminders", Tab.reminders.tint)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.07)))
    }

    private func chip(_ text: String, _ tint: Color) -> some View {
        Text(text).font(.system(size: 10, weight: .bold))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(tint.opacity(0.3)))
    }

    private func tile(_ title: String, _ icon: String, _ tint: Color, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 18, weight: .semibold)).foregroundStyle(tint)
                Text(title).font(.system(size: 11, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity).frame(height: 64)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.08)))
        }
        .buttonStyle(HoverButtonStyle())
    }

    private func row(_ title: String, _ icon: String, _ shortcut: String?, _ action: @escaping () -> Void) -> some View {
        Button {
            action()
            close()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).frame(width: 20).foregroundStyle(Color.dim)
                Text(title).font(.system(size: 13, weight: .medium))
                Spacer()
                if let shortcut { Text(shortcut).font(.system(size: 11)).foregroundStyle(Color.dim) }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(HoverButtonStyle(rowStyle: true))
    }

    private func go(_ tab: Tab) {
        if !state.visible { state.actions.toggleVisible() }
        state.open(tab)
        close()
    }
}

struct HoverButtonStyle: ButtonStyle {
    var rowStyle = false
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: rowStyle ? 8 : 14, style: .continuous)
                .fill(Color.white.opacity(configuration.isPressed ? 0.16 : hover ? 0.1 : 0)))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .onHover { hover = $0 }
            .animation(.easeOut(duration: 0.12), value: hover)
    }
}
