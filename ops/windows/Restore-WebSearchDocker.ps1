[CmdletBinding()]
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot '..\..\runtime\config\config.yaml'),
    [string]$TaskName = 'WebSearchMCPServer-Native-Recovery',
    [ValidateRange(1, 65535)][int]$Port = 8348,
    [ValidateRange(5, 180)][int]$TimeoutSeconds = 60
)

. (Join-Path $PSScriptRoot 'Common.ps1')
$rollbackFile = Join-Path $script:WebSearchRuntimeRoot 'docker-rollback.json'
if (-not (Test-Path -LiteralPath $rollbackFile)) {
    throw "Docker rollback metadata is missing: $rollbackFile"
}
$rollback = Get-Content -Raw -LiteralPath $rollbackFile | ConvertFrom-Json
if ($rollback.container_name -ne 'websearch-mcpserver' -or
    $rollback.restart_policy -notin @('unless-stopped', 'always', 'no', 'on-failure') -or
    $rollback.cutover_restart_policy -ne 'no' -or
    -not $rollback.container_id -or -not $rollback.image_id -or
    $rollback.volume_name -ne 'websearch-mcpserver_websearch-data' -or
    $rollback.volume_mount -ne '/data' -or
    -not $rollback.volume_read_write -or
    $rollback.published_host_ip -ne '127.0.0.1' -or
    $rollback.published_host_port -ne 8338) {
    throw 'Docker rollback metadata does not match the expected WebSearch container or restart policy.'
}
# The preserved container keeps its original binding; Port addresses the native service.
$dockerPort = [int]$rollback.published_host_port

# A container name alone is not a safe rollback identity: Compose may recreate
# it. Verify the preserved entity, image, data volume and loopback binding
# before changing its restart policy or starting it.
$inspectJson = & docker inspect $rollback.container_name 2>$null
if ($LASTEXITCODE -ne 0 -or -not $inspectJson) {
    throw "The preserved Docker container '$($rollback.container_name)' is missing; no replacement will be created."
}
$container = @($inspectJson | ConvertFrom-Json)[0]
$dataMount = @($container.Mounts | Where-Object { $_.Type -eq 'volume' -and $_.Destination -eq $rollback.volume_mount })
$published = @($container.HostConfig.PortBindings.'8338/tcp' | Where-Object {
    $_.HostIp -eq $rollback.published_host_ip -and $_.HostPort -eq [string]$rollback.published_host_port
})
$bindMountsMatch = $true
foreach ($expectedBind in @($rollback.bind_mounts)) {
    $actualBind = @($container.Mounts | Where-Object {
        $_.Type -eq 'bind' -and $_.Source -eq $expectedBind.source -and $_.Destination -eq $expectedBind.destination
    })
    if ($actualBind.Count -ne 1 -or [bool]$actualBind[0].RW -ne [bool]$expectedBind.read_write) {
        $bindMountsMatch = $false
        break
    }
}
if ($container.Id -ne $rollback.container_id -or
    $container.Image -ne $rollback.image_id -or
    $container.Config.Image -ne $rollback.configured_image -or
    $container.HostConfig.RestartPolicy.Name -notin @($rollback.restart_policy, $rollback.cutover_restart_policy) -or
    $dataMount.Count -ne 1 -or $dataMount[0].Name -ne $rollback.volume_name -or
    [bool]$dataMount[0].RW -ne [bool]$rollback.volume_read_write -or
    $published.Count -ne 1 -or -not $bindMountsMatch) {
    throw 'The preserved Docker container, image, mounts or published endpoint changed; rollback was refused.'
}

$task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($task -and $task.State -ne 'Disabled') {
    Disable-ScheduledTask -TaskName $TaskName | Out-Null
}

$listeners = @(Get-WebSearchListeners -Port $Port)
if ($listeners.Count -gt 0) {
    $nativeProcesses = @(Get-CimInstance Win32_Process | Where-Object {
        $_.ProcessId -in @($listeners | Select-Object -ExpandProperty OwningProcess -Unique) -and
        $_.ExecutablePath -like (Join-Path $script:WebSearchRuntimeRoot 'bin\*\websearch-mcpserver-windows-amd64.exe')
    })
    if ($nativeProcesses.Count -gt 0) {
        & (Join-Path $PSScriptRoot 'Stop-WebSearch.ps1') -ConfigPath $ConfigPath -Port $Port
    }
    else {
        throw "Port $Port is held by a process outside this project; no process was stopped."
    }
}

# If a failed native process had not opened a listener, stop only that exact
# project-owned executable after its supervisor is disabled; never kill an
# arbitrary process just because it was started from this host.
$task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($task -and $task.State -eq 'Running') {
    Stop-ScheduledTask -TaskName $TaskName
    $taskDeadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    do {
        Start-Sleep -Milliseconds 500
        $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    } while ($task -and $task.State -eq 'Running' -and [DateTime]::UtcNow -lt $taskDeadline)
    if ($task -and $task.State -eq 'Running') { throw "Supervisor task '$TaskName' did not stop; Docker was not started." }
}
$nativePattern = Join-Path $script:WebSearchRuntimeRoot 'bin\*\websearch-mcpserver-windows-amd64.exe'
$orphans = @(Get-CimInstance Win32_Process | Where-Object { $_.ExecutablePath -like $nativePattern })
foreach ($orphan in $orphans) {
    Stop-Process -Id $orphan.ProcessId -Force -ErrorAction Stop
}

if (@(Get-WebSearchListeners -Port $Port).Count -gt 0) {
    throw "Native port $Port is still occupied; Docker was not started."
}
if ((Test-WebSearchHealth -Port $dockerPort) -and $container.State.Running) {
    & docker update "--restart=$($rollback.restart_policy)" $rollback.container_name | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Could not restore the original Docker restart policy.' }
    Write-Output "The preserved Docker service is already healthy on 127.0.0.1:$dockerPort."
    return
}
if (@(Get-WebSearchListeners -Port $dockerPort).Count -gt 0) {
    throw "Port $dockerPort is still occupied; Docker was not started."
}

& docker update "--restart=$($rollback.restart_policy)" $rollback.container_name | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Could not restore the original Docker restart policy.' }
& docker start $rollback.container_name | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Could not start the preserved Docker container.' }

$deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
do {
    Start-Sleep -Seconds 1
    if (Test-WebSearchHealth -Port $dockerPort) {
        Write-Output "Docker rollback is healthy on 127.0.0.1:$dockerPort. The original Docker volume was left intact."
        return
    }
} while ([DateTime]::UtcNow -lt $deadline)
throw "The Docker container did not pass health on port $dockerPort. Inspect only the WebSearch container and its logs."
