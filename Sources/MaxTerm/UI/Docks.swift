import SwiftUI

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
    @EnvironmentObject var store: SessionStore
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
            .onExitCommand { store.focusTerminal() }      // Esc hands the keyboard back to the terminal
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
            // The name wins over the address: it keeps its full width and only the subtitle shrinks.
            Text(title).font(Theme.font(12)).foregroundStyle(Theme.fg).lineLimit(1).truncationMode(.tail)
                .layoutPriority(1)
            if let subtitle {
                Text(subtitle).font(Theme.font(11)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 4 + CGFloat(depth) * 16).frame(height: 22)
        .background(selected ? Theme.tab : (hover ? Theme.hover : .clear))
        .contentShape(Rectangle())
        .help(subtitle.map { "\(title)  \($0)" } ?? title)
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
                            Button("Clone...") { editing = library.clone(s) }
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

    /// Groups start collapsed; an active filter expands everything.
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

/// Flattens saved sessions into tree rows; nested groups are written with ">" ("prod>web").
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
                        Button("Reconnect") { store.reconnect(session) }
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
