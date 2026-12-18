function Assert-FoundryDesktopTerminal {
    if (-not [Environment]::UserInteractive -or [Console]::IsInputRedirected -or [Console]::IsOutputRedirected) {
        throw 'Fresh provisioning requires an interactive terminal for human review. Use -ListOptions for a read-only query.'
    }
}

function Read-FoundryDesktopValue {
    param([string]$Label, [string]$Value, [switch]$Edit, [switch]$Private)

    if ($Value -and -not $Edit) { return $Value }
    if ($Private) {
        $answer = Read-Host -Prompt $Label -AsSecureString | ConvertFrom-SecureString -AsPlainText
    } else {
        $prompt = if ($Value) { "$Label [$Value]" } else { $Label }
        $answer = Read-Host -Prompt $prompt
    }
    if (-not [string]::IsNullOrWhiteSpace($answer)) { return $answer.Trim() }
    if ($Value) { return $Value }
    throw "$Label is required."
}

function Confirm-FoundryDesktopDecision {
    param([string]$Question)

    if ((Read-Host -Prompt "$Question Type YES to confirm [no]") -ine 'yes') {
        throw 'Not confirmed. Stopping without applying a plan.'
    }
}

function Show-FoundryDesktopSelection {
    param($Selection)

    Write-Host "Region: $($Selection.location); account SKU: $($Selection.account_sku)"
    foreach ($entry in $Selection.deployments.PSObject.Properties) {
        $d = $entry.Value
        Write-Host "  $($entry.Name): $($d.model) version $($d.version), $($d.sku), capacity $($d.capacity), $($d.upgrade_policy)"
    }
}

function Read-FoundryDesktopSelection {
    param($Result, [string]$SubscriptionId, [string]$TenantId, [bool]$HasAliases)

    $request = $Result.Options.requested
    $edit = $null -ne $Result.Selection
    if ($edit) {
        if (Test-FoundryCompleteExplicitSelection $request.location $request.account_sku $request.deployments) {
            return $Result
        }
        Write-Host 'Suggested selection (minimum verified capacity where unspecified):'
        Show-FoundryDesktopSelection $Result.Selection
        $answer = Read-Host -Prompt 'Press Enter to keep this suggestion or type EDIT to change it'
        if (-not $answer) { return $Result }
        if ($answer -ine 'edit') { throw 'Selection cancelled.' }
        $request = $Result.Selection
    } else {
        Write-Host 'No verified suggestion. Independently verify the following missing values with Foundry or your administrator.'
        foreach ($reason in $Result.Limitations) { Write-Host $reason }
        foreach ($check in $Result.Checks) { Write-Host "$($check.check): $($check.detail)" }
    }
    foreach ($region in $Result.Options.regions) {
        foreach ($model in $region.models) {
            Write-Host "$($region.location) / $($model.account_sku): $($model.model) version $($model.version); SKUs: $($model.deployment_skus -join ', ')"
        }
    }
    $location = Read-FoundryDesktopValue 'Azure region' $request.location -Edit:$edit
    $sku = Read-FoundryDesktopValue 'Account SKU' $request.account_sku -Edit:$edit
    $map = [ordered]@{}
    foreach ($entry in $request.deployments.PSObject.Properties) {
        # The discovery helper's empty 'sonnet' request is not an independently chosen alias.
        $currentName = if ($edit -or $HasAliases) { $entry.Name }
        $name = Read-FoundryDesktopValue 'Deployment alias' $currentName -Edit:$edit
        if ($map.Contains($name)) { throw 'Each deployment must have a unique alias.' }
        $d = $entry.Value
        $model = Read-FoundryDesktopValue "$name Claude model ID" $d.model -Edit:$edit
        $version = Read-FoundryDesktopValue "$name model version" $d.version -Edit:$edit
        $deploymentSku = Read-FoundryDesktopValue "$name deployment SKU" $d.sku -Edit:$edit
        $capacity = Read-FoundryDesktopValue "$name positive integer capacity" $d.capacity -Edit:$edit
        $policy = Read-FoundryDesktopValue "$name upgrade policy ($($Result.Options.supported_upgrade_policies -join ', '))" $d.upgrade_policy -Edit:$edit
        if ($capacity -notmatch '^[1-9][0-9]*\z') { throw 'Capacity must be a positive integer.' }
        $map[$name] = [pscustomobject]@{
            model = $model; version = $version; sku = $deploymentSku; capacity = [int]$capacity; upgrade_policy = $policy
        }
    }
    Get-FoundryDesktopSelection -SubscriptionId $SubscriptionId -TenantId $TenantId -Location $location `
        -AccountSku $sku -DeploymentSpec ([pscustomobject]$map)
}

function Confirm-FoundryDesktopReadiness {
    param($Readiness, $SelectionResult)

    if ($Readiness.mode -cne 'new' -or $Readiness.location -ine $SelectionResult.Selection.location -or
        -not $false.Equals($Readiness.azure_writes) -or $Readiness.checks -isnot [array] -or
        $Readiness.checks.check -cnotcontains 'marketplace' -or $Readiness.checks.check -cnotcontains 'context' -or
        $Readiness.checks.check -cnotcontains 'names') {
        throw 'Readiness did not return the expected new-mode checks for this region.'
    }
    $unknowns = [ordered]@{}
    foreach ($check in (@($Readiness.checks) + @($SelectionResult.Checks))) {
        if (-not $check.check -or -not $check.detail -or $check.status -cnotin @('verified', 'unknown')) {
            throw 'Readiness reported a failed or invalid check.'
        }
        if ($check.status -ceq 'unknown') {
            $unknowns["$($check.check): $($check.detail)"] = $check.check
        }
    }
    foreach ($detail in $unknowns.Keys) { Write-Host "UNKNOWN: $detail" }
    foreach ($detail in $unknowns.Keys) {
        Confirm-FoundryDesktopDecision "Have you independently verified this exact check in Azure/Marketplace or with an administrator? $detail"
    }
}
