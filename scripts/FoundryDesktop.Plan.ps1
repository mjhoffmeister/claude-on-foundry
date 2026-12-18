function New-FoundryDesktopTarget {
    param($Selection, [string]$SubscriptionId, [string]$TenantId, [string]$EnvironmentName, [string]$PublicNetworkAccess)

    Assert-FoundryDeploymentMap $Selection.deployments
    if ($Selection.location -notmatch '^[a-z0-9]+\z' -or $Selection.account_sku -notmatch '^[a-zA-Z0-9._-]+\z') {
        throw 'Expected a resolved Azure location and account SKU.'
    }

    # Pin the starter's default names before readiness, rather than learning them from the plan.
    $stem = "claude-$EnvironmentName-$($Selection.location)-01".ToLowerInvariant()
    $bytes = [Text.Encoding]::UTF8.GetBytes("$SubscriptionId/$EnvironmentName".ToLowerInvariant())
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $suffix = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '').Substring(0, 8).ToLowerInvariant() }
    finally { $sha.Dispose() }
    $group = "rg-$stem"
    $account = "aif-$stem-$suffix"
    $project = "proj-$stem"
    if ($account.Length -gt 63) { throw 'The generated account DNS label exceeds 63 characters. Choose a shorter EnvironmentName.' }
    $groupId = "/subscriptions/$SubscriptionId/resourceGroups/$group"
    $accountId = "$groupId/providers/Microsoft.CognitiveServices/accounts/$account"
    $aliases = foreach ($entry in $Selection.deployments.PSObject.Properties) {
        $alias = @{ name = $entry.Name }
        if ($entry.Name -cne $entry.Value.model) { $alias.behavesAs = $entry.Value.model }
        [pscustomobject]$alias
    }
    $connection = ConvertTo-FoundryConnection @{
        tenantId = $TenantId
        anthropicBaseUrl = "https://$account.services.ai.azure.com/anthropic"
        project = @{ name = $project; id = "$accountId/projects/$project" }
        deployments = @($aliases)
    }
    [pscustomobject]@{
        EnvironmentName = $EnvironmentName; SubscriptionId = $SubscriptionId; TenantId = $TenantId
        Selection = $Selection; PublicNetworkAccess = $PublicNetworkAccess
        Group = $group; Account = $account; Project = $project
        GroupId = $groupId; AccountId = $accountId; Connection = $connection
    }
}

function Assert-FoundryDesktopBody {
    param($Actual, [hashtable]$Expected)

    # Compare typed JSON members, not formatted JSON (Terraform sorts keys). Never include values in errors.
    if ($Actual -isnot [pscustomobject] -or @($Actual.PSObject.Properties).Count -ne $Expected.Count) {
        throw 'Unexpected resource body in the preview.'
    }
    foreach ($key in $Expected.Keys) {
        $property = $Actual.PSObject.Properties[$key]
        if ($property.Name -cne $key) { throw "Missing planned field: $key." }
        if ($Expected[$key] -is [hashtable]) {
            Assert-FoundryDesktopBody $property.Value $Expected[$key]
        } elseif (-not [object]::Equals($property.Value, $Expected[$key])) {
            throw "Planned field does not match the reviewed selection: $key."
        }
    }
}

function Get-FoundryDesktopPlanReview {
    param($Plan, $Target, $Settings, [datetime]$PreviewStarted)

    if ($Plan.format_version -notmatch '^1\.\d+$' -or -not $true.Equals($Plan.applyable) -or
        -not $true.Equals($Plan.complete) -or -not $false.Equals($Plan.errored) -or
        $Plan.deferred_changes -or $Plan.resource_drift -or $Plan.action_invocations -or
        $Plan.deferred_action_invocations -or $Plan.prior_state.values.root_module.resources -or
        $Plan.prior_state.values.root_module.child_modules -or $Plan.resource_changes -isnot [array]) {
        throw 'Expected a complete, applicable fresh Terraform plan with no prior, deferred or extra actions.'
    }
    # Terraform records its plan timestamp at whole-second precision.
    if (-not $Plan.timestamp -or ([datetime]$Plan.timestamp).ToUniversalTime() -lt $PreviewStarted.AddSeconds(-1)) {
        throw 'The saved plan predates this preview.'
    }
    $inputs = @{
        environment_name = $Target.EnvironmentName; subscription_id = $Target.SubscriptionId; tenant_id = $Target.TenantId
        mode = 'new'; location = $Target.Selection.location; account_sku = $Target.Selection.account_sku
        public_network_access = $Target.PublicNetworkAccess; resource_group_name = $Target.Group
        account_name = $Target.Account; project_name = $Target.Project
        existing_project_id = ''; existing_project_name = ''; existing_deployments_b64 = 'W10='
        deployments_b64 = $Settings.FOUNDRY_DEPLOYMENTS_B64; accept_terms = $true
        organization_name_b64 = $Settings.CLAUDE_ORGANIZATION_NAME_B64
        country_code = $Settings.CLAUDE_COUNTRY_CODE; industry = $Settings.CLAUDE_INDUSTRY
    }
    foreach ($key in $inputs.Keys) {
        if (-not [object]::Equals($Plan.variables.$key.value, $inputs[$key])) {
            throw "Terraform input differs from the reviewed target: $key."
        }
    }
    $provider = $Plan.configuration.provider_config.azapi
    if ($provider.full_name -ine 'registry.terraform.io/azure/azapi' -or
        ($provider.expressions.subscription_id.references -join ',') -cne 'var.subscription_id' -or
        ($provider.expressions.tenant_id.references -join ',') -cne 'var.tenant_id' -or
        -not $true.Equals($provider.expressions.skip_provider_registration.constant_value)) {
        throw 'The preview does not use the expected subscription and tenant provider bindings.'
    }

    $expected = [hashtable]::new([StringComparer]::Ordinal)
    $expected['azapi_resource.resource_group[0]'] = @{
        Name = $Target.Group; Type = 'Microsoft.Resources/resourceGroups@2022-09-01'
        Parent = "/subscriptions/$($Target.SubscriptionId)"
    }
    $expected['azapi_resource.account[0]'] = @{
        Name = $Target.Account; Type = 'Microsoft.CognitiveServices/accounts@2025-06-01'
        Parent = $Target.GroupId; Reference = 'azapi_resource.resource_group[0].id'
        Body = @{
            kind = 'AIServices'; sku = @{ name = $Target.Selection.account_sku }
            properties = @{
                customSubDomainName = $Target.Account; allowProjectManagement = $true
                disableLocalAuth = $true; publicNetworkAccess = $Target.PublicNetworkAccess
            }
        }
    }
    $expected['azapi_resource.project[0]'] = @{
        Name = $Target.Project; Type = 'Microsoft.CognitiveServices/accounts/projects@2025-06-01'
        Parent = $Target.AccountId; Reference = 'azapi_resource.account[0].id'
        Body = @{ properties = @{} }
    }
    foreach ($entry in $Target.Selection.deployments.PSObject.Properties) {
        $d = $entry.Value
        $expected['azapi_resource.deployment["' + $entry.Name + '"]'] = @{
            Name = $entry.Name; Type = 'Microsoft.CognitiveServices/accounts/deployments@2025-10-01-preview'
            Parent = $Target.AccountId; Reference = 'local.account_id'
            Body = @{
                sku = @{ name = $d.sku; capacity = [long]$d.capacity }
                properties = @{
                    model = @{ format = 'Anthropic'; name = $d.model; version = $d.version }
                    versionUpgradeOption = $d.upgrade_policy
                    modelProviderData = @{
                        organizationName = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Settings.CLAUDE_ORGANIZATION_NAME_B64))
                        countryCode = $Settings.CLAUDE_COUNTRY_CODE; industry = $Settings.CLAUDE_INDUSTRY
                    }
                }
            }
        }
    }
    $review = foreach ($resource in $Plan.resource_changes) {
        $change = $resource.change
        $after = $change.after
        $item = $expected[$resource.address]
        if (-not $item -or $resource.mode -cne 'managed' -or $resource.type -cne 'azapi_resource' -or
            $resource.provider_name -ine $provider.full_name -or $resource.module_address -or
            $resource.previous_address -or $resource.deposed -or $change.importing -or $null -ne $change.before -or
            $change.actions -isnot [array] -or $change.actions.Count -ne 1 -or $change.actions[0] -cne 'create') {
            throw 'Unexpected resource or action. Only the exact requested creates are permitted.'
        }
        $expected.Remove($resource.address)
        $label = $resource.address.Split('[', 2)[0]
        $index = if ($resource.name -ceq 'deployment') { $item.Name } else { [long]0 }
        $config = @($Plan.configuration.root_module.resources | Where-Object address -CEQ $label)
        if ($config.Count -ne 1 -or $config[0].provider_config_key -cne 'azapi' -or $config[0].provisioners -or
            "azapi_resource.$($resource.name)" -cne $label -or -not $index.Equals($resource.index) -or -not $item.Type.Equals($after.type) -or
            -not $item.Name.Equals($after.name) -or $after.create_headers.'If-None-Match' -cne '*' -or $after.sensitive_body) {
            throw "Unexpected resource identity or create configuration for $label."
        }
        # A child's parent ID normally isn't known until its own parent has been created.
        if ($true.Equals($change.after_unknown.parent_id)) {
            if (-not $item.Reference -or $null -ne $after.parent_id -or
                $config[0].expressions.parent_id.references -cnotcontains $item.Reference) {
                throw "Unverified planned parent for $label."
            }
        } elseif ($after.parent_id -ine $item.Parent) {
            throw "Incorrect planned parent for $label."
        }
        if ($resource.name -cne 'deployment' -and $after.location -ine $Target.Selection.location) {
            throw "Incorrect location for $label."
        }
        if ($item.Body) { Assert-FoundryDesktopBody $after.body $item.Body }
        if ($resource.name -cin @('account', 'project') -and
            ($after.identity.Count -ne 1 -or $after.identity[0].type -cne 'SystemAssigned')) {
            throw "Incorrect managed identity for $label."
        }
        $body = $after.body
        [pscustomobject]@{
            Address = $resource.address; Type = $after.type; Name = $after.name
            Sku = $body.sku.name; Capacity = $body.sku.capacity; PublicNetworkAccess = $body.properties.publicNetworkAccess
            Model = $body.properties.model.name; Version = $body.properties.model.version
            UpgradePolicy = $body.properties.versionUpgradeOption
        }
    }
    if ($expected.Count) { throw 'The preview is missing one or more requested creates.' }
    $review
}

function Get-FoundryDesktopDeploymentOutput {
    param($OutputObject, $Target)

    if ($OutputObject.deployments -isnot [array] -or -not $OutputObject.project.name -or -not $OutputObject.project.id) {
        throw 'Expected the named foundry_connection output with deployments and a full project identity.'
    }
    $actual = ConvertTo-FoundryConnection $OutputObject
    $expected = $Target.Connection
    if ($actual.tenantId -ine $expected.tenantId -or $actual.anthropicBaseUrl -ine $expected.anthropicBaseUrl -or
        $actual.project.id -ine $expected.project.id -or $actual.project.name -ine $expected.project.name -or
        $actual.deployments.Count -ne $expected.deployments.Count) {
        throw 'Connection output does not match the reviewed tenant, endpoint, project or deployment count.'
    }
    foreach ($alias in $expected.deployments) {
        $match = @($actual.deployments | Where-Object name -CEQ $alias.name)
        if ($match.Count -ne 1 -or $match[0].behavesAs -cne $alias.behavesAs) {
            throw 'Connection output contains an unexpected deployment alias or model hint.'
        }
    }
    $actual
}
