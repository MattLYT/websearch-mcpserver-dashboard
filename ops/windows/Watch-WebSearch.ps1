[CmdletBinding()]
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot '..\..\runtime\config\config.yaml'),
    [ValidateRange(1, 65535)][int]$Port = 8338,
    [ValidateRange(2, 60)][int]$PollIntervalSeconds = 10,
    [ValidateRange(10, 300)][int]$StartupTimeoutSeconds = 180,
    [ValidateRange(10, 300)][int]$UnhealthyTimeoutSeconds = 90
)

. (Join-Path $PSScriptRoot 'Common.ps1')
$config = (Resolve-Path -LiteralPath $ConfigPath -ErrorAction Stop).Path
$binary = Get-WebSearchBinaryPath
Import-WebSearchUserEnvironment
$env:WEBSEARCH_CONFIG = $config
$logsDirectory = Join-Path $script:WebSearchRuntimeRoot 'logs'
New-Item -ItemType Directory -Path $logsDirectory -Force | Out-Null
$stopRequest = Join-Path $logsDirectory 'stop.request'

while ($true) {
    if (Test-Path -LiteralPath $stopRequest) {
        if (-not (Test-WebSearchHealth -Port $Port)) {
            Remove-Item -LiteralPath $stopRequest -Force -ErrorAction SilentlyContinue
            Write-WebSearchOperationalLog -Message "Supervisor exited after a requested stop on port $Port."
            return
        }
        Start-Sleep -Seconds $PollIntervalSeconds
        continue
    }

    if (Test-WebSearchHealth -Port $Port) {
        Start-Sleep -Seconds $PollIntervalSeconds
        continue
    }

    if (Test-WebSearchPortOpen -Port $Port) {
        Write-WebSearchOperationalLog -Message "Supervisor paused: port $Port accepts TCP but WebSearch health is unavailable."
        Start-Sleep -Seconds $PollIntervalSeconds
        continue
    }

    $launchId = Get-Date -Format 'yyyyMMdd-HHmmss'
    $stdoutPath = Join-Path $logsDirectory "service-$launchId.stdout.log"
    $stderrPath = Join-Path $logsDirectory "service-$launchId.stderr.log"
    try {
        $process = Start-Process -FilePath $binary -ArgumentList @('start') -WorkingDirectory $script:WebSearchProjectRoot -WindowStyle Hidden -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath -PassThru
        Write-WebSearchOperationalLog -Message "Supervisor launched WebSearch on port $Port (PID $($process.Id))."
        $deadline = [DateTime]::UtcNow.AddSeconds($StartupTimeoutSeconds)
        $lastHealthyAt = $null
        $forcedRestart = $false

        while ($true) {
            Start-Sleep -Seconds 2
            $process.Refresh()
            if ($process.HasExited) { break }

            if (Test-Path -LiteralPath $stopRequest) {
                Start-Sleep -Seconds 1
                continue
            }

            if (Test-WebSearchHealth -Port $Port) {
                $lastHealthyAt = [DateTime]::UtcNow
                continue
            }

            $now = [DateTime]::UtcNow
            $timedOut = if ($lastHealthyAt) {
                ($now - $lastHealthyAt).TotalSeconds -ge $UnhealthyTimeoutSeconds
            }
            else {
                $now -ge $deadline
            }

            if ($timedOut) {
                Write-WebSearchOperationalLog -Message "Supervisor is restarting WebSearch after failed health checks on port $Port (PID $($process.Id))."
                Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
                $forcedRestart = $true
                break
            }
        }

        $process.WaitForExit()
        $process.Refresh()
        if (Test-Path -LiteralPath $stopRequest) { continue }

        $exitCode = $process.ExitCode
        if (-not $forcedRestart -and $exitCode -eq 0 -and -not (Test-WebSearchHealth -Port $Port)) {
            Write-WebSearchOperationalLog -Message "Supervisor observed a clean WebSearch exit on port $Port."
            return
        }

        Write-WebSearchOperationalLog -Message "Supervisor will restart WebSearch after process exit on port $Port (exit=$exitCode, forced=$forcedRestart)."
    }
    catch {
        Write-WebSearchOperationalLog -Message "Supervisor launch failed on port ${Port}: $($_.Exception.Message)"
    }

    Start-Sleep -Seconds 5
}
