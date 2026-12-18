$ErrorActionPreference = 'Stop'
$starter = Split-Path -Parent $PSScriptRoot
. "$starter\scripts\FoundryDesktop.Activation.ps1"

function Assert-ActivationTest($Condition, [string]$Message) {
    if (-not $Condition) { throw "$($trial.Name): $Message" }
}

function Assert-ActivationRefused([scriptblock]$Action, [string]$Message) {
    $failure = $null
    try { & $Action | Out-Null }
    catch { $failure = $_ }
    Assert-ActivationTest ($null -ne $failure -and $failure.Exception.Message -like "*$Message*") `
        "Expected refusal containing '$Message', got '$failure'."
}

function Write-ActivationFixture([string]$Path, [string]$Text) {
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}

function Get-FoundryDesktopActivationStorePath { $trial.Store }

function Get-StartApps {
    [CmdletBinding()]
    param()
    if ($trial.UnreadableApps) { throw 'Simulated registration read failure.' }
    [pscustomobject]@{ Name = 'Claude'; AppID = 'Claude_pzs8sxrjxfjjc!Claude' }
    if ($trial.AmbiguousApps) { [pscustomobject]@{ Name = 'Claude Desktop'; AppID = 'Other.Claude' } }
}

function Assert-FoundryDesktopUnmanaged {
    $trial.PolicyChecks++
    if ($trial.Managed -or ($trial.Name -eq 'policy-race' -and $trial.PolicyChecks -eq 4) -or
        ($trial.Name -eq 'policy-after-select' -and $trial.PolicyChecks -eq 5)) {
        throw 'Simulated Claude policy is present.'
    }
}

function Assert-FoundryDesktopFullyQuit {
    $trial.ProcessChecks++
    if ($trial.Running -or ($trial.Name -eq 'running-after-select' -and $trial.ProcessChecks -ge 5)) {
        throw 'Simulated Claude process is still running.'
    }
}

function Start-FoundryDesktopRegisteredApp($AppId) {
    $trial.Launches++
    Assert-ActivationTest ($AppId -ceq 'Claude_pzs8sxrjxfjjc!Claude') 'Wrong app ID dispatched.'
    $saved = [IO.File]::ReadAllText($trial.Meta) | ConvertFrom-Json
    $trial.AppliedAtLaunch = $saved.appliedId
    Assert-ActivationTest ([IO.File]::Exists((Join-Path $trial.Store "$($saved.appliedId).json"))) 'Launch preceded publication.'
    if ($trial.Name -eq 'launch-failure') { throw 'Simulated native activation failure.' }
}

$realReplace = ${function:Set-FoundryDesktopActivationMetadata}
function Set-FoundryDesktopActivationMetadata {
    param([string]$StagedPath, [string]$Path, [string]$BackupPath, [switch]$NewStore)
    if ($trial.Name -eq 'replace-failure') { throw 'Simulated replacement failure.' }
    if ($trial.Name -eq 'replace-race') { [IO.File]::WriteAllBytes($Path, $trial.ExternalBytes) }
    & $realReplace @PSBoundParameters
}

$temp = Join-Path ([IO.Path]::GetTempPath()) "Foundry Desktop Activation $([Guid]::NewGuid())"
try {
    [void][IO.Directory]::CreateDirectory($temp)
    $helper = Join-Path $temp 'Fake credential helper.cmd'
    Write-ActivationFixture $helper "@type nul > `"%~dp0helper-was-invoked`"`r`n@exit /b 127"
    $generated = Join-Path $temp 'Generated profile.json'
    $tenant = 'ac7c8e9a-3ca4-4237-81dd-bf954296d093'
    & "$starter\claude-desktop\New-FoundryGatewayProfile.ps1" -OutputPath $generated -HelperPath $helper `
        -AnthropicBaseUrl 'https://activation-test.services.ai.azure.com/anthropic' -TenantId $tenant `
        -DeploymentName 'claude-sonnet-5', 'claude-haiku-4-5' -WebResearchEgress | Out-Null
    $expectedProfile = [IO.File]::ReadAllBytes($generated)
    $oldId = [Guid]::NewGuid().ToString()
    $secondId = [Guid]::NewGuid().ToString()
    $oldBytes = [byte[]]@(1, 21, 255, 0)
    $oldMetadata = "{`r`n  `"appliedId`": `"$oldId`", `"entries`": [{`"id`":`"$oldId`",`"name`":`"Earlier`"}]`r`n}`r`n"

    foreach ($case in @('existing', 'fresh', 'empty', 'empty-index', 'alias', 'profile-invalid', 'credential-field',
        'missing-helper', 'untrusted-helper',
        'malformed', 'duplicate-field', 'duplicate-id', 'unsupported-metadata', 'orphan', 'collision', 'managed', 'running',
        'unreadable-apps', 'ambiguous-apps', 'target-drift', 'policy-race', 'policy-after-select', 'replace-failure', 'replace-race',
        'running-after-select', 'launch-failure')) {
        $store = Join-Path $temp "$case\Claude-3p\configLibrary"
        $trial = @{
            Name = $case; Store = $store; Meta = Join-Path $store '_meta.json'
            OldProfile = Join-Path $store "$oldId.json"; Launches = 0; PolicyChecks = 0; ProcessChecks = 0
        }
        if ($case -ne 'fresh') { [void][IO.Directory]::CreateDirectory($store) }
        if ($case -eq 'empty-index') { Write-ActivationFixture $trial.Meta '{"appliedId":null,"entries":[]}' }
        if ($case -notin @('fresh', 'empty', 'empty-index', 'orphan')) {
            Write-ActivationFixture $trial.Meta $oldMetadata
            [IO.File]::WriteAllBytes($trial.OldProfile, $oldBytes)
        }
        switch ($case) {
            { $_ -in @('existing', 'collision') } {
                Write-ActivationFixture $trial.Meta ('{{"appliedId":"{0}","entries":[{{"id":"{0}","name":"Earlier"}},{{"id":"{1}","name":"Earlier"}}]}}' -f $oldId, $secondId)
                $trial.SecondProfile = Join-Path $store "$secondId.json"
                [IO.File]::WriteAllBytes($trial.SecondProfile, $oldBytes)
            }
            'malformed' { Write-ActivationFixture $trial.Meta '{"entries":[' }
            'duplicate-field' { Write-ActivationFixture $trial.Meta '{"appliedId":null,"entries":[],"entries":[]}' }
            'duplicate-id' {
                Write-ActivationFixture $trial.Meta "{`"appliedId`":`"$oldId`",`"entries`":[{`"id`":`"$oldId`",`"name`":`"Earlier`"},{`"id`":`"$oldId`",`"name`":`"Other`"}]}"
            }
            'unsupported-metadata' { Write-ActivationFixture $trial.Meta '{"appliedId":null,"entries":[],"future":1}' }
            'orphan' { [IO.File]::WriteAllBytes($trial.OldProfile, $oldBytes) }
            'managed' { $trial.Managed = $true }
            'running' { $trial.Running = $true }
            'unreadable-apps' { $trial.UnreadableApps = $true }
            'ambiguous-apps' { $trial.AmbiguousApps = $true }
        }
        $present = [IO.Directory]::Exists($store)
        $priorFiles = if ($present) { [IO.Directory]::GetFiles($store) } else { @() }
        $before = if ([IO.File]::Exists($trial.Meta)) { [IO.File]::ReadAllBytes($trial.Meta) } else { $null }

        switch ($case) {
            'malformed' { Assert-ActivationRefused { Get-FoundryDesktopActivationTarget Foundry } 'valid, unambiguous JSON' }
            'duplicate-field' { Assert-ActivationRefused { Get-FoundryDesktopActivationTarget Foundry } 'valid, unambiguous JSON' }
            'duplicate-id' { Assert-ActivationRefused { Get-FoundryDesktopActivationTarget Foundry } 'invalid or ambiguous entry' }
            'unsupported-metadata' { Assert-ActivationRefused { Get-FoundryDesktopActivationTarget Foundry } 'unsupported structure' }
            'orphan' { Assert-ActivationRefused { Get-FoundryDesktopActivationTarget Foundry } 'no metadata' }
            'collision' { Assert-ActivationRefused { Get-FoundryDesktopActivationTarget eARLIER } 'new -ProfileName' }
            'managed' { Assert-ActivationRefused { Get-FoundryDesktopActivationTarget Foundry } 'policy is present' }
            'running' { Assert-ActivationRefused { Get-FoundryDesktopActivationTarget Foundry } 'still running' }
            'unreadable-apps' { Assert-ActivationRefused { Get-FoundryDesktopActivationTarget Foundry } 'Cannot verify' }
            'ambiguous-apps' { Assert-ActivationRefused { Get-FoundryDesktopActivationTarget Foundry } 'unambiguous registration' }
            default {
                $target = Get-FoundryDesktopActivationTarget -ProfileName 'New Foundry profile'
                Assert-ActivationTest ([IO.Directory]::Exists($store) -eq $present) 'Target preflight created the store.'
                $path = $generated
                $expectedHelper = $helper
                $expectedError = $null
                switch ($case) {
                    'alias' {
                        $alias = [pscustomobject]@{ name = 'probe-78429'; behavesAs = 'claude-sonnet-5' }
                        Assert-ActivationRefused {
                            Assert-FoundryDesktopActivationProfile @{ deployments = @($alias) }
                        } 'exact, canonical Claude model IDs'
                        Assert-ActivationRefused {
                            Assert-FoundryDesktopActivationProfile @{
                                deployments = @([pscustomobject]@{ name = 'claude-sonnet-5'; behavesAs = 'claude-opus-5' })
                            }
                        } 'different Claude model'
                        $path = Join-Path $temp "$case.json"
                        $profile = [IO.File]::ReadAllText($generated) | ConvertFrom-Json
                        $profile.inferenceModels = @($alias)
                        Write-ActivationFixture $path ($profile | ConvertTo-Json -Depth 10)
                        $expectedError = 'exact, canonical Claude model IDs'
                    }
                    'profile-invalid' {
                        $path = Join-Path $temp "$case.json"
                        Write-ActivationFixture $path '[{"inferenceProvider":"gateway"}]'
                        $expectedError = 'valid, unambiguous JSON'
                    }
                    'credential-field' {
                        $path = Join-Path $temp "$case.json"
                        $profile = [IO.File]::ReadAllText($generated) | ConvertFrom-Json
                        $profile | Add-Member -NotePropertyName inferenceGatewayApiKey -NotePropertyValue 'test-only'
                        Write-ActivationFixture $path ($profile | ConvertTo-Json -Depth 10)
                        $expectedError = 'not a valid Foundry Gateway/Bearer helper profile'
                    }
                    'missing-helper' {
                        $path = Join-Path $temp "$case.json"
                        $profile = [IO.File]::ReadAllText($generated) | ConvertFrom-Json
                        $expectedHelper = Join-Path $temp 'Missing.cmd'
                        $profile.inferenceCredentialHelper = $expectedHelper
                        Write-ActivationFixture $path ($profile | ConvertTo-Json -Depth 10)
                        $expectedError = 'Cannot resolve the trusted credential helper'
                    }
                    'target-drift' {
                        Write-ActivationFixture $trial.Meta ($oldMetadata + ' ')
                        $before = [IO.File]::ReadAllBytes($trial.Meta)
                        $expectedError = 'target changed'
                    }
                    { $_ -in @('policy-race', 'policy-after-select') } { $expectedError = 'policy is present' }
                    'replace-failure' { $expectedError = 'replacement failure' }
                    'replace-race' {
                        $trial.ExternalBytes = [Text.Encoding]::UTF8.GetBytes($oldMetadata + ' ')
                        $before = $trial.ExternalBytes
                        $expectedError = 'changed during the atomic replacement'
                    }
                    'running-after-select' { $expectedError = 'No further recovery was attempted' }
                    'launch-failure' { $expectedError = 'launch could not be confirmed' }
                }
                if ($case -eq 'untrusted-helper') {
                    Assert-ActivationRefused {
                        Install-FoundryDesktopProfile -ProfilePath $path -Target $target
                    } 'does not reference the trusted credential helper'
                } elseif ($expectedError) {
                    Assert-ActivationRefused {
                        Install-FoundryDesktopProfile -ProfilePath $path -Target $target -ExpectedHelperPath $expectedHelper
                    } $expectedError
                } else {
                    $result = @(Install-FoundryDesktopProfile -ProfilePath $path -Target $target -ExpectedHelperPath $helper)
                    Assert-ActivationTest ($result.Count -eq 1 -and $result[0].DesktopLaunched -eq $true -and
                        $result[0].DesktopProfileName -ceq 'New Foundry profile') 'Wrong structured result.'
                    $meta = [IO.File]::ReadAllText($trial.Meta) | ConvertFrom-Json
                    $id = $result[0].DesktopProfileId
                    $latest = $meta.entries[-1]
                    Assert-ActivationTest ($meta.appliedId -ceq $id -and $latest.id -ceq $id -and
                        $latest.name -ceq $result[0].DesktopProfileName -and $trial.AppliedAtLaunch -ceq $id) 'Wrong applied entry.'
                    $savedBytes = [IO.File]::ReadAllBytes((Join-Path $store "$id.json"))
                    Assert-ActivationTest (Test-FoundryDesktopBytesEqual $savedBytes $expectedProfile) 'Generated profile or helper path changed.'
                    if ($case -eq 'existing') {
                        Assert-ActivationTest ($meta.entries.Count -eq 3 -and $meta.entries[0].id -ceq $oldId -and
                            $meta.entries[1].id -ceq $secondId -and $meta.entries[0].name -ceq 'Earlier' -and
                            $meta.entries[1].name -ceq 'Earlier') 'Existing entries with duplicate display names were not preserved.'
                        Assert-ActivationTest (Test-FoundryDesktopBytesEqual ([IO.File]::ReadAllBytes($trial.SecondProfile)) $oldBytes) `
                            'Second existing profile was modified.'
                    } else {
                        Assert-ActivationTest ($meta.entries.Count -eq 1) 'New store has unexpected profile entries.'
                    }
                    Assert-ActivationTest (@([IO.Directory]::GetFiles($store, '.foundry-*')).Count -eq 0) 'Unexpected temporary or backup files.'
                }
            }
        }

        if ($case -in @('existing', 'fresh', 'empty', 'empty-index', 'launch-failure')) {
            Assert-ActivationTest ($trial.Launches -eq 1) 'Expected exactly one launch dispatch.'
        } else {
            Assert-ActivationTest ($trial.Launches -eq 0) 'Launch dispatched for a refused activation.'
        }
        if ($case -in @('running-after-select', 'launch-failure')) {
            $meta = [IO.File]::ReadAllText($trial.Meta) | ConvertFrom-Json
            $backup = Join-Path $store ".foundry-$($meta.appliedId).previous"
            Assert-ActivationTest ($meta.appliedId -ne $oldId -and
                (Test-FoundryDesktopBytesEqual ([IO.File]::ReadAllBytes($backup)) $before)) 'Unsafe rollback or missing original metadata.'
        } elseif ($case -notin @('existing', 'fresh', 'empty', 'empty-index')) {
            $actual = if ([IO.File]::Exists($trial.Meta)) { [IO.File]::ReadAllBytes($trial.Meta) } else { $null }
            Assert-ActivationTest ((Test-FoundryDesktopBytesEqual $actual $before) -and
                @([IO.Directory]::GetFiles($store)).Count -eq @($priorFiles).Count) 'Failed activation left store changes.'
        }
        if ($trial.OldProfile -in $priorFiles) {
            Assert-ActivationTest (Test-FoundryDesktopBytesEqual ([IO.File]::ReadAllBytes($trial.OldProfile)) $oldBytes) 'Earlier profile was modified.'
        }
    }
    Assert-ActivationTest (-not [IO.File]::Exists((Join-Path $temp 'helper-was-invoked'))) 'Validation executed the helper.'
    'Desktop activation checks passed.'
} finally {
    if ([IO.Directory]::Exists($temp)) { [IO.Directory]::Delete($temp, $true) }
}
