# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

MaxTerm is a native macOS terminal and SSH client: SwiftUI + AppKit, built with SwiftPM on top of SwiftTerm.
It targets macOS 13+. It needs Xcode 26 or later, because SwiftTerm requires Swift tools 6.2 (`Package.swift`
itself still declares tools 5.9; the requirement comes from the dependency). The fallback Release workflow runs on `macos-26`.

## Commands

```sh
make build                     # swift build (debug)
make test                      # swift test
swift test --filter ConfigTransferTests                                   # one test class
swift test --filter ConfigTransferTests/testImportMergeAddsUpdatesAndBacksUp   # one test
make run                       # run the debug build
make app                       # dist/MaxTerm.app: release, ad-hoc signature, hardened runtime
make dmg ARCH=universal        # ARCH: arm64 | x86_64 (intel) | universal; empty means this Mac's arch
VERSION=1.2.3 make release     # tests, three DMGs, tag, GitHub Release, cask; needs a clean main equal to origin/main
VERSION=1.2.3 make release     # tests, three DMGs, tag, GitHub Release, cask; needs a clean main equal to origin/main
make clean                     # removes .build and dist
PREVIEW_OUT=/tmp/monitor.png swift test --filter RenderPreview          # render the monitor tab with fake data
MAXTERM_BENCH=1 swift test -c release --filter TerminalBenchmark        # pty throughput, 300k lines
```

`RenderPreview` and `TerminalBenchmark` skip themselves unless their environment variable is set, so a plain
`make test` never runs them.

The binary has modes besides the GUI, dispatched in `App/Main.swift`:
- `MaxTerm mcp`: an MCP server over stdio.
- `MaxTerm export-config <file|->`: writes the configuration to a file or to stdout.
- `MaxTerm import-config <file> [--replace]`: reads a configuration file and merges it, or replaces with `--replace`.

There is no linter. Follow the style in `.editorconfig`: 4 spaces, lines up to about 120 characters.
Comments explain why, not what.

## Architecture

Code lives in the folder of its feature (`Sources/MaxTerm/<Area>/`) and its tests in
`Tests/MaxTermTests/<Area>Tests.swift`.

- **Tabs.** `SessionStore` (`Sessions/Session.swift`) is the `@MainActor` model of the open tabs.
  - Each `Session` has a `SessionKind`: `.local`, `.shell(path)`, `.ssh`, `.scp` or `.monitor`. The last three each carry an `SSHTarget`.
  - `TerminalHost` (`Terminal/TerminalView.swift`) picks the view for the kind: `ScpView`, `MonitorView`, or a terminal.
  - Only the active tab's terminal is in the view hierarchy. `TerminalContainerView` keeps a background tab's `PtyTerminalView` (and its process) alive but detached, with Metal turned off first, so a background tab holds no drawables or glyph atlas. SCP and monitor tabs stay in the `ZStack` at opacity 0 because their SwiftUI state lives in the view.
  - Bumping `Session.generation` rebuilds the terminal view.
  - `SSHConfig` parses `Host` blocks from `~/.ssh/config` (wildcards skipped) for the address bar and Open Recent.
- **Terminal.** `PtyTerminalView` is a plain SwiftTerm `TerminalView` that drives SwiftTerm's public `LocalProcess` itself; pty bytes are fed unchanged.
  - Highlighting works like WindTerm's: `ViewportHighlighter` recolors plain cells of the visible rows that changed (tracked by `BufferLine.generation`), at most one pass per 30 ms, and restores the original attributes before re-tokenizing a row. Tokens come from `OutputLexer`.
  - SwiftTerm 2 hides `Terminal` from the view; `PtyTerminalView.engine` gets it by reflection and then uses only public API under `terminalLock`. That is why SwiftTerm is pinned `exact` in `Package.swift`; `testViewportHighlighterReachesTerminal` catches a rename.
  - Find (`Terminal/Search.swift`): matching and selection are SwiftTerm's; `SearchModel` only adds the bar and the "N of M" counter, which it computes from a select-all copy because the buffer is internal.
  - Metal rendering is on by default (`ThemeManager.gpuRendering`).
  - Ending the process works differently by tab type:
    - a local shell closes its tab;
    - an SSH tab calls `offerRestart()`, and then Enter calls `restartProcess()`, which starts a fresh `LocalProcess` in the same view so the scrollback is kept.
- **Key handling.** Shortcuts that the terminal would otherwise swallow (⌃F for find, everything while locked) are
  local `NSEvent` monitors installed by `NSViewRepresentable`s (`FindKeyMonitor`, `LockKeyMonitor`) that run before the terminal view.
- **Saved sessions.** `SessionLibrary` owns `~/.maxterm/sessions.json` and `groups.json`.
  - Groups are paths joined with `>` (`prod>web`). A group exists if a session uses it, or if it is listed in `groups.json` (groups with no sessions yet).
  - Other processes edit these files too (`MaxTerm mcp`, `import-config`). The app watches the `~/.maxterm` folder and calls `reload()`; writes are atomic renames, so it watches the folder, not the files.
- **MCP.** `MCPServer` handles JSON-RPC 2.0, one message per line. Its tools are in `SessionTools`, which calls `SessionLibrary` directly.
  - `open_session` opens a `maxterm://open?session=<id>&kind=…` URL, handled by `SessionStore.handle(url:)`.
  - Those links only open sessions that are already saved; they never take a raw host from the URL.
- **Configuration.** `AppPaths` resolves `~/.maxterm`; the `MAXTERM_HOME` environment variable overrides it. It is resolved once per process.
  - `Settings.shared` keeps `settings.json` in memory and saves it on every `set`. A running app therefore overwrites settings written by another process unless something calls `reload()`; `ThemeManager.shared.reload()` does that after an import.
  - `ConfigTransfer` bundles settings, sessions, groups and the files in `themes/` and `fonts/` into one JSON file. Importing first backs up what it will change to `backups/`.
- **Themes.** `ThemeManager.shared` holds the current theme, font size and highlighting flag. `ThemeLoader` reads `~/.maxterm/themes/<name>/scheme.theme`, which is JSON with `//` comment lines, plus an optional Qt-style `gui.theme`.
  - Views read colors through the static `Theme` accessors.
  - Sheets and windows must use `ThemedWindow`, so the window appearance matches the theme. Without it, text came out white on white.
- **SCP and monitor tabs.** They run `ssh`/`scp` through `Process` with `BatchMode=yes` (`Files/Filer.swift`), so they only work with key or agent authentication. Calls to one host share an ssh master through `~/.maxterm/sockets` (`FilerModel.sshBase`); the multiplexing options are dropped when that path would exceed the Unix socket limit.
  - Transfers (`Files/ScpTransfer.swift`) run `scp` in a pty through SwiftTerm's `LocalProcess`, because scp prints its progress meter only to a tty; `ScpProgressLine` parses those lines.
  - The monitor samples a Linux host every 2 s over one SSH connection (`Monitor/MonitorModel.swift`).
- **Menus.** There are two parallel sets, and new commands usually need adding to both:
  - the macOS menu in `.commands` (`App/MaxTermApp.swift`);
  - the in-window, WindTerm-style menu bar built from `MItem` lists in `App/AppActions.swift` and rendered by `UI/NativeMenu.swift`.

## Conventions and constraints

- **Tests.** Test classes inherit from `MaxTermTestCase`, which sets `MAXTERM_HOME` to a temporary folder so tests never touch the real `~/.maxterm`.
  - Tests share that folder within a run, so tests that use `SessionLibrary` put their sessions under a unique top-level group.
  - Code that parses input from a remote host, a file or terminal output needs a hostile-input test (see `SecurityTests.swift`).
- **External commands.**
  - Run external tools with argument arrays, never through a shell string.
  - Quote remote commands with `shellQuote`.
  - ssh and scp operands always follow `--`: `SSHTarget.sshArgs` / `scpOptions`.
  - Hosts and users must pass `SSHTarget.isSafeComponent`, which rejects values that look like options, such as `-oProxyCommand=`.
- **Config files.** Write them with `AppPaths.writePrivate`, which sets mode 0600; the folder is 0700. Never import, store or print passwords.
- **Security behavior to keep:**
  - OSC 52 may set the clipboard but never read it.
  - Links open only for `http`, `https` and `mailto`.
  - Only local shells may retitle their tab.
  - Lock Screen blocks input and menu actions.
- **CI.** There is no build on GitHub on push, PR or tag: tests and packaging run in `make release`. Run
  `make test` locally before pushing. `secrets.yml` runs gitleaks over the whole history on every push and PR, so
  a leaked secret in any commit fails it.
- **Releases.** The version comes from the latest `v*` git tag, or set it with `VERSION=1.2.3 make dmg`.
  - `VERSION=1.2.3 make release` (`scripts/release.sh`) releases from this Mac: tests, three DMGs, tag, GitHub Release, and `Casks/maxterm.rb` through `scripts/update-cask.sh`.
  - `.github/workflows/release.yml` is the fallback: started by hand for an existing tag, never by a tag push.
- **Documentation.** User-facing features are documented in `README.md`: features, configuration, MCP tools, shortcuts. Update it together with the code.
