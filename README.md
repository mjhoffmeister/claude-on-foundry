# Claude Desktop on Azure AI Foundry

Use your Azure AI Foundry Claude deployments in Claude Desktop on Windows.
The setup uses Gateway + Bearer authentication with your existing Azure CLI
sign-in, so you don't need an API key. This repository is for evaluation, not
managed enterprise deployment.

- **Already have Claude deployments?** From the starter root, run
  `.\scripts\Connect-FoundryDesktop.ps1` in Windows PowerShell 5.1 or
  PowerShell 7. With values from the account owner, you don't need a
  subscription ID, management permissions, Terraform, or azd.
- **Starting from scratch?** Run
  `pwsh -NoProfile -File .\scripts\New-FoundryDesktop.ps1` in a human-operated
  interactive terminal after the [fresh-start prerequisites](docs/provisioning.md#guided-fresh-start).
  This path also needs PowerShell 7, azd, Terraform, Azure permissions and
  explicit approvals for terms and the reviewed plan.

Both commands ask for missing inputs and save a profile to
`$HOME\.claude-on-foundry\desktop\foundry-profile.json` by default. They won't
overwrite an existing file or saved profile. **Fully quit Claude Desktop
before running setup**, including from the system tray if it's still running.
On an unmanaged Windows MSIX installation, setup selects the new profile and
launches Claude Desktop. It uses Claude's undocumented local profile format,
which may change. Use `-ExportOnly` to write the JSON without checking or
changing Desktop. Setup doesn't grant inference access.

**Optional:** [Set up local Work IQ](docs/work-iq.md#set-up-the-connector) to
add Microsoft 365 context without changing your Foundry profile.

An agent in [GitHub Copilot](https://docs.github.com/en/copilot/concepts/customizations/agent-skills)
or [Claude Code](https://code.claude.com/docs/en/skills) can use the included
[`setup-foundry-desktop` skill](.claude/skills/setup-foundry-desktop/SKILL.md):
ask, for example, “Use the setup-foundry-desktop skill to connect my existing
Foundry deployments.” The agent must not collect credentials or approve a
fresh deployment on your behalf.

## Quickstart: connect to existing deployments

### 1. Clone the repo and install prerequisites

Clone this repo, or fork it on GitHub and clone your fork. Run the remaining
commands from the cloned folder. Keep it in place after setup: Claude Desktop
uses an absolute path to the credential helper.

```powershell
git clone https://github.com/mjhoffmeister/claude-on-foundry.git
Set-Location .\claude-on-foundry
```

Install [Claude Desktop for Windows](https://claude.com/docs/third-party/claude-desktop/installation)
and [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli-windows).
Use the same Windows account for both and confirm your organization allows
third-party inference. Run setup in Windows PowerShell 5.1 or PowerShell 7.
The credential helper requires Windows PowerShell 5.1 even if you run setup
in PowerShell 7. If scripts are blocked, see [Troubleshooting](docs/troubleshooting.md).

### 2. Get the three values and sign in

Ask the Foundry account owner for the tenant ID, the account's custom-subdomain
endpoint (or custom subdomain), and the exact **deployment aliases** for the
Claude models you may use. A model catalog name is not necessarily its
deployment alias.

You do **not** need to own an Azure subscription, have subscription-level
access, or install Terraform/azd for this existing-deployment path. The account
owner or administrator must grant the calling identity account-scoped
**Cognitive Services User** or equivalent inference permission; this starter
does not assign roles. Then sign in to that tenant using the organization's
approved Azure CLI method. For example, if browser-based login is approved:

```powershell
$tenant = '<tenant-guid>'
az login --tenant $tenant --allow-no-subscriptions --output none
```

The flag permits a tenant sign-in when the CLI finds no subscriptions; it
doesn't grant access to the Foundry account.

The optional credential check confirms token acquisition and local claim and
lifetime checks only; it does not prove inference permission or connectivity:

```powershell
.\claude-desktop\Test-FoundryCredential.ps1 -TenantId $tenant
```

### 3. Generate and activate a profile

Use the custom-subdomain endpoint
`https://<custom-subdomain>.services.ai.azure.com/anthropic`. The custom
subdomain can differ from the ARM account name. Don't append `/v1/messages` or
use a project URL; Desktop adds the operation path. Replace the placeholders
below with your values and include **every deployment you want in the model
picker**. The first is the default model. Automatic activation requires
deployment names that match their canonical Claude model IDs, such as
`claude-sonnet-5-5`. It won't rename a custom alias.

```powershell
$baseUrl = 'https://<custom-subdomain>.services.ai.azure.com/anthropic'
$tenant = '<tenant-guid>'
$deploymentNames = @('<first-deployment-alias>', '<second-deployment-alias>')
.\scripts\Connect-FoundryDesktop.ps1 `
  -AnthropicBaseUrl $baseUrl -TenantId $tenant -DeploymentName $deploymentNames
```

The result includes the absolute `ProfilePath` and `DeploymentAliases`. When
activation is enabled, it also includes `DesktopProfileId`, `DesktopProfileName`,
and `DesktopLaunched`. `DesktopLaunched` means Windows accepted the launch
request. Use `-ProfileName` to choose a name other than `Foundry Gateway`.

This owner-supplied-values path needs no subscription or management-plane read
permissions. If you already have account/deployment read access, you can
optionally discover and validate the endpoint and aliases with Azure CLI:

```powershell
$subscription = '<subscription-guid>'
$resourceGroup = '<resource-group>'
$account = '<account-name>'
.\scripts\Connect-FoundryDesktop.ps1 -Discover `
  -SubscriptionId $subscription -ResourceGroupName $resourceGroup `
  -AccountName $account -TenantId $tenant -DeploymentName $deploymentNames
```

Guided discovery reads Azure resources and validates selected aliases against
successfully provisioned Claude deployments; it does not create or change
resources. Omit the account selectors to choose an account interactively, or
use `-ExistingProjectId` to identify a project and infer its subscription.
`-ExistingProjectName` selects a project in known account context. To inspect
structured options without making a selection or writing a profile, use
`-Discover -ListOptions -TenantId $tenant -SubscriptionId $subscription`;
add `-ResourceGroupName $resourceGroup -AccountName $account` to list that
account's deployments instead of account rows. If read access is unavailable,
use owner-supplied values instead. The legacy `Get-FoundryConnection.ps1
-Discover` does **not** validate supplied aliases against live deployments.

The generator refuses to overwrite an existing file; choose a new output name
when regenerating. The file contains no token or API key, but it contains an
absolute helper path and account details. Keep it private and regenerate it if
the starter moves or another Windows account or machine uses it. Files ending
in `.generated.json` or `.local.json` are ignored by this starter's Git rules.

Projects are not required for this account-scoped inference path. If you need
project metadata, use the connection command with `-ExistingProjectName` or
`-ExistingProjectId`; project discovery requires management-plane read access.

If you use custom aliases, try `-ExportOnly` and review them in Desktop.
You can supply a [local connection JSON](claude-desktop/Foundry-Bearer-Gateway.example.json)
with `-ConnectionPath` instead of individual inputs. Its optional `behavesAs`
hint identifies the underlying Claude model without renaming the deployment.
It doesn't make a custom alias eligible for automatic activation, and
Desktop may still reject it. The example is not an importable profile.

Direct and connection-file `-ListOptions` report structured local requirements
or aliases without Azure calls or Desktop activation. `-NonInteractive` fails
instead of prompting when required inputs are missing. Both setup scripts
accept `-OutputPath`, `-HelperPath`, `-HelperTtlSec`, `-WebResearchEgress`,
and `-AdditionalEgressAllowedHost`. Relative paths are resolved from your
current directory; use a new output path when regenerating.

To generate a profile for manual import, run with `-ExportOnly`. That mode
skips Desktop preflight and activation entirely and returns only
`ProfilePath` and `DeploymentAliases`.

### 4. Verify after activation

Check that the model picker shows the deployments you selected. If you used
`-ExportOnly`, follow Anthropic's [import instructions](https://claude.com/docs/third-party/claude-desktop/in-app-configuration#set-up-a-device-without-mdm)
to import, apply, and relaunch. If managed settings make configuration
read-only, ask your administrator instead of changing policy.
If activation failed after writing the JSON, see
[how to retry activation without regenerating or redeploying](docs/provisioning.md#recover-the-profile-without-redeploying).
Only use profiles and helper paths you trust: the JSON can point to an executable.

With approval for inference and any associated charges, run **Test
connection** (or **Test credentials** in some versions), then start a **new
chat**, select a listed deployment in the model picker, and send a message.
The connection test may send a request, and the chat sends your prompt to the
selected service; either may incur charges. A completed chat on that alias is
the smoke check; a successful credential test is not. Test other aliases
separately if needed.

Optionally, create a connection object and, with authorization for a real,
potentially billable request, run this **bounded streaming** check before
Desktop. It sends a short prompt with up to 32 output tokens and prints only
status:

```powershell
$connection = .\scripts\Get-FoundryConnection.ps1 `
  -AnthropicBaseUrl $baseUrl -TenantId $tenant -DeploymentName $deploymentNames
.\scripts\Test-FoundryMessages.ps1 -Connection $connection `
  -DeploymentName $deploymentNames[0]
```

It does not test the Desktop UI, and it does not display the response text.
Do not run it without permission for inference and its cost.

The helper silently uses the existing CLI session and the
`https://ai.azure.com/.default` scope. It checks the token's tenant, audience,
and lifetime locally, not its signature; Foundry validates the token. Desktop
caches it for 300 seconds by default, and the helper requires more than that
TTL plus 30 seconds remaining. To change the TTL, pass `-HelperTtlSec` to both
the generator and the optional credential check.

**What we've tested:** both the script-only and skill routes generated the same
three-model profile and launched Desktop from an empty profile library. Haiku
5.5, Sonnet 5.5, and Opus 5.5 appeared in the picker. That run sent no inference
requests. A separate earlier exercise verified streaming and a Desktop chat.
See [Validation](docs/validation.md) for the scope of those checks.

## Optional Cowork web research

Run the setup command with `-WebResearchEgress` to set the initial
`github.com` and `learn.microsoft.com` allowlist. Add exact hosts with
`-AdditionalEgressAllowedHost`, for example `api.github.com` or
`raw.githubusercontent.com` when those features are needed:

```powershell
.\scripts\Connect-FoundryDesktop.ps1 `
  -AnthropicBaseUrl $baseUrl -TenantId $tenant -DeploymentName $deploymentNames `
  -ProfileName 'Foundry Research' -OutputPath '.\foundry-research.generated.json' `
  -WebResearchEgress `
  -AdditionalEgressAllowedHost 'api.github.com'
```

Additional hosts without the preset form a custom list. Subdomains and redirect
destinations may need their own entries; don't use wildcards. To change the
list, generate a new file and choose a new profile name. See the separate
[egress fragment](claude-desktop/Web-Research-Egress.example.json).

Omitting both options inherits the installed Desktop defaults; it does
not deny all web access. The optional allowlist can limit other Cowork
workspace destinations. It is not required for inference authentication
and does not change Windows Azure CLI egress, Foundry account networking,
or organization-managed policies.

See [Troubleshooting](docs/troubleshooting.md) for auth, RBAC, network, and
capacity failures, [Provisioning](docs/provisioning.md) for the optional
azd/Terraform workflow, and [Validation](docs/validation.md) for the
separately authorized live exercise.
