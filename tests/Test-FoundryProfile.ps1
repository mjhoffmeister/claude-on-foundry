$ErrorActionPreference = 'Stop'

$root = Split-Path $PSScriptRoot -Parent
$connectionScript = Join-Path $root 'scripts\Get-FoundryConnection.ps1'
$guidedScript = Join-Path $root 'scripts\Connect-FoundryDesktop.ps1'
$setProfileScript = Join-Path $root 'scripts\Set-FoundryDesktopProfile.ps1'
$generator = Join-Path $root 'claude-desktop\New-FoundryGatewayProfile.ps1'
$credentialCheck = Join-Path $root 'claude-desktop\Test-FoundryCredential.ps1'
$messagesScript = Join-Path $root 'scripts\Test-FoundryMessages.ps1'

function Assert($Condition, [string]$Message) {
    if (-not $Condition) {
        throw "FAILED: $Message"
    }
}

function AssertThrows([scriptblock]$Action, [string]$Message, [string]$Detail) {
    $failed = $false
    try {
        & $Action | Out-Null
    } catch {
        if ($Detail) { Assert ($_.Exception.Message -like "*$Detail*") "$Message (unexpected error: $_)" }
        $failed = $true
    }
    Assert $failed $Message
}

$tenant = '00000000-0000-0000-0000-000000000001'
$baseUrl = 'https://example.services.ai.azure.com/anthropic'
$projectId = "/subscriptions/00000000-0000-0000-0000-000000000002/resourceGroups/example-rg/providers/Microsoft.CognitiveServices/accounts/example-account/projects/example-project"
$accountId = $projectId -replace '/projects/[^/]+$', ''
$subscription = ($accountId -split '/')[2]
$connectionArgs = @{
    TenantId         = $tenant
    AnthropicBaseUrl = $baseUrl
}

$testDirectory = Join-Path ([IO.Path]::GetTempPath()) ('foundry profile test ' + [Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($testDirectory)
$paths = @{
    DefaultProfile   = Join-Path $testDirectory 'default.json'
    DirectProfile    = Join-Path $testDirectory 'direct.json'
    ResearchProfile  = Join-Path $testDirectory 'research.json'
    CustomProfile    = Join-Path $testDirectory 'custom.json'
    InvalidProfile   = Join-Path $testDirectory 'invalid.json'
    TerraformOutput  = Join-Path $testDirectory 'terraform.json'
    TerraformProfile = Join-Path $testDirectory 'terraform-profile.json'
    Helper           = Join-Path $testDirectory 'helper test.cmd'
    RelativeProfile  = Join-Path $testDirectory 'relative.json'
    GuidedProfile    = Join-Path $testDirectory 'guided direct.json'
    GuidedExportOnly = Join-Path $testDirectory 'guided export only.json'
    GuidedEndpoint   = Join-Path $testDirectory 'guided owner endpoint.json'
    GuidedFile       = Join-Path $testDirectory 'guided connection file.json'
    GuidedDiscovery  = Join-Path $testDirectory 'guided discovery.json'
    WrapperDefault   = Join-Path $testDirectory 'wrapper default.json'
    WrapperCustom    = Join-Path $testDirectory 'wrapper custom.json'
    Starter          = Join-Path $testDirectory 'starter copy'
    FakeAz           = Join-Path $testDirectory 'az.cmd'
    FakeAzScript     = Join-Path $testDirectory 'fake az.ps1'
    CliLog           = Join-Path $testDirectory 'azure reads.log'
    ActivationLog    = Join-Path $testDirectory 'activation.log'
}
$savedPath = $env:PATH
$savedHost = $env:FOUNDRY_PROFILE_TEST_HOST
$savedScenario = $env:FOUNDRY_PROFILE_TEST_SCENARIO
$savedActivationLog = $env:FOUNDRY_PROFILE_TEST_ACTIVATION_LOG
$savedActivationScenario = $env:FOUNDRY_PROFILE_TEST_ACTIVATION_SCENARIO

try {
    foreach ($folder in @('scripts', 'claude-desktop')) {
        New-Item -ItemType Directory -Path (Join-Path $paths.Starter $folder) -Force | Out-Null
    }
    Copy-Item -Path "$root\scripts\*Foundry*.ps1" -Destination (Join-Path $paths.Starter 'scripts')
    Copy-Item -Path "$root\claude-desktop\*" -Destination (Join-Path $paths.Starter 'claude-desktop')

    $connectionScript = Join-Path $paths.Starter 'scripts\Get-FoundryConnection.ps1'
    $guidedScript = Join-Path $paths.Starter 'scripts\Connect-FoundryDesktop.ps1'
    $setProfileScript = Join-Path $paths.Starter 'scripts\Set-FoundryDesktopProfile.ps1'
    $generator = Join-Path $paths.Starter 'claude-desktop\New-FoundryGatewayProfile.ps1'
    $credentialCheck = Join-Path $paths.Starter 'claude-desktop\Test-FoundryCredential.ps1'
    $messagesScript = Join-Path $paths.Starter 'scripts\Test-FoundryMessages.ps1'
    . (Join-Path $paths.Starter 'scripts\FoundryConnection.Common.ps1')

    # Serialize a real helper path containing spaces, without calling the helper.
    $shippedHelper = Join-Path $paths.Starter 'claude-desktop\Get-FoundryBearerGatewayCredential.cmd'
    Copy-Item -LiteralPath $shippedHelper -Destination $paths.Helper

    @'
@echo off
setlocal
set "FOUNDRY_PROFILE_TEST_COMMAND=%~1 %~2"
set "FOUNDRY_PROFILE_TEST_TARGET=%~5"
if "%~1"=="account" set "FOUNDRY_PROFILE_TEST_TARGET=%~4"
"%FOUNDRY_PROFILE_TEST_HOST%" -NoProfile -NonInteractive -File "%~dp0fake az.ps1"
exit /b %errorlevel%
'@ | Set-Content -LiteralPath $paths.FakeAz -Encoding ASCII
    @'
$subscription = '00000000-0000-0000-0000-000000000002'
$tenant = '00000000-0000-0000-0000-000000000001'
$accountId = "/subscriptions/$subscription/resourceGroups/example-rg/providers/Microsoft.CognitiveServices/accounts/example-account"
$command = $env:FOUNDRY_PROFILE_TEST_COMMAND
$target = $env:FOUNDRY_PROFILE_TEST_TARGET
$scenario = $env:FOUNDRY_PROFILE_TEST_SCENARIO
"$command $target" | Add-Content -LiteralPath "$PSScriptRoot\azure reads.log"

function New-Deployment($name, $model, $format = 'Anthropic', $state = 'Succeeded') {
    @{
        id = "$accountId/deployments/$name"
        name = $name
        properties = @{ model = @{ name = $model; format = $format; version = '1' }; provisioningState = $state }
    }
}

$result = switch ($command) {
    'account show' {
        if ($target -ne $subscription) { exit 21 }
        @{
            id = $subscription
            tenantId = if ($scenario -eq 'wrong-tenant') { $subscription } else { $tenant }
            state = if ($scenario -eq 'disabled') { 'Disabled' } else { 'Enabled' }
        }
    }
    'cognitiveservices account' {
        if ($target -ne $accountId) { exit 22 }
        @{
            id = if ($scenario -eq 'wrong-account') { "$accountId-other" } else { $accountId }
            kind = 'AIServices'
            properties = @{ customSubDomainName = 'actual-endpoint'; endpoint = 'https://unused.cognitiveservices.azure.com' }
        }
    }
    'rest --method' {
        $prefix = 'https://management.azure.com'
        $accountsUrl = "$prefix/subscriptions/$subscription/providers/Microsoft.CognitiveServices/accounts?api-version=2025-06-01"
        $deploymentUrl = "$prefix$accountId/deployments?api-version=2025-06-01"
        if ($target -eq $accountsUrl) {
            if ($scenario -eq 'deny-accounts') { Write-Output 'AuthorizationFailed'; exit 23 }
            @{ value = @(
                @{ id = $accountId; name = 'example-account'; kind = 'AIServices' }
                @{ id = "$accountId-other"; name = 'example-account-other'; kind = 'OpenAI' }
            ) }
        } elseif ($target -eq "$prefix$accountId/projects/example-project?api-version=2025-06-01") {
            @{ id = if ($scenario -eq 'wrong-project') { "$accountId/projects/other" } else { "$accountId/projects/example-project" } }
        } elseif ($target -eq $deploymentUrl) {
            if ($scenario -eq 'deny-deployments') { Write-Output 'AuthorizationFailed'; exit 24 }
            if ($scenario -eq 'empty') {
                @{ value = @((New-Deployment 'failed' 'claude-sonnet-4-6' 'Anthropic' 'Failed')) }
            } else {
                @{
                    value = @(
                        (New-Deployment 'Team-Sonnet' 'claude-sonnet-4-6')
                        (New-Deployment 'pending' 'claude-sonnet-4-6' 'Anthropic' 'Creating')
                        (New-Deployment 'openai' 'claude-sonnet-4-6' 'OpenAI')
                        (New-Deployment 'non-claude' 'other-model')
                    )
                    nextLink = "$deploymentUrl&cursor=two"
                }
            }
        } elseif ($target -eq "$deploymentUrl&cursor=two") {
            $second = switch ($scenario) {
                'ambiguous' { New-Deployment 'team-sonnet' 'claude-opus-4-6' }
                'invalid-model' { New-Deployment 'unsupported' 'claude-sonnet' }
                default { New-Deployment 'claude-haiku-4-5' 'claude-haiku-4-5' }
            }
            @{ value = @($second) }
        } else { exit 25 }
    }
    default { exit 26 }
}
$result | ConvertTo-Json -Depth 10 -Compress
'@ | Set-Content -LiteralPath $paths.FakeAzScript -Encoding ASCII
    @'
$scenario = $env:FOUNDRY_PROFILE_TEST_ACTIVATION_SCENARIO
$logPath = $env:FOUNDRY_PROFILE_TEST_ACTIVATION_LOG

function Add-ActivationLogLine {
    param([string]$Line)
    if ($logPath) { Add-Content -LiteralPath $logPath -Value $Line }
}

function Get-FoundryDesktopActivationTarget {
    param([string]$ProfileName)

    Add-ActivationLogLine "target:$ProfileName"
    if ($scenario -eq 'target-failure') { throw 'Desktop must be closed before activation.' }
    [pscustomobject]@{
        ProfileName = $ProfileName
        Target = 'desktop-target'
    }
}

function Assert-FoundryDesktopActivationProfile {
    param($Connection)

    Add-ActivationLogLine ('assert:' + (@($Connection.deployments.name) -join ','))
    if ($scenario -eq 'assert-failure') { throw 'Desktop profile store rejects this deployment alias.' }
}

function Install-FoundryDesktopProfile {
    param([string]$ProfilePath, $Target, [string]$ExpectedHelperPath)

    Add-ActivationLogLine "install:${ProfilePath}:$($Target.ProfileName):$ExpectedHelperPath"
    $profile = Get-Content -LiteralPath $ProfilePath -Raw | ConvertFrom-Json
    if ($profile.inferenceCredentialHelper -cne $ExpectedHelperPath) {
        throw 'Expected helper path does not match the profile helper path.'
    }
    if ($scenario -eq 'install-failure') { throw 'Desktop profile selection failed.' }
    [pscustomobject]@{
        DesktopProfileId = 'desktop-profile-id'
        DesktopProfileName = $Target.ProfileName
        DesktopLaunched = $true
    }
}
'@ | Set-Content -LiteralPath (Join-Path $paths.Starter 'scripts\FoundryDesktop.Activation.ps1') -Encoding ASCII
    $env:FOUNDRY_PROFILE_TEST_HOST = (Get-Process -Id $PID).Path
    $env:FOUNDRY_PROFILE_TEST_SCENARIO = 'normal'
    $env:FOUNDRY_PROFILE_TEST_ACTIVATION_LOG = $paths.ActivationLog
    $env:FOUNDRY_PROFILE_TEST_ACTIVATION_SCENARIO = 'normal'
    $env:PATH = "$testDirectory;$savedPath"
    Assert ((Get-Command az).Source -eq $paths.FakeAz) 'tests resolve az to the local fake only'

    $connection = & $connectionScript @connectionArgs -DeploymentName 'alias-one', 'alias-two' -ExistingProjectId $projectId
    Assert ($connection.project.name -eq 'example-project') 'project ID yields project name'
    Assert ($connection.anthropicBaseUrl -ceq $baseUrl) 'project does not alter account endpoint'

    $namedProject = & $connectionScript @connectionArgs -DeploymentName 'alias-one' -ExistingProjectName 'example-project'
    Assert ($namedProject.project.name -ceq 'example-project' -and
        $namedProject.anthropicBaseUrl -ceq $baseUrl) 'named project preserves account endpoint'

    & $generator -Connection $connection -OutputPath $paths.DefaultProfile -HelperPath $paths.Helper -HelperTtlSec 240 | Out-Null
    $jsonText = Get-Content -LiteralPath $paths.DefaultProfile -Raw
    $profile = $jsonText | ConvertFrom-Json
    Assert ($profile.inferenceProvider -ceq 'gateway' -and
        $profile.inferenceGatewayAuthScheme -ceq 'bearer' -and
        $profile.inferenceCredentialKind -ceq 'helper-script') 'gateway bearer helper configuration'
    Assert ($profile.inferenceGatewayBaseUrl -ceq $baseUrl) 'base URL'
    Assert ([IO.Path]::IsPathRooted($profile.inferenceCredentialHelper) -and
        $profile.inferenceCredentialHelper -ceq $paths.Helper) 'absolute helper path with spaces'
    Assert ($jsonText.Contains('\\')) 'Windows helper path is escaped in JSON'
    Assert (($profile.inferenceModels.name -join ',') -ceq 'alias-one,alias-two') 'deployment aliases'
    Assert (($profile.inferenceCredentialHelperArgs -join ',') -ceq "-TenantId,$tenant,-CacheTtlSec,240" -and
        $profile.inferenceCredentialHelperTtlSec -eq 240) 'matching tenant and TTL helper arguments'
    Assert (-not $profile.PSObject.Properties['coworkEgressAllowedHosts']) 'egress omitted by default'
    Assert (-not $profile.PSObject.Properties['inferenceGatewayApiKey'] -and
        $jsonText -notmatch '(?i)accessToken|Bearer eyJ') 'no secret or API key'

    & $generator -AnthropicBaseUrl $baseUrl -TenantId $tenant `
        -DeploymentName 'alias-one', 'alias-two' -OutputPath $paths.DirectProfile -HelperPath $paths.Helper | Out-Null
    $directProfile = Get-Content -LiteralPath $paths.DirectProfile -Raw | ConvertFrom-Json
    Assert ($directProfile.inferenceGatewayBaseUrl -ceq $baseUrl -and
        ($directProfile.inferenceModels.name -join ',') -ceq 'alias-one,alias-two' -and
        $directProfile.inferenceCredentialHelperArgs[1] -ceq $tenant) 'direct values generate the same validated profile'

    AssertThrows {
        & $generator -AnthropicBaseUrl $baseUrl -TenantId $tenant -OutputPath $paths.InvalidProfile
    } 'incomplete direct input rejected'
    AssertThrows {
        & $generator -Connection $connection -AnthropicBaseUrl $baseUrl -TenantId $tenant `
            -DeploymentName 'alias-one' -OutputPath $paths.InvalidProfile
    } 'mixed direct and connection input rejected'

    AssertThrows {
        & $generator -Connection $connection -OutputPath $paths.DefaultProfile
    } 'existing output must not be overwritten'
    Assert ((Get-Content -LiteralPath $paths.DefaultProfile -Raw) -ceq $jsonText) 'existing output stays unchanged'

    $researchArgs = @{
        Connection                  = $connection
        OutputPath                  = $paths.ResearchProfile
        WebResearchEgress           = $true
        AdditionalEgressAllowedHost = @('GITHUB.com', 'api.github.com')
    }
    & $generator @researchArgs | Out-Null
    $research = Get-Content -LiteralPath $paths.ResearchProfile -Raw | ConvertFrom-Json
    Assert (($research.coworkEgressAllowedHosts -join ',') -ceq 'github.com,learn.microsoft.com,api.github.com') 'preset hosts merged and deduplicated'

    & $generator -Connection $connection -OutputPath $paths.CustomProfile -AdditionalEgressAllowedHost 'raw.githubusercontent.com' | Out-Null
    $custom = Get-Content -LiteralPath $paths.CustomProfile -Raw | ConvertFrom-Json
    Assert (@($custom.coworkEgressAllowedHosts).Count -eq 1 -and
        $custom.coworkEgressAllowedHosts[0] -ceq 'raw.githubusercontent.com') 'custom host without preset'

    AssertThrows {
        & $generator -Connection $connection -OutputPath $paths.InvalidProfile -AdditionalEgressAllowedHost '*.example.com'
    } 'wildcard host rejected'
    AssertThrows {
        & $generator -Connection $connection -OutputPath $paths.InvalidProfile -AdditionalEgressAllowedHost 'https://github.com/x'
    } 'URL host rejected'
    Assert (-not (Test-Path -LiteralPath $paths.InvalidProfile)) 'invalid inputs do not write output'

    $terraformConnection = @{
        anthropicBaseUrl = "$baseUrl/"
        tenantId         = $tenant
        deployments      = @(
            @{ name = 'custom-alias'; behavesAs = $null }
            @{ name = 'mapped'; behavesAs = 'claude-sonnet-4-6' }
        )
        project          = @{ id = $projectId; name = 'example-project' }
    }
    $terraformOutput = @{ foundry_connection = @{ value = $terraformConnection } }
    $terraformOutput | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $paths.TerraformOutput -Encoding UTF8
    $normalizedTerraform = Read-FoundryConnection -ConnectionPath $paths.TerraformOutput
    Assert ($normalizedTerraform.anthropicBaseUrl -ceq $baseUrl -and
        $normalizedTerraform.deployments[1].behavesAs -ceq 'claude-sonnet-4-6' -and
        -not $normalizedTerraform.deployments[0].PSObject.Properties['behavesAs']) 'Terraform wrapper and optional null identity'

    & $generator -ConnectionPath $paths.TerraformOutput -OutputPath $paths.TerraformProfile | Out-Null
    $terraformProfile = Get-Content -LiteralPath $paths.TerraformProfile -Raw | ConvertFrom-Json
    Assert ($terraformProfile.inferenceModels[1].behavesAs -ceq 'claude-sonnet-4-6' -and
        $terraformProfile.inferenceGatewayBaseUrl -ceq $baseUrl) 'Terraform wrapper generates a profile'

    AssertThrows {
        ConvertTo-FoundryConnection ([pscustomobject]@{
            anthropicBaseUrl = "$baseUrl/v1/messages"
            tenantId         = $tenant
            deployments      = @(@{ name = 'a' })
        })
    } 'operation URL rejected'
    AssertThrows {
        ConvertTo-FoundryConnection ([pscustomobject]@{
            anthropicBaseUrl = 'http://example.services.ai.azure.com/anthropic'
            tenantId         = $tenant
            deployments      = @(@{ name = 'a' })
        })
    } 'HTTP rejected'
    AssertThrows {
        ConvertTo-FoundryConnection ([pscustomobject]@{
            anthropicBaseUrl = $baseUrl
            tenantId         = $tenant
            deployments      = @(@{ name = 'a' }, @{ name = 'A' })
        })
    } 'duplicate aliases rejected'
    AssertThrows {
        ConvertTo-FoundryConnection ([pscustomobject]@{
            anthropicBaseUrl = $baseUrl
            tenantId         = $tenant
            deployments      = @(@{ name = 'a'; behavesAs = 'sonnet' })
        })
    } 'invalid identity hint rejected'
    AssertThrows {
        & $connectionScript @connectionArgs -DeploymentName 'a' -ExistingProjectId $projectId -AccountName 'another-account'
    } 'conflicting project/account rejected'
    AssertThrows { & $connectionScript @connectionArgs } 'deployment required for connection'
    AssertThrows {
        & $messagesScript -Connection $connection -DeploymentName 'not-listed'
    } 'Messages rejects unlisted deployment before authentication or network'
    AssertThrows {
        & $credentialCheck -TenantId 'not-a-guid'
    } 'credential check rejects invalid tenant before starting the helper'

    Push-Location $testDirectory
    try {
        & $generator -Connection $connection -OutputPath 'relative.json' | Out-Null
        Assert (Test-Path -LiteralPath $paths.RelativeProfile) 'relative output resolves against PowerShell working directory'
    } finally {
        Pop-Location
    }

    Push-Location $testDirectory
    try {
        $originalHome = $HOME
        $defaultDirectory = Join-Path $testDirectory '.claude-on-foundry'
        $defaultDesktopDirectory = Join-Path $defaultDirectory 'desktop'
        $defaultProfile = Join-Path $defaultDesktopDirectory 'foundry-profile.json'
        try {
            Set-Variable -Name HOME -Value $testDirectory -Force
            & $guidedScript -ListOptions | Out-Null
            Assert (-not (Test-Path -LiteralPath $defaultDirectory)) 'ListOptions does not create the default directory'
            Assert (-not (Test-Path -LiteralPath $paths.ActivationLog)) 'ListOptions must not touch the Desktop profile store'
            $defaultResult = & $guidedScript -NonInteractive @connectionArgs -DeploymentName 'owner-alias' 6>$null
            Assert ($defaultResult.ProfilePath -ceq $defaultProfile -and
                $defaultResult.DesktopProfileName -ceq 'Foundry Gateway' -and
                $defaultResult.DesktopLaunched) 'guided profile defaults to the per-user desktop directory and activates Desktop by default'
            $defaultJson = Get-Content -LiteralPath $defaultProfile -Raw
            Assert (($defaultJson | ConvertFrom-Json).inferenceModels[0].name -ceq 'owner-alias') 'default profile is importable JSON'
            AssertThrows { & $guidedScript -NonInteractive @connectionArgs -DeploymentName 'another' } `
                'guided output refuses to overwrite the default profile' 'already exists'
            Assert ((Get-Content -LiteralPath $defaultProfile -Raw) -ceq $defaultJson) 'default collision leaves the profile unchanged'
        } finally {
            Set-Variable -Name HOME -Value $originalHome -Force
            foreach ($path in @($defaultProfile, $defaultDesktopDirectory, $defaultDirectory)) {
                if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
            }
        }

        $guidedArgs = @{
            NonInteractive              = $true
            OutputPath                  = 'guided direct.json'
            ProfileName                 = 'Contoso Gateway'
            HelperPath                  = 'helper test.cmd'
            HelperTtlSec                = 240
            WebResearchEgress           = $true
            AdditionalEgressAllowedHost = 'api.github.com'
        }
        Clear-Content -LiteralPath $paths.ActivationLog
        $beforeLocation = (Get-Location).Path
        $beforeTerraform = $env:TF_DATA_DIR
        $ownerResult = @(& $guidedScript @guidedArgs -TenantId $tenant -CustomSubdomain 'EXAMPLE' `
            -DeploymentName 'owner-alias', 'owner-alias-two' 6>$null)
        $ownerProfile = Get-Content -LiteralPath $ownerResult[0].ProfilePath -Raw | ConvertFrom-Json
        Assert ($ownerResult.Count -eq 1 -and $ownerResult[0].ProfilePath -ceq $paths.GuidedProfile -and
            $ownerResult[0].DeploymentAliases.Count -eq 2 -and
            $ownerResult[0].DesktopProfileName -ceq 'Contoso Gateway' -and
            $ownerResult[0].DesktopProfileId -ceq 'desktop-profile-id' -and
            $ownerResult[0].DesktopLaunched) 'guided owner result is one object with profile, aliases, and Desktop activation fields'
        Assert ($ownerProfile.inferenceGatewayBaseUrl -ceq $baseUrl -and
            $ownerProfile.inferenceCredentialHelper -ceq $paths.Helper -and
            $ownerProfile.inferenceCredentialHelperTtlSec -eq 240 -and
            ($ownerProfile.inferenceModels.name -join ',') -ceq 'owner-alias,owner-alias-two' -and
            ($ownerProfile.coworkEgressAllowedHosts -join ',') -ceq 'github.com,learn.microsoft.com,api.github.com') 'guided path delegates real JSON and optional settings to the generator'
        $activationLines = Get-Content -LiteralPath $paths.ActivationLog
        $targetCount = @($activationLines | Where-Object { $_ -eq 'target:Contoso Gateway' }).Count
        $assertCount = @($activationLines | Where-Object { $_ -eq 'assert:owner-alias,owner-alias-two' }).Count
        $installMatches = @($activationLines | Where-Object { $_ -like "install:*:Contoso Gateway:$($paths.Helper)" }).Count
        Assert ($targetCount -eq 1 -and $assertCount -eq 1 -and $installMatches -eq 1) 'guided default flow preflights, validates aliases, and activates with a stable target'

        $activationBeforeExport = @($activationLines).Count
        $exportOnly = & $guidedScript -NonInteractive @connectionArgs -DeploymentName 'owner-alias' `
            -OutputPath $paths.GuidedExportOnly -ExportOnly 6>$null
        Assert ($exportOnly.ProfilePath -ceq $paths.GuidedExportOnly -and
            $exportOnly.DeploymentAliases.Count -eq 1 -and
            -not $exportOnly.PSObject.Properties['DesktopProfileId']) 'ExportOnly keeps the prior profile-only contract'
        Assert ((Get-Content -LiteralPath $paths.ActivationLog).Count -eq $activationBeforeExport) 'ExportOnly skips Desktop preflight and activation'

        & $generator -Connection $connection -OutputPath $paths.WrapperDefault | Out-Null
        & $generator -Connection $connection -OutputPath $paths.WrapperCustom -HelperPath $paths.Helper | Out-Null

        Clear-Content -LiteralPath $paths.ActivationLog
        $wrapperDefault = & $setProfileScript -ProfilePath $paths.WrapperDefault -ProfileName 'Recovery Gateway' 6>$null
        Assert ($wrapperDefault.ProfilePath -ceq $paths.WrapperDefault -and
            $wrapperDefault.DesktopProfileName -ceq 'Recovery Gateway' -and
            $wrapperDefault.DesktopLaunched) 'standalone recovery wrapper activates a generated profile with trusted default helper'
        $wrapperDefaultLog = Get-Content -LiteralPath $paths.ActivationLog
        Assert (($wrapperDefaultLog -join '|') -like "target:Recovery Gateway|install:*:Recovery Gateway:$shippedHelper") 'wrapper passes the shipped helper as the trusted default'

        AssertThrows { & $setProfileScript -ProfilePath $paths.WrapperCustom -ProfileName 'Recovery Custom' } `
            'custom helper requires explicit trusted helper path for standalone recovery' 'helper'
        $wrapperCustom = & $setProfileScript -ProfilePath $paths.WrapperCustom -ProfileName 'Recovery Custom' -HelperPath $paths.Helper 6>$null
        Assert ($wrapperCustom.DesktopProfileName -ceq 'Recovery Custom' -and
            $wrapperCustom.DesktopProfileId -ceq 'desktop-profile-id') 'wrapper accepts an explicit trusted custom helper path'

        Clear-Content -LiteralPath $paths.ActivationLog
        $null = & powershell.exe -NoProfile -File $setProfileScript -ProfilePath $paths.WrapperDefault -ProfileName 'Recovery Windows PS' 6>$null
        Assert ($LASTEXITCODE -eq 0) 'standalone recovery wrapper runs under Windows PowerShell 5.1'
        $null = & $env:FOUNDRY_PROFILE_TEST_HOST -NoProfile -File $setProfileScript -ProfilePath $paths.WrapperDefault -ProfileName 'Recovery PowerShell 7' 6>$null
        Assert ($LASTEXITCODE -eq 0) 'standalone recovery wrapper runs under PowerShell 7'
        $editionLog = Get-Content -LiteralPath $paths.ActivationLog
        Assert (($editionLog -join '|') -like 'target:Recovery Windows PS|install:*|target:Recovery PowerShell 7|install:*') 'both PowerShell editions execute the standalone recovery wrapper path'

        $fileResult = & $guidedScript -NonInteractive -ConnectionPath 'terraform.json' -OutputPath 'guided connection file.json' 6>$null
        $fileProfile = Get-Content -LiteralPath $fileResult.ProfilePath -Raw | ConvertFrom-Json
        Assert ($fileResult.ProfilePath -ceq $paths.GuidedFile -and
            $fileResult.DesktopProfileName -ceq 'Foundry Gateway' -and
            $fileProfile.inferenceModels[1].behavesAs -ceq 'claude-sonnet-4-6') 'relative connection file preserves explicit identity hint and activates Desktop'
        Assert ((Get-Location).Path -ceq $beforeLocation -and $env:TF_DATA_DIR -ceq $beforeTerraform) 'guided local paths do not alter cwd or Terraform environment'

        $activationBeforeOptions = (Get-Content -LiteralPath $paths.ActivationLog).Count
        $fileOptions = & $guidedScript -ListOptions -ConnectionPath 'terraform.json' -OutputPath 'guided connection file.json'
        $ownerOptions = & $guidedScript -ListOptions -OutputPath 'missing parent\never.json' -HelperPath 'missing.cmd'
        Assert ($fileOptions.Scope -eq 'ConnectionFile' -and $fileOptions.Deployments[1].behavesAs -ceq 'claude-sonnet-4-6' -and
            $ownerOptions.Scope -eq 'Owner' -and 'DeploymentName' -in $ownerOptions.RequiredInputs) 'local options do not require a writable output or available helper'
        Assert ((Get-Content -LiteralPath $paths.ActivationLog).Count -eq $activationBeforeOptions) 'ListOptions does not preflight or activate Desktop'

        AssertThrows { & $guidedScript @guidedArgs -TenantId $tenant -AnthropicBaseUrl $baseUrl -DeploymentName 'another' } `
            'guided path preflights existing output' 'already exists'
        AssertThrows { & $guidedScript -NonInteractive @connectionArgs -OutputPath $paths.InvalidProfile } `
            'noninteractive mode does not prompt for missing aliases' '-DeploymentName'
        $headless = & {
            $ErrorActionPreference = 'Continue'
            $messages = '' | & $env:FOUNDRY_PROFILE_TEST_HOST -NoProfile -File $guidedScript `
                -TenantId $tenant -AnthropicBaseUrl $baseUrl -OutputPath $paths.InvalidProfile 2>&1
            [pscustomobject]@{ Exit = $LASTEXITCODE; Message = $messages -join ' ' }
        }
        Assert ($headless.Exit -ne 0 -and $headless.Message -like '*Missing -DeploymentName*') 'missing aliases fail without a terminal and without the switch'

        $endpointResult = & $guidedScript -NonInteractive @connectionArgs -DeploymentName 'owner-alias' `
            -OutputPath $paths.GuidedEndpoint 6>$null
        $endpointProfile = Get-Content -LiteralPath $endpointResult.ProfilePath -Raw | ConvertFrom-Json
        Assert ($endpointProfile.inferenceGatewayBaseUrl -ceq $baseUrl -and
            $endpointResult.DeploymentAliases -is [array] -and
            $endpointResult.DeploymentAliases.Count -eq 1 -and
            $endpointResult.DesktopProfileId -ceq 'desktop-profile-id') 'exact endpoint and single alias preserve the guided result shape'
        AssertThrows { & $guidedScript -ConnectionPath 'terraform.json' -TenantId $tenant } `
            'connection file cannot be combined with owner values' 'exclusive'
        AssertThrows { & $guidedScript -Discover -AnthropicBaseUrl $baseUrl } 'discovery cannot take an endpoint' 'not both'
        AssertThrows { & $guidedScript -AnthropicBaseUrl $baseUrl -CustomSubdomain 'example' } 'specify one direct endpoint form' 'not both'
        Assert (-not (Test-Path -LiteralPath $paths.CliLog)) 'owner and connection-file paths make no CLI calls'

        $discoveryArgs = @{
            NonInteractive    = $true
            Discover          = $true
            TenantId          = $tenant
            SubscriptionId    = $subscription
            ResourceGroupName = 'example-rg'
            AccountName       = 'example-account'
        }
        AssertThrows { & $guidedScript @discoveryArgs -DeploymentName 'Team-Sonnet' -OutputPath $paths.GuidedProfile } `
            'discovery preflights output collision before cloud reads' 'already exists'
        AssertThrows { & $guidedScript @discoveryArgs -DeploymentName 'Team-Sonnet' -OutputPath $paths.InvalidProfile -AdditionalEgressAllowedHost '*.example.com' } `
            'discovery preflights egress preferences before cloud reads' 'Invalid named egress host'
        AssertThrows { & $guidedScript @discoveryArgs -DeploymentName 'Team-Sonnet' -OutputPath 'missing parent\never.json' } `
            'discovery requires an existing parent directory before cloud reads' 'directory does not exist'
        Assert (-not (Test-Path -LiteralPath $paths.CliLog)) 'invalid profile settings prevent CLI reads'

        $accountOptions = & $guidedScript -Discover -ListOptions -TenantId $tenant -SubscriptionId $subscription
        Assert ($accountOptions.Scope -eq 'Accounts' -and @($accountOptions.Accounts).Count -eq 1 -and
            $accountOptions.Accounts[0].AccountId -eq $accountId) 'subscription picker exposes only AIServices accounts'
        Clear-Content -LiteralPath $paths.CliLog

        $env:FOUNDRY_PROFILE_TEST_SCENARIO = 'deny-accounts'
        $options = & $guidedScript @discoveryArgs -ListOptions -OutputPath $paths.GuidedProfile
        $log = Get-Content -LiteralPath $paths.CliLog -Raw
        Assert ($options.Scope -eq 'Deployments' -and ($options.Deployments.Name -join ',') -ceq 'Team-Sonnet,claude-haiku-4-5' -and
            $options.Deployments[0].Model -ceq 'claude-sonnet-4-6' -and $log.Contains('&cursor=two') -and
            -not $log.Contains("/subscriptions/$subscription/providers/")) 'known-account discovery skips account listing and returns only eligible aliases across pages'
        Assert (-not (Test-Path -LiteralPath $paths.GuidedDiscovery) -and
            -not (Test-Path -LiteralPath $paths.InvalidProfile)) 'ListOptions does not create profiles'

        $discoveryResult = & $guidedScript -Discover -NonInteractive -TenantId $tenant -ExistingProjectId $projectId `
            -DeploymentName 'claude-haiku-4-5', 'team-sonnet' -OutputPath $paths.GuidedDiscovery 6>$null
        $discoveryProfile = Get-Content -LiteralPath $discoveryResult.ProfilePath -Raw | ConvertFrom-Json
        Assert ($discoveryProfile.inferenceGatewayBaseUrl -ceq 'https://actual-endpoint.services.ai.azure.com/anthropic' -and
            ($discoveryResult.DeploymentAliases -join ',') -ceq 'claude-haiku-4-5,Team-Sonnet' -and
            -not $discoveryProfile.inferenceModels[0].PSObject.Properties['behavesAs'] -and
            $discoveryProfile.inferenceModels[1].behavesAs -ceq 'claude-sonnet-4-6') 'full project ID resolves the account, preserves order and canonical aliases, and adds only necessary full model hints'

        AssertThrows { & $guidedScript @discoveryArgs -DeploymentName 'pending' -OutputPath $paths.InvalidProfile } `
            'a supplied unready alias is rejected' 'is not a successfully provisioned'
        AssertThrows { & $guidedScript -Discover -ListOptions -TenantId $tenant -SubscriptionId $subscription } `
            'denied account listing gives owner-provided alternative' 'omit -Discover'
        AssertThrows { & $guidedScript -Discover -ListOptions -TenantId $tenant -ExistingProjectId $projectId -AccountName 'other-account' } `
            'conflicting project and account are rejected' 'conflicts'
        foreach ($failure in @(
            @{ Scenario = 'disabled'; Detail = 'enabled subscription' }
            @{ Scenario = 'wrong-tenant'; Detail = 'enabled subscription' }
            @{ Scenario = 'wrong-account'; Detail = 'selected AIServices account' }
            @{ Scenario = 'deny-deployments'; Detail = 'AuthorizationFailed' }
            @{ Scenario = 'empty'; Detail = 'No successfully provisioned' }
            @{ Scenario = 'ambiguous'; Detail = 'ambiguous alias' }
            @{ Scenario = 'invalid-model'; Detail = 'no usable full Claude model ID' }
        )) {
            $env:FOUNDRY_PROFILE_TEST_SCENARIO = $failure.Scenario
            AssertThrows { & $guidedScript @discoveryArgs -DeploymentName 'Team-Sonnet' -OutputPath $paths.InvalidProfile } `
                "guided discovery fails closed for $($failure.Scenario)" $failure.Detail
        }
        $env:FOUNDRY_PROFILE_TEST_SCENARIO = 'wrong-project'
        AssertThrows { & $guidedScript @discoveryArgs -ExistingProjectName 'example-project' -ListOptions } `
            'project lookup checks the returned ID' 'selected project ID'
        Assert (-not (Test-Path -LiteralPath $paths.InvalidProfile)) 'failed discovery does not write output'
    } finally {
        Pop-Location
    }

    Write-Output 'Foundry profile local checks passed.'
} finally {
    $env:PATH = $savedPath
    $env:FOUNDRY_PROFILE_TEST_HOST = $savedHost
    $env:FOUNDRY_PROFILE_TEST_SCENARIO = $savedScenario
    $env:FOUNDRY_PROFILE_TEST_ACTIVATION_LOG = $savedActivationLog
    $env:FOUNDRY_PROFILE_TEST_ACTIVATION_SCENARIO = $savedActivationScenario
    foreach ($path in $paths.Values) {
        if (Test-Path -LiteralPath $path) {
            $item = Get-Item -LiteralPath $path -Force
            if ($item.PSIsContainer) {
                Remove-Item -LiteralPath $path -Recurse -Force
            } else {
                Remove-Item -LiteralPath $path -Force
            }
        }
    }
    Remove-Item -LiteralPath $testDirectory -Force
}
