$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Foundry-Discovery.ps1"

function Test-FoundryCompleteExplicitSelection {
    param([string]$Location, [string]$AccountSku, $Deployments)

    if (-not $Location -or -not $AccountSku) { return $false }
    foreach ($property in @($Deployments.PSObject.Properties)) {
        $deployment = $property.Value
        foreach ($field in @('model', 'version', 'sku', 'capacity', 'upgrade_policy')) {
            if ($null -eq $deployment.$field -or [string]::IsNullOrWhiteSpace([string]$deployment.$field)) { return $false }
        }
    }
    $true
}

function Get-FoundryRegionOptions {
    param(
        [string]$Region,
        [AllowEmptyCollection()][object[]]$Catalog,
        [bool]$CatalogAvailable,
        [AllowEmptyCollection()][object[]]$Usages,
        [bool]$UsagesAvailable,
        $Specs
    )

    $requested = @(
        foreach ($property in @($Specs.PSObject.Properties | Sort-Object Name)) {
            $deployment = $property.Value
            $missing = @(
                foreach ($field in @('model', 'version', 'sku', 'capacity', 'upgrade_policy')) {
                    if ($null -eq $deployment.$field -or [string]::IsNullOrWhiteSpace([string]$deployment.$field)) { $field }
                }
            )
            [pscustomobject]@{
                alias = $property.Name
                complete = (-not $missing.Count)
                missing_fields = @($missing)
                requested = [pscustomobject]@{
                    model = $deployment.model
                    version = $deployment.version
                    sku = $deployment.sku
                    capacity = $deployment.capacity
                    upgrade_policy = $deployment.upgrade_policy
                }
            }
        }
    )

    $models = @()
    if ($CatalogAvailable) {
        $now = [datetime]::UtcNow
        $models = @(
            foreach ($entry in @($Catalog | Sort-Object skuName, @{ Expression = { $_.model.name } }, @{ Expression = { $_.model.version } })) {
                [pscustomobject]@{
                    account_sku = $entry.skuName
                    model = $entry.model.name
                    version = $entry.model.version
                    lifecycle_status = $entry.model.lifecycleStatus
                    default_version = ($entry.model.isDefaultVersion -eq $true)
                    deployment_skus = @(
                        foreach ($sku in @($entry.model.skus | Sort-Object name)) {
                            if ($sku.name -and (-not $sku.deprecationDate -or [datetime]$sku.deprecationDate -gt $now)) { $sku.name }
                        }
                    )
                }
            }
        )
    }

    $quotaPools = @()
    if ($UsagesAvailable) {
        $quotaPools = @(
            foreach ($usage in @($Usages | Sort-Object { $_.name.value })) {
                if (-not $usage.name.value) { continue }
                $remaining = $null
                $poolStatus = 'unknown'
                if ($usage.status -eq 'Blocked') {
                    $poolStatus = 'blocked'
                } elseif ($usage.unit -eq 'Count' -and $null -ne $usage.limit -and $null -ne $usage.currentValue -and $usage.status -ne 'Unknown') {
                    $poolStatus = 'known'
                    $remaining = [long][math]::Floor($usage.limit - $usage.currentValue)
                }
                [pscustomobject]@{
                    pool = $usage.name.value
                    status = $poolStatus
                    remaining = $remaining
                    limit = $usage.limit
                    current = $usage.currentValue
                    unit = $usage.unit
                }
            }
        )
    }

    [pscustomobject]@{
        location = $Region
        catalog_status = if ($CatalogAvailable) { 'available' } else { 'unknown' }
        quota_status = if ($UsagesAvailable) { 'available' } else { 'unknown' }
        account_skus = @($models | Select-Object -ExpandProperty account_sku -Unique | Sort-Object)
        models = @($models)
        quota_pools = @($quotaPools)
        requested_deployments = @($requested)
    }
}

function Get-FoundryDesktopSelection {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$SubscriptionId,
        [Parameter(Mandatory = $true)][string]$TenantId,
        [string]$Location,
        [string]$AccountSku,
        [string]$DeploymentSpecPath,
        $DeploymentSpec,
        [ValidateSet('guided-minimum', 'legacy-maximum')][string]$CapacityPolicy = 'guided-minimum'
    )

    if ($DeploymentSpecPath -and $DeploymentSpec) {
        throw 'Specify either DeploymentSpecPath or DeploymentSpec, not both.'
    }

    $useModelAlias = $true
    if ($DeploymentSpecPath -or $DeploymentSpec) { $useModelAlias = $false }
    $specs = if ($DeploymentSpecPath) {
        if (-not [IO.Path]::IsPathRooted($DeploymentSpecPath)) { throw 'DeploymentSpecPath must be an absolute path.' }
        Get-Content -LiteralPath $DeploymentSpecPath -Raw | ConvertFrom-Json
    } elseif ($DeploymentSpec) {
        $DeploymentSpec
    } else {
        [pscustomobject]@{ sonnet = [pscustomobject]@{} }
    }
    Assert-FoundryDeploymentMap $specs -AllowAutomatic
    if (-not @($specs.PSObject.Properties).Count) { throw 'Select at least one deployment.' }

    Assert-FoundryContext $SubscriptionId $TenantId
    $regions = if ($Location) {
        @($Location)
    } else {
        @(Get-FoundryArmList "https://management.azure.com/subscriptions/$SubscriptionId/locations?api-version=2022-12-01" |
            Sort-Object name | ForEach-Object { $_.name })
    }

    $solutions = @()
    $regionEvidence = @{}
    $limitations = [Collections.Generic.List[string]]::new()
    $optionsByRegion = [Collections.Generic.List[object]]::new()
    foreach ($region in $regions) {
        $catalog = @()
        $usages = @()
        $catalogAvailable = $false
        $usagesAvailable = $false
        try {
            $catalog = @(Get-FoundryCatalog $SubscriptionId $region)
            $catalogAvailable = $true
        } catch {
            $limitations.Add("${region} catalog: $($_.Exception.Message)")
        }
        try {
            $usages = @(Get-FoundryUsages $SubscriptionId $region)
            $usagesAvailable = $true
        } catch {
            $limitations.Add("${region} quota: $($_.Exception.Message)")
        }

        $regionEvidence[$region] = [pscustomobject]@{
            catalog = $catalog
            usages = $usages
            catalog_available = $catalogAvailable
            usages_available = $usagesAvailable
        }
        $optionsByRegion.Add((Get-FoundryRegionOptions -Region $region -Catalog $catalog `
                -CatalogAvailable $catalogAvailable -Usages $usages -UsagesAvailable $usagesAvailable -Specs $specs))

        if (-not $catalogAvailable -or -not $usagesAvailable -or -not $catalog.Count) { continue }
        try {
            $solutions += Resolve-FoundryRegionDefaults -Specs $specs -Catalog $catalog -Usages $usages -Location $region `
                -AccountSku $AccountSku -UseModelAlias:$useModelAlias -UseMinimumCapacity:($CapacityPolicy -eq 'guided-minimum')
        } catch {
            $limitations.Add("${region}: $($_.Exception.Message)")
        }
    }

    $checks = [Collections.Generic.List[object]]::new()
    $selection = $null
    $selectionSource = 'none'
    if ($solutions.Count) {
        $selected = @($solutions | Sort-Object recommendation, quota_class,
            @{ Expression = { $_.capacity_rank }; Descending = $true }, location, tie_break)[0]
        $selection = [pscustomobject]@{
            location = $selected.location
            account_sku = $selected.account_sku
            deployments = (($selected.deployments | ConvertTo-Json -Depth 20) | ConvertFrom-Json)
        }
        Assert-FoundryDeploymentMap $selection.deployments
        $selectionSource = 'automatic'

        $evidence = $regionEvidence[$selection.location]
        foreach ($check in @(Get-FoundryExplicitChecks -Deployments $selection.deployments -Catalog $evidence.catalog `
                -Usages $evidence.usages -CatalogAvailable $evidence.catalog_available `
                -UsagesAvailable $evidence.usages_available -AccountSku $selection.account_sku -Location $selection.location)) {
            $checks.Add($check)
        }
    } else {
        $completeExplicit = Test-FoundryCompleteExplicitSelection -Location $Location -AccountSku $AccountSku -Deployments $specs
        if (-not $completeExplicit) {
            $checks.Add([pscustomobject]@{
                    check = 'selection/explicit'
                    status = 'unknown'
                    detail = 'Automatic selection is not verified. Supply Location, AccountSku and complete deployment fields (model, version, sku, capacity, upgrade_policy) for each alias.'
                })
        } else {
            $selectionSource = 'explicit'
            $explicitEvidence = if ($regionEvidence.ContainsKey($Location)) {
                $regionEvidence[$Location]
            } else {
                [pscustomobject]@{
                    catalog = @()
                    usages = @()
                    catalog_available = $false
                    usages_available = $false
                }
            }
            foreach ($check in @(Get-FoundryExplicitChecks -Deployments $specs -Catalog $explicitEvidence.catalog `
                    -Usages $explicitEvidence.usages -CatalogAvailable $explicitEvidence.catalog_available `
                    -UsagesAvailable $explicitEvidence.usages_available -AccountSku $AccountSku -Location $Location)) {
                $checks.Add($check)
            }
            $selection = [pscustomobject]@{
                location = $Location
                account_sku = $AccountSku
                deployments = (($specs | ConvertTo-Json -Depth 20) | ConvertFrom-Json)
            }
        }
    }

    [pscustomobject]@{
        Selection = $selection
        Options = [pscustomobject]@{
            requested = [pscustomobject]@{
                location = $Location
                account_sku = $AccountSku
                deployments = (($specs | ConvertTo-Json -Depth 20) | ConvertFrom-Json)
            }
            selection_source = $selectionSource
            capacity_policy = $CapacityPolicy
            supported_upgrade_policies = @('NoAutoUpgrade', 'OnceNewDefaultVersionAvailable', 'OnceCurrentVersionExpired')
            regions = @($optionsByRegion.ToArray())
        }
        Checks = @($checks.ToArray())
        Limitations = @($limitations | Select-Object -Unique)
    }
}
