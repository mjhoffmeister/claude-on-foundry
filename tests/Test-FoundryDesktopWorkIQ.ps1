[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$register = Join-Path $PSScriptRoot '..\scripts\Set-FoundryDesktopWorkIQ.ps1'
. "$PSScriptRoot\..\scripts\FoundryDesktop.WorkIQ.ps1"

function Assert-WorkIQTest {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

function Assert-WorkIQFailure {
    param([scriptblock]$Action, [string]$Expected)
    try { $null = & $Action }
    catch {
        if ($_.Exception.Message -like "*$Expected*") { return }
        throw
    }
    throw "Expected an error containing '$Expected'."
}

# Fake only the file hashes of inert fixtures, not the resolver, Node verification, or file writes.
$realGetFileHash = Get-Command Microsoft.PowerShell.Utility\Get-FileHash
function Get-FileHash {
    param([IO.FileStream]$InputStream, [string]$Algorithm, $ErrorAction)
    $actual = & $realGetFileHash -InputStream $InputStream -Algorithm $Algorithm -ErrorAction $ErrorAction
    if ($fixtures.ContainsKey($actual.Hash)) {
        return [pscustomobject]@{ Hash = $fixtures[$actual.Hash] }
    }
    $actual
}

function Get-Process {
    param($ErrorAction)
    if ($activity.ClaudeRunning) { [pscustomobject]@{ ProcessName = 'Claude-3p' } }
}

$temp = (Get-Item -LiteralPath ([IO.Path]::GetTempPath())).FullName
$root = [IO.Path]::Combine($temp, "foundry workiq & $([guid]::NewGuid().ToString('N'))")
$prefix = Join-Path $root 'approved npm'
$workiq = Join-Path $prefix 'workiq.cmd'
$package = Join-Path $prefix 'node_modules\@microsoft\workiq'
$manifest = Join-Path $package 'package.json'
$config = Join-Path $root 'claude_desktop_config.json'
$utf8 = [Text.UTF8Encoding]::new($false)
$bom = [Text.UTF8Encoding]::new($true)
$fixtures = @{}
$activity = @{ ClaudeRunning = $false }

try {
    foreach ($directory in $prefix, "$package\bin\win-x64", "$package\lib") {
        $null = [IO.Directory]::CreateDirectory($directory)
    }
    [IO.File]::WriteAllText($workiq, '@exit /b 99', $utf8)
    $packageFiles = @{
        'package.json' = @('{"name":"@microsoft/workiq","version":"1.0.1","bin":{"workiq":"bin/workiq.js"}}', 'B8A8A67D84400EE65E6F3D978426A500B0C987DD6DDE9621869AB9A4258A4084')
        'bin\workiq.js' = @('throw Error("Registration must not launch this fixture");', 'A52C8FC736388694DE56508C44CAE2A15F6241F71253A44489D9C5C0CB9D4147')
        'lib\install.js' = @('// inert fixture', 'D7D0B831D538B24AB3F3FBB1EAEC7775AAD6D20C346DD4DB799251079801092D')
        'bin\win-x64\workiq.exe' = @('not an executable', 'B5C002409EB2646A7C2DE91EBEAA7B50974FE30C258312591E4B29F62466040C')
    }
    foreach ($item in $packageFiles.GetEnumerator()) {
        $path = Join-Path $package $item.Key
        [IO.File]::WriteAllText($path, $item.Value[0], $utf8)
        $stream = [IO.File]::OpenRead($path)
        try { $testHash = (& $realGetFileHash -InputStream $stream -Algorithm SHA256).Hash }
        finally { $stream.Dispose() }
        $fixtures[$testHash] = $item.Value[1]
    }
    $launcher = Resolve-FoundryDesktopWorkIQ -WorkIQPath $workiq
    Assert-WorkIQTest ($launcher.Version -ceq '1.0.1' -and [IO.Path]::GetFileName($launcher.Command) -ceq 'node.exe' -and
        $launcher.Args[0] -ceq "$package\bin\workiq.js" -and $launcher.Args[1] -ceq 'mcp') 'Unexpected pinned launcher.'
    Assert-WorkIQFailure { & $register -WorkIQPath $workiq } 'Specify -ConfigPath'

    $dryRun = & $register -ConfigPath $config -WorkIQPath $workiq -WhatIf
    Assert-WorkIQTest ($dryRun.Status -eq 'NotWritten' -and @(Get-ChildItem -LiteralPath $root -File).Count -eq 0) 'WhatIf created files.'

    Push-Location -LiteralPath $root
    try { $created = & $register -ConfigPath '.\claude_desktop_config.json' -WorkIQPath $workiq }
    finally { Pop-Location }
    $installed = Read-FoundryDesktopWorkIQJson $config
    Assert-WorkIQTest ($created.Status -eq 'Registered' -and $created.ConfigPath -ceq $config -and -not $created.BackupPath -and
        (Test-FoundryDesktopWorkIQEntry $installed['mcpServers']['workiq'] $launcher)) 'New config did not register the exact entry.'

    $sample = @'
{
  "extension": {"unrelated": [-0, 1e5000, "\uD83D\uDE00", null, []]},
  "mcpServers": {"existing-server":{"command":"another","args":["a"]}},
  "mcp\u00ADServers": {},
  "toolPermissions": {"default":"ask"}
}
'@
    [IO.File]::WriteAllText($config, $sample, $bom)
    $before = [IO.File]::ReadAllBytes($config)
    $merged = & $register -ConfigPath $config -WorkIQPath $workiq
    $after = [IO.File]::ReadAllBytes($config)
    $comparer = [Collections.StructuralComparisons]::StructuralEqualityComparer
    $installed = Read-FoundryDesktopWorkIQJson $config
    Assert-WorkIQTest ($merged.Status -eq 'Registered' -and [IO.Path]::GetDirectoryName($merged.BackupPath) -ceq $root -and
        $comparer.Equals([IO.File]::ReadAllBytes($merged.BackupPath), $before) -and
        $after[0] -eq 0xEF -and $after[1] -eq 0xBB -and $after[2] -eq 0xBF -and
        (Test-FoundryDesktopWorkIQEntry $installed['mcpServers']['workiq'] $launcher)) 'Merge lost the BOM, exact backup, or Work IQ entry.'
    $actual = $utf8.GetString($after, 3, $after.Length - 3)
    $added = ',"workiq":' + ([ordered]@{ command = $launcher.Command; args = $launcher.Args } | ConvertTo-Json -Depth 2 -Compress)
    Assert-WorkIQTest ($actual.Replace($added, '') -ceq $sample) 'Merge modified unrelated bytes or settings.'
    $again = & $register -ConfigPath $config -WorkIQPath $workiq
    Assert-WorkIQTest ($again.Status -eq 'Unchanged' -and -not $again.BackupPath -and
        $comparer.Equals([IO.File]::ReadAllBytes($config), $after)) 'An identical registration was rewritten.'

    foreach ($case in @(
        @{ Json = '{"mcpServers":{},"mcpServers":{}}'; Error = 'unambiguous' },
        @{ Json = '{"x":{"name":1,"\u006eame":2}}'; Error = 'unambiguous' },
        @{ Json = '{"x":{"name":1,"Name":2}}'; Error = 'unambiguous' },
        @{ Json = '{"mcpServers":{"workiq":{},"work\u0069q":{}}}'; Error = 'unambiguous' },
        @{ Json = '{"mcpServers":{"WORKIQ":{"command":"untrusted","args":["mcp"]}}}'; Error = 'conflicting Work IQ' },
        @{ Json = '{"mcpServers":{"workiq":null}}'; Error = 'conflicting Work IQ' },
        @{ Json = '{"mcpServers":[]}'; Error = 'JSON object' },
        @{ Json = '{"McpServers":{}}'; Error = 'canonical mcpServers' },
        @{ Json = '{"mcpServers":{},}'; Error = 'unambiguous' },
        @{ Json = '{"items":[1,]}'; Error = 'unambiguous' },
        @{ Json = '{"n":01}'; Error = 'unambiguous' },
        @{ Json = '{"n":NaN}'; Error = 'unambiguous' },
        @{ Json = '{"n":"\q"}'; Error = 'unambiguous' },
        @{ Json = '{"n":"\uD800"}'; Error = 'unambiguous' },
        @{ Json = '{/* comment */"mcpServers":{}}'; Error = 'unambiguous' },
        @{ Json = '{}{}'; Error = 'unambiguous' },
        @{ Json = ''; Error = 'unambiguous' }
    )) {
        [IO.File]::WriteAllText($config, $case.Json, $utf8)
        Assert-WorkIQFailure { & $register -ConfigPath $config -WorkIQPath $workiq } $case.Error
        Assert-WorkIQTest ([IO.File]::ReadAllText($config) -ceq $case.Json) "Refused config was modified: $($case.Json)"
    }
    $invalidUtf8 = [byte[]](0x7B, 0x22, 0xC0, 0xAF, 0x22, 0x3A, 0x30, 0x7D)
    [IO.File]::WriteAllBytes($config, $invalidUtf8)
    Assert-WorkIQFailure { & $register -ConfigPath $config -WorkIQPath $workiq } 'unambiguous'
    Assert-WorkIQTest ($comparer.Equals([IO.File]::ReadAllBytes($config), $invalidUtf8)) 'Refused invalid UTF-8 was modified.'

    $unsafe = [ordered]@{ command = $launcher.Command; args = $launcher.Args; env = @{} }
    [IO.File]::WriteAllText($config, (@{ mcpServers = @{ workiq = $unsafe } } | ConvertTo-Json -Depth 4), $utf8)
    Assert-WorkIQFailure { & $register -ConfigPath $config -WorkIQPath $workiq } 'conflicting Work IQ'
    $unsafe.Remove('env')
    $unsafe['args'] = @($launcher.Args[0], ('mcp' + [char]0xAD))
    [IO.File]::WriteAllText($config, (@{ mcpServers = @{ workiq = $unsafe } } | ConvertTo-Json -Depth 4), $utf8)
    Assert-WorkIQFailure { & $register -ConfigPath $config -WorkIQPath $workiq } 'conflicting Work IQ'
    Assert-WorkIQFailure { & $register -ConfigPath (Join-Path $root 'foundry-profile.json') -WorkIQPath $workiq } 'exact claude_desktop_config.json'
    Assert-WorkIQFailure { & $register -ConfigPath (Join-Path $root 'missing\claude_desktop_config.json') -WorkIQPath $workiq } 'non-linked parent directories'

    [IO.File]::WriteAllText($config, '{}', $utf8)
    $activity.ClaudeRunning = $true
    Assert-WorkIQFailure { & $register -ConfigPath $config -WorkIQPath $workiq } 'Fully quit Claude Desktop'
    $dryRun = & $register -ConfigPath $config -WorkIQPath $workiq -WhatIf
    Assert-WorkIQTest ($dryRun.Status -eq 'NotWritten' -and [IO.File]::ReadAllText($config) -ceq '{}') 'Claude process refusal or WhatIf changed the config.'
    $activity.ClaudeRunning = $false

    Assert-WorkIQFailure { Save-FoundryDesktopWorkIQConfig -Path $config -Bytes $utf8.GetBytes('{"new":true}') -Expected $utf8.GetBytes('{"stale":true}') } 'changed during registration'
    Assert-WorkIQFailure { Save-FoundryDesktopWorkIQConfig -Path $config -Bytes $utf8.GetBytes('{"new":true}') } 'already exists'
    Assert-WorkIQTest ([IO.File]::ReadAllText($config) -ceq '{}' -and
        @(Get-ChildItem -LiteralPath $root -File -Filter '*.tmp').Count -eq 0 -and
        @(Get-ChildItem -LiteralPath $root -File -Filter '*.bak').Count -eq 1) 'Race refusals changed live bytes or left extra files.'

    [IO.File]::WriteAllText($manifest, $packageFiles['package.json'][0].Replace('1.0.1', '0.2.8'), $utf8)
    Assert-WorkIQFailure { & $register -ConfigPath $config -WorkIQPath $workiq } 'Preview 0.x releases are not supported'
    [IO.File]::WriteAllText($manifest, $packageFiles['package.json'][0], $utf8)
    [IO.File]::WriteAllText("$package\lib\install", 'shadow', $utf8)
    Assert-WorkIQFailure { & $register -ConfigPath $config -WorkIQPath $workiq } 'shadow the Work IQ'
    [IO.File]::Delete("$package\lib\install")
    $prefixNode = Join-Path $prefix 'node.exe'
    [IO.File]::WriteAllText($prefixNode, 'not a signed runtime', $utf8)
    Assert-WorkIQFailure { & $register -ConfigPath $config -WorkIQPath $workiq } 'OpenJS-signed Node.js'
    [IO.File]::Delete($prefixNode)
    [IO.File]::WriteAllText("$package\bin\win-x64\workiq.exe", 'tampered', $utf8)
    Assert-WorkIQFailure { & $register -ConfigPath $config -WorkIQPath $workiq } 'integrity check failed'
    Assert-WorkIQTest ([IO.File]::ReadAllText($config) -ceq '{}') 'A refused launcher modified the config.'

    'Work IQ registration tests passed.'
} finally {
    if ([IO.Directory]::Exists($root)) { [IO.Directory]::Delete($root, $true) }
}
