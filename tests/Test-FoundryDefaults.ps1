$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\scripts\Foundry-Discovery.ps1"
. "$PSScriptRoot\..\scripts\FoundryDesktop.Selection.ps1"

foreach ($functionName in @('Get-FoundryLocalStateResources', 'Test-FoundryDomainAvailability')) {
    Get-Command $functionName -CommandType Function -ErrorAction Stop | Out-Null
}

foreach ($industry in @('technology', 'finance', 'healthcare', 'education', 'retail', 'manufacturing', 'government', 'media', 'other')) {
    Assert-FoundryIndustry $industry
}

function Assert-Equal($Actual, $Expected, [string]$Label) {
    if ($Actual -ne $Expected) { throw "${Label}: expected $Expected, got $Actual." }
}

function Assert-Throws([scriptblock]$Action, [string]$Message, [string]$Label) {
    try { & $Action | Out-Null }
    catch {
        if ($_.Exception.Message -like $Message) { return }
        throw "${Label}: unexpected error: $($_.Exception.Message)"
    }
    throw "${Label}: expected an error matching '$Message'."
}

function New-Rule([string]$Pool = 'shared', [long]$Maximum = 100, [long]$Step = 1, [long]$Minimum = 1, [long[]]$Allowed = @()) {
    [pscustomobject]@{ pool = $Pool; minimum = $Minimum; maximum = $Maximum; step = $Step; allowed = $Allowed }
}

function New-Selection([string]$Alias, $Rule, $Capacity = $null) {
    [pscustomobject]@{ alias = $Alias; rule = $Rule; capacity = $Capacity }
}

function New-TestSku([string]$Name, [string]$Pool, [long]$Minimum, [long]$Maximum, [long[]]$Allowed = @()) {
    [pscustomobject]@{
        name = $Name
        usageName = $Pool
        capacity = [pscustomobject]@{ minimum = $Minimum; maximum = $Maximum; step = 5; allowedValues = $Allowed }
    }
}

function New-TestModel([string]$Name, [string]$AccountSku, [object[]]$Skus, [string]$Version = '1', [bool]$Default = $true) {
    [pscustomobject]@{
        skuName = $AccountSku
        model = [pscustomobject]@{
            name = $Name
            version = $Version
            isDefaultVersion = $Default
            lifecycleStatus = 'GenerallyAvailable'
            maxCapacity = 100
            skus = $Skus
        }
    }
}

function New-TestUsage([string]$Pool, [long]$Limit) {
    [pscustomobject]@{ name = @{ value = $Pool }; unit = 'Count'; limit = $Limit; currentValue = 0 }
}

$subscription = '00000000-0000-0000-0000-000000000001'
$projectId = "/subscriptions/$subscription/resourceGroups/group/providers/Microsoft.CognitiveServices/accounts/account/projects/project"
$expectedAccountId = "/subscriptions/$subscription/resourceGroups/group/providers/Microsoft.CognitiveServices/accounts/account"
Assert-Equal (Get-FoundryExistingAccountId $subscription '' '' $projectId) $expectedAccountId 'Existing project identifies its parent account'
Assert-Equal (Get-FoundryExistingAccountId $subscription 'group' 'account' '') $expectedAccountId 'Existing account can be selected by group and name'
Assert-Throws { Get-FoundryExistingAccountId $subscription 'another-group' '' $projectId } '*conflicts*' 'Conflicting project and account context is rejected'
Assert-Throws { Get-FoundryExistingAccountId $subscription '' '' '' } '*requires AZURE_RESOURCE_GROUP*' 'Existing account context is required before discovery'
Assert-Throws { Assert-FoundryIndustry 'Technology' } '*supported lowercase values*' 'Industry attestation uses the Terraform-supported lowercase enum'

# Terraform address identity is case-sensitive even when the ARM name is not.
$deploymentId = '/subscriptions/example/resourceGroups/rg/providers/Microsoft.CognitiveServices/accounts/account/deployments/Sonnet'
$stateResource = [pscustomobject]@{
    address = 'azapi_resource.deployment["Sonnet"]'
    mode = 'managed'
    name = 'deployment'
    type = 'azapi_resource'
    values = @{ id = $deploymentId; type = 'Microsoft.CognitiveServices/accounts/deployments@2025-06-01' }
}
Assert-Equal (Test-FoundryDeploymentOwnership @($stateResource) 'Sonnet' $deploymentId.ToUpperInvariant()) $true 'Exact address accepts differently cased ARM ID'
Assert-Equal (Test-FoundryStateOwnership @($stateResource) 'azapi_resource.deployment["sonnet"]' $deploymentId) $false 'Ownership never folds Terraform address casing'
Assert-Throws { Test-FoundryDeploymentOwnership @($stateResource) 'sonnet' $deploymentId.ToLowerInvariant() } `
    '*changes only the casing*' 'Case-only rename cannot replace the existing deployment'
Assert-Equal (Test-FoundryDeploymentOwnership @($stateResource) 'Sonnet' "$deploymentId-other") $false 'Exact address alone cannot establish ownership'

& {
    $startUrl = 'https://management.azure.com/subscriptions/11111111-1111-1111-1111-111111111111/providers/Microsoft.CognitiveServices/locations/eastus/models?api-version=2024-10-01'
    $nextUrl = 'https://management.azure.com/subscriptions/11111111-1111-1111-1111-111111111111/providers/Microsoft.CognitiveServices/locations/westus/models?api-version=2024-10-01&$skiptoken=abc'
    $pages = @{
        $startUrl = [pscustomobject]@{ value = @([pscustomobject]@{ id = 'a' }); nextLink = $nextUrl }
        $nextUrl = [pscustomobject]@{ value = @([pscustomobject]@{ id = 'b' }); nextLink = $null }
    }

    function Invoke-FoundryJson {
        param([string]$Command = 'az', [string[]]$Arguments)
        $url = $Arguments[[array]::IndexOf($Arguments, '--url') + 1]
        if (-not $pages.ContainsKey($url)) { throw "Unexpected URL $url" }
        $pages[$url]
    }

    Assert-Equal @(Get-FoundryArmList $startUrl).Count 2 'Default ARM pagination keeps compatibility without path restriction'
    Assert-Throws { @(Get-FoundryArmList $startUrl -RestrictToResourcePath) | Out-Null } '*Unexpected ARM pagination URL.*' 'Restricted ARM pagination rejects nextLink path changes'
}

& {
    $startUrl = 'https://management.azure.com/subscriptions/11111111-1111-1111-1111-111111111111/providers/Microsoft.CognitiveServices/locations/eastus/models?api-version=2024-10-01'
    $nextUrl = 'https://management.azure.com/subscriptions/11111111-1111-1111-1111-111111111111/providers/Microsoft.CognitiveServices/locations/eastus/models?api-version=2024-10-01&$skiptoken=abc'
    $pages = @{
        $startUrl = [pscustomobject]@{ value = @([pscustomobject]@{ id = 'a' }); nextLink = $nextUrl }
        $nextUrl = [pscustomobject]@{ value = @([pscustomobject]@{ id = 'b' }); nextLink = $null }
    }

    function Invoke-FoundryJson {
        param([string]$Command = 'az', [string[]]$Arguments)
        $url = $Arguments[[array]::IndexOf($Arguments, '--url') + 1]
        if (-not $pages.ContainsKey($url)) { throw "Unexpected URL $url" }
        $pages[$url]
    }

    Assert-Equal @(Get-FoundryArmList $startUrl -RestrictToResourcePath).Count 2 'Restricted ARM pagination allows query-only changes on the same scoped path'
}

$sku = New-TestSku 'standard' 'shared' 5 30 @(15, 25)
$model = New-TestModel 'claude-sonnet-example' 'S0' @($sku)
$sku.capacity.maximum = 20
$rule = Get-FoundryCapacityRule $model $sku
Assert-Equal (Get-FoundryLegalCapacity $rule 20) 15 'Allowed values remain discrete after clipping to the SKU cap'
$sku.capacity.maximum = 10
Assert-Throws { Get-FoundryCapacityRule $model $sku } '*no allowed SKU capacity fits*' 'Empty intersection is not a continuous range'
$unrestrictedSku = New-TestSku 'standard' 'shared' 5 30
$unrestrictedSku.capacity.maximum = 10
$rule = Get-FoundryCapacityRule $model $unrestrictedSku
Assert-Equal (Get-FoundryLegalCapacity $rule 10) 10 'Omitted allowlist uses the documented capacity increment'
$model.model.maxCapacity = 4
Assert-Throws { Get-FoundryCapacityRule $model $unrestrictedSku } '*meaning is unverified*' 'Conflicting model capacity cannot establish an automatic maximum'

# A real service response can omit minimum/step and report model maxCapacity below an accepted SKU capacity.
$partialSku = [pscustomobject]@{
    name = 'DataZoneStandard'
    usageName = 'pool-a'
    capacity = [pscustomobject]@{ default = 10; maximum = 1000000 }
}
$partialModel = New-TestModel 'claude-sonnet-example' 'S0' @($partialSku)
$partialModel.model.maxCapacity = 3
$explicitMap = '{"a":{"model":"claude-sonnet-example","version":"1","sku":"DataZoneStandard","capacity":10,"upgrade_policy":"NoAutoUpgrade"}}' | ConvertFrom-Json
$quota = @((New-TestUsage 'pool-a' 20))
Assert-Throws { Get-FoundryCapacityRule $partialModel $partialSku } '*verified automatic maximum*' 'Missing minimum and step cannot produce an automatic maximum'
$checks = @(Get-FoundryExplicitChecks $explicitMap @($partialModel) $quota $true $true 'S0' 'example')
Assert-Equal @($checks | Where-Object { $_.check -eq 'capacity/a' -and $_.status -eq 'unknown' }).Count 1 'Explicit capacity reports incomplete bounds as unknown'
Assert-Equal @($checks | Where-Object { $_.check -eq 'catalog/a' -and $_.status -eq 'verified' }).Count 1 'Listed explicit model and SKU are independently verified'
Assert-Equal @($checks | Where-Object { $_.check -eq 'quota/pool-a' -and $_.status -eq 'verified' }).Count 1 'Known quota is still checked when capacity bounds are missing'
$blockedQuota = @([pscustomobject]@{ name = @{ value = 'pool-a' }; status = 'Blocked' })
Assert-Throws { Get-FoundryExplicitChecks $explicitMap @($partialModel) $blockedQuota $true $true 'S0' 'example' } `
    '*blocked pool pool-a*' 'An explicitly blocked quota pool cannot be overridden even without numeric quota metadata'
$explicitMap.a.capacity = 21
Assert-Throws { Get-FoundryExplicitChecks $explicitMap @($partialModel) $quota $true $true 'S0' 'example' } '*Proven quota shortfall*' 'Explicit inputs cannot bypass a proven quota shortfall'
$explicitMap.a.capacity = 1000001
Assert-Throws { Get-FoundryExplicitChecks $explicitMap @($partialModel) $quota $true $true 'S0' 'example' } '*above catalog maximum*' 'Explicit inputs cannot bypass a known SKU maximum'
$explicitMap.a.capacity = 10
$checks = @(Get-FoundryExplicitChecks $explicitMap @() @() $false $false 'S0' 'example')
Assert-Equal @($checks | Where-Object { $_.status -eq 'unknown' }).Count 1 'Unreadable catalog remains unknown, not unavailable'
Assert-Throws { Get-FoundryExplicitChecks $explicitMap @() @() $true $true 'S0' 'example' } '*Proven unavailable catalog selection*' 'Successful empty catalog cannot be bypassed as unknown'
$partialSku.capacity | Add-Member -NotePropertyName allowedValues -NotePropertyValue @(5, 15)
Assert-Throws { Get-FoundryExplicitChecks $explicitMap @($partialModel) $quota $true $true 'S0' 'example' } '*not in the catalog allowed values*' 'Known allowed values constrain explicit capacity'
$partialSku.capacity.allowedValues = @(10, 15)
$secondMap = '{"a":{"model":"claude-sonnet-example","version":"1","sku":"DataZoneStandard","capacity":10,"upgrade_policy":"NoAutoUpgrade"},"b":{"model":"claude-sonnet-example","version":"1","sku":"DataZoneStandard","capacity":15,"upgrade_policy":"NoAutoUpgrade"}}' | ConvertFrom-Json
Assert-Throws { Get-FoundryExplicitChecks $secondMap @($partialModel) $quota $true $true 'S0' 'example' } '*Proven quota shortfall*' 'Explicit deployments share cumulative quota'
$checks = @(Get-FoundryExplicitChecks $secondMap @($partialModel) $quota $true $true 'S0' 'example' @{ a = 10 })
Assert-Equal @($checks | Where-Object { $_.check -eq 'quota/pool-a' -and $_.status -eq 'verified' }).Count 1 'Managed deployment usage is not double-counted'
$boundedSku = New-TestSku 'bounded' 'pool-a' 5 30
$boundedModel = New-TestModel 'claude-sonnet-example' 'S0' @($boundedSku)
$boundedModel.model.maxCapacity = 3
$boundedMap = '{"a":{"model":"claude-sonnet-example","version":"1","sku":"bounded","capacity":10,"upgrade_policy":"NoAutoUpgrade"}}' | ConvertFrom-Json
$checks = @(Get-FoundryExplicitChecks $boundedMap @($boundedModel) $quota $true $true 'S0' 'example')
Assert-Equal @($checks | Where-Object { $_.check -eq 'capacity/a' -and $_.status -eq 'unknown' -and $_.detail -like '*maxCapacity semantics*' }).Count 1 'Conflicting model metadata is unknown even with complete SKU bounds'
Assert-Throws { Get-FoundryCapacityRule $boundedModel $boundedSku } '*verified automatic maximum*' 'Ambiguous model max cannot be used to calculate automatic maximum'
$boundedModel.model.maxCapacity = 100
$checks = @(Get-FoundryExplicitChecks $boundedMap @($boundedModel) @() $true $false 'S0' 'example')
Assert-Equal @($checks | Where-Object { $_.check -eq 'capacity/a' -and $_.status -eq 'verified' }).Count 1 'Complete unambiguous SKU bounds are verified independently'
Assert-Equal @($checks | Where-Object { $_.check -eq 'quota/pool-a' -and $_.status -eq 'unknown' }).Count 1 'Unreadable quota remains unknown'

# The first eligible pool for alpha cannot fit both minimums. Beta has an exact override,
# so the resolver must backtrack and put alpha in a different pool before dividing quota.
$sharedSku = New-TestSku 'standard' 'a-shared' 10 50
$otherSku = New-TestSku 'other' 'b-other' 10 50
$catalog = @(
    (New-TestModel 'claude-sonnet-a' 'S0' @($sharedSku, $otherSku)),
    (New-TestModel 'claude-sonnet-b' 'S0' @($sharedSku))
)
$usages = @((New-TestUsage 'a-shared' 19), (New-TestUsage 'b-other' 27))
$specs = '{"alpha":{"model":"claude-sonnet-a"},"beta":{"model":"claude-sonnet-b","version":"1","sku":"standard","capacity":10}}' | ConvertFrom-Json
$solution = Resolve-FoundryRegionDefaults $specs $catalog $usages 'example'
Assert-Equal $solution.deployments.alpha.sku 'other' 'Shared-pool conflict selects a feasible alternate deployment SKU'
Assert-Equal $solution.deployments.alpha.capacity 25 'Alternate pool caps capacity at a legal step'
Assert-Equal $solution.deployments.beta.capacity 10 'Explicit allocation is preserved'
$specs.alpha | Add-Member -NotePropertyName sku -NotePropertyValue 'standard'
Assert-Throws { Resolve-FoundryRegionDefaults $specs $catalog $usages 'example' } `
    '*No combination*shared quota*' 'Infeasible pinned deployment SKU is not silently overridden'

# The recommended version exists in the wrong account SKU for beta.
$catalog = @(
    (New-TestModel 'claude-sonnet-a' 'S0' @($otherSku)),
    (New-TestModel 'claude-sonnet-a' 'S1' @($otherSku) -Version '2' -Default $false),
    (New-TestModel 'claude-sonnet-b' 'S1' @($sharedSku))
)
$specs = '{"alpha":{},"beta":{"model":"claude-sonnet-b","capacity":10}}' | ConvertFrom-Json
$solution = Resolve-FoundryRegionDefaults $specs $catalog $usages 'example'
Assert-Equal $solution.account_sku 'S1' 'Select an account SKU shared by all requested deployments'
Assert-Equal $solution.deployments.alpha.version '2' 'Use a nonpreferred version when its combination is feasible'

$narrowSku = New-TestSku 'a-narrow' 'b-other' 10 15
$catalog = @(
    (New-TestModel 'claude-sonnet-a' 'S0' @($narrowSku, $otherSku)),
    (New-TestModel 'claude-sonnet-a' 'S0' @($otherSku) -Version '2' -Default $false)
)
$solution = Resolve-FoundryRegionDefaults ('{"default":{}}' | ConvertFrom-Json) $catalog $usages 'example' -UseModelAlias
Assert-Equal $solution.deployments['claude-sonnet-a'].version '1' 'Prefer the recommended version when feasible'
Assert-Equal $solution.deployments['claude-sonnet-a'].sku 'other' 'Prefer higher capacity within the same quota class'

$r = Get-FoundryAllocation @(New-Selection a (New-Rule -Maximum 70)) @{ shared = 99 }
Assert-Equal $r.a 70 'Single-deployment maximum'

$r = Get-FoundryAllocation @((New-Selection a (New-Rule)), (New-Selection b (New-Rule))) @{ shared = 99 }
Assert-Equal $r.a 50 'Deterministic final increment'
Assert-Equal $r.b 49 'Even shared pool'
$r = Get-FoundryAllocation @((New-Selection a (New-Rule -Maximum 10)), (New-Selection b (New-Rule))) @{ shared = 90 }
Assert-Equal $r.a 10 'Per-deployment ceiling'
Assert-Equal $r.b 80 'Redistributed capacity'
$r = Get-FoundryAllocation @((New-Selection a (New-Rule) 20), (New-Selection b (New-Rule))) @{ shared = 90 }
Assert-Equal $r.a 20 'Explicit capacity retained'
Assert-Equal $r.b 70 'Explicit capacity reserved once'
$r = Get-FoundryAllocation @((New-Selection a (New-Rule -Step 10 -Minimum 10)), (New-Selection b (New-Rule -Step 10 -Minimum 10))) @{ shared = 55 }
Assert-Equal $r.a 30 'Legal final step'
Assert-Equal $r.b 20 'No illegal fractional step'
$r = Get-FoundryAllocation @((New-Selection a (New-Rule -Step 10 -Minimum 10)), (New-Selection b (New-Rule -Step 10 -Minimum 10))) @{ shared = 55 } -UseMinimumCapacity
Assert-Equal $r.a 10 'Minimum policy keeps automatic capacities at legal minima'
Assert-Equal $r.b 10 'Minimum policy does not consume extra shared quota'
$r = Get-FoundryAllocation @((New-Selection a (New-Rule -Allowed @(1, 5, 20))), (New-Selection b (New-Rule -Pool other))) @{ shared = 17; other = 4 }
Assert-Equal $r.a 5 'Sparse allowed capacities'
Assert-Equal $r.b 4 'Independent quota pools'

Assert-Throws {
    Get-FoundryAllocation @((New-Selection a (New-Rule -Minimum 10)), (New-Selection b (New-Rule -Minimum 10))) @{ shared = 19 }
} '*Proven quota shortfall*' 'Minimum shortfall surfaced'
Assert-Throws {
    Get-FoundryAllocation @(New-Selection a (New-Rule -Step 10 -Minimum 10) 15) @{ shared = 100 }
} '*Illegal explicit capacity*' 'Invalid explicit increment rejected'

foreach ($capacity in @('"1"', '0', '-1', '1.5', 'true')) {
    $map = ('{"a":{"model":"claude-example","version":"v","sku":"Example","capacity":' + $capacity + ',"upgrade_policy":"NoAutoUpgrade"}}') | ConvertFrom-Json
    Assert-Throws { Assert-FoundryDeploymentMap $map } '*positive JSON integer*' "Reject invalid capacity $capacity"
}

$map = '{"alias":{"model":"claude-example","version":"v","sku":"Example","capacity":1,"upgrade_policy":"NoAutoUpgrade"}}' | ConvertFrom-Json
Assert-FoundryDeploymentMap $map
$encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($map | ConvertTo-Json -Depth 5)))
$decoded = ConvertFrom-FoundryBase64 $encoded
Assert-Equal $decoded.alias.capacity 1 'Typed JSON base64 round trip'
for ($budget = 3; $budget -le 100; $budget++) {
    $r = Get-FoundryAllocation @((New-Selection a (New-Rule -Maximum 15)), (New-Selection b (New-Rule -Maximum 70)), (New-Selection c (New-Rule -Maximum 30))) @{ shared = $budget }
    Assert-Equal ($r.a + $r.b + $r.c) $budget "Exhaust feasible shared budget $budget"
    if ($r.a -gt 15 -or $r.b -gt 70 -or $r.c -gt 30) { throw 'Allocation exceeded an individual cap.' }
}

& {
    function Assert-FoundryContext { param([string]$SubscriptionId, [string]$TenantId) }
    function Get-FoundryCatalog { param([string]$SubscriptionId, [string]$Location) @((New-TestModel 'claude-sonnet-test' 'S0' @((New-TestSku 'standard' 'shared' 10 40)))) }
    function Get-FoundryUsages { param([string]$SubscriptionId, [string]$Location) @((New-TestUsage 'shared' 35)) }

    $guided = Get-FoundryDesktopSelection -SubscriptionId $subscription -TenantId $subscription -Location 'example'
    Assert-Equal ($guided.Selection.deployments -is [pscustomobject]) $true 'Selection deployments are returned as PSCustomObject'
    Assert-Equal $guided.Selection.deployments.'claude-sonnet-test'.capacity 10 'Guided selection defaults to the smallest verified legal capacity'
    Assert-Equal $guided.Options.selection_source 'automatic' 'Guided selection reports automatic source when verified'

    $legacy = Get-FoundryDesktopSelection -SubscriptionId $subscription -TenantId $subscription -Location 'example' -CapacityPolicy 'legacy-maximum'
    Assert-Equal $legacy.Selection.deployments.'claude-sonnet-test'.capacity 35 'Legacy selection preserves maximum shared-quota allocation behavior'
}

& {
    function Assert-FoundryContext { param([string]$SubscriptionId, [string]$TenantId) }
    function Get-FoundryCatalog { throw 'catalog unavailable' }
    function Get-FoundryUsages { throw 'quota unavailable' }

    $path = [IO.Path]::GetTempFileName()
    try {
        [IO.File]::WriteAllText($path, '{"sonnet":{"model":"claude-sonnet-test"}}', [Text.UTF8Encoding]::new($false))
        $result = Get-FoundryDesktopSelection -SubscriptionId $subscription -TenantId $subscription `
            -Location 'example' -AccountSku 'S0' -DeploymentSpecPath $path
        Assert-Equal ($null -eq $result.Selection) $true 'Incomplete explicit deployment specs return no selection when automatic evidence is unavailable'
        Assert-Equal @($result.Checks | Where-Object { $_.check -eq 'selection/explicit' -and $_.status -eq 'unknown' }).Count 1 `
            'Incomplete explicit deployment specs surface an unknown selection check'
    } finally {
        Remove-Item -LiteralPath $path -Force
    }
}

& {
    function Assert-FoundryContext { param([string]$SubscriptionId, [string]$TenantId) }
    function Get-FoundryCatalog { @() }
    function Get-FoundryUsages { @() }

    $explicit = '{"sonnet":{"model":"claude-sonnet-test","version":"1","sku":"standard","capacity":10,"upgrade_policy":"NoAutoUpgrade"}}' | ConvertFrom-Json
    Assert-Throws {
        Get-FoundryDesktopSelection -SubscriptionId $subscription -TenantId $subscription -Location 'example' -AccountSku 'S0' -DeploymentSpec $explicit
    } '*Proven unavailable catalog selection*' 'Complete explicit deployment specs reject proven unavailable catalog selections'
}

Write-Output 'PASS: state ownership casing, ARM path restriction, capacity rules, selection policies, explicit-validation behavior, shared-quota allocation, and typed JSON.'
