[CmdletBinding()]
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot '..\..\runtime\config\config.yaml'),
    [ValidateRange(1, 65535)][int]$Port = 8348,
    [string]$Version,
    [ValidateRange(5, 120)][int]$TimeoutSeconds = 90,
    [string]$TaskName = 'WebSearchMCPServer-Native-Recovery'
)

. (Join-Path $PSScriptRoot 'Common.ps1')
$config = (Resolve-Path -LiteralPath $ConfigPath -ErrorAction Stop).Path
$binary = Get-WebSearchBinaryPath -Version $Version
Import-WebSearchUserEnvironment
$env:WEBSEARCH_CONFIG = $config
$task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
$supervisorActive = $task -and $task.State -eq 'Running'
$stopRequest = Get-WebSearchStopRequestPath -Port $Port

$healthy = Test-WebSearchHealth -Port $Port
if (-not $healthy) {
    if (Test-WebSearchPortOpen -Port $Port) {
        throw "Port $Port accepts TCP but is not reporting WebSearch health; no unrelated process was stopped."
    }
    if ($supervisorActive) {
        throw "WebSearch health is unavailable while supervisor '$TaskName' is running; it remains in control for recovery. No process was stopped."
    }
}

# The daemon's `stop` command addresses the configured port and does not know
# which executable owns it. Require the listener to be this project's exact
# native binary before sending that command; Docker's healthy endpoint is not
# sufficient evidence of process ownership.
if ($healthy) {
    $listeners = @(Get-WebSearchListeners -Port $Port)
    $ownerIds = @($listeners | Select-Object -ExpandProperty OwningProcess -Unique)
    if ($ownerIds.Count -ne 1 -or $ownerIds[0] -le 0) {
        throw "The healthy endpoint on port $Port does not have one identifiable listener process; no stop command was sent."
    }
    $owner = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId = $($ownerIds[0])" -ErrorAction SilentlyContinue
    $expectedBinary = [IO.Path]::GetFullPath($binary)
    $actualBinary = if ($owner -and $owner.ExecutablePath) { [IO.Path]::GetFullPath($owner.ExecutablePath) } else { '' }
    if (-not [string]::Equals($actualBinary, $expectedBinary, [StringComparison]::OrdinalIgnoreCase)) {
        throw "The healthy endpoint on port $Port is not owned by this project's native WebSearch binary; no stop command was sent."
    }
}

if ($task) {
    $stopDirectory = Split-Path -Parent $stopRequest
    New-Item -ItemType Directory -Path $stopDirectory -Force -ErrorAction Stop | Out-Null
    [IO.File]::WriteAllText($stopRequest, [DateTime]::UtcNow.ToString('o'), [Text.UTF8Encoding]::new($false))
}

if (-not $healthy) {
    Write-Output "No healthy WebSearch service is active on port $Port."
    return
}

try {
    & $binary stop
    if ($LASTEXITCODE -ne 0) {
        throw "The WebSearch stop command failed with exit code $LASTEXITCODE."
    }
}
catch {
    Remove-Item -LiteralPath $stopRequest -Force -ErrorAction SilentlyContinue
    throw
}

$deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
do {
    Start-Sleep -Milliseconds 500
    $portOpen = Test-WebSearchPortOpen -Port $Port
} while ([DateTime]::UtcNow -lt $deadline -and $portOpen)

if ($portOpen) {
    Remove-Item -LiteralPath $stopRequest -Force -ErrorAction SilentlyContinue
    throw "A process still listens on port $Port after the stop request."
}

if ($supervisorActive) {
    $taskDeadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    do {
        Start-Sleep -Milliseconds 500
        $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    } while ($task -and $task.State -eq 'Running' -and [DateTime]::UtcNow -lt $taskDeadline)

    if ($task -and $task.State -eq 'Running') {
        Remove-Item -LiteralPath $stopRequest -Force -ErrorAction SilentlyContinue
        throw "WebSearch stopped, but supervisor task '$TaskName' did not exit cleanly."
    }
}
Write-Output "WebSearch stopped on port $Port."
