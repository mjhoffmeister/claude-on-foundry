function Get-FoundryDesktopWorkIQFileAttributes {
    param([string]$Path)

    try { [IO.File]::GetAttributes($Path) }
    catch [IO.FileNotFoundException] { $null }
    catch [IO.DirectoryNotFoundException] { $null }
}

function Get-FoundryDesktopWorkIQVersion { '1.0.1' }

function Get-FoundryDesktopWorkIQLocalAppData {
    [Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)
}

function Resolve-FoundryDesktopWorkIQDefaultConfigPath {
    param([string]$AppId, [string]$LocalAppData)

    $family = ($AppId -split '!', 2)[0]
    $roaming = [Environment]::GetFolderPath([Environment+SpecialFolder]::ApplicationData)
    $roots = @(
        (Join-Path $LocalAppData 'Claude-3p'),
        (Join-Path $roaming 'Claude-3p'),
        (Join-Path $LocalAppData "Packages\$family\LocalCache\Local\Claude-3p"),
        (Join-Path $LocalAppData "Packages\$family\LocalCache\Roaming\Claude-3p")
    )
    $paths = @($roots | ForEach-Object { Join-Path $_ 'claude_desktop_config.json' } | Select-Object -Unique)
    $initialized = @($paths | Where-Object { $null -ne (Get-FoundryDesktopWorkIQFileAttributes (Split-Path -Parent $_)) })
    if ($initialized.Count -eq 1) {
        return Resolve-FoundryDesktopWorkIQConfigPath $initialized[0]
    }
    throw 'Cannot identify one Claude Desktop MCP config. Specify -ConfigPath using the path from Claude Desktop Settings > Developer > Local MCP servers > Edit Config.'
}

function Install-FoundryDesktopWorkIQPackage {
    param([string]$Prefix, [string]$Version)

    $Prefix = Resolve-FoundryDesktopWorkIQLocalPath $Prefix -AllowMissingFile
    $node = Resolve-FoundryDesktopWorkIQNode ((Get-Command node.exe -CommandType Application -ErrorAction Stop).Source)
    $npm = Resolve-FoundryDesktopWorkIQLocalPath (Join-Path (Split-Path -Parent $node) 'node_modules\npm\bin\npm-cli.js')
    $staging = "$Prefix.pending-$([Guid]::NewGuid().ToString('N'))"
    $nodeOptions = $env:NODE_OPTIONS
    $nodePath = $env:NODE_PATH
    $PSNativeCommandUseErrorActionPreference = $false
    [void][IO.Directory]::CreateDirectory($staging)
    try {
        $env:NODE_OPTIONS = $null
        $env:NODE_PATH = $null
        $null = & $node $npm install --global --prefix $staging --cache (Join-Path $staging '.npm-cache') `
            --ignore-scripts --no-audit --no-fund --fetch-retries=1 --fetch-timeout=20000 "@microsoft/workiq@$Version" 2>$null
        if ($LASTEXITCODE -ne 0) { throw "npm install failed (exit $LASTEXITCODE). Check npm access to the approved package registry." }
        $null = Resolve-FoundryDesktopWorkIQ -WorkIQPath (Join-Path $staging 'workiq.cmd')
        [IO.Directory]::Move($staging, $Prefix)
    } catch {
        throw "$($_.Exception.Message) Incomplete staging directory: '$staging'."
    } finally {
        $env:NODE_OPTIONS = $nodeOptions
        $env:NODE_PATH = $nodePath
    }
}

function Resolve-FoundryDesktopWorkIQLocalPath {
    param([string]$Path, [switch]$AllowMissingFile)

    $provider = $null
    $drive = $null
    $absolute = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path, [ref]$provider, [ref]$drive)
    if ($provider.Name -ne 'FileSystem' -or $absolute -notmatch '\A[A-Z]:\\' -or
        $absolute.Substring(3) -match '[<>:"/|?*\x00-\x1f]|[. ](?:\\|$)') {
        throw 'Use an ordinary path on a local Windows drive, without alternate streams or device paths.'
    }

    $absolute = [IO.Path]::GetFullPath($absolute)
    $root = [IO.Path]::GetPathRoot($absolute)
    if ([IO.DriveInfo]::new($root).DriveType -ne [IO.DriveType]::Fixed) {
        throw 'Work IQ registration requires paths on fixed local Windows drives.'
    }
    $parts = $absolute.Substring($root.Length).Split('\')
    $current = $root
    for ($i = 0; $i -lt $parts.Length; $i++) {
        $current = [IO.Path]::Combine($current, $parts[$i])
        $attributes = Get-FoundryDesktopWorkIQFileAttributes $current
        $isLeaf = $i -eq $parts.Length - 1
        if ($isLeaf -and $AllowMissingFile -and $null -eq $attributes) { break }
        if ($null -eq $attributes -or ($attributes -band [IO.FileAttributes]::ReparsePoint) -or
            (($isLeaf) -eq [bool]($attributes -band [IO.FileAttributes]::Directory))) {
            throw "Expected a regular file with existing, non-linked parent directories: $absolute"
        }
    }
    $absolute
}

function Resolve-FoundryDesktopWorkIQConfigPath {
    param([Parameter(Mandatory)] [string]$ConfigPath)

    $path = Resolve-FoundryDesktopWorkIQLocalPath $ConfigPath -AllowMissingFile
    if (-not [string]::Equals([IO.Path]::GetFileName($path), 'claude_desktop_config.json', 'Ordinal')) {
        throw 'ConfigPath must be the exact claude_desktop_config.json from Claude Desktop Settings > Developer > Local MCP servers > Edit Config.'
    }
    $path
}

function Read-FoundryDesktopWorkIQJsonToken {
    param($State)

    $match = $State.Pattern.Match($State.Text, $State.Index)
    if (-not $match.Success) { throw 'Expected a JSON token.' }
    $State.TokenStart = $match.Groups[1].Index
    $State.Index = $match.Index + $match.Length
    $match.Groups[1].Value
}

function ConvertFrom-FoundryDesktopWorkIQJsonString {
    param([string]$Token)

    $value = [regex]::Replace($Token.Substring(1, $Token.Length - 2), '\\(?:u([0-9A-Fa-f]{4})|(.))', {
        param($escape)
        if ($escape.Groups[1].Success) { return [string][char][Convert]::ToInt32($escape.Groups[1].Value, 16) }
        switch -CaseSensitive ($escape.Groups[2].Value) {
            b { "`b" }
            f { "`f" }
            n { "`n" }
            r { "`r" }
            t { "`t" }
            default { $escape.Groups[2].Value }
        }
    })
    [void][Text.UTF8Encoding]::new($false, $true).GetByteCount($value)
    $value
}

function Read-FoundryDesktopWorkIQJsonValue {
    param($State, [string]$Token, [int]$Depth, [switch]$McpServers)

    if ($Depth -gt 64) { throw 'JSON is nested too deeply.' }
    switch -CaseSensitive ($Token) {
        '{' {
            $members = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
            $next = Read-FoundryDesktopWorkIQJsonToken $State
            if ($next -cne '}') {
                while ($true) {
                    if ($next[0] -cne '"') { throw 'Expected a JSON member name.' }
                    $key = ConvertFrom-FoundryDesktopWorkIQJsonString $next
                    if ($members.ContainsKey($key)) { throw 'Duplicate or case-conflicting JSON member.' }
                    if ((Read-FoundryDesktopWorkIQJsonToken $State) -cne ':') { throw 'Expected a JSON colon.' }
                    $next = Read-FoundryDesktopWorkIQJsonToken $State
                    $isMcp = $Depth -eq 0 -and [string]::Equals($key, 'mcpServers', 'Ordinal')
                    $value = Read-FoundryDesktopWorkIQJsonValue $State $next ($Depth + 1) -McpServers:$isMcp
                    $members.Add($key, $value)
                    $next = Read-FoundryDesktopWorkIQJsonToken $State
                    if ($next -ceq '}') { break }
                    if ($next -cne ',') { throw 'Expected a JSON comma.' }
                    $next = Read-FoundryDesktopWorkIQJsonToken $State
                }
            }
            if ($Depth -eq 0) { $State.RootEnd = $State.TokenStart }
            if ($McpServers) { $State.McpEnd = $State.TokenStart }
            return ,$members
        }
        '[' {
            $items = [Collections.Generic.List[object]]::new()
            $next = Read-FoundryDesktopWorkIQJsonToken $State
            if ($next -cne ']') {
                while ($true) {
                    $items.Add((Read-FoundryDesktopWorkIQJsonValue $State $next ($Depth + 1)))
                    $next = Read-FoundryDesktopWorkIQJsonToken $State
                    if ($next -ceq ']') { break }
                    if ($next -cne ',') { throw 'Expected a JSON comma.' }
                    $next = Read-FoundryDesktopWorkIQJsonToken $State
                }
            }
            return ,$items.ToArray()
        }
        'true' { return $true }
        'false' { return $false }
        'null' { return $null }
    }
    if ($Token[0] -ceq '"') { return (ConvertFrom-FoundryDesktopWorkIQJsonString $Token) }
    if ($Token -cmatch '\A[-0-9]') {
        # Numeric tokens stay exact; callers inspect strings and objects, not numeric values.
        return [pscustomobject]@{ Number = $Token }
    }
    throw 'Expected a JSON value.'
}

function ConvertFrom-FoundryDesktopWorkIQJson {
    param([byte[]]$Bytes, [string]$Path)

    try {
        if ($Bytes.Length -gt 4MB) { throw 'JSON exceeds 4 MiB.' }
        $bom = $Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF
        $offset = if ($bom) { 3 } else { 0 }
        $text = [Text.UTF8Encoding]::new($false, $true).GetString($Bytes, $offset, $Bytes.Length - $offset)
        $state = @{
            Text = $text; Index = 0; TokenStart = 0; RootEnd = -1; McpEnd = -1
            Pattern = [regex]::new('\G[ \t\r\n]*("(?:[^"\\\x00-\x1f]|\\(?:["\\/bfnrt]|u[0-9A-Fa-f]{4}))*"|-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?|true|false|null|[{}\[\],:])')
        }
        $token = Read-FoundryDesktopWorkIQJsonToken $state
        if ($token -cne '{') { throw 'Expected a top-level object.' }
        $data = Read-FoundryDesktopWorkIQJsonValue $state $token 0
        if ($text.Substring($state.Index) -cmatch '[^ \t\r\n]') { throw 'Unexpected content after the JSON object.' }
        [pscustomobject]@{ Data = $data; Text = $text; Bom = $bom; RootEnd = $state.RootEnd; McpEnd = $state.McpEnd }
    } catch {
        throw "Expected a valid, unambiguous UTF-8 JSON object at '$Path'. $($_.Exception.Message)"
    }
}

function Read-FoundryDesktopWorkIQJson {
    param([Parameter(Mandatory)] [string]$Path)

    $path = Resolve-FoundryDesktopWorkIQLocalPath $Path
    ,(ConvertFrom-FoundryDesktopWorkIQJson ([IO.File]::ReadAllBytes($path)) $path).Data
}

function Resolve-FoundryDesktopWorkIQNode {
    param([string]$Path)

    $node = Resolve-FoundryDesktopWorkIQLocalPath $Path
    $signature = Get-AuthenticodeSignature -LiteralPath $node -ErrorAction Stop
    $version = [Diagnostics.FileVersionInfo]::GetVersionInfo($node)
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '\ACN=OpenJS Foundation(?:,|$)' -or
        $version.OriginalFilename -ine 'node.exe' -or $version.FileMajorPart -lt 16) {
        throw 'An official OpenJS-signed Node.js installation (16 or newer) is required.'
    }
    $pe = [IO.BinaryReader]::new([IO.File]::OpenRead($node))
    try {
        # The launcher uses the x64 Work IQ binary on ARM64 too.
        $pe.BaseStream.Position = 0x3c
        $pe.BaseStream.Position = $pe.ReadUInt32()
        if ($pe.ReadUInt32() -ne 0x4550 -or $pe.ReadUInt16() -notin 0x8664, 0xAA64) {
            throw 'Work IQ 1.0.1 requires the Windows x64 or ARM64 build of Node.js.'
        }
    } finally { $pe.Dispose() }
    $node
}

function Resolve-FoundryDesktopWorkIQ {
    param([ValidateNotNullOrEmpty()] [string]$WorkIQPath)

    if (-not $PSBoundParameters.ContainsKey('WorkIQPath')) {
        $installed = Get-Command workiq.cmd -CommandType Application -ErrorAction SilentlyContinue
        if (-not $installed) { throw 'No installed workiq.cmd on PATH. Supply the approved npm prefix with -WorkIQPath.' }
        $WorkIQPath = $installed.Source
    }
    $launcher = Resolve-FoundryDesktopWorkIQLocalPath $WorkIQPath
    if (-not [string]::Equals([IO.Path]::GetFileName($launcher), 'workiq.cmd', 'OrdinalIgnoreCase')) {
        throw 'WorkIQPath must identify an installed workiq.cmd.'
    }
    $prefix = [IO.Path]::GetDirectoryName($launcher)
    $package = [IO.Path]::Combine($prefix, 'node_modules', '@microsoft', 'workiq')
    $manifestPath = [IO.Path]::Combine($package, 'package.json')
    $manifest = Read-FoundryDesktopWorkIQJson $manifestPath
    if ($manifest['name'] -cne '@microsoft/workiq' -or $manifest['version'] -isnot [string] -or
        $manifest['version'] -cne (Get-FoundryDesktopWorkIQVersion) -or $manifest['bin'] -isnot [Collections.IDictionary] -or
        $manifest['bin']['workiq'] -cne 'bin/workiq.js') {
        throw 'Work IQ registration requires the official @microsoft/workiq 1.0.1 package. Preview 0.x releases are not supported.'
    }

    # SHA-256 values from the npm tarball verified against its registry SHA-512 integrity.
    $hashes = [ordered]@{
        'package.json'           = 'B8A8A67D84400EE65E6F3D978426A500B0C987DD6DDE9621869AB9A4258A4084'
        'bin\workiq.js'          = 'A52C8FC736388694DE56508C44CAE2A15F6241F71253A44489D9C5C0CB9D4147'
        'lib\install.js'         = 'D7D0B831D538B24AB3F3FBB1EAEC7775AAD6D20C346DD4DB799251079801092D'
        'bin\win-x64\workiq.exe' = 'B5C002409EB2646A7C2DE91EBEAA7B50974FE30C258312591E4B29F62466040C'
    }
    foreach ($relative in $hashes.Keys) {
        $path = Resolve-FoundryDesktopWorkIQLocalPath ([IO.Path]::Combine($package, $relative))
        $stream = [IO.File]::OpenRead($path)
        try { $actual = (Get-FileHash -InputStream $stream -Algorithm SHA256 -ErrorAction Stop).Hash }
        finally { $stream.Dispose() }
        if ($actual -ine $hashes[$relative]) {
            throw "Work IQ package integrity check failed for '$relative'. Use an approved installation of @microsoft/workiq 1.0.1."
        }
    }
    if ($null -ne (Get-FoundryDesktopWorkIQFileAttributes ([IO.Path]::Combine($package, 'lib', 'install')))) {
        throw 'An unexpected extensionless file or directory can shadow the Work IQ launcher dependency.'
    }

    $node = [IO.Path]::Combine($prefix, 'node.exe')
    if ($null -eq (Get-FoundryDesktopWorkIQFileAttributes $node)) {
        $installedNode = Get-Command node.exe -CommandType Application -ErrorAction SilentlyContinue
        if (-not $installedNode) { throw 'An official OpenJS Node.js installation (16 or newer) is required.' }
        $node = $installedNode.Source
    }
    $node = Resolve-FoundryDesktopWorkIQNode $node
    [pscustomobject]@{
        Command = $node
        Args = @([IO.Path]::Combine($package, 'bin', 'workiq.js'), 'mcp')
        Version = $manifest['version']
        WorkIQPath = $launcher
    }
}

function Test-FoundryDesktopWorkIQEntry {
    param($Entry, $Launcher)

    $Entry -is [Collections.IDictionary] -and $Entry.get_Count() -eq 2 -and
        [Array]::IndexOf([string[]]$Entry.get_Keys(), 'command') -ge 0 -and
        [Array]::IndexOf([string[]]$Entry.get_Keys(), 'args') -ge 0 -and
        $Entry['command'] -is [string] -and [string]::Equals($Entry['command'], $Launcher.Command, 'Ordinal') -and
        $Entry['args'] -is [array] -and $Entry['args'].Length -eq 2 -and
        $Entry['args'][0] -is [string] -and [string]::Equals($Entry['args'][0], $Launcher.Args[0], 'Ordinal') -and
        $Entry['args'][1] -is [string] -and [string]::Equals($Entry['args'][1], 'mcp', 'Ordinal')
}

function Assert-FoundryDesktopWorkIQFullyQuit {
    if (Get-Process -ErrorAction Stop | Where-Object { $_.ProcessName -in 'Claude', 'Claude Desktop', 'Claude-3p' }) {
        throw 'Fully quit Claude Desktop, including the tray process, before registering Work IQ.'
    }
}

function Save-FoundryDesktopWorkIQConfig {
    param([string]$Path, [byte[]]$Bytes, [byte[]]$Expected)

    $nonce = [guid]::NewGuid().ToString('N')
    $staging = "$Path.$nonce.tmp"
    $backup = "$Path.$nonce.bak"
    $stream = [IO.File]::Open($staging, 'CreateNew', 'Write', 'None')
    try {
        try {
            $stream.Write($Bytes, 0, $Bytes.Length)
            $stream.Flush($true)
        } finally { $stream.Dispose() }

        Assert-FoundryDesktopWorkIQFullyQuit
        $null = Resolve-FoundryDesktopWorkIQConfigPath $Path
        if ($null -eq $Expected) {
            # Same-directory move fails rather than overwriting a file created since the read.
            [IO.File]::Move($staging, $Path)
            return
        }
        $comparer = [Collections.StructuralComparisons]::StructuralEqualityComparer
        if (-not $comparer.Equals([IO.File]::ReadAllBytes($Path), $Expected)) {
            throw 'The Desktop config changed during registration. No changes were made; rerun after reviewing the file.'
        }
        [IO.File]::Replace($staging, $Path, $backup)
        if (-not $comparer.Equals([IO.File]::ReadAllBytes($backup), $Expected)) {
            throw "The Desktop config changed during the atomic replacement. A concurrent version is preserved at '$backup'; reconcile it before reopening Claude Desktop."
        }
        $backup
    } finally {
        [IO.File]::Delete($staging)
    }
}
