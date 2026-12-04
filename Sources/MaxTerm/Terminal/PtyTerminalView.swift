import AppKit
import SwiftTerm

/// Events a hosted terminal reports to its owner (the subset of LocalProcessTerminalViewDelegate we use).
@MainActor protocol PtyTerminalViewDelegate: AnyObject {
    func sizeChanged(source: PtyTerminalView, newCols: Int, newRows: Int)
    func setTerminalTitle(source: PtyTerminalView, title: String)
    func hostCurrentDirectoryUpdate(source: PtyTerminalView, directory: String?)
    func processTerminated(source: PtyTerminalView, exitCode: Int32?)
    /// Enter was pressed after the process ended (see `offerRestart`).
    func restartRequested(source: PtyTerminalView)
}

/// A terminal view that owns its pty process (public LocalProcess + feed()) and highlights its output with a
/// `ViewportHighlighter` layer over the parsed screen. Output bytes reach the emulator unchanged.
final class PtyTerminalView: TerminalView, TerminalViewDelegate, LocalProcessDelegate {
    let highlighter = ViewportHighlighter()
    private var highlightScheduled = false
    weak var processDelegate: PtyTerminalViewDelegate?
    private(set) var process: LocalProcess!
    private var launch: (executable: String, args: [String], environment: [String]?, currentDirectory: String?)?
    /// Set by `offerRestart` once the process has ended: input is no longer sent, Enter asks to restart.
    private(set) var awaitingRestart = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        terminalDelegate = self
        process = LocalProcess(delegate: self, dispatchQueue: .main, directDelivery: true)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func startProcess(executable: String, args: [String], environment: [String]?, currentDirectory: String?) {
        launch = (executable, args, environment, currentDirectory)
        process.startProcess(executable: executable, args: args, environment: environment, currentDirectory: currentDirectory)
    }

    /// Prints a hint below the output and waits for Enter (a dropped or closed SSH connection).
    func offerRestart() {
        awaitingRestart = true
        feed(text: "\r\n\u{1b}[0;7m Disconnected. Press Enter to reconnect. \u{1b}[0m\r\n")
    }

    /// Runs the same command again in this view, keeping the scrollback. A fresh LocalProcess is used
    /// because one that has exited cannot be started again.
    func restartProcess() {
        guard let launch else { return }
        if process.running { process.terminate() }
        awaitingRestart = false
        process = LocalProcess(delegate: self, dispatchQueue: .main, directDelivery: true)
        feed(text: "\r\n")
        process.startProcess(executable: launch.executable, args: launch.args,
                             environment: launch.environment, currentDirectory: launch.currentDirectory)
        var size = getWindowSize()
        _ = process.updateWindowSize(&size)
    }

    func terminate() { process.terminate() }

    // MARK: Highlighting

    /// SwiftTerm 2 keeps its `Terminal` internal (the view's `terminal` property). The highlighter needs the
    /// parsed rows, so the object is looked up once by reflection; everything done with it afterwards is public
    /// API under the terminal's own lock. SwiftTerm is pinned to an exact version and
    /// `testViewportHighlighterReachesTerminal` fails if the property ever moves.
    private(set) lazy var engine: Terminal? = {
        var mirror: Mirror? = Mirror(reflecting: self)
        while let m = mirror {
            for child in m.children where child.label == "terminal" {
                if let t = child.value as? Terminal { return t }
            }
            mirror = m.superclassMirror
        }
        return nil
    }()

    /// Coalesces highlight passes to at most one per 30 ms, however many output chunks arrive.
    func scheduleHighlight() {
        guard !highlightScheduled else { return }
        highlightScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            guard let self else { return }
            self.highlightScheduled = false
            self.highlightNow()
        }
    }

    func highlightNow() {
        guard let engine else { return }
        if highlighter.pass(engine) { feed(byteArray: []) }      // an empty feed wakes the renderer
    }

    /// Metal draws each cell as a GPU quad from a glyph atlas, which keeps fast output and large windows smooth.
    /// It can only be set up once the view is in a window; when Metal is unavailable CoreGraphics stays.
    var wantsMetal = true {
        didSet { if wantsMetal != oldValue { applyRenderer() } }
    }

    /// A click takes the keyboard. AppKit would do it for the view under the pointer, but with Metal that is
    /// SwiftTerm's layer view, which refuses the keyboard, so it stayed with the sidebar filter or the address bar.
    override func mouseDown(with event: NSEvent) {
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
        super.mouseDown(with: event)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyRenderer()
    }

    private func applyRenderer() {
        guard wantsMetal != isUsingMetalRenderer else { return }
        guard !wantsMetal || window != nil else { return }     // turning Metal off needs no window
        do {
            try setUseMetal(wantsMetal)
        } catch MetalError.rendererBusy {
            // A frame is in flight; the renderer is released once it lands.
            DispatchQueue.main.async { [weak self] in self?.applyRenderer() }
        } catch {
            wantsMetal = false
        }
    }

    // MARK: LocalProcessDelegate. Bytes arrive on the pty parse thread (directDelivery), lifecycle events on main.

    func dataReceived(slice: ArraySlice<UInt8>) {
        feed(byteArray: slice)                                   // thread-safe: parses off the main thread
        DispatchQueue.main.async { [weak self] in self?.scheduleHighlight() }
    }

    func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        guard source === process else { return }              // a process replaced by restartProcess()
        processDelegate?.processTerminated(source: self, exitCode: exitCode)
    }

    func getWindowSize() -> winsize {
        let d = terminalDimensions
        return winsize(ws_row: UInt16(max(1, d.rows)), ws_col: UInt16(max(1, d.cols)), ws_xpixel: 0, ws_ypixel: 0)
    }

    // MARK: TerminalViewDelegate

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        guard awaitingRestart else { process.send(data: data); return }
        if data.contains(13) || data.contains(10) { processDelegate?.restartRequested(source: self) }
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        var size = getWindowSize()
        _ = process.updateWindowSize(&size)
        processDelegate?.sizeChanged(source: self, newCols: newCols, newRows: newRows)
        scheduleHighlight()
    }

    func setTerminalTitle(source: TerminalView, title: String) {
        processDelegate?.setTerminalTitle(source: self, title: title)
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        processDelegate?.hostCurrentDirectoryUpdate(source: self, directory: directory)
    }

    func scrolled(source: TerminalView, position: Double) { scheduleHighlight() }
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}

    /// OSC 52 write: programs (vim, tmux) may set the clipboard; capped so output can't flood it.
    func clipboardCopy(source: TerminalView, content: Data) {
        guard content.count <= 1 << 20, let text = String(data: content, encoding: .utf8) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// OSC 52 read is refused: any remote host, or a file you `cat`, could otherwise silently read the clipboard.
    func clipboardRead(source: TerminalView) -> Data? { nil }

    /// Links in output (OSC 8 or detected URLs) open only for web and mail schemes; output controls the URL,
    /// so file:, custom app schemes and the like are ignored.
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard let url = Self.safeLinkURL(link) else { return }
        NSWorkspace.shared.open(url)
    }

    static func safeLinkURL(_ link: String) -> URL? {
        guard let url = URL(string: link), let scheme = url.scheme?.lowercased(),
              ["http", "https", "mailto"].contains(scheme) else { return nil }
        return url
    }
}
