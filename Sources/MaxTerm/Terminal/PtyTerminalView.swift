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

/// A terminal view that owns its pty process and passes the output through `OutputHighlighter`.
/// SwiftTerm's LocalProcessTerminalView feeds process output straight to its renderer through an
/// internal adapter, so there is no hook there; this view uses the public LocalProcess + feed() instead.
final class PtyTerminalView: TerminalView, TerminalViewDelegate, LocalProcessDelegate {
    let highlighter = OutputHighlighter()
    weak var processDelegate: PtyTerminalViewDelegate?
    private(set) var process: LocalProcess!
    private var launch: (executable: String, args: [String], environment: [String]?, currentDirectory: String?)?
    /// Set by `offerRestart` once the process has ended: input is no longer sent, Enter asks to restart.
    private(set) var awaitingRestart = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        terminalDelegate = self
        process = LocalProcess(delegate: self, dispatchQueue: .main)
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
        process = LocalProcess(delegate: self, dispatchQueue: .main)
        feed(text: "\r\n")
        process.startProcess(executable: launch.executable, args: launch.args,
                             environment: launch.environment, currentDirectory: launch.currentDirectory)
        var size = getWindowSize()
        _ = process.updateWindowSize(&size)
    }

    func terminate() { process.terminate() }

    // MARK: LocalProcessDelegate (delivered on the main queue)

    func dataReceived(slice: ArraySlice<UInt8>) {
        let bytes = highlighter.process(slice)
        if !bytes.isEmpty { feed(byteArray: bytes[...]) }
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
    }

    func setTerminalTitle(source: TerminalView, title: String) {
        processDelegate?.setTerminalTitle(source: self, title: title)
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        processDelegate?.hostCurrentDirectoryUpdate(source: self, directory: directory)
    }

    func scrolled(source: TerminalView, position: Double) {}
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
