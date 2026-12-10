# Claude Meter

A macOS 14+ menu-bar app that shows coding quota as energy left, one provider per
`ProviderID` case. All code is one Swift package; the Xcode project is a thin shell.

`make check` is the gate, and CI runs exactly it. `make help` lists the other commands;
`make test FILTER=…` runs a subset.

Most rules are checks, not prose: the compiler, `swift format` (`.swift-format`), and
`Tests/RepositoryTests`. A failure names the file, the line, and the fix. This file holds only
what those checks cannot decide.

## Judgment rules

- Views render, models decide. An `if` about data (ordering, copy, severity, staleness) is a
  pure function in `Sources/MeterApp/Presentation` with a test. `MeterUI` decides only view
  state (animation, pointer geometry, window placement, focus), each in its own pure type with
  a test in `Tests/MeterUITests`.
- `UsageStore` is the only owner of readings. Providers keep no usage cache; each refresh
  hands them `previous`.
- Never write, refresh, or delete another app's credentials. The only credential the app owns
  is the manual Claude OAuth item.
- Text that reaches the UI, a log, or the disk goes through `Redactor`. `UsageIssue`,
  `DiagnosticFact`, and `Log` do it for you. A new token format gets a `Redactor` rule, a case
  in `RedactorTests`, and its start word in `adversarialUnits`.
- Errors that users see are short sentences that say what to do. Comments explain why.

## Finishing a change

- Update the doc that describes the behavior in the same commit. A changed provider request
  also updates its recorded test fixture and its doc in `docs/providers/`.
- A user-visible change gets an entry under `## [Unreleased]` in `CHANGELOG.md`, written
  against the last release (the newest `v*` tag). A fix of a defect that no release had gets
  no entry, but update any `[Unreleased]` entry that the fix makes false.
- Release values (`appcast.xml`, the app identity, the Sparkle pin, the build number) belong
  to the maintainer (`docs/releasing.md`).

## Docs

One topic each: `docs/architecture.md` (data flow, refresh lifecycle, retention, time limits),
`docs/product.md` (every user-visible rule and the code that owns it), `docs/design.md`
(visual system), `docs/providers/` (external contracts and rules), `docs/token-history.md`,
`docs/development.md` (setup and the Xcode project), and `docs/releasing.md` (maintainer).
