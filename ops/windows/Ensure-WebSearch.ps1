[CmdletBinding()]
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot '..\..\runtime\config\config.yaml'),
    [ValidateRange(1, 65535)][int]$Port = 8348,
    [string]$Version
)

. (Join-Path $PSScriptRoot 'Common.ps1')
$healthy = Test-WebSearchHealth -Port $Port
if ($healthy) { return }

Write-WebSearchOperationalLog -Message "Recovery attempt: HTTP health is unavailable on 127.0.0.1:$Port."

if (Test-WebSearchPortOpen -Port $Port) {
    $message = "Recovery skipped: port $Port accepts local TCP connections, but WebSearch health is unavailable."
    Write-WebSearchOperationalLog -Message $message
    throw $message
}

try {
    Write-WebSearchOperationalLog -Message "Recovery attempt: port $Port is free; launching WebSearch."
    & (Join-Path $PSScriptRoot 'Start-WebSearch.ps1') -ConfigPath $ConfigPath -Port $Port -Version $Version
    Write-WebSearchOperationalLog -Message "Recovery started WebSearch on 127.0.0.1:$Port."
}
catch {
    Write-WebSearchOperationalLog -Message "Recovery failed on port ${Port}: $($_.Exception.Message)"
    throw
}
