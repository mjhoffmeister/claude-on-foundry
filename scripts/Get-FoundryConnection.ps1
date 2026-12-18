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

$target = Resolve-FoundryConnectionTarget $SubscriptionId $ResourceGroupName $AccountName $ExistingProjectId

if ($Discover) {
    if (-not $target.SubscriptionId -or -not $target.ResourceGroupName -or -not $target.AccountName) {
        throw 'Discovery requires SubscriptionId, ResourceGroupName, and AccountName, or an ExistingProjectId.'
    }

    $accountId = Get-FoundryConnectionAccountId $target.SubscriptionId $target.ResourceGroupName $target.AccountName
    $accountContext = & az account show --subscription ($accountId -split '/')[2] --only-show-errors --output json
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

    $discoveredUrl = Get-FoundryDiscoveredEndpoint $accountId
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
        $ExistingProjectId = Get-FoundryDiscoveredProjectId $accountId $projectName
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
