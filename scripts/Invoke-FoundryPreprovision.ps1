$ErrorActionPreference = 'Stop'

& "$PSScriptRoot\Test-FoundryReadiness.ps1" -EnvironmentName $env:AZURE_ENV_NAME
if (-not $?) {
    exit 1
}
