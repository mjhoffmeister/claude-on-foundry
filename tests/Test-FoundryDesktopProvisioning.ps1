#requires -Version 7.0
$ErrorActionPreference = 'Stop'
if (-not $IsWindows) { throw 'Run the fresh provisioning suite in PowerShell 7 on Windows.' }

function Assert-Test($Condition, [string]$Message) {
    if (-not $Condition) { throw "$($trial.Name): $Message" }
}

function New-TestChange($Label, $Name, $Type, $Body, $Index = 0) {
    $after = @{
        name = $Name; type = $Type; body = $Body; create_headers = @{ 'If-None-Match' = '*' }
    }
    if ($Label -ne 'deployment') { $after.location = 'eastus2' }
    if ($Label -in @('account', 'project')) { $after.identity = @(@{ type = 'SystemAssigned' }) }
    if ($Label -eq 'resource_group') { $after.parent_id = "/subscriptions/$subscription" }
    @{
        address = "azapi_resource.$Label[$Index]"; type = 'azapi_resource'; mode = 'managed'; name = $Label
        index = if ($Label -eq 'deployment') { $Name } else { 0 }
        provider_name = 'registry.terraform.io/azure/azapi'
        change = @{ actions = @('create'); after = $after; after_unknown = @{ parent_id = $Label -ne 'resource_group' } }
    }
}

function New-TestPlan {
    $v = $trial.Values
    $variables = @{}
    $template = Get-Content -LiteralPath '.\infra\main.tfvars.json' -Raw | ConvertFrom-Json
    foreach ($field in $template.PSObject.Properties) {
        if ($field.Value -notmatch '^\$\{([A-Z_0-9]+)(?:=(.*))?\}$') { throw 'Unexpected tfvars template.' }
        $value = if ($v.ContainsKey($Matches[1])) { $v[$Matches[1]] } else { $Matches[2] }
        $variables[$field.Name] = @{ value = $value }
    }
    $variables.accept_terms.value = [bool]::Parse($v.FOUNDRY_ACCEPT_TERMS)
    $accountBody = @{
        kind = 'AIServices'; sku = @{ name = $v.FOUNDRY_ACCOUNT_SKU }
        properties = @{
            customSubDomainName = $v.FOUNDRY_ACCOUNT_NAME; allowProjectManagement = $true
            disableLocalAuth = $true; publicNetworkAccess = $v.FOUNDRY_PUBLIC_NETWORK_ACCESS
        }
    }
    $changes = @(
        New-TestChange resource_group $v.AZURE_RESOURCE_GROUP 'Microsoft.Resources/resourceGroups@2022-09-01' $null
        New-TestChange account $v.FOUNDRY_ACCOUNT_NAME 'Microsoft.CognitiveServices/accounts@2025-06-01' $accountBody
        New-TestChange project $v.FOUNDRY_PROJECT_NAME 'Microsoft.CognitiveServices/accounts/projects@2025-06-01' @{ properties = @{} }
        foreach ($entry in $trial.Map.PSObject.Properties) {
            $d = $entry.Value
            $body = @{
                sku = @{ name = $d.sku; capacity = $d.capacity }
                properties = @{
                    model = @{ format = 'Anthropic'; name = $d.model; version = $d.version }
                    versionUpgradeOption = $d.upgrade_policy
                    modelProviderData = @{
                        organizationName = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($v.CLAUDE_ORGANIZATION_NAME_B64))
                        countryCode = $v.CLAUDE_COUNTRY_CODE; industry = $v.CLAUDE_INDUSTRY
                    }
                }
            }
            New-TestChange deployment $entry.Name 'Microsoft.CognitiveServices/accounts/deployments@2025-10-01-preview' $body ('"' + $entry.Name + '"')
        }
    )
    $refs = @{ account = 'azapi_resource.resource_group[0].id'; project = 'azapi_resource.account[0].id'; deployment = 'local.account_id' }
    $resources = foreach ($label in @('resource_group', 'account', 'project', 'deployment')) {
        @{
            address = "azapi_resource.$label"; provider_config_key = 'azapi'
            expressions = @{ parent_id = @{ references = @($refs[$label]) } }
        }
    }
    $provider = @{
        full_name = 'registry.terraform.io/azure/azapi'
        expressions = @{
            subscription_id = @{ references = @('var.subscription_id') }
            tenant_id = @{ references = @('var.tenant_id') }
            skip_provider_registration = @{ constant_value = $true }
        }
    }
    $p = @{
        format_version = '1.2'; applyable = $true; complete = $true; errored = $false; timestamp = [datetime]::UtcNow
        variables = $variables; resource_changes = $changes
        configuration = @{ provider_config = @{ azapi = $provider }; root_module = @{ resources = $resources } }
        test_private = 'private-plan-marker'
    }
    if ($trial.ChangePlan) { & $trial.ChangePlan $p }
    $p | ConvertTo-Json -Depth 25 -Compress
}

function Read-Host {
    param([string]$Prompt, [switch]$AsSecureString)
    $trial.Prompts.Add($Prompt)
    if ($Prompt -like '*this exact saved plan*') {
        if ($trial.Name -eq 'changed') { Add-Content -LiteralPath $trial.Plan -Value 'changed' }
        if ($trial.Name -eq 'race') { Set-Content -LiteralPath $trial.Output -Value 'existing' }
    }
    if ($trial.Answers.Count -eq 0) { throw "Unexpected prompt: $Prompt" }
    $answer = $trial.Answers.Dequeue()
    if ($AsSecureString) { return ConvertTo-SecureString $answer -AsPlainText -Force }
    $answer
}

function az {
    $global:LASTEXITCODE = 0
    $operation = $args -join ' '
    $trial.AzCalls++
    if ($operation -like 'account show *') {
        Assert-Test ($operation -like "*--subscription $subscription *") 'Wrong CLI subscription.'
        $id = if ($trial.Name -eq 'wrong-context') { $tenant } else { $subscription }
        return @{ id = $id; tenantId = $tenant; state = 'Enabled' } | ConvertTo-Json
    }
    Assert-Test ($operation -like "rest *--subscription $subscription*") 'Unexpected management call.'
    if ($operation -like '*checkDomainAvailability?*') { return '{"isSubdomainAvailable":true}' }
    Assert-Test ($operation -like 'rest --method get *') 'Not a read-only management query.'
    if ($operation -match '/models\?') {
        $trial.CatalogReads++
        $capacityRule = @{ maximum = 50; minimum = 2; step = 2 }
        if ($trial.Name -like 'manual*') { $capacityRule.Remove('step') }
        $sku = @{ name = 'GlobalStandard'; usageName = 'pool'; capacity = $capacityRule }
        $model = @{ format = 'Anthropic'; name = 'claude-sonnet-4-5'; version = '1'; skus = @($sku); isDefaultVersion = $true }
        return @{ value = @(@{ kind = 'AIServices'; skuName = 'S0'; model = $model }) } | ConvertTo-Json -Depth 10
    }
    if ($operation -match '/usages\?') { return '{"value":[{"name":{"value":"pool"},"unit":"Count","limit":30,"currentValue":0}]}' }
    if ($operation -match '/(resourcegroups|accounts)\?') { return '{"value":[]}' }
    if ($operation -match '/providers/Microsoft.CognitiveServices\?') {
        if ($trial.Name -eq 'registration') { return '{"registrationState":"NotRegistered"}' }
        return '{"registrationState":"Registered"}'
    }
    throw 'Unexpected fake az operation.'
}

function azd {
    $global:LASTEXITCODE = 0
    $trial.AzdCalls++
    Assert-Test ($PWD.Path -eq $starter) 'azd did not run at the starter root.'
    if ($args[0] -eq 'auth' -and $args[1] -eq 'status') {
        if ($trial.Name -eq 'unauthenticated') { return '{"status":"unauthenticated"}' }
        return '{"status":"authenticated"}'
    }
    if ($args[0] -eq 'env' -and $args[1] -eq 'new') {
        Assert-Test (($args -join ' ') -eq "env new $($trial.Name) --subscription $subscription --location eastus2 --no-prompt") 'Incorrect env new target.'
        $trial.Created++
        $trial.Values.AZURE_ENV_NAME = $trial.Name
        New-Item -ItemType Directory -Path $trial.Infra | Out-Null
        if ($trial.Name -eq 'stale') { Set-Content -LiteralPath $trial.Plan -Value 'old' }
        if ($trial.Name -eq 'foreign-state') { Set-Content -LiteralPath $trial.State -Value 'foreign' }
        return 'private-command-marker'
    }
    if ($args[0] -eq 'env' -and $args[1] -eq 'set') {
        Assert-Test ($args[4] -eq '-e' -and $args[5] -eq $trial.Name) 'Unscoped environment setting.'
        if ($trial.Name -eq 'set-failure' -and $args[2] -eq 'CLAUDE_ORGANIZATION_NAME_B64') {
            $global:LASTEXITCODE = 4
            return 'private-command-marker'
        }
        $trial.Values[$args[2]] = $args[3]
        return
    }
    if ($args[0] -eq 'env' -and $args[1] -eq 'get-values') {
        Assert-Test ($args[3] -eq $trial.Name) 'Readiness queried another environment.'
        if ($trial.Name -eq 'wrong-environment') { $trial.Values.AZURE_TENANT_ID = $subscription }
        return $trial.Values | ConvertTo-Json -Compress
    }
    Assert-Test (($args -join ' ') -eq "provision --preview --no-prompt -e $($trial.Name)") 'Anything except a targeted preview is forbidden.'
    $trial.Previews++
    Assert-Test ($env:TF_DATA_DIR -eq "$($trial.Infra)\.terraform") 'Wrong data directory during preview.'
    $trial.Map = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($trial.Values.FOUNDRY_DEPLOYMENTS_B64)) | ConvertFrom-Json
    New-Item -ItemType Directory -Path $env:TF_DATA_DIR | Out-Null
    if ($trial.Name -ne 'missing') { Set-Content -LiteralPath $trial.Plan -Value 'preview' }
    if ($trial.Name -eq 'preview-failure') { $global:LASTEXITCODE = 9 }
    'private-command-marker'
}

function terraform {
    $global:LASTEXITCODE = 0
    $trial.TfCalls++
    Assert-Test ($PWD.Path -eq $starter) 'Terraform did not run at the starter root.'
    if ($args[0] -eq 'version') {
        if ($trial.Name -eq 'old-version') { return '{"terraform_version":"1.8.9"}' }
        return '{"terraform_version":"1.11.4"}'
    }
    Assert-Test ($env:TF_DATA_DIR -eq "$($trial.Infra)\.terraform" -and $args[0] -eq '-chdir=infra') 'Terraform not isolated.'
    switch ($args[1]) {
        'show' {
            Assert-Test ($args.Count -eq 4 -and $args[2] -eq '-json' -and $args[3] -eq $trial.Plan) 'Did not show only the new saved plan.'
            $trial.Shows++
            if ($trial.Name -eq 'show-failure') { $global:LASTEXITCODE = 5; return 'private-plan-marker' }
            return New-TestPlan
        }
        'apply' {
            $trial.Applies++
            Assert-Test ($args.Count -eq 5 -and $args[2] -eq "-state=$($trial.State)" -and $args[3] -eq '-input=false' -and
                $args[4] -eq $trial.Plan -and $trial.Shows -eq 1 -and $trial.Previews -eq 1) 'Not the exact reviewed saved-plan apply.'
            Set-Content -LiteralPath $trial.State -Value 'private-state-marker'
            if ($trial.Name -eq 'apply-failure') { $global:LASTEXITCODE = 6 }
            return 'private-command-marker'
        }
        'output' {
            $trial.Outputs++
            Assert-Test ($args.Count -eq 5 -and $args[2] -eq "-state=$($trial.State)" -and $args[3] -eq '-json' -and
                $args[4] -eq 'foundry_connection') 'Only read the named connection in this state.'
            if ($trial.Name -eq 'output-failure') { $global:LASTEXITCODE = 7; return 'private-state-marker' }
            $v = $trial.Values
            $url = "https://$($v.FOUNDRY_ACCOUNT_NAME).services.ai.azure.com/anthropic"
            $accountId = "/subscriptions/$subscription/resourceGroups/$($v.AZURE_RESOURCE_GROUP)/providers/Microsoft.CognitiveServices/accounts/$($v.FOUNDRY_ACCOUNT_NAME)"
            $aliases = foreach ($entry in $trial.Map.PSObject.Properties) {
                $alias = @{ name = $entry.Name }
                if ($entry.Name -cne $entry.Value.model) { $alias.behavesAs = $entry.Value.model }
                $alias
            }
            $connection = @{
                tenantId = $tenant; anthropicBaseUrl = $url; deployments = @($aliases)
                project = @{ id = "$accountId/projects/$($v.FOUNDRY_PROJECT_NAME)"; name = $v.FOUNDRY_PROJECT_NAME }
            }
            switch ($trial.Name) {
                'output-tenant' { $connection.tenantId = $subscription }
                'output-endpoint' { $connection.anthropicBaseUrl = 'https://another.services.ai.azure.com/anthropic' }
                'output-project' { $connection.project.id = "$accountId-other/projects/$($v.FOUNDRY_PROJECT_NAME)" }
                'output-alias' { $connection.deployments[0].name = 'TEAM' }
                'output-model' { $connection.deployments[0].behavesAs = 'claude-haiku-4-5' }
            }
            return $connection | ConvertTo-Json -Depth 6
        }
        default { throw 'Unexpected Terraform command.' }
    }
}

function Invoke-Trial {
    param(
        [string]$Name, [string]$ErrorPattern, [string[]]$Answers = @('YES', 'YES', 'YES'),
        [scriptblock]$ChangePlan, [int]$Applies = 0, [switch]$Automatic, [switch]$Query, [switch]$ExportOnly
    )
    $infra = Join-Path $starter ".azure\$Name\infra"
    $trial = @{
        Name = $Name; Values = @{}; Infra = $infra; Plan = "$infra\main.tfplan"; State = "$infra\terraform.tfstate"
        Output = "$caller\$Name.json"; Answers = [Collections.Generic.Queue[string]]::new($Answers)
        Prompts = [Collections.Generic.List[string]]::new(); ChangePlan = $ChangePlan
        AzCalls = 0; AzdCalls = 0; TfCalls = 0; CatalogReads = 0; Created = 0; Previews = 0; Shows = 0; Applies = 0; Outputs = 0
    }
    $options = @{
        SubscriptionId = $subscription; TenantId = $tenant; EnvironmentName = $Name; Location = 'eastus2'
        OrganizationName = 'private-organization-marker'; CountryCode = 'US'; Industry = 'technology'
        OutputPath = ".\$Name.json"; HelperPath = '.\local helper.cmd'; HelperTtlSec = 110
        PublicNetworkAccess = 'Disabled'; WebResearchEgress = $true; ListOptions = $Query; ProfileName = "Profile-$Name"
    }
    if ($ExportOnly) { $options.ExportOnly = $true }
    if ($Name -eq 'multiple') {
        $options.DeploymentSpecPath = '.\model map.json'
        $options.AccountSku = 'S0'
    } elseif (-not $Automatic) {
        $options += @{
            AccountSku = 'S0'; DeploymentName = 'team'; Model = 'claude-sonnet-4-5'; ModelVersion = '1'
            DeploymentSku = 'GlobalStandard'; Capacity = 4; UpgradePolicy = 'NoAutoUpgrade'
        }
    }
    switch ($Name) {
        'used' { New-Item -ItemType Directory -Path $infra | Out-Null }
        'collision' { Set-Content -LiteralPath $trial.Output -Value 'existing' }
        'bad-industry' { $options.Industry = 'Technology' }
        'bad-country' { $options.CountryCode = 'us' }
        'manual' { foreach ($key in @('OrganizationName', 'Industry', 'CountryCode')) { $options.Remove($key) } }
        'missing-query' { $options.Remove('TenantId') }
        'ambient-args' { $priorArgs = $env:TF_CLI_ARGS_apply; $env:TF_CLI_ARGS_apply = '-state=elsewhere' }
    }
    $env:FOUNDRY_DESKTOP_PROVISION_TEST_ACTIVATION_SCENARIO = switch ($Name) {
        'activation-target' { 'target-failure' }
        'activation-assert' { 'assert-failure' }
        'activation-install' { 'install-failure' }
        default { 'normal' }
    }
    if (Test-Path -LiteralPath $activationLog) { Remove-Item -LiteralPath $activationLog -Force }
    $activationBefore = 0
    $failure = $null
    $messages = @()
    $actual = $null
    try {
        $actual = @(& $scriptPath @options -InformationVariable messages 6>$null)
    } catch { $failure = $_ }
    finally { if ($Name -eq 'ambient-args') { $env:TF_CLI_ARGS_apply = $priorArgs } }
    $text = "$($messages -join ' ') $($failure.Exception.Message)"
    Assert-Test ($text -notmatch 'private-(plan|organization|state|command)-marker|cHJpdmF0ZS1vcmdhbml6YXRpb24') 'Private data in terminal output.'
    Assert-Test ($PWD.Path -eq $caller -and $env:TF_DATA_DIR -eq $priorData) 'Caller location or TF_DATA_DIR leaked.'
    Assert-Test ($trial.Applies -eq $Applies) "Unexpected number of applies ($($trial.Applies)). $($failure.Exception.Message)"
    $activationLines = @()
    if (Test-Path -LiteralPath $activationLog) { $activationLines = @(Get-Content -LiteralPath $activationLog) }
    if ($ErrorPattern) {
        Assert-Test ($failure -and $failure.Exception.Message -like "*$ErrorPattern*") "Expected '$ErrorPattern', got '$($failure.Exception.Message)'."
        if ($Name -notin @('collision', 'race', 'activation-install')) { Assert-Test (-not (Test-Path -LiteralPath $trial.Output)) 'Failed setup wrote a profile.' }
        if ($Name -eq 'activation-install') { Assert-Test (Test-Path -LiteralPath $trial.Output) 'Activation failure should preserve the generated profile.' }
        if ($Applies) { Assert-Test (Test-Path -LiteralPath $trial.State) 'Failure discarded state.' }
    } else {
        if ($failure) { throw $failure }
        Assert-Test ($actual.Count -eq 1) 'Unexpected output on the result stream.'
        if ($Query) {
            Assert-Test ($actual[0].Selection.deployments.'claude-sonnet-4-5'.capacity -eq 2) 'Query did not suggest the minimum.'
            Assert-Test ($activationLines.Count -eq 0) 'ListOptions queried Desktop activation unexpectedly.'
        } else {
            Assert-Test ($actual[0].ProfilePath -eq $trial.Output -and $trial.Outputs -eq 1) 'Missing absolute profile or named Terraform output.'
            Assert-Test ($trial.Answers.Count -eq 0) 'Expected human decisions were skipped.'
            Assert-Test ($trial.Prompts -like '*reviewed the offer*') 'Missing Marketplace decision.'
            Assert-Test ($trial.Prompts -like '*independently verified*marketplace*') 'Missing independent Marketplace verification.'
            Assert-Test ($trial.Prompts[-1] -like '*exact saved plan*') 'Missing final saved-plan decision.'
            $profile = Get-Content -LiteralPath $trial.Output -Raw | ConvertFrom-Json
            Assert-Test ($profile.inferenceGatewayBaseUrl -eq "https://$($trial.Values.FOUNDRY_ACCOUNT_NAME).services.ai.azure.com/anthropic" -and
                $profile.inferenceGatewayAuthScheme -eq 'bearer' -and $profile.inferenceCredentialHelper -eq "$caller\local helper.cmd" -and
                $profile.inferenceCredentialHelperArgs[1] -eq $tenant -and $profile.inferenceCredentialHelperTtlSec -eq 110 -and
                $profile.coworkEgressAllowedHosts -contains 'github.com') 'Invalid generated Gateway profile.'
            Assert-Test (($actual[0].DeploymentAliases -join ',') -ceq ($profile.inferenceModels.name -join ',')) 'Profile aliases differ from result.'
            if ($ExportOnly) {
                Assert-Test (-not $actual[0].PSObject.Properties['DesktopProfileId']) 'Export-only result unexpectedly includes Desktop activation fields.'
                Assert-Test ($activationLines.Count -eq $activationBefore) 'Export-only run unexpectedly touched Desktop activation.'
            } else {
                Assert-Test ($actual[0].DesktopProfileName -eq "Profile-$Name" -and
                    $actual[0].DesktopProfileId -eq 'desktop-profile-id' -and
                    $actual[0].DesktopLaunched) 'Desktop activation result fields are missing.'
                $targetCount = @($activationLines | Where-Object { $_ -eq "target:Profile-$Name" }).Count
                $assertCount = @($activationLines | Where-Object { $_ -like 'assert:*' }).Count
                $installLines = @($activationLines | Where-Object { $_ -like "install:*:Profile-${Name}:*" })
                $installHasHelper = @($installLines | Where-Object { $_ -like '*\local helper.cmd' }).Count -eq 1
                Assert-Test ($targetCount -eq 1 -and $assertCount -eq 1 -and $installLines.Count -eq 1 -and $installHasHelper) 'Desktop activation did not use the preflight target and trusted helper as expected.'
            }
            Assert-Test ($trial.Values.FOUNDRY_MODE -ceq 'new' -and $trial.Values.FOUNDRY_PUBLIC_NETWORK_ACCESS -ceq 'Disabled' -and
                $trial.Values.CLAUDE_COUNTRY_CODE -ceq 'US' -and $trial.Values.CLAUDE_INDUSTRY -ceq 'technology') 'Incorrect environment values.'
            Assert-Test ($text -match 'CREATE azapi_resource\.deployment' -and $text -match 'public network access Disabled') 'Missing plan review.'
        }
    }
    if ($Query) {
        Assert-Test (-not $trial.Prompts.Count -and -not $trial.TfCalls -and -not $trial.AzdCalls -and
            -not (Test-Path -LiteralPath "$starter\.azure") -and -not (Test-Path -LiteralPath $trial.Output)) 'Query mutated local state or required a terminal.'
    }
    switch ($Name) {
        'activation-target' { Assert-Test (-not $trial.AzCalls -and -not $trial.AzdCalls -and -not $trial.TfCalls) 'Desktop preflight ran after Azure calls.' }
        'activation-assert' { Assert-Test (-not $trial.Created -and -not $trial.Previews) 'Desktop profile validation happened after Azure writes.' }
        'terms-no' { Assert-Test (-not $trial.Created) 'Terms declined after environment creation.' }
        'unknown-no' { Assert-Test (-not $trial.Previews) 'Preview ran with unresolved checks.' }
        'final-no' { Assert-Test ($trial.Shows -eq 1 -and (Test-Path -LiteralPath $trial.Plan)) 'Decline discarded preview.' }
        'stale' { Assert-Test (-not $trial.Previews -and -not $trial.Shows) 'Stale plan was inspected or replaced.' }
        'apply-failure' { Assert-Test (-not $trial.Outputs) 'Read output after failed apply.' }
        'race' { Assert-Test ((Get-Content -LiteralPath $trial.Output) -ceq 'existing') 'Overwrote a colliding profile.' }
        'multiple' { Assert-Test ($profile.inferenceModels.Count -eq 2 -and ($profile.inferenceModels | Where-Object name -CEQ 'team').behavesAs -ceq 'claude-sonnet-4-5') 'Alias hint or second deployment missing.' }
        'manual' { Assert-Test ($trial.Map.custom.capacity -eq 6 -and $trial.CatalogReads -eq 3 -and
            ($trial.Prompts -like '*independently verified*capacity/custom*')) 'Incomplete evidence did not trigger explicit selection and verification.' }
        'edit' { Assert-Test ($trial.Map.edited.capacity -eq 8 -and $trial.CatalogReads -eq 3) 'Edit was not revalidated or applied.' }
    }
}

$subscription = '00000000-0000-0000-0000-000000000001'
$tenant = '00000000-0000-0000-0000-000000000002'
$previousPath = $env:PATH
$previousData = $env:TF_DATA_DIR
$previousExit = $global:LASTEXITCODE
$previousActivationLog = $env:FOUNDRY_DESKTOP_PROVISION_TEST_ACTIVATION_LOG
$previousActivationScenario = $env:FOUNDRY_DESKTOP_PROVISION_TEST_ACTIVATION_SCENARIO
$root = Join-Path ([IO.Path]::GetTempPath()) "Foundry fresh $([guid]::NewGuid())"
$caller = Join-Path $root 'calling directory'
$starter = Join-Path $root 'starter copy'
$scriptPath = Join-Path $starter 'scripts\New-FoundryDesktop.ps1'
$priorData = Join-Path $root 'other environment'
$activationScript = Join-Path $starter 'scripts\FoundryDesktop.Activation.ps1'
$activationLog = Join-Path $caller 'activation.log'
New-Item -ItemType Directory -Path $caller, $starter | Out-Null
Push-Location -LiteralPath $caller
try {
    foreach ($folder in @('scripts', 'claude-desktop', 'infra')) {
        New-Item -ItemType Directory -Path "$starter\$folder" | Out-Null
    }
    Copy-Item -Path "$PSScriptRoot\..\scripts\*Foundry*.ps1" -Destination "$starter\scripts"
    Copy-Item -LiteralPath "$PSScriptRoot\..\claude-desktop\New-FoundryGatewayProfile.ps1", `
        "$PSScriptRoot\..\claude-desktop\Get-FoundryBearerGatewayCredential.cmd" -Destination "$starter\claude-desktop"
    Copy-Item -Path "$PSScriptRoot\..\infra\*.tf", "$PSScriptRoot\..\infra\main.tfvars.json" -Destination "$starter\infra"
    foreach ($tool in @('az', 'azd', 'terraform', 'local helper')) {
        Set-Content -LiteralPath "$caller\$tool.cmd" -Value '@exit /b 99'
    }
    @'
$scenario = $env:FOUNDRY_DESKTOP_PROVISION_TEST_ACTIVATION_SCENARIO
$logPath = $env:FOUNDRY_DESKTOP_PROVISION_TEST_ACTIVATION_LOG

function Add-ActivationLogLine {
    param([string]$Line)
    Add-Content -LiteralPath $logPath -Value $Line
}

function Get-FoundryDesktopActivationTarget {
    param([string]$ProfileName)

    Add-ActivationLogLine "target:$ProfileName"
    if ($scenario -eq 'target-failure') { throw 'Desktop preflight failed: close Claude Desktop first.' }
    [pscustomobject]@{
        ProfileName = $ProfileName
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
    if ($scenario -eq 'install-failure') { throw 'Desktop profile installation failed.' }
    [pscustomobject]@{
        DesktopProfileId = 'desktop-profile-id'
        DesktopProfileName = $Target.ProfileName
        DesktopLaunched = $true
    }
}
'@ | Set-Content -LiteralPath $activationScript -Encoding ASCII
    $env:FOUNDRY_DESKTOP_PROVISION_TEST_ACTIVATION_LOG = $activationLog
    $env:FOUNDRY_DESKTOP_PROVISION_TEST_ACTIVATION_SCENARIO = 'normal'
    $env:PATH = "$caller;$previousPath"
    $env:TF_DATA_DIR = $priorData
    $entry = @{ model = 'claude-sonnet-4-5'; version = '1'; sku = 'GlobalStandard'; capacity = 2; upgrade_policy = 'NoAutoUpgrade' }
    @{ team = $entry; 'claude-sonnet-4-5' = $entry } | ConvertTo-Json | Set-Content -LiteralPath "$caller\model map.json"

    Invoke-Trial query -Automatic -Query
    Invoke-Trial missing-query 'requires -SubscriptionId and -TenantId' -Query
    if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) { Invoke-Trial redirected 'interactive terminal' }
    # Only the disposable copy substitutes a terminal; every prompt still consumes an explicit test answer.
    Add-Content -LiteralPath "$starter\scripts\FoundryDesktop.Prompts.ps1" -Value "`nfunction Assert-FoundryDesktopTerminal { }"
    Invoke-Trial used 'Environment already exists'
    Invoke-Trial collision 'output already exists'
    Invoke-Trial ambient-args 'argument, workspace and logging overrides'
    Invoke-Trial old-version 'Terraform >='
    Invoke-Trial activation-target 'desktop preflight'
    Invoke-Trial unauthenticated 'No authenticated'
    Invoke-Trial wrong-context 'CLI target'
    Invoke-Trial activation-assert 'desktop profile compatibility preflight'
    Invoke-Trial bad-industry 'industry'
    Invoke-Trial bad-country 'uppercase'
    Invoke-Trial terms-no 'Marketplace authorization' -Answers @('')
    Invoke-Trial unknown-no 'readiness' -Answers @('YES', 'no')
    Invoke-Trial manual-no 'readiness' -Answers @('YES', 'NO')
    Invoke-Trial manual-quota 'quota shortfall' -Automatic -Answers @('S0', 'custom', 'claude-sonnet-4-5', '1', 'GlobalStandard', '32', 'NoAutoUpgrade')
    Invoke-Trial registration 'Readiness failed'
    Invoke-Trial set-failure 'exit 4'
    Invoke-Trial wrong-environment 'azd environment verification'
    Invoke-Trial stale 'pre-existing plan'
    Invoke-Trial foreign-state 'Unexpected Terraform state'
    Invoke-Trial preview-failure 'exit 9'
    Invoke-Trial missing 'azd preview'
    Invoke-Trial show-failure 'exit 5'
    Invoke-Trial final-no 'saved plan approval' -Answers @('YES', 'YES', '')
    Invoke-Trial changed 'reviewed plan changed'
    $unexpected = @{
        update = { param($p) $p.resource_changes[0].change.actions = @('update') }
        replace = { param($p) $p.resource_changes[2].change.actions = @('delete', 'create') }
        extra = { param($p) $p.resource_changes += @{ address = 'azurerm_role_assignment.bad'; change = @{ actions = @('create') } } }
        duplicate = { param($p) $p.resource_changes += $p.resource_changes[3] }
        absent = { param($p) $p.resource_changes = $p.resource_changes[0..2] }
        alias = { param($p) $p.resource_changes[3].address = 'azapi_resource.deployment["TEAM"]' }
        index = { param($p) $p.resource_changes[3].index = 'TEAM' }
        wrongtype = { param($p) $p.resource_changes[2].change.after.type = 'Microsoft.Authorization/roleAssignments@2022-04-01' }
        name = { param($p) $p.resource_changes[1].change.after.name = 'other' }
        parent = { param($p) $p.resource_changes[0].change.after.parent_id = '/subscriptions/other' }
        reference = { param($p) $p.configuration.root_module.resources[2].expressions.parent_id.references = @('local.wrong') }
        network = { param($p) $p.resource_changes[1].change.after.body.properties.publicNetworkAccess = 'Enabled' }
        scope = { param($p) $p.variables.subscription_id.value = 'other' }
        provider = { param($p) $p.configuration.provider_config.azapi.expressions.tenant_id.references = @('var.other') }
        mode = { param($p) $p.variables.mode.value = 'reuse' }
        capacity = { param($p) $p.resource_changes[3].change.after.body.sku.capacity = 6 }
        version = { param($p) $p.resource_changes[3].change.after.body.properties.model.version = '2' }
        policy = { param($p) $p.resource_changes[3].change.after.body.properties.versionUpgradeOption = 'OnceCurrentVersionExpired' }
        attestation = { param($p) $p.resource_changes[3].change.after.body.properties.modelProviderData.countryCode = 'GB' }
        oldplan = { param($p) $p.timestamp = [datetime]::UtcNow.AddHours(-1) }
    }
    foreach ($case in $unexpected.Keys) { Invoke-Trial $case 'saved plan inspection' -ChangePlan $unexpected[$case] }
    Invoke-Trial apply-failure 'partially created' -Applies 1
    Invoke-Trial activation-install 'Set-FoundryDesktopProfile.ps1' -Applies 1
    foreach ($case in @('output-failure', 'output-project', 'output-endpoint', 'output-alias', 'output-model', 'output-tenant', 'race')) {
        Invoke-Trial $case 'recover-the-profile-without-redeploying' -Applies 1
    }
    Invoke-Trial approved -Applies 1
    Invoke-Trial approved-export-only -Applies 1 -ExportOnly
    Invoke-Trial multiple -Applies 1
    Invoke-Trial edit -Automatic -Applies 1 -Answers @('EDIT', '', '', 'edited', '', '', '', '8', '', 'YES', 'YES', 'YES')
    Invoke-Trial manual -Automatic -Applies 1 -Answers @('S0', 'custom', 'claude-sonnet-4-5', '1', 'GlobalStandard', '6', 'NoAutoUpgrade',
        'private-organization-marker', 'US', 'technology', 'YES', 'YES', 'YES', 'YES')
    Write-Output 'Fresh Desktop provisioning checks passed (fake CLIs only).'
} finally {
    Pop-Location
    $env:PATH = $previousPath
    $env:TF_DATA_DIR = $previousData
    $global:LASTEXITCODE = $previousExit
    $env:FOUNDRY_DESKTOP_PROVISION_TEST_ACTIVATION_LOG = $previousActivationLog
    $env:FOUNDRY_DESKTOP_PROVISION_TEST_ACTIVATION_SCENARIO = $previousActivationScenario
    Remove-Item -LiteralPath $root -Recurse -Force
}
