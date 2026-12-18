# Local Work IQ for Claude Desktop on Foundry

This optional setup runs the official Microsoft Work IQ MCP server on your
Windows device. It does not install a Claude marketplace plugin or change the
Foundry inference profile. It requires a Claude Desktop installation that
[allows user-added local MCP servers](https://claude.com/docs/third-party/claude-desktop/extensions#user-extensions).
If your organization blocks them, ask your administrator; don't change policy
to work around the restriction.

Work IQ still connects to Microsoft. Using its tools against Microsoft 365
requires [organizational approval, Entra consent and billing](https://learn.microsoft.com/en-us/microsoft-365/copilot/extensibility/work-iq/cli#prerequisites).
Tool results included in a conversation can be sent to your configured Foundry
deployment. The connector advertises write tools as well as read tools. This
setup grants no permissions and adds no tool auto-approvals.

## Set up the connector

Use PowerShell 7 and an approved, OpenJS-signed Windows Node.js installation
with npm (Node.js 18 or newer is recommended). Fully quit Claude Desktop,
including from the system tray. From the repo root, run:

```powershell
pwsh -NoProfile -File .\scripts\Enable-FoundryDesktopWorkIQ.ps1
```

The command installs or reuses the tested `@microsoft/workiq` 1.0.1 package in
`%LOCALAPPDATA%\ClaudeOnFoundry.WorkIQ.1.0.1` without changing your global
installation or `PATH`. It checks the Node signature and pinned package files,
backs up an existing MCP config before adding `mcpServers.workiq`, and leaves a
different existing `workiq` entry untouched. It starts the MCP server to list
its tools, then launches Claude Desktop only if that check succeeds.

Add `-WhatIf` to preview without installing, writing files, or launching
Claude. Use `-NoLaunch` to stop after the MCP check, or `-WorkIQPath` to use
an existing approved 1.0.1 installation. Keep the package files at their
installed paths; Claude does not repeat the integrity check at launch.

If setup cannot identify one Desktop configuration, get the exact
`claude_desktop_config.json` path from **Settings → Developer → Local MCP servers
→ Edit Config**. If **Developer** is missing, see **Settings → Desktop app →
Extensions → Manage → Local MCP servers**. Quit Claude again and pass the path:

```powershell
pwsh -NoProfile -File .\scripts\Enable-FoundryDesktopWorkIQ.ps1 `
  -ConfigPath 'C:\path\from\Edit Config\claude_desktop_config.json'
```

Check for **Work IQ** under local MCP servers. Tool discovery does not verify
sign-in, permissions, billing, or Microsoft 365 access. Review and accept the
Work IQ EULA yourself if prompted, then sign in through an approved method.
Test data access only after your organization has approved the integration
and the data you will use. In Copilot or Claude Code, the
[`setup-foundry-work-iq` skill](../.claude/skills/setup-foundry-work-iq/SKILL.md)
can guide setup.

## Recovery

To undo registration, remove only `mcpServers.workiq` from the local MCP config
while Claude is closed. Restore `BackupPath` only if no other settings have
changed since registration. Keep the backup private; other connector entries
may contain credentials. If the MCP check fails after registration, setup
leaves the config and backup in place but does not launch Claude. Fix the
reported issue and rerun, or use `Test-FoundryWorkIQMcp.ps1` to repeat just the
check with the same `-ConfigPath` and `-WorkIQPath`. Use
`Set-FoundryDesktopWorkIQ.ps1` if you only need to register an installed package.

## What was verified

In an isolated config, the one-command wrapper installed 1.0.1, backed up and
registered the connector, and listed 15 tools. A rerun reused the package and
left the config unchanged. The live Desktop configuration was not changed;
the launch step was tested with a fixture. No sign-in, EULA acceptance, tool
call, or Foundry inference request was performed. The
[built-in Microsoft 365 Graph connector](https://claude.com/docs/third-party/claude-desktop/connectors-m365-local)
is a separate managed option and isn't installed by these scripts.
