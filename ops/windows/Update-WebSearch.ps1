[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Version,
    [string]$LocalBinary,
    [switch]$Apply,
    [ValidateRange(10, 300)][int]$TimeoutSeconds = 180
)

. (Join-Path $PSScriptRoot 'Common.ps1')
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$versionTag = Get-WebSearchVersion -Version $Version
$isLocalBuild = $versionTag.Contains('+local.')
if ($isLocalBuild -ne [bool]$LocalBinary) {
    throw 'Local binaries require both -LocalBinary and a +local build version; official releases use neither.'
}
if ($LocalBinary) { $LocalBinary = (Resolve-Path -LiteralPath $LocalBinary -ErrorAction Stop).Path }
$origin = if ($isLocalBuild) { 'local build' } else { 'official release' }
$binaryName = 'websearch-mcpserver-windows-amd64.exe'
$releaseRoot = "https://github.com/daidaiJ/websearch-mcpserver/releases/download/$versionTag"
$finalDirectory = Join-Path $script:WebSearchRuntimeRoot "bin\$versionTag"
$finalBinary = Join-Path $finalDirectory $binaryName
$finalChecksum = Join-Path $finalDirectory "$binaryName.sha256"

if (-not (Test-Path -LiteralPath $finalBinary)) {
    if (Test-Path -LiteralPath $finalDirectory) {
        throw "Version directory already exists but does not contain a verified binary: $finalDirectory"
    }
    $stagingRoot = Join-Path $script:WebSearchRuntimeRoot 'staging'
    New-Item -ItemType Directory -Path $stagingRoot -Force | Out-Null
    $stage = Join-Path $stagingRoot "update-$versionTag"
    New-Item -ItemType Directory -Path $stage -Force:$false | Out-Null
    $candidate = Join-Path $stage $binaryName
    $candidateChecksum = Join-Path $stage "$binaryName.sha256"
    if ($isLocalBuild) {
        Copy-Item -LiteralPath $LocalBinary -Destination $candidate
        $sourceHash = (Get-FileHash -LiteralPath $LocalBinary -Algorithm SHA256).Hash.ToLowerInvariant()
        [IO.File]::WriteAllText($candidateChecksum, "$sourceHash  $binaryName`n", [Text.UTF8Encoding]::new($false))
    }
    else {
        Invoke-WebRequest -Uri "$releaseRoot/$binaryName" -OutFile $candidate -UseBasicParsing
        Invoke-WebRequest -Uri "$releaseRoot/$binaryName.sha256" -OutFile $candidateChecksum -UseBasicParsing
    }
    $expected = (Get-Content -Raw -LiteralPath $candidateChecksum | Select-String -Pattern '[0-9a-fA-F]{64}' -AllMatches).Matches[0].Value.ToLowerInvariant()
    $actual = (Get-FileHash -LiteralPath $candidate -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actual -ne $expected) { throw "SHA-256 mismatch for $origin $versionTag; staged files were retained for inspection." }
    $reportedVersion = (& $candidate version 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or $reportedVersion -ne $versionTag) {
        throw "The candidate binary reported '$reportedVersion', expected '$versionTag'."
    }
    Move-Item -LiteralPath $stage -Destination $finalDirectory
}
else {
    if (-not (Test-Path -LiteralPath $finalChecksum)) { throw "Missing checksum file: $finalChecksum" }
    $expected = (Get-Content -Raw -LiteralPath $finalChecksum | Select-String -Pattern '[0-9a-fA-F]{64}' -AllMatches).Matches[0].Value.ToLowerInvariant()
    $actual = (Get-FileHash -LiteralPath $finalBinary -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actual -ne $expected) { throw "Installed binary checksum mismatch for $versionTag." }
    if ($LocalBinary -and (Get-FileHash -LiteralPath $LocalBinary -Algorithm SHA256).Hash.ToLowerInvariant() -ne $actual) {
        throw "A different binary already exists for $versionTag; use a new local build version."
    }
}

if (-not $Apply) {
    Write-Output "Verified and staged $origin $versionTag. Run again with -Apply after reviewing the isolated acceptance."
    return
}

$previousVersion = Get-WebSearchVersion
if ($previousVersion -eq $versionTag) {
    Write-Output "$versionTag is already active."
    return
}

$backup = & (Join-Path $PSScriptRoot 'Backup-WebSearch.ps1') -LeaveStopped
[IO.File]::WriteAllText((Join-Path $script:WebSearchRuntimeRoot 'active-version.txt'), "$versionTag`n", [Text.UTF8Encoding]::new($false))
try {
    & (Join-Path $PSScriptRoot 'Start-WebSearch.ps1') -Version $versionTag -TimeoutSeconds $TimeoutSeconds | Out-Null
    if (-not (Test-WebSearchHealth -Port 8348)) { throw "Health check failed after activating $versionTag." }
    Write-Output "Activated $versionTag on 127.0.0.1:8348. Backup: $($backup.Archive) (SHA-256 $($backup.SHA256))."
}
catch {
    $failure = $_
    $taskName = 'WebSearchMCPServer-Native-Recovery'
    $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    $supervisorWasRunning = [bool]($task -and $task.State -eq 'Running')
    if ($task -and $task.State -ne 'Disabled') {
        Disable-ScheduledTask -TaskName $taskName | Out-Null
    }
    if (Test-WebSearchHealth -Port 8348) {
        try { & (Join-Path $PSScriptRoot 'Stop-WebSearch.ps1') -Version $versionTag -Port 8348 -TimeoutSeconds $TimeoutSeconds | Out-Null } catch { }
    }
    $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    if ($supervisorWasRunning) {
        try { Stop-ScheduledTask -TaskName $taskName -ErrorAction Stop } catch { }
        $taskDeadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
        do {
            Start-Sleep -Milliseconds 500
            $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
        } while ($task -and $task.State -eq 'Running' -and [DateTime]::UtcNow -lt $taskDeadline)
        if ($task -and $task.State -eq 'Running') {
            throw "The supervisor did not stop after the failed upgrade; data remains untouched and the Docker rollback path is still available. Original error: $($failure.Exception.Message)"
        }
    }
    $failedBinary = [IO.Path]::GetFullPath($finalBinary)
    $orphaned = @(Get-CimInstance Win32_Process | Where-Object {
        $_.ExecutablePath -and [string]::Equals([IO.Path]::GetFullPath($_.ExecutablePath), $failedBinary, [StringComparison]::OrdinalIgnoreCase)
    })
    foreach ($process in $orphaned) {
        Stop-Process -Id $process.ProcessId -Force -ErrorAction Stop
    }
    if (@(Get-WebSearchListeners -Port 8348).Count -gt 0) {
        throw "New version failed and still owns port 8348. Stop it manually before restoring backup $($backup.Archive). Original error: $($failure.Exception.Message)"
    }

    $quarantine = Join-Path $script:WebSearchRuntimeRoot "failed-upgrade-$((Get-Date).ToString('yyyyMMdd-HHmmss'))"
    $runtimeFull = [IO.Path]::GetFullPath($script:WebSearchRuntimeRoot).TrimEnd('\') + '\'
    $dataFull = [IO.Path]::GetFullPath((Join-Path $script:WebSearchRuntimeRoot 'data'))
    $quarantineFull = [IO.Path]::GetFullPath($quarantine)
    if (-not $dataFull.StartsWith($runtimeFull, [StringComparison]::OrdinalIgnoreCase) -or
        -not $quarantineFull.StartsWith($runtimeFull, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Failed-upgrade recovery paths are outside the project runtime; data was not moved.'
    }
    New-Item -ItemType Directory -Path $quarantine | Out-Null
    $dataPath = $dataFull
    if (Test-Path -LiteralPath $dataPath) { Move-Item -LiteralPath $dataPath -Destination (Join-Path $quarantine 'data') }
    $restoreRoot = Join-Path $quarantine 'restore'
    New-Item -ItemType Directory -Path $restoreRoot | Out-Null
    Expand-Archive -LiteralPath $backup.Archive -DestinationPath $restoreRoot -ErrorAction Stop
    Move-Item -LiteralPath (Join-Path $restoreRoot 'data') -Destination $dataPath
    [IO.File]::WriteAllText((Join-Path $script:WebSearchRuntimeRoot 'active-version.txt'), "$previousVersion`n", [Text.UTF8Encoding]::new($false))
    & (Join-Path $PSScriptRoot 'Start-WebSearch.ps1') -Version $previousVersion -TimeoutSeconds $TimeoutSeconds | Out-Null
    throw "Activation failed; restored $previousVersion and the pre-upgrade data snapshot. Failed data was retained under $quarantine. Original error: $($failure.Exception.Message)"
}
