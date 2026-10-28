import AppKit
import SwiftUI
import Carbon

final class FloatingPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: Layout.bubbleWindow.width, height: Layout.bubbleWindow.height),
                   styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered, defer: false)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isMovableByWindowBackground = true
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false   // SwiftUI draws its own shadow so the transparent hover area stays invisible
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

enum Layout {
    static let bubble: CGFloat = 54
    static let bubblePadding: CGFloat = 10
    /// Wide enough for the hover tray; the empty part is transparent and lets clicks through.
    static let bubbleWindow = CGSize(width: 300, height: 74)
    static let pill = CGSize(width: 360, height: 84)
    static let expanded = CGSize(width: 410, height: 560)
    static let minExpanded = CGSize(width: 360, height: 200)
    static let maxExpanded = CGSize(width: 900, height: 1100)
}

enum Tab: String, CaseIterable { case files, vault, reminders, settings }

enum WidgetMode: String { case bubble, pill, expanded }

/// Shared UI state between AppKit and SwiftUI.
@MainActor
final class PanelState: ObservableObject {
    @Published var mode: WidgetMode = .bubble { didSet { if mode != oldValue { onModeChange?(oldValue) } } }
    /// What the widget shrinks back to: the icon bubble or the info pill.
    @Published var collapsedStyle: WidgetMode {
        didSet { UserDefaults.standard.set(collapsedStyle.rawValue, forKey: "ui.collapsed") }
    }
    @Published var tab: Tab = .reminders
    @Published var droppedFiles: [URL] = []
    /// True when the bubble sits on the right half of the screen, so its tray opens leftward.
    @Published var opensLeft = true
    @Published var visible = true
    /// Natural height of the current tab (header included), when it has one.
    @Published var fitHeight: CGFloat? { didSet { if fitHeight != oldValue { onLayoutChange?() } } }
    /// The size you dragged the panel to; it never grows past this.
    var userSize: CGSize {
        get { UserDefaults.standard.string(forKey: "ui.size").map(NSSizeFromString).flatMap { $0.width > 0 ? $0 : nil } ?? Layout.expanded }
        set { UserDefaults.standard.set(NSStringFromSize(newValue), forKey: "ui.size") }
    }
    var onLayoutChange: (() -> Void)?

    var onModeChange: ((WidgetMode) -> Void)?
    var actions = WidgetActions()

    var expanded: Bool { mode == .expanded }

    init() {
        let saved = WidgetMode(rawValue: UserDefaults.standard.string(forKey: "ui.collapsed") ?? "") ?? .bubble
        collapsedStyle = saved == .expanded ? .bubble : saved
        mode = collapsedStyle
    }

    func open(_ tab: Tab) {
        self.tab = tab
        mode = .expanded
    }

    func collapse() { mode = collapsedStyle }
}

/// Things the SwiftUI side can ask AppKit to do.
struct WidgetActions {
    var toggleVisible: () -> Void = {}
    var resetPosition: () -> Void = {}
    var prepareTray: () -> Void = {}
    var resized: (CGSize) -> Void = { _ in }
    var syncNow: () -> Void = {}
    var lockVault: () -> Void = {}
    var quit: () -> Void = {}
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let panel = FloatingPanel()
    let state = PanelState()
    let vault = VaultModel()
    let engine = ReminderEngine()
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var hotKeys: [EventHotKeyRef?] = []
    private var moveObserver: Any?

    func applicationDidFinishLaunching(_ note: Notification) {
        state.actions = WidgetActions(
            toggleVisible: { [weak self] in self?.toggleVisible() },
            resetPosition: { [weak self] in self?.resetPosition() },
            prepareTray: { [weak self] in self?.prepareTray() },
            resized: { [weak self] size in self?.userResized(size) },
            syncNow: { [weak self] in self?.syncNow() },
            lockVault: { [weak self] in self?.vault.lock() },
            quit: { NSApp.terminate(nil) })

        panel.contentView = NSHostingView(rootView: environment(RootView()))

        if let saved = UserDefaults.standard.string(forKey: "ui.anchor") {
            // Anchor = the bubble's top-left (or top-right when it opens leftward) in screen coords.
            let p = NSPointFromString(saved)
            placeWindow(anchor: p)
        } else {
            resetPosition()
        }
        state.onModeChange = { [weak self] old in self?.applyMode(from: old) }
        state.onLayoutChange = { [weak self] in
            guard let self, self.state.mode == .expanded else { return }
            let target = self.size(for: .expanded)
            if abs(target.height - self.panel.frame.height) > 1 || abs(target.width - self.panel.frame.width) > 1 {
                self.placeWindow(anchor: self.anchor, animate: true)
            }
        }
        moveObserver = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: panel, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.saveAnchor() }
        }
        panel.orderFrontRegardless()

        if let start = UserDefaults.standard.string(forKey: "startTab"), let tab = Tab(rawValue: start) {
            state.open(tab)
        }

        setUpStatusItem()
        registerHotKeys()
        if UserDefaults.standard.bool(forKey: "showMenu") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.statusClicked() }
        }

        // Keep the vault off screenshots / screen shares, and keyloggers out, while it's showing secrets.
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let sensitive = self.state.expanded && self.state.tab == .vault && self.vault.state == .unlocked && self.panel.isVisible
                self.panel.sharingType = sensitive ? .none : .readOnly
                self.vault.setSecureInput(sensitive && self.panel.isKeyWindow)
            }
        }
        if Settings.shared.autoSync {
            Task { try? await Task.sleep(for: .seconds(4)); await engine.sync() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        vault.lock()
    }

    private func environment<V: View>(_ view: V) -> some View {
        view
            .environmentObject(state)
            .environmentObject(vault)
            .environmentObject(engine)
            .environmentObject(Settings.shared)
    }

    // MARK: Geometry

    private func size(for mode: WidgetMode) -> CGSize {
        switch mode {
        case .bubble: return Layout.bubbleWindow
        case .pill: return Layout.pill
        case .expanded:
            let user = state.userSize
            guard let fit = state.fitHeight else { return user }
            // +20 for the shadow margin around the card.
            return CGSize(width: user.width, height: min(user.height, max(Layout.minExpanded.height, fit + 20)))
        }
    }

    /// The widget's fixed point: its top corner on the side the bubble lives on.
    private var anchor: NSPoint {
        let f = panel.frame
        return NSPoint(x: state.opensLeft ? f.maxX : f.minX, y: f.maxY)
    }

    private func saveAnchor() {
        UserDefaults.standard.set(NSStringFromPoint(anchor), forKey: "ui.anchor")
    }

    /// Called right before the hover tray opens: if the bubble was dragged across the screen's
    /// middle, flip which way the tray opens while keeping the bubble exactly where it is.
    func prepareTray() {
        guard state.mode == .bubble, let screen = panel.screen?.visibleFrame else { return }
        let inset = Layout.bubblePadding + Layout.bubble / 2
        let center = state.opensLeft ? panel.frame.maxX - inset : panel.frame.minX + inset
        let left = center > screen.midX
        guard left != state.opensLeft else { return }
        state.opensLeft = left
        placeWindow(anchor: NSPoint(x: left ? center + inset : center - inset, y: panel.frame.maxY))
        saveAnchor()
    }

    private func placeWindow(anchor: NSPoint, animate: Bool = false) {
        let s = size(for: state.mode)
        var f = NSRect(x: state.opensLeft ? anchor.x - s.width : anchor.x, y: anchor.y - s.height, width: s.width, height: s.height)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(anchor) })?.visibleFrame ?? NSScreen.main?.visibleFrame {
            f.origin.x = min(max(f.origin.x, screen.minX + 4), screen.maxX - s.width - 4)
            f.origin.y = min(max(f.origin.y, screen.minY + 4), screen.maxY - s.height)
        }
        panel.setFrame(f, display: true, animate: animate)
    }

    private func applyMode(from old: WidgetMode) {
        let a = anchor
        placeWindow(anchor: a, animate: old == .expanded || state.mode == .expanded)
        if state.mode == .expanded { panel.makeKey() }
    }

    private func userResized(_ size: CGSize) {
        var cap = size.height
        if let fit = state.fitHeight {
            // On a tab that's shrunk to fit, dragging only sideways (or taller) shouldn't
            // lower the height cap that the bigger tabs use. Dragging shorter than the fit does.
            let fitted = min(state.userSize.height, fit + 20)
            if size.height >= fitted - 1 { cap = max(state.userSize.height, size.height) }
        }
        state.userSize = CGSize(width: size.width, height: cap)
        saveAnchor()
        state.onLayoutChange?()
    }

    // MARK: Actions

    func toggleVisible() {
        if panel.isVisible {
            panel.orderOut(nil)
            state.visible = false
        } else {
            panel.orderFrontRegardless()
            state.visible = true
        }
    }

    func showAndExpand() {
        if !panel.isVisible { toggleVisible() }
        state.mode = state.expanded ? state.collapsedStyle : .expanded
    }

    func resetPosition() {
        state.opensLeft = true
        let screen = NSScreen.main?.visibleFrame ?? .zero
        placeWindow(anchor: NSPoint(x: screen.maxX - 16, y: screen.maxY - 16))
        if !panel.isVisible { toggleVisible() }
        saveAnchor()
    }

    func syncNow() { Task { await engine.sync() } }

    // MARK: Menu bar

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "circle.circle", accessibilityDescription: "Orbit")
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusClicked)
        popover.behavior = .transient
        popover.animates = true
        let host = NSHostingController(rootView: environment(MenuPanelView(close: { [weak self] in self?.popover.performClose(nil) })))
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
    }

    @objc private func statusClicked() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    // MARK: Global shortcuts

    /// ⌥⌘O show/hide the widget · ⌥⌘E open/close the full panel.
    private func registerHotKeys() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, ctx in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let me = Unmanaged<AppDelegate>.fromOpaque(ctx!).takeUnretainedValue()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if id.id == 1 { me.toggleVisible() } else { me.showAndExpand() }
                }
            }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
        for (n, key) in [(UInt32(1), kVK_ANSI_O), (2, kVK_ANSI_E)] {
            var ref: EventHotKeyRef?
            RegisterEventHotKey(UInt32(key), UInt32(optionKey | cmdKey), EventHotKeyID(signature: OSType(0x4F524254), id: n),
                                GetApplicationEventTarget(), 0, &ref)
            hotKeys.append(ref)
        }
    }
}
