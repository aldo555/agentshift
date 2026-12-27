# For agents working on AgentShift

Read [CONTRIBUTING.md](CONTRIBUTING.md) first. It has the commands, where things are, and the rules for words and looks.

What matters most, because this app deletes files and closes apps on people's Macs:

- Never try things out on the real Mac. Point `AGENTSHIFT_SUPPORT_DIR` at a temporary folder, use temporary folders in tests, and don't start a shift, clean or fix anything for real unless the user asks.
- When it isn't certain that something is unused, leave it alone and say why.
- Anything that deletes, closes or changes something says beforehand what goes, what stays the same and how to undo it.
- Everything the app can do also works from the command and as an MCP tool. Settings go in `SettingsList.all`.
- Never write to T3 Code's database or settings.
- Pictures for the repository come from sample data (`AGENTSHIFT_SAMPLE`), never from a real Mac.
- Don't publish a release. `scripts/release.sh --try` is fine.
