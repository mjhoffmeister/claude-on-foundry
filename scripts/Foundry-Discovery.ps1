# Read-only ARM sources:
# https://learn.microsoft.com/rest/api/aiservices/accountmanagement/models/list
# https://learn.microsoft.com/rest/api/aiservices/accountmanagement/usages/list
function Invoke-FoundryJson {
    param([string]$Command = 'az', [string[]]$Arguments)

    if ($Command -eq 'az' -and $Arguments[0] -eq 'rest') {
        $urlIndex = [array]::IndexOf($Arguments, '--url')
        $url = if ($urlIndex -ge 0) { $Arguments[$urlIndex + 1] }
        if ($url -notmatch '^https://management\.azure\.com/subscriptions/([0-9a-fA-F-]{36})/' -or
            $url -match '[\x00-\x20"]') {
            throw 'Read-only ARM calls require an explicit subscription-scoped management.azure.com URL.'
        }
        $subscriptionId = $Matches[1]
        if ('--subscription' -notin $Arguments) {
            $Arguments += @('--subscription', $subscriptionId)
        }

        # Windows az.cmd parses another command line; keep ARM query separators inside one argument.
        if ((Get-Command $Command -CommandType Application).Source -match '\.(cmd|bat)$') {
            $Arguments[$urlIndex + 1] = '"' + $url + '"'
        }
    }

    $output = @(& $Command @Arguments 2>&1)
    if ($LASTEXITCODE -ne 0) { throw "$Command failed (exit $LASTEXITCODE): $($output -join [Environment]::NewLine)" }
    try { ($output -join [Environment]::NewLine) | ConvertFrom-Json }
    catch { throw "$Command did not return valid JSON: $($_.Exception.Message)" }
}

function Get-FoundryArmList {
    param([string]$Url, [switch]$RestrictToResourcePath)
    $seen = @{}
    $scopeUri = $null
    do {
        if ($Url -notmatch '^https://management\.azure\.com/' -or $seen.ContainsKey($Url)) {
            throw 'Unexpected ARM pagination URL.'
        }
        if ($RestrictToResourcePath) {
            $currentUri = $null
            if (-not [uri]::TryCreate($Url, [uriKind]::Absolute, [ref]$currentUri) -or
                $currentUri.Scheme -ne 'https' -or
                -not [string]::Equals($currentUri.Host, 'management.azure.com', [StringComparison]::OrdinalIgnoreCase)) {
                throw 'Unexpected ARM pagination URL.'
            }
            if (-not $scopeUri) {
                $scopeUri = $currentUri
            } elseif (-not [string]::Equals($currentUri.AbsolutePath, $scopeUri.AbsolutePath, [StringComparison]::Ordinal) -or
                    -not [string]::Equals($currentUri.Authority, $scopeUri.Authority, [StringComparison]::OrdinalIgnoreCase)) {
                throw 'Unexpected ARM pagination URL.'
            }
        }
        $seen[$Url] = $true
        $page = Invoke-FoundryJson -Arguments @('rest', '--method', 'get', '--url', $Url, '--output', 'json', '--only-show-errors')
        if ($null -eq $page.value) { throw 'ARM list response is missing value.' }
        $page.value
        $Url = $page.nextLink
    } while ($Url)
}

function Assert-FoundryContext {
    param([string]$SubscriptionId, [string]$TenantId)
    foreach ($id in @($SubscriptionId, $TenantId)) {
        $parsed = [guid]::Empty
        if (-not [guid]::TryParse($id, [ref]$parsed)) { throw 'SubscriptionId and TenantId must be explicit GUIDs.' }
    }
    $account = Invoke-FoundryJson -Arguments @('account', 'show', '--subscription', $SubscriptionId, '--output', 'json', '--only-show-errors')
    if ($account.id -ne $SubscriptionId -or $account.tenantId -ne $TenantId -or $account.state -ne 'Enabled') {
        throw 'Azure CLI target does not match the enabled subscription and tenant requested. Sign in manually with the approved method.'
    }
}

function Get-FoundryEnvironment {
    param([string]$EnvironmentName)
    if ([string]::IsNullOrWhiteSpace($EnvironmentName)) { throw 'An explicit azd EnvironmentName is required.' }
    $values = Invoke-FoundryJson -Command azd -Arguments @('env', 'get-values', '--environment', $EnvironmentName, '--output', 'json')
    if ($values.AZURE_ENV_NAME -and $values.AZURE_ENV_NAME -ne $EnvironmentName) { throw 'azd returned a conflicting environment name.' }
    $values
}

function Assert-FoundryIndustry {
    param([string]$Industry)
    $supported = @('technology', 'finance', 'healthcare', 'education', 'retail', 'manufacturing', 'government', 'media', 'other')
    if ($Industry -cnotin $supported) {
        throw "CLAUDE_INDUSTRY must be one of the supported lowercase values: $($supported -join ', ')."
    }
}

function ConvertFrom-FoundryBase64 {
    param([string]$Value)
    if (-not $Value) { return [pscustomobject]@{} }
    try { [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Value)) | ConvertFrom-Json }
    catch { throw "Invalid base64 JSON deployment configuration: $($_.Exception.Message)" }
}

function Assert-FoundryDeploymentMap {
    param($Deployments, [switch]$AllowAutomatic)
    if ($null -eq $Deployments -or $Deployments -is [array] -or $Deployments -is [string] -or $Deployments -is [ValueType]) {
        throw 'Deployments must be a JSON object keyed by alias.'
    }
    foreach ($property in $Deployments.PSObject.Properties) {
        if ($property.Name -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$') { throw "Invalid deployment alias: $($property.Name)" }
        $d = $property.Value
        foreach ($field in @('model', 'version', 'sku')) {
            if (-not $AllowAutomatic -and [string]::IsNullOrWhiteSpace($d.$field)) { throw "$($property.Name): $field is required." }
        }
        if ($d.capacity -ne $null) {
            if ($d.capacity -is [string] -or $d.capacity -is [bool] -or $d.capacity -le 0 -or $d.capacity -ne [math]::Floor($d.capacity) -or $d.capacity -gt [int]::MaxValue) {
                throw "$($property.Name): capacity must be a positive JSON integer."
            }
        } elseif (-not $AllowAutomatic) { throw "$($property.Name): capacity is required." }
        if ($d.upgrade_policy -and $d.upgrade_policy -notin @('NoAutoUpgrade', 'OnceNewDefaultVersionAvailable', 'OnceCurrentVersionExpired')) {
            throw "$($property.Name): invalid upgrade_policy."
        }
        if (-not $AllowAutomatic -and -not $d.upgrade_policy) { throw "$($property.Name): upgrade_policy is required." }
    }
}

function Get-FoundryCatalog {
    param([string]$SubscriptionId, [string]$Location)
    if ($Location -notmatch '^[a-z0-9]+$') { throw 'Location must be an Azure location name.' }
    $root = "https://management.azure.com/subscriptions/$SubscriptionId/providers/Microsoft.CognitiveServices/locations/$Location"
    Get-FoundryArmList "$root/models?api-version=2024-10-01" |
        Where-Object { $_.kind -eq 'AIServices' -and $_.model.format -eq 'Anthropic' -and $_.model.name -like 'claude-*' }
}

function Get-FoundryUsages {
    param([string]$SubscriptionId, [string]$Location)
    Get-FoundryArmList "https://management.azure.com/subscriptions/$SubscriptionId/providers/Microsoft.CognitiveServices/locations/$Location/usages?api-version=2024-10-01"
}

function Get-FoundryExistingAccountId {
    param([string]$SubscriptionId, [string]$ResourceGroupName, [string]$AccountName, [string]$ProjectId)

    if ($ProjectId) {
        if ($ProjectId -notmatch '^/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.CognitiveServices/accounts/([^/]+)/projects/([^/]+)$') {
            throw 'FOUNDRY_EXISTING_PROJECT_ID must be a full Cognitive Services project resource ID.'
        }
        if ($Matches[1] -ne $SubscriptionId -or
            ($ResourceGroupName -and $ResourceGroupName -ne $Matches[2]) -or
            ($AccountName -and $AccountName -ne $Matches[3])) {
            throw 'The existing project ID conflicts with the selected subscription, resource group or account.'
        }
        $ResourceGroupName = $Matches[2]
        $AccountName = $Matches[3]
    }

    if (-not $ResourceGroupName -or -not $AccountName -or
        $ResourceGroupName -notmatch '^[A-Za-z0-9_.()-]+$' -or
        $AccountName -notmatch '^[A-Za-z0-9][A-Za-z0-9-]{0,62}[A-Za-z0-9]$') {
        throw 'Add-deployments requires AZURE_RESOURCE_GROUP and FOUNDRY_ACCOUNT_NAME, or FOUNDRY_EXISTING_PROJECT_ID.'
    }

    "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName/providers/Microsoft.CognitiveServices/accounts/$AccountName"
}

function Get-FoundryCapacityRule {
    param($CatalogEntry, $Sku)

    $capacity = $Sku.capacity
    if ($null -eq $capacity.minimum -or $null -eq $capacity.maximum -or
        $null -eq $capacity.step -or -not $Sku.usageName) {
        throw 'Catalog lacks minimum, maximum, step or quota-pool mapping; a verified automatic maximum cannot be calculated. Supply a complete explicit deployment JSON and verify missing fields in the Foundry portal.'
    }

    $minimum = $capacity.minimum
    $maximum = $capacity.maximum
    $step = $capacity.step
    if ($CatalogEntry.model.maxCapacity -gt 0 -and $CatalogEntry.model.maxCapacity -lt $maximum) {
        throw 'Model maxCapacity conflicts with the SKU capacity range; its meaning is unverified. A verified automatic maximum cannot be calculated. Supply a complete explicit deployment JSON and verify capacity in Foundry.'
    }

    if ($minimum -lt 1 -or $maximum -lt $minimum -or $step -lt 1) {
        throw [InvalidOperationException]::new('No legal capacity: the model cap and SKU bounds or increment are incompatible.')
    }

    $allowed = @()
    if ($null -ne $capacity.allowedValues) { $allowed = @($capacity.allowedValues) }
    foreach ($number in (@($minimum, $maximum, $step) + $allowed)) {
        if ($null -eq $number -or $number -ne [math]::Floor($number)) {
            throw [InvalidOperationException]::new('Invalid capacity rule: capacity metadata must use integral units.')
        }
    }

    # A nonempty service allowlist is authoritative. Clipping it cannot turn it into a step-based rule.
    if ($allowed.Count) {
        $allowed = @($allowed | Where-Object { $_ -ge $minimum -and $_ -le $maximum } | Sort-Object -Unique)
        if (-not $allowed.Count) {
            throw [InvalidOperationException]::new('No legal capacity: no allowed SKU capacity fits the model and SKU bounds.')
        }
    }

    [pscustomobject]@{
        minimum = [long]$minimum
        maximum = [long]$maximum
        step = [long]$step
        allowed = $allowed
        pool = [string]$Sku.usageName
    }
}

function Get-FoundryExplicitChecks {
    param(
        $Deployments,
        [AllowEmptyCollection()][object[]]$Catalog,
        [AllowEmptyCollection()][object[]]$Usages,
        [bool]$CatalogAvailable,
        [bool]$UsagesAvailable,
        [string]$AccountSku,
        [string]$Location,
        [hashtable]$ManagedCapacity = @{}
    )

    Assert-FoundryDeploymentMap $Deployments
    $checks = [Collections.Generic.List[object]]::new()
    $pools = @{}
    foreach ($property in $Deployments.PSObject.Properties) {
        $deployment = $property.Value
        $alias = $property.Name
        if (-not $CatalogAvailable) {
            $checks.Add([pscustomobject]@{
                check = "catalog/$alias"; status = 'unknown'
                detail = 'Catalog could not be read. Verify the exact model, version, account SKU, deployment SKU, capacity bounds and quota pool manually in Foundry.'
            })
            continue
        }

        $entries = @($Catalog | Where-Object {
            $_.model.name -eq $deployment.model -and $_.model.version -eq $deployment.version -and
            $_.skuName -eq $AccountSku -and $_.model.lifecycleStatus -notin @('Deprecated', 'Deprecating') -and
            (-not $_.model.deprecation.inference -or [datetime]$_.model.deprecation.inference -gt [datetime]::UtcNow)
        })
        $matches = @(
            foreach ($entry in $entries) {
                foreach ($sku in $entry.model.skus) {
                    if ($sku.name -eq $deployment.sku -and
                        (-not $sku.deprecationDate -or [datetime]$sku.deprecationDate -gt [datetime]::UtcNow)) {
                        [pscustomobject]@{ entry = $entry; sku = $sku }
                    }
                }
            }
        )
        if (-not $matches.Count) {
            throw "Proven unavailable catalog selection for ${alias}: $($deployment.model)/$($deployment.version)/$($deployment.sku) in $Location with account SKU $AccountSku."
        }
        if ($matches.Count -ne 1) {
            $checks.Add([pscustomobject]@{
                check = "capacity/$alias"; status = 'unknown'
                detail = 'Catalog returned ambiguous matching SKU metadata. Verify capacity and quota pool manually in Foundry.'
            })
            continue
        }

        $entry = $matches[0].entry
        $sku = $matches[0].sku
        $checks.Add([pscustomobject]@{
            check = "catalog/$alias"; status = 'verified'
            detail = 'Exact model, version, account SKU and deployment SKU are listed; this does not establish Marketplace eligibility.'
        })
        $capacity = $sku.capacity
        $requested = $deployment.capacity
        $missing = [Collections.Generic.List[string]]::new()

        # Reject any contradiction proven by partial metadata; missing values are never inferred.
        foreach ($field in @('minimum', 'maximum', 'step')) {
            $value = $capacity.$field
            if ($null -eq $value) {
                $missing.Add($field)
            } elseif ($value -is [string] -or $value -is [bool] -or $value -le 0 -or $value -ne [math]::Floor($value)) {
                throw "Invalid catalog capacity $field for $alias."
            }
        }
        if ($null -ne $capacity.minimum -and $requested -lt $capacity.minimum) {
            throw "Illegal capacity for ${alias}: below catalog minimum $($capacity.minimum)."
        }
        if ($null -ne $capacity.maximum -and $requested -gt $capacity.maximum) {
            throw "Illegal capacity for ${alias}: above catalog maximum $($capacity.maximum)."
        }
        # Model maxCapacity has been observed below an accepted SKU capacity; its units/meaning are not established.
        if ($entry.model.maxCapacity -gt 0 -and
            ($null -eq $capacity.maximum -or $entry.model.maxCapacity -lt $capacity.maximum)) {
            $missing.Add('model maxCapacity semantics')
        }
        $allowed = @()
        if ($null -ne $capacity.allowedValues) { $allowed = @($capacity.allowedValues) }
        foreach ($value in $allowed) {
            if ($null -eq $value -or $value -is [string] -or $value -is [bool] -or
                $value -le 0 -or $value -ne [math]::Floor($value)) {
                throw "Invalid catalog allowed capacity for $alias."
            }
        }
        if ($allowed.Count -and $requested -notin $allowed) {
            throw "Illegal capacity for ${alias}: not in the catalog allowed values."
        }
        if (-not $allowed.Count -and $null -ne $capacity.minimum -and $null -ne $capacity.step -and
            (($requested - $capacity.minimum) % $capacity.step) -ne 0) {
            throw "Illegal capacity for ${alias}: does not match the catalog increment."
        }

        if ($missing.Count) {
            $checks.Add([pscustomobject]@{
                check = "capacity/$alias"; status = 'unknown'
                detail = "Catalog did not specify $($missing -join ', '); the explicit capacity $requested and maximum are not verified. Check these values manually in Foundry."
            })
        } else {
            $checks.Add([pscustomobject]@{
                check = "capacity/$alias"; status = 'verified'
                detail = 'The explicit capacity matches the listed capacity bounds and increments; quota and service capacity are separate checks.'
            })
        }

        if (-not $sku.usageName) {
            $checks.Add([pscustomobject]@{
                check = "quota/$alias"; status = 'unknown'
                detail = 'Catalog did not identify a quota pool. Verify the pool and cumulative remaining quota manually in Foundry.'
            })
            continue
        }
        if (-not $pools.ContainsKey($sku.usageName)) { $pools[$sku.usageName] = [long]0 }
        $pools[$sku.usageName] += [math]::Max(0, $requested - $ManagedCapacity[$alias])
    }

    foreach ($pool in ($pools.Keys | Sort-Object)) {
        $usage = @($Usages | Where-Object { $_.name.value -eq $pool })
        if ($UsagesAvailable -and $usage.Count -eq 1 -and $usage[0].status -eq 'Blocked') {
            throw "Proven blocked pool ${pool}: Azure marks this quota pool Blocked."
        } elseif (-not $UsagesAvailable -or $usage.Count -ne 1 -or $usage[0].unit -ne 'Count' -or
            $null -eq $usage[0].limit -or $null -eq $usage[0].currentValue -or $usage[0].status -eq 'Unknown') {
            $checks.Add([pscustomobject]@{
                check = "quota/$pool"; status = 'unknown'
                detail = 'Quota or normalized Count units unavailable; verify cumulative demand manually in Foundry.'
            })
        } elseif ($pools[$pool] -gt ($usage[0].limit - $usage[0].currentValue)) {
            throw "Proven quota shortfall in pool ${pool}: cumulative incremental request $($pools[$pool]), remaining $($usage[0].limit - $usage[0].currentValue)."
        } else {
            $checks.Add([pscustomobject]@{
                check = "quota/$pool"; status = 'verified'
                detail = "Cumulative incremental request $($pools[$pool]) fits observed remaining quota; this does not reserve service capacity."
            })
        }
    }
    $checks.ToArray()
}

function Get-FoundryLocalStateResources {
    param([string]$EnvironmentName, [string]$Workspace)

    if (-not $EnvironmentName) { return }
    $infraPath = Join-Path $Workspace 'infra'
    $environmentInfra = Join-Path $Workspace ".azure\$EnvironmentName\infra"
    $statePath = Join-Path $environmentInfra 'terraform.tfstate'
    $dataDir = Join-Path $environmentInfra '.terraform'
    $backendPath = Join-Path $dataDir 'terraform.tfstate'

    foreach ($file in Get-ChildItem -LiteralPath $infraPath -Filter '*.tf') {
        if ((Get-Content -LiteralPath $file.FullName -Raw) -match '(?m)^\s*(backend\s+"(?!local")[^"]+"|cloud)\s*\{') {
            throw 'Configured remote Terraform backend/cloud ownership is not supported by readiness.'
        }
    }

    if (Test-Path -LiteralPath $backendPath) {
        $backend = Get-Content -LiteralPath $backendPath -Raw | ConvertFrom-Json
        if ($backend.backend.type -and $backend.backend.type -ne 'local') { throw 'Readiness requires the exact azd local backend state.' }
    }
    if (-not (Test-Path -LiteralPath $statePath)) { return }

    # Terraform needs provider schemas from the same azd environment that wrote this state.
    $previousDataDir = $env:TF_DATA_DIR
    try {
        $env:TF_DATA_DIR = $dataDir
        $state = Invoke-FoundryJson -Command terraform -Arguments @("-chdir=$infraPath", 'show', '-json', $statePath)
    } finally {
        $env:TF_DATA_DIR = $previousDataDir
    }

    if (-not $state.values.root_module) { throw 'Existing state could not establish ownership.' }
    $state.values.root_module.resources
}

function Test-FoundryStateOwnership {
    param([object[]]$Resources, [string]$Address, [string]$ResourceId)

    # Terraform keys are ordinal; ARM IDs refer to the same resource regardless of casing.
    $owners = @($Resources | Where-Object {
        $_.mode -eq 'managed' -and
        [string]::Equals($_.address, $Address, [StringComparison]::Ordinal) -and
        [string]::Equals($_.values.id, $ResourceId, [StringComparison]::OrdinalIgnoreCase)
    })
    $owners.Count -eq 1
}

function Test-FoundryDeploymentOwnership {
    param([object[]]$Resources, [string]$Alias, [string]$ResourceId)

    $address = 'azapi_resource.deployment["' + $Alias + '"]'
    $managedDeployments = @($Resources | Where-Object {
        $_.mode -eq 'managed' -and $_.type -eq 'azapi_resource' -and $_.name -eq 'deployment' -and
        $_.values.type -like 'Microsoft.CognitiveServices/accounts/deployments@*'
    })
    foreach ($deployment in $managedDeployments) {
        if ([string]::Equals($deployment.values.id, $ResourceId, [StringComparison]::OrdinalIgnoreCase) -and
            [string]::Equals($deployment.address, $address, [StringComparison]::OrdinalIgnoreCase) -and
            -not [string]::Equals($deployment.address, $address, [StringComparison]::Ordinal)) {
            throw "Deployment '$Alias' changes only the casing of Terraform address $($deployment.address) for the same ARM resource. Restore the original alias casing before provisioning."
        }
    }

    Test-FoundryStateOwnership $managedDeployments $address $ResourceId
}

function Test-FoundryDomainAvailability {
    param([string]$SubscriptionId, [string]$Name)
    # This documented POST is an availability query, not resource creation or terms acceptance.
    # https://learn.microsoft.com/azure/ai-services/speech-service/speech-services-private-link
    $bodyPath = [IO.Path]::GetTempFileName()
    try {
        [IO.File]::WriteAllText($bodyPath, (@{ subdomainName = $Name; type = 'Microsoft.CognitiveServices/accounts' } | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
        Invoke-FoundryJson -Arguments @('rest', '--method', 'post', '--url',
            "https://management.azure.com/subscriptions/$SubscriptionId/providers/Microsoft.CognitiveServices/checkDomainAvailability?api-version=2017-04-18",
            '--body', "@$bodyPath", '--output', 'json', '--only-show-errors')
    } finally { Remove-Item -LiteralPath $bodyPath -Force }
}

function Get-FoundryLegalCapacity {
    param($Rule, [long]$Ceiling)

    $ceiling = [math]::Min($Ceiling, $Rule.maximum)
    if ($ceiling -lt $Rule.minimum) { return [long]0 }
    if (@($Rule.allowed).Count) {
        $values = @($Rule.allowed | Where-Object { $_ -le $ceiling })
        if (-not $values.Count) { return [long]0 }
        return [long]$values[-1]
    }
    [long]($Rule.minimum + [math]::Floor(($ceiling - $Rule.minimum) / $Rule.step) * $Rule.step)
}

function Get-FoundryAllocation {
    param([object[]]$Selections, [hashtable]$Remaining, [switch]$UseMinimumCapacity)

    $result = @{}
    foreach ($group in ($Selections | Group-Object { $_.rule.pool })) {
        if (-not $Remaining.ContainsKey($group.Name)) { throw "Unknown remaining quota for $($group.Name)." }

        $budget = [long][math]::Floor($Remaining[$group.Name])
        $automatic = @($group.Group | Where-Object { $null -eq $_.capacity } | Sort-Object alias)
        foreach ($s in $group.Group) {
            if ($null -ne $s.capacity) {
                if ($s.capacity -le 0 -or $s.capacity -ne [math]::Floor($s.capacity) -or
                    (Get-FoundryLegalCapacity $s.rule $s.capacity) -ne $s.capacity) { throw "Illegal explicit capacity for $($s.alias)." }
                $result[$s.alias] = [long]$s.capacity
                $budget -= [long]$s.capacity
            }
        }

        $minimumTotal = [long]0
        foreach ($s in $automatic) {
            $minimum = if ($s.rule.allowed.Count) { $s.rule.allowed[0] } else { $s.rule.minimum }
            if (-not $minimum) { throw "No legal capacity for $($s.alias)." }
            $result[$s.alias] = [long]$minimum
            $minimumTotal += $minimum
        }

        if ($budget -lt $minimumTotal) { throw "Proven quota shortfall in pool $($group.Name): minimum requests exceed remaining quota." }
        if (-not $automatic.Count) { continue }
        if ($UseMinimumCapacity) { continue }

        # Find a shared water level, then distribute indivisible final increments by alias.
        $low = [long]0
        $high = $budget
        while ($low -lt $high) {
            $mid = [long][math]::Ceiling(($low + $high) / 2.0)
            $sum = [long]0
            foreach ($s in $automatic) { $sum += [math]::Max($result[$s.alias], (Get-FoundryLegalCapacity $s.rule $mid)) }
            if ($sum -le $budget) { $low = $mid } else { $high = $mid - 1 }
        }

        foreach ($s in $automatic) {
            $result[$s.alias] = [long][math]::Max($result[$s.alias], (Get-FoundryLegalCapacity $s.rule $low))
            $budget -= $result[$s.alias]
        }

        do {
            $changed = $false
            foreach ($s in $automatic) {
                $current = $result[$s.alias]
                if (@($s.rule.allowed).Count) {
                    $next = @($s.rule.allowed | Where-Object { $_ -gt $current } | Sort-Object | Select-Object -First 1)
                    if (-not $next.Count) { continue }
                    $next = [long]$next[0]
                } else { $next = $current + $s.rule.step }
                if ($next -le $s.rule.maximum -and ($next - $current) -le $budget) {
                    $budget -= $next - $current
                    $result[$s.alias] = $next
                    $changed = $true
                }
            }
        } while ($changed)
    }
    $result
}

function Resolve-FoundryRegionDefaults {
    param(
        $Specs,
        [object[]]$Catalog,
        [object[]]$Usages,
        [string]$Location,
        [string]$AccountSku,
        [switch]$UseModelAlias,
        [switch]$UseMinimumCapacity
    )

    $remaining = @{}
    foreach ($usageGroup in ($Usages | Where-Object { $_.name.value } | Group-Object { $_.name.value })) {
        $usage = $usageGroup.Group[0]
        if ($usageGroup.Count -eq 1 -and $usage.unit -eq 'Count' -and
            $null -ne $usage.limit -and $null -ne $usage.currentValue -and
            $usage.status -notin @('Blocked', 'Unknown')) {
            $remaining[$usageGroup.Name] = [long][math]::Floor($usage.limit - $usage.currentValue)
        }
    }

    $now = [datetime]::UtcNow
    $specProperties = @($Specs.PSObject.Properties | Sort-Object Name)
    if (-not $specProperties.Count -or ($UseModelAlias -and $specProperties.Count -ne 1)) {
        throw 'Select at least one deployment. Automatic model aliases require a single deployment.'
    }

    $candidatesByAlias = @{}
    foreach ($property in $specProperties) {
        $spec = $property.Value
        $entries = @($Catalog | Where-Object {
            $_.skuName -and $_.model.version -and $_.model.name -and
            (-not $AccountSku -or $_.skuName -eq $AccountSku) -and
            (-not $spec.model -or $_.model.name -eq $spec.model) -and
            (-not $spec.version -or $_.model.version -eq $spec.version) -and
            $_.model.lifecycleStatus -notin @('Deprecated', 'Deprecating') -and
            (-not $_.model.deprecation.inference -or [datetime]$_.model.deprecation.inference -gt $now)
        })

        $limitations = [Collections.Generic.List[string]]::new()
        $candidates = foreach ($entry in $entries) {
            $model = $entry.model
            $familyRank = [int](-not $spec.model -and $model.name -notlike '*sonnet*')
            $versionRank = [int]($model.isDefaultVersion -ne $true)
            $lifecycleRank = [int]($model.lifecycleStatus -notin @('Stable', 'GenerallyAvailable'))

            foreach ($sku in $model.skus) {
                if (-not $sku.name -or ($spec.sku -and $sku.name -ne $spec.sku) -or
                    ($sku.deprecationDate -and [datetime]$sku.deprecationDate -le $now)) {
                    continue
                }

                try {
                    $rule = Get-FoundryCapacityRule $entry $sku
                } catch {
                    $limitations.Add("$($model.name)/$($sku.name): $($_.Exception.Message)")
                    continue
                }
                if (-not $remaining.ContainsKey($rule.pool)) {
                    $limitations.Add("Quota pool '$($rule.pool)' has no usable Count quota or is blocked.")
                    continue
                }

                $minimum = if ($rule.allowed.Count) { $rule.allowed[0] } else { $rule.minimum }
                if ($null -ne $spec.capacity) {
                    if ((Get-FoundryLegalCapacity $rule $spec.capacity) -ne $spec.capacity) { continue }
                    $minimum = [long]$spec.capacity
                }
                if ($minimum -gt $remaining[$rule.pool]) { continue }

                [pscustomobject]@{
                    alias = if ($UseModelAlias) { $model.name } else { $property.Name }
                    recommendation = "$familyRank$versionRank$lifecycleRank/$($model.name)/$($model.version)"
                    model = $model.name
                    version = $model.version
                    account_sku = $entry.skuName
                    sku = $sku.name
                    rule = $rule
                    capacity = $spec.capacity
                    required = $minimum
                    upgrade_policy = if ($spec.upgrade_policy) { $spec.upgrade_policy } else { 'NoAutoUpgrade' }
                }
            }
        }

        if (-not $candidates) {
            $detail = ($limitations | Sort-Object -Unique) -join ' '
            throw "No eligible model/version/SKU with known quota fits '$($property.Name)'. $detail".TrimEnd()
        }
        $candidatesByAlias[$property.Name] = @($candidates | Sort-Object recommendation, account_sku, sku)
    }

    $selected = [Collections.Generic.List[object]]::new()
    $reserved = @{}
    $search = @{ best = $null }

    function Find-FoundryAssignment {
        param([int]$Index, [string]$CommonAccountSku, [string]$Recommendation)

        if ($Index -lt $specProperties.Count) {
            # Reserve legal minima (or exact overrides). An over-budget prefix cannot be made feasible downstream.
            foreach ($candidate in $candidatesByAlias[$specProperties[$Index].Name]) {
                if ($CommonAccountSku -and $CommonAccountSku -ne $candidate.account_sku) { continue }
                $pool = $candidate.rule.pool
                $used = [long]$reserved[$pool]
                if ($used + $candidate.required -gt $remaining[$pool]) { continue }

                $nextRecommendation = "$Recommendation$($candidate.recommendation)|"
                if ($search.best) {
                    $bestRank = $search.best.recommendation
                    $prefixLength = [math]::Min($nextRecommendation.Length, $bestRank.Length)
                    if ([string]::CompareOrdinal($nextRecommendation, $bestRank.Substring(0, $prefixLength)) -gt 0) {
                        continue
                    }
                }

                $reserved[$pool] = $used + $candidate.required
                $selected.Add($candidate)
                Find-FoundryAssignment ($Index + 1) $candidate.account_sku $nextRecommendation
                $selected.RemoveAt($selected.Count - 1)
                $reserved[$pool] = $used
            }
            return
        }

        # Compare capacities only when recommendations and alias-to-pool classes match.
        $quotaClass = ($selected | ForEach-Object { $_.rule.pool.ToLowerInvariant() }) -join '|'
        $best = $search.best
        $classRank = if ($best) {
            $comparison = [string]::CompareOrdinal($Recommendation, $best.recommendation)
            if ($comparison -ne 0) { $comparison }
            else { [string]::CompareOrdinal($quotaClass, $best.quota_class) }
        } else { -1 }
        if ($classRank -gt 0) { return }

        $allocations = Get-FoundryAllocation $selected.ToArray() $remaining -UseMinimumCapacity:$UseMinimumCapacity
        $capacityRank = (($selected | Group-Object { $_.rule.pool } | Sort-Object Name | ForEach-Object {
            $poolTotal = [long]0
            foreach ($member in $_.Group) { $poolTotal += $allocations[$member.alias] }
            $poolTotal.ToString('D20', [Globalization.CultureInfo]::InvariantCulture)
        }) -join '|')
        $tieBreak = "$CommonAccountSku|" + (($selected | ForEach-Object { $_.sku }) -join '|')

        if ($classRank -eq 0) {
            $capacityComparison = [string]::CompareOrdinal($capacityRank, $best.capacity_rank)
            if ($capacityComparison -lt 0 -or
                ($capacityComparison -eq 0 -and [string]::CompareOrdinal($tieBreak, $best.tie_break) -ge 0)) {
                return
            }
        }

        $deployments = [ordered]@{}
        foreach ($candidate in $selected) {
            $deployments[$candidate.alias] = [ordered]@{
                model = $candidate.model
                version = $candidate.version
                sku = $candidate.sku
                capacity = $allocations[$candidate.alias]
                upgrade_policy = $candidate.upgrade_policy
            }
        }
        $search.best = [pscustomobject]@{
            location = $Location
            account_sku = $CommonAccountSku
            deployments = $deployments
            recommendation = $Recommendation
            quota_class = $quotaClass
            capacity_rank = $capacityRank
            tie_break = $tieBreak
        }
    }

    Find-FoundryAssignment 0 $AccountSku ''
    if (-not $search.best) {
        throw 'No combination of verified candidates fits a common account SKU and the remaining shared quota.'
    }
    $search.best
}
