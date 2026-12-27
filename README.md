# AgentShift

Your Mac works two shifts: one with you, one with your coding agents. AgentShift hands it over and gives it back.

It's a small native Mac app, built for [T3 Code](https://t3.codes). [See the website](https://aldo555.github.io/agentshift/)

| Yours | On shift |
| --- | --- |
| ![The AgentShift window. A switch points to You, and below it are the apps that would close.](docs/yours.png) | ![The same window in bright yellow. The switch points to Agents, and it says how much memory and processor that freed.](docs/on-shift.png) |

## Install

The first signed download is almost ready, and will be on the [releases page](https://github.com/aldo555/agentshift/releases). Until then, [build it yourself](#build-it-yourself), which takes about a minute.

AgentShift needs macOS 26 or later. It's free, and it doesn't collect anything.

To use it from your threads, open Settings > T3 Code, copy the message there and send it to an agent.

## What it does

- **Shift** is one switch. It closes the apps agents don't need, keeps the Mac awake, and reopens everything when you're back. Apps are asked to quit and never forced, so unsaved work is safe.
- **Clean up** finds old packages, caches, simulators and programs left running. For each it says what goes, what stays and how it comes back. [What's safe to delete](docs/details.md#can-i-delete-this)
- **Setup** finds what would stop your agents while you're away, such as a Mac that stays off after a power cut or commits that wait for 1Password. It fixes what it can, and says beforehand how to undo it.
- **Slowdowns** shows what agents waited for in the last 30 days, and gives you the words to ask one to speed it up.
- **Heavy jobs take turns.** Twelve typechecks at once took 88 seconds each on their own, and 16 in turns. [How that works](docs/details.md#heavy-jobs)

AgentShift is never on by itself unless you want it to be. Automatic shifts, which start when you're away and an agent is working, are in Settings and off by default.

## Ask an agent

Everything the app does, an agent can do for you, even from your phone:

- "Turn the shift on" or "give me my Mac back"
- "Keep Raycast open during shifts"
- "Why is this Mac slow?"
- "Is it safe to delete the Yarn downloads?"
- "Fix this Mac's setup"

Agents need your OK to clean anything that isn't marked safe. The `agentshift` command does the same things from a terminal. `agentshift help` lists them.

## Build it yourself

With Xcode 27:

```sh
git clone https://github.com/aldo555/agentshift
cd agentshift
scripts/build-app.sh
open dist/AgentShift.app
```

A copy you build never replaces itself with a download.

## Help out

Found something wrong, or have an idea? [Open an issue](https://github.com/aldo555/agentshift/issues/new/choose). To change something yourself, start with [CONTRIBUTING.md](CONTRIBUTING.md). Laptops, Tailscale and unlocking FileVault over SSH have only been tested with simulated values, so reports about those are especially welcome.

## Good to know

- [How everything works](docs/details.md), including how the numbers are measured
- [What changed in each version](CHANGELOG.md)
- [Reporting a security problem](SECURITY.md)

AgentShift is an independent project. It isn't made by or affiliated with the makers of T3 Code. [MIT license](LICENSE). Updates are installed by [Sparkle](https://sparkle-project.org).
