# Provisioning with azd and Terraform

Skip this guide if you already have the account endpoint, tenant ID, and
deployment aliases needed by the [Desktop quickstart](../README.md).
Provisioning uses Azure CLI, Azure Developer CLI, Terraform 1.9 or later
within major version 1, and PowerShell 7 (`pwsh`) on Windows. The Desktop
credential helper itself uses the separately installed Windows PowerShell
5.1 (`powershell.exe`).

| Mode | Reads/references | Terraform manages |
| --- | --- | --- |
| `reuse` (default) | Existing account, optional selected existing project, supplied deployment aliases | No Azure resources |
| `add-deployments` | Existing account, optional selected existing project, existing deployments | Only explicitly requested new Claude aliases |
| `new` | Target subscription and selected deployment configuration | New resource group, account, its required project, and the requested deployments |

Use separate azd environments and state for separate lifecycles. Changing
modes in an existing environment can plan destruction; it isn't a migration
or import workflow. Readiness rejects deployment aliases that already exist
and aren't tracked by the selected environment. The existing account,
selected existing project, and supplied existing aliases are read through
data sources, not managed resource blocks.

**Concurrency limitation:** AzAPI's [failed-create recovery](https://github.com/Azure/terraform-provider-azapi/blob/v2.14.0/internal/services/azapi_resource.go#L985-L1043)
can record a resource created concurrently by someone else, even when a
create-only request fails. Strict no-adoption is not guaranteed. Use dedicated
names and avoid concurrent provisioning. After **any** failed create, stop;
compare live ownership and state independently before retrying or deleting.

## Review before any write

Use approved Azure CLI authentication; Azure Developer CLI can use the same
session with `azd config set auth.useAzCliAuth true`. This setting is an
explicit user choice and isn't changed by the starter. Select the authorized
subscription and tenant explicitly. If a provider isn't registered, have the
administrator resolve it; the starter doesn't register providers or add RBAC.
You need management-plane read access to catalog, quota, provider registration
and the selected subscription; write permissions on the intended scope are
also needed for provisioning. Inference requires separately granted
account-scoped access. A Reader or Contributor assignment, or a token alone,
does not prove inference authorization.

Initialize defaults from the target subscription's live catalog and quota
before reviewing a new account or add-only deployment. Inspect the resolved
region, model, version, deployment SKU, alias, positive integral capacity,
upgrade policy, and account SKU. Existing-account reuse doesn't need catalog
discovery. Override values before planning; updates or resizing must be
explicit, not a side effect of rerunning discovery. Use explicit refresh to
review new defaults without silently resizing.

Maximum-capacity defaults can use all presently available capacity in the
applicable quota pool. Shared quota is divided among selected deployments,
after explicit requests, with per-deployment limits and supported increments
applied. Quota is neither a spending cap nor a reservation. Review the
selected SKU's unit, pricing, data routing, effect on other deployments,
and [model availability](https://learn.microsoft.com/azure/foundry/foundry-models/how-to/use-foundry-models-claude).
Availability may change between initialization, planning, and apply.

Claude deployment writes can accept Anthropic Marketplace terms by sending
`modelProviderData`; a separate acceptance command isn't necessary to trigger
this. Use actual organization, country, and industry values. Set the explicit
terms flag only after authorized review. It defaults to false and isn't needed
for `reuse`. See [Microsoft's terms and attestation guidance](https://learn.microsoft.com/azure/developer/ai/how-to/deploy-claude-foundry).
If a readiness check cannot establish eligibility, agreement status,
availability, or quota, verify it through the authorized Azure/Marketplace
interface or with an administrator. Unknown is not verified.

New accounts default to public network access and disabled local key
authentication. Public routing doesn't grant inference access; review whether
your Azure Policy and network design allow it. Use private connectivity as
required by your environment; the starter does not override existing account
policies or deploy a private endpoint. New accounts always enable project
management and get a child project. Existing projects are selected
explicitly by name in account context or by full ARM ID, and must already
belong to the selected existing account. Project selection doesn't change
the account-scoped Anthropic inference URL.

## Guided fresh start

From the starter root, install Azure CLI, azd, Terraform 1.9 or later within
major version 1, PowerShell 7, Windows PowerShell 5.1 and Claude Desktop.
Use approved Azure CLI and azd authentication before starting; the script
does not sign in or change global authentication settings. Confirm the
authorized tenant and enabled subscription, provider registration, permissions,
region, network policy, routing, pricing and Marketplace eligibility with
your administrator. It does not register providers or assign roles.

Run this in a **human-operated interactive terminal**, replacing the
placeholders. Omitting deployment fields requests an automatic suggestion:

```powershell
pwsh -NoProfile -File .\scripts\New-FoundryDesktop.ps1 `
  -SubscriptionId '<subscription-guid>' -TenantId '<tenant-guid>' `
  -EnvironmentName '<new-environment-name>'
```

Before running the default flow, fully quit Claude Desktop. The script
revalidates Desktop state, applies the generated profile to the requested
Desktop profile name (default `Foundry Gateway`), and launches Desktop after
successful profile generation. Use `-ExportOnly` to keep the previous
profile-file-only behavior with no Desktop checks or activation.

The script prompts for missing values, including actual organization name,
country code and industry. Enter attestation locally; never provide
credentials to an agent. The suggested selection uses the smallest verified
legal capacity rather than consuming the available pool. If catalog or quota
metadata is incomplete, independently verify the exact selection and missing
rules with an authorized source; unknown is not verified, and a confirmed
conflict or quota shortfall cannot be overridden. Review capacity units, cost
and data routing. `-Location` and `-AccountSku` can constrain the selection.
For an explicit selection, use `-DeploymentName` with optional `-Model`,
`-ModelVersion`, `-DeploymentSku`, `-Capacity`, and `-UpgradePolicy`, or
use `-DeploymentSpecPath` for an alias-keyed JSON deployment map like the
one in the [advanced manual procedure](#fresh-start-new-account-and-project).

New resources use the starter's default names and public network access
defaults to `Enabled`. Use `-PublicNetworkAccess Disabled` only when an
approved private network path is independently configured. The script creates
and selects a new local azd environment; it must not reuse an existing one.
It requires separate affirmative human approvals for Marketplace terms and
the actual reviewed saved Terraform plan. It applies only that plan. A
decline, unknown prerequisite, failed stage or changed plan is not permission
to continue; preserve the owning environment and state. No agent may answer
the prompts, supply approvals, or run the fresh flow unattended.

For read-only structured options without an azd environment, profile write or
interactive terminal, run:

```powershell
pwsh -NoProfile -File .\scripts\New-FoundryDesktop.ps1 -ListOptions `
  -SubscriptionId '<subscription-guid>' -TenantId '<tenant-guid>'
```

`-Location` and `-AccountSku` may be supplied as selection filters. On success
the normal run returns `ProfilePath`, `DeploymentAliases`, `DesktopProfileId`,
`DesktopProfileName`, and `DesktopLaunched`; `-ExportOnly` returns only
`ProfilePath` and `DeploymentAliases`. The default profile file is
`$HOME\.claude-on-foundry\desktop\foundry-profile.json`; use `-OutputPath` for
a new filename because existing profiles are not overwritten. If deployment
succeeded but profile generation failed, preserve the environment and use
[output-only recovery](#recover-the-profile-without-redeploying), not a second
deployment. If deployment and profile generation succeeded but Desktop
activation failed, close Desktop and retry activation without redeploying, as
directed by the script error output. Follow the [Desktop verification
checklist](../README.md#4-verify-after-activation) only with the necessary
inference authorization. Profile creation and activation alone prove neither
permission nor a successful chat. For cleanup, follow
[State and cleanup](#state-and-cleanup) using the environment that owns the
resources.

## Fresh start: new account and project

This is the advanced manual alternative to the guided fresh start, not a
prerequisite for it.

These Windows PowerShell examples start at the starter root. Replace every
placeholder with an approved value; do not copy another environment's state.
Install Azure CLI, azd, Terraform and PowerShell 7 first. Ask the subscription
administrator to confirm `Microsoft.CognitiveServices` is registered and
your organization permits the region, network, deployment, spend and model.
Review the model's routing and Marketplace terms before enabling writes.

1. Sign in using your organization's approved method and select a fresh azd
   environment. `az login` may open the approved interactive sign-in; the
   starter never signs you in automatically. Either explicitly configure azd
   to use Azure CLI authentication, as shown. Alternatively, explicitly set
   `auth.useAzCliAuth` to `false` and use a separate approved
   `azd auth login --tenant-id $tenantId`.

   ```powershell
   $subscriptionId = '<authorized-subscription-guid>'
   $tenantId = '<authorized-tenant-guid>'
   $environment = '<new-environment-name>'
   az login --tenant $tenantId
   az account show --subscription $subscriptionId `
     --query "{subscription:id,tenant:tenantId,state:state}" --output table
   # Confirm the displayed subscription, tenant and enabled status.
   azd config set auth.useAzCliAuth true
   azd env new $environment --subscription $subscriptionId
   azd env set AZURE_SUBSCRIPTION_ID $subscriptionId -e $environment
   azd env set AZURE_TENANT_ID $tenantId -e $environment
   azd env set FOUNDRY_MODE new -e $environment
   ```

   Check every command for errors. Environment names must contain only letters,
   digits or hyphens. `azd env new` selects the new environment as default;
   the examples still pass `-e` explicitly. Local config is not an Azure write.

2. Discover one recommended Sonnet-family model and available quota, or pass
   an approved `-Location` to limit the search. An unconstrained search reads
   the subscription's regions; it can require additional permissions and time.
   Discovery does not create resources, accept terms or reserve quota.

   ```powershell
   pwsh -NoProfile -File .\scripts\Initialize-FoundryDefaults.ps1 `
     -EnvironmentName $environment
   if ($LASTEXITCODE -ne 0) { throw 'Discovery failed; review the explicit-input fallback below.' }
   Get-Content ".\.azure\$environment\foundry-defaults.json"
   ```

   On success, the initializer saves the local JSON and sets `AZURE_LOCATION`,
   `FOUNDRY_ACCOUNT_SKU`, and `FOUNDRY_DEPLOYMENTS_B64` for this environment.
   Review the region, alias, model, version, account/deployment SKUs,
   capacity and upgrade policy. The chosen automatic capacity may use all
   currently available quota in its pool. For multiple models, give the
   initializer a JSON spec via `-DeploymentSpecPath`; shared pools are divided,
   not independently allocated in full to each model. Reruns do not silently
   resize; `-Refresh` writes a review-only proposal.

3. **If automatic discovery cannot establish capacity**, use an explicit
   selection confirmed through the authorized Foundry portal or an
   administrator. Catalogs can omit minimum/step or quota mapping; neither
   an observed SKU default nor a differently scoped model maximum proves the
   largest legal allocation. Verify exact region, model/version, account and
   deployment SKUs, capacity units, permitted increments/limits, cumulative
   remaining quota and Marketplace eligibility. Do not equate fields with
   different or unknown units. If these cannot be established, stop and
   record them as unknown rather than calling the choice verified.
   If a previous initialization partially saved a file or azd values, inspect
   them before retrying; the initializer will not silently overwrite them.

   Save the following **template** as `manual-deployments.local.json`. Replace
   the alias and every placeholder; replace the quoted capacity placeholder
   with an unquoted positive integer approved for the exact selection.
   `NoAutoUpgrade` is an explicit policy choice, not a catalog default. Choose
   a full model-like alias rather than a bare tier such as `sonnet`.

   ```json
   {
     "<deployment-alias>": {
       "model": "<catalog-claude-model-id>",
       "version": "<catalog-version>",
       "sku": "<deployment-sku>",
       "capacity": "<replace-with-approved-positive-integer>",
       "upgrade_policy": "NoAutoUpgrade"
     }
   }
   ```

   With the complete file reviewed, first try the initializer with your explicit
   region and account SKU. It preserves the requested capacity, checks the
   constraints it can establish, and reports missing or ambiguous rules,
   quota or catalog information as **unknown**. A confirmed unavailable
   selection or quota shortfall is an error, not an override opportunity.

   ```powershell
   $location = '<approved-azure-region>'
   $accountSku = '<approved-account-sku>'
   pwsh -NoProfile -File .\scripts\Initialize-FoundryDefaults.ps1 `
     -EnvironmentName $environment -Location $location -AccountSku $accountSku `
     -DeploymentSpecPath '.\manual-deployments.local.json'
   if ($LASTEXITCODE -ne 0) { throw 'Explicit initialization failed; inspect the reported cause.' }
   Get-Content ".\.azure\$environment\foundry-defaults.json"
   ```

   If a deployment map is already set, the initializer leaves it unchanged;
   `-Refresh` writes a proposal instead of updating the environment. If you
   deliberately need to set the reviewed map directly, use the commands
   below **instead**. They only set local values and do not assert that Azure
   has validated them. Do not use this route to bypass a confirmed conflict
   or quota shortfall.

   ```powershell
   $location = '<approved-azure-region>' # if not already set above
   $accountSku = '<approved-account-sku>'
   $deployments = Get-Content '.\manual-deployments.local.json' -Raw | ConvertFrom-Json
   . .\scripts\Foundry-Discovery.ps1
   Assert-FoundryDeploymentMap $deployments
   $map = $deployments | ConvertTo-Json -Depth 15 -Compress
   $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($map))
   azd env set AZURE_LOCATION $location -e $environment
   azd env set FOUNDRY_ACCOUNT_SKU $accountSku -e $environment
   azd env set FOUNDRY_DEPLOYMENTS_B64 $encoded -e $environment
   ```

   To inspect the selected inputs later, use `azd env get-values --output json
   -e $environment` and decode `FOUNDRY_DEPLOYMENTS_B64` locally. Base64 is
   transport encoding, **not encryption**; don't publish the environment file.

4. The new mode creates a dedicated resource group, account, required project
   and requested deployments. Optionally set `FOUNDRY_WORKLOAD`,
   `FOUNDRY_INSTANCE`, `AZURE_RESOURCE_GROUP`, `FOUNDRY_ACCOUNT_NAME` and
   `FOUNDRY_PROJECT_NAME` before readiness. Defaults and name restrictions are
   described below. `FOUNDRY_PUBLIC_NETWORK_ACCESS` defaults to `Enabled`;
   use `Disabled` only with an independently configured approved private
   network path. Do not set existing-project or existing-deployment inputs.

5. Follow [Review the plan and generate the profile](#review-the-plan-and-generate-the-profile):
   set the actual attestation and terms flag **after approval**, run readiness,
   resolve any unknowns, preview and inspect the plan, and provision only after
   authorization. The plan must create only the dedicated resource group,
   account, child project and selected deployments, without RBAC writes.
   Generate the Desktop profile from the resulting connection output.

6. Ask an authorized administrator to grant account-scoped inference access;
   this starter never assigns roles. The default guided flow then selects and
   launches the configured Desktop profile automatically if Desktop is closed
   and unmanaged. Use `-ExportOnly` only when you must import manually. Then
   run the preliminary credentials check and complete a real chat using the
   selected alias. A successful credentials check alone is not a successful
   inference test. An optional bounded streaming request is described in
   [Validation](validation.md); it sends inference and can incur charges, so
   run it only when separately authorized.

When the exercise is finished, use the [state and cleanup](#state-and-cleanup)
procedure below. Do not use another environment's `azd down` or state.

## Configure an existing-account environment

From the starter root, choose a new environment name. `azd env new` and
`azd env set` write local configuration; they don't deploy resources.

```powershell
$environment = '<environment-name>'
azd env new $environment
azd env set AZURE_SUBSCRIPTION_ID '<subscription-guid>' -e $environment
azd env set AZURE_TENANT_ID '<tenant-guid>' -e $environment
azd env set FOUNDRY_MODE 'reuse' -e $environment
```

For `reuse` or `add-deployments`, set `AZURE_LOCATION` to the existing
account's Azure region (azd needs it), `AZURE_RESOURCE_GROUP` to its
resource group, and `FOUNDRY_ACCOUNT_NAME` to its ARM account name.
Alternatively, a full `FOUNDRY_EXISTING_PROJECT_ID` can identify the
parent account. Supply only one project selector:

```powershell
# By name, with the existing account configured:
azd env set FOUNDRY_EXISTING_PROJECT_NAME '<existing-project>' -e $environment
# Or, instead, by full ARM ID:
azd env set FOUNDRY_EXISTING_PROJECT_ID '<project-resource-id>' -e $environment
```

Record the existing aliases you want to expose in the connection output.
The Base64 encoding is only for transporting typed JSON through azd's
text substitution; it isn't a security control.

```powershell
$existing = '[{"name":"<existing-deployment-alias>"}]'
$encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($existing))
azd env set FOUNDRY_EXISTING_DEPLOYMENTS_B64 $encoded -e $environment
```

For `new`, use `FOUNDRY_MODE=new` and don't set any existing-account
project/alias inputs. For `add-deployments`, use
`FOUNDRY_MODE=add-deployments` and keep the existing account settings.
The new deployment map (`FOUNDRY_DEPLOYMENTS_B64`) is separate from the
existing aliases. Each new map entry is keyed by deployment alias and
contains `model`, `version`, `sku`, `capacity`, and `upgrade_policy`.
Keep it empty for `reuse`.

In `add-deployments`, the initializer reads the selected account's actual
location and account SKU; it rejects conflicting explicit `-Location` or
`-AccountSku` inputs. Those options may be omitted when the account read
succeeds. The azd environment must already specify the subscription and
tenant, and explicit CLI overrides must match them. A read-permission failure
stops initialization; it does not change the account. For an explicit
selection, use the complete `-DeploymentSpecPath` described in the fresh-start
fallback, then review the resulting map before planning.

For deployment modes, resolve missing values and review the local JSON:

```powershell
pwsh -NoProfile -File .\scripts\Initialize-FoundryDefaults.ps1 `
  -EnvironmentName $environment
Get-Content ".\.azure\$environment\foundry-defaults.json"
```

By default the initializer starts with one Sonnet-family selection. Use
`-Location` and `-AccountSku` to constrain it. For multiple aliases or model
overrides, pass `-DeploymentSpecPath` to a local JSON object keyed by alias.
For example `{"team-sonnet":{}}` sets the alias and asks discovery to fill
in the other settings. A fully explicit spec supplies all five fields above
with actual catalog values and an integer capacity. If discovery is
unavailable, or the catalog omits capacity fields needed to infer a maximum,
verify the selection in Foundry and set the explicit values with the map
command below. Unknown capacity rules aren't a verified maximum.

An initialized map is not recalculated automatically. Rerun with `-Refresh`
to write a separate `.proposed.json` file without changing azd settings.
To adopt reviewed deployment changes in the same environment, encode the
edited map and set it explicitly; set `AZURE_LOCATION` and
`FOUNDRY_ACCOUNT_SKU` separately if reviewing those changes too. Changing
region or SKU in an existing environment can replace resources.

```powershell
$defaults = Get-Content '.\reviewed-defaults.local.json' -Raw | ConvertFrom-Json
$map = $defaults.deployments | ConvertTo-Json -Depth 10 -Compress
$encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($map))
azd env set FOUNDRY_DEPLOYMENTS_B64 $encoded -e $environment
```

New names follow `rg-<workload>-<environment>-<region>-<instance>`,
`aif-<workload>-<environment>-<region>-<instance>-<suffix>`, and
`proj-<workload>-<environment>-<region>-<instance>`. Set
`FOUNDRY_WORKLOAD` or `FOUNDRY_INSTANCE` to override the `claude` and
`01` defaults. Use `AZURE_RESOURCE_GROUP`, `FOUNDRY_ACCOUNT_NAME`, and
`FOUNDRY_PROJECT_NAME` for explicit names. The deterministic suffix
reduces collisions but does not reserve the account's custom subdomain;
readiness checks availability. Names are validated, not truncated.
For a new account only, set `FOUNDRY_PUBLIC_NETWORK_ACCESS` to `Disabled`
if your approved network setup calls for it; the default is `Enabled`.

## Review the plan and generate the profile

For `new` and `add-deployments`, set the attestation and explicit terms flag
**after authorized terms review and before readiness**. The readiness check
requires these values when deployment writes are requested. Setting the flag
locally does not itself accept terms; a later deployment write can do so.
Skip this step for `reuse`.

```powershell
# Only for an authorized Claude deployment write:
$organization = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('<actual organization name>'))
azd env set CLAUDE_ORGANIZATION_NAME_B64 $organization -e $environment
azd env set CLAUDE_COUNTRY_CODE '<actual two-letter country code>' -e $environment
azd env set CLAUDE_INDUSTRY '<supported lowercase industry code>' -e $environment
azd env set FOUNDRY_ACCEPT_TERMS true -e $environment
```

The supported industry codes are `technology`, `finance`, `healthcare`,
`education`, `retail`, `manufacturing`, `government`, `media`, and `other`.
Use the exact lowercase code that truthfully describes the organization.

Run the read-only readiness check before the preview:

```powershell
pwsh -NoProfile -File .\scripts\Test-FoundryReadiness.ps1 -EnvironmentName $environment
```

azd uses the same script in its Windows preprovision hook. Preview is a real
Terraform plan in the selected azd environment; it doesn't apply or accept
terms.

Confirm the preview shows only actions inside your chosen mode's ownership
boundary before running any apply.

```powershell
azd provision --preview --no-prompt -e $environment
if ($LASTEXITCODE -ne 0) { throw 'Preview failed; do not review a stale plan.' }
$planPath = (Resolve-Path ".\.azure\$environment\infra\main.tfplan").Path
$previousTerraformDataDir = $env:TF_DATA_DIR
try {
    $env:TF_DATA_DIR = (Resolve-Path ".\.azure\$environment\infra\.terraform").Path
    terraform -chdir=infra show $planPath
    if ($LASTEXITCODE -ne 0) { throw 'Could not inspect the preview; stop.' }
} finally {
    $env:TF_DATA_DIR = $previousTerraformDataDir
}
```

Only when authorized, run `azd provision -e $environment`. This runs
a fresh plan; don't assume an earlier preview still reflects quota or
service availability. If your process requires applying the exact reviewed
plan instead, use the same local-state and `TF_DATA_DIR` approach shown in
[State and cleanup](#state-and-cleanup), with the reviewed provisioning plan
rather than a destroy plan. Don't run both. Provisioning does not install a
Desktop profile or invoke the credential helper.

### Recover the profile without redeploying

For a successful deployment whose profile generation failed, or for the
advanced workflows, use the `foundry_connection` output from the **owning**
environment's default local azd state layout. Set `$environment` to that
environment's name first; do not run provision or create a new environment.
Preserve state and stop if it is missing, unreadable, or belongs to a different
environment. Choose an unused output path if the default file already exists.

```powershell
$statePath = (Resolve-Path ".\.azure\$environment\infra\terraform.tfstate").Path
$previousTerraformDataDir = $env:TF_DATA_DIR
try {
    $env:TF_DATA_DIR = (Resolve-Path ".\.azure\$environment\infra\.terraform").Path
    $connectionJson = terraform -chdir=infra output "-state=$statePath" -json foundry_connection
    if ($LASTEXITCODE -ne 0) { throw 'Cannot read the Foundry connection output.' }
} finally {
    $env:TF_DATA_DIR = $previousTerraformDataDir
}
$connection = $connectionJson | ConvertFrom-Json
.\claude-desktop\New-FoundryGatewayProfile.ps1 `
  -Connection $connection -OutputPath '.\foundry-profile.generated.json'
```

To retry Desktop activation for an existing generated profile, first check
whether Desktop already selected it: an unconfirmed launch can still leave
the new profile applied. If the profile was not installed, fully quit Claude
Desktop and run the standalone wrapper without redeploying:

```powershell
.\scripts\Set-FoundryDesktopProfile.ps1 `
  -ProfilePath '.\foundry-profile.generated.json' -ProfileName 'Foundry Gateway'
```

If the profile was generated with a custom helper path, pass the same trusted
absolute helper path explicitly:

```powershell
.\scripts\Set-FoundryDesktopProfile.ps1 `
  -ProfilePath '.\foundry-profile.generated.json' -ProfileName 'Foundry Gateway' `
  -HelperPath 'C:\path\to\helper.cmd'
```

Use only a generated profile and helper you trust. The JSON can reference an
absolute helper executable path.

If you're using `reuse` solely for Desktop and don't want any Terraform
state, use the [read-only or names-only quickstart](../README.md) instead.

## State and cleanup

Keep `.azure`, provider cache, Terraform state/plan files, deployment
configuration containing environment-specific values, and generated profiles
out of source control. Keep the provider lockfile. Treat Terraform state and
azd environment files as sensitive and preserve the owning environment until
cleanup finishes. Don't copy state from a different environment.

Use distinct names across environments. Terraform state locking doesn't
coordinate independent states or portal changes. If a create fails with a
name collision, compare live resources with state before retrying or
destroying: [AzAPI can record a resource during failed-create recovery](https://github.com/Azure/terraform-provider-azapi/blob/v2.14.0/internal/services/azapi_resource.go#L985-L1043).

`azd down` is **not** a cleanup command for somebody else's account. For a
temporary exercise, use a dedicated test resource group **and** account;
never delete a shared group, account, or project. Delete separately owned
add-only test deployments using their owning environment before considering
the test account.

### Teardown of a dedicated `new` environment

The commands below assume the **local** azd state layout and the same
`$environment` and `$subscriptionId` used above. Stop all competing
deployments and coordinate with the subscription administrator first. If
the state is missing, remote, unreadable, or contains unexpected IDs, stop;
never recreate or import state merely to enable cleanup.

1. Read the actual resource IDs from the owning state. State can contain
   sensitive information: the full JSON stays in memory here. The displayed
   IDs are environment-specific; don't publish them or save state in the repo.

   ```powershell
   $statePath = (Resolve-Path ".\.azure\$environment\infra\terraform.tfstate").Path
   $tfvarsPath = (Resolve-Path ".\.azure\$environment\infra\main.tfvars.json").Path
   $dataDir = (Resolve-Path ".\.azure\$environment\infra\.terraform").Path
   $previousTerraformDataDir = $env:TF_DATA_DIR
   try {
       $env:TF_DATA_DIR = $dataDir
       $stateJson = terraform -chdir=infra show -json $statePath
       if ($LASTEXITCODE -ne 0) { throw 'Cannot read the owning state; stop.' }
       $state = $stateJson | ConvertFrom-Json
       $managed = @($state.values.root_module.resources | Where-Object mode -eq 'managed')
       $group = @($managed | Where-Object address -CEQ 'azapi_resource.resource_group[0]')
       $account = @($managed | Where-Object address -CEQ 'azapi_resource.account[0]')
       if ($group.Count -ne 1 -or $account.Count -ne 1) {
           throw 'Expected one owned group and account in state; stop.'
       }
       $groupId = $group[0].values.id
       $accountId = $account[0].values.id
       $resourceGroup = ($groupId -split '/')[-1]
       $accountName = ($accountId -split '/')[-1]
       $managed | Select-Object address, @{ Name = 'id'; Expression = { $_.values.id } }
   } finally {
       $env:TF_DATA_DIR = $previousTerraformDataDir
   }
   ```

2. Independently confirm the IDs are the authorized, dedicated test group and
   account, not resources created by somebody else. State alone does not prove
   ownership after the failed-create race. Compare the state entries with live
   inventory, including **all** projects, deployments, each project's child
   resources, and group resources created outside Terraform. These read-only
   queries are a starting point, not an exhaustive recursive inventory:

   ```powershell
   az resource list --resource-group $resourceGroup --subscription $subscriptionId --output table
   if ($LASTEXITCODE -ne 0) { throw 'Group inventory failed; stop.' }
   az cognitiveservices account deployment list --resource-group $resourceGroup `
     --name $accountName --subscription $subscriptionId --output table
   if ($LASTEXITCODE -ne 0) { throw 'Deployment inventory failed; stop.' }
   az rest --method get --url "$accountId/projects?api-version=2025-06-01" `
     --subscription $subscriptionId --output json
   if ($LASTEXITCODE -ne 0) { throw 'Project inventory failed; stop.' }
   az role assignment list --scope $groupId --subscription $subscriptionId --output json
   if ($LASTEXITCODE -ne 0) { throw 'Group RBAC inventory failed; stop.' }
   az role assignment list --scope $accountId --subscription $subscriptionId --output json
   if ($LASTEXITCODE -ne 0) { throw 'Account RBAC inventory failed; stop.' }
   ```

   Follow any project-list `nextLink` and inspect each project's children and
   role assignments using the portal or appropriate resource-specific read
   APIs, including any continuation pages. Check relevant deployment and other
   child scopes too. A resource-group list or Terraform state alone may omit
   nested resources. Have an administrator review independently granted RBAC;
   this starter neither creates nor removes those assignments. Do not remove
   unrelated or inherited assignments. If you lack access, cannot enumerate
   a descendant or role scope, or find shared/unaccounted-for resources,
   **stop** until an authorized administrator resolves it.

3. Create and inspect a saved destroy plan using this exact environment's
   state, variables and Terraform data directory. The plan is **not** a
   complete list of Azure's cascading deletions: removing a resource group,
   account or project can delete untracked descendants. The saved plan may
   contain sensitive values; keep it in the ignored environment directory.

   ```powershell
   $destroyPlanPath = Join-Path (Split-Path -Parent $statePath) 'reviewed-destroy.tfplan'
   if (Test-Path -LiteralPath $destroyPlanPath) {
       throw 'Destroy plan already exists; inspect it and choose a new plan path.'
   }
   $previousTerraformDataDir = $env:TF_DATA_DIR
   try {
       $env:TF_DATA_DIR = $dataDir
       terraform -chdir=infra plan -destroy "-state=$statePath" `
         "-var-file=$tfvarsPath" "-out=$destroyPlanPath" -input=false
       if ($LASTEXITCODE -ne 0) { throw 'Destroy planning failed; stop and preserve state.' }
       terraform -chdir=infra show $destroyPlanPath
       if ($LASTEXITCODE -ne 0) { throw 'Cannot inspect the saved plan; stop.' }
   } finally {
       $env:TF_DATA_DIR = $previousTerraformDataDir
   }
   ```

   Compare the plan with the independent live inventory. Tear down separately
   owned add-only test deployments first, using their own environment and the
   same ownership review. Never delete an existing/shared account or project.

4. Only after explicit deletion authorization and a complete review, apply
   **that exact saved plan**, with the same state and data directory. Applying
   a saved plan executes it without another confirmation; do not run this
   command until authorized. Do not substitute `azd down`, which makes a
   different plan, or add `-var-file` to the saved-plan apply.

   ```powershell
   $previousTerraformDataDir = $env:TF_DATA_DIR
   try {
       $env:TF_DATA_DIR = $dataDir
       terraform -chdir=infra apply "-state=$statePath" -input=false $destroyPlanPath
       if ($LASTEXITCODE -ne 0) { throw 'Destroy apply failed; stop and preserve state.' }
   } finally {
       $env:TF_DATA_DIR = $previousTerraformDataDir
   }
   ```

   If Terraform reports a stale plan, or apply fails, stop and preserve state.
   Recheck ownership and live inventory, then make and review a new plan before
   any further authorized action. Do not purge soft-deleted resources.

5. Confirm the group is gone and inspect soft-deleted accounts:

   ```powershell
   az group exists --name $resourceGroup --subscription $subscriptionId
   az cognitiveservices account list-deleted --subscription $subscriptionId --output table
   ```

   Also have the administrator check any externally granted assignments and
   residual resources or charges. A soft-deleted account may remain recoverable
   and reserve its name; do not purge it without separate authorization.
   Deleting resources does not revoke accepted Marketplace terms. Keep state
   until ownership and cleanup are confirmed; then handle local artifacts
   under your organization's retention policy.
