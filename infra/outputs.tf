output "foundry_connection" {
  value = merge(
    {
      anthropicBaseUrl = "https://${local.account_subdomain}.services.ai.azure.com/anthropic"
      tenantId         = var.tenant_id
      deployments = concat(
        local.existing_deployments,
        [for name, deployment in local.deployments :
          name == deployment.model ? { name = name } : { name = name, behavesAs = deployment.model }
        ]
      )
    },
    var.mode == "new" ? {
      project = { name = azapi_resource.project[0].name, id = azapi_resource.project[0].id }
      } : local.existing_project != "" ? {
      project = { name = local.existing_project, id = data.azapi_resource.project[0].id }
    } : {}
  )

  depends_on = [data.azapi_resource.existing_deployment]
}
