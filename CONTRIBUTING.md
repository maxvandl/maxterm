# Contributing

## Workflow

1. `make build` and `make test` must pass. Nothing builds on GitHub on push or pull request, so run
   them locally before you push; `make release` runs the tests again before it publishes.
2. Put new code in the folder of its feature (see the layout in the README) and its tests in the matching
   `Tests/MaxTermTests/<Area>Tests.swift`. Test classes inherit from `MaxTermTestCase`, which points
   `MAXTERM_HOME` at a temporary folder so tests never touch `~/.maxterm`.
3. Anything that parses input from a remote host, a file or terminal output gets a test for hostile input
   (see `SecurityTests.swift`).

## Conventions

- Swift, 4-space indentation (`.editorconfig`), lines up to about 120 characters.
- Comments explain why, not what; keep them short.
- Run external tools with argument arrays (`Process`), never through a shell string. Remote commands are quoted
  with `shellQuote`, and ssh/scp operands follow `--`.
- Settings go through `Settings.shared` and files through `AppPaths`; write config files with
  `AppPaths.writePrivate`.

## Releases

`make dmg` builds `dist/MaxTerm.dmg`. The version comes from the latest `v*` git tag (or `VERSION=1.2.3 make dmg`).
`VERSION=1.2.3 make release` publishes a release from a clean `main` that matches `origin/main`.
`VERSION=1.2.3 make release` publishes a release from a clean `main` that matches `origin/main`.
