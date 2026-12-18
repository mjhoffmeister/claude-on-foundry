#requires -Version 7.0
$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) "Foundry Work IQ setup $([Guid]::NewGuid().ToString('N'))"
try {
    $scripts = Join-Path $root 'scripts'
    $local = Join-Path $root 'local'
    $desktop = Join-Path $local 'Claude-3p'
    [void][IO.Directory]::CreateDirectory($scripts)
    [void][IO.Directory]::CreateDirectory($desktop)
    foreach ($file in 'Enable-FoundryDesktopWorkIQ.ps1', 'FoundryDesktop.WorkIQ.ps1') {
        Copy-Item -LiteralPath "$PSScriptRoot\..\scripts\$file" -Destination $scripts
    }

    Add-Content -LiteralPath "$scripts\FoundryDesktop.WorkIQ.ps1" -Value @'

function Get-FoundryDesktopWorkIQLocalAppData { $local }
function Install-FoundryDesktopWorkIQPackage {
    param($Prefix, $Version)
    $events.Add("install:$Version")
    [void][IO.Directory]::CreateDirectory($Prefix)
    [IO.File]::WriteAllText((Join-Path $Prefix 'workiq.cmd'), 'inert')
}
'@
    Set-Content -LiteralPath "$scripts\FoundryDesktop.Activation.ps1" -Value @'
function Assert-FoundryDesktopUnmanaged {}
function Assert-FoundryDesktopFullyQuit {
    if ($state.Running) { throw 'Fully quit Claude Desktop.' }
}
function Get-FoundryDesktopRegisteredAppId { 'Claude_pzs8sxrjxfjjc!Claude' }
function Initialize-FoundryDesktopLauncher {}
function Start-FoundryDesktopRegisteredApp { $events.Add('launch') }
'@
    Set-Content -LiteralPath "$scripts\Set-FoundryDesktopWorkIQ.ps1" -Value @'
[CmdletBinding(SupportsShouldProcess)]
param($ConfigPath, $WorkIQPath)
if ($ConfigPath -cne $config -or !(Test-Path -LiteralPath $WorkIQPath -PathType Leaf)) { throw 'Unexpected registration target.' }
$events.Add('register')
[pscustomobject]@{ Status = 'Registered'; BackupPath = "$ConfigPath.bak" }
'@
    Set-Content -LiteralPath "$scripts\Test-FoundryWorkIQMcp.ps1" -Value @'
param($ConfigPath, $WorkIQPath)
if ($ConfigPath -cne $config -or !(Test-Path -LiteralPath $WorkIQPath -PathType Leaf)) { throw 'Unexpected smoke target.' }
$events.Add('smoke')
if ($state.Blocked) { [pscustomobject]@{ Status = 'blocked'; BlockedStage = 'initialize'; Message = 'fixture timeout' }; return }
[pscustomobject]@{ Status = 'ok'; Version = '1.0.1'; ToolCount = 15 }
'@

    $setup = Join-Path $scripts 'Enable-FoundryDesktopWorkIQ.ps1'
    $config = Join-Path $desktop 'claude_desktop_config.json'
    $profile = Join-Path $desktop 'foundry-profile.json'
    [IO.File]::WriteAllText($profile, 'unchanged')
    $events = [Collections.Generic.List[string]]::new()
    $state = @{ Running = $false; Blocked = $false }

    $preview = & $setup -WhatIf
    if ($preview.Status -cne 'NotChanged' -or $preview.ConfigPath -cne $config -or $events.Count) {
        throw 'Preview did not resolve the config without executing setup stages.'
    }
    $state.Running = $true
    $message = try { & $setup; '' } catch { $_.Exception.Message }
    if ($message -notlike '*Fully quit Claude Desktop*' -or $events.Count) { throw 'Setup proceeded while Claude was open.' }
    $state.Running = $false

    $result = & $setup
    if (($events -join ',') -cne 'install:1.0.1,register,smoke,launch' -or $result.Status -cne 'Ready' -or
        $result.ToolCount -ne 15 -or $result.DesktopLaunched -ne $true -or $result.BackupPath -cne "$config.bak") {
        throw 'Setup did not install, register, verify and launch in order.'
    }

    $events.Clear()
    $state.Blocked = $true
    $message = try { & $setup; '' } catch { $_.Exception.Message }
    if (($events -join ',') -cne 'register,smoke' -or $message -notlike '*fixture timeout*Registration remains*' -or
        $message -notlike '*Previous config*') { throw 'A failed verification launched Claude or omitted recovery context.' }
    $state.Blocked = $false

    [void][IO.Directory]::CreateDirectory((Join-Path $local 'Packages\Claude_pzs8sxrjxfjjc\LocalCache\Local\Claude-3p'))
    $events.Clear()
    $message = try { & $setup; '' } catch { $_.Exception.Message }
    if ($message -notlike '*Cannot identify one*Specify -ConfigPath*' -or $events.Count) {
        throw 'Ambiguous discovery should stop before any install or registration.'
    }
    $result = & $setup -ConfigPath $config -NoLaunch
    if (($events -join ',') -cne 'register,smoke' -or $result.DesktopLaunched -ne $false -or
        [IO.File]::ReadAllText($profile) -cne 'unchanged') {
        throw 'An explicit path did not reuse the existing package or changed the inference profile.'
    }
    'Work IQ one-command setup checks passed.'
} finally {
    if ([IO.Directory]::Exists($root)) { [IO.Directory]::Delete($root, $true) }
}
