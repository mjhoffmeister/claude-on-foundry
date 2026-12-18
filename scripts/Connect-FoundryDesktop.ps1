[CmdletBinding(PositionalBinding = $false)]
param(
    [string]$TenantId,
    [string]$AnthropicBaseUrl,
    [string]$CustomSubdomain,
    [string[]]$DeploymentName,
    [ValidateNotNullOrEmpty()]
    [string]$ConnectionPath,
    [switch]$Discover,
    [string]$SubscriptionId,
    [string]$ResourceGroupName,
    [string]$AccountName,
    [string]$ExistingProjectId,
    [string]$ExistingProjectName,
    [switch]$ListOptions,
    [switch]$NonInteractive,
    [switch]$ExportOnly,
    [ValidateNotNullOrEmpty()]
    [string]$ProfileName = 'Foundry Gateway',
    [string]$OutputPath,
    [string]$HelperPath,
    [ValidateRange(1, 86369)]
    [int]$HelperTtlSec = 300,
    [switch]$WebResearchEgress,
    [string[]]$AdditionalEgressAllowedHost = @()
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\FoundryConnection.Common.ps1"
. "$PSScriptRoot\FoundryDesktop.Profile.ps1"

function Read-FoundryDesktopValue {
    param([string]$Prompt, [string]$Parameters)

    if (-not $canPrompt) {
        throw "Missing $Parameters. Specify the required inputs by name when running without an interactive terminal."
    }
    try { $value = Read-Host $Prompt }
    catch { throw "Cannot prompt for $Parameters. Specify the required inputs by name." }
    if ([string]::IsNullOrWhiteSpace($value)) {
        throw "No value supplied for $Parameters."
    }
    $value.Trim()
}

$hasFile = $PSBoundParameters.ContainsKey('ConnectionPath')
$hasEndpoint = $PSBoundParameters.ContainsKey('AnthropicBaseUrl')
$hasCustomSubdomain = $PSBoundParameters.ContainsKey('CustomSubdomain')
$hasTarget = @('SubscriptionId', 'ResourceGroupName', 'AccountName', 'ExistingProjectId', 'ExistingProjectName' |
    Where-Object { $PSBoundParameters.ContainsKey($_) }).Count -gt 0
if ($hasFile -and ($Discover -or $hasEndpoint -or $hasCustomSubdomain -or $hasTarget -or
    $PSBoundParameters.ContainsKey('TenantId') -or $PSBoundParameters.ContainsKey('DeploymentName'))) {
    throw 'ConnectionPath is exclusive with owner-supplied values and Discover.'
}
if ($Discover -and ($hasEndpoint -or $hasCustomSubdomain)) {
    throw 'Use Discover or an owner-supplied endpoint, not both.'
}
if ($hasTarget -and -not $Discover) {
    throw 'Subscription, account, and project parameters require Discover.'
}
if ($hasEndpoint -and $hasCustomSubdomain) {
    throw 'Specify AnthropicBaseUrl or CustomSubdomain, not both.'
}
if ($ExistingProjectName -and $ExistingProjectId) {
    throw 'Specify ExistingProjectName or ExistingProjectId, not both.'
}

$canPrompt = -not ($NonInteractive -or $ListOptions) -and $Host.Name -eq 'ConsoleHost' -and
    [Environment]::UserInteractive -and -not [Console]::IsInputRedirected -and -not [Console]::IsOutputRedirected
$aliasNames = @{}
foreach ($alias in $DeploymentName) {
    Assert-FoundryConnectionDeploymentName $alias
    if ($aliasNames.ContainsKey($alias)) { throw "Duplicate deployment name: $alias" }
    $aliasNames[$alias] = $true
}

if (-not $ListOptions) {
    $profileInput = @{}
    foreach ($parameter in @('OutputPath', 'HelperPath', 'HelperTtlSec', 'WebResearchEgress', 'AdditionalEgressAllowedHost')) {
        if ($PSBoundParameters.ContainsKey($parameter)) { $profileInput[$parameter] = $PSBoundParameters[$parameter] }
    }
    $profileArguments = Get-FoundryDesktopProfileArguments @profileInput
    $activationTarget = $null
    if (-not $ExportOnly) {
        $activationTarget = Get-FoundryDesktopActivationTargetForProfile -ProfileName $ProfileName
    }
}

if ($hasFile) {
    $connection = Read-FoundryConnection -ConnectionPath $ConnectionPath
    if ($ListOptions) {
        [pscustomobject]@{ Scope = 'ConnectionFile'; Deployments = @($connection.deployments) }
        return
    }
} elseif (-not $Discover) {
    if ($hasCustomSubdomain) {
        $AnthropicBaseUrl = ConvertFrom-FoundryCustomSubdomain $CustomSubdomain
    }
    if ($ListOptions) {
        [pscustomobject]@{
            Scope             = 'Owner'
            RequiredInputs    = @('TenantId', 'AnthropicBaseUrl or CustomSubdomain', 'DeploymentName')
            UnverifiedAliases = @($DeploymentName | Where-Object { $_ })
        }
        return
    }
    if (-not $TenantId) { $TenantId = Read-FoundryDesktopValue 'Foundry tenant GUID' '-TenantId' }
    if (-not ($hasEndpoint -or $hasCustomSubdomain)) {
        $AnthropicBaseUrl = Read-FoundryDesktopValue 'Account Anthropic endpoint URL (ask the account owner)' '-AnthropicBaseUrl or -CustomSubdomain'
    }
    if (-not $DeploymentName) {
        $DeploymentName = (Read-FoundryDesktopValue 'Deployment aliases (comma-separated)' '-DeploymentName') -split ',' |
            ForEach-Object { $_.Trim() }
    }
    $connection = ConvertTo-FoundryConnection @{
        tenantId         = $TenantId
        anthropicBaseUrl = $AnthropicBaseUrl
        deployments      = @($DeploymentName | ForEach-Object { @{ name = $_ } })
    }
} else {
    . "$PSScriptRoot\Foundry-Discovery.ps1"
    try {
        $target = Resolve-FoundryConnectionTarget $SubscriptionId $ResourceGroupName $AccountName $ExistingProjectId
        if (-not $TenantId) { $TenantId = Read-FoundryDesktopValue 'Azure tenant GUID' '-TenantId' }
        $TenantId = ConvertTo-FoundryTenantId $TenantId
        if (-not $target.SubscriptionId) {
            $target.SubscriptionId = Read-FoundryDesktopValue 'Enabled Azure subscription GUID' '-SubscriptionId'
        }
        $subscription = [Guid]::Empty
        if (-not [Guid]::TryParse($target.SubscriptionId, [ref]$subscription) -or $subscription -eq [Guid]::Empty) {
            throw 'SubscriptionId must be a non-empty subscription GUID.'
        }
        $target.SubscriptionId = $subscription.ToString()
        $hasAccount = $target.ResourceGroupName -and $target.AccountName
        if (-not ($hasAccount -or $canPrompt -or $ListOptions)) {
            throw 'Noninteractive discovery requires -ResourceGroupName and -AccountName, or -ExistingProjectId. Use -ListOptions to find accounts.'
        }
        if (-not ($DeploymentName -or $canPrompt -or $ListOptions)) {
            throw 'Noninteractive discovery requires at least one -DeploymentName. Use -ListOptions to find deployments.'
        }
        if ($hasAccount) {
            $accountId = Get-FoundryConnectionAccountId $target.SubscriptionId $target.ResourceGroupName $target.AccountName
        }
        Assert-FoundryContext -SubscriptionId $target.SubscriptionId -TenantId $TenantId

        if (-not $hasAccount) {
            $accounts = @(Get-FoundryExistingAccountOptions $target.SubscriptionId $target.ResourceGroupName $target.AccountName)
            if ($ListOptions) {
                [pscustomobject]@{ Scope = 'Accounts'; SubscriptionId = $target.SubscriptionId; Accounts = $accounts }
                return
            }
            for ($i = 0; $i -lt $accounts.Count; $i++) {
                Write-Host ('  {0}. {1} ({2})' -f ($i + 1), $accounts[$i].AccountName, $accounts[$i].ResourceGroupName)
            }
            $accountNumber = 0
            $choice = Read-FoundryDesktopValue 'Select one AIServices account by number' '-ResourceGroupName and -AccountName'
            if (-not [int]::TryParse($choice, [ref]$accountNumber) -or $accountNumber -lt 1 -or $accountNumber -gt $accounts.Count) {
                throw 'Select exactly one of the listed account numbers.'
            }
            $accountId = $accounts[$accountNumber - 1].AccountId
        }

        $endpoint = Get-FoundryDiscoveredEndpoint $accountId -VerifyTarget
        if ($ExistingProjectId) { $ExistingProjectName = ($ExistingProjectId -split '/')[-1] }
        if ($ExistingProjectName) {
            $ExistingProjectId = Get-FoundryDiscoveredProjectId $accountId $ExistingProjectName -VerifyTarget
        }
        $deployments = @(Get-FoundryExistingDeploymentOptions $accountId)
        if ($ListOptions) {
            if ($DeploymentName) { Select-FoundryExistingDeployments $DeploymentName $deployments | Out-Null }
            [pscustomobject]@{ Scope = 'Deployments'; AccountId = $accountId; Deployments = $deployments }
            return
        }
        if (-not $DeploymentName) {
            foreach ($deployment in $deployments) {
                Write-Host ('  {0} ({1})' -f $deployment.Name, $deployment.Model)
            }
            $DeploymentName = (Read-FoundryDesktopValue 'Select one or more listed aliases (comma-separated)' '-DeploymentName') -split ',' |
                ForEach-Object { $_.Trim() }
        }
        $inputConnection = @{
            tenantId         = $TenantId
            anthropicBaseUrl = $endpoint
            deployments      = @(Select-FoundryExistingDeployments $DeploymentName $deployments)
        }
        if ($ExistingProjectId) { $inputConnection.project = @{ id = $ExistingProjectId } }
        $connection = ConvertTo-FoundryConnection $inputConnection
    } catch {
        throw "$($_.Exception.Message) Alternatively, omit -Discover and get the tenant, endpoint, and deployment aliases from the account owner."
    }
}

if (-not $ExportOnly) {
    Assert-FoundryDesktopActivationConnection -Connection $connection
}
$result = Write-FoundryDesktopProfile -Connection $connection -ProfileArguments $profileArguments
if ($ExportOnly) {
    Write-Host 'Profile exported only. In Claude Desktop, import it from Developer > Configure Third-Party Inference when you are ready.'
    $result
    return
}
try {
    $activation = Install-FoundryDesktopActivationProfile -ProfilePath $result.ProfilePath -Target $activationTarget `
        -ExpectedHelperPath $profileArguments.HelperPath
} catch {
    throw "Profile exported to '$($result.ProfilePath)', but Desktop activation failed. $($_.Exception.Message) Verify the current Desktop profile before retrying activation with Set-FoundryDesktopProfile.ps1 and the same trusted helper."
}
if ($activation.DesktopLaunched) {
    Write-Host 'Claude Desktop profile installed and launch dispatched. Verify access with an authorized connection test and a new chat.'
} else {
    Write-Host 'Claude Desktop profile installed. Desktop launch was not confirmed; open Claude Desktop manually, then verify access with an authorized test and chat.'
}
Add-FoundryDesktopActivationResult -ProfileResult $result -ActivationResult $activation
