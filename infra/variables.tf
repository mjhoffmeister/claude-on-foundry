variable "subscription_id" {
  type = string

  validation {
    condition     = can(regex("^[0-9a-fA-F-]{36}$", var.subscription_id))
    error_message = "Set a valid subscription ID."
  }
}

variable "tenant_id" {
  type = string

  validation {
    condition     = can(regex("^[0-9a-fA-F-]{36}$", var.tenant_id))
    error_message = "Set a valid tenant ID."
  }
}

variable "environment_name" {
  type = string

  validation {
    condition     = can(regex("^[a-zA-Z0-9-]+$", var.environment_name))
    error_message = "Environment name must contain only letters, digits and hyphens."
  }
}

variable "location" {
  type    = string
  default = ""
}

variable "mode" {
  type    = string
  default = "reuse"

  validation {
    condition     = contains(["reuse", "add-deployments", "new"], var.mode)
    error_message = "Mode must be reuse, add-deployments, or new."
  }

  validation {
    condition = (
      var.mode != "reuse" || length(jsondecode(base64decode(var.deployments_b64))) == 0
    )
    error_message = "Reuse mode cannot create deployments."
  }

  validation {
    condition     = var.mode != "new" || length(jsondecode(base64decode(var.deployments_b64))) > 0
    error_message = "New mode requires at least one selected Claude deployment."
  }

  validation {
    condition     = var.mode == "new" || var.existing_project_id == "" || var.existing_project_name == ""
    error_message = "Select an existing project by name or by ID, not both."
  }

  validation {
    condition = var.mode == "new" ? (
      var.existing_project_id == "" && var.existing_project_name == "" && var.location != ""
      ) : (
      (var.account_name != "" && var.resource_group_name != "") || var.existing_project_id != ""
    )
    error_message = "New mode requires a location and no existing project; existing modes require account and resource group or an existing project ID."
  }

  validation {
    condition = var.mode == "new" || (
      var.existing_project_id == "" ||
      can(regex("(?i)^/subscriptions/[^/]+/resourcegroups/[^/]+/providers/microsoft\\.cognitiveservices/accounts/[^/]+/projects/[^/]+$", var.existing_project_id))
    )
    error_message = "Existing project ID must be a full Cognitive Services project resource ID."
  }

  validation {
    condition = var.mode == "new" || var.existing_project_id == "" || try(
      lower(split("/", var.existing_project_id)[2]) == lower(var.subscription_id) &&
      (var.resource_group_name == "" || lower(split("/", var.existing_project_id)[4]) == lower(var.resource_group_name)) &&
      (var.account_name == "" || lower(split("/", var.existing_project_id)[8]) == lower(var.account_name)) &&
      (var.existing_project_name == "" || lower(split("/", var.existing_project_id)[10]) == lower(var.existing_project_name)),
      false
    )
    error_message = "Existing project ID conflicts with the selected subscription, resource group, account, or project name."
  }
}

variable "workload" {
  type    = string
  default = "claude"
}

variable "instance" {
  type    = string
  default = "01"
}

variable "resource_group_name" {
  type    = string
  default = ""
}

variable "account_name" {
  type    = string
  default = ""
}

variable "project_name" {
  type    = string
  default = ""
}

variable "existing_project_name" {
  type    = string
  default = ""
}

variable "existing_project_id" {
  type    = string
  default = ""
}

variable "account_sku" {
  type    = string
  default = "S0"
}

variable "public_network_access" {
  type    = string
  default = "Enabled"

  validation {
    condition     = contains(["Enabled", "Disabled"], var.public_network_access)
    error_message = "Public network access must be Enabled or Disabled."
  }
}

# Structured values are encoded because azd substitutes environment values
# into the tfvars JSON as strings.
variable "deployments_b64" {
  type    = string
  default = "e30="

  validation {
    condition = try(
      can(keys(jsondecode(base64decode(var.deployments_b64)))) &&
      alltrue([for alias, d in jsondecode(base64decode(var.deployments_b64)) :
        can(regex("^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,63}$", alias)) &&
        can(regex("^claude-", lower(d.model))) && trimspace(d.version) != "" && trimspace(d.sku) != "" &&
        d.capacity > 0 && floor(d.capacity) == d.capacity &&
        contains(["NoAutoUpgrade", "OnceCurrentVersionExpired", "OnceNewDefaultVersionAvailable"], d.upgrade_policy)
      ]) &&
      length(distinct([for alias in keys(jsondecode(base64decode(var.deployments_b64))) : lower(alias)])) == length(keys(jsondecode(base64decode(var.deployments_b64)))), false
    )
    error_message = "Deployments must be base64 UTF-8 JSON object keyed by alias with model, version, sku, positive integer capacity and valid upgrade_policy."
  }
}

variable "existing_deployments_b64" {
  type    = string
  default = "W10="

  validation {
    condition = try(
      can(concat([], jsondecode(base64decode(var.existing_deployments_b64)))) &&
      alltrue([for d in jsondecode(base64decode(var.existing_deployments_b64)) :
        can(regex("^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,63}$", d.name)) &&
        (try(d.behavesAs, null) == null ? true : trimspace(d.behavesAs) != "")
      ]) &&
      length(distinct([for d in jsondecode(base64decode(var.existing_deployments_b64)) : lower(d.name)])) == length(jsondecode(base64decode(var.existing_deployments_b64))), false
    )
    error_message = "Existing deployments must be a base64 UTF-8 JSON array of {name, optional behavesAs}."
  }

  validation {
    condition     = var.mode != "new" || length(jsondecode(base64decode(var.existing_deployments_b64))) == 0
    error_message = "New accounts cannot reference existing deployments."
  }
}

variable "accept_terms" {
  type    = bool
  default = false

  validation {
    condition = length(jsondecode(base64decode(var.deployments_b64))) == 0 || (
      var.accept_terms && try(trimspace(base64decode(var.organization_name_b64)) != "", false) &&
      can(regex("^[A-Z]{2}$", var.country_code)) &&
      contains(["technology", "finance", "healthcare", "education", "retail", "manufacturing", "government", "media", "other"], var.industry)
    )
    error_message = "Claude deployment writes require explicit terms acceptance and real organization, two-letter country, and supported industry attestation."
  }
}

variable "organization_name_b64" {
  type    = string
  default = ""
}

variable "country_code" {
  type    = string
  default = ""
}

variable "industry" {
  type    = string
  default = ""
}
