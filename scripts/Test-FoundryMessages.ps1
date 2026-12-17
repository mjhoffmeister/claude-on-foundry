[CmdletBinding()]
param(
    $Connection,
    [string]$ConnectionPath,

    [Parameter(Mandatory = $true)]
    [string]$DeploymentName
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\FoundryConnection.Common.ps1"

$normalizedConnection = Read-FoundryConnection -Connection $Connection -ConnectionPath $ConnectionPath
$matchingDeployments = @($normalizedConnection.deployments | Where-Object { $_.name -ceq $DeploymentName })
if ($matchingDeployments.Count -ne 1) {
    throw 'DeploymentName must exactly match a deployment in the connection.'
}

$token = $null
$client = $null
$response = $null
$stream = $null
$timeout = $null
$request = $null
$failure = 'Credential helper failed; check the approved Azure CLI session and target tenant.'

try {
    # Keep the helper's token and diagnostics in memory instead of forwarding either stream.
    $helperPath = Join-Path $PSScriptRoot '..\claude-desktop\Get-FoundryCredential.ps1'
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = (Get-Command powershell.exe -CommandType Application -ErrorAction Stop).Source
    $start.Arguments = '-NoProfile -NonInteractive -File "{0}" -TenantId "{1}" -CacheTtlSec 300' -f $helperPath, $normalizedConnection.tenantId
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true

    $process = [Diagnostics.Process]::Start($start)
    $stdoutTask = $process.StandardOutput.ReadToEndAsync()
    $stderrTask = $process.StandardError.ReadToEndAsync()
    if (-not $process.WaitForExit(50000)) {
        $process.Kill()
        $process.WaitForExit()
        throw 'Credential helper timed out.'
    }
    if ($process.ExitCode -ne 0) {
        throw 'Credential helper failed.'
    }

    $token = $stdoutTask.GetAwaiter().GetResult().Trim()
    if ($token -notmatch '^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$') {
        throw 'Credential helper returned an invalid token.'
    }

    Add-Type -AssemblyName System.Net.Http
    $handler = [Net.Http.HttpClientHandler]::new()
    # Only send the authorized probe to the normalized Foundry endpoint.
    $handler.AllowAutoRedirect = $false
    $client = [Net.Http.HttpClient]::new($handler)
    $timeout = [Threading.CancellationTokenSource]::new()
    $timeout.CancelAfter(60000)

    $messagesUrl = "$($normalizedConnection.anthropicBaseUrl)/v1/messages"
    $request = [Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::Post, $messagesUrl)
    $request.Headers.Authorization = [Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer', $token)
    $request.Headers.Add('anthropic-version', '2023-06-01')
    $body = @{
        model      = $DeploymentName
        max_tokens = 32
        stream     = $true
        messages   = @(@{ role = 'user'; content = 'Reply with a short greeting.' })
    }
    $bodyJson = $body | ConvertTo-Json -Depth 6 -Compress
    $request.Content = [Net.Http.StringContent]::new($bodyJson, [Text.Encoding]::UTF8, 'application/json')

    $failure = 'Request failed or timed out; check endpoint, network, and authorization.'
    $responseTask = $client.SendAsync($request, [Net.Http.HttpCompletionOption]::ResponseHeadersRead, $timeout.Token)
    $response = $responseTask.GetAwaiter().GetResult()
    if (-not $response.IsSuccessStatusCode) {
        $failure = "Messages request returned HTTP $([int]$response.StatusCode)."
        throw 'HTTP failure.'
    }

    # The same deadline covers headers and body; cap buffered SSE data independently.
    $failure = 'The Messages stream timed out, exceeded 1 MiB, or did not complete successfully.'
    $stream = $response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
    $buffer = [byte[]]::new(4096)
    $totalBytes = 0
    $eventText = [Text.StringBuilder]::new()
    while (($bytesRead = $stream.ReadAsync($buffer, 0, $buffer.Length, $timeout.Token).GetAwaiter().GetResult()) -gt 0) {
        $totalBytes += $bytesRead
        if ($totalBytes -gt 1MB) {
            throw 'Streaming response exceeded the 1 MiB limit.'
        }
        [void]$eventText.Append([Text.Encoding]::UTF8.GetString($buffer, 0, $bytesRead))
    }

    # HTTP success alone does not mean the model finished streaming.
    $events = $eventText.ToString()
    if ($events -match '(?m)^event:\s*error\s*$') {
        throw 'The Messages stream reported an error.'
    }
    if ($events -notmatch '(?m)^event:\s*message_stop\s*$') {
        throw 'The Messages stream ended without a message_stop event.'
    }

    Write-Output "Streaming Messages completed for deployment '$DeploymentName' (HTTP $([int]$response.StatusCode))."
} catch {
    throw "Streaming Messages check failed: $failure"
} finally {
    $token = $null
    if ($stream) {
        $stream.Dispose()
    }
    if ($response) {
        $response.Dispose()
    }
    if ($request) {
        $request.Dispose()
    }
    if ($client) {
        $client.Dispose()
    }
    if ($timeout) {
        $timeout.Dispose()
    }
}
