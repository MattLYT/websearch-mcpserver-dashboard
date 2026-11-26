[CmdletBinding()]
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot '..\..\runtime\config\config.yaml'),
    [ValidateRange(1, 65535)][int]$Port = 8348,
    [string]$Version,
    [string]$TaskName = 'WebSearchMCPServer-Native-Recovery'
)

. (Join-Path $PSScriptRoot 'Common.ps1')
$config = (Resolve-Path -LiteralPath $ConfigPath -ErrorAction Stop).Path
$binary = Get-WebSearchBinaryPath -Version $Version
$listeners = Get-WebSearchListeners -Port $Port
$versionOutput = (& $binary version 2>&1 | Out-String).Trim()
$health = Test-WebSearchHealth -Port $Port
$task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue

[PSCustomObject]@{
    Version = $versionOutput
    ConfigPath = $config
    Endpoint = "http://127.0.0.1:$Port/mcp"
    Dashboard = "http://127.0.0.1:$Port/dashboard/"
    Healthy = $health
    SupervisorState = if ($task) { $task.State } else { 'NotRegistered' }
    MaintenanceStop = Test-Path -LiteralPath (Get-WebSearchStopRequestPath -Port $Port)
    ListenerAddresses = @($listeners | ForEach-Object { "$($_.LocalAddress):$($_.LocalPort)" })
    ListenerProcessIds = @($listeners | Select-Object -ExpandProperty OwningProcess -Unique)
} | Format-List
