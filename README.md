# MaxTerm

A native macOS terminal and SSH client written in Swift on top of [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm).
Its layout, themes and session format follow [WindTerm](https://github.com/kingToolbox/WindTerm), and it can read
WindTerm's themes, fonts and saved sessions. MaxTerm is an independent project and is not affiliated with WindTerm.

## Features

- Tabs for local zsh shells, SSH sessions and SCP file transfers
- Session tree with nested groups (`prod>web`), status dots for connected sessions, and an **Active** pane listing open tabs
- One-time import of WindTerm SSH bookmarks (`~/.wind/profiles/*/terminal/user.sessions`); saved WindTerm passwords are never imported
- `~/.ssh/config` hosts in the session tree
- Find in terminal output (⌃F / ⌘F): match case, whole word, regex, "N of M" counter
- Output syntax highlighting modeled on WindTerm's macOS lexer (errors, IPs, dates, numbers, permissions, …)
- Two-panel SCP tab (local ↔ remote) with transfer progress, new folder and delete
- WindTerm-style menu bar, toolbar with address bar, status bar, focus mode and lock screen

## Requirements

- macOS 13 or later
- Swift 5.9+ (Xcode 15 or the Swift toolchain)
- Optional: WindTerm.app in `/Applications` or `~/Applications` (or set `windtermApp` in settings) for its
  themes and bundled fonts; without it MaxTerm uses a built-in theme and the system monospaced font
- SSH and SCP use key or ssh-agent authentication (password prompts are not supported in the SCP tab)

## Build and run

```sh
swift build
swift run MaxTerm            # run from the build directory
scripts/bundle.sh            # build dist/MaxTerm.app (release, icon, ad-hoc signature)
open dist/MaxTerm.app
```

## Tests

```sh
swift test
# Theme tests need WindTerm's files; they are skipped when WindTerm.app is not found:
WINDTERM_HOME=/Applications/WindTerm.app/Contents/MacOS swift test
```

Tests use a temporary configuration directory and never touch `~/.maxterm`.

## Configuration

Everything lives in `~/.maxterm` (override with `MAXTERM_HOME`):

| File | Contents |
|---|---|
| `settings.json` | `theme`, `fontSize`, `highlightOutput`, `recentAddresses`, `windtermImported`, `windtermApp` |
| `sessions.json` | saved SSH sessions |
| `groups.json` | session groups that have no sessions yet |
| `themes/` | extra themes in WindTerm's format (one folder per theme with `scheme.theme` and `gui.theme`) |

## Keyboard shortcuts

| Action | Keys |
|---|---|
| New session | ⌘T |
| Close tab | ⌘W |
| Find / next / previous | ⌃F or ⌘F / F3 or ⌘G / ⇧F3 or ⇧⌘G |
| Address bar | ⌘L |
| Focus mode | ⌥↩ |
| Lock screen | ⌥⌘L |
| Zoom in / out | ⌘= / ⌘- |
| SCP: copy / new folder / delete | F5 / F7 / F8 |

## Project layout

```
Sources/MaxTerm/   app sources (SwiftUI + AppKit)
Tests/MaxTermTests/
scripts/           bundle.sh (app bundle), make-icon.swift (renders the icon)
```
