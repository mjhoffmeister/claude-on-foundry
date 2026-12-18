[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$ProfilePath,
    [ValidateNotNullOrEmpty()]
    [string]$ProfileName = 'Foundry Gateway',
    [string]$HelperPath
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\FoundryDesktop.Profile.ps1"

$resolvedProfilePath = (Resolve-Path -LiteralPath $ProfilePath -ErrorAction Stop).ProviderPath
if (-not (Test-Path -LiteralPath $resolvedProfilePath -PathType Leaf)) {
    throw "ProfilePath must be an existing file: $resolvedProfilePath"
}

$expectedHelperPath = if ($PSBoundParameters.ContainsKey('HelperPath')) {
    Resolve-FoundryDesktopHelperPath $HelperPath
} else {
    Resolve-FoundryDesktopHelperPath "$PSScriptRoot\..\claude-desktop\Get-FoundryBearerGatewayCredential.cmd"
}

$target = Get-FoundryDesktopActivationTargetForProfile -ProfileName $ProfileName
$activation = Install-FoundryDesktopActivationProfile -ProfilePath $resolvedProfilePath -Target $target `
    -ExpectedHelperPath $expectedHelperPath
[pscustomobject]@{
    ProfilePath        = $resolvedProfilePath
    DesktopProfileId   = $activation.DesktopProfileId
    DesktopProfileName = $activation.DesktopProfileName
    DesktopLaunched    = $activation.DesktopLaunched
}
