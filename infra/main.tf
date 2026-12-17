locals {
  # azd interpolates strings, so structured inputs travel as base64 JSON.
  deployments          = jsondecode(base64decode(var.deployments_b64))
  existing_deployments = jsondecode(base64decode(var.existing_deployments_b64))

  # The suffix is stable per subscription/environment, not a reservation.
  suffix       = substr(sha256(lower("${var.subscription_id}/${var.environment_name}")), 0, 8)
  stem         = lower("${var.workload}-${var.environment_name}-${var.location}-${var.instance}")
  rg_name      = var.resource_group_name != "" ? var.resource_group_name : "rg-${local.stem}"
  account_name = var.account_name != "" ? var.account_name : "aif-${local.stem}-${local.suffix}"
  project_name = var.project_name != "" ? var.project_name : "proj-${local.stem}"

  # A project resource ID can supply the parent account and resource group.
  existing_rg         = var.resource_group_name != "" ? var.resource_group_name : try(split("/", var.existing_project_id)[4], "")
  existing_account    = var.account_name != "" ? var.account_name : try(split("/", var.existing_project_id)[8], "")
  existing_project    = var.existing_project_name != "" ? var.existing_project_name : try(split("/", var.existing_project_id)[10], "")
  subscription_parent = "/subscriptions/${var.subscription_id}"
  existing_account_id = "${local.subscription_parent}/resourceGroups/${local.existing_rg}/providers/Microsoft.CognitiveServices/accounts/${local.existing_account}"
  account_id          = var.mode == "new" ? azapi_resource.account[0].id : data.azapi_resource.account[0].id
  account_subdomain   = var.mode == "new" ? local.account_name : data.azapi_resource.account[0].output.properties.customSubDomainName
}

resource "azapi_resource" "resource_group" {
  count          = var.mode == "new" ? 1 : 0
  type           = "Microsoft.Resources/resourceGroups@2022-09-01"
  parent_id      = local.subscription_parent
  name           = local.rg_name
  location       = var.location
  create_headers = { "If-None-Match" = "*" }

  lifecycle {
    precondition {
      condition     = length(local.rg_name) <= 90 && can(regex("^[a-zA-Z0-9_.()\\-]+$", local.rg_name)) && !endswith(local.rg_name, ".")
      error_message = "Resource group name is invalid or exceeds 90 characters."
    }
  }
}

resource "azapi_resource" "account" {
  count          = var.mode == "new" ? 1 : 0
  type           = "Microsoft.CognitiveServices/accounts@2025-06-01"
  parent_id      = azapi_resource.resource_group[0].id
  name           = local.account_name
  location       = var.location
  create_headers = { "If-None-Match" = "*" }

  identity {
    type = "SystemAssigned"
  }

  body = {
    kind = "AIServices"
    sku  = { name = var.account_sku }
    properties = {
      customSubDomainName    = local.account_name
      allowProjectManagement = true
      disableLocalAuth       = true
      publicNetworkAccess    = var.public_network_access
    }
  }

  lifecycle {
    precondition {
      condition     = length(local.account_name) >= 2 && length(local.account_name) <= 64 && can(regex("^[a-zA-Z0-9][a-zA-Z0-9-]*[a-zA-Z0-9]$", local.account_name))
      error_message = "Account name and custom subdomain must be 2-64 alphanumeric/hyphen characters, starting and ending alphanumeric."
    }
  }
}

resource "azapi_resource" "project" {
  count          = var.mode == "new" ? 1 : 0
  type           = "Microsoft.CognitiveServices/accounts/projects@2025-06-01"
  parent_id      = azapi_resource.account[0].id
  name           = local.project_name
  location       = var.location
  create_headers = { "If-None-Match" = "*" }

  identity {
    type = "SystemAssigned"
  }

  body = { properties = {} }

  lifecycle {
    precondition {
      condition     = length(local.project_name) >= 2 && length(local.project_name) <= 64 && can(regex("^[a-zA-Z0-9][a-zA-Z0-9_.-]*$", local.project_name))
      error_message = "Project name must be 2-64 characters and begin with a letter or digit."
    }
  }
}

data "azapi_resource" "account" {
  count                  = var.mode == "new" ? 0 : 1
  type                   = "Microsoft.CognitiveServices/accounts@2025-06-01"
  resource_id            = local.existing_account_id
  response_export_values = ["properties.customSubDomainName", "kind"]

  lifecycle {
    postcondition {
      condition     = self.output.kind == "AIServices" && can(regex("^[a-zA-Z0-9][a-zA-Z0-9-]*[a-zA-Z0-9]$", self.output.properties.customSubDomainName))
      error_message = "Existing account must be AIServices with a valid custom subdomain."
    }
  }
}

data "azapi_resource" "project" {
  count     = var.mode != "new" && local.existing_project != "" ? 1 : 0
  type      = "Microsoft.CognitiveServices/accounts/projects@2025-06-01"
  name      = local.existing_project
  parent_id = local.existing_account_id
}

data "azapi_resource" "existing_deployment" {
  for_each  = { for d in local.existing_deployments : d.name => d }
  type      = "Microsoft.CognitiveServices/accounts/deployments@2025-10-01-preview"
  name      = each.key
  parent_id = local.account_id
}

resource "azapi_resource" "deployment" {
  for_each                  = local.deployments
  type                      = "Microsoft.CognitiveServices/accounts/deployments@2025-10-01-preview"
  parent_id                 = local.account_id
  name                      = each.key
  schema_validation_enabled = false
  create_headers            = { "If-None-Match" = "*" }
  # Serialize deployments within this Terraform process for the same account.
  locks = [local.account_id]

  body = {
    sku = {
      name     = each.value.sku
      capacity = tonumber(each.value.capacity)
    }
    properties = {
      model = {
        format  = "Anthropic"
        name    = each.value.model
        version = each.value.version
      }
      modelProviderData = {
        organizationName = base64decode(var.organization_name_b64)
        countryCode      = var.country_code
        industry         = var.industry
      }
      versionUpgradeOption = each.value.upgrade_policy
    }
  }

  depends_on = [azapi_resource.project]

  lifecycle {
    precondition {
      condition     = !contains([for d in local.existing_deployments : lower(d.name)], lower(each.key))
      error_message = "A requested new deployment conflicts with an existing deployment alias."
    }
  }
}
