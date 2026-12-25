<img src="assets/icon.png" width="96" alt="PintPour icon">

# PintPour

A menu bar app that keeps Homebrew and MacPorts up to date using
[pint](https://github.com/GAMER-H2/pint). The glass is full when everything is up
to date and half full when updates are waiting.

> [!WARNING]
> **This project is completely AI coded.** Every line, including the tests and this
> README, was written by an AI (Claude). PintPour upgrades software and can pass your
> Mac password to `sudo`, so be cautious and look through the code before you trust it.

## Install

You need:

- **[pint](https://github.com/GAMER-H2/pint), installed first.** PintPour does nothing without it.
- macOS 14 or newer (only tested on macOS 27, Apple silicon)

**With Homebrew**, which builds it on your Mac:

```
brew install gamer-h2/tap/pint gamer-h2/tap/pintpour
pintpour
```

`pintpour` puts the app in `/Applications` and opens it. You only need it once.

Name both, as Homebrew only trusts the packages you name. With just `pintpour` it stops
and asks you to trust pint.

**Ready to run** (Apple silicon and Intel; Intel is untested):

```
curl -fL https://github.com/GAMER-H2/PintPour/releases/latest/download/PintPour-macos.zip -o /tmp/PintPour.zip
ditto -xk /tmp/PintPour.zip /Applications
open /Applications/PintPour.app
```

You can also download the zip from
[Releases](https://github.com/GAMER-H2/PintPour/releases) and move the app to
`/Applications`. The app is not notarised by Apple, so macOS blocks a copy downloaded
with a browser. Try to open it once, then choose Open Anyway in System Settings >
Privacy & Security.

**From source**, with the Xcode Command Line Tools (`xcode-select --install`):

```
git clone https://github.com/GAMER-H2/PintPour.git
cd PintPour
make install
```

PintPour starts at login, which you can turn off under Options. To uninstall, quit it
and delete it from `/Applications`. With Homebrew, run
`pintpour --remove` and then `brew uninstall pintpour` instead. Quit it before replacing it with a newer version too.

## Use

Click the glass in the menu bar.

- **Updates Available:** hover for the list, and update or hold single packages.
- **Update in Background:** no window. A pop-up asks for your password only if
  something needs it.
- **Update in Terminal:** runs `pint up` in your terminal. Press Enter at the end to
  close the window.
- **Options:** how often to check (every 4 hours by default), which terminal to use,
  clean-up, notifications, and whether to include apps that update themselves.

## Terminals

| Terminal | Status |
| --- | --- |
| Terminal | Tested |
| Ghostty 1.4.0 | Tested. Allow PintPour to control it when macOS asks, or Ghostty will ask every time. |
| kitty 0.40.0 | Tested |
| iTerm2, Warp, WezTerm, Alacritty | Offered if installed, but **not tested** |

After an update, the three tested terminals quit if nothing else is open in them. If
Terminal or Ghostty was not running beforehand, empty windows it reopens are closed too.

## Good to know

- Updates clean up afterwards by default: unused dependencies, old versions and cached
  downloads are removed. You can turn this off under Options.
- Your password is kept in memory only while an update runs, and is only given to a
  `sudo` started by that update.
- Checking for updates never needs a password.
- Logs of the last ten background updates are in `~/Library/Logs/PintPour`.
- If pint is somewhere unusual, run `defaults write local.pintpour pintPath /path/to/pint`.

Inspired by [TopOff](https://github.com/ihazgithub/TopOff). The password hand-off is
based on its code, used under the MIT licence in [THIRD_PARTY.md](THIRD_PARTY.md).

## Licence

[MIT](LICENSE)
