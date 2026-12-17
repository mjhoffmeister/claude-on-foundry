[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$TenantId,

    [ValidateRange(1, 86369)]
    [int]$HelperTtlSec = 300
)

$ErrorActionPreference = 'Stop'
$tenant = [Guid]::Empty
if (-not [Guid]::TryParse($TenantId, [ref]$tenant) -or $tenant -eq [Guid]::Empty) {
    throw 'TenantId must be a non-empty tenant GUID.'
}

$helper = Join-Path $PSScriptRoot 'Get-FoundryCredential.ps1'
$start = [Diagnostics.ProcessStartInfo]::new()
$start.FileName = (Get-Command powershell.exe -CommandType Application -ErrorAction Stop).Source
$start.Arguments = '-NoProfile -NonInteractive -File "{0}" -TenantId {1} -CacheTtlSec {2}' -f `
    $helper, $tenant.ToString(), $HelperTtlSec
$start.UseShellExecute = $false
$start.CreateNoWindow = $true
$start.RedirectStandardOutput = $true
$start.RedirectStandardError = $true
$start.RedirectStandardInput = $true

$process = $null
try {
    $process = [Diagnostics.Process]::Start($start)
    $process.StandardInput.Close()
    # Drain both pipes without sending the token or raw diagnostics to the terminal.
    $stdoutTask = $process.StandardOutput.ReadToEndAsync()
    $stderrTask = $process.StandardError.ReadToEndAsync()
    if (-not $process.WaitForExit(50000)) {
        $process.Kill()
        $process.WaitForExit()
        throw 'Credential check timed out.'
    }

    $output = $stdoutTask.GetAwaiter().GetResult()
    $diagnostic = $stderrTask.GetAwaiter().GetResult()
    if ($process.ExitCode -ne 0 -or
        $diagnostic.Length -ne 0 -or
        $output -cnotmatch '\A[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+(\r?\n)?\z') {
        throw 'Credential check failed. Renew the approved Azure CLI session and verify the tenant and access.'
    }

    Write-Output 'Credential helper succeeded. Inference authorization and connectivity are not verified.'
} finally {
    $output = $null
    if ($process) {
        $process.Dispose()
    }
}
