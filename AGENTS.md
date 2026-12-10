# Claude Meter

A macOS 14+ menu-bar app that shows coding quota as energy left, one provider per
`ProviderID` case. All code is one Swift package; the Xcode project is a thin shell.

`make check` is the gate, and CI runs exactly it. `make help` lists the other commands;
`make test FILTER=…` runs a subset.

Most rules are checks, not prose: the compiler, `swift format` (`.swift-format`), and
`Tests/RepositoryTests`. A failure names the file, the line, and the fix.
