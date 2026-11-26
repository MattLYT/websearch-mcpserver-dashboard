[CmdletBinding()]
param(
    [string]$TaskName = 'WebSearchMCPServer-Native-Recovery',
    [string]$ConfigPath = (Join-Path $PSScriptRoot '..\..\runtime\config\config.yaml'),
    [ValidateRange(1, 65535)][int]$Port = 8348,
    [ValidateRange(2, 60)][int]$PollIntervalSeconds = 10
)

. (Join-Path $PSScriptRoot 'Common.ps1')
$config = (Resolve-Path -LiteralPath $ConfigPath -ErrorAction Stop).Path
$identity = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
$powershell = Get-WebSearchPowerShellPath
$watchScript = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot 'Watch-WebSearch.ps1')).Path
$arguments = '-NoLogo -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}" -ConfigPath "{1}" -Port {2} -PollIntervalSeconds {3} -DetachConsole' -f $watchScript, $config, $Port, $PollIntervalSeconds

$action = New-ScheduledTaskAction -Execute $powershell -Argument $arguments
$onLogon = New-ScheduledTaskTrigger -AtLogOn -User $identity
$periodic = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 5)
$principal = New-ScheduledTaskPrincipal -UserId $identity -LogonType Interactive -RunLevel Limited
# Task Scheduler defaults to BelowNormal, which also throttles the server child.
$settings = New-ScheduledTaskSettingsSet -Priority 4 -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -Hidden

Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger @($onLogon, $periodic) -Principal $principal -Settings $settings -Description 'Supervise and recover the local WebSearch Windows service with PowerShell 7.' -Force -ErrorAction Stop | Out-Null
Write-Output "Registered hidden PowerShell 7 supervisor task '$TaskName' for $identity (logon + 5-minute recovery trigger + $PollIntervalSeconds-second health checks)."
