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

### 2. Get access and sign in

Ask the account owner for the tenant ID, the actual Foundry account custom
subdomain or account endpoint, and the **deployment names (aliases)** for
the Claude models you may use. A model catalog name is not necessarily its
deployment alias. Ask the administrator to verify account-scoped
**Cognitive Services User** or equivalent permission for the calling identity;
management roles such as Owner, an Azure CLI sign-in, and a valid token alone
do not establish inference access. This starter never assigns roles.

In the same Windows account, if not already signed in to the target tenant,
sign in with your organization's approved Azure CLI method. For example, if
browser-based login is approved, replace the placeholder and run:

```powershell
$tenant = '<tenant-guid>'
az login --tenant $tenant --output none
```

Check the helper without displaying or saving its token:

```powershell
.\claude-desktop\Test-FoundryCredential.ps1 -TenantId $tenant
```

A success confirms token acquisition and local claim/lifetime checks only; it
does **not** prove inference permission, endpoint reachability, or Desktop chat.
Never run the raw credential helper in a terminal or save its stdout.

### 3. Find the endpoint and aliases

If the owner supplied them, skip Azure discovery. The required base URL is
`https://<custom-subdomain>.services.ai.azure.com/anthropic`. Use the actual
custom subdomain, which can differ from the ARM account name. Don't append
`/v1/messages` or use a project URL; Desktop adds the operation path.

If you have management-plane **read** access instead, these optional commands
read just the selected account and its deployments. Replace all placeholders;
they do not create or change resources:

```powershell
$subscription = '<subscription-guid>'
$resourceGroup = '<resource-group>'
$account = '<account-name>'

az account show --subscription $subscription `
  --query '{Subscription:id,Tenant:tenantId}' --output json
az cognitiveservices account show --subscription $subscription `
  --resource-group $resourceGroup --name $account `
  --query '{Account:name,CustomSubdomain:properties.customSubDomainName,Endpoint:properties.endpoint}' --output json
az cognitiveservices account deployment list --subscription $subscription `
  --resource-group $resourceGroup --name $account `
  --query '[].{Alias:name,Model:properties.model.name,Format:properties.model.format,State:properties.provisioningState}' --output table
```

Check that the displayed tenant matches `$tenant`, then choose the `Alias`
values for the intended Claude deployments in a succeeded state. The account
owner can confirm the model and URL; the ARM `Endpoint` field may not be the
Anthropic URL. If reads fail, request only the necessary account/deployment
read permissions, or use the owner-supplied values instead. Read access is not
required to generate a profile and does not prove inference authorization.

### 4. Generate a separate profile

In the same terminal, replace the placeholders with your real endpoint and
**each** desired alias. Remove the second entry if you have only one. Reuse
`$tenant` from step 2:

```powershell
$baseUrl = 'https://<custom-subdomain>.services.ai.azure.com/anthropic'
$deploymentNames = @('<first-deployment-alias>', '<second-deployment-alias>')
$connection = .\scripts\Get-FoundryConnection.ps1 `
  -AnthropicBaseUrl $baseUrl -TenantId $tenant -DeploymentName $deploymentNames
.\claude-desktop\New-FoundryGatewayProfile.ps1 `
  -Connection $connection -OutputPath '.\foundry-profile.generated.json'
```

Alternatively, after filling in `$subscription`, `$resourceGroup`, `$account`,
and `$deploymentNames` above, `-Discover` reads the actual custom subdomain:

```powershell
$connection = .\scripts\Get-FoundryConnection.ps1 -Discover `
  -SubscriptionId $subscription -ResourceGroupName $resourceGroup `
  -AccountName $account -TenantId $tenant -DeploymentName $deploymentNames
.\claude-desktop\New-FoundryGatewayProfile.ps1 `
  -Connection $connection -OutputPath '.\foundry-profile.generated.json'
```

The generator refuses to overwrite an existing file; choose a new output name
when regenerating. The file contains no token or API key, but it contains an
absolute helper path and account details. Keep it private and regenerate it if
the starter moves or another Windows account or machine uses it. Files ending
in `.generated.json` or `.local.json` are ignored by this starter's Git rules.

An optional existing project can be recorded with `-ExistingProjectName` or
`-ExistingProjectId` on the connection command. Direct mode checks syntax and
conflicting IDs locally; it cannot verify that the project belongs to the
supplied endpoint. With read permission, `-Discover -ListProjects` plus
`-SubscriptionId`, `-ResourceGroupName`, `-AccountName`, and `-TenantId` lists
projects; no project is selected automatically. A selected project never
changes the account-scoped inference URL.

For an alias Desktop doesn't recognize, a local connection JSON can add
`behavesAs` with the full Claude model ID; generate with `-ConnectionPath`.
The model's `name` remains the deployed alias. See the
[connection example](claude-desktop/Foundry-Bearer-Gateway.example.json); it
is a placeholder, not an importable profile.

### 5. Import and verify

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

Optionally, with authorization for a real, potentially billable request, run
this **bounded streaming** check before Desktop; it sends a short prompt with
up to 32 output tokens and prints only status:

```powershell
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
