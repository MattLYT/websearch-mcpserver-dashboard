[CmdletBinding()]
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot '..\..\runtime\config\config.yaml'),
    [ValidateRange(1, 65535)][int]$Port = 8348,
    [string]$Version,
    [ValidateRange(5, 300)][int]$TimeoutSeconds = 180,
    [string]$TaskName = 'WebSearchMCPServer-Native-Recovery'
)

. (Join-Path $PSScriptRoot 'Common.ps1')
$config = (Resolve-Path -LiteralPath $ConfigPath -ErrorAction Stop).Path
$versionTag = Get-WebSearchVersion -Version $Version
$binary = Get-WebSearchBinaryPath -Version $Version
Import-WebSearchUserEnvironment
$env:WEBSEARCH_CONFIG = $config
$stopRequest = Get-WebSearchStopRequestPath -Port $Port
if (Test-Path -LiteralPath $stopRequest) { Remove-Item -LiteralPath $stopRequest -Force -ErrorAction Stop }

$task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($task) {
    if ($task.State -eq 'Disabled') { Enable-ScheduledTask -TaskName $TaskName | Out-Null }
    $task = Get-ScheduledTask -TaskName $TaskName
    if ($task.State -ne 'Running') { Start-ScheduledTask -TaskName $TaskName -ErrorAction Stop }

    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    do {
        Start-Sleep -Milliseconds 500
        if ((Test-WebSearchHealth -Port $Port) -and (Get-ScheduledTask -TaskName $TaskName).State -eq 'Running') {
            Write-Output "WebSearch is healthy on 127.0.0.1:$Port under the PowerShell 7 supervisor."
            return
        }
    } while ([DateTime]::UtcNow -lt $deadline)

    throw "WebSearch health and supervisor task '$TaskName' were not both active on port $Port within $TimeoutSeconds seconds."
}

if (Test-WebSearchHealth -Port $Port) {
    Write-Output "WebSearch is already healthy on 127.0.0.1:$Port."
    return
}

if (Test-WebSearchPortOpen -Port $Port) {
    throw "Port $Port accepts local TCP connections, but WebSearch health is unavailable; refusing to start a second process."
}

$logsDirectory = Join-Path $script:WebSearchRuntimeRoot 'logs'
New-Item -ItemType Directory -Path $logsDirectory -Force | Out-Null
$launchId = Get-Date -Format 'yyyyMMdd-HHmmss'
$stdoutPath = Join-Path $logsDirectory "service-$launchId.stdout.log"
$stderrPath = Join-Path $logsDirectory "service-$launchId.stderr.log"
$process = Start-Process -FilePath $binary -ArgumentList @('start') -WorkingDirectory $script:WebSearchProjectRoot -WindowStyle Hidden -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath -PassThru
$deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
do {
    Start-Sleep -Milliseconds 500
    if (Test-WebSearchHealth -Port $Port) {
        Write-Output "WebSearch is healthy on 127.0.0.1:$Port using $versionTag."
        return
    }
    $process.Refresh()
    if ($process.HasExited) {
        $stderr = if (Test-Path -LiteralPath $stderrPath) { [IO.File]::ReadAllText($stderrPath).Trim() } else { '' }
        $stdout = if (Test-Path -LiteralPath $stdoutPath) { [IO.File]::ReadAllText($stdoutPath).Trim() } else { '' }
        $detail = (@($stderr, $stdout) | Where-Object { $_ }) -join ' | '
        throw "WebSearch exited during startup with code $($process.ExitCode). Logs: $stderrPath; $stdoutPath. $detail"
    }
    $portOpen = Test-WebSearchPortOpen -Port $Port
} while ([DateTime]::UtcNow -lt $deadline -and -not $portOpen)

if ($portOpen) {
    throw "WebSearch started but did not pass its health check on port $Port. Logs: $stderrPath; $stdoutPath."
}
throw "WebSearch did not start on port $Port within $TimeoutSeconds seconds. Logs: $stderrPath; $stdoutPath."
