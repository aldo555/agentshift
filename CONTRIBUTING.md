# Contributing

Thanks for helping. Small fixes can go straight to a pull request. For something bigger, [open an issue](https://github.com/aldo555/agentshift/issues/new/choose) first, so nobody builds something that won't fit.

You need a Mac with Xcode 27.

```sh
swift test                          # the unit tests, about 10 seconds
CONFIG=debug scripts/build-app.sh   # makes dist/AgentShift.app
open dist/AgentShift.app
```

Always build the app with the script. `swift build` alone marks it as made for the oldest macOS it supports, and macOS then draws old-style controls.

## Where things are

- `Sources/AgentShiftCore` has all the logic. The app, the command and the MCP server share it.
- `Sources/AgentShiftApp` is the SwiftUI app.
- `Sources/agentshift` is the command, and with `agentshift mcp` the MCP server.
- `site` is the website.
- [docs/details.md](docs/details.md) explains how things work and how the numbers are measured.

## Trying it without touching your Mac

AgentShift closes apps and deletes files, so be careful with your own Mac while you work on it.

- `AGENTSHIFT_SUPPORT_DIR=/some/folder` keeps settings, shifts and scans away from your real ones.
- `AGENTSHIFT_SAMPLE=yours` or `AGENTSHIFT_SAMPLE=shift` shows an invented Mac called Otto. Only in debug builds.
- Tests use temporary folders and fake apps. `AGENTSHIFT_LIVE=1 swift test --filter LiveTests` also opens and quits throwaway test apps.

## Pictures

A debug build can photograph every screen, in light and dark. It works behind your other windows and changes nothing. Use sample data for anything you share:

```sh
AGENTSHIFT_SAMPLE=yours AGENTSHIFT_SUPPORT_DIR=$(mktemp -d) AGENTSHIFT_RENDER=/some/folder \
  dist/AgentShift.app/Contents/MacOS/AgentShift -AppleLocale en_US
```

`AGENTSHIFT_ONLY="dark-Setup,menu"` draws only pictures with these words in their name.

`AGENTSHIFT_CLICKS=pages` clicks through the app instead and prints what worked. It never changes anything. `AGENTSHIFT_CLICKS=shift` really starts and ends a shift, so give it its own `AGENTSHIFT_SUPPORT_DIR`. It stops by itself unless the only apps that would close are test apps whose identifier starts with `app.agentshift.probe`.

## Rules that keep it one app

**Safety**

- When it isn't certain that something is unused, leave it alone and say why. Check again right before deleting.
- Anything that deletes, closes or changes something says beforehand what goes, what stays the same and how to undo it.
- Everything the app does also works from the command and as an MCP tool.
- AgentShift reads T3 Code's data and never writes to it.

**Words**

- Plain and short, for someone who didn't write the app. "Agents can't commit until you unlock 1Password", not "SSH agent locked".
- Say what's true on this Mac, with its real numbers. No guesses.

**Looks**

- Glass is only for controls that float: the toolbar, the switch's knob, the buttons at the bottom of a page. Rows and text sit on solid surfaces.
- Yellow only means that agents have the Mac. Everything else, such as main buttons and ticks, is black or white.
- The icon (`Resources/AppIcon.icon`, for Icon Composer) is the same switch.

## Working with agents

Agents are welcome here. [AGENTS.md](AGENTS.md) has their short version. You're responsible for what you send in, so read it and try it before you open a pull request.

Your contribution is published under the [MIT license](LICENSE). Releases are made by the maintainer, as described in [docs/releasing.md](docs/releasing.md).
