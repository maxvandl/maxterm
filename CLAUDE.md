# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

MaxTerm is a native macOS terminal and SSH client: SwiftUI + AppKit, built with SwiftPM on top of SwiftTerm.
It targets macOS 13+. It needs Xcode 26 or later, because SwiftTerm requires Swift tools 6.2.

## Commands

```sh
make build                     # swift build (debug)
make test                      # swift test
swift test --filter ConfigTransferTests                                   # one test class
swift test --filter ConfigTransferTests/testImportMergeAddsUpdatesAndBacksUp   # one test
make run                       # run the debug build
make app                       # dist/MaxTerm.app: release, ad-hoc signature, hardened runtime
make dmg ARCH=universal        # ARCH: arm64 | x86_64 (intel) | universal; empty means this Mac's arch
PREVIEW_OUT=/tmp/monitor.png swift test --filter RenderPreview          # render the monitor tab with fake data
```

The binary has modes besides the GUI, dispatched in `App/Main.swift`:
- `MaxTerm mcp`: an MCP server over stdio.
- `MaxTerm export-config <file|->`: writes the configuration to a file or to stdout.
- `MaxTerm import-config <file> [--replace]`: reads a configuration file and merges it, or replaces with `--replace`.

There is no linter. Follow the style in `.editorconfig`: 4 spaces, lines up to about 120 characters.

## Architecture

- **Tabs.** `SessionStore` (`Sessions/Session.swift`) is the `@MainActor` model of the open tabs.
  - Each `Session` has a `SessionKind`: `.local`, `.shell(path)`, `.ssh`, `.scp` or `.monitor`. The last three each carry an `SSHTarget`.
  - `TerminalHost` (`Terminal/TerminalView.swift`) picks the view for the kind: `ScpView`, `MonitorView`, or a terminal.
  - Bumping `Session.generation` rebuilds the terminal view.
- **Terminal.** `PtyTerminalView` is a plain SwiftTerm `TerminalView` that drives SwiftTerm's public `LocalProcess` itself; pty bytes are fed unchanged.
  - Highlighting works like WindTerm's: `ViewportHighlighter` recolors plain cells of the visible rows that changed (tracked by `BufferLine.generation`), at most one pass per 30 ms, and restores the original attributes before re-tokenizing a row. Tokens come from `OutputLexer`.
  - SwiftTerm 2 hides `Terminal` from the view; `PtyTerminalView.engine` gets it by reflection and then uses only public API under `terminalLock`. That is why SwiftTerm is pinned `exact` in `Package.swift`; `testViewportHighlighterReachesTerminal` catches a rename.
  - Metal rendering is on by default (`ThemeManager.gpuRendering`).
  - Ending the process works differently by tab type:
    - a local shell closes its tab;
    - an SSH tab calls `offerRestart()`, and then Enter calls `restartProcess()`, which starts a fresh `LocalProcess` in the same view so the scrollback is kept.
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
- **SCP and monitor tabs.** They run `ssh`/`scp` through `Process` with `BatchMode=yes` (`Files/Filer.swift`), so they only work with key or agent authentication.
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
- **Releases.** The version comes from the latest `v*` git tag, or set it with `VERSION=1.2.3 make dmg`.
  - Pushing a tag runs `.github/workflows/release.yml`. It builds the DMGs and updates `Casks/maxterm.rb` through `scripts/update-cask.sh`.
  - `OWNER` in the cask and in the README is still a placeholder.
- **Documentation.** User-facing features are documented in `README.md`: features, configuration, MCP tools, shortcuts. Update it together with the code.
