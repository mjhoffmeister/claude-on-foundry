[CmdletBinding()]
param(
    [string]$SubscriptionId,
    [string]$TenantId,
    [string]$EnvironmentName,
    [string]$Location,
    [string]$AccountSku,
    [string]$DeploymentSpecPath,
    [string]$OutputPath,
    [switch]$Refresh
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Foundry-Discovery.ps1"

if ($EnvironmentName) {
    if ($EnvironmentName -notmatch '^[A-Za-z0-9][A-Za-z0-9_-]*$') { throw 'Invalid EnvironmentName.' }
    $envValues = Get-FoundryEnvironment $EnvironmentName
    if (-not $envValues.FOUNDRY_MODE -or $envValues.FOUNDRY_MODE -eq 'reuse') {
        Write-Output 'Reuse mode does not initialize deployment defaults or invoke Azure discovery.'
        return
    }
    if ($envValues.FOUNDRY_MODE -notin @('new', 'add-deployments')) {
        throw 'FOUNDRY_MODE must be reuse, add-deployments, or new.'
    }
    if (-not $envValues.AZURE_SUBSCRIPTION_ID -or -not $envValues.AZURE_TENANT_ID) {
        throw 'The selected azd environment must specify AZURE_SUBSCRIPTION_ID and AZURE_TENANT_ID before initialization.'
    }
    if (($SubscriptionId -and $SubscriptionId -ne $envValues.AZURE_SUBSCRIPTION_ID) -or
        ($TenantId -and $TenantId -ne $envValues.AZURE_TENANT_ID)) {
        throw 'SubscriptionId and TenantId must match the selected azd environment; no environment values were changed.'
    }
    if (-not $SubscriptionId) { $SubscriptionId = $envValues.AZURE_SUBSCRIPTION_ID }
    if (-not $TenantId) { $TenantId = $envValues.AZURE_TENANT_ID }
    if (-not $Location) { $Location = $envValues.AZURE_LOCATION }
    if (-not $AccountSku) { $AccountSku = $envValues.FOUNDRY_ACCOUNT_SKU }
    if (-not $Refresh -and $envValues.FOUNDRY_DEPLOYMENTS_B64) {
        $existing = ConvertFrom-FoundryBase64 $envValues.FOUNDRY_DEPLOYMENTS_B64
        Assert-FoundryDeploymentMap $existing
        if (@($existing.PSObject.Properties).Count) {
            Write-Output 'Defaults already initialized; no values changed. Use -Refresh to write a review-only proposal.'
            return
        }
    }
}

Assert-FoundryContext $SubscriptionId $TenantId
if ($EnvironmentName -and $envValues.FOUNDRY_MODE -eq 'add-deployments') {
    if ($envValues.FOUNDRY_EXISTING_PROJECT_NAME -and $envValues.FOUNDRY_EXISTING_PROJECT_ID) {
        throw 'Select the existing project by name or ID, not both.'
    }
    $accountId = Get-FoundryExistingAccountId -SubscriptionId $SubscriptionId `
        -ResourceGroupName $envValues.AZURE_RESOURCE_GROUP -AccountName $envValues.FOUNDRY_ACCOUNT_NAME `
        -ProjectId $envValues.FOUNDRY_EXISTING_PROJECT_ID
    $account = Invoke-FoundryJson -Arguments @(
        'rest', '--method', 'get', '--url', "https://management.azure.com$accountId`?api-version=2025-06-01",
        '--output', 'json', '--only-show-errors'
    )
    if ($account.kind -ne 'AIServices' -or -not $account.location -or -not $account.sku.name) {
        throw 'Existing account must expose an AIServices kind, location and account SKU.'
    }
    if (($Location -and $Location -ne $account.location) -or ($AccountSku -and $AccountSku -ne $account.sku.name)) {
        throw 'The requested location or account SKU conflicts with the selected existing account; it will not be changed.'
    }
    $Location = $account.location
    $AccountSku = $account.sku.name
}

if (-not $OutputPath) {
    if (-not $EnvironmentName) { throw 'Supply OutputPath or an explicit EnvironmentName.' }
    $OutputPath = Join-Path (Split-Path $PSScriptRoot) ".azure\$EnvironmentName\foundry-defaults.json"
}
if ($Refresh) { $OutputPath = "$OutputPath.proposed.json" }
if (Test-Path -LiteralPath $OutputPath) { throw "Output exists; not overwriting $OutputPath." }

$specs = if ($DeploymentSpecPath) {
    Get-Content -LiteralPath $DeploymentSpecPath -Raw | ConvertFrom-Json
} else { [pscustomobject]@{ sonnet = [pscustomobject]@{} } }
Assert-FoundryDeploymentMap $specs -AllowAutomatic
if (-not @($specs.PSObject.Properties).Count) { throw 'Select at least one deployment.' }

$regions = if ($Location) { @($Location) } else {
    @(Get-FoundryArmList "https://management.azure.com/subscriptions/$SubscriptionId/locations?api-version=2022-12-01" |
        Sort-Object name | ForEach-Object { $_.name })
}

$solutions = @()
$limitations = @()
$explicitCatalog = @()
$explicitUsages = @()
$explicitCatalogAvailable = $false
$explicitUsagesAvailable = $false
foreach ($region in $regions) {
    $catalog = @()
    $usages = @()
    $catalogAvailable = $false
    $usagesAvailable = $false
    try {
        $catalog = @(Get-FoundryCatalog $SubscriptionId $region)
        $catalogAvailable = $true
    } catch {
        $limitations += "${region} catalog: $($_.Exception.Message)"
    }
    try {
        $usages = @(Get-FoundryUsages $SubscriptionId $region)
        $usagesAvailable = $true
    } catch {
        $limitations += "${region} quota: $($_.Exception.Message)"
    }

    if ($Location -and $region -eq $Location) {
        $explicitCatalog = $catalog
        $explicitUsages = $usages
        $explicitCatalogAvailable = $catalogAvailable
        $explicitUsagesAvailable = $usagesAvailable
    }
    if (-not $catalogAvailable -or -not $usagesAvailable -or -not $catalog.Count) { continue }

    try {
        $solutions += Resolve-FoundryRegionDefaults -Specs $specs -Catalog $catalog -Usages $usages `
            -Location $region -AccountSku $AccountSku -UseModelAlias:(-not $DeploymentSpecPath)
    } catch {
        $limitations += "${region}: $($_.Exception.Message)"
    }
}

foreach ($limitation in ($limitations | Select-Object -Unique)) { Write-Warning $limitation }
if (-not $solutions.Count) {
    $completeExplicit = $Location -and $AccountSku -and $DeploymentSpecPath
    if ($completeExplicit) {
        foreach ($property in $specs.PSObject.Properties) {
            $spec = $property.Value
            if (-not $spec.model -or -not $spec.version -or -not $spec.sku -or
                $null -eq $spec.capacity -or -not $spec.upgrade_policy) {
                $completeExplicit = $false
            }
        }
    }
    if (-not $completeExplicit) {
        throw 'No verified automatic defaults could be established. For a manually verified selection, supply -Location, -AccountSku and -DeploymentSpecPath with JSON keyed by alias; each value must contain model, version, sku, positive integer capacity and upgrade_policy. Check missing capacity bounds, quota and eligibility in the Foundry portal. No Azure values were changed.'
    }

    $explicitChecks = @(Get-FoundryExplicitChecks -Deployments $specs -Catalog $explicitCatalog `
        -Usages $explicitUsages -CatalogAvailable $explicitCatalogAvailable -UsagesAvailable $explicitUsagesAvailable `
        -AccountSku $AccountSku -Location $Location)
    foreach ($check in $explicitChecks) {
        if ($check.status -eq 'unknown') {
            Write-Warning "$($check.check): $($check.detail)"
        }
    }
    Write-Warning 'Saving the exact explicit user selection, not an automatically calculated maximum. Resolve unknown checks and Marketplace eligibility manually before provisioning.'
    $solutions = @([pscustomobject]@{ location = $Location; account_sku = $AccountSku; deployments = $specs })
}
# Quota classes are not numerically comparable. Break ties between equally
# recommended solutions in the same class by capacity, then by region.
$solution = @($solutions | Sort-Object recommendation, quota_class,
    @{ Expression = { $_.capacity_rank }; Descending = $true }, location, tie_break)[0]
$document = [ordered]@{ location = $solution.location; account_sku = $solution.account_sku; deployments = $solution.deployments }
Assert-FoundryDeploymentMap (($solution.deployments | ConvertTo-Json -Depth 15) | ConvertFrom-Json)
$parent = Split-Path ([IO.Path]::GetFullPath($OutputPath))
[IO.Directory]::CreateDirectory($parent) | Out-Null
$json = $document | ConvertTo-Json -Depth 20
$stream = [IO.File]::Open([IO.Path]::GetFullPath($OutputPath), [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
try {
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes($json)
    $stream.Write($bytes, 0, $bytes.Length)
} finally { $stream.Dispose() }

if ($EnvironmentName -and -not $Refresh) {
    $map = $solution.deployments | ConvertTo-Json -Depth 15 -Compress
    $values = [ordered]@{
        AZURE_LOCATION = $solution.location; FOUNDRY_ACCOUNT_SKU = $solution.account_sku
        FOUNDRY_DEPLOYMENTS_B64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($map))
    }
    foreach ($key in $values.Keys) {
        & azd env set $key $values[$key] --environment $EnvironmentName
        if ($LASTEXITCODE -ne 0) { throw "azd env set $key failed. Local JSON is saved; inspect the environment for a partial update before retrying." }
    }
}
Write-Output $json
Write-Warning 'Catalog/quota is a point-in-time management-plane observation, not reserved capacity or Marketplace eligibility. Refresh writes proposals only; it never resizes managed deployments.'
