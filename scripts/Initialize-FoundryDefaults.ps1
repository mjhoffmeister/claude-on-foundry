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
. "$PSScriptRoot\FoundryDesktop.Selection.ps1"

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

if ($DeploymentSpecPath) {
    $DeploymentSpecPath = [IO.Path]::GetFullPath($DeploymentSpecPath)
}

if (-not $OutputPath) {
    if (-not $EnvironmentName) { throw 'Supply OutputPath or an explicit EnvironmentName.' }
    $OutputPath = Join-Path (Split-Path $PSScriptRoot) ".azure\$EnvironmentName\foundry-defaults.json"
}
if ($Refresh) { $OutputPath = "$OutputPath.proposed.json" }
if (Test-Path -LiteralPath $OutputPath) { throw "Output exists; not overwriting $OutputPath." }

$selectionResult = Get-FoundryDesktopSelection -SubscriptionId $SubscriptionId -TenantId $TenantId `
    -Location $Location -AccountSku $AccountSku -DeploymentSpecPath $DeploymentSpecPath `
    -CapacityPolicy 'legacy-maximum'
foreach ($limitation in @($selectionResult.Limitations | Select-Object -Unique)) { Write-Warning $limitation }
foreach ($check in @($selectionResult.Checks)) {
    if ($check.status -eq 'unknown') {
        Write-Warning "$($check.check): $($check.detail)"
    }
}
if (-not $selectionResult.Selection) {
    throw 'No verified automatic defaults could be established. For a manually verified selection, supply -Location, -AccountSku and -DeploymentSpecPath with JSON keyed by alias; each value must contain model, version, sku, positive integer capacity and upgrade_policy. Check missing capacity bounds, quota and eligibility in the Foundry portal. No Azure values were changed.'
}
if ($selectionResult.Options.selection_source -eq 'explicit') {
    Write-Warning 'Saving the exact explicit user selection, not an automatically calculated maximum. Resolve unknown checks and Marketplace eligibility manually before provisioning.'
}

$solution = $selectionResult.Selection
$document = [ordered]@{ location = $solution.location; account_sku = $solution.account_sku; deployments = $solution.deployments }
Assert-FoundryDeploymentMap (($document.deployments | ConvertTo-Json -Depth 15) | ConvertFrom-Json)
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
