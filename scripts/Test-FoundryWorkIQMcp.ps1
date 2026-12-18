#requires -Version 7.0
[CmdletBinding(PositionalBinding = $false)]
param(
    [ValidateNotNullOrEmpty()]
    [string]$ConfigPath,

    [ValidateNotNullOrEmpty()]
    [string]$WorkIQPath,

    [ValidateRange(1, 120)]
    [int]$TimeoutSec = 20,

    [ValidateRange(256, 1048576)]
    [int]$MaxLineBytes = 65536
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if (-not $PSBoundParameters.ContainsKey('ConfigPath')) {
    throw 'Specify -ConfigPath with a registered claude_desktop_config.json file.'
}
. "$PSScriptRoot\FoundryDesktop.WorkIQ.ps1"

foreach ($required in @(
        'Resolve-FoundryDesktopWorkIQ',
        'Resolve-FoundryDesktopWorkIQConfigPath',
        'Read-FoundryDesktopWorkIQJson',
        'Test-FoundryDesktopWorkIQEntry'
    )) {
    if (-not (Get-Command -Name $required -CommandType Function -ErrorAction SilentlyContinue)) {
        throw "Missing shared Work IQ helper function: $required"
    }
}

function Get-FoundryDesktopWorkIQLauncher {
    param([string]$WorkIQPath)

    if ($PSBoundParameters.ContainsKey('WorkIQPath')) {
        return Resolve-FoundryDesktopWorkIQ -WorkIQPath $WorkIQPath
    }
    Resolve-FoundryDesktopWorkIQ
}

function Get-FoundryDesktopWorkIQRegisteredEntry {
    param([string]$ConfigPath)

    $resolvedConfigPath = Resolve-FoundryDesktopWorkIQConfigPath -ConfigPath $ConfigPath
    $document = Read-FoundryDesktopWorkIQJson -Path $resolvedConfigPath
    if ($document -isnot [Collections.IDictionary]) {
        throw 'ConfigPath must contain a top-level JSON object.'
    }

    if ([Array]::IndexOf([string[]]$document.get_Keys(), 'mcpServers') -lt 0 -or $document['mcpServers'] -isnot [Collections.IDictionary]) {
        throw 'ConfigPath must include an mcpServers object.'
    }

    $servers = $document['mcpServers']
    if ([Array]::IndexOf([string[]]$servers.get_Keys(), 'workiq') -lt 0 -or $servers['workiq'] -isnot [Collections.IDictionary]) {
        throw 'ConfigPath mcpServers must include a workiq object entry.'
    }

    [pscustomobject]@{
        ConfigPath = $resolvedConfigPath
        Entry = $servers['workiq']
    }
}

function Write-FoundryDesktopMcpNdjsonMessage {
    param([IO.Stream]$Stream, $Payload, [int]$MaxLineBytes)

    $json = $Payload | ConvertTo-Json -Depth 20 -Compress
    $bytes = [Text.UTF8Encoding]::new($false, $true).GetBytes($json)
    if ($bytes.Length -gt $MaxLineBytes) {
        throw "Outgoing MCP message exceeded MaxLineBytes ($MaxLineBytes)."
    }
    $Stream.Write($bytes, 0, $bytes.Length)
    $Stream.WriteByte(10)
    $Stream.Flush()
}

function Read-FoundryDesktopMcpNdjsonLine {
    param([IO.Stream]$Stream, [Threading.CancellationToken]$CancellationToken, [int]$MaxLineBytes)

    $line = [Collections.Generic.List[byte]]::new()
    while ($true) {
        $single = [byte[]]::new(1)
        $read = $Stream.ReadAsync($single, 0, 1, $CancellationToken).GetAwaiter().GetResult()
        if ($read -le 0) {
            if ($line.Count -eq 0) {
                throw 'MCP stdout closed before a message was read.'
            }
            throw 'MCP stdout closed before completing an NDJSON line.'
        }

        $byte = $single[0]
        if ($byte -eq 10) { break }
        [void]$line.Add($byte)
        if ($line.Count -gt $MaxLineBytes) {
            throw "MCP NDJSON line exceeded MaxLineBytes ($MaxLineBytes)."
        }
    }

    $bytes = $line.ToArray()
    $length = $bytes.Length
    if ($length -gt 0 -and $bytes[$length - 1] -eq 13) { $length-- }
    [Text.UTF8Encoding]::new($false, $true).GetString($bytes, 0, $length)
}

function Read-FoundryDesktopMcpResponseById {
    param([IO.Stream]$Stream, [Threading.CancellationToken]$CancellationToken, [string]$ResponseId, [int]$MaxLineBytes)

    while ($true) {
        $line = Read-FoundryDesktopMcpNdjsonLine -Stream $Stream -CancellationToken $CancellationToken -MaxLineBytes $MaxLineBytes
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        try { $message = ConvertFrom-Json -InputObject $line -ErrorAction Stop }
        catch { throw 'Work IQ returned invalid MCP JSON on stdout.' }
        if ($message -isnot [pscustomobject] -or -not $message.PSObject.Properties['jsonrpc'] -or $message.jsonrpc -cne '2.0') {
            throw 'Work IQ returned an invalid JSON-RPC message.'
        }
        $idProperty = $message.PSObject.Properties['id']
        if ($idProperty -and [string]$message.id -ceq $ResponseId) {
            return $message
        }
    }
}

function Get-FoundryDesktopKnownLocalBlocker {
    param([string]$StderrText)

    if ([string]::IsNullOrWhiteSpace($StderrText)) { return $null }

    if ($StderrText -match '(?i)\b(eula|license|terms)\b') {
        return [pscustomobject]@{
            Code = 'local-eula-or-terms-required'
            Message = 'Local Work IQ startup appears blocked by EULA/license/terms acceptance requirements.'
        }
    }
    if ($StderrText -match '(?i)\b(auth|authenticate|sign[ -]?in|login|consent|unauthori[sz]ed|forbidden|tenant)\b') {
        return [pscustomobject]@{
            Code = 'local-auth-or-consent-required'
            Message = 'Local Work IQ startup appears blocked by authentication/consent requirements.'
        }
    }
    $null
}

function Stop-FoundryDesktopOwnedProcessTree {
    param([Diagnostics.Process]$Process)

    if ($Process.HasExited) { return }
    try {
        $Process.StandardInput.Close()
        if ($Process.WaitForExit(1000)) { return }
    } finally {
        if (-not $Process.HasExited) {
            try { $Process.Kill($true) }
            catch [InvalidOperationException] { if (-not $Process.HasExited) { throw } }
        }
    }
    if (-not $Process.WaitForExit(5000)) {
        throw 'Failed to stop the launched MCP process tree.'
    }
}

$registered = Get-FoundryDesktopWorkIQRegisteredEntry -ConfigPath $ConfigPath
$launcher = if ($PSBoundParameters.ContainsKey('WorkIQPath')) {
    Get-FoundryDesktopWorkIQLauncher -WorkIQPath $WorkIQPath
} else {
    Get-FoundryDesktopWorkIQLauncher
}
if (-not (Test-FoundryDesktopWorkIQEntry -Entry $registered.Entry -Launcher $launcher)) {
    throw 'The workiq config entry does not exactly match the trusted launcher output.'
}

$process = $null
$stderrTask = $null
$timeoutToken = $null
$stage = 'startup'
$result = $null

try {
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $launcher.Command
    foreach ($arg in $launcher.Args) { $start.ArgumentList.Add($arg) }
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.WorkingDirectory = Split-Path -Parent $registered.ConfigPath
    $null = $start.Environment.Remove('NODE_OPTIONS')
    $null = $start.Environment.Remove('NODE_PATH')

    $process = [Diagnostics.Process]::Start($start)
    $stderrTask = $process.StandardError.ReadToEndAsync()
    $timeoutToken = [Threading.CancellationTokenSource]::new()
    $timeoutToken.CancelAfter([TimeSpan]::FromSeconds($TimeoutSec))

    $stdout = $process.StandardOutput.BaseStream
    $stdin = $process.StandardInput.BaseStream

    $stage = 'initialize'
    Write-FoundryDesktopMcpNdjsonMessage -Stream $stdin -MaxLineBytes $MaxLineBytes -Payload @{
        jsonrpc = '2.0'
        id = '1'
        method = 'initialize'
        params = @{
            protocolVersion = '2025-11-25'
            capabilities = @{}
            clientInfo = @{
                name = 'claude-on-foundry-smoke'
                version = '1.0.0'
            }
        }
    }
    $initialize = Read-FoundryDesktopMcpResponseById -Stream $stdout -CancellationToken $timeoutToken.Token -ResponseId '1' -MaxLineBytes $MaxLineBytes
    if ($initialize.PSObject.Properties['error']) {
        $result = [pscustomobject]@{
            Status = 'blocked'
            BlockedStage = 'initialize'
            Message = 'Initialize returned an error response.'
            ConfigPath = $registered.ConfigPath
            WorkIQPath = [string]$launcher.WorkIQPath
            Version = [string]$launcher.Version
        }
        return $result
    }
    if (-not $initialize.PSObject.Properties['result'] -or $initialize.result -isnot [pscustomobject] -or
        -not $initialize.result.PSObject.Properties['protocolVersion'] -or
        $initialize.result.protocolVersion -cnotin @('2025-11-25', '2025-06-18', '2025-03-26', '2024-11-05') -or
        -not $initialize.result.PSObject.Properties['capabilities'] -or
        $initialize.result.capabilities -isnot [pscustomobject] -or
        -not $initialize.result.capabilities.PSObject.Properties['tools']) {
        throw 'Work IQ did not negotiate a supported MCP protocol with tools capability.'
    }

    $stage = 'initialized-notification'
    Write-FoundryDesktopMcpNdjsonMessage -Stream $stdin -MaxLineBytes $MaxLineBytes -Payload @{
        jsonrpc = '2.0'
        method = 'notifications/initialized'
        params = @{}
    }

    $stage = 'tools/list'
    Write-FoundryDesktopMcpNdjsonMessage -Stream $stdin -MaxLineBytes $MaxLineBytes -Payload @{
        jsonrpc = '2.0'
        id = '2'
        method = 'tools/list'
        params = @{}
    }
    $tools = Read-FoundryDesktopMcpResponseById -Stream $stdout -CancellationToken $timeoutToken.Token -ResponseId '2' -MaxLineBytes $MaxLineBytes
    if ($tools.PSObject.Properties['error']) {
        $result = [pscustomobject]@{
            Status = 'blocked'
            BlockedStage = 'tools/list'
            Message = 'tools/list returned an error response.'
            ConfigPath = $registered.ConfigPath
            WorkIQPath = [string]$launcher.WorkIQPath
            Version = [string]$launcher.Version
        }
        return $result
    }

    if (-not $tools.PSObject.Properties['result'] -or $tools.result -isnot [pscustomobject] -or
        -not $tools.result.PSObject.Properties['tools'] -or $tools.result.tools -isnot [array]) {
        throw 'tools/list did not return a valid result.tools array.'
    }
    $toolNames = @(foreach ($tool in $tools.result.tools) {
        if (-not $tool -or -not $tool.PSObject.Properties['name'] -or $tool.name -isnot [string] -or
            $tool.name -cnotmatch '\A[a-zA-Z0-9_.-]{1,128}\z') { throw 'Work IQ returned an invalid MCP tool name.' }
        $tool.name
    })
    if (-not $toolNames.Count) { throw 'Work IQ did not list any MCP tools.' }

    $result = [pscustomobject]@{
        Status = 'ok'
        ConfigPath = $registered.ConfigPath
        WorkIQPath = [string]$launcher.WorkIQPath
        Version = [string]$launcher.Version
        ProtocolVersion = $initialize.result.protocolVersion
        Command = [string]$launcher.Command
        Args = @([string[]]$launcher.Args)
        ToolCount = $toolNames.Count
        ToolNames = @($toolNames)
    }
} catch [OperationCanceledException] {
    $result = [pscustomobject]@{
        Status = 'blocked'
        BlockedStage = $stage
        Message = "Timed out while waiting for MCP $stage."
        ConfigPath = $registered.ConfigPath
        WorkIQPath = [string]$launcher.WorkIQPath
        Version = [string]$launcher.Version
    }
} finally {
    if ($timeoutToken) {
        $timeoutToken.Dispose()
    }

    if ($process) {
        try {
            Stop-FoundryDesktopOwnedProcessTree -Process $process
            if ($stderrTask -and $stderrTask.Wait(1000) -and $result -and $result.Status -eq 'blocked') {
                $blocker = Get-FoundryDesktopKnownLocalBlocker -StderrText $stderrTask.Result
                if ($blocker) {
                    $result.Message = $blocker.Message
                    Add-Member -InputObject $result -NotePropertyName 'KnownLocalBlocker' -NotePropertyValue $blocker.Code
                }
            }
        } finally {
            $process.Dispose()
        }
    }
}

$result
