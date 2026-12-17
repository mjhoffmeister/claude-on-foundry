$ErrorActionPreference = 'Stop'

$root = Split-Path $PSScriptRoot -Parent
$connectionScript = Join-Path $root 'scripts\Get-FoundryConnection.ps1'
$generator = Join-Path $root 'claude-desktop\New-FoundryGatewayProfile.ps1'
$credentialCheck = Join-Path $root 'claude-desktop\Test-FoundryCredential.ps1'
$messagesScript = Join-Path $root 'scripts\Test-FoundryMessages.ps1'
. (Join-Path $root 'scripts\FoundryConnection.Common.ps1')

function Assert($Condition, [string]$Message) {
    if (-not $Condition) {
        throw "FAILED: $Message"
    }
}

function AssertThrows([scriptblock]$Action, [string]$Message) {
    $failed = $false
    try {
        & $Action | Out-Null
    } catch {
        $failed = $true
    }
    Assert $failed $Message
}

$tenant = '00000000-0000-0000-0000-000000000001'
$baseUrl = 'https://example.services.ai.azure.com/anthropic'
$projectId = "/subscriptions/00000000-0000-0000-0000-000000000002/resourceGroups/example-rg/providers/Microsoft.CognitiveServices/accounts/example-account/projects/example-project"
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
}

try {
    # Serialize a real helper path containing spaces, without calling the helper.
    $shippedHelper = Join-Path $root 'claude-desktop\Get-FoundryBearerGatewayCredential.cmd'
    Copy-Item -LiteralPath $shippedHelper -Destination $paths.Helper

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

    Write-Output 'Foundry profile local checks passed.'
} finally {
    foreach ($path in $paths.Values) {
        if (Test-Path -LiteralPath $path) {
            Remove-Item -LiteralPath $path -Force
        }
    }
    Remove-Item -LiteralPath $testDirectory -Force
}
