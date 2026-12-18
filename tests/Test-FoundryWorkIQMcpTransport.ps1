$ErrorActionPreference = 'Stop'
$starter = Split-Path -Parent $PSScriptRoot
$productionScript = Join-Path $starter 'scripts\Test-FoundryWorkIQMcp.ps1'

function Assert-Test($Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Assert-ThrowsLike([scriptblock]$Action, [string]$Pattern, [string]$Message) {
    $failure = $null
    try { & $Action | Out-Null }
    catch { $failure = $_ }
    if ($null -eq $failure -or $failure.Exception.Message -notlike "*$Pattern*") {
        $actual = if ($failure) { $failure.Exception.Message } else { '<no error>' }
        throw "$Message Expected '*$Pattern*', got '$actual'."
    }
}

function Test-StringSequence([string[]]$Actual, [string[]]$Expected) {
    if ($Actual.Count -ne $Expected.Count) { return $false }
    for ($i = 0; $i -lt $Actual.Count; $i++) {
        if ($Actual[$i] -cne $Expected[$i]) { return $false }
    }
    $true
}

function Write-Utf8File([string]$Path, [string]$Text) {
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}

function New-TestStarter([string]$Root) {
    $scriptsDir = Join-Path $Root 'scripts'
    [void][IO.Directory]::CreateDirectory($scriptsDir)
    Copy-Item -LiteralPath $productionScript -Destination (Join-Path $scriptsDir 'Test-FoundryWorkIQMcp.ps1') -Force

    $helperPath = Join-Path $scriptsDir 'FoundryDesktop.WorkIQ.ps1'
    $helper = @'
function Resolve-FoundryDesktopWorkIQConfigPath {
    param([Parameter(Mandatory)] [string]$ConfigPath)
    (Resolve-Path -LiteralPath $ConfigPath -ErrorAction Stop).ProviderPath
}

function ConvertTo-MockHashtable {
    param($Value)
    if ($Value -is [Collections.IDictionary]) {
        $map = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($key in $Value.Keys) {
            $map[$key] = ConvertTo-MockHashtable $Value[$key]
        }
        return $map
    }
    if ($Value -is [pscustomobject]) {
        $map = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($property in $Value.PSObject.Properties) {
            $map[$property.Name] = ConvertTo-MockHashtable $property.Value
        }
        return $map
    }
    if ($Value -is [array]) {
        $items = [Collections.Generic.List[object]]::new()
        foreach ($entry in $Value) { $items.Add((ConvertTo-MockHashtable $entry)) }
        return $items.ToArray()
    }
    $Value
}

function Read-FoundryDesktopWorkIQJson {
    param([Parameter(Mandatory)] [string]$Path)
    ConvertTo-MockHashtable (Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop)
}

function Resolve-FoundryDesktopWorkIQ {
    param([string]$WorkIQPath)
    $cmd = $env:MOCK_WORKIQ_CMD
    $bin = $env:MOCK_WORKIQ_BIN
    $node = $env:MOCK_NODE_PATH
    if (-not $cmd -or -not $bin -or -not $node) {
        throw 'Missing mock launcher env values.'
    }
    if ($PSBoundParameters.ContainsKey('WorkIQPath')) {
        if ((Resolve-Path -LiteralPath $WorkIQPath -ErrorAction Stop).ProviderPath -ine (Resolve-Path -LiteralPath $cmd -ErrorAction Stop).ProviderPath) {
            throw 'Unexpected WorkIQPath.'
        }
    }
    [pscustomobject]@{
        Command = (Resolve-Path -LiteralPath $node -ErrorAction Stop).ProviderPath
        Args = @((Resolve-Path -LiteralPath $bin -ErrorAction Stop).ProviderPath, 'mcp')
        Version = '1.0.1'
        WorkIQPath = (Resolve-Path -LiteralPath $cmd -ErrorAction Stop).ProviderPath
    }
}

function Test-FoundryDesktopWorkIQEntry {
    param($Entry, $Launcher)
    $Entry -is [Collections.IDictionary] -and
        @($Entry.get_Keys()) -contains 'command' -and @($Entry.get_Keys()) -contains 'args' -and
        $Entry['command'] -is [string] -and $Entry['command'] -ceq $Launcher.Command -and
        $Entry['args'] -is [array] -and $Entry['args'].Length -eq 2 -and
        $Entry['args'][0] -is [string] -and $Entry['args'][0] -ceq $Launcher.Args[0] -and
        $Entry['args'][1] -is [string] -and $Entry['args'][1] -ceq 'mcp'
}
'@
    Write-Utf8File $helperPath $helper
}

function New-WorkIQMock([string]$Root) {
    $cmdPath = Join-Path $Root 'workiq.cmd'
    Write-Utf8File $cmdPath "@echo off`r`nexit /b 0`r`n"

    $binPath = Join-Path $Root 'workiq.js'
    $script = @'
const scenario = process.env.MOCK_WORKIQ_SCENARIO || "ok";
const readline = require("node:readline");

function send(payload) {
  process.stdout.write(JSON.stringify(payload) + "\n");
}

const rl = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });
rl.on("line", (line) => {
  if (!line || !line.trim()) return;
  const payload = JSON.parse(line);
  if (payload.method === "initialize") {
    if (scenario === "invalid-initialize") {
      send({ jsonrpc: "2.0", id: payload.id, result: {} });
      return;
    }
    if (scenario === "init-error") {
      send({ jsonrpc: "2.0", id: payload.id, error: { code: -32000, message: "initialize blocked" } });
      return;
    }
    send({
      jsonrpc: "2.0",
      id: payload.id,
      result: {
        protocolVersion: "2025-11-25",
        capabilities: { tools: {} },
        serverInfo: { name: "mock-workiq", version: "1.0.1" }
      }
    });
    return;
  }
  if (payload.method === "notifications/initialized") {
    return;
  }
  if (payload.method === "tools/list") {
    if (scenario === "empty-tools") {
      send({ jsonrpc: "2.0", id: payload.id, result: { tools: [] } });
      return;
    }
    if (scenario === "timeout") return;
    if (scenario === "tools-error") {
      send({ jsonrpc: "2.0", id: payload.id, error: { code: -32000, message: "tools blocked" } });
      return;
    }
    send({ jsonrpc: "2.0", id: payload.id, result: { tools: [{ name: "discover" }, { name: "fetch" }] } });
  }
});
rl.on("close", () => process.exit(0));
setInterval(() => {}, 250);
'@
    Write-Utf8File $binPath $script

    [pscustomobject]@{
        WorkIQPath = $cmdPath
        BinPath = $binPath
    }
}

function Write-McpConfig([string]$Path, [string]$CommandPath, [string[]]$LauncherArgs) {
    $content = @{
        mcpServers = @{
            workiq = @{
                command = $CommandPath
                args = @($LauncherArgs)
            }
        }
    } | ConvertTo-Json -Depth 10
    Write-Utf8File $Path $content
}

function Assert-NodeProcessStopped([string]$MarkerPath) {
    Start-Sleep -Milliseconds 150
    $processes = @(Get-CimInstance Win32_Process -Filter "Name='node.exe'" |
        Where-Object { $_.CommandLine -and $_.CommandLine -like "*$MarkerPath*" })
    Assert-Test ($processes.Count -eq 0) "Found lingering node.exe process for fixture path '$MarkerPath'."
}

$temp = Join-Path ([IO.Path]::GetTempPath()) "Foundry WorkIQ MCP Transport $([Guid]::NewGuid())"
try {
    [void][IO.Directory]::CreateDirectory($temp)
    New-TestStarter -Root $temp
    $mock = New-WorkIQMock -Root $temp
    $node = (Get-Command node.exe -CommandType Application -ErrorAction Stop).Source
    $scriptPath = Join-Path $temp 'scripts\Test-FoundryWorkIQMcp.ps1'
    $config = Join-Path $temp 'claude.local.json'
    Write-McpConfig -Path $config -CommandPath $node -LauncherArgs @($mock.BinPath, 'mcp')

    $priorCmd = $env:MOCK_WORKIQ_CMD
    $priorBin = $env:MOCK_WORKIQ_BIN
    $priorNode = $env:MOCK_NODE_PATH
    $priorScenario = $env:MOCK_WORKIQ_SCENARIO
    try {
        $env:MOCK_WORKIQ_CMD = $mock.WorkIQPath
        $env:MOCK_WORKIQ_BIN = $mock.BinPath
        $env:MOCK_NODE_PATH = $node

        $env:MOCK_WORKIQ_SCENARIO = 'ok'
        $ok = & $scriptPath -ConfigPath $config -TimeoutSec 5
        Assert-Test ($ok.Status -ceq 'ok') 'Expected successful MCP handshake.'
        Assert-Test ($ok.ToolCount -eq 2 -and (Test-StringSequence @($ok.ToolNames) @('discover', 'fetch'))) 'Expected discover/fetch tool names.'

        $env:MOCK_WORKIQ_SCENARIO = 'invalid-initialize'
        Assert-ThrowsLike { & $scriptPath -ConfigPath $config -TimeoutSec 5 } 'did not negotiate' 'Malformed handshake must not pass.'

        $env:MOCK_WORKIQ_SCENARIO = 'empty-tools'
        Assert-ThrowsLike { & $scriptPath -ConfigPath $config -TimeoutSec 5 } 'did not list any' 'An empty tool list must not pass.'

        $env:MOCK_WORKIQ_SCENARIO = 'tools-error'
        $toolsBlocked = & $scriptPath -ConfigPath $config -TimeoutSec 5
        Assert-Test ($toolsBlocked.Status -ceq 'blocked' -and $toolsBlocked.BlockedStage -ceq 'tools/list') 'Expected tools/list blocked status.'

        $env:MOCK_WORKIQ_SCENARIO = 'timeout'
        $timeout = & $scriptPath -ConfigPath $config -TimeoutSec 2
        Assert-Test ($timeout.Status -ceq 'blocked' -and $timeout.BlockedStage -ceq 'tools/list') 'Expected timeout at tools/list.'
        Assert-NodeProcessStopped -MarkerPath $mock.BinPath

        $badConfig = Join-Path $temp 'bad-command.json'
        Write-McpConfig -Path $badConfig -CommandPath $env:ComSpec -LauncherArgs @($mock.BinPath, 'mcp')
        Assert-ThrowsLike {
            & $scriptPath -ConfigPath $badConfig -TimeoutSec 2
        } 'does not exactly match the trusted launcher output' 'Expected rejection for non-trusted command.'
    } finally {
        $env:MOCK_WORKIQ_CMD = $priorCmd
        $env:MOCK_WORKIQ_BIN = $priorBin
        $env:MOCK_NODE_PATH = $priorNode
        $env:MOCK_WORKIQ_SCENARIO = $priorScenario
    }

    'WorkIQ transport checks passed.'
} finally {
    if ([IO.Directory]::Exists($temp)) {
        [IO.Directory]::Delete($temp, $true)
    }
}
