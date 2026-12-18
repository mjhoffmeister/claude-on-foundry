---
name: setup-foundry-desktop
description: Guide a Windows user through connecting Claude Desktop to existing Azure AI Foundry deployments or provisioning a new dedicated Foundry setup.
---

# Set up Claude Desktop on Foundry

Use the scripts in this starter, not a separate deployment workflow. Start at
the starter root and ask whether the user already has Claude deployments or
needs a new dedicated account. Gather only missing non-secret inputs. Never
request credentials, tokens or API keys. Authentication and any organization,
country and industry attestation are entered by the user locally.

Both paths require an approved Claude Desktop installation, Azure CLI signed
in through the organization's approved method, Windows PowerShell 5.1 for the
credential helper, and a stable starter location. Do not bypass execution
policy or managed settings. A local profile is not proof of account-scoped
inference permission or a successful chat.

## Existing deployments

Ask for the tenant ID, account Anthropic base URL (or custom subdomain), and
one or more exact deployment aliases from the owner. With authorization and
complete values, run `.\scripts\Connect-FoundryDesktop.ps1` directly, passing
`-TenantId`, `-AnthropicBaseUrl` (or `-CustomSubdomain`), and
`-DeploymentName`. By default this script requires Claude Desktop to be fully
closed, validates compatibility, selects the requested Desktop profile name
(default `Foundry Gateway`), and launches Desktop. Use `-ExportOnly` to skip
Desktop checks/activation and only write the profile file. This path needs no
Azure management calls, subscription, azd or Terraform. An explicit
`-ConnectionPath` is an alternative exclusive input mode for a local connection
file and its `behavesAs` hints.

For users with management-plane read access, opt-in `-Discover` lists and
validates successfully provisioned Claude deployments. Use `-TenantId` and
`-SubscriptionId`; a known `-ResourceGroupName` and `-AccountName` skips
account selection. Alternatively use `-ExistingProjectId`, from which the
subscription can be inferred, or `-ExistingProjectName` in known account
context. Ask for explicit selection; do not silently select all deployments.
Read-only `-ListOptions` produces structured account rows without a selected
account, or deployments for a known account. Direct or connection-file
`-ListOptions` reports local requirements or aliases without Azure calls.
The legacy `Get-FoundryConnection.ps1 -Discover` does not validate live
aliases. If access is denied, offer the owner-supplied path, not a permission
workaround. Use `-NonInteractive` only with the required inputs; missing
inputs must fail rather than hang.

## Fresh dedicated deployment

Explain that this path additionally requires PowerShell 7, azd, Terraform,
an enabled subscription, appropriate read and write permissions, provider
registration, approved networking, cost and routing review, and Marketplace
eligibility. Review the [provisioning guide](../../../docs/provisioning.md)
with the user. The script does not register providers, grant RBAC or sign in.
Suggested capacity is the smallest verified legal capacity, not a reservation
or spending cap. Incomplete capacity or eligibility evidence requires
independent verification or stopping; never override a known conflict.

With the user's permission, use the read-only, noninteractive options query:

```powershell
pwsh -NoProfile -File .\scripts\New-FoundryDesktop.ps1 -ListOptions `
  -SubscriptionId '<subscription-guid>' -TenantId '<tenant-guid>'
```

`-Location` and `-AccountSku` can filter options. A normal run requires a
**user-visible, human-operated interactive terminal**, with separate human
approvals for Marketplace terms and the reviewed saved plan. If a visible
interactive terminal is available, launch the command there and leave all
prompt responses to the user. Never supply answers or approvals on the
user's behalf, or run it unattended. Otherwise, hand the user this command
with known non-secret values filled in and clearly say it has not been run:

```powershell
pwsh -NoProfile -File .\scripts\New-FoundryDesktop.ps1 `
  -SubscriptionId '<subscription-guid>' -TenantId '<tenant-guid>' `
  -EnvironmentName '<new-environment-name>'
```

Omit deployment fields for a suggestion. The user can also supply
`-DeploymentSpecPath` for an alias-keyed JSON map, or `-DeploymentName` and
optional `-Model`, `-ModelVersion`, `-DeploymentSku`, `-Capacity`, and
`-UpgradePolicy`. `-PublicNetworkAccess` defaults to `Enabled`; `Disabled`
requires an independently configured approved private path. Default
resource names are used. Do not invent attestation values.
Never approve Marketplace terms, readiness unknowns, or saved-plan prompts on
the user's behalf.

## Result and import

Both scripts return an absolute `ProfilePath` and `DeploymentAliases` on
success. When Desktop activation runs, they also return `DesktopProfileId`,
`DesktopProfileName`, and `DesktopLaunched`. The default profile file is
`$HOME\.claude-on-foundry\desktop\foundry-profile.json` and existing files are
not overwritten. Both support
`-OutputPath`, `-HelperPath`, `-HelperTtlSec`, `-WebResearchEgress` and
`-AdditionalEgressAllowedHost`. Use `-ExportOnly` for profile-only output with
no Desktop checks or launch. Report success only after the script succeeds.
If the fresh deployment succeeded but profile generation failed, preserve the
owning state and use [output-only recovery](../../../docs/provisioning.md#recover-the-profile-without-redeploying);
do not redeploy. For activation-only recovery of an existing profile, use
`.\scripts\Set-FoundryDesktopProfile.ps1` with `-ProfilePath`, `-ProfileName`,
and `-HelperPath` when a custom helper was used. Check whether the prior
attempt already selected the profile before retrying, and use only trusted
profile and helper paths.

After automatic activation, check that Desktop opened with the selected
profile; no manual import is needed. Only with `-ExportOnly`, direct the user
to import, review, and apply the separate JSON in Desktop. A separately
authorized connection test and new chat may incur charges. The user's
administrator must grant account-scoped inference permission; the scripts do
not assign it. See the [verification checklist](../../../README.md#4-verify-after-activation),
[troubleshooting](../../../docs/troubleshooting.md), and
[state and cleanup](../../../docs/provisioning.md#state-and-cleanup).

For an explicit request to add Microsoft 365 context, use the separate
[`setup-foundry-work-iq` skill](../setup-foundry-work-iq/SKILL.md). Do not
install or configure Work IQ during inference setup.
