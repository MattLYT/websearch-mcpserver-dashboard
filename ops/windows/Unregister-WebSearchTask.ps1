[CmdletBinding()]
param(
    [string]$TaskName = 'WebSearchMCPServer-Native-Recovery',
    [string]$ConfigPath = (Join-Path $PSScriptRoot '..\..\runtime\config\config.yaml'),
    [ValidateRange(1, 65535)][int]$Port = 8338
)

. (Join-Path $PSScriptRoot 'Common.ps1')

$task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if (-not $task) {
    Write-Output "Task '$TaskName' is not registered."
    return
}

if ((Test-WebSearchHealth -Port $Port) -or (Test-WebSearchPortOpen -Port $Port)) {
    & (Join-Path $PSScriptRoot 'Stop-WebSearch.ps1') -ConfigPath $ConfigPath -Port $Port -TaskName $TaskName
}

$task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($task -and $task.State -eq 'Running') {
    Stop-ScheduledTask -TaskName $TaskName
}
Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
Write-Output "Removed only task '$TaskName'."
