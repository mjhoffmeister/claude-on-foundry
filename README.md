# Claude Desktop on Azure AI Foundry

Connect Claude Desktop on Windows to Azure AI Foundry using Gateway + Bearer
and an approved Azure CLI session. This is a sandbox/evaluation starter, not
an enterprise deployment recommendation or support guarantee.

- **Already have Claude deployments?** Follow the quickstart below. You don't
  need Terraform, provisioning permission, or an API key.
- **Starting from scratch?** Follow [Fresh start: new account and project](docs/provisioning.md#fresh-start-new-account-and-project).
  It covers Azure approvals, provisioning, Desktop setup, and cleanup.

## Quickstart: connect to existing deployments

### 1. Prepare Windows and the starter

- Obtain this starter folder from your organization or its trusted source,
  extract or clone it to a stable local location, and keep the folder together.
  Keep the folder at that location after importing a profile; Desktop uses
  an absolute path to the credential helper.
- Install an approved [Claude Desktop for Windows](https://claude.com/docs/third-party/claude-desktop/installation)
  and [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli-windows).
  Use the same Windows account for Desktop and Azure CLI. Organization-managed
  policies must permit third-party inference and the approved sign-in method.
- Open **Windows PowerShell 5.1**, replace the path below with the actual
  extracted folder, and check the files and CLI:

  ```powershell
  Set-Location 'C:\path\to\claude-on-foundry'
  $PSVersionTable.PSVersion
  Get-Command powershell.exe, az.cmd
  Test-Path .\scripts\Get-FoundryConnection.ps1
  Test-Path .\claude-desktop\Get-FoundryBearerGatewayCredential.cmd
  Test-Path .\claude-desktop\New-FoundryGatewayProfile.ps1
  ```

  Each `Test-Path` should return `True`. If scripts are blocked, check
  `Get-ExecutionPolicy -List` and ask your administrator for an approved
  solution; do not bypass policy. Terraform and azd are not needed for this path.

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

### 3. Generate a separate profile

Use the custom-subdomain endpoint
`https://<custom-subdomain>.services.ai.azure.com/anthropic`. The custom
subdomain can differ from the ARM account name. Don't append `/v1/messages` or
use a project URL; Desktop adds the operation path. Replace the placeholders
below with the values from the account owner. Remove the second alias if you
have only one:

```powershell
$baseUrl = 'https://<custom-subdomain>.services.ai.azure.com/anthropic'
$tenant = '<tenant-guid>'
$deploymentNames = @('<first-deployment-alias>', '<second-deployment-alias>')
.\claude-desktop\New-FoundryGatewayProfile.ps1 `
  -AnthropicBaseUrl $baseUrl -TenantId $tenant -DeploymentName $deploymentNames `
  -OutputPath '.\foundry-profile.generated.json'
```

This owner-supplied-values path needs no subscription or management-plane read
permissions. If you already have account/deployment read access, you can
optionally discover and validate the endpoint and aliases with Azure CLI:

```powershell
$subscription = '<subscription-guid>'
$resourceGroup = '<resource-group>'
$account = '<account-name>'
$connection = .\scripts\Get-FoundryConnection.ps1 -Discover `
  -SubscriptionId $subscription -ResourceGroupName $resourceGroup `
  -AccountName $account -TenantId $tenant -DeploymentName $deploymentNames
.\claude-desktop\New-FoundryGatewayProfile.ps1 `
  -Connection $connection -OutputPath '.\foundry-profile.generated.json'
```

Discovery only reads Azure resources; it does not create or change anything.
If you don't have this read access, use the values supplied by the account
owner instead.

The generator refuses to overwrite an existing file; choose a new output name
when regenerating. The file contains no token or API key, but it contains an
absolute helper path and account details. Keep it private and regenerate it if
the starter moves or another Windows account or machine uses it. Files ending
in `.generated.json` or `.local.json` are ignored by this starter's Git rules.

Projects are not required for this account-scoped inference path. If you need
project metadata, use the connection command with `-ExistingProjectName` or
`-ExistingProjectId`; project discovery requires management-plane read access.

For an alias Desktop doesn't recognize, a local connection JSON can add
`behavesAs` with the full Claude model ID; generate with `-ConnectionPath`.
The model's `name` remains the deployed alias. See the
[connection example](claude-desktop/Foundry-Bearer-Gateway.example.json); it
is a placeholder, not an importable profile.

### 4. Import and verify

On an unmanaged, authorized Desktop installation, open **Help > Troubleshooting
> Enable Developer Mode**, then **Developer > Configure Third-Party Inference**.
In the configuration picker, choose **Import configuration**, select the
generated JSON as a separate configuration, and review it. The generator does
not modify Desktop or the existing profile. Applying the new configuration
changes the active configuration: do so only when ready, then choose
**Relaunch now** as prompted. Keep your prior configuration available to
switch back. If organization-managed settings make the window read-only, ask
the administrator rather than changing managed policy.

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

**Evidence:** a prior authorized exercise completed streaming for three
existing aliases and the user confirmed one Desktop chat. That does not verify
your tenant, permissions, network, every alias, or your installed Desktop build.
See [Validation](docs/validation.md) for what was and wasn't tested.

## Optional Cowork web research

Run the same generator with `-WebResearchEgress` to set the initial
`github.com` and `learn.microsoft.com` allowlist. Add exact hosts with
`-AdditionalEgressAllowedHost`, for example `api.github.com` or
`raw.githubusercontent.com` when those features are needed:

```powershell
.\claude-desktop\New-FoundryGatewayProfile.ps1 -Connection $connection `
  -OutputPath '.\foundry-research.generated.json' -WebResearchEgress `
  -AdditionalEgressAllowedHost 'api.github.com'
```

Additional hosts without the preset form a custom list. Subdomains and redirect
destinations may need their own entries; don't use wildcards. Regenerate
to a new file and reimport when the list changes. See the separate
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
