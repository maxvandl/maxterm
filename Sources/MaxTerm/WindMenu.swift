import SwiftUI
import AppKit

/// One entry of an in-window menu (WindTerm's "Kit" menus from terminal/configs/menu.config).
struct MItem {
    var title = ""
    var key = ""                                   // shown only, e.g. "⌘F"; real shortcuts live in App commands
    var enabled = true
    var checked = false
    var action: (() -> Void)?
    var children: [MItem]?
    var separator = false

    static let sep = MItem(separator: true)
    static func item(_ title: String, _ key: String = "", enabled: Bool = true, checked: Bool = false,
                      _ action: @escaping () -> Void) -> MItem {
        MItem(title: title, key: key, enabled: enabled, checked: checked, action: action)
    }
    static func sub(_ title: String, _ children: [MItem]) -> MItem { MItem(title: title, children: children) }
    static func disabled(_ title: String) -> MItem { MItem(title: title, enabled: false) }
}

enum NativeMenu {
    private final class Target: NSObject {
        let action: () -> Void
        init(_ action: @escaping () -> Void) { self.action = action }
        @objc func fire() { action() }
    }

    static func build(_ items: [MItem]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.appearance = NSAppearance(named: Theme.isDark ? .darkAqua : .aqua)
        for it in items {
            if it.separator { menu.addItem(.separator()); continue }
            let mi = NSMenuItem(title: it.title, action: nil, keyEquivalent: "")
            mi.isEnabled = it.enabled
            mi.state = it.checked ? .on : .off
            if let children = it.children {
                mi.submenu = build(children)
            } else if let action = it.action {
                let target = Target(action)
                mi.target = target
                mi.action = #selector(Target.fire)
                mi.representedObject = target            // keeps the closure target alive
            }
            if !it.key.isEmpty {
                let title = NSMutableAttributedString(string: it.title + "\t" + it.key)
                let tab = NSTextTab(textAlignment: .right, location: 260)
                let para = NSMutableParagraphStyle(); para.tabStops = [tab]
                title.addAttributes([.paragraphStyle: para, .font: NSFont.menuFont(ofSize: 0)],
                                    range: NSRange(location: 0, length: title.length))
                title.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor,
                                   range: NSRange(location: it.title.count + 1, length: it.key.count))
                mi.attributedTitle = title
            }
            menu.addItem(mi)
        }
        return menu
    }

    /// Pops the menu up at the mouse pointer (for clicks on empty space).
    static func popUpAtMouse(_ items: [MItem]) {
        guard let event = NSApp.currentEvent, let view = event.window?.contentView else { return }
        NSMenu.popUpContextMenu(build(items), with: event, for: view)
    }

    /// Pops the menu up under the view that triggered it.
    static func popUp(_ items: [MItem], from view: NSView) {
        build(items).popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 2), in: view)
    }
}

/// Captures the backing NSView of a SwiftUI label so a native menu can be anchored to it.
private struct AnchorView: NSViewRepresentable {
    let onResolve: (NSView) -> Void
    func makeNSView(context: Context) -> NSView {
        let v = FlippedView()
        DispatchQueue.main.async { onResolve(v) }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
    private final class FlippedView: NSView { override var isFlipped: Bool { true } }
}

/// A label that opens a native menu on click, styled like WindTerm's QMenuBar item
/// (`QMenuBar::item:selected { background-color: #007acc }`).
struct MenuLabel<Label: View>: View {
    let items: () -> [MItem]
    var highlight = true
    @ViewBuilder let label: () -> Label
    @State private var anchor: NSView?
    @State private var hover = false
    @State private var open = false

    var body: some View {
        label()
            .foregroundStyle(open || (hover && highlight) ? Color.white : Theme.fg)
            .background((open || hover) && highlight ? Theme.focus : (hover ? Theme.hover : .clear))
            .background(AnchorView { anchor = $0 })
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .onTapGesture {
                guard let anchor else { return }
                open = true
                NativeMenu.popUp(items(), from: anchor)   // blocks until the menu closes
                open = false
            }
    }
}
