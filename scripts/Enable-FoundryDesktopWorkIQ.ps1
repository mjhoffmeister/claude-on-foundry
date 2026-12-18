#requires -Version 7.0
[CmdletBinding(SupportsShouldProcess, PositionalBinding = $false)]
param(
    [ValidateNotNullOrEmpty()] [string]$ConfigPath,
    [ValidateNotNullOrEmpty()] [string]$WorkIQPath,
    [switch]$NoLaunch
)

$ErrorActionPreference = 'Stop'
if (-not $IsWindows) { throw 'Work IQ setup requires Claude Desktop on Windows.' }
. "$PSScriptRoot\FoundryDesktop.WorkIQ.ps1"
. "$PSScriptRoot\FoundryDesktop.Activation.ps1"

Assert-FoundryDesktopUnmanaged
Assert-FoundryDesktopFullyQuit
$appId = Get-FoundryDesktopRegisteredAppId
$local = Get-FoundryDesktopWorkIQLocalAppData
$path = if ($PSBoundParameters.ContainsKey('ConfigPath')) {
    Resolve-FoundryDesktopWorkIQConfigPath $ConfigPath
} else {
    Resolve-FoundryDesktopWorkIQDefaultConfigPath -AppId $appId -LocalAppData $local
}
$version = Get-FoundryDesktopWorkIQVersion
$prefix = Join-Path $local "ClaudeOnFoundry.WorkIQ.$version"
$installPackage = -not $PSBoundParameters.ContainsKey('WorkIQPath') -and $null -eq (Get-FoundryDesktopWorkIQFileAttributes $prefix)
$registered = $null
$stage = 'local setup'

if ($installPackage -and [IO.File]::Exists($path)) {
    $current = Read-FoundryDesktopWorkIQJson $path
    if ($current.ContainsKey('mcpServers')) {
        $servers = $current['mcpServers']
        if ($servers -isnot [Collections.IDictionary] -or
            [Array]::IndexOf([string[]]$current.get_Keys(), 'mcpServers') -lt 0) {
            throw 'The Desktop config must contain a canonical mcpServers object before installing Work IQ.'
        }
        if ($servers.ContainsKey('workiq')) {
            throw 'A Work IQ entry already exists. Supply its trusted installed workiq.cmd with -WorkIQPath, or review the entry in Claude Desktop.'
        }
    }
}

$operations = @()
if ($installPackage) { $operations += "install the pinned Work IQ $version package" }
$operations += 'register and check the local MCP server'
if (-not $NoLaunch) { $operations += 'launch Claude Desktop' }
if (-not $PSCmdlet.ShouldProcess($path, ($operations -join '; '))) {
    [pscustomobject]@{ Status = 'NotChanged'; ConfigPath = $path; Version = $version; DesktopLaunched = $false }
    return
}

try {
    if (-not $NoLaunch) { Initialize-FoundryDesktopLauncher }
    if (-not $PSBoundParameters.ContainsKey('WorkIQPath')) {
        if ($installPackage) {
            $stage = 'private package installation'
            Install-FoundryDesktopWorkIQPackage -Prefix $prefix -Version $version
        }
        $WorkIQPath = Join-Path $prefix 'workiq.cmd'
    }

    $stage = 'local MCP registration'
    Assert-FoundryDesktopUnmanaged
    $registered = & "$PSScriptRoot\Set-FoundryDesktopWorkIQ.ps1" -ConfigPath $path -WorkIQPath $WorkIQPath -Confirm:$false

    $stage = 'MCP smoke test'
    $smoke = & "$PSScriptRoot\Test-FoundryWorkIQMcp.ps1" -ConfigPath $path -WorkIQPath $WorkIQPath
    if ($smoke.Status -cne 'ok') { throw "$($smoke.BlockedStage): $($smoke.Message)" }
    if (-not $NoLaunch) {
        $stage = 'Claude Desktop launch'
        Assert-FoundryDesktopUnmanaged
        Assert-FoundryDesktopFullyQuit
        if ((Get-FoundryDesktopRegisteredAppId) -cne $appId) { throw 'Claude Desktop registration changed during setup.' }
        Start-FoundryDesktopRegisteredApp $appId
    }
    [pscustomobject]@{
        Status            = 'Ready'
        ConfigPath        = $path
        Version           = $smoke.Version
        Registration      = $registered.Status
        BackupPath        = $registered.BackupPath
        ToolCount         = $smoke.ToolCount
        DesktopLaunched   = -not $NoLaunch.IsPresent
    }
} catch {
    if ($registered) {
        $backup = if ($registered.BackupPath) { " Previous config: '$($registered.BackupPath)'." } else { '' }
        throw "Work IQ setup stopped during ${stage}: $($_.Exception.Message) Registration remains in '$path'.$backup See docs\work-iq.md."
    }
    throw "Work IQ setup stopped during ${stage}: $($_.Exception.Message)"
}
