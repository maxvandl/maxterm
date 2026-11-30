import SwiftUI

// Main window, top to bottom:
//   native title strip → menu bar (app menus + Search/Tunnels/Focus Mode) →
//   [left dock: Session | Shell] [tab bar / toolbar + address bar / find bar / terminal] [right dock: Filer] →
//   status bar ("Ready" … Window r×c, scheme, date, Lock Screen).

struct ContentView: View {
    @EnvironmentObject var store: SessionStore
    @ObservedObject private var tm = ThemeManager.shared

    var body: some View {
        let full = !store.focusMode
        VStack(spacing: 0) {
            if full && store.showMenuBar { MenuBarView() }
            HStack(spacing: 0) {
                if full && store.showLeftDock {
                    LeftDock().frame(width: store.leftDockWidth)
                    DockResizer(width: $store.leftDockWidth, edge: .leading)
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
                    DockResizer(width: $store.rightDockWidth, edge: .trailing)
                    RightDock().frame(width: store.rightDockWidth)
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

/// The 1 px line between a dock and the terminal, with a 6 px drag strip over it that resizes the dock.
/// `edge` is the dock's side of the window, so dragging toward the terminal widens either dock.
struct DockResizer: View {
    @Binding var width: CGFloat
    let edge: HorizontalEdge
    @State private var startWidth: CGFloat?

    static let range: ClosedRange<CGFloat> = 160...640
    static func clamp(_ w: Double) -> CGFloat { min(max(CGFloat(w), range.lowerBound), range.upperBound) }

    var body: some View {
        VLine()
            .frame(width: 6)   // hit area; the line stays 1 px
            .contentShape(Rectangle())
            .onHover { $0 ? NSCursor.resizeLeftRight.push() : NSCursor.pop() }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { g in
                    let start = startWidth ?? width
                    startWidth = start
                    let delta = edge == .leading ? g.translation.width : -g.translation.width
                    width = Self.clamp(start + delta)
                }
                .onEnded { _ in startWidth = nil })
    }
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

// MARK: - Menu bar (bottom rule, compact items, blue highlight on the open menu)

struct MenuBarView: View {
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

// MARK: - Tab bar (numbers on the first nine tabs, middle-truncated titles, double-click closes)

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

// MARK: - Toolbar (new session + Open Recent, disconnect, reconnect, address bar, more)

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

// MARK: - Status bar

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
