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

    $tenant = [Guid]::Empty
    if (-not [Guid]::TryParse([string]$InputObject.tenantId, [ref]$tenant) -or $tenant -eq [Guid]::Empty) {
        throw 'tenantId must be a non-empty tenant GUID.'
    }

    # Claude model IDs can use either family-first or version-first naming.
    $familyFirst = '(?:opus|sonnet|haiku|fable|mythos)-[0-9]+(?:[.-][0-9]+)*(?:-[a-z0-9-]+)?'
    $versionFirst = '[0-9]+(?:[.-][0-9]+)*-(?:opus|sonnet|haiku)(?:-[a-z0-9-]+)?'
    $modelIdPattern = '^(?i:(?:[a-z0-9-]+\.)*(?:anthropic\.)?claude-(?:{0}|{1}))$' -f $familyFirst, $versionFirst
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
        if ($name -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$') {
            throw 'Deployment names must be non-empty and contain only letters, digits, dot, underscore, or hyphen.'
        }
        if ($seenNames.ContainsKey($name)) {
            throw "Duplicate deployment name: $name"
        }
        $seenNames[$name] = $true

        $normalizedDeployment = [ordered]@{ name = $name }
        # Terraform can emit a null identity hint; Desktop should receive no field in that case.
        if ($deployment.PSObject.Properties['behavesAs'] -and $null -ne $deployment.behavesAs) {
            $hint = [string]$deployment.behavesAs
            if ($hint -notmatch $modelIdPattern) {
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
        tenantId         = $tenant.ToString()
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
