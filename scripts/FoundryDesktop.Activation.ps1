. "$PSScriptRoot\FoundryConnection.Common.ps1"
. "$PSScriptRoot\FoundryDesktop.Profile.ps1"

function Assert-FoundryDesktopActivationProfile {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] $Connection)

    $models = @($Connection.deployments)
    if ($models.Count -eq 0) { throw 'Desktop activation requires at least one Claude deployment.' }
    foreach ($model in $models) {
        # Restrict automatic activation to canonical Claude IDs; a routing hint does not make an arbitrary alias safe on all Desktop builds.
        $family = '(?:opus|sonnet|haiku|fable|mythos)'
        $version = '[0-9]{1,3}(?:[.-][0-9]{1,3})?'
        if ($model.name -isnot [string] -or
            $model.name -cnotmatch "\Aclaude-(?:$family-$version|$version-$family)(?:-[0-9]{8})?\z") {
            throw 'Desktop activation requires exact, canonical Claude model IDs as deployment names (for example claude-sonnet-5). Use an existing compatible deployment or generate a profile without activating it.'
        }
        if ($model.PSObject.Properties['behavesAs'] -and $null -ne $model.behavesAs -and $model.behavesAs -cne $model.name) {
            throw 'Desktop activation cannot map a versioned Claude deployment name to a different Claude model. Use a deployment named for its actual model or generate a profile without activating it.'
        }
    }
}

function Get-FoundryDesktopFileAttributes {
    param([string]$Path)

    try { [IO.File]::GetAttributes($Path) }
    catch [IO.FileNotFoundException] { $null }
    catch [IO.DirectoryNotFoundException] { $null }
}

function Get-FoundryDesktopActivationStorePath {
    $local = [Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)
    if ($local -notmatch '\A[A-Za-z]:\\' -or -not [IO.Directory]::Exists($local)) {
        throw 'Cannot resolve the current Windows user''s Local AppData directory.'
    }
    [IO.Path]::Combine($local, 'Claude-3p', 'configLibrary')
}

function Assert-FoundryDesktopUnmanaged {
    $views = if ([Environment]::Is64BitOperatingSystem) { 'Registry64', 'Registry32' } else { 'Registry32' }
    foreach ($hive in @('LocalMachine', 'CurrentUser')) {
        foreach ($view in $views) {
            $root = $key = $null
            try {
                $root = [Microsoft.Win32.RegistryKey]::OpenBaseKey($hive, $view)
                $key = $root.OpenSubKey('SOFTWARE\Policies\Claude', $false)
            } catch {
                throw 'Cannot verify the Windows Claude policy state. Activation was refused.'
            } finally {
                if ($null -ne $key) { $key.Dispose() }
                if ($null -ne $root) { $root.Dispose() }
            }
            if ($null -ne $key) { throw 'Windows Claude policy is present. Managed Desktop activation is not supported.' }
        }
    }
}

function Assert-FoundryDesktopFullyQuit {
    $processes = @()
    try {
        foreach ($name in @('Claude', 'Claude Desktop', 'Claude-3p')) {
            $processes += [Diagnostics.Process]::GetProcessesByName($name)
        }
    } catch {
        throw 'Cannot verify that Claude Desktop is fully quit. Activation was refused.'
    } finally {
        foreach ($process in $processes) { $process.Dispose() }
    }
    if ($processes.Count -gt 0) {
        throw 'A Claude process is still running. Fully quit Claude Desktop, including its tray process, and retry.'
    }
}

function Get-FoundryDesktopRegisteredAppId {
    try {
        $apps = @(Get-StartApps -ErrorAction Stop | Where-Object {
            $_.Name -in @('Claude', 'Claude Desktop') -or $_.AppID -like 'Claude_pzs8sxrjxfjjc!*'
        })
    } catch {
        throw 'Cannot verify the current user''s registered Claude Desktop app.'
    }
    if ($apps.Count -ne 1 -or $apps[0].AppID -ine 'Claude_pzs8sxrjxfjjc!Claude') {
        throw 'Activation requires one unambiguous registration for the supported Claude Desktop MSIX app.'
    }
    [string]$apps[0].AppID
}

function Read-FoundryDesktopActivationJson {
    param([byte[]]$Bytes, [string]$Label)

    $reader = $null
    try {
        Add-Type -AssemblyName System.Runtime.Serialization -ErrorAction Stop
        $reader = [Runtime.Serialization.Json.JsonReaderWriterFactory]::CreateJsonReader(
            $Bytes, [Xml.XmlDictionaryReaderQuotas]::new())
        $document = [Xml.XmlDocument]::new()
        $document.Load($reader)
        $root = $document.DocumentElement
        if ($root.GetAttribute('type') -cne 'object') { throw 'Expected an object.' }
        foreach ($object in $root.SelectNodes('descendant-or-self::*[@type="object"]')) {
            $keys = @{}
            foreach ($member in $object.ChildNodes) {
                $key = if ($member.NamespaceURI) { $member.GetAttribute('item') } else { $member.LocalName }
                if ($keys.ContainsKey($key)) { throw 'Duplicate field.' }
                $keys[$key] = $true
            }
        }
        $root
    } catch {
        throw "$Label is not a valid, unambiguous JSON object."
    } finally {
        if ($null -ne $reader) { $reader.Dispose() }
    }
}

function Get-FoundryDesktopActivationMetadata {
    param([string]$StorePath, [string]$ProfileName)

    $metaPath = Join-Path $StorePath '_meta.json'
    $hasStore = $true
    foreach ($directory in @((Split-Path -Parent $StorePath), $StorePath)) {
        $attributes = Get-FoundryDesktopFileAttributes $directory
        if ($null -eq $attributes) { $hasStore = $false; continue }
        if (-not ($attributes -band [IO.FileAttributes]::Directory) -or
            ($attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'The Desktop profile store path is not a regular local directory.'
        }
    }
    $entries = @()
    $bytes = $null
    if ($hasStore) {
        $attributes = Get-FoundryDesktopFileAttributes $metaPath
        if ($null -eq $attributes) {
            if (@([IO.Directory]::GetFileSystemEntries($StorePath)).Count -gt 0) {
                throw 'The Desktop profile store is not empty but has no metadata. Activation was refused.'
            }
        } else {
            if ($attributes -band ([IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint)) {
                throw 'Desktop profile metadata is not a regular file.'
            }
            try { $bytes = [IO.File]::ReadAllBytes($metaPath) }
            catch { throw 'Cannot read Desktop profile metadata.' }
            $root = Read-FoundryDesktopActivationJson $bytes 'Desktop profile metadata'
            $applied = $root.SelectSingleNode('appliedId')
            $entryList = $root.SelectSingleNode('entries')
            if ($root.ChildNodes.Count -ne 2 -or $null -eq $applied -or $null -eq $entryList -or
                $applied.GetAttribute('type') -cnotin @('string', 'null') -or $entryList.GetAttribute('type') -cne 'array') {
                throw 'Desktop profile metadata has an unsupported structure.'
            }

            $ids = @{}
            foreach ($entry in $entryList.ChildNodes) {
                $id = $entry.SelectSingleNode('id')
                $name = $entry.SelectSingleNode('name')
                if ($entry.GetAttribute('type') -cne 'object' -or $entry.ChildNodes.Count -ne 2 -or
                    $null -eq $id -or $null -eq $name -or $id.GetAttribute('type') -cne 'string' -or
                    $name.GetAttribute('type') -cne 'string' -or
                    $id.InnerText -notmatch '\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z' -or
                    [string]::IsNullOrWhiteSpace($name.InnerText) -or $ids.ContainsKey($id.InnerText)) {
                    throw 'Desktop profile metadata contains an invalid or ambiguous entry.'
                }
                $attributes = Get-FoundryDesktopFileAttributes (Join-Path $StorePath ($id.InnerText + '.json'))
                if ($null -eq $attributes -or
                    ($attributes -band ([IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint))) {
                    throw 'A Desktop profile indexed by metadata is missing or is not a regular file.'
                }
                if ($name.InnerText -ieq $ProfileName) {
                    throw 'A Desktop profile already uses this name. Choose a new -ProfileName.'
                }
                $ids[$id.InnerText] = $true
                $entries += [ordered]@{ id = $id.InnerText; name = $name.InnerText }
            }
            if ($applied.GetAttribute('type') -ceq 'string' -and -not $ids.ContainsKey($applied.InnerText)) {
                throw 'Desktop profile metadata points to an unindexed applied profile.'
            }
            foreach ($file in [IO.Directory]::EnumerateFileSystemEntries($StorePath, '*.json')) {
                $leaf = [IO.Path]::GetFileName($file)
                if ($leaf -ine '_meta.json' -and -not $ids.ContainsKey([IO.Path]::GetFileNameWithoutExtension($leaf))) {
                    throw 'The Desktop profile store contains an unindexed JSON file. Activation was refused.'
                }
            }
        }
    }
    [pscustomobject]@{ Path = $metaPath; Bytes = $bytes; Entries = $entries }
}

function Get-FoundryDesktopActivationTarget {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$ProfileName)

    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
        throw 'Claude Desktop activation is supported only on Windows.'
    }
    if ([string]::IsNullOrWhiteSpace($ProfileName) -or $ProfileName -cne $ProfileName.Trim() -or
        $ProfileName.Length -gt 128 -or $ProfileName -match '\p{C}') {
        throw 'ProfileName must contain 1 to 128 visible characters with no surrounding whitespace.'
    }
    Assert-FoundryDesktopUnmanaged
    Assert-FoundryDesktopFullyQuit
    $appId = Get-FoundryDesktopRegisteredAppId
    $store = Get-FoundryDesktopActivationStorePath
    $metadata = Get-FoundryDesktopActivationMetadata $store $ProfileName
    [pscustomobject]@{
        AppId = $appId; StorePath = $store; ProfileName = $ProfileName
        MetadataFingerprint = Get-FoundryDesktopMetadataFingerprint $metadata.Bytes
    }
}

function Read-FoundryDesktopActivationProfileBytes {
    param([string]$ProfilePath, [string]$ExpectedHelperPath)

    try {
        if ($ProfilePath -notmatch '\A[A-Za-z]:[\\/]') { throw 'Expected absolute local path.' }
        $attributes = Get-FoundryDesktopFileAttributes $ProfilePath
        if ($null -eq $attributes -or
            ($attributes -band ([IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint))) {
            throw 'Expected regular file.'
        }
        $bytes = [IO.File]::ReadAllBytes($ProfilePath)
    } catch {
        throw 'Activation requires a readable generated profile at an absolute local file path.'
    }
    $null = Read-FoundryDesktopActivationJson $bytes 'The generated profile'
    try {
        $json = [Text.UTF8Encoding]::new($false, $true).GetString($bytes).TrimStart([char]0xFEFF)
        $profile = ConvertFrom-Json -InputObject $json -ErrorAction Stop
        $required = @('inferenceProvider', 'inferenceGatewayAuthScheme', 'inferenceCredentialKind',
            'inferenceGatewayBaseUrl', 'inferenceCredentialHelper', 'inferenceCredentialHelperArgs',
            'inferenceCredentialHelperTtlSec', 'inferenceModels')
        $fields = @($profile.PSObject.Properties.Name)
        foreach ($field in $required) { if ($field -cnotin $fields) { throw 'Missing profile field.' } }
        foreach ($field in $fields) {
            if ($field -cnotin $required -and $field -cne 'coworkEgressAllowedHosts') { throw 'Unknown profile field.' }
        }
        $helper = $profile.inferenceCredentialHelper
        $helperArgs = $profile.inferenceCredentialHelperArgs
        $ttl = $profile.inferenceCredentialHelperTtlSec
        if ($profile.inferenceProvider -isnot [string] -or $profile.inferenceProvider -cne 'gateway' -or
            $profile.inferenceGatewayAuthScheme -isnot [string] -or $profile.inferenceGatewayAuthScheme -cne 'bearer' -or
            $profile.inferenceCredentialKind -isnot [string] -or $profile.inferenceCredentialKind -cne 'helper-script' -or
            $helper -isnot [string] -or
            $helper -notmatch '\A[A-Za-z]:[\\/]' -or $helperArgs -isnot [array] -or $helperArgs.Count -ne 4 -or
            @($helperArgs | Where-Object { $_ -isnot [string] }).Count -ne 0 -or
            $helperArgs[0] -cne '-TenantId' -or $helperArgs[2] -cne '-CacheTtlSec' -or
            ($ttl -isnot [int] -and $ttl -isnot [long]) -or $ttl -lt 1 -or $ttl -gt 86369 -or
            $helperArgs[3] -cne [string]$ttl -or $profile.inferenceModels -isnot [array] -or
            $profile.inferenceGatewayBaseUrl -isnot [string]) {
            throw 'Unexpected Gateway/Bearer profile configuration.'
        }
        foreach ($model in $profile.inferenceModels) {
            if ($model -isnot [pscustomobject] -or $model.name -isnot [string] -or
                @($model.PSObject.Properties.Name | Where-Object { $_ -cnotin @('name', 'behavesAs') }).Count -ne 0 -or
                ($model.PSObject.Properties['behavesAs'] -and $model.behavesAs -isnot [string])) {
                throw 'Invalid model entry.'
            }
        }
        if ('coworkEgressAllowedHosts' -cin $fields) {
            $hosts = $profile.coworkEgressAllowedHosts
            if ($hosts -isnot [array] -or $hosts.Count -eq 0 -or @($hosts | Where-Object { $_ -isnot [string] }).Count) {
                throw 'Invalid egress allowlist.'
            }
            Get-FoundryDesktopEgressHosts -AdditionalEgressAllowedHost $hosts | Out-Null
        }
        $connection = ConvertTo-FoundryConnection ([pscustomobject]@{
            anthropicBaseUrl = $profile.inferenceGatewayBaseUrl
            tenantId = $helperArgs[1]
            deployments = $profile.inferenceModels
        })
    } catch {
        throw 'The generated profile is not a valid Foundry Gateway/Bearer helper profile.'
    }
    if (-not [string]::Equals($helper, $ExpectedHelperPath, [StringComparison]::Ordinal)) {
        throw 'The generated profile does not reference the trusted credential helper. Confirm the helper path explicitly before activation.'
    }
    try {
        $helperAttributes = Get-FoundryDesktopFileAttributes $helper
        if ($null -eq $helperAttributes -or
            ($helperAttributes -band ([IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint))) {
            throw 'Expected regular file.'
        }
        $helperStream = [IO.File]::Open($helper, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
        $helperStream.Dispose()
    } catch {
        throw 'The trusted credential helper is unreadable or is not a regular file.'
    }
    Assert-FoundryDesktopActivationProfile $connection
    ,$bytes
}

function Initialize-FoundryDesktopLauncher {
    if (-not ('FoundryDesktop.NativeLauncher' -as [type])) {
        Add-Type -ErrorAction Stop -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace FoundryDesktop {
    public static class NativeLauncher {
        [ComImport, Guid("2E941141-7F97-4756-BA1D-9DECDE894A3D"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface IApplicationActivationManager {
            void ActivateApplication([MarshalAs(UnmanagedType.LPWStr)] string appId,
                [MarshalAs(UnmanagedType.LPWStr)] string arguments, uint options, out uint processId);
        }
        public static uint Activate(string appId) {
            var clsid = new Guid("45BA127D-10A8-46EA-8AB7-56EA9078943C");
            object instance = Activator.CreateInstance(Type.GetTypeFromCLSID(clsid));
            try {
                uint processId;
                ((IApplicationActivationManager)instance).ActivateApplication(appId, null, 0, out processId);
                return processId;
            } finally {
                Marshal.ReleaseComObject(instance);
            }
        }
    }
}
'@
    }
}

function Start-FoundryDesktopRegisteredApp {
    param([string]$AppId)

    $processId = [FoundryDesktop.NativeLauncher]::Activate($AppId)
    if ($processId -eq 0) { throw 'Windows returned no process ID for Claude Desktop activation.' }
}

function Test-FoundryDesktopBytesEqual {
    param([byte[]]$Left, [byte[]]$Right)

    if ($null -eq $Left -or $null -eq $Right) { return ($null -eq $Left -and $null -eq $Right) }
    [System.Collections.StructuralComparisons]::StructuralEqualityComparer.Equals($Left, $Right)
}

function Get-FoundryDesktopMetadataFingerprint {
    param([byte[]]$Bytes)

    if ($null -eq $Bytes) { return 'absent' }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { [Convert]::ToBase64String($sha.ComputeHash($Bytes)) }
    finally { $sha.Dispose() }
}

function Assert-FoundryDesktopMetadataUnchanged {
    param([string]$Path, [byte[]]$Expected)

    $attributes = Get-FoundryDesktopFileAttributes $Path
    if ($null -eq $attributes -and $null -eq $Expected) { return }
    if ($null -eq $attributes -or $null -eq $Expected -or
        ($attributes -band ([IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint)) -or
        -not (Test-FoundryDesktopBytesEqual ([IO.File]::ReadAllBytes($Path)) $Expected)) {
        throw 'Desktop profile metadata changed during activation. Activation was refused.'
    }
}

function Write-FoundryDesktopNewFile {
    param([string]$Path, [byte[]]$Bytes)

    $stream = [IO.File]::Open($Path, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try {
        try {
            $stream.Write($Bytes, 0, $Bytes.Length)
            $stream.Flush($true)
        } finally { $stream.Dispose() }
    } catch {
        [IO.File]::Delete($Path)
        throw
    }
}

function Set-FoundryDesktopActivationMetadata {
    param([string]$StagedPath, [string]$Path, [string]$BackupPath, [switch]$NewStore)

    if ($NewStore) { [IO.File]::Move($StagedPath, $Path) }
    else {
        if ($null -ne (Get-FoundryDesktopFileAttributes $BackupPath)) {
            throw 'The Desktop metadata backup path already exists.'
        }
        [IO.File]::Replace($StagedPath, $Path, $BackupPath)
    }
}

function Install-FoundryDesktopProfile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$ProfilePath,
        [Parameter(Mandatory = $true)] $Target,
        [ValidateNotNullOrEmpty()]
        [string]$ExpectedHelperPath = "$PSScriptRoot\..\claude-desktop\Get-FoundryBearerGatewayCredential.cmd"
    )

    try { $trustedHelper = Resolve-FoundryDesktopHelperPath $ExpectedHelperPath }
    catch { throw 'Cannot resolve the trusted credential helper to an existing absolute file.' }
    $profileBytes = Read-FoundryDesktopActivationProfileBytes $ProfilePath $trustedHelper
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    try { $mutex = [Threading.Mutex]::new($false, "Global\ClaudeOnFoundryDesktop-$($identity.User.Value)") }
    finally { $identity.Dispose() }
    $locked = $false
    try {
        try { $locked = $mutex.WaitOne(0) }
        catch [Threading.AbandonedMutexException] {
            $locked = $true
            throw 'A previous activation did not finish. Inspect the Desktop profile store before retrying.'
        }
        if (-not $locked) { throw 'Another Desktop activation is already in progress.' }
        $current = Get-FoundryDesktopActivationTarget $Target.ProfileName
        if ($current.AppId -cne $Target.AppId -or $current.StorePath -ine $Target.StorePath -or
            $current.MetadataFingerprint -cne $Target.MetadataFingerprint) {
            throw 'The Desktop activation target changed after validation. Run setup again.'
        }
        Initialize-FoundryDesktopLauncher
        $store = $current.StorePath
        $snapshot = Get-FoundryDesktopActivationMetadata $store $current.ProfileName
        if ((Get-FoundryDesktopMetadataFingerprint $snapshot.Bytes) -cne $current.MetadataFingerprint) {
            throw 'Desktop profile metadata changed during activation. Activation was refused.'
        }

        $id = [Guid]::NewGuid().ToString()
        $newProfile = Join-Path $store "$id.json"
        $stage = Join-Path $store ".foundry-$id.stage"
        $backup = Join-Path $store ".foundry-$id.previous"
        $recovery = Join-Path $store ".foundry-$id.recovery"
        $metadata = [ordered]@{
            appliedId = $id
            entries = @($snapshot.Entries) + @([ordered]@{ id = $id; name = $current.ProfileName })
        }
        $newBytes = [Text.UTF8Encoding]::new($false).GetBytes(($metadata | ConvertTo-Json -Depth 5 -Compress))
        $profileWritten = $stageWritten = $replacementStarted = $replaced = $launchAttempted = $false
        try {
            Assert-FoundryDesktopUnmanaged
            Assert-FoundryDesktopFullyQuit
            [void][IO.Directory]::CreateDirectory($store)
            Assert-FoundryDesktopMetadataUnchanged $snapshot.Path $snapshot.Bytes
            Write-FoundryDesktopNewFile $newProfile $profileBytes
            $profileWritten = $true
            Write-FoundryDesktopNewFile $stage $newBytes
            $stageWritten = $true
            Assert-FoundryDesktopUnmanaged
            Assert-FoundryDesktopFullyQuit
            Assert-FoundryDesktopMetadataUnchanged $snapshot.Path $snapshot.Bytes
            $replacementStarted = $true
            Set-FoundryDesktopActivationMetadata $stage $snapshot.Path $backup -NewStore:($null -eq $snapshot.Bytes)
            $replaced = $true
            if ($null -ne $snapshot.Bytes -and
                -not (Test-FoundryDesktopBytesEqual ([IO.File]::ReadAllBytes($backup)) $snapshot.Bytes)) {
                throw 'Desktop profile metadata changed during the atomic replacement.'
            }
            Assert-FoundryDesktopUnmanaged
            Assert-FoundryDesktopFullyQuit
            Assert-FoundryDesktopMetadataUnchanged $snapshot.Path $newBytes
            $launchAttempted = $true
            Start-FoundryDesktopRegisteredApp $current.AppId
        } catch {
            $activationError = $_
            if ($launchAttempted) {
                $detail = if ($activationError.Exception.InnerException) { $activationError.Exception.InnerException } else { $activationError.Exception }
                throw ('Claude Desktop launch could not be confirmed (HRESULT 0x{0:X8}). Profile {1} remains selected; no rollback was attempted.' -f $detail.HResult, $id)
            }
            try {
                if ($replaced) {
                    Assert-FoundryDesktopFullyQuit
                    Assert-FoundryDesktopMetadataUnchanged $snapshot.Path $newBytes
                    if ($null -ne $snapshot.Bytes) {
                        [IO.File]::Replace($backup, $snapshot.Path, $recovery)
                        # Detect and retain any external metadata displaced during recovery.
                        Assert-FoundryDesktopMetadataUnchanged $recovery $newBytes
                        [IO.File]::Delete($recovery)
                    } else {
                        [IO.File]::Move($snapshot.Path, $recovery)
                        Assert-FoundryDesktopMetadataUnchanged $recovery $newBytes
                        [IO.File]::Delete($recovery)
                    }
                } elseif ($replacementStarted) {
                    Assert-FoundryDesktopMetadataUnchanged $snapshot.Path $snapshot.Bytes
                    if ($null -ne (Get-FoundryDesktopFileAttributes $backup)) {
                        throw 'An unexpected metadata backup exists.'
                    }
                }
                if ($profileWritten) {
                    Assert-FoundryDesktopMetadataUnchanged $newProfile $profileBytes
                    [IO.File]::Delete($newProfile)
                }
                if ($stageWritten) { [IO.File]::Delete($stage) }
            } catch {
                throw "Desktop activation failed and the store may have changed. No further recovery was attempted; inspect the store and any .foundry-$id recovery files before retrying."
            }
            throw $activationError
        }
        if ($null -ne $snapshot.Bytes) {
            try { [IO.File]::Delete($backup) }
            catch { Write-Warning "Desktop launch was dispatched, but activation backup .foundry-$id.previous could not be removed." }
        }
        [pscustomobject]@{ DesktopProfileId = $id; DesktopProfileName = $current.ProfileName; DesktopLaunched = $true }
    } finally {
        if ($locked) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}
