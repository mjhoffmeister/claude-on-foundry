---
name: setup-foundry-work-iq
description: Set up or validate the opt-in local Microsoft Work IQ connector in Claude Desktop on Azure AI Foundry for Windows.
---

# Set up local Work IQ

Use this only when the user asks for Work IQ in Claude Desktop. It is separate
from the Foundry inference profile. Start at the repository root and use the
existing Windows scripts, not a remote MCP connector or managed policy.

1. Explain that registration installs the pinned Microsoft package locally and
   adds a connector that can expose both read and write tools. Content retrieved
   in Claude may be sent to the configured Foundry deployment. Get permission
   before installing the package, editing the user's Claude configuration, or
   launching Claude; a request for instructions alone does not grant permission.
2. Verify PowerShell 7, approved Node.js with npm, and an unmanaged Claude Desktop
   installation. Have the user fully quit Claude Desktop, including the tray
   process. Do not stop or kill Claude on their behalf. If configuration
   discovery is ambiguous, ask for the exact `claude_desktop_config.json` path
   shown by **Settings → Developer → Local MCP servers → Edit Config**. Do not
   substitute the Foundry profile path or change any device policy.
3. Use a read-only preview when needed, then run the same command without
   `-WhatIf` when authorized:

   ```powershell
   pwsh -NoProfile -File .\scripts\Enable-FoundryDesktopWorkIQ.ps1 -WhatIf
   ```

   Pass `-ConfigPath` only when needed. Use `-WorkIQPath` only for an existing,
   approved pinned package, and `-NoLaunch` when the user does not want Claude
   opened. See [Local Work IQ](../../../docs/work-iq.md) for recovery.
4. Report whether registration and tool discovery succeeded, whether Windows
   accepted the launch request, and the backup path if one was created. Do not
   claim that MCP discovery proves Microsoft 365 data access. The user must
   review and accept the EULA and sign in themselves. Tenant consent and billing
   are administrator prerequisites. Never accept terms, sign in, request
   tokens, or run Work IQ tools or Foundry inference to test setup.
