# How AgentShift works

The details behind the [README](../README.md): what's safe to delete and why, how the numbers are measured, and what a shift does and doesn't touch.

## Can I delete this?

| Group | What's in it | What you lose |
| --- | --- | --- |
| Left running | Programs whose agent or terminal is gone. Never an app you opened | Nothing. It only stops programs |
| Safe to delete | Download caches, old builds, and packages of projects nobody used for a while | Nothing. It comes back when something needs it |
| Also safe, but you may need these soon | The same for projects you used recently, test browsers, device support files, worktrees that are fully pushed | Time, to download or build again |
| Can't be undone | Simulators that can't start any more | The apps and data in them |
| In use, so left alone | Anything a program or T3 Code is using now | |

Only what's safe is ticked. "May need these soon" and "Can't be undone" are never cleaned unless someone picks them. Clicking a row explains it and never ticks it.

- **Projects** only lose `node_modules`, `Pods`, `target`, `.next` and similar folders. They need a manifest next to them, such as `package.json`, and nothing inside may be in Git. A project counts as safe only if a lock file brings back the same versions and no private package source is involved. An edit someone made by hand inside `node_modules` does go, as with any fresh install.
- **Playwright** keeps the browsers and the profile of the browser agents use in one folder. Only the browsers go, so logins agents saved stay.
- **pnpm's store** can shrink to almost nothing. On a Mac each project has its own copy of its packages, so pnpm counts the ones in the store as unused. Projects keep working, and the next install downloads again.

`agentshift explain <id>` prints the same details.

## Heavy jobs

A typecheck, build or test suite wants most of the processor and up to several GB of memory. Run too many at once and they push each other out of memory. This is one real typecheck (2.8 seconds alone, 4.2 GB) on an M4 Max with 36 GB:

| Started together | On their own | With `agentshift run` |
| --- | --- | --- |
| 4 | 5.4 s | 5.6 s |
| 12 | 88 s | 16 s |

Test suites that use every core gain as much. With 12 at once, each took 34.6 seconds together and 9.7 on average in turns.

Agents learn about it from the MCP server, so there's nothing to set up per project. The command behaves as if it was typed directly: same folder, input, output and exit code. A job waits at most a minute, then runs anyway. The limit is 2 for every 5 fast cores and at most 1 for every 8 GB of memory. Browser tests don't need it: with 16 at once, each took 1.4 seconds instead of 0.6.

`agentshift status` shows how many jobs waited today. Turn it off in Settings, or with `agentshift set take_turns off`.

## Slowdowns

The page reads the history Claude Code and Codex keep on this Mac (`~/.claude/projects` and `~/.codex/sessions`), only when someone opens it or asks for it. Nothing leaves the Mac. AgentShift saves step names and times, never the commands themselves. The first look at 18 GB of history took 6 seconds on an M4 Max, and later ones take well under a second.

- **Waiting** is the time between starting a command and getting its result. When an agent runs several at once, no second counts twice. Commands that run in the background don't count, and neither does the time you took to approve one.
- **Steps are estimates.** Agents often put several steps in one command, such as a typecheck and then the tests. That time is shared out by how long each step takes when it runs alone.
- **Overlap** compares the same tests, checks and builds with and without others running. It needs at least five runs of each to say anything.
- Other agents, such as Cursor or OpenCode, aren't read yet.

`agentshift slowdowns` prints the same report. Add a project name to see only that one, or `--days 3` to see whether a change helped.

## Unused connectors

Every Claude agent reads the list of claude.ai connector tools before it starts, whether it needs them or not. With 15 connectors and about 1,080 tools, an agent started from T3 Code used 57,800 tokens before its first task. With connectors off, that was 27,000. Replies aren't slower with a fuller memory, but agents stop to summarize sooner, for about a minute each time, and the list counts toward usage on every request.

Setup reads Claude Code's history of the last 30 days. It names a project only when at least 20 agents ran there, none of them used a connector, and no worktree or subfolder of it did. The fix adds `"disableClaudeAiConnectors": true` to that project's `.claude/settings.local.json`, which also covers its worktrees. It applies to agents started from then on, stays out of Git, and leaves other projects alone. Undo it under "Changed by AgentShift", or with `agentshift put-back connectors`.

## Its own GitHub key

1Password can hold the SSH key that signs commits and signs in to GitHub. After a restart it stays locked until someone unlocks it on the Mac's own screen, so agents can't commit or push until then. Setup notices this and offers to give the Mac its own key. You approve it once, by entering a code on GitHub from any device.

- **What it makes.** A new key, `~/.ssh/agentshift-github`. Nothing is copied out of 1Password. GitHub lists it under the Mac's name, for signing in and for signing commits.
- **What it changes.** Git signs with the new key, and a marked block at the top of `~/.ssh/config` uses it for github.com. Other servers still go through 1Password. A project with its own signing settings keeps them.
- **What it checks.** It signs in to GitHub with only the new key before it changes anything, and makes a real signed commit in a throwaway folder afterwards. If that fails, it puts everything back.
- **The approval.** Adding a key needs more access than agents should have, so AgentShift signs in to GitHub separately for it and deletes that sign-in right after. The access agents already have doesn't change.
- **The trade-off.** The key has no passphrase, because nobody is there to type one. Any program running as you can use it for GitHub. If that worries you, delete it on GitHub, and nothing else is affected.
- **Organizations with single sign-on** can ask for one more approval per key. AgentShift tries each owner of your projects and names the ones that refused.

Undo it under "Changed by AgentShift", or with `agentshift put-back 1password`. From a terminal, `agentshift github-key` does the same as the button.

## Which Macs

Checks and limits come from the Mac itself: its cores, memory, battery and what's installed. A check that doesn't apply never shows up.

- **Laptops** stay awake on battery until 20%. Below that macOS may put them to sleep, so the battery doesn't run flat. Automatic shifts wait for the charger. A closed lid still means sleep, unless the laptop is plugged in and has a display, keyboard and mouse connected. The app and agents say so when a shift starts.
- **FileVault can stay on.** Since macOS 26 you can unlock a restarted Mac over SSH. Setup shows how to get that ready.
- **Tailscale** instead of T3 Connect is fine. Setup doesn't call that a problem.
- **Intel-only tools** on an Apple silicon Mac run slower, and stop working after macOS 27. Setup names them.
- **Helper programs** (local MCP servers) start again for every agent. Setup warns when they take more than 1% of memory per agent.

Laptops, unlocking FileVault over SSH and a live Tailscale network are covered by unit tests and simulated values only. They haven't been tried on real hardware yet.

## Good to know

- AgentShift reads T3 Code's database in `~/.t3` and never writes to it or to T3 Code's settings. That database isn't a public interface, so a T3 Code update can break the list of agents. When that happens, Clean up leaves projects alone.
- "Freed" is what the closed apps and their helpers used just before they quit, plus photo analysis while it's paused. Helpers that stay open aren't counted. In a test, an app AgentShift measured at 1.5 GB gave macOS 1.5 GB back. On a Mac with plenty of memory left, more of it doesn't make agents faster.
- AgentShift itself uses about 0.4% of one core in the menu bar and 2% with its window in view, measured on an M4 Max.
- A shift doesn't pause Spotlight or Time Machine. Turning Spotlight off makes macOS index everything again later, which costs more than it saves.
- Cleaned items are deleted right away and don't go to the Trash.
- AgentShift keeps its own files in `~/Library/Application Support/AgentShift`. To remove it completely, shift back to yourself, undo what you like under "Changed by AgentShift" in Setup, turn off "Open AgentShift at login", then delete the app and that folder.

## Updates

A released copy looks for a new version once a day, by reading one file from this project's GitHub releases. It sends nothing about you or your Mac. GitHub sees your IP address and the version you have, like with any download. The update has to be signed with this project's key and by the same Apple developer, or it isn't installed.

It installs when nobody is using the app: its window is closed, or nobody has touched the Mac for five minutes. A shift stays on, and AgentShift is gone for about a second. "Install updates automatically" in Settings turns that off, and then it asks first. Copies you build yourself never look for updates.
