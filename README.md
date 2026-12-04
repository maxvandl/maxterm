# MaxTerm

A native macOS terminal and SSH client written in Swift (SwiftUI + AppKit) on top of
[SwiftTerm](https://github.com/migueldeicaza/SwiftTerm).

## Features

- Tabs for local zsh shells, SSH sessions, two-panel SCP transfers and host monitors
- Session tree with nested groups (`prod>web`), context menus to create, clone and edit sessions and groups, and status dots
  for connected sessions; an **Active** pane lists the open tabs
- `~/.ssh/config` host aliases work in the address bar and in Open Recent
- Find in terminal output (⌃F / ⌘F): match case, whole word, regex, "N of M" counter
- Output syntax highlighting: errors, warnings, IP and MAC addresses, dates, numbers, quoted strings, options,
  file permissions. It is a layer over the visible rows (output reaches the emulator unchanged), so large outputs
  are not slowed down
- GPU (Metal) rendering, switchable in Mode > GPU Rendering
- Two-panel SCP tab (local ↔ remote) with keyboard navigation, transfer progress, new folder and delete
- Host monitor tab for Linux hosts in the style of btop: CPU graph and per-core meters, memory, disks,
  network rates and a process table, sampled every 2 s over one SSH connection
- Menu bar, toolbar with address bar, status bar, focus mode and lock screen; the docks resize by dragging their
  inner edge
- Themes and fonts loaded from `~/.maxterm`
- MCP server (`MaxTerm mcp`) for managing and opening sessions from AI assistants
- Import and export of the whole configuration (settings, sessions, groups, themes, fonts) as one file

## Install

### Homebrew

```sh
brew tap maxvandl/maxterm https://github.com/maxvandl/maxterm
brew install --cask maxvandl/maxterm/maxterm
```

- Update: `brew upgrade --cask maxterm`
- Remove: `brew uninstall --cask maxterm` (add `--zap` to also delete `~/.maxterm` with your sessions and settings)

The cask installs the universal build, which runs on Apple Silicon and Intel Macs.

### DMG

Download a DMG from the [Releases](https://github.com/maxvandl/maxterm/releases) page, open it and drag MaxTerm to
Applications:

| File | Macs |
|---|---|
| `MaxTerm-universal.dmg` | Apple Silicon and Intel |
| `MaxTerm-arm64.dmg` | Apple Silicon (M1 and later) |
| `MaxTerm-x86_64.dmg` | Intel |

`SHA256SUMS.txt` on the release lists the checksums (`shasum -a 256 MaxTerm-universal.dmg`).

### First launch

Release builds are signed ad-hoc and not notarized, so macOS blocks the first launch of a downloaded DMG (the
Homebrew cask clears the quarantine flag itself). Either:

- right-click MaxTerm in Applications → **Open** → **Open**, or
- open **System Settings → Privacy & Security** and click **Open Anyway** next to the MaxTerm message.

If macOS says the app "is damaged", the download is still quarantined. If you trust the build, clear the flag:
`xattr -dr com.apple.quarantine /Applications/MaxTerm.app`.

### From source

```sh
git clone https://github.com/maxvandl/maxterm.git && cd maxterm
make app              # dist/MaxTerm.app for this Mac
make app-intel        # Intel (x86_64)
make app-universal    # Apple Silicon + Intel
cp -R dist/MaxTerm.app /Applications/
```

## Requirements

- macOS 13 or later
- Xcode 26 or later (SwiftTerm needs Swift tools 6.2)
- SSH and SCP use key or ssh-agent authentication (the SCP and monitor tabs cannot answer password prompts)
- SCP and monitor connections to one host share an ssh master (`ControlMaster`) kept for 60 s, so file operations skip the handshake

## Build and run

```sh
make build            # swift build
make run              # run the debug build
make test             # swift test
make app              # dist/MaxTerm.app (release, ad-hoc signature, hardened runtime)
make dmg              # dist/MaxTerm.dmg
make dmg ARCH=x86_64  # or arm64, intel, universal → dist/MaxTerm-<arch>.dmg
make dmg-intel        # shortcut for ARCH=x86_64; also app-intel, app-universal, dmg-universal
```

## Releases

`VERSION=1.2.3 make release` on a clean, pushed `main` runs the tests, builds DMGs for arm64, x86_64 and universal,
tags `v1.2.3`, publishes them with `SHA256SUMS.txt` as a GitHub Release, and updates `Casks/maxterm.rb` with the new
version and checksum. The Release workflow does the same on GitHub for an existing tag when started by hand.
To distribute outside Homebrew without Gatekeeper prompts, sign with a Developer ID certificate and notarize.

Nothing is built on GitHub on a push, a pull request or a tag. `secrets.yml` runs
gitleaks on every push and pull request; Dependabot keeps actions and Swift dependencies current.

## MCP server

`MaxTerm mcp` serves the [Model Context Protocol](https://modelcontextprotocol.io) on stdio, so an AI assistant can
manage your sessions, for example "add session web-01 (deploy@10.0.0.21) to group prod>web".

| Tool | What it does |
|---|---|
| `list_sessions` | sessions, optionally in a group (with subgroups) or matching text |
| `list_groups` | groups with session counts |
| `add_session` | save a session (`name`, `host`, `user`, `port`, `identity_file`, `group`) |
| `update_session`, `move_session`, `remove_session` | change, move or delete a session |
| `add_group`, `rename_group`, `remove_group` | manage groups (`remove_group` only for groups without sessions) |
| `open_session` | open a saved session in MaxTerm as a `terminal`, `scp` or `monitor` tab |

Sessions are referred to by id, name, or `group>name`. Inputs are validated like the app's forms: hosts and users
that look like ssh options are rejected. A running MaxTerm picks up changes immediately. `open_session` uses
`maxterm://open?session=<id>` links, which only open sessions that are already saved.

Claude Code:

```sh
claude mcp add maxterm -- /Applications/MaxTerm.app/Contents/MacOS/MaxTerm mcp
```

Claude Desktop and other clients (`claude_desktop_config.json` or the client's MCP settings):

```json
{
  "mcpServers": {
    "maxterm": {
      "command": "/Applications/MaxTerm.app/Contents/MacOS/MaxTerm",
      "args": ["mcp"]
    }
  }
}
```

## Configuration

Everything lives in `~/.maxterm` (override with the `MAXTERM_HOME` environment variable). The folder is created
with mode 0700 and its files with 0600.

| Path | Contents |
|---|---|
| `settings.json` | `theme`, `fontSize`, `highlightOutput`, `gpuRendering`, `recentAddresses`, `leftDockWidth`, `rightDockWidth` |
| `sessions.json` | saved SSH sessions |
| `groups.json` | session groups that have no sessions yet |
| `themes/<name>/` | extra themes (see below) |
| `fonts/` | `.ttf`, `.otf` or `.ttc` files registered for the app, so themes can use them |
| `backups/` | copies made before each configuration import |

### Import and export

**Session → Export Configuration...** saves settings, sessions, groups and the files in `themes/` and `fonts/` to one
JSON file (mode 0600). It holds host names, users and key paths, but no passwords and no keys.

**Session → Import Configuration...** reads such a file and asks how to apply it:

- **Merge** adds its sessions and updates sessions with the same id, or the same name in the same group;
- **Replace** makes its sessions and groups the only ones.

Settings in the file replace the current ones; theme and font files are added or overwritten, never deleted.
Before anything changes, the current `settings.json`, `sessions.json`, `groups.json` and every overwritten file are
copied to `~/.maxterm/backups/<date>-<time>-<id>/`. Sessions with hosts or users that look like ssh options are
skipped, and files outside `themes/` and `fonts/` make the whole import fail.

From the command line (a running MaxTerm picks up sessions at once and settings and themes after a restart):

```sh
MaxTerm=/Applications/MaxTerm.app/Contents/MacOS/MaxTerm
$MaxTerm export-config ~/maxterm-config.json         # or "-" for stdout
$MaxTerm import-config ~/maxterm-config.json         # merge
$MaxTerm import-config ~/maxterm-config.json --replace
```

### Themes

MaxTerm ships two themes, **MaxTerm Dark** and **MaxTerm Teal**. Each folder in `~/.maxterm/themes` adds one more:

- `scheme.theme` — JSON (lines starting with `//` are ignored):
  - `styles`: `text.default` (`foreground`, `background`, `fontFamilies`, `fontSize`), `text.selection`
    (`background`), and `terminal.ansiBlack` … `terminal.ansiBrightWhite` (`foreground`)
  - `scopes`: TextMate-style scopes and their `foreground`, used by output highlighting
    (`token.error-token`, `token.warn-token`, `token.info-token`, `token.success-token`, `markup.heading`,
    `constant.numeric`, `string`, `variable.language`, `punctuation.definition`, …)
- `gui.theme` (optional) — a Qt-style stylesheet; the `QWidget` and `QTabBar::tab:selected` background colors set
  the window chrome and the selected tab

Colors are `#RRGGBB`, `#AARRGGBB` or a basic color name.

## Keyboard shortcuts

| Action | Keys |
|---|---|
| New session / close tab | ⌘T / ⌘W |
| Find / next / previous | ⌃F or ⌘F / F3 or ⌘G / ⇧F3 or ⇧⌘G |
| Address bar | ⌘L |
| Focus mode | ⌥↩ |
| Lock screen | ⌥⌘L |
| Zoom in / out | ⌘= / ⌘- |
| SCP: copy / new folder / delete | F5 / F7 / F8 |
| SCP: move cursor / extend selection / open / parent / toggle / other panel | ↑↓ / ⇧↑↓ / ↩ / ⌫ / Space / Tab |

## Security

- Programs in the terminal may set the clipboard (OSC 52, up to 1 MB) but can never read it.
- Links in output open only for `http`, `https` and `mailto`.
- Remote hosts cannot rename SSH tabs; only local shells set their tab title.
- Host and user names that look like options are rejected, and ssh/scp always get `--` before operands.
- Lock Screen blocks keyboard input and session actions until macOS authentication; it needs a login password
  or Touch ID.

## Project layout

```
Sources/MaxTerm/
  App/        app entry point, menu actions, configuration (~/.maxterm) and its import/export
  Sessions/   session model and store, saved sessions and groups, ~/.ssh/config
  Terminal/   pty terminal view, viewport highlighter and its lexer, find
  Files/      file listing, SCP tab, transfer progress
  Monitor/    host monitor model and view
  MCP/        Model Context Protocol server (`MaxTerm mcp`) and session tools
  Theme/      themes, fonts, window appearance
  UI/         main window, docks, menus, lock screen, session editor
  Resources/  app icon
Tests/MaxTermTests/   one test file per area; tests use a temporary MAXTERM_HOME
Packaging/            Info.plist for the app bundle
Casks/                Homebrew cask (updated by `make release`)
scripts/              bundle.sh, dmg.sh, make-icon.swift, update-cask.sh
.github/              Release and secret-scan workflows, Dependabot
```

Terminal throughput (300k lines through a real pty): `MAXTERM_BENCH=1 swift test -c release --filter TerminalBenchmark`.

To render the monitor tab with synthetic data: `PREVIEW_OUT=/tmp/monitor.png swift test --filter RenderPreview`.

See [CONTRIBUTING.md](CONTRIBUTING.md) for conventions.
