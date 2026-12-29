# Claude Meter

Claude Meter shows your coding quota for Claude, Codex, Cursor, Grok, and Antigravity in the
macOS menu bar, as energy left. Rings or bars show each account's session and weekly limits,
and a countdown shows when each limit resets.

<table>
  <tr>
    <th align="center">Light mode</th>
    <th align="center">Dark mode</th>
  </tr>
  <tr>
    <td><img src="docs/images/claude-meter-light-mode.png" alt="Claude Meter popover in light mode" width="406"></td>
    <td><img src="docs/images/claude-meter-dark-mode.png" alt="Claude Meter popover in dark mode" width="406"></td>
  </tr>
</table>

## Features

- A menu-bar bolt with the energy left in your session or weekly window.
- A hero that names the limit closest to running out and when it resets.
- One card per account: several Claude and Codex config dirs, with your own names and
  plan badges. Drag a Claude or Codex card to the top to choose the menu-bar account.
- Cursor billing usage, Grok credits, and Google Antigravity quota on their own cards.
- Tokens used today, yesterday, and in the last seven days, from local sessions on this Mac
  (Claude Code, Codex, Grok) or from your Cursor account.
- Usage-limit resets and credits, when the provider reports them.
- [Keep awake](#keep-awake): while your Mac is plugged in, it stays awake for a time that you
  choose, or while agents work, also with the lid shut.
- Launch at login and signed automatic updates.

Usage refreshes every five minutes while the display is awake, or every 15 minutes in Low
Power Mode or when the Mac runs hot, and when you open the popover if the data is more than
a minute old. Nothing runs while the display sleeps, except **Keep awake** while it is on.

## Keep awake

When you shut the lid, macOS sleeps and your agents stop. **Keep awake**, at the top of the
popover, prevents that while your Mac is plugged in, also without a display.

- Choose 30 minutes to 4 hours, a time of day, or **While agents work**. One click starts it.
  Then move the end time in half-hour steps, or stop it. A cup in the menu bar shows that your
  Mac is kept awake.
- Unplug your Mac, and it sleeps as usual. With the lid shut, that takes a few seconds, so it
  does not run hot in a bag. Keep awake goes on when your Mac is awake and plugged in again.
- With **Sleep sooner if agents finish**, your Mac may sleep before the end time, 10 minutes
  after the last Claude Code agent. Agents of other tools are not counted.
- When you shut the lid, the display turns off and the screen locks, as set in System Settings.
  An external display stays on.
- When the time is over, a Mac with its lid shut goes to sleep, unless it has an external
  display.
- Your Mac may also sleep when it runs hot, when its battery reaches 45 °C, and when its charger
  is too weak and the battery is at 20% or less.

macOS asks for your permission once, for a small root daemon inside the app. It takes requests
only from Claude Meter, and does nothing but turn `pmset disablesleep` on and off. It turns it
off within seconds after you unplug your Mac, and within two minutes after Claude Meter quits.
While it is on, **Sleep** in the Apple menu does nothing. If your Mac ever stays awake when it
should not, run `sudo pmset -a disablesleep 0`.

## Privacy

Claude Meter reads quota with the sign-ins that Claude Code, Codex, Cursor, Grok, and
Antigravity already keep on your Mac. It never changes their credentials. The only credential
it stores is a Claude OAuth token that you paste into Settings yourself, in its own Keychain
item. Diagnostics and the optional log file remove tokens, emails, account IDs, and home paths.

## Install

Requires macOS 14 or later.

1. Download `ClaudeMeter-<version>.dmg` from the
   [latest release](https://github.com/jewei/claude-meter/releases/latest).
2. Open it and drag **Claude Meter** to **Applications**.
3. Open Claude Meter. Click the bolt in the menu bar, then **Get started**, and turn on your
   sources in **Settings > Data**.

Upgrading from 2.x? Update to 3.1.3 first; the update feed does this for you.

## Develop

Requires Xcode 27.0 or later (Swift 6.4) on macOS 26.6 or later. CI pins the same Xcode.

`make check` lints, tests, and builds everything, exactly as CI does. `make help` lists the
other commands. `make run` builds and opens a development build. It has its own bundle
identifier, settings, and Keychain item, but reads the same provider credentials as an
installed copy. Xcode signs Debug builds for team 4L4SS26L9J; without that team, use
`make run`. Releases are for the maintainer ([docs/releasing.md](docs/releasing.md)).

## License

[MIT](LICENSE) © Jewei Mak

Claude Meter is an independent community project. It is not affiliated with, endorsed by,
or sponsored by Anthropic, OpenAI, Anysphere, xAI, or Google. "Claude" is a trademark of
Anthropic.
