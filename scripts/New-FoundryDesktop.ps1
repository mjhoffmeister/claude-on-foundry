#requires -Version 7.0
[CmdletBinding(PositionalBinding = $false)]
param(
    [switch]$ListOptions,
    [string]$SubscriptionId,
    [string]$TenantId,
    [string]$EnvironmentName,
    [string]$Location,
    [string]$AccountSku,
    [string]$DeploymentSpecPath,
    [string]$DeploymentName,
    [string]$Model,
    [string]$ModelVersion,
    [string]$DeploymentSku,
    [ValidatePattern('^[1-9][0-9]*\z')][string]$Capacity,
    [string]$UpgradePolicy,
    [ValidateSet('Enabled', 'Disabled', IgnoreCase = $false)][string]$PublicNetworkAccess = 'Enabled',
    [switch]$ExportOnly,
    [ValidateNotNullOrEmpty()]
    [string]$ProfileName = 'Foundry Gateway',
    [string]$OrganizationName,
    [string]$CountryCode,
    [string]$Industry,
    [string]$OutputPath,
    [string]$HelperPath,
    [ValidateRange(1, 86369)][int]$HelperTtlSec = 300,
    [switch]$WebResearchEgress,
    [string[]]$AdditionalEgressAllowedHost = @()
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
. "$PSScriptRoot\FoundryDesktop.Selection.ps1"
. "$PSScriptRoot\FoundryConnection.Common.ps1"
. "$PSScriptRoot\FoundryDesktop.Profile.ps1"
. "$PSScriptRoot\FoundryDesktop.Plan.ps1"
. "$PSScriptRoot\FoundryDesktop.Prompts.ps1"

function Invoke-FoundryDesktopCli {
    param([string]$Command, [string[]]$Arguments, [switch]$Json)

    # Even an error from azd or Terraform can include attestation, variables, a plan or state.
    if ($Json) { $lines = & $Command @Arguments 2>$null }
    else { $null = & $Command @Arguments 2>$null }
    if ($LASTEXITCODE -ne 0) { throw "$Command failed (exit $LASTEXITCODE). Raw command output withheld." }
    if ($Json) {
        try { ConvertFrom-Json -InputObject ($lines -join "`n") -NoEnumerate }
        catch { throw "$Command did not return valid JSON." }
    }
}

function Assert-FoundryDesktopLocalPaths {
    param([string]$EnvironmentPath, [switch]$AfterApply)

    $infra = Join-Path $EnvironmentPath 'infra'
    foreach ($path in @((Split-Path $EnvironmentPath), $EnvironmentPath, $infra, "$infra\.terraform",
            "$infra\main.tfplan", "$infra\terraform.tfstate")) {
        if ((Test-Path -LiteralPath $path) -and ((Get-Item -LiteralPath $path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'The dedicated azd environment, plan, state and Terraform data must not be links.'
        }
    }
    if ((Test-Path -LiteralPath "$infra\.terraform\terraform.tfstate") -or (Test-Path -LiteralPath "$infra\.terraform\environment")) {
        throw 'Only the starter default local Terraform backend and workspace are supported.'
    }
    if (-not $AfterApply -and (Test-Path -LiteralPath "$infra\terraform.tfstate")) {
        throw 'Unexpected Terraform state in the new environment. Do not reuse or overwrite it.'
    }
}

function ConvertTo-FoundryDesktopSingleQuotedLiteral {
    param([string]$Value)

    "'" + $Value.Replace("'", "''") + "'"
}

$stage = 'input validation'
$applied = $false
$profile = $null
$activationTarget = $null
$previousDataDir = $env:TF_DATA_DIR
$pushed = $false
try {
    if ($ListOptions) {
        if (-not $SubscriptionId -or -not $TenantId) { throw '-ListOptions requires -SubscriptionId and -TenantId.' }
    } else {
        Assert-FoundryDesktopTerminal
        $SubscriptionId = Read-FoundryDesktopValue 'Subscription ID' $SubscriptionId
        $TenantId = Read-FoundryDesktopValue 'Tenant ID' $TenantId
    }
    foreach ($id in @($SubscriptionId, $TenantId)) {
        $parsed = [guid]::Empty
        if (-not [guid]::TryParseExact($id, 'D', [ref]$parsed) -or $parsed -eq [guid]::Empty) {
            throw 'SubscriptionId and TenantId must be non-empty GUIDs.'
        }
    }
    $selectionArgs = @{ SubscriptionId = $SubscriptionId; TenantId = $TenantId; Location = $Location; AccountSku = $AccountSku }
    $single = [ordered]@{}
    if ($Model) { $single.model = $Model }
    if ($ModelVersion) { $single.version = $ModelVersion }
    if ($DeploymentSku) { $single.sku = $DeploymentSku }
    if ($Capacity) { $single.capacity = [int]$Capacity }
    if ($UpgradePolicy) { $single.upgrade_policy = $UpgradePolicy }
    if ($DeploymentName -or $single.Count) {
        if ($DeploymentSpecPath) { throw 'Use either -DeploymentSpecPath or single-deployment parameters.' }
        if (-not $DeploymentName -and $ListOptions) { throw 'Supply -DeploymentName with single-deployment filters.' }
        $DeploymentName = Read-FoundryDesktopValue 'Deployment alias' $DeploymentName
        $selectionArgs.DeploymentSpec = [pscustomobject]@{ $DeploymentName = [pscustomobject]$single }
    } elseif ($DeploymentSpecPath) {
        $selectionArgs.DeploymentSpecPath = (Resolve-Path -LiteralPath $DeploymentSpecPath).ProviderPath
    }
    if ($ListOptions) {
        Get-FoundryDesktopSelection @selectionArgs
        return
    }

    $stage = 'local preflight'
    if (-not $IsWindows) { throw 'Fresh provisioning requires Windows and PowerShell 7.' }
    foreach ($tool in @('az', 'azd', 'terraform', 'pwsh', 'powershell.exe')) {
        Get-Command -Name $tool -CommandType Application -ErrorAction Stop | Out-Null
    }
    if (Get-ChildItem Env: | Where-Object { $_.Value -and $_.Name -match '^TF_(CLI_ARGS($|_)|WORKSPACE$|LOG($|_))' }) {
        throw 'Unset Terraform CLI argument, workspace and logging overrides before guided provisioning.'
    }
    $profileOptions = @{}
    foreach ($key in @('OutputPath', 'HelperPath', 'HelperTtlSec', 'WebResearchEgress', 'AdditionalEgressAllowedHost')) {
        if ($PSBoundParameters.ContainsKey($key)) { $profileOptions[$key] = $PSBoundParameters[$key] }
    }
    $profileArguments = Get-FoundryDesktopProfileArguments @profileOptions
    if (-not $ExportOnly) {
        $stage = 'desktop preflight (close Claude Desktop first)'
        $activationTarget = Get-FoundryDesktopActivationTargetForProfile -ProfileName $ProfileName
    }
    $EnvironmentName = Read-FoundryDesktopValue 'Unused azd environment name' $EnvironmentName
    if ($EnvironmentName -notmatch '^[a-zA-Z0-9][a-zA-Z0-9-]*\z') { throw 'EnvironmentName must start with a letter or digit and contain only letters, digits or hyphens.' }
    $root = Split-Path $PSScriptRoot
    $environmentPath = Join-Path $root ".azure\$EnvironmentName"
    $infraPath = Join-Path $environmentPath 'infra'
    $planPath = Join-Path $infraPath 'main.tfplan'
    $statePath = Join-Path $infraPath 'terraform.tfstate'
    $dataDir = Join-Path $infraPath '.terraform'
    if (Test-Path -LiteralPath $environmentPath) { throw 'Environment already exists. Do not reuse an environment for a fresh deployment.' }
    Assert-FoundryDesktopLocalPaths $environmentPath
    Push-Location -LiteralPath $root
    $pushed = $true
    $env:TF_DATA_DIR = $dataDir
    $version = Invoke-FoundryDesktopCli terraform @('version', '-json') -Json
    if ($version.terraform_version -notmatch '^1\.(\d+)\.\d+$' -or [int]$Matches[1] -lt 9) {
        throw 'Terraform >= 1.9.0 and < 2.0.0 is required.'
    }
    $stage = 'azd authentication (sign in separately using an approved method)'
    $auth = Invoke-FoundryDesktopCli azd @('auth', 'status', '--output', 'json', '--no-prompt') -Json
    if ($auth.status -cne 'authenticated') { throw 'No authenticated azd session.' }

    $stage = 'subscription, model and capacity selection'
    $result = Get-FoundryDesktopSelection @selectionArgs
    $result = Read-FoundryDesktopSelection $result $SubscriptionId $TenantId ($DeploymentName -or $DeploymentSpecPath)
    if (-not $result.Selection) { throw 'The requested selection could not be resolved. No environment was created.' }
    $selection = $result.Selection
    $target = New-FoundryDesktopTarget $selection $SubscriptionId $TenantId $EnvironmentName $PublicNetworkAccess
    if (-not $ExportOnly) {
        $stage = 'desktop profile compatibility preflight'
        Assert-FoundryDesktopActivationConnection -Connection $target.Connection
    }
    Write-Host "Tenant: $TenantId; subscription: $SubscriptionId; new environment: $EnvironmentName"
    Write-Host "Dedicated group: $($target.Group); account: $($target.Account); child project: $($target.Project)"
    Show-FoundryDesktopSelection $selection
    Write-Host "Public network access: $PublicNetworkAccess. Enabled exposes a public endpoint; Disabled requires your own approved private path."
    Write-Host 'Review SKU pricing, capacity units and routing: Global or Data Zone processing may leave the selected region. Usage can incur charges; quota is shared, not a spending cap or reservation.'
    Write-Host 'azd env new will select this environment as the local default. Keep its configuration, Terraform state and plan private; Base64 is not encryption.'
    foreach ($check in $result.Checks) {
        if ($check.status -eq 'unknown') { Write-Host "UNKNOWN: $($check.check): $($check.detail)" }
    }

    $stage = 'organization attestation'
    $OrganizationName = Read-FoundryDesktopValue 'Actual organization name' $OrganizationName -Private
    $CountryCode = Read-FoundryDesktopValue 'Actual uppercase two-letter country code' $CountryCode -Private
    $Industry = Read-FoundryDesktopValue 'Actual industry (technology, finance, healthcare, education, retail, manufacturing, government, media, other)' $Industry -Private
    if ([string]::IsNullOrWhiteSpace($OrganizationName) -or $CountryCode -cnotmatch '^[A-Z]{2}\z') {
        throw 'An actual organization name and uppercase two-letter country code are required.'
    }
    Assert-FoundryIndustry $Industry
    $stage = 'Marketplace authorization'
    Write-Host 'A Claude deployment write can accept Anthropic Marketplace terms on behalf of your organization and submit this attestation.'
    Confirm-FoundryDesktopDecision 'Have you reviewed the offer and terms, and are you authorized to accept them for these deployments using this truthful attestation?'

    $stage = 'new azd environment'
    if (Test-Path -LiteralPath $environmentPath) { throw 'Environment name is no longer unused.' }
    Invoke-FoundryDesktopCli azd @('env', 'new', $EnvironmentName, '--subscription', $SubscriptionId, '--location', $selection.location, '--no-prompt')
    Assert-FoundryDesktopLocalPaths $environmentPath
    if (-not (Test-Path -LiteralPath $environmentPath -PathType Container)) { throw 'azd did not create the expected local environment.' }
    $mapJson = $selection.deployments | ConvertTo-Json -Depth 15 -Compress
    $settings = [ordered]@{
        AZURE_SUBSCRIPTION_ID = $SubscriptionId; AZURE_TENANT_ID = $TenantId; AZURE_LOCATION = $selection.location
        FOUNDRY_MODE = 'new'; FOUNDRY_ACCOUNT_SKU = $selection.account_sku; FOUNDRY_PUBLIC_NETWORK_ACCESS = $PublicNetworkAccess
        AZURE_RESOURCE_GROUP = $target.Group; FOUNDRY_ACCOUNT_NAME = $target.Account; FOUNDRY_PROJECT_NAME = $target.Project
        FOUNDRY_DEPLOYMENTS_B64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($mapJson))
        CLAUDE_ORGANIZATION_NAME_B64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($OrganizationName))
        CLAUDE_COUNTRY_CODE = $CountryCode; CLAUDE_INDUSTRY = $Industry; FOUNDRY_ACCEPT_TERMS = 'true'
    }
    foreach ($key in $settings.Keys) {
        $stage = "azd environment setting $key"
        Invoke-FoundryDesktopCli azd @('env', 'set', $key, $settings[$key], '-e', $EnvironmentName, '--no-prompt')
    }

    $stage = 'azd environment verification'
    $saved = Invoke-FoundryDesktopCli azd @('env', 'get-values', '-e', $EnvironmentName, '--output', 'json', '--no-prompt') -Json
    if ($saved.AZURE_ENV_NAME -cne $EnvironmentName) { throw 'Unexpected azd environment.' }
    foreach ($key in $settings.Keys) {
        if (-not [object]::Equals($settings[$key], $saved.$key)) { throw "azd did not save the reviewed value for $key." }
    }
    $stage = 'readiness'
    Assert-FoundryDesktopLocalPaths $environmentPath
    try {
        $readinessJson = & "$PSScriptRoot\Test-FoundryReadiness.ps1" -EnvironmentName $EnvironmentName -WarningAction SilentlyContinue
        if (-not $?) { throw 'Readiness did not finish successfully.' }
        $readiness = $readinessJson | ConvertFrom-Json
    } catch {
        throw 'Readiness failed. Check the selected environment, permissions, registration, name availability, catalog and quota before continuing.'
    }
    Confirm-FoundryDesktopReadiness $readiness $result

    $stage = 'azd preview'
    Assert-FoundryDesktopLocalPaths $environmentPath
    if (Test-Path -LiteralPath $planPath) { throw 'Refusing a pre-existing plan.' }
    $previewStarted = [datetime]::UtcNow
    Invoke-FoundryDesktopCli azd @('provision', '--preview', '--no-prompt', '-e', $EnvironmentName)
    Assert-FoundryDesktopLocalPaths $environmentPath
    $file = Get-Item -LiteralPath $planPath -Force
    if ($file.PSIsContainer -or -not $file.Length -or $file.LastWriteTimeUtc -lt $previewStarted.AddSeconds(-1) -or
        -not (Test-Path -LiteralPath $dataDir -PathType Container)) {
        throw 'Expected a newly generated local plan and Terraform data directory.'
    }
    $stage = 'saved plan inspection'
    # Hold a Windows read lock across each hash and its corresponding Terraform invocation.
    $stream = [IO.File]::OpenRead($planPath)
    try {
        $hash = (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash
        $plan = Invoke-FoundryDesktopCli terraform @('-chdir=infra', 'show', '-json', $planPath) -Json
    } finally { $stream.Dispose() }
    $review = @(Get-FoundryDesktopPlanReview $plan $target $settings $previewStarted)
    Write-Host "Saved plan SHA256 $hash"
    Write-Host "New resources in tenant $TenantId, subscription $SubscriptionId, $($plan.variables.location.value):"
    foreach ($item in $review) {
        Write-Host "  CREATE $($item.Address): $($item.Type) $($item.Name)"
        if ($item.PublicNetworkAccess) { Write-Host "    SKU $($item.Sku), public network access $($item.PublicNetworkAccess)" }
        if ($item.Model) { Write-Host "    $($item.Model) version $($item.Version), $($item.Sku), capacity $($item.Capacity), $($item.UpgradePolicy)" }
    }
    $stage = 'saved plan approval'
    Confirm-FoundryDesktopDecision 'Do you authorize applying this exact saved plan now, including the potential charges?'
    Assert-FoundryDesktopLocalPaths $environmentPath
    $stream = [IO.File]::OpenRead($planPath)
    try {
        if ((Get-FileHash -InputStream $stream -Algorithm SHA256).Hash -cne $hash) { throw 'The reviewed plan changed. Not applying.' }
        $stage = 'Terraform apply (resources may have been partially created; verify ownership before any further action)'
        Invoke-FoundryDesktopCli terraform @('-chdir=infra', 'apply', "-state=$statePath", '-input=false', $planPath)
        $applied = $true
    } finally { $stream.Dispose() }

    $stage = 'connection output'
    Assert-FoundryDesktopLocalPaths $environmentPath -AfterApply
    if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) { throw 'The owning local state is missing.' }
    $outputObject = Invoke-FoundryDesktopCli terraform @('-chdir=infra', 'output', "-state=$statePath", '-json', 'foundry_connection') -Json
    $validated = Get-FoundryDesktopDeploymentOutput $outputObject $target
    $stage = 'profile generation'
    $profile = Write-FoundryDesktopProfile -Connection $validated -ProfileArguments $profileArguments
    if ($ExportOnly) {
        Write-Host "Profile exported only to $($profile.ProfilePath). Import it in Claude Desktop when you are ready. Inference permission and a successful chat are separate checks."
        $profile
        return
    }

    $stage = 'desktop activation'
    $activation = Install-FoundryDesktopActivationProfile -ProfilePath $profile.ProfilePath -Target $activationTarget `
        -ExpectedHelperPath $profileArguments.HelperPath
    if ($activation.DesktopLaunched) {
        Write-Host 'Claude Desktop profile installed and launch dispatched. Verify access with an authorized connection test and a new chat.'
    } else {
        Write-Host 'Claude Desktop profile installed. Desktop launch was not confirmed; open Claude Desktop manually, then verify access with an authorized test and chat.'
    }
    Add-FoundryDesktopActivationResult -ProfileResult $profile -ActivationResult $activation
} catch {
    if ($applied -and $profile -and $stage -like 'desktop activation*') {
        $retryCommand = '& ' + (ConvertTo-FoundryDesktopSingleQuotedLiteral "$PSScriptRoot\Set-FoundryDesktopProfile.ps1") +
            ' -ProfilePath ' + (ConvertTo-FoundryDesktopSingleQuotedLiteral $profile.ProfilePath) +
            ' -ProfileName ' + (ConvertTo-FoundryDesktopSingleQuotedLiteral $ProfileName) +
            ' -HelperPath ' + (ConvertTo-FoundryDesktopSingleQuotedLiteral $profileArguments.HelperPath)
        throw "Deployment and profile generation succeeded for '$EnvironmentName', but $stage failed. $($_.Exception.Message) Desktop activation may be partial; verify current Desktop profile/launch state before retrying. To retry activation without redeploying, run: $retryCommand"
    }
    if ($applied) {
        throw "Deployment succeeded but $stage failed for '$EnvironmentName'. $($_.Exception.Message) Preserve local state. Do not redeploy; see docs\provisioning.md#recover-the-profile-without-redeploying."
    }
    throw "Fresh setup stopped during ${stage}: $($_.Exception.Message) Preserve any local environment and state. See docs\provisioning.md."
} finally {
    if ($pushed) {
        $env:TF_DATA_DIR = $previousDataDir
        Pop-Location
    }
}
