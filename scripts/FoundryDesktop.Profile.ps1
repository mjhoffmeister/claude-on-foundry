function Resolve-FoundryDesktopHelperPath {
    param([string]$HelperPath)

    $absoluteHelperPath = (Resolve-Path -LiteralPath $HelperPath -ErrorAction Stop).ProviderPath
    if (-not [IO.Path]::IsPathRooted($absoluteHelperPath) -or
        -not (Test-Path -LiteralPath $absoluteHelperPath -PathType Leaf)) {
        throw 'HelperPath must resolve to an existing absolute file path.'
    }
    $absoluteHelperPath
}

function Get-FoundryDesktopEgressHosts {
    param([switch]$WebResearchEgress, [string[]]$AdditionalEgressAllowedHost)

    $allowedHosts = @()
    if ($WebResearchEgress) {
        $allowedHosts += 'github.com', 'learn.microsoft.com'
    }
    $namedHostPattern = '^(?=.{1,253}$)(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?$'
    foreach ($hostName in $AdditionalEgressAllowedHost) {
        if ($hostName.Length -gt 253 -or $hostName -notmatch $namedHostPattern) {
            throw "Invalid named egress host: $hostName"
        }
        $allowedHosts += $hostName.ToLowerInvariant()
    }
    $allowedHosts | Select-Object -Unique
}

function Get-FoundryDesktopProfileArguments {
    [CmdletBinding()]
    param(
        [string]$OutputPath = (Join-Path $HOME '.claude-on-foundry\desktop\foundry-profile.json'),
        [string]$HelperPath = "$PSScriptRoot\..\claude-desktop\Get-FoundryBearerGatewayCredential.cmd",
        [ValidateRange(1, 86369)]
        [int]$HelperTtlSec = 300,
        [switch]$WebResearchEgress,
        [string[]]$AdditionalEgressAllowedHost = @()
    )

    $generator = "$PSScriptRoot\..\claude-desktop\New-FoundryGatewayProfile.ps1"
    if (-not (Test-Path -LiteralPath $generator -PathType Leaf)) {
        throw "Profile generator is missing: $generator"
    }
    $resolvedHelper = Resolve-FoundryDesktopHelperPath $HelperPath
    Get-FoundryDesktopEgressHosts -WebResearchEgress:$WebResearchEgress `
        -AdditionalEgressAllowedHost $AdditionalEgressAllowedHost | Out-Null

    $provider = $null
    $drive = $null
    $fullPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath(
        $OutputPath, [ref]$provider, [ref]$drive)
    if ($provider.Name -ne 'FileSystem') {
        throw 'OutputPath must name a local filesystem file.'
    }
    $fileName = [IO.Path]::GetFileName($fullPath)
    if (-not $fileName -or $fileName.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0 -or
        $fileName -match '(?:[. ]$|^(?:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$))') {
        throw 'OutputPath must name a local filesystem file.'
    }
    if (Test-Path -LiteralPath $fullPath) {
        throw "Profile output already exists; choose a different OutputPath: $fullPath"
    }
    $directory = [IO.Path]::GetDirectoryName($fullPath)
    if (-not (Test-Path -LiteralPath $directory -PathType Container)) {
        if ($PSBoundParameters.ContainsKey('OutputPath')) {
            throw "Profile output directory does not exist: $fullPath"
        }
        [void][IO.Directory]::CreateDirectory($directory)
    }

    @{
        OutputPath                  = $fullPath
        HelperPath                  = $resolvedHelper
        HelperTtlSec                = $HelperTtlSec
        WebResearchEgress           = $WebResearchEgress
        AdditionalEgressAllowedHost = $AdditionalEgressAllowedHost
    }
}

function Write-FoundryDesktopProfile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] $Connection,
        [Parameter(Mandatory = $true)] [hashtable]$ProfileArguments
    )

    & "$PSScriptRoot\..\claude-desktop\New-FoundryGatewayProfile.ps1" -Connection $Connection @ProfileArguments | Out-Null
    [pscustomobject]@{
        ProfilePath       = $ProfileArguments.OutputPath
        DeploymentAliases = @($Connection.deployments.name)
    }
}

function Resolve-FoundryDesktopActivationScriptPath {
    $scriptPath = Join-Path $PSScriptRoot 'FoundryDesktop.Activation.ps1'

    $resolved = Resolve-Path -LiteralPath $scriptPath -ErrorAction SilentlyContinue
    if (-not $resolved) {
        throw "Desktop activation script is missing: $scriptPath"
    }
    if (-not (Test-Path -LiteralPath $resolved.ProviderPath -PathType Leaf)) {
        throw "Desktop activation script is not a file: $($resolved.ProviderPath)"
    }
    $resolved.ProviderPath
}

function Invoke-FoundryDesktopActivationCore {
    param([Parameter(Mandatory = $true)][string]$FunctionName, [hashtable]$Parameters = @{})

    . (Resolve-FoundryDesktopActivationScriptPath)
    foreach ($name in @(
            'Get-FoundryDesktopActivationTarget',
            'Assert-FoundryDesktopActivationProfile',
            'Install-FoundryDesktopProfile'
        )) {
        if (-not (Get-Command -Name $name -CommandType Function -ErrorAction Ignore)) {
            throw "Desktop activation script did not define required function: $name"
        }
    }

    if (-not (Get-Command -Name $FunctionName -CommandType Function -ErrorAction Ignore)) {
        throw "Desktop activation function is unavailable: $FunctionName"
    }
    & $FunctionName @Parameters
}

function Get-FoundryDesktopActivationTargetForProfile {
    param([Parameter(Mandatory = $true)][string]$ProfileName)

    Invoke-FoundryDesktopActivationCore -FunctionName 'Get-FoundryDesktopActivationTarget' -Parameters @{
        ProfileName = $ProfileName
    }
}

function Assert-FoundryDesktopActivationConnection {
    param([Parameter(Mandatory = $true)]$Connection)

    Invoke-FoundryDesktopActivationCore -FunctionName 'Assert-FoundryDesktopActivationProfile' -Parameters @{
        Connection = $Connection
    } | Out-Null
}

function ConvertTo-FoundryDesktopActivationResult {
    param([Parameter(Mandatory = $true)]$ActivationResult)

    foreach ($field in @('DesktopProfileId', 'DesktopProfileName', 'DesktopLaunched')) {
        if (-not $ActivationResult.PSObject.Properties[$field]) {
            throw "Desktop activation result is missing required field: $field"
        }
    }
    [pscustomobject]@{
        DesktopProfileId   = [string]$ActivationResult.DesktopProfileId
        DesktopProfileName = [string]$ActivationResult.DesktopProfileName
        DesktopLaunched    = [bool]$ActivationResult.DesktopLaunched
    }
}

function Install-FoundryDesktopActivationProfile {
    param(
        [Parameter(Mandatory = $true)][string]$ProfilePath,
        [Parameter(Mandatory = $true)]$Target,
        [Parameter(Mandatory = $true)][string]$ExpectedHelperPath
    )

    ConvertTo-FoundryDesktopActivationResult (Invoke-FoundryDesktopActivationCore -FunctionName 'Install-FoundryDesktopProfile' -Parameters @{
            ProfilePath = $ProfilePath
            Target = $Target
            ExpectedHelperPath = $ExpectedHelperPath
        })
}

function Add-FoundryDesktopActivationResult {
    param(
        [Parameter(Mandatory = $true)]$ProfileResult,
        [Parameter(Mandatory = $true)]$ActivationResult
    )

    $desktop = ConvertTo-FoundryDesktopActivationResult $ActivationResult
    [pscustomobject]@{
        ProfilePath         = $ProfileResult.ProfilePath
        DeploymentAliases   = @($ProfileResult.DeploymentAliases)
        DesktopProfileId    = $desktop.DesktopProfileId
        DesktopProfileName  = $desktop.DesktopProfileName
        DesktopLaunched     = $desktop.DesktopLaunched
    }
}
