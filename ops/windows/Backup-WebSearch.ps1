[CmdletBinding()]
param(
    [string]$BackupRoot = 'D:\CodexBackups\websearch-mcpserver',
    [switch]$LeaveStopped
)

. (Join-Path $PSScriptRoot 'Common.ps1')
Add-Type -AssemblyName System.IO.Compression

$activeVersion = Get-WebSearchVersion
$wasHealthy = Test-WebSearchHealth -Port 8338
$existingTask = Get-ScheduledTask -TaskName 'WebSearchMCPServer-Native-Recovery' -ErrorAction SilentlyContinue
if (-not $wasHealthy -and ((Test-WebSearchPortOpen -Port 8338) -or ($existingTask -and $existingTask.State -eq 'Running'))) {
    throw 'WebSearch health is unavailable while port 8338 or its supervisor is active; no backup was taken.'
}
$stoppedHere = $false
$backupSucceeded = $false
$timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$backupDirectory = Join-Path $BackupRoot "native-$timestamp"
$archive = Join-Path $backupDirectory 'websearch-runtime.zip'

try {
    if ($wasHealthy) {
        & (Join-Path $PSScriptRoot 'Stop-WebSearch.ps1') -Port 8338 | Out-Null
        $stoppedHere = $true
    }
    $supervisor = Get-ScheduledTask -TaskName 'WebSearchMCPServer-Native-Recovery' -ErrorAction SilentlyContinue
    if ((Test-WebSearchPortOpen -Port 8338) -or ($supervisor -and $supervisor.State -eq 'Running')) {
        throw 'WebSearch or its supervisor is still active; refusing an inconsistent runtime backup.'
    }

    New-Item -ItemType Directory -Path $backupDirectory -Force:$false | Out-Null
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
    & icacls.exe $backupDirectory '/inheritance:r' '/grant:r' "$($identity):(OI)(CI)F" 'NT AUTHORITY\SYSTEM:(OI)(CI)F' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Could not restrict the backup directory ACL.' }

    $items = @(
        'config',
        'data',
        'bin',
        'active-version.txt'
    ) | ForEach-Object { Join-Path $script:WebSearchRuntimeRoot $_ } | Where-Object { Test-Path -LiteralPath $_ }
    $rollbackMetadata = Join-Path $script:WebSearchRuntimeRoot 'docker-rollback.json'
    if (Test-Path -LiteralPath $rollbackMetadata) { $items += $rollbackMetadata }
    if ($items.Count -lt 4) { throw 'Runtime configuration, data, binaries or active-version marker are missing.' }

    $sourceFiles = @(
        foreach ($item in $items) {
            if ((Get-Item -LiteralPath $item).PSIsContainer) {
                Get-ChildItem -LiteralPath $item -Force -File -Recurse
            }
            else {
                Get-Item -LiteralPath $item -Force
            }
        }
    )
    if (-not $sourceFiles.Count) { throw 'Runtime backup selection contains no files.' }

    $rootPrefix = $script:WebSearchRuntimeRoot.TrimEnd('\') + '\'
    $entries = @(
        foreach ($file in $sourceFiles) {
            $relativePath = $file.FullName.Substring($rootPrefix.Length).Replace('\', '/')
            $hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
            [PSCustomObject]@{
                Path = $relativePath
                FullPath = $file.FullName
                Bytes = [long]$file.Length
                SHA256 = $hash
            }
        }
    )

    $fileStream = [IO.File]::Open($archive, [IO.FileMode]::CreateNew, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    try {
        $zip = [System.IO.Compression.ZipArchive]::new($fileStream, [System.IO.Compression.ZipArchiveMode]::Create, $false)
        try {
            foreach ($entryInfo in $entries) {
                $entry = $zip.CreateEntry($entryInfo.Path, [System.IO.Compression.CompressionLevel]::Optimal)
                $source = [IO.File]::OpenRead($entryInfo.FullPath)
                $destination = $entry.Open()
                try { $source.CopyTo($destination) }
                finally { $destination.Dispose(); $source.Dispose() }
            }
        }
        finally { $zip.Dispose() }
    }
    finally { $fileStream.Dispose() }

    $readback = [System.IO.Compression.ZipFile]::OpenRead($archive)
    try {
        if ($readback.Entries.Count -ne $entries.Count) { throw 'Backup archive entry count differs from the selected runtime files.' }
        foreach ($entryInfo in $entries) {
            $entry = $readback.GetEntry($entryInfo.Path)
            if (-not $entry -or $entry.Length -ne $entryInfo.Bytes) { throw "Backup archive entry is missing or has the wrong size: $($entryInfo.Path)" }
            $stream = $entry.Open()
            $sha = [Security.Cryptography.SHA256]::Create()
            try {
                $actual = [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-', '').ToLowerInvariant()
            }
            finally { $sha.Dispose(); $stream.Dispose() }
            if ($actual -ne $entryInfo.SHA256) { throw "Backup archive readback hash mismatch: $($entryInfo.Path)" }
        }
    }
    finally { $readback.Dispose() }

    $hash = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant()
    $manifest = [ordered]@{
        created_utc = [DateTime]::UtcNow.ToString('o')
        version = $activeVersion
        archive = (Split-Path -Leaf $archive)
        archive_bytes = (Get-Item -LiteralPath $archive).Length
        archive_sha256 = $hash
        file_count = $entries.Count
        uncompressed_bytes = [long](($entries | Measure-Object -Property Bytes -Sum).Sum)
        archive_readback = 'all entries and SHA-256 verified'
        credentials = 'Windows current-user environment variables; not exported by this backup'
    }
    $manifestPath = Join-Path $backupDirectory 'manifest.json'
    [IO.File]::WriteAllText($manifestPath, ($manifest | ConvertTo-Json -Depth 4), [Text.UTF8Encoding]::new($false))
    & icacls.exe $backupDirectory '/inheritance:r' '/grant:r' "$($identity):(OI)(CI)F" 'NT AUTHORITY\SYSTEM:(OI)(CI)F' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Could not verify the restricted backup directory ACL.' }
    foreach ($backupFile in Get-ChildItem -LiteralPath $backupDirectory -Force -File) {
        & icacls.exe $backupFile.FullName '/inheritance:r' '/grant:r' "$($identity):F" 'NT AUTHORITY\SYSTEM:F' | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Could not set the restricted ACL on backup file $($backupFile.Name)." }
    }
    if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant() -ne $hash) {
        throw 'Backup archive changed during final ACL and readback verification.'
    }
    $backupSucceeded = $true

    [PSCustomObject]@{
        Directory = $backupDirectory
        Archive = $archive
        Bytes = (Get-Item -LiteralPath $archive).Length
        SHA256 = $hash
        Files = $entries.Count
        Version = $activeVersion
        ServiceLeftStopped = [bool]($stoppedHere -and $LeaveStopped)
    }
}
finally {
    if ($stoppedHere -and (-not $LeaveStopped -or -not $backupSucceeded)) {
        & (Join-Path $PSScriptRoot 'Start-WebSearch.ps1') -Port 8338 | Out-Null
    }
}
