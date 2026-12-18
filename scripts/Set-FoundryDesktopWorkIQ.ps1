[CmdletBinding(SupportsShouldProcess, PositionalBinding = $false)]
param(
    [ValidateNotNullOrEmpty()] [string]$ConfigPath,
    [ValidateNotNullOrEmpty()] [string]$WorkIQPath
)

$ErrorActionPreference = 'Stop'
if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
    throw 'Work IQ registration for Claude Desktop is supported only on Windows.'
}
if (-not $PSBoundParameters.ContainsKey('ConfigPath')) {
    throw 'Specify -ConfigPath with the claude_desktop_config.json path from Claude Desktop Settings > Developer > Local MCP servers > Edit Config.'
}
. "$PSScriptRoot\FoundryDesktop.WorkIQ.ps1"

$path = Resolve-FoundryDesktopWorkIQConfigPath $ConfigPath
$launcher = if ($PSBoundParameters.ContainsKey('WorkIQPath')) {
    Resolve-FoundryDesktopWorkIQ -WorkIQPath $WorkIQPath
} else {
    Resolve-FoundryDesktopWorkIQ
}
$original = $null
$doc = $null
if ($null -ne (Get-FoundryDesktopWorkIQFileAttributes $path)) {
    $original = [IO.File]::ReadAllBytes($path)
    $doc = ConvertFrom-FoundryDesktopWorkIQJson $original $path
}

$result = [pscustomobject]@{ ConfigPath = $path; Status = 'NotWritten'; Version = $launcher.Version; BackupPath = $null }
$servers = $null
if ($doc -and $doc.Data.ContainsKey('mcpServers')) {
    $servers = $doc.Data['mcpServers']
    if ($doc.McpEnd -lt 0 -or $servers -isnot [Collections.IDictionary]) {
        throw 'Expected the canonical mcpServers property to be a JSON object.'
    }
    if ($servers.ContainsKey('workiq')) {
        if ([Array]::IndexOf([string[]]$servers.get_Keys(), 'workiq') -lt 0 -or
            -not (Test-FoundryDesktopWorkIQEntry -Entry $servers['workiq'] -Launcher $launcher)) {
            throw 'A conflicting Work IQ registration already exists. Review it in Claude Desktop; it was not overwritten.'
        }
        $result.Status = 'Unchanged'
        return $result
    }
}

if ($PSCmdlet.ShouldProcess($path, "Register @microsoft/workiq $($launcher.Version) as a local MCP server")) {
    Assert-FoundryDesktopWorkIQFullyQuit
    $entry = [ordered]@{ command = $launcher.Command; args = $launcher.Args }
    $utf8 = [Text.UTF8Encoding]::new($false, $true)
    if ($null -eq $doc) {
        $json = [ordered]@{ mcpServers = [ordered]@{ workiq = $entry } } | ConvertTo-Json -Depth 4
        $bytes = $utf8.GetBytes($json + [Environment]::NewLine)
    } else {
        if ($null -eq $servers) {
            $end = $doc.RootEnd
            $members = $doc.Data
            $member = '"mcpServers":' + ([ordered]@{ workiq = $entry } | ConvertTo-Json -Depth 3 -Compress)
        } else {
            $end = $doc.McpEnd
            $members = $servers
            $member = '"workiq":' + ($entry | ConvertTo-Json -Depth 2 -Compress)
        }
        # Insert only the new member, preserving other servers, settings, and original encoding.
        $before = $doc.Text.Substring(0, $end).TrimEnd(' ', "`r", "`n", "`t")
        $after = $doc.Text.Substring($before.Length)
        $separator = if ($members.get_Count()) { ',' } else { '' }
        if ($doc.Text.Substring($before.Length, $end - $before.Length) -cmatch '(\r\n|\r|\n)([ \t]*)$') {
            $member = $Matches[1] + $Matches[2] + '  ' + $member
        }
        $bytes = $utf8.GetBytes($before + $separator + $member + $after)
        if ($doc.Bom) { $bytes = [byte[]](@(0xEF, 0xBB, 0xBF) + $bytes) }
    }
    $result.BackupPath = Save-FoundryDesktopWorkIQConfig -Path $path -Bytes $bytes -Expected $original
    $result.Status = 'Registered'
}
$result
