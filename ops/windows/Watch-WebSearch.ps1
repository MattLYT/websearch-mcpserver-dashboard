[CmdletBinding()]
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot '..\..\runtime\config\config.yaml'),
    [ValidateRange(1, 65535)][int]$Port = 8348,
    [ValidateRange(2, 60)][int]$PollIntervalSeconds = 10,
    [ValidateRange(10, 300)][int]$StartupTimeoutSeconds = 180,
    [ValidateRange(10, 300)][int]$UnhealthyTimeoutSeconds = 90,
    [switch]$DetachConsole
)

. (Join-Path $PSScriptRoot 'Common.ps1')
$stopRequest = Get-WebSearchStopRequestPath -Port $Port
if (Test-Path -LiteralPath $stopRequest) { return }

if ($DetachConsole) {
    # Windows networking cmdlets must not try to render progress after detaching.
    $ProgressPreference = 'SilentlyContinue'
    # A closing console can terminate its attached PowerShell with 0xC000013A.
    Add-Type -Namespace WebSearch -Name SupervisorConsole -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("kernel32.dll", SetLastError = true)]
public static extern bool FreeConsole();
'@ -ErrorAction Stop
    if (-not [WebSearch.SupervisorConsole]::FreeConsole()) {
        $errorCode = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
        throw "Could not detach the WebSearch supervisor from its console (Win32 error $errorCode)."
    }
    Write-WebSearchOperationalLog -Message "Supervisor detached from its console on port $Port (watcher PID $PID)."
}

$config = (Resolve-Path -LiteralPath $ConfigPath -ErrorAction Stop).Path
$binary = Get-WebSearchBinaryPath
Import-WebSearchUserEnvironment
$env:WEBSEARCH_CONFIG = $config
$logsDirectory = Join-Path $script:WebSearchRuntimeRoot 'logs'
New-Item -ItemType Directory -Path $logsDirectory -Force | Out-Null

while (-not (Test-Path -LiteralPath $stopRequest)) {
    $process = $null
    try {
        $deadline = [DateTime]::UtcNow.AddSeconds($StartupTimeoutSeconds)
        $lastHealthyAt = $null
        $forcedRestart = $false

        if (Test-WebSearchPortOpen -Port $Port) {
            $owners = @(Get-WebSearchListeners -Port $Port | Select-Object -ExpandProperty OwningProcess -Unique)
            if ($owners.Count -eq 1) {
                $process = Get-Process -Id $owners[0] -ErrorAction SilentlyContinue
            }
            if (-not $process -or $process.Path -ne $binary) {
                Write-WebSearchOperationalLog -Message "Supervisor paused: port $Port has no uniquely identified WebSearch listener from $binary."
                Start-Sleep -Seconds $PollIntervalSeconds
                continue
            }
            $lastHealthyAt = [DateTime]::UtcNow
            Write-WebSearchOperationalLog -Message "Supervisor attached to existing WebSearch on port $Port (PID $($process.Id))."
        }
        else {
            if (Test-Path -LiteralPath $stopRequest) { return }
            $launchId = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
            $stdoutPath = Join-Path $logsDirectory "service-$launchId.stdout.log"
            $stderrPath = Join-Path $logsDirectory "service-$launchId.stderr.log"
            $process = Start-Process -FilePath $binary -ArgumentList @('start') -WorkingDirectory $script:WebSearchProjectRoot -WindowStyle Hidden -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath -PassThru -ErrorAction Stop
            Write-WebSearchOperationalLog -Message "Supervisor launched WebSearch on port $Port (PID $($process.Id))."
        }

        while ($true) {
            if ($process.WaitForExit($PollIntervalSeconds * 1000)) { break }
            if (Test-Path -LiteralPath $stopRequest) {
                Write-WebSearchOperationalLog -Message "Supervisor exited after a requested stop on port $Port."
                return
            }
            $process.Refresh()
            if ($process.HasExited) { break }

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
                if (Test-Path -LiteralPath $stopRequest) { return }
                Write-WebSearchOperationalLog -Message "Supervisor is restarting WebSearch after failed health checks on port $Port (PID $($process.Id))."
                $process.Kill()
                $forcedRestart = $true
                break
            }
        }

        $process.WaitForExit()
        $process.Refresh()
        if (Test-Path -LiteralPath $stopRequest) { break }

        $exitCode = $process.ExitCode ?? 'unknown'
        # Dashboard restart also exits successfully. Only stop.request means
        # maintenance requested that the supervisor remain stopped.
        Write-WebSearchOperationalLog -Message "Supervisor will restart WebSearch after process exit on port $Port (exit=$exitCode, forced=$forcedRestart)."
    }
    catch {
        Write-WebSearchOperationalLog -Message "Supervisor could not monitor port $($Port): $($_.Exception.Message)"
    }
    finally {
        if ($process) { $process.Dispose() }
    }

    Start-Sleep -Seconds 5
}
Write-WebSearchOperationalLog -Message "Supervisor exited after a requested stop on port $Port."
