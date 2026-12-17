[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$TenantId,

    [string[]]$DeploymentName,
    [string]$AnthropicBaseUrl,
    [string]$ExistingProjectName,
    [string]$ExistingProjectId,
    [switch]$Discover,
    [switch]$ListProjects,
    [string]$SubscriptionId,
    [string]$ResourceGroupName,
    [string]$AccountName
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\FoundryConnection.Common.ps1"

if ($ExistingProjectName -and $ExistingProjectId) {
    throw 'Specify ExistingProjectName or ExistingProjectId, not both.'
}
if ($ListProjects -and -not $Discover) {
    throw 'ListProjects requires Discover.'
}

# A full project ID supplies the parent account context when callers don't pass it separately.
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
    if (-not $SubscriptionId) {
        $SubscriptionId = $idSubscription
    }
    if (-not $ResourceGroupName) {
        $ResourceGroupName = $idGroup
    }
    if (-not $AccountName) {
        $AccountName = $idAccount
    }
}

if ($Discover) {
    if (-not $SubscriptionId -or -not $ResourceGroupName -or -not $AccountName) {
        throw 'Discovery requires SubscriptionId, ResourceGroupName, and AccountName, or an ExistingProjectId.'
    }

    $subscription = [Guid]::Empty
    if (-not [Guid]::TryParse($SubscriptionId, [ref]$subscription) -or
        $subscription -eq [Guid]::Empty -or
        $ResourceGroupName -notmatch '^[A-Za-z0-9._()\-]{1,90}$' -or
        $AccountName -notmatch '^[A-Za-z0-9][A-Za-z0-9-]{0,63}$') {
        throw 'Invalid subscription, resource group, or account name.'
    }

    $accountId = "/subscriptions/$subscription/resourceGroups/$ResourceGroupName/providers/Microsoft.CognitiveServices/accounts/$AccountName"
    $accountContext = & az account show --subscription $subscription.ToString() --only-show-errors --output json
    if ($LASTEXITCODE -ne 0) {
        throw 'Azure subscription lookup failed. Check the existing CLI session and subscription access.'
    }
    if (($accountContext | ConvertFrom-Json).tenantId -ine $TenantId) {
        throw 'The target tenant does not match the Azure subscription tenant.'
    }

    if ($ListProjects) {
        $projectsUrl = "https://management.azure.com$accountId/projects?api-version=2025-06-01"
        $projectsJson = & az rest --method get --url $projectsUrl --only-show-errors --output json
        if ($LASTEXITCODE -ne 0) {
            throw 'Azure project listing failed. Check the existing CLI session and management-plane permissions.'
        }
        $response = $projectsJson | ConvertFrom-Json
        if ($response.nextLink) {
            throw 'Project listing is paginated; use Azure tooling to select a project instead of relying on an incomplete list.'
        }
        $response.value | Select-Object name, id
        return
    }

    $accountJson = & az cognitiveservices account show --ids $accountId --only-show-errors --output json
    if ($LASTEXITCODE -ne 0) {
        throw 'Azure account discovery failed. Check the existing CLI session and management-plane permissions.'
    }
    $account = $accountJson | ConvertFrom-Json

    # Neither the ARM account name nor properties.endpoint necessarily uses the Foundry hostname.
    $subdomain = [string]$account.properties.customSubDomainName
    if ($subdomain -notmatch '^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?$') {
        throw 'Azure account discovery returned no usable custom subdomain; supply the endpoint directly without discovery.'
    }
    $discoveredUrl = "https://$subdomain.services.ai.azure.com/anthropic"
    if ($AnthropicBaseUrl -and $AnthropicBaseUrl.TrimEnd('/') -ine $discoveredUrl) {
        throw 'Supplied endpoint conflicts with discovered account endpoint.'
    }
    $AnthropicBaseUrl = $discoveredUrl

    if ($ExistingProjectName -or $ExistingProjectId) {
        $projectName = if ($ExistingProjectName) {
            $ExistingProjectName
        } else {
            ($ExistingProjectId -split '/')[-1]
        }
        if ($projectName -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$') {
            throw 'Invalid project name.'
        }

        $projectId = "$accountId/projects/$projectName"
        $projectUrl = "https://management.azure.com${projectId}?api-version=2025-06-01"
        $projectJson = & az rest --method get --url $projectUrl --only-show-errors --output json
        if ($LASTEXITCODE -ne 0) {
            throw 'Azure project discovery failed. Check project existence and management-plane permissions.'
        }
        $ExistingProjectId = ($projectJson | ConvertFrom-Json).id
        $ExistingProjectName = $null
    }
}

if (-not $AnthropicBaseUrl) {
    throw 'Provide AnthropicBaseUrl or use Discover. Use the custom subdomain from the account endpoint, which may differ from the account name.'
}
if (-not $DeploymentName -or @($DeploymentName).Count -eq 0) {
    throw 'At least one DeploymentName is required.'
}

$inputConnection = [ordered]@{
    anthropicBaseUrl = $AnthropicBaseUrl
    tenantId         = $TenantId
    deployments      = @($DeploymentName | ForEach-Object { [pscustomobject]@{ name = $_ } })
}
if ($ExistingProjectName) {
    $inputConnection.project = [pscustomobject]@{ name = $ExistingProjectName }
}
if ($ExistingProjectId) {
    $inputConnection.project = [pscustomobject]@{ id = $ExistingProjectId }
}

ConvertTo-FoundryConnection ([pscustomobject]$inputConnection)
