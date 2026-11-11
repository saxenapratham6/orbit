import SwiftUI
import UniformTypeIdentifiers

extension Color {
    /// Secondary text with fixed contrast (system .secondary fades when the panel isn't focused).
    static let dim = Color.white.opacity(0.58)
}

/// Dark palette in the same spirit as the reference: near-black panel, soft rounded cards,
/// pill controls, white ink and a lime accent for primary actions.
enum Theme {
    static let bg = Color(red: 0.072, green: 0.072, blue: 0.082)
    static let card = Color.white.opacity(0.06)
    /// Fill for controls sitting on a card: fields, pills, icon buttons, selected tabs.
    static let control = Color.white.opacity(0.11)
    static let hero = Color.white.opacity(0.07)
    static let ink = Color.white.opacity(0.96)
    static let onAccent = Color(red: 0.06, green: 0.08, blue: 0.05)
    static let lime = Color(red: 0.70, green: 0.95, blue: 0.45)
    static let limeDeep = Color(red: 0.56, green: 0.86, blue: 0.33)
    static let neutral = Color(white: 0.72)
    static let warn = Color(red: 1.0, green: 0.74, blue: 0.32)
    static let bad = Color(red: 1.0, green: 0.47, blue: 0.47)
    /// Neutral overlay at a given strength (dividers, hairlines, quiet fills).
    static func tone(_ o: Double) -> Color { Color.white.opacity(o) }
}

extension Tab {
    var icon: String {
        switch self {
        case .files: return "doc.zipper"
        case .vault: return "lock.shield"
        case .reminders: return "checklist"
        case .jobs: return "briefcase"
        case .settings: return "gearshape"
        }
    }
    var title: String {
        switch self {
        case .files: return "Files"
        case .vault: return "Vault"
        case .reminders: return "Reminders"
        case .jobs: return "Jobs"
        case .settings: return "Settings"
        }
    }
    var tint: Color {
        switch self {
        case .files: return Color(red: 0.42, green: 0.66, blue: 1.0)
        case .vault: return Color(red: 0.36, green: 0.86, blue: 0.62)
        case .reminders: return Color(red: 1.0, green: 0.64, blue: 0.34)
        case .jobs: return Color(red: 0.72, green: 0.58, blue: 1.0)
        case .settings: return Theme.neutral
        }
    }
}

struct RootView: View {
    @EnvironmentObject var state: PanelState
    @State private var dropHover = false

    var body: some View {
        Group {
            switch state.mode {
            case .bubble: BubbleView(dropHover: dropHover)
            case .pill: Surface(radius: 32, highlight: dropHover) { PillView() }.padding(10)
            case .expanded:
                Surface(radius: 22, highlight: dropHover) { ExpandedView() }
                    .overlay(alignment: state.opensLeft ? .bottomLeading : .bottomTrailing) {
                        ResizeGrip(growsLeft: state.opensLeft) { state.actions.resized($0) }
                            .frame(width: 22, height: 22)
                            .padding(4)
                    }
                    .padding(10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity,
               alignment: state.mode == .bubble ? (state.opensLeft ? .trailing : .leading) : .center)
        .foregroundStyle(Theme.ink)
        .environment(\.colorScheme, .dark)
        // A non-activating panel is rarely "key"; don't let SwiftUI grey everything out.
        .environment(\.controlActiveState, .key)
        .onDrop(of: [.fileURL], isTargeted: $dropHover) { providers in
            loadURLs(providers) { urls in
                state.droppedFiles = urls
                state.open(.files)
            }
            return true
        }
    }
}

/// Dark card used by the pill and the expanded panel.
struct Surface<Content: View>: View {
    let radius: CGFloat
    var highlight = false
    @ViewBuilder var content: Content

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Theme.bg)
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(highlight ? Tab.files.tint : Theme.tone(0.10), lineWidth: highlight ? 2 : 1)
            content
        }
        .shadow(color: .black.opacity(0.4), radius: 9, y: 4)
    }
}

// MARK: Bubble

/// Just the icon. Hovering slides out a tray of shortcuts; clicking the icon opens the full panel.
struct BubbleView: View {
    @EnvironmentObject var state: PanelState
    @EnvironmentObject var engine: ReminderEngine
    @EnvironmentObject var vault: VaultModel
    @EnvironmentObject var jobs: JobsModel
    let dropHover: Bool
    @State private var revealed = false
    @State private var overBubble = false
    @State private var overTray = false
    @State private var closeTask: Task<Void, Never>?
    @State private var spin = false

    private let tabs: [Tab] = [.files, .vault, .reminders, .jobs, .settings]

    var body: some View {
        HStack(spacing: 8) {
            if state.opensLeft { side; bubble } else { bubble; side }
        }
        .padding(Layout.bubblePadding)
        .animation(.spring(response: 0.38, dampingFraction: 0.72), value: jobs.prompt?.url)
        .onChange(of: dropHover) { _, h in if h { open() } else { scheduleClose() } }
    }

    /// The shortcut tray, or (when an application is open in your browser) "Autofill …?".
    private var side: some View {
        ZStack(alignment: state.opensLeft ? .trailing : .leading) {
            tray
            if let p = jobs.prompt, !revealed { BubbleJobCallout(page: p) }
        }
    }

    private var upcoming: Int {
        engine.recent.filter { ($0.due ?? .distantFuture) < Date().addingTimeInterval(86400) }.count
    }

    private var bubble: some View {
        ZStack(alignment: .topTrailing) {
            OrbitLogo(size: Layout.bubble, circular: true)
                .overlay(
                    // While syncing, a light arc circles the logo.
                    Circle().trim(from: 0, to: 0.28)
                        .stroke(Theme.tone(engine.syncing ? 0.95 : 0), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .padding(2.5)
                        .rotationEffect(.degrees(engine.syncing && spin ? 360 : 0))
                        .animation(engine.syncing ? .linear(duration: 1).repeatForever(autoreverses: false) : .default, value: spin)
                        .animation(engine.syncing ? .linear(duration: 1).repeatForever(autoreverses: false) : .default, value: engine.syncing)
                        .onAppear { spin = true }
                )
                .overlay(Circle().strokeBorder(Theme.tone(revealed ? 0.55 : 0.22), lineWidth: 1))
                .frame(width: Layout.bubble, height: Layout.bubble)
                .scaleEffect(overBubble ? 1.07 : 1)
                .shadow(color: .black.opacity(0.4), radius: 6, y: 3)
            if upcoming > 0 {
                Text("\(upcoming)")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(Capsule().fill(Color.red))
                    .offset(x: 2, y: -2)
            }
            if jobs.prompt != nil {
                Circle().fill(Theme.lime).frame(width: 11, height: 11)
                    .overlay(Circle().strokeBorder(Theme.bg, lineWidth: 2))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .help("A job application is open in your browser")
            }
        }
        .contentShape(Circle())
        .onTapGesture { state.open(.reminders) }
        .onHover { h in
            withAnimation(.spring(response: 0.25, dampingFraction: 0.6)) { overBubble = h }
            h ? open() : scheduleClose()
        }
        .help("Orbit · click to open · hover for shortcuts · right-click for options")
        .contextMenu { WidgetMenu() }
    }

    private var tray: some View {
        HStack(spacing: 6) {
            ForEach(Array(tabs.enumerated()), id: \.element) { i, tab in
                Button { state.open(tab) } label: {
                    Image(systemName: badgeIcon(tab))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(tab.tint)
                        .frame(width: 38, height: 38)
                        .background(Circle().fill(tab.tint.opacity(0.18)))
                }
                .buttonStyle(.plain)
                .help(tab.title)
                .scaleEffect(revealed ? 1 : 0.2)
                .opacity(revealed ? 1 : 0)
                .offset(x: revealed ? 0 : (state.opensLeft ? 24 : -24))
                .animation(.spring(response: 0.32, dampingFraction: 0.68)
                    .delay(Double(state.opensLeft ? tabs.count - 1 - i : i) * 0.035), value: revealed)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(
            Capsule().fill(Theme.bg)
                .overlay(Capsule().strokeBorder(Theme.tone(0.15)))
                .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
                .scaleEffect(x: revealed ? 1 : 0.1, anchor: state.opensLeft ? .trailing : .leading)
                .opacity(revealed ? 1 : 0)
                .animation(.spring(response: 0.3, dampingFraction: 0.8), value: revealed)
        )
        .allowsHitTesting(revealed)
        .onHover { h in overTray = h; h ? open() : scheduleClose() }
    }

    private func badgeIcon(_ tab: Tab) -> String {
        tab == .vault && vault.state == .unlocked ? "lock.open" : tab.icon
    }

    private func open() {
        closeTask?.cancel()
        if !revealed { state.actions.prepareTray() }
        revealed = true
    }

    private func scheduleClose() {
        closeTask?.cancel()
        closeTask = Task {
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, !overBubble, !overTray, !dropHover else { return }
            revealed = false
        }
    }
}

/// Right-click menu on the widget, same actions as the menu-bar panel.
struct WidgetMenu: View {
    @EnvironmentObject var state: PanelState
    var body: some View {
        Button("Open Orbit") { state.open(state.tab) }
        Divider()
        Button(state.collapsedStyle == .bubble ? "Show as Pill" : "Shrink to Bubble") {
            state.collapsedStyle = state.collapsedStyle == .bubble ? .pill : .bubble
            state.collapse()
        }
        Button("Hide Widget (⌥⌘O)") { state.actions.toggleVisible() }
        Button("Reset Widget Position") { state.actions.resetPosition() }
        Divider()
        Button("Sync Reminders Now") { state.actions.syncNow() }
        Button("Lock Vault") { state.actions.lockVault() }
        Divider()
        Button("Quit Orbit") { state.actions.quit() }
    }
}

// MARK: Pill

struct PillView: View {
    @EnvironmentObject var state: PanelState
    @EnvironmentObject var engine: ReminderEngine
    @EnvironmentObject var jobs: JobsModel

    var body: some View {
        HStack(spacing: 12) {
            OrbitLogo(size: 40, circular: true)
            .onTapGesture { state.open(.reminders) }

            VStack(alignment: .leading, spacing: 2) {
                if let p = jobs.prompt {
                    Text("Autofill \(p.displayCompany)?").font(.system(size: 13, weight: .semibold, design: .rounded)).lineLimit(1)
                    Text(p.displayTitle.isEmpty ? "Application open in your browser" : p.displayTitle)
                        .font(.system(size: 11)).foregroundStyle(Color.dim).lineLimit(1)
                } else if let next = engine.nextUp {
                    Text(next.title).font(.system(size: 13, weight: .semibold, design: .rounded)).lineLimit(1)
                    Text(next.due.map { $0.formatted(.relative(presentation: .named)) } ?? next.source)
                        .font(.system(size: 11)).foregroundStyle(Color.dim).lineLimit(1)
                } else {
                    Text("Orbit").font(.system(size: 13, weight: .semibold, design: .rounded))
                    Text(engine.syncing ? "Syncing…" : "Drop files here · ⌥⌘O").font(.system(size: 11)).foregroundStyle(Color.dim)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if jobs.prompt != nil {
                Button("Fill") { jobs.autofillPage() }.buttonStyle(ChipButtonStyle(tint: Theme.lime))
                    .contextMenu { Button("Not Now") { jobs.dismissPage() }; Button("Don't Ask on This Site") { jobs.silenceSite() } }
            }
            ForEach(jobs.prompt != nil ? [Tab.jobs, .reminders] : [Tab.files, .vault, .reminders], id: \.self) { tab in
                Button { state.open(tab) } label: {
                    Image(systemName: tab.icon).font(.system(size: 14, weight: .medium))
                        .foregroundStyle(tab.tint)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(tab.tint.opacity(0.15)))
                }
                .buttonStyle(.plain)
                .help(tab.title)
            }
        }
        .padding(.horizontal, 12)
        .contextMenu { WidgetMenu() }
    }
}

// MARK: Expanded

struct ExpandedView: View {
    @EnvironmentObject var state: PanelState
    @State private var headerHeight: CGFloat = 51

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                HStack(spacing: 2) {
                    ForEach(Tab.allCases, id: \.self) { tab in
                        Button { state.tab = tab } label: {
                            HStack(spacing: 5) {
                                Image(systemName: tab.icon).foregroundStyle(state.tab == tab ? tab.tint : Color.dim)
                                if state.tab == tab && tab != .settings { Text(tab.title) }
                            }
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Capsule().fill(state.tab == tab ? Theme.control : Color.clear)
                                .shadow(color: .black.opacity(state.tab == tab ? 0.08 : 0), radius: 2, y: 1))
                            .foregroundStyle(Theme.ink)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(Capsule().fill(Theme.card))
                Spacer()
                Menu { WidgetMenu() } label: {
                    Image(systemName: "ellipsis").font(.system(size: 12, weight: .bold))
                        .frame(width: 26, height: 26).background(Circle().fill(Theme.tone(0.1)))
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 26)
                Button { state.collapse() } label: {
                    Group {
                        if state.collapsedStyle == .bubble { OrbitLogo(size: 26, circular: true) }
                        else { Image(systemName: "chevron.up").font(.system(size: 12, weight: .bold)).frame(width: 26, height: 26).background(Circle().fill(Theme.tone(0.1))) }
                    }
                }
                .buttonStyle(.plain)
                .help(state.collapsedStyle == .bubble ? "Shrink to bubble" : "Collapse")
                .keyboardShortcut(.cancelAction)
            }
            .padding(12)
            .background(GeometryReader { g in Color.clear.onAppear { headerHeight = g.size.height + 1 } })
            Divider().opacity(0.4)
            Group {
                switch state.tab {
                case .files: FilesView()
                case .vault: VaultView()
                case .reminders: RemindersView()
                case .jobs: JobsView()
                case .settings: SettingsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .clipped()
            // One look for every tab: capsule buttons, switches and accents in the tab's colour.
            .buttonStyle(ChipButtonStyle())
            .toggleStyle(.switch)
            .controlSize(.small)
            .tint(Theme.limeDeep)
        }
        // Tabs that know their natural height report it; the window then shrinks to fit (never past the size you set).
        .onPreferenceChange(FitHeightKey.self) { h in
            state.fitHeight = h.map { (headerHeight + $0 + 10).rounded() }
        }
    }
}

struct FitHeightKey: PreferenceKey {
    static let defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) { value = nextValue() ?? value }
}

extension View {
    /// Report this view's natural height so the panel can shrink around it.
    func reportsFitHeight(_ enabled: Bool = true) -> some View {
        background(GeometryReader { g in
            Color.clear.preference(key: FitHeightKey.self, value: enabled ? g.size.height : nil)
        })
    }
}

/// Scrolls only when there's enough content to need it, so short lists keep a natural height.
struct MaybeScroll<Content: View>: View {
    let scroll: Bool
    @ViewBuilder var content: Content
    init(_ scroll: Bool, @ViewBuilder content: () -> Content) { self.scroll = scroll; self.content = content() }
    var body: some View {
        if scroll { ScrollView { content } } else { content }
    }
}

/// Corner handle that resizes the borderless panel. An AppKit view so the drag resizes
/// instead of moving the window (the rest of the panel is draggable).
struct ResizeGrip: NSViewRepresentable {
    let growsLeft: Bool
    let onEnd: (CGSize) -> Void

    func makeNSView(context: Context) -> GripView {
        let v = GripView()
        v.growsLeft = growsLeft
        v.onEnd = onEnd
        return v
    }
    func updateNSView(_ v: GripView, context: Context) {
        v.growsLeft = growsLeft
        v.onEnd = onEnd
        v.needsDisplay = true
    }

    final class GripView: NSView {
        var growsLeft = false
        var onEnd: (CGSize) -> Void = { _ in }
        private var startFrame = NSRect.zero
        private var startMouse = NSPoint.zero

        override var mouseDownCanMoveWindow: Bool { false }
        override func resetCursorRects() {
            addCursorRect(bounds, cursor: growsLeft ? .frameResize(position: .bottomLeft, directions: .all)
                                                     : .frameResize(position: .bottomRight, directions: .all))
        }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.white.withAlphaComponent(0.32).setStroke()
            for i in 0..<3 {
                let o = CGFloat(i) * 4 + 4
                let p = NSBezierPath()
                p.lineWidth = 1.5
                p.lineCapStyle = .round
                if growsLeft {
                    p.move(to: NSPoint(x: 3, y: 3 + o)); p.line(to: NSPoint(x: 3 + o, y: 3))
                } else {
                    p.move(to: NSPoint(x: bounds.maxX - 3, y: 3 + o)); p.line(to: NSPoint(x: bounds.maxX - 3 - o, y: 3))
                }
                p.stroke()
            }
        }
        override func mouseDown(with event: NSEvent) {
            guard let w = window else { return }
            startFrame = w.frame
            startMouse = NSEvent.mouseLocation
        }
        override func mouseDragged(with event: NSEvent) {
            guard let w = window else { return }
            let m = NSEvent.mouseLocation
            let dx = m.x - startMouse.x, dy = m.y - startMouse.y
            var width = startFrame.width + (growsLeft ? -dx : dx)
            var height = startFrame.height - dy
            width = min(max(width, Layout.minExpanded.width), Layout.maxExpanded.width)
            height = min(max(height, Layout.minExpanded.height), Layout.maxExpanded.height)
            let x = growsLeft ? startFrame.maxX - width : startFrame.minX
            w.setFrame(NSRect(x: x, y: startFrame.maxY - height, width: width, height: height), display: true)
        }
        override func mouseUp(with event: NSEvent) {
            if let w = window { onEnd(w.frame.size) }
        }
    }
}

func loadURLs(_ providers: [NSItemProvider], _ done: @escaping ([URL]) -> Void) {
    var urls: [URL] = []
    let group = DispatchGroup()
    for p in providers {
        group.enter()
        _ = p.loadObject(ofClass: URL.self) { url, _ in
            if let url { DispatchQueue.main.async { urls.append(url) } }
            group.leave()
        }
    }
    group.notify(queue: .main) { if !urls.isEmpty { done(urls) } }
}

struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.card))
    }
}

/// Dark rounded text field used everywhere (the system bordered field looks grey and boxy here).
struct OrbitFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.control)
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.tone(0.07))))
    }
}

/// Small titled header for a card: tinted icon + label.
struct SectionHeader: View {
    let title: String
    let icon: String
    var tint: Color = Theme.ink
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: icon).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint)
                .frame(width: 22, height: 22).background(Circle().fill(Theme.control))
            Text(title).font(.system(size: 12, weight: .semibold, design: .rounded))
        }
    }
}

/// Round icon button for row actions (edit, delete, reveal, copy).
struct IconButton: View {
    let icon: String
    var tint: Color = Theme.neutral
    var help: String = ""
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Theme.control))
                .contentShape(Circle())
        }
        .buttonStyle(.plain).help(help)
    }
}

struct PillButton: View {
    let title: String
    let icon: String
    var tint: Color = Theme.ink
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .padding(.horizontal, 12).padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(tint.opacity(0.18)))
                .foregroundStyle(tint)
        }
        .buttonStyle(.plain)
    }
}
