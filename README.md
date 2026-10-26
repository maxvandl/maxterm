# MaxTerm

A native macOS terminal and SSH client written in Swift (SwiftUI + AppKit) on top of
[SwiftTerm](https://github.com/migueldeicaza/SwiftTerm).

## Features

- Tabs for local zsh shells, SSH sessions, two-panel SCP transfers and host monitors
- Session tree with nested groups (`prod>web`), context menus to create sessions and groups, and status dots
  for connected sessions; an **Active** pane lists the open tabs
- `~/.ssh/config` host aliases work in the address bar and in Open Recent
- Find in terminal output (⌃F / ⌘F): match case, whole word, regex, "N of M" counter
- Output syntax highlighting: errors, warnings, IP and MAC addresses, dates, numbers, quoted strings, options,
  file permissions
- Two-panel SCP tab (local ↔ remote) with transfer progress, new folder and delete
- Host monitor tab for Linux hosts in the style of btop: CPU graph and per-core meters, memory, disks,
  network rates and a process table, sampled every 2 s over one SSH connection
- Menu bar, toolbar with address bar, status bar, focus mode and lock screen
- Themes and fonts loaded from `~/.maxterm`

## Requirements

- macOS 13 or later
- Xcode 26 or later (SwiftTerm needs Swift tools 6.2)
- SSH and SCP use key or ssh-agent authentication (the SCP and monitor tabs cannot answer password prompts)

## Build and run

```sh
make build     # swift build
make run       # run the debug build
make test      # swift test
make app       # dist/MaxTerm.app (release, ad-hoc signature, hardened runtime)
make dmg       # dist/MaxTerm.dmg
```

The app is signed ad-hoc. To distribute it to other Macs, sign it with a Developer ID certificate and notarize it.

## Configuration

Everything lives in `~/.maxterm` (override with the `MAXTERM_HOME` environment variable). The folder is created
with mode 0700 and its files with 0600.

| Path | Contents |
|---|---|
| `settings.json` | `theme`, `fontSize`, `highlightOutput`, `recentAddresses` |
| `sessions.json` | saved SSH sessions |
| `groups.json` | session groups that have no sessions yet |
| `themes/<name>/` | extra themes (see below) |
| `fonts/` | `.ttf`, `.otf` or `.ttc` files registered for the app, so themes can use them |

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
  App/        app entry point, menu actions, configuration (~/.maxterm)
  Sessions/   session model and store, saved sessions and groups, ~/.ssh/config
  Terminal/   pty terminal view, output highlighter, find
  Files/      file listing, SCP tab, transfer progress
  Monitor/    host monitor model and view
  Theme/      themes, fonts, window appearance
  UI/         main window, docks, menus, lock screen, session editor
  Resources/  app icon
Tests/MaxTermTests/   one test file per area; tests use a temporary MAXTERM_HOME
Packaging/            Info.plist for the app bundle
scripts/              bundle.sh, dmg.sh, make-icon.swift
```

To render the monitor tab with synthetic data: `PREVIEW_OUT=/tmp/monitor.png swift test --filter RenderPreview`.

See [CONTRIBUTING.md](CONTRIBUTING.md) for conventions.
