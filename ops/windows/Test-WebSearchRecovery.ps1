[CmdletBinding()]
param(
    [ValidateRange(1, 65535)][int]$Port = 8348,
    [ValidateRange(10, 120)][int]$TimeoutSeconds = 60,
    [string]$ConfigPath = (Join-Path $PSScriptRoot '..\..\runtime\config\config.yaml'),
    [string]$TaskName = 'WebSearchMCPServer-Native-Recovery'
)

. (Join-Path $PSScriptRoot 'Common.ps1')
$ErrorActionPreference = 'Stop'
$stopRequest = Get-WebSearchStopRequestPath -Port $Port
if (Test-Path -LiteralPath $stopRequest) { throw 'An explicit stop is pending; recovery was not tested.' }
if (-not (Test-WebSearchHealth -Port $Port)) { throw 'Start a healthy native instance before testing recovery.' }
if ((Get-ScheduledTask -TaskName $TaskName).State -ne 'Running') {
    throw 'The native supervisor must be running before testing recovery.'
}
$owners = @(Get-WebSearchListeners -Port $Port | Select-Object -ExpandProperty OwningProcess -Unique)
if ($owners.Count -ne 1) { throw 'Expected exactly one native listener; no shutdown request was sent.' }
$oldProcessId = $owners[0]
$owner = Get-CimInstance Win32_Process -Filter "ProcessId = $oldProcessId"
if (-not $owner.ExecutablePath -or -not [string]::Equals(
    [IO.Path]::GetFullPath($owner.ExecutablePath), (Get-WebSearchBinaryPath), [StringComparison]::OrdinalIgnoreCase)) {
    throw 'The listener is not this project native binary; no shutdown request was sent.'
}

$handler = [System.Net.Http.HttpClientHandler]::new()
$handler.UseProxy = $false
$client = [System.Net.Http.HttpClient]::new($handler)
$client.Timeout = [TimeSpan]::FromSeconds(5)
$content = [System.Net.Http.StringContent]::new('')
$recovered = $false
$started = [DateTime]::UtcNow
try {
    # Exercise the same graceful server shutdown used by Dashboard restart,
    # without writing settings, handling credentials, or requesting ops stop.
    $response = $client.PostAsync("http://127.0.0.1:$Port/__admin/shutdown", $content).GetAwaiter().GetResult()
    if ([int]$response.StatusCode -ne 200) { throw 'The local graceful shutdown request failed.' }
    $response.Dispose()
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    do {
        Start-Sleep -Milliseconds 500
        if (Test-Path -LiteralPath $stopRequest) { throw 'An explicit stop interrupted the recovery test.' }
        if (Test-WebSearchHealth -Port $Port) {
            $current = @(Get-WebSearchListeners -Port $Port | Select-Object -ExpandProperty OwningProcess -Unique)
            if ($current.Count -eq 1 -and $current[0] -ne $oldProcessId) {
                if ((Get-ScheduledTask -TaskName $TaskName).State -ne 'Running') {
                    throw 'The replacement service is healthy but the supervisor exited.'
                }
                $recovered = $true
                [PSCustomObject]@{
                    Result = 'PASS'
                    Scenario = 'Graceful shutdown without an explicit ops stop'
                    PreviousProcessId = $oldProcessId
                    RecoveredProcessId = $current[0]
                    RecoverySeconds = [math]::Round(([DateTime]::UtcNow - $started).TotalSeconds, 1)
                    Supervisor = 'Running'
                }
                return
            }
        }
    } while ([DateTime]::UtcNow -lt $deadline)
    throw "The native supervisor did not recover a graceful server exit within $TimeoutSeconds seconds."
}
finally {
    $content.Dispose()
    $client.Dispose()
    $handler.Dispose()
    # A failing regression probe must not leave the user's service offline.
    if (-not $recovered -and -not (Test-Path -LiteralPath $stopRequest) -and
        -not (Test-WebSearchHealth -Port $Port) -and -not (Test-WebSearchPortOpen -Port $Port)) {
        & (Join-Path $PSScriptRoot 'Start-WebSearch.ps1') -ConfigPath $ConfigPath -Port $Port -TaskName $TaskName -TimeoutSeconds 30 | Out-Null
    }
}
