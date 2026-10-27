import SwiftUI
import SwiftTerm

struct SessionTerminalView: NSViewRepresentable {
    let session: Session
    var onExit: () -> Void
    @ObservedObject private var tm = ThemeManager.shared

    func makeCoordinator() -> Coordinator { Coordinator(session: session, onExit: onExit) }

    func makeNSView(context: Context) -> PtyTerminalView {
        let view = PtyTerminalView(frame: .zero)
        view.processDelegate = context.coordinator
        view.caretColor = NSColor.systemOrange
        session.terminalView = view
        apply(to: view, coordinator: context.coordinator)
        let cmd = session.command
        view.startProcess(executable: cmd.path, args: cmd.args, environment: session.environment,
                          currentDirectory: session.isLocal ? NSHomeDirectory() : nil)
        return view
    }

    func updateNSView(_ nsView: PtyTerminalView, context: Context) {
        apply(to: nsView, coordinator: context.coordinator)
    }

    private func apply(to view: PtyTerminalView, coordinator: Coordinator) {
        let key = "\(tm.current.name)|\(tm.fontSize)|\(tm.highlightOutput)|\(tm.gpuRendering)"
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
        view.wantsMetal = tm.gpuRendering
        view.highlighter.color = { [t] in t.color(forScope: $0) }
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
            SessionTerminalView(session: session, onExit: onExit).id(session.generation)
        }
    }
}
