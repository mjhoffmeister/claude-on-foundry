[CmdletBinding()]
param(
    $Connection,
    [string]$ConnectionPath,
    [string]$AnthropicBaseUrl,
    [string]$TenantId,
    [string[]]$DeploymentName,

    [Parameter(Mandatory = $true)]
    [string]$OutputPath,

    [ValidateRange(1, 86369)]
    [int]$HelperTtlSec = 300,

    [string]$HelperPath = "$PSScriptRoot\Get-FoundryBearerGatewayCredential.cmd",
    [switch]$WebResearchEgress,
    [string[]]$AdditionalEgressAllowedHost = @()
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\scripts\FoundryConnection.Common.ps1"
. "$PSScriptRoot\..\scripts\FoundryDesktop.Profile.ps1"

$hasDirectInput = $PSBoundParameters.ContainsKey('AnthropicBaseUrl') -or
    $PSBoundParameters.ContainsKey('TenantId') -or
    $PSBoundParameters.ContainsKey('DeploymentName')
if ($hasDirectInput) {
    if ($null -ne $Connection -or -not [string]::IsNullOrWhiteSpace($ConnectionPath)) {
        throw 'Use direct endpoint, tenant, and deployment values or Connection/ConnectionPath, not both.'
    }
    if ([string]::IsNullOrWhiteSpace($AnthropicBaseUrl) -or
        [string]::IsNullOrWhiteSpace($TenantId) -or
        -not $DeploymentName -or @($DeploymentName).Count -eq 0) {
        throw 'Direct input requires AnthropicBaseUrl, TenantId, and at least one DeploymentName.'
    }

    $Connection = [pscustomobject]@{
        anthropicBaseUrl = $AnthropicBaseUrl
        tenantId         = $TenantId
        deployments      = @($DeploymentName | ForEach-Object { [pscustomobject]@{ name = $_ } })
    }
    $normalizedConnection = Read-FoundryConnection -Connection $Connection
} else {
    $normalizedConnection = Read-FoundryConnection -Connection $Connection -ConnectionPath $ConnectionPath
}
$absoluteHelperPath = Resolve-FoundryDesktopHelperPath $HelperPath
$allowedHosts = @(Get-FoundryDesktopEgressHosts -WebResearchEgress:$WebResearchEgress `
    -AdditionalEgressAllowedHost $AdditionalEgressAllowedHost)

$profile = [ordered]@{
    inferenceProvider               = 'gateway'
    inferenceGatewayAuthScheme      = 'bearer'
    inferenceCredentialKind         = 'helper-script'
    inferenceGatewayBaseUrl         = $normalizedConnection.anthropicBaseUrl
    inferenceCredentialHelper       = $absoluteHelperPath
    inferenceCredentialHelperArgs   = @('-TenantId', $normalizedConnection.tenantId, '-CacheTtlSec', [string]$HelperTtlSec)
    inferenceCredentialHelperTtlSec = $HelperTtlSec
    inferenceModels                 = @($normalizedConnection.deployments)
}

# An omitted Cowork allowlist preserves Desktop defaults; an empty list would not.
if ($allowedHosts.Count) {
    $profile.coworkEgressAllowedHosts = @($allowedHosts)
}

$json = $profile | ConvertTo-Json -Depth 10
$fullPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath)
$bytes = [Text.UTF8Encoding]::new($false).GetBytes($json + [Environment]::NewLine)

# CreateNew refuses to overwrite an existing profile, even if another process creates it first.
$stream = [IO.File]::Open($fullPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
try {
    $stream.Write($bytes, 0, $bytes.Length)
} finally {
    $stream.Dispose()
}

Write-Output "Created $fullPath"
