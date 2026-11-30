import SwiftUI
import SwiftTerm

/// Hosts one session's terminal. Only the active tab's terminal is in the view hierarchy: a background terminal
/// is detached from the window with Metal turned off first, so it holds no drawables (three full-window
/// surfaces, about 16 MB each on a Retina display) and no glyph atlas. The container keeps the terminal, and
/// with it the process and the scrollback, alive while the tab is in the background.
final class TerminalContainerView: NSView {
    let terminal: PtyTerminalView

    init(terminal: PtyTerminalView) {
        self.terminal = terminal
        super.init(frame: .zero)
        terminal.autoresizingMask = [.width, .height]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var isTerminalAttached: Bool { terminal.superview === self }

    /// Puts the terminal on screen and lets `wantsMetal` take effect; or takes it off screen after turning
    /// Metal off while it still has a window, which is what frees the renderer.
    func setActive(_ active: Bool, metal: Bool) {
        if active {
            if !isTerminalAttached {
                terminal.frame = bounds
                addSubview(terminal)
            }
            terminal.wantsMetal = metal
        } else {
            terminal.wantsMetal = false
            if isTerminalAttached { terminal.removeFromSuperview() }
        }
    }
}

struct SessionTerminalView: NSViewRepresentable {
    let session: Session
    var active: Bool
    var onExit: () -> Void
    @ObservedObject private var tm = ThemeManager.shared

    func makeCoordinator() -> Coordinator { Coordinator(session: session, onExit: onExit) }

    func makeNSView(context: Context) -> TerminalContainerView {
        let view = PtyTerminalView(frame: .zero)
        view.processDelegate = context.coordinator
        view.caretColor = NSColor.systemOrange
        session.terminalView = view
        let container = TerminalContainerView(terminal: view)
        apply(to: container, coordinator: context.coordinator)
        let cmd = session.command
        view.startProcess(executable: cmd.path, args: cmd.args, environment: session.environment,
                          currentDirectory: session.isLocal ? NSHomeDirectory() : nil)
        return container
    }

    func updateNSView(_ nsView: TerminalContainerView, context: Context) {
        apply(to: nsView, coordinator: context.coordinator)
    }

    private func apply(to container: TerminalContainerView, coordinator: Coordinator) {
        let view = container.terminal
        let key = "\(tm.current.name)|\(tm.fontSize)|\(tm.highlightOutput)|\(tm.gpuRendering)|\(active)"
        guard coordinator.appliedKey != key else { return }
        coordinator.appliedKey = key
        let t = tm.current
        view.nativeBackgroundColor = t.background
        view.nativeForegroundColor = t.foreground
        view.installColors(t.ansi.map { c in
            let s = c.usingColorSpace(.sRGB) ?? c
            return SwiftTerm.Color(red: UInt16(s.redComponent * 65535), green: UInt16(s.greenComponent * 65535),
                                   blue: UInt16(s.blueComponent * 65535))
        })
        view.font = tm.terminalFont()
        view.highlighter.enabled = tm.highlightOutput
        view.highlighter.color = { [t] in t.color(forScope: $0) }
        container.setActive(active, metal: tm.gpuRendering)
        view.scheduleHighlight()
    }

    @MainActor final class Coordinator: NSObject, PtyTerminalViewDelegate {
        let session: Session
        let onExit: () -> Void
        var appliedKey = ""
        init(session: Session, onExit: @escaping () -> Void) {
            self.session = session
            self.onExit = onExit
        }

        func sizeChanged(source: PtyTerminalView, newCols: Int, newRows: Int) {
            session.size = (newRows, newCols)
        }
        func setTerminalTitle(source: PtyTerminalView, title: String) {
            // Only local shells may retitle their tab: a remote host could otherwise make its tab look
            // like another server.
            if session.isLocal, !title.isEmpty { session.title = String(title.prefix(200)) }
        }
        func hostCurrentDirectoryUpdate(source: PtyTerminalView, directory: String?) {
            session.cwd = directory.flatMap { URL(string: $0)?.path } ?? directory
        }
        func processTerminated(source: PtyTerminalView, exitCode: Int32?) {
            // A finished local shell closes its tab; a dropped SSH connection stays for reconnect.
            if session.isLocal { onExit() } else { session.connected = false; source.offerRestart() }
        }
        func restartRequested(source: PtyTerminalView) {
            session.connected = true
            source.restartProcess()
        }
    }
}

/// Observes the session so a generation bump rebuilds the terminal.
struct TerminalHost: View {
    @ObservedObject var session: Session
    var active = true
    var onExit: () -> Void
    var body: some View {
        if case .scp(let target) = session.kind {
            ScpView(request: ScpRequest(name: session.title, target: target), isVisibleTab: active)
        } else if case .monitor(let target) = session.kind {
            MonitorView(name: session.title, target: target)
        } else {
            SessionTerminalView(session: session, active: active, onExit: onExit).id(session.generation)
        }
    }
}
