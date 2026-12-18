function ConvertTo-FoundryTenantId {
    param([string]$TenantId)

    $tenant = [Guid]::Empty
    if (-not [Guid]::TryParse($TenantId, [ref]$tenant) -or $tenant -eq [Guid]::Empty) {
        throw 'TenantId must be a non-empty tenant GUID.'
    }
    $tenant.ToString()
}

function Assert-FoundryConnectionDeploymentName {
    param([string]$Name)

    if ($Name -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$') {
        throw 'Deployment names must be non-empty and contain only letters, digits, dot, underscore, or hyphen.'
    }
}

function Test-FoundryClaudeModelId {
    param([string]$ModelId)

    # Claude model IDs can use either family-first or version-first naming.
    $familyFirst = '(?:opus|sonnet|haiku|fable|mythos)-[0-9]+(?:[.-][0-9]+)*(?:-[a-z0-9-]+)?'
    $versionFirst = '[0-9]+(?:[.-][0-9]+)*-(?:opus|sonnet|haiku)(?:-[a-z0-9-]+)?'
    $ModelId -match ('^(?i:(?:[a-z0-9-]+\.)*(?:anthropic\.)?claude-(?:{0}|{1}))$' -f $familyFirst, $versionFirst)
}

function Resolve-FoundryConnectionTarget {
    param([string]$SubscriptionId, [string]$ResourceGroupName, [string]$AccountName, [string]$ExistingProjectId)

    if ($ExistingProjectId) {
        $projectIdPattern = '(?i)^/subscriptions/([0-9a-f-]{36})/resourceGroups/([^/]+)/providers/Microsoft\.CognitiveServices/accounts/([^/]+)/projects/([^/]+)$'
        if ($ExistingProjectId -notmatch $projectIdPattern) {
            throw 'Invalid project resource ID.'
        }
        $idSubscription, $idGroup, $idAccount = $Matches[1], $Matches[2], $Matches[3]
        if (($SubscriptionId -and $SubscriptionId -ine $idSubscription) -or
            ($ResourceGroupName -and $ResourceGroupName -ine $idGroup) -or
            ($AccountName -and $AccountName -ine $idAccount)) {
            throw 'Project ID conflicts with the selected account.'
        }
        $SubscriptionId = $idSubscription
        $ResourceGroupName = $idGroup
        $AccountName = $idAccount
    }

    [pscustomobject]@{
        SubscriptionId    = $SubscriptionId
        ResourceGroupName = $ResourceGroupName
        AccountName       = $AccountName
    }
}

function Get-FoundryConnectionAccountId {
    param([string]$SubscriptionId, [string]$ResourceGroupName, [string]$AccountName)

    $subscription = [Guid]::Empty
    if (-not [Guid]::TryParse($SubscriptionId, [ref]$subscription) -or
        $subscription -eq [Guid]::Empty -or
        $ResourceGroupName -notmatch '^[A-Za-z0-9._()\-]{1,90}$' -or
        $AccountName -notmatch '^[A-Za-z0-9][A-Za-z0-9-]{0,63}$') {
        throw 'Invalid subscription, resource group, or account name.'
    }
    "/subscriptions/$subscription/resourceGroups/$ResourceGroupName/providers/Microsoft.CognitiveServices/accounts/$AccountName"
}

function ConvertFrom-FoundryCustomSubdomain {
    param([string]$CustomSubdomain)

    if ($CustomSubdomain -notmatch '^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?$') {
        throw 'CustomSubdomain must be the account endpoint hostname label, not a URL.'
    }
    "https://$CustomSubdomain.services.ai.azure.com/anthropic"
}

function Get-FoundryDiscoveredEndpoint {
    param([string]$AccountId, [switch]$VerifyTarget)

    $accountJson = & az cognitiveservices account show --ids $AccountId --only-show-errors --output json
    if ($LASTEXITCODE -ne 0) {
        throw 'Azure account discovery failed. Check the existing CLI session and management-plane permissions.'
    }
    $account = $accountJson | ConvertFrom-Json
    if ($VerifyTarget -and ($account.id -ine $AccountId -or $account.kind -ine 'AIServices')) {
        throw 'Azure did not return the selected AIServices account.'
    }

    # Neither the ARM account name nor properties.endpoint necessarily uses the Foundry hostname.
    try {
        ConvertFrom-FoundryCustomSubdomain $account.properties.customSubDomainName
    } catch {
        throw 'Azure account discovery returned no usable custom subdomain; supply the endpoint directly without discovery.'
    }
}

function Get-FoundryDiscoveredProjectId {
    param([string]$AccountId, [string]$ProjectName, [switch]$VerifyTarget)

    if ($ProjectName -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$') {
        throw 'Invalid project name.'
    }
    $projectId = "$AccountId/projects/$ProjectName"
    $projectUrl = "https://management.azure.com${projectId}?api-version=2025-06-01"
    $projectArgs = @('rest', '--method', 'get', '--url', $projectUrl, '--only-show-errors', '--output', 'json')
    if ($VerifyTarget) {
        $project = Invoke-FoundryJson -Arguments $projectArgs
        if ($project.id -ine $projectId) {
            throw 'Azure did not return the selected project ID.'
        }
    } else {
        $projectJson = & az @projectArgs
        if ($LASTEXITCODE -ne 0) {
            throw 'Azure project discovery failed. Check project existence and management-plane permissions.'
        }
        $project = $projectJson | ConvertFrom-Json
    }
    $project.id
}

function Get-FoundryExistingAccountOptions {
    param([string]$SubscriptionId, [string]$ResourceGroupName, [string]$AccountName)

    $url = "https://management.azure.com/subscriptions/$SubscriptionId/providers/Microsoft.CognitiveServices/accounts?api-version=2025-06-01"
    $seen = @{}
    foreach ($account in @(Get-FoundryArmList -Url $url -RestrictToResourcePath)) {
        if ($account.kind -ine 'AIServices') {
            continue
        }
        $accountId = [string]$account.id
        $idPrefix = [regex]::Escape("/subscriptions/$SubscriptionId/resourceGroups/")
        if ($accountId -notmatch "^$idPrefix([^/]+)/providers/Microsoft\.CognitiveServices/accounts/([^/]+)$" -or
            $account.name -ine $Matches[2]) {
            throw 'Azure account listing returned an account outside the selected subscription or with a conflicting name.'
        }
        $group = $Matches[1]
        $name = $Matches[2]
        if (($ResourceGroupName -and $group -ine $ResourceGroupName) -or
            ($AccountName -and $name -ine $AccountName)) {
            continue
        }
        $id = Get-FoundryConnectionAccountId $SubscriptionId $group $name
        if ($seen.ContainsKey($id)) {
            throw "Azure account listing returned an ambiguous account ID: $id"
        }
        $seen[$id] = $true
        [pscustomobject]@{ AccountName = $name; ResourceGroupName = $group; AccountId = $id }
    }
    if ($seen.Count -eq 0) {
        throw 'No AIServices accounts match the selected subscription and filters.'
    }
}

function Get-FoundryExistingDeploymentOptions {
    param([string]$AccountId)

    $url = "https://management.azure.com$AccountId/deployments?api-version=2025-06-01"
    $seen = @{}
    foreach ($deployment in @(Get-FoundryArmList -Url $url -RestrictToResourcePath)) {
        $model = $deployment.properties.model
        if ($deployment.properties.provisioningState -ine 'Succeeded' -or
            $model.format -ine 'Anthropic' -or $model.name -notlike 'claude-*') {
            continue
        }
        $name = [string]$deployment.name
        Assert-FoundryConnectionDeploymentName $name
        if ($deployment.id -ine "$AccountId/deployments/$name") {
            throw "Azure deployment listing returned $name outside the selected account."
        }
        if ($seen.ContainsKey($name)) {
            throw "Azure deployment listing returned an ambiguous alias: $name"
        }
        if (-not (Test-FoundryClaudeModelId $model.name)) {
            throw "Azure returned no usable full Claude model ID for deployment $name."
        }
        $seen[$name] = $true
        [pscustomobject]@{
            Name      = $name
            Model     = [string]$model.name
            Version   = [string]$model.version
            BehavesAs = if ($name -cne $model.name) { [string]$model.name }
        }
    }
    if ($seen.Count -eq 0) {
        throw 'No successfully provisioned Anthropic Claude deployments were found in the selected account.'
    }
}

function Select-FoundryExistingDeployments {
    param([string[]]$DeploymentName, [object[]]$Options)

    $byName = @{}
    foreach ($option in $Options) { $byName[$option.Name] = $option }
    foreach ($alias in $DeploymentName) {
        if (-not $byName.ContainsKey($alias)) {
            throw "Deployment '$alias' is not a successfully provisioned Anthropic Claude deployment in this account. Use -Discover -ListOptions to check available aliases."
        }
        $selected = $byName[$alias]
        $result = [ordered]@{ name = $selected.Name }
        if ($selected.BehavesAs) { $result.behavesAs = $selected.BehavesAs }
        [pscustomobject]$result
    }
}

function ConvertTo-FoundryConnection {
    param([Parameter(Mandatory = $true)] $InputObject)

    if ($InputObject -is [System.Collections.IDictionary]) {
        $InputObject = [pscustomobject]$InputObject
    }

    # Accept both the named entry from terraform output -json and its inner value.
    if ($InputObject.PSObject.Properties['foundry_connection']) {
        $InputObject = $InputObject.foundry_connection
        if ($InputObject -is [System.Collections.IDictionary]) {
            $InputObject = [pscustomobject]$InputObject
        }
    }
    if ($InputObject.PSObject.Properties['value'] -and
        -not $InputObject.PSObject.Properties['anthropicBaseUrl']) {
        $InputObject = $InputObject.value
        if ($InputObject -is [System.Collections.IDictionary]) {
            $InputObject = [pscustomobject]$InputObject
        }
    }
    if (-not $InputObject) {
        throw 'Connection is empty.'
    }

    # Check the raw URL as well as the parsed URI so normalization cannot hide extra path segments.
    $baseUrl = [string]$InputObject.anthropicBaseUrl
    $accountHostPattern = '^(?=.{1,63}\.services\.ai\.azure\.com$)[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.services\.ai\.azure\.com$'
    $uri = $null
    if (-not [Uri]::TryCreate($baseUrl, [UriKind]::Absolute, [ref]$uri) -or
        $uri.Scheme -cne 'https' -or
        $uri.UserInfo -or $uri.Query -or $uri.Fragment -or
        -not $uri.IsDefaultPort -or
        $uri.Host -notmatch $accountHostPattern -or
        $uri.AbsolutePath -cnotmatch '^/anthropic/?$' -or
        $baseUrl -notmatch '^https://[a-z0-9-]+\.services\.ai\.azure\.com/anthropic/?$') {
        throw 'Expected an HTTPS account endpoint ending in .services.ai.azure.com/anthropic, without credentials, port, query, fragment, or operation path.'
    }

    $tenant = ConvertTo-FoundryTenantId $InputObject.tenantId
    $deployments = @()
    $seenNames = @{}
    foreach ($deployment in @($InputObject.deployments)) {
        if ($null -eq $deployment -or $deployment -is [string]) {
            throw 'Each deployment must be an object with a name.'
        }
        if ($deployment -is [System.Collections.IDictionary]) {
            $deployment = [pscustomobject]$deployment
        }

        $name = [string]$deployment.name
        Assert-FoundryConnectionDeploymentName $name
        if ($seenNames.ContainsKey($name)) {
            throw "Duplicate deployment name: $name"
        }
        $seenNames[$name] = $true

        $normalizedDeployment = [ordered]@{ name = $name }
        # Terraform can emit a null identity hint; Desktop should receive no field in that case.
        if ($deployment.PSObject.Properties['behavesAs'] -and $null -ne $deployment.behavesAs) {
            $hint = [string]$deployment.behavesAs
            if (-not (Test-FoundryClaudeModelId $hint)) {
                throw 'behavesAs must be a full Claude model ID with a version, not a family alias.'
            }
            $normalizedDeployment.behavesAs = $hint
        }
        $deployments += [pscustomobject]$normalizedDeployment
    }
    if ($deployments.Count -eq 0) {
        throw 'At least one deployment is required.'
    }

    $result = [ordered]@{
        anthropicBaseUrl = "https://$($uri.Host.ToLowerInvariant())/anthropic"
        tenantId         = $tenant
        deployments      = @($deployments)
    }

    # Projects are metadata only; the inference endpoint belongs to the account.
    if ($InputObject.PSObject.Properties['project'] -and $null -ne $InputObject.project) {
        $project = $InputObject.project
        $projectName = [string]$project.name
        $projectId = [string]$project.id
        if ($projectId) {
            $projectIdPattern = '(?i)^/subscriptions/([0-9a-f-]{36})/resourceGroups/([^/]+)/providers/Microsoft\.CognitiveServices/accounts/([^/]+)/projects/([^/]+)$'
            if ($projectId -notmatch $projectIdPattern) {
                throw 'Project ID must be a full Cognitive Services account project resource ID.'
            }

            $subscription = [Guid]::Empty
            if (-not [Guid]::TryParse($Matches[1], [ref]$subscription) -or $subscription -eq [Guid]::Empty) {
                throw 'Invalid project subscription ID.'
            }
            if ($projectName -and $projectName -ine $Matches[4]) {
                throw 'Project name conflicts with project ID.'
            }
            if (-not $projectName) {
                $projectName = $Matches[4]
            }
        }
        if (-not $projectName -or $projectName -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$') {
            throw 'Invalid project name.'
        }

        $metadata = [ordered]@{ name = $projectName }
        if ($projectId) {
            $metadata.id = $projectId
        }
        $result.project = [pscustomobject]$metadata
    }

    [pscustomobject]$result
}

function Read-FoundryConnection {
    param($Connection, [string]$ConnectionPath)

    $hasConnection = $null -ne $Connection
    $hasConnectionPath = -not [string]::IsNullOrWhiteSpace($ConnectionPath)
    if ($hasConnection -eq $hasConnectionPath) {
        throw 'Supply exactly one of Connection or ConnectionPath.'
    }
    if ($ConnectionPath) {
        $Connection = Get-Content -LiteralPath $ConnectionPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    }

    ConvertTo-FoundryConnection $Connection
}
