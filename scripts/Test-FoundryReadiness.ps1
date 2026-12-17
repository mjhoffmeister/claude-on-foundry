[CmdletBinding()]
param(
    [string]$EnvironmentName,
    [ValidateSet('reuse', 'add-deployments', 'new')][string]$Mode = 'reuse',
    [string]$SubscriptionId,
    [string]$TenantId,
    [string]$Location,
    [string]$AccountSku,
    [string]$ResourceGroupName,
    [string]$AccountName,
    [string]$ExistingProjectName,
    [string]$ExistingProjectId,
    [string[]]$ExistingDeploymentName = @(),
    [string]$DefaultsPath,
    [switch]$AcceptTerms
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Foundry-Discovery.ps1"

$deployments = [pscustomobject]@{}
$existingAliases = @($ExistingDeploymentName)
if ($EnvironmentName) {
    if ($EnvironmentName -notmatch '^[A-Za-z0-9][A-Za-z0-9_-]*$') { throw 'Invalid EnvironmentName.' }
    $envValues = Get-FoundryEnvironment $EnvironmentName
    $bindings = @{
        Mode = 'FOUNDRY_MODE'
        SubscriptionId = 'AZURE_SUBSCRIPTION_ID'
        TenantId = 'AZURE_TENANT_ID'
        Location = 'AZURE_LOCATION'
        AccountSku = 'FOUNDRY_ACCOUNT_SKU'
        ResourceGroupName = 'AZURE_RESOURCE_GROUP'
        AccountName = 'FOUNDRY_ACCOUNT_NAME'
        ExistingProjectName = 'FOUNDRY_EXISTING_PROJECT_NAME'
        ExistingProjectId = 'FOUNDRY_EXISTING_PROJECT_ID'
    }

    foreach ($key in $bindings.Keys) {
        if ($PSBoundParameters.ContainsKey($key)) { throw "Do not mix -EnvironmentName with -$key; azd environment is the source of truth." }
        if ($envValues.($bindings[$key])) { Set-Variable -Name $key -Value $envValues.($bindings[$key]) }
    }

    if ($PSBoundParameters.ContainsKey('AcceptTerms') -or $DefaultsPath) { throw 'Use azd environment values exclusively with -EnvironmentName.' }
    if ($envValues.FOUNDRY_ACCEPT_TERMS -and $envValues.FOUNDRY_ACCEPT_TERMS -notin @('true', 'false')) { throw 'FOUNDRY_ACCEPT_TERMS must be true or false.' }
    $AcceptTerms = $envValues.FOUNDRY_ACCEPT_TERMS -eq 'true'
    $deployments = ConvertFrom-FoundryBase64 $envValues.FOUNDRY_DEPLOYMENTS_B64

    if ($ExistingDeploymentName.Count) { throw 'Use FOUNDRY_EXISTING_DEPLOYMENTS_B64 with -EnvironmentName.' }
    if ($envValues.FOUNDRY_EXISTING_DEPLOYMENTS_B64) {
        $existingEntries = ConvertFrom-FoundryBase64 $envValues.FOUNDRY_EXISTING_DEPLOYMENTS_B64
        $existingAliases = @($existingEntries | ForEach-Object {
            if (-not $_.name) { throw 'Each existing deployment entry requires a name.' }
            $_.name
        })
    }
} elseif ($DefaultsPath) {
    $defaults = Get-Content -LiteralPath $DefaultsPath -Raw | ConvertFrom-Json
    $deployments = $defaults.deployments
    if (-not $Location) { $Location = $defaults.location }
    if (-not $AccountSku) { $AccountSku = $defaults.account_sku }
}

if ($Mode -notin @('reuse', 'add-deployments', 'new')) { throw 'Invalid FOUNDRY_MODE.' }
Assert-FoundryDeploymentMap $deployments
foreach ($alias in $existingAliases) {
    if ($alias -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$') { throw 'Invalid existing deployment name.' }
}
$requested = @($deployments.PSObject.Properties)
if ($Mode -eq 'reuse' -and $requested.Count) { throw 'Reuse mode cannot request deployment writes.' }
if ($Mode -eq 'new' -and -not $requested.Count) { throw 'New mode requires at least one explicitly resolved deployment.' }
if ($ExistingProjectName -and $ExistingProjectId) { throw 'Supply ExistingProjectName or ExistingProjectId, not both.' }
if ($requested.Count -and -not $AcceptTerms) { throw 'Claude deployment writes require explicit FOUNDRY_ACCEPT_TERMS=true or -AcceptTerms. No terms have been accepted by this check.' }
if ($requested.Count -and $EnvironmentName) {
    if (-not $envValues.CLAUDE_ORGANIZATION_NAME_B64 -or
        -not [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($envValues.CLAUDE_ORGANIZATION_NAME_B64)).Trim() -or
        $envValues.CLAUDE_COUNTRY_CODE -cnotmatch '^[A-Z]{2}$' -or -not $envValues.CLAUDE_INDUSTRY) {
        throw 'Claude writes require actual organization name (UTF-8 base64), uppercase two-letter country code and industry.'
    }
    Assert-FoundryIndustry $envValues.CLAUDE_INDUSTRY
}

Assert-FoundryContext $SubscriptionId $TenantId
$checks = [Collections.Generic.List[object]]::new()
function Add-ReadinessCheck {
    param([string]$Name, [string]$Status, [string]$Detail)
    $checks.Add([pscustomobject]@{ check = $Name; status = $Status; detail = $Detail })
}

Add-ReadinessCheck context verified 'CLI subscription and tenant match the requested enabled subscription.'
$root = "https://management.azure.com/subscriptions/$SubscriptionId"
$provider = Invoke-FoundryJson -Arguments @('rest', '--method', 'get', '--url', "$root/providers/Microsoft.CognitiveServices?api-version=2021-04-01", '--output', 'json', '--only-show-errors')
if ($provider.registrationState -ne 'Registered') { throw 'Microsoft.CognitiveServices is not registered. An administrator must handle registration; this script never registers providers.' }

if ($ExistingProjectId) {
    if ($ExistingProjectId -notmatch '^/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.CognitiveServices/accounts/([^/]+)/projects/([^/]+)$') {
        throw 'ExistingProjectId must be a full Cognitive Services account/project resource ID.'
    }
    $projectSubscription = $Matches[1]
    $projectGroup = $Matches[2]
    $projectAccount = $Matches[3]
    $projectName = $Matches[4]
    if ($projectSubscription -ne $SubscriptionId -or ($ResourceGroupName -and $ResourceGroupName -ne $projectGroup) -or
        ($AccountName -and $AccountName -ne $projectAccount) -or ($ExistingProjectName -and $ExistingProjectName -ne $projectName)) { throw 'Existing project conflicts with selected subscription/account/project.' }
    $ResourceGroupName = $projectGroup
    $AccountName = $projectAccount
    $ExistingProjectName = $projectName
}

foreach ($value in @($ResourceGroupName, $AccountName)) {
    if ($value -and $value -notmatch '^[A-Za-z0-9_.()-]+$') { throw 'Invalid account or resource group name.' }
}
if ($ExistingProjectName -and $ExistingProjectName -notmatch '^[A-Za-z0-9_.-]+$') { throw 'Invalid existing project name.' }
if ($Mode -eq 'new' -and ($ExistingProjectName -or $ExistingProjectId)) { throw 'An existing project cannot be attached to a new account.' }
if ($Mode -eq 'new' -and $EnvironmentName) {
    # Match Terraform's generated name so readiness checks the actual intended resources.
    $workload = if ($envValues.FOUNDRY_WORKLOAD) { $envValues.FOUNDRY_WORKLOAD } else { 'claude' }
    $instance = if ($envValues.FOUNDRY_INSTANCE) { $envValues.FOUNDRY_INSTANCE } else { '01' }
    $stem = "$workload-$EnvironmentName-$Location-$instance".ToLowerInvariant()
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $hashInput = [Text.Encoding]::UTF8.GetBytes("$SubscriptionId/$EnvironmentName".ToLowerInvariant())
        $hash = ([BitConverter]::ToString($sha.ComputeHash($hashInput))).Replace('-', '').Substring(0, 8).ToLowerInvariant()
    } finally { $sha.Dispose() }
    if (-not $ResourceGroupName) { $ResourceGroupName = "rg-$stem" }
    if (-not $AccountName) { $AccountName = "aif-$stem-$hash" }
}

$accountId = "$root/resourceGroups/$ResourceGroupName/providers/Microsoft.CognitiveServices/accounts/$AccountName"
$stateResources = @()
if ($Mode -eq 'new' -or $requested.Count) {
    $stateResources = @(Get-FoundryLocalStateResources $EnvironmentName (Split-Path $PSScriptRoot))
}

$existingDeployments = @()
if ($Mode -ne 'new') {
    if (-not $ResourceGroupName -or -not $AccountName) { throw 'Existing account readiness requires ResourceGroupName and AccountName.' }
    $account = Invoke-FoundryJson -Arguments @('rest', '--method', 'get', '--url', "$accountId`?api-version=2025-06-01", '--output', 'json', '--only-show-errors')
    if ($account.kind -ne 'AIServices') { throw 'The selected account must be AIServices.' }
    if (($Location -and $Location -ne $account.location) -or ($AccountSku -and $AccountSku -ne $account.sku.name)) { throw 'Resolved location/account SKU conflicts with the existing account.' }
    $Location = $account.location
    $AccountSku = $account.sku.name
    Add-ReadinessCheck account verified 'Existing AIServices account read; no account properties changed.'
    if ($ExistingProjectName) {
        $project = Invoke-FoundryJson -Arguments @('rest', '--method', 'get', '--url', "$accountId/projects/$ExistingProjectName`?api-version=2025-06-01", '--output', 'json', '--only-show-errors')
        if ($project.id.TrimEnd('/') -ne "$accountId/projects/$ExistingProjectName") { throw 'Unexpected project parentage returned by Azure.' }
        Add-ReadinessCheck project verified 'Selected existing project belongs to the account.'
    }
    if ($requested.Count -or $existingAliases.Count) { $existingDeployments = @(Get-FoundryArmList "$accountId/deployments?api-version=2025-06-01") }
    foreach ($alias in $existingAliases) {
        if (-not @($existingDeployments | Where-Object { $_.name -eq $alias -or $_.id -eq "$accountId/deployments/$alias" }).Count) {
            throw "Existing deployment '$alias' is not present in the selected account."
        }
        Add-ReadinessCheck "existing-deployment/$alias" verified 'Existing deployment name found; inference authorization is not established by this management read.'
    }
} else {
    if (-not $Location -or -not $AccountSku) { throw 'New mode requires resolved location and account SKU.' }
    if ($AccountName -notmatch '^[A-Za-z0-9][A-Za-z0-9-]{0,62}[A-Za-z0-9]$') { throw 'Resolved account/custom-subdomain name must be 2-64 alphanumeric/hyphen characters.' }
    if (-not $ResourceGroupName -or $ResourceGroupName.Length -gt 90 -or $ResourceGroupName -notmatch '^[A-Za-z0-9_.()-]+$' -or $ResourceGroupName.EndsWith('.')) { throw 'Resolved resource group name is invalid or longer than 90 characters.' }
    $projectName = if ($EnvironmentName -and $envValues.FOUNDRY_PROJECT_NAME) { $envValues.FOUNDRY_PROJECT_NAME } elseif ($EnvironmentName) { "proj-$stem" } else { $null }
    if ($projectName -and ($projectName.Length -lt 2 -or $projectName.Length -gt 64 -or $projectName -notmatch '^[A-Za-z0-9][A-Za-z0-9_.-]*$')) { throw 'Resolved new project name is invalid or longer than 64 characters.' }

    $groups = @(Get-FoundryArmList "$root/resourcegroups?api-version=2022-09-01")
    $existingGroup = @($groups | Where-Object { $_.name -eq $ResourceGroupName })
    if ($existingGroup.Count -and -not (Test-FoundryStateOwnership $stateResources 'azapi_resource.resource_group[0]' "$root/resourceGroups/$ResourceGroupName")) {
        throw 'New resource-group name collides with a group not owned by this exact environment.'
    }

    $accounts = @(Get-FoundryArmList "$root/providers/Microsoft.CognitiveServices/accounts?api-version=2025-06-01")
    $existingAccount = @($accounts | Where-Object { $_.id -eq $accountId })
    if ($existingAccount.Count) {
        if (-not (Test-FoundryStateOwnership $stateResources 'azapi_resource.account[0]' $accountId)) {
            throw 'Requested new account collides with an account not owned by this exact environment.'
        }

        if ($existingAccount[0].kind -ne 'AIServices' -or $existingAccount[0].location -ne $Location -or
            $existingAccount[0].sku.name -ne $AccountSku -or $existingAccount[0].properties.customSubDomainName -ne $AccountName) {
            throw 'Owned account metadata conflicts with the resolved new-account configuration.'
        }

        if ($projectName) {
            $projects = @(Get-FoundryArmList "$accountId/projects?api-version=2025-06-01")
            $existingProject = @($projects | Where-Object { $_.name -eq $projectName -or $_.id -eq "$accountId/projects/$projectName" })
            if ($existingProject.Count -and -not (Test-FoundryStateOwnership $stateResources 'azapi_resource.project[0]' "$accountId/projects/$projectName")) {
                throw 'New project name collides with a project not owned by this exact environment.'
            }
        }

        $existingDeployments = @(Get-FoundryArmList "$accountId/deployments?api-version=2025-06-01")
        Add-ReadinessCheck names verified 'Existing account is owned by this exact environment; custom subdomain already belongs to it.'
    } else {
        try {
            $domain = Test-FoundryDomainAvailability $SubscriptionId $AccountName
        } catch {
            $domain = $null
            Add-ReadinessCheck names unknown "$($_.Exception.Message) Check exact custom subdomain availability in Azure."
        }

        if ($domain) {
            if ($domain.isSubdomainAvailable -eq $false) {
                throw "Custom-subdomain collision: $($domain.reason)"
            }
            if ($domain.isSubdomainAvailable -eq $true) {
                Add-ReadinessCheck names verified 'Global custom subdomain is currently available; no name is reserved.'
            } else {
                Add-ReadinessCheck names unknown 'Availability query did not establish global custom-subdomain availability.'
            }
        }
    }
}

$managedCapacity = @{}
foreach ($deployment in $requested) {
    $deploymentId = "$accountId/deployments/$($deployment.Name)"
    $isOwned = Test-FoundryDeploymentOwnership $stateResources $deployment.Name $deploymentId
    $collision = @($existingDeployments | Where-Object {
        $_.name -eq $deployment.Name -or [string]::Equals($_.id, $deploymentId, [StringComparison]::OrdinalIgnoreCase)
    })

    if ($collision.Count) {
        if ($collision.Count -ne 1 -or -not $isOwned -or
            -not [string]::Equals($collision[0].id, $deploymentId, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Deployment collision for $($deployment.Name); exact ownership in the selected azd environment state is not established. No adoption/update is permitted."
        }

        if ($collision[0].properties.model.name -eq $deployment.Value.model -and
            $collision[0].properties.model.version -eq $deployment.Value.version -and
            $collision[0].sku.name -eq $deployment.Value.sku) {
            $managedCapacity[$deployment.Name] = [long]$collision[0].sku.capacity
        }
    }
}

if ($requested.Count) {
    $catalog = @()
    $usages = @()
    $catalogAvailable = $false
    $usagesAvailable = $false
    try {
        $catalog = @(Get-FoundryCatalog $SubscriptionId $Location)
        $catalogAvailable = $true
    } catch {
        Add-ReadinessCheck catalog unknown "$($_.Exception.Message) Verify exact model/version/SKU availability manually in Foundry."
    }

    try {
        $usages = @(Get-FoundryUsages $SubscriptionId $Location)
        $usagesAvailable = $true
    } catch {
        Add-ReadinessCheck quota unknown "$($_.Exception.Message) Check remaining subscription quota in Foundry."
    }

    # Current usage already includes managed deployments; the helper counts only positive increases.
    $explicitChecks = @(Get-FoundryExplicitChecks -Deployments $deployments -Catalog $catalog -Usages $usages `
        -CatalogAvailable $catalogAvailable -UsagesAvailable $usagesAvailable -AccountSku $AccountSku `
        -Location $Location -ManagedCapacity $managedCapacity)
    foreach ($check in $explicitChecks) {
        Add-ReadinessCheck $check.check $check.status $check.detail
    }
    Add-ReadinessCheck marketplace unknown 'Catalog visibility is not Marketplace eligibility or accepted terms. Review subscription billing eligibility, offer availability and agreements in the Foundry portal; this script never accepts terms or requests quota.'
}
[pscustomobject]@{ mode = $Mode; location = $Location; checks = @($checks.ToArray()); azure_writes = $false } | ConvertTo-Json -Depth 10
if (@($checks | Where-Object status -eq 'unknown').Count) { Write-Warning 'Readiness has unknown checks, not a fully verified pass. Resolve the listed manual checks before provisioning.' }
