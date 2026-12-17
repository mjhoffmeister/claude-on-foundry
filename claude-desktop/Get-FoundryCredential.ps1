$ErrorActionPreference = 'Stop'

try {
    # Parse inside the try block so malformed arguments get the same safe diagnostic.
    $helperArguments = @{}
    if ($args.Count % 2 -ne 0) {
        throw 'Invalid helper arguments.'
    }

    for ($i = 0; $i -lt $args.Count; $i += 2) {
        $argumentName = [string]$args[$i]
        if ($argumentName -notin @('-TenantId', '-CacheTtlSec') -or $helperArguments.ContainsKey($argumentName)) {
            throw 'Invalid helper arguments.'
        }
        $helperArguments[$argumentName] = [string]$args[$i + 1]
    }

    $tenantArgument = [string]$helperArguments['-TenantId']
    $ttlArgument = if ($helperArguments.ContainsKey('-CacheTtlSec')) {
        $helperArguments['-CacheTtlSec']
    } else {
        '300'
    }
    $tenant = [Guid]::Empty
    $cacheTtlSeconds = 0
    if (-not [Guid]::TryParse($tenantArgument, [ref]$tenant) -or
        $tenant -eq [Guid]::Empty -or
        -not [int]::TryParse($ttlArgument, [ref]$cacheTtlSeconds) -or
        $cacheTtlSeconds -lt 1 -or $cacheTtlSeconds -gt 86369) {
        throw 'Invalid helper arguments.'
    }

    # Pass the parsed GUID, not raw caller input, into the CMD command line.
    $azureCliPath = (Get-Command az.cmd -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
    # Claude Messages uses the Foundry scope, not the Cognitive Services audience.
    $audience = 'https://ai.azure.com'
    $scope = "$audience/.default"
    $commandLine = '/d /s /c ""{0}" account get-access-token --tenant {1} --scope {2} --output json --only-show-errors"'
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $env:ComSpec
    $start.Arguments = $commandLine -f $azureCliPath, $tenant.ToString(), $scope
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.RedirectStandardInput = $true
    $start.EnvironmentVariables['AZURE_CORE_NO_COLOR'] = 'true'

    $process = [Diagnostics.Process]::Start($start)
    $process.StandardInput.Close()

    # Drain both pipes concurrently. Never forward raw CLI diagnostics to Desktop.
    $stdoutTask = $process.StandardOutput.ReadToEndAsync()
    $stderrTask = $process.StandardError.ReadToEndAsync()
    if (-not $process.WaitForExit(45000)) {
        $process.Kill()
        $process.WaitForExit()
        throw 'Azure CLI timed out.'
    }
    if ($process.ExitCode -ne 0) {
        throw 'Azure CLI failed.'
    }

    $response = $stdoutTask.GetAwaiter().GetResult() | ConvertFrom-Json
    $token = [string]$response.accessToken
    if ($token -notmatch '^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$') {
        throw 'Invalid JWT.'
    }

    # Decode the Base64URL payload for a local consistency check; Foundry verifies the signature.
    $payloadBase64 = $token.Split('.')[1].Replace('-', '+').Replace('_', '/')
    switch ($payloadBase64.Length % 4) {
        2 { $payloadBase64 += '==' }
        3 { $payloadBase64 += '=' }
        1 { throw 'Invalid JWT payload.' }
    }
    $payloadJson = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($payloadBase64))
    $claims = $payloadJson | ConvertFrom-Json

    # The token must outlast the Desktop cache by more than the safety margin.
    $safetyMarginSeconds = 30
    $expiresAt = [long]0
    if ([string]$claims.tid -ine $tenant.ToString() -or
        [string]$claims.aud -cne $audience -or
        $claims.exp -is [string] -or
        -not [long]::TryParse([string]$claims.exp, [ref]$expiresAt) -or
        $expiresAt -le ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() + $cacheTtlSeconds + $safetyMarginSeconds)) {
        throw 'Invalid token claims or lifetime.'
    }

    [Console]::Out.WriteLine($token)
    exit 0
} catch {
    [Console]::Error.WriteLine('Unable to obtain a valid Foundry token. Renew your approved Azure CLI session in a separate terminal and verify the tenant and access.')
    exit 1
}
