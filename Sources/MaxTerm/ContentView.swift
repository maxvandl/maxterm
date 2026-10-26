import SwiftUI

// Layout of WindTerm's main window (dige-black), top to bottom:
//   native title strip → menu bar (Kit menus + Search/Tunnels/Focus Mode) →
//   [left dock: Session | Shell] [tab bar / toolbar + address bar / find bar / terminal] [right dock: Filer] →
//   status bar ("Ready" … Window r×c, scheme, date, Lock Screen).

struct ContentView: View {
    @EnvironmentObject var store: SessionStore
    @ObservedObject private var tm = ThemeManager.shared

    var body: some View {
        let full = !store.focusMode
        VStack(spacing: 0) {
            if full && store.showMenuBar { WindMenuBar() }
            HStack(spacing: 0) {
                if full && store.showLeftDock {
                    LeftDock().frame(width: 290)
                    VLine()
                }
                VStack(spacing: 0) {
                    TabBar()
                    if full { ToolBar() }
                    SearchBarHost(model: store.search)
                    ZStack {
                        // Keep every terminal alive; only the selected one is visible.
                        ForEach(store.sessions) { session in
                            TerminalHost(session: session, active: store.selection == session.id) { store.close(session, force: true) }
                                .opacity(store.selection == session.id ? 1 : 0)
                                .allowsHitTesting(store.selection == session.id)
                        }
                    }
                    .padding(.leading, 4)
                    .background(Color(nsColor: tm.current.background))
                }
                if full && store.showRightDock {
                    VLine()
                    RightDock().frame(width: 280)
                }
            }
            if full && store.showStatusBar { StatusBar() }
        }
        .background(Theme.bg)
        .background(WindowChrome())
        .background(ThemedWindow())
        .overlay { if store.locked { LockOverlay() } }
        .background(FindKeyMonitor { store.search.show() })
        .background(LockKeyMonitor(store: store))
    }
}

struct VLine: View {
    var body: some View { Rectangle().fill(Theme.border).frame(width: 1) }
}

struct HLine: View {
    var body: some View { Rectangle().fill(Theme.border).frame(height: 1) }
}

struct IconButton: View {
    let name: String
    var size: CGFloat = 13
    var enabled = true
    let action: () -> Void
    @State private var hover = false
    init(_ name: String, size: CGFloat = 13, enabled: Bool = true, action: @escaping () -> Void) {
        self.name = name; self.size = size; self.enabled = enabled; self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: size)).foregroundStyle(enabled ? Theme.fg : Theme.placeholder)
                .frame(width: 24, height: 24)
                .background(hover && enabled ? Theme.hover : .clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled).onHover { hover = $0 }
    }
}

// MARK: - Menu bar (QMenuBar: border-bottom #444, item padding 2px 4px, selected #007acc)

struct WindMenuBar: View {
    @EnvironmentObject var store: SessionStore
    @ObservedObject private var tm = ThemeManager.shared

    var body: some View {
        HStack(spacing: 2) {
            ForEach(store.menus, id: \.0) { title, items in
                MenuLabel(items: items) {
                    Text(title).font(Theme.font(12)).padding(.horizontal, 5).padding(.vertical, 2)
                }
            }
            Spacer(minLength: 8)
            barButton("magnifyingglass", nil) { store.search.show() }.help("Find (⌘F)")
            barButton("point.topleft.down.curvedto.point.bottomright.up", "Tunnels", enabled: false) {}
                .help("Tunnels are not implemented yet")
            barButton("viewfinder", "Focus Mode") { store.focusMode.toggle() }.help("Focus Mode (⌥↩)")
            barButton("rectangle.split.3x1", nil) { store.showRightDock.toggle() }.help("Toggle Filer dock")
        }
        .padding(.horizontal, 6).frame(height: 28)
        .background(Theme.bg)
        .overlay(alignment: .bottom) { HLine() }
    }

    private func barButton(_ icon: String, _ text: String?, enabled: Bool = true,
                           _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 11))
                if let text { Text(text).font(Theme.font(12)) }
            }
            .foregroundStyle(enabled ? Theme.fg : Theme.placeholder)
            .padding(.horizontal, 5).frame(height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled)
    }
}

// MARK: - Tab bar (tabbar.showSequenceNumbers FirstNine, ElideMiddle, double-click closes)

struct TabBar: View {
    @EnvironmentObject var store: SessionStore
    @ObservedObject private var tm = ThemeManager.shared

    var body: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(Array(store.sessions.enumerated()), id: \.element.id) { i, s in
                        TabItem(session: s, number: i < 9 ? i + 1 : nil, selected: store.selection == s.id)
                    }
                }
            }
            Spacer(minLength: 0)
            IconButton("plus", size: 11) { store.open(.local) }.help("New Session")
            MenuLabel(items: { store.sessions.enumerated().map { i, s in
                .item("\(i + 1) \(s.title)", checked: s.id == store.selection) { store.selection = s.id }
            } }, highlight: false) {
                Image(systemName: "line.3.horizontal").font(.system(size: 11)).frame(width: 24, height: 24)
            }
            .help("Tab list")
        }
        .frame(height: 26)
        .background(Theme.bg)
    }
}

struct TabItem: View {
    @EnvironmentObject var store: SessionStore
    @ObservedObject var session: Session
    @ObservedObject private var tm = ThemeManager.shared
    let number: Int?
    let selected: Bool
    @State private var hover = false
    @State private var renaming = false
    @State private var draft = ""

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(session.connected ? Color.green.opacity(0.8) : Color.red.opacity(0.8)).frame(width: 6, height: 6)
            if renaming {
                TextField("", text: $draft).textFieldStyle(.plain).font(Theme.font(12))
                    .onSubmit { if !draft.isEmpty { session.title = draft }; renaming = false }
                    .onExitCommand { renaming = false }
            } else {
                Text((number.map { "\($0) " } ?? "") + session.title).font(Theme.font(12))
                    .lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(selected ? Theme.fg : Theme.muted)
            }
            Spacer(minLength: 0)
            Button { store.close(session) } label: { Image(systemName: "xmark").font(.system(size: 9)) }
                .buttonStyle(.plain).foregroundStyle(Theme.muted).opacity(hover || selected ? 1 : 0)
        }
        .padding(.horizontal, 10)
        .frame(width: 180, height: 26)
        .background(selected ? Theme.tab : (hover ? Theme.hover : .clear))
        .overlay(alignment: .top) { if selected { Rectangle().fill(Theme.focus).frame(height: 2) } }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(count: 2) { store.close(session) }
        .simultaneousGesture(TapGesture().onEnded { store.selection = session.id })
        .contextMenu {
            Button("Rename Tab") { draft = session.title; renaming = true }
            if case .ssh(let t) = session.kind {
                Button("Open SCP (Two Panels)") { store.open(.scp(t), name: session.title) }
                Button("Open CPU/Memory Monitor") { store.open(.monitor(t), name: session.title) }
            }
            Button("Close Tab") { store.close(session) }
        }
    }
}

// MARK: - Toolbar (toolbar.config "Standard": NewSession+Open Recent, Disconnect, Reconnect, AddressBar, Kit More)

struct ToolBar: View {
    @EnvironmentObject var store: SessionStore
    @ObservedObject private var tm = ThemeManager.shared
    @State private var address = ""
    @State private var invalid = false
    @FocusState private var focused: Bool
    @State private var recent: [String] = Settings.shared.strings(.recentAddresses)

    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: "ellipsis").rotationEffect(.degrees(90)).font(.system(size: 10))
                .foregroundStyle(Theme.placeholder).frame(width: 8)
            IconButton("plus.rectangle") { store.open(.local) }.help("New Session")
            MenuLabel(items: { store.openRecentItems }, highlight: false) {
                Image(systemName: "arrowtriangle.down.fill").font(.system(size: 6)).frame(width: 12, height: 24)
            }.help("Open Recent")
            IconButton("xmark.rectangle", enabled: store.current?.connected ?? false) { store.disconnectCurrent() }
                .help("Disconnect Session")
            IconButton("arrow.clockwise.circle", enabled: !(store.current?.connected ?? true)) { store.reconnectCurrent() }
                .help("Reconnect Session")
            addressBar.padding(.leading, 4)
            MenuLabel(items: { store.kitMoreItems }, highlight: false) {
                Image(systemName: "ellipsis").rotationEffect(.degrees(90)).font(.system(size: 12))
                    .frame(width: 24, height: 24)
            }.help("More")
        }
        .padding(.horizontal, 6).frame(height: 34)
        .background(Theme.bg)
        .onChange(of: store.focusAddressTick) { _ in focused = true }
    }

    private var addressBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "info.circle").font(.system(size: 13)).foregroundStyle(Theme.fg)
            TextField("", text: $address, prompt: Text("Search or enter address").foregroundColor(Theme.placeholder))
                .textFieldStyle(.plain).font(Theme.font(12)).foregroundStyle(Theme.fg)
                .focused($focused)
                .onSubmit(connect)
                .onChange(of: address) { _ in invalid = false }
            IconButton("arrow.clockwise", size: 12) { store.reloadHosts() }.help("Reload ~/.ssh/config")
            MenuLabel(items: {
                recent.isEmpty ? [.disabled("No recent addresses")]
                    : recent.map { a in .item(a) { address = a; connect() } }
            }, highlight: false) {
                Image(systemName: "chevron.down").font(.system(size: 10)).frame(width: 20, height: 24)
            }
        }
        .padding(.leading, 6).frame(height: 26)
        .background(Theme.hover)
        .overlay(Rectangle().stroke(invalid ? Theme.error : (focused ? Theme.focus : .clear)))
    }

    private func connect() {
        invalid = !store.connect(address: address)
        guard !invalid else { return }
        recent = Array(([address] + recent.filter { $0 != address }).prefix(10))
        Settings.shared.set(.recentAddresses, recent)
        address = ""
    }
}

// MARK: - Status bar (terminal/configs/statusbar.config)

struct StatusBar: View {
    @EnvironmentObject var store: SessionStore
    @ObservedObject private var tm = ThemeManager.shared

    var body: some View {
        HStack(spacing: 14) {
            Text("Ready").padding(.leading, 8)
            Spacer()
            if let s = store.current { SessionStatus(session: s) }
            MenuLabel(items: {
                tm.themes.map { t in .item(t.name, checked: t.name == tm.current.name) { tm.current = t } }
            }, highlight: false) { Text(tm.current.name).padding(.horizontal, 2) }
            .help("Scheme")
            TimelineView(.periodic(from: .now, by: 2)) { ctx in
                Text(ctx.date.formatted(date: .numeric, time: .shortened))
            }
            Button { store.lock() } label: { Text("🔒 Lock Screen") }.buttonStyle(.plain)
                .help("Lock Screen (⌥⌘L)")
        }
        .font(Theme.font(12)).foregroundStyle(Theme.fg)
        .padding(.horizontal, 10).frame(height: 26)
        .background(Theme.bg)
        .overlay(alignment: .top) { HLine() }
    }
}

struct SessionStatus: View {
    @ObservedObject var session: Session

    var body: some View {
        Text("Window \(session.size.rows)×\(session.size.cols)")
    }
}

// MARK: - Docks

struct DockHeader: View {
    let panes: [DockPane]
    @Binding var selection: DockPane
    var gear: (() -> [MItem])?
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(panes, id: \.self) { pane in
                HStack(spacing: 8) {
                    Rectangle().fill(color(pane)).frame(width: 6, height: 6)
                    Text(pane.rawValue).font(Theme.font(12)).foregroundStyle(Theme.fg)
                }
                .padding(.horizontal, 10).frame(height: 24)
                .background(selection == pane && panes.count > 1 ? Theme.hover : .clear)
                .contentShape(Rectangle())
                .onTapGesture { selection = pane }
            }
            Spacer()
            if let gear {
                MenuLabel(items: gear, highlight: false) {
                    Image(systemName: "gearshape").font(.system(size: 11)).frame(width: 22, height: 22)
                }
            }
            IconButton("xmark", size: 10, action: onClose)
        }
        .padding(.leading, 4).padding(.trailing, 2).frame(height: 28)
    }

    private func color(_ pane: DockPane) -> Color {
        switch pane {
        case .session: return Theme.focus
        case .shell: return Theme.error
        case .active: return .green
        case .filer: return .green
        }
    }
}

struct LeftDock: View {
    @EnvironmentObject var store: SessionStore
    @ObservedObject private var tm = ThemeManager.shared
    @State private var editing: SavedSession?

    var body: some View {
        VStack(spacing: 0) {
            DockHeader(panes: [.session, .shell, .active], selection: $store.leftPane, gear: {
                [.item("New Session...") { editing = SavedSession(name: "", group: "Default", target: SSHTarget(host: "")) },
                 .item("Reload ~/.ssh/config") { store.reloadHosts() }]
            }) { store.showLeftDock = false }
            switch store.leftPane {
            case .shell: ShellPane()
            case .active: ActivePane()
            default: SessionPane(library: store.library, editing: $editing)
            }
        }
        .background(Theme.bg)
        .sheet(item: $editing) { draft in
            SessionEditor(draft: draft, groups: store.library.groups) {
                store.library.upsert($0); editing = nil
            } onCancel: { editing = nil }
        }
    }
}

struct RightDock: View {
    @EnvironmentObject var store: SessionStore
    @State private var pane: DockPane = .filer

    var body: some View {
        VStack(spacing: 0) {
            DockHeader(panes: [.filer], selection: $pane) { store.showRightDock = false }
            FilerPanel()
        }
        .background(Theme.bg)
    }
}

/// Plain filter line edit with a bottom rule, as in the Session pane screenshot.
struct FilterField: View {
    @Binding var text: String
    var focusTick = 0
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text, prompt: Text("Filter").foregroundColor(Theme.placeholder))
            .textFieldStyle(.plain).font(Theme.font(12)).foregroundStyle(Theme.fg)
            .focused($focused)
            .padding(.horizontal, 6).frame(height: 24)
            .overlay(alignment: .bottom) { Rectangle().fill(focused ? Theme.focus : Theme.border).frame(height: 1) }
            .padding(.horizontal, 6)
            .onChange(of: focusTick) { _ in focused = true }
    }
}

struct TreeRow: View {
    let title: String
    var subtitle: String?
    let icon: String
    var iconColor: Color = Theme.muted
    var disclosure: Bool?          // nil: leaf
    /// Leaf rows: green dot when a tab to this session is connected, red when its tabs are all disconnected.
    var status: Bool?
    var depth = 0
    var selected = false
    @State private var hover = false

    var body: some View {
        HStack(spacing: 6) {
            Group {
                if let open = disclosure {
                    Image(systemName: "arrowtriangle.right.fill").font(.system(size: 7))
                        .rotationEffect(.degrees(open ? 90 : 0)).foregroundStyle(Theme.muted)
                } else if let status {
                    Circle().fill(status ? Color.green : Color.red.opacity(0.8)).frame(width: 7, height: 7)
                        .help(status ? "Connected" : "Disconnected")
                } else { Color.clear }
            }
            .frame(width: 10)
            Image(systemName: icon).font(.system(size: 12)).foregroundStyle(iconColor).frame(width: 16)
            Text(title).font(Theme.font(12)).foregroundStyle(Theme.fg).lineLimit(1).truncationMode(.middle)
            if let subtitle {
                Text(subtitle).font(Theme.font(11)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 4 + CGFloat(depth) * 16).frame(height: 22)
        .background(selected ? Theme.tab : (hover ? Theme.hover : .clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }
}

struct SessionPane: View {
    @EnvironmentObject var store: SessionStore
    @ObservedObject var library: SessionLibrary
    @Binding var editing: SavedSession?
    @State private var filter = ""
    @State private var expanded: Set<String> = []
    @State private var selected: String?
    /// Parent path of a group being created ("" for top level); nil when no prompt is shown.
    @State private var newGroupParent: String?
    @State private var newGroupName = ""

    private func matches(_ s: String) -> Bool { filter.isEmpty || s.localizedCaseInsensitiveContains(filter) }

    var body: some View {
        VStack(spacing: 0) {
            FilterField(text: $filter, focusTick: store.focusFilterTick).padding(.bottom, 6)
            GeometryReader { viewport in
                ScrollView {
                    VStack(spacing: 0) {
                        tree
                        // Empty space below the tree: click (or right-click) to create a session or a group.
                        Color.clear.frame(maxWidth: .infinity, minHeight: 40, maxHeight: .infinity)
                            .contentShape(Rectangle())
                            .onTapGesture { NativeMenu.popUpAtMouse(createItems(in: "")) }
                            .contextMenu {
                                Button("New Session...") { newSession(in: "") }
                                Button("New Group...") { askGroup(in: "") }
                            }
                    }
                    .frame(minHeight: viewport.size.height, alignment: .top)
                }
            }
        }
        .alert(newGroupParent.map { $0.isEmpty ? "New Group" : "New Group in \($0.replacingOccurrences(of: ">", with: " › "))" } ?? "",
               isPresented: Binding(get: { newGroupParent != nil }, set: { if !$0 { newGroupParent = nil } })) {
            TextField("Name", text: $newGroupName)
            Button("Create") {
                if let parent = newGroupParent, !newGroupName.trimmingCharacters(in: .whitespaces).isEmpty {
                    library.addGroup(parent.isEmpty ? newGroupName : parent + ">" + newGroupName)
                    if !parent.isEmpty { expanded.insert(parent) }
                }
                newGroupParent = nil
            }
            Button("Cancel", role: .cancel) { newGroupParent = nil }
        } message: {
            Text("Use \">\" for nested groups, e.g. prod>web.")
        }
    }

    private var tree: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(SessionTree.rows(library.items.filter { matches($0.name) || matches($0.target.host) },
                                     groups: filter.isEmpty ? library.emptyGroups : [],
                                     isOpen: isOpen)) { row in
                switch row.kind {
                case .folder(let path, let name, let open):
                    folder(path, name, open: open, depth: row.depth)
                case .session(let s):
                    TreeRow(title: s.name, subtitle: s.target.destination, icon: "terminal",
                            status: store.connectionStatus(for: s.target),
                            depth: row.depth, selected: selected == s.id.uuidString)
                        .onTapGesture(count: 2) { store.open(.ssh(s.target), name: s.name) }
                        .simultaneousGesture(TapGesture().onEnded { selected = s.id.uuidString })
                        .contextMenu {
                            Button("Open") { store.open(.ssh(s.target), name: s.name) }
                            Button("Open SCP (Two Panels)") { store.open(.scp(s.target), name: s.name) }
                            Button("Open CPU/Memory Monitor") { store.open(.monitor(s.target), name: s.name) }
                            Button("Edit...") { editing = s }
                            Button("Delete", role: .destructive) { library.remove(s) }
                        }
                }
            }
        }
    }

    private func newSession(in group: String) {
        editing = SavedSession(name: "", group: group.isEmpty ? "Default" : group, target: SSHTarget(host: ""))
    }

    private func askGroup(in parent: String) { newGroupName = ""; newGroupParent = parent }

    private func createItems(in group: String) -> [MItem] {
        [.item("New Session...") { newSession(in: group) }, .item("New Group...") { askGroup(in: group) }]
    }

    /// Groups start collapsed, as in WindTerm; an active filter expands everything.
    private func isOpen(_ group: String) -> Bool { !filter.isEmpty || expanded.contains(group) }

    private func folder(_ path: String, _ name: String, open: Bool, depth: Int) -> some View {
        TreeRow(title: name, icon: "folder.fill", iconColor: Color(red: 0.36, green: 0.69, blue: 0.93),
                disclosure: open, depth: depth)
            .onTapGesture { if expanded.contains(path) { expanded.remove(path) } else { expanded.insert(path) } }
            .contextMenu {
                Button("New Session in Group...") { newSession(in: path) }
                Button("New Subgroup...") { askGroup(in: path) }
                if !library.hasSessions(in: path) {
                    Divider()
                    Button("Delete Group", role: .destructive) { library.removeGroup(path) }
                }
            }
    }
}

/// Flattens saved sessions into tree rows; WindTerm nests groups with ">" ("prod>web").
enum SessionTree {
    enum Kind { case folder(path: String, name: String, open: Bool), session(SavedSession) }
    struct Row: Identifiable {
        let id: String
        let depth: Int
        let kind: Kind
    }

    private final class Node {
        var children: [String: Node] = [:]
        var sessions: [SavedSession] = []
    }

    static func rows(_ items: [SavedSession], groups: [String] = [], isOpen: (String) -> Bool) -> [Row] {
        let root = Node()
        func node(for group: String) -> Node {
            var node = root
            for part in group.split(separator: ">").map({ $0.trimmingCharacters(in: .whitespaces) }) where !part.isEmpty {
                if node.children[part] == nil { node.children[part] = Node() }
                node = node.children[part]!
            }
            return node
        }
        for g in groups { _ = node(for: g) }
        for s in items { node(for: s.group).sessions.append(s) }
        var out: [Row] = []
        func walk(_ node: Node, _ prefix: String, _ depth: Int) {
            for name in node.children.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
                let path = prefix.isEmpty ? name : prefix + ">" + name
                let open = isOpen(path)
                out.append(Row(id: "g:" + path, depth: depth, kind: .folder(path: path, name: name, open: open)))
                if open { walk(node.children[name]!, path, depth + 1) }
            }
            for s in node.sessions.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
                out.append(Row(id: s.id.uuidString, depth: depth, kind: .session(s)))
            }
        }
        walk(root, "", 0)
        return out
    }
}

/// Open tabs with live connection state; click switches to the tab.
struct ActivePane: View {
    @EnvironmentObject var store: SessionStore
    @State private var filter = ""

    var body: some View {
        VStack(spacing: 0) {
            FilterField(text: $filter).padding(.bottom, 6)
            let items = store.sessions.enumerated().filter { filter.isEmpty || $0.element.title.localizedCaseInsensitiveContains(filter) }
            if items.isEmpty {
                Text(store.sessions.isEmpty ? "No open sessions" : "No matches")
                    .font(Theme.font(12)).foregroundStyle(Theme.muted).padding(.top, 12)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(items, id: \.element.id) { i, s in
                        ActiveRow(session: s, number: i + 1, selected: store.selection == s.id)
                    }
                }
            }
        }
    }
}

struct ActiveRow: View {
    @EnvironmentObject var store: SessionStore
    @ObservedObject var session: Session
    let number: Int
    let selected: Bool

    private var icon: String {
        switch session.kind {
        case .local, .shell: return "apple.terminal"
        case .ssh: return "terminal"
        case .scp: return "arrow.left.arrow.right"
        case .monitor: return "chart.xyaxis.line"
        }
    }

    private var detail: String {
        switch session.kind {
        case .local: return "zsh"
        case .shell(let p): return p
        case .ssh(let t), .scp(let t), .monitor(let t): return t.destination
        }
    }

    var body: some View {
        TreeRow(title: "\(number) \(session.title)", subtitle: detail, icon: icon, status: session.connected,
                selected: selected)
            .onTapGesture { store.selection = session.id }
            .contextMenu {
                Button("Activate") { store.selection = session.id }
                if case .ssh(let t) = session.kind {
                    Button("Open SCP (Two Panels)") { store.open(.scp(t), name: session.title) }
                    Button("Open CPU/Memory Monitor") { store.open(.monitor(t), name: session.title) }
                }
                if case .ssh = session.kind {
                    if session.connected {
                        Button("Disconnect") { session.terminalView?.terminate() }
                    } else {
                        Button("Reconnect") { session.connected = true; session.generation += 1 }
                    }
                }
                Divider()
                Button("Close") { store.close(session) }
            }
    }
}

struct ShellPane: View {
    @EnvironmentObject var store: SessionStore
    @State private var filter = ""
    @State private var selected: String?

    var body: some View {
        VStack(spacing: 0) {
            FilterField(text: $filter).padding(.bottom, 6)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(SessionStore.shells.filter { filter.isEmpty || $0.localizedCaseInsensitiveContains(filter) },
                            id: \.self) { path in
                        TreeRow(title: (path as NSString).lastPathComponent, subtitle: path, icon: "apple.terminal",
                                selected: selected == path)
                            .onTapGesture(count: 2) { store.open(.shell(path)) }
                            .simultaneousGesture(TapGesture().onEnded { selected = path })
                            .contextMenu { Button("Open") { store.open(.shell(path)) } }
                    }
                }
            }
        }
    }
}

// MARK: - Lock screen (Window.LockScreen)

/// While locked, swallows every key press in the app except Return/Enter (the Unlock button) and ⌘Q,
/// so nothing can be typed into a shell or triggered through menu shortcuts under the overlay.
struct LockKeyMonitor: NSViewRepresentable {
    let store: SessionStore

    final class Coordinator {
        var monitor: Any?
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak store] event in
            guard let store, store.locked else { return event }
            return Self.allowedWhileLocked(event) ? event : nil
        }
        return NSView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    static func allowedWhileLocked(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        if mods.isEmpty, event.keyCode == 36 || event.keyCode == 76 { return true }        // Return, keypad Enter
        return mods == .command && event.charactersIgnoringModifiers?.lowercased() == "q"
    }
}

struct LockOverlay: View {
    @EnvironmentObject var store: SessionStore

    var body: some View {
        ZStack {
            Theme.bg
            VStack(spacing: 14) {
                Image(systemName: "lock.fill").font(.system(size: 36)).foregroundStyle(Theme.muted)
                Text("Screen locked").font(Theme.font(14)).foregroundStyle(Theme.fg)
                Button("Unlock") { store.unlock() }.keyboardShortcut(.defaultAction)
            }
        }
        .onAppear { store.unlock() }
    }
}

// MARK: - Session editor

struct SessionEditor: View {
    @State var draft: SavedSession
    let groups: [String]
    let onSave: (SavedSession) -> Void
    let onCancel: () -> Void
    @State private var port = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Session").font(.headline)
            Form {
                TextField("Name", text: $draft.name)
                TextField("Group", text: $draft.group)
                TextField("Host", text: $draft.target.host)
                TextField("User", text: Binding(get: { draft.target.user ?? "" }, set: { draft.target.user = $0.isEmpty ? nil : $0 }))
                TextField("Port", text: $port)
                TextField("Identity file", text: Binding(get: { draft.target.identityFile ?? "" },
                                                         set: { draft.target.identityFile = $0.isEmpty ? nil : $0 }))
            }
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                Button("Save") {
                    var s = draft
                    s.target.port = Int(port)
                    if s.name.isEmpty { s.name = s.target.host }
                    if s.group.isEmpty { s.group = "Default" }
                    onSave(s)
                }
                .keyboardShortcut(.defaultAction).disabled(draft.target.host.isEmpty)
            }
        }
        .padding(16).frame(width: 380)
        .onAppear { port = draft.target.port.map(String.init) ?? "" }
    }
}
