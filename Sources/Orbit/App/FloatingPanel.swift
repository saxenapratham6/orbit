import AppKit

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

    /// Orbit is a menu-bar app with no Edit menu, and this panel never activates the app, so the
    /// usual menu route for ⌘V/⌘C/⌘X/⌘A/⌘Z never fires. Send those straight to the focused field.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, let action = EditShortcut.action(for: event),
           NSApp.sendAction(action, to: firstResponder, from: self) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

enum EditShortcut {
    static func action(for event: NSEvent) -> Selector? {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard let key = event.charactersIgnoringModifiers?.lowercased() else { return nil }
        switch (mods, key) {
        case ([.command], "v"): return #selector(NSText.paste(_:))
        case ([.command], "c"): return #selector(NSText.copy(_:))
        case ([.command], "x"): return #selector(NSText.cut(_:))
        case ([.command], "a"): return #selector(NSResponder.selectAll(_:))
        case ([.command], "z"): return Selector(("undo:"))
        case ([.command, .shift], "z"): return Selector(("redo:"))
        default: return nil
        }
    }

    /// A standard Edit menu as a fallback for any window that does route through the main menu.
    static func installMainMenu() {
        let main = NSMenu()
        let editItem = NSMenuItem()
        main.addItem(editItem)
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSResponder.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        NSApp.mainMenu = main
    }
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
