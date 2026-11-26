if ($PSVersionTable.PSVersion.Major -lt 7) {
    throw 'Run WebSearch maintenance scripts with PowerShell 7 (pwsh.exe).'
}

Set-StrictMode -Version Latest

$script:WebSearchProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$script:WebSearchRuntimeRoot = Join-Path $script:WebSearchProjectRoot 'runtime'
$script:WebSearchCredentialVariables = @(
    'BAIDU_SK',
    'TAVILY_SK',
    'EXA_API_KEY',
    'ANYSEARCH_API_KEY',
    'DOUBAO_SEARCH_API_KEY',
    'ASK_ECHO_SEARCH_INFINITY_API_KEY',
    'VOLCENGINE_SEARCH_API_KEY',
    'SEMANTIC_SCHOLAR_API_KEY',
    'OPENALEX_API_KEY',
    'JINA_API_KEY',
    'MINERU_TOKEN',
    'GITHUB_TOKEN',
    'HTTP_PROXY',
    'HTTPS_PROXY',
    'ALL_PROXY',
    'WEBSEARCH_TOKEN'
)

function Get-WebSearchVersion {
    param([string]$Version)

    if ($Version) {
        if ($Version -notmatch '^v?\d+\.\d+\.\d+(?:\+local\.[A-Za-z0-9]+(?:[.-][A-Za-z0-9]+)*)?$') {
            throw "Expected a release version or a +local build version; received '$Version'."
        }
        if ($Version.StartsWith('v')) { return $Version }
        return "v$Version"
    }

    $versionFile = Join-Path $script:WebSearchRuntimeRoot 'active-version.txt'
    if (-not (Test-Path -LiteralPath $versionFile)) {
        throw "Missing active version marker: $versionFile"
    }
    $active = (Get-Content -Raw -LiteralPath $versionFile).Trim()
    if ($active -notmatch '^v\d+\.\d+\.\d+(?:\+local\.[A-Za-z0-9]+(?:[.-][A-Za-z0-9]+)*)?$') {
        throw "Invalid active version marker: $versionFile"
    }
    return $active
}

function Get-WebSearchBinaryPath {
    param([string]$Version)

    $versionTag = Get-WebSearchVersion -Version $Version
    $path = Join-Path $script:WebSearchRuntimeRoot "bin\$versionTag\websearch-mcpserver-windows-amd64.exe"
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "WebSearch executable is missing: $path"
    }
    return (Resolve-Path -LiteralPath $path).Path
}

function Get-WebSearchPowerShellPath {
    $path = Join-Path $script:WebSearchRuntimeRoot 'bin\pwsh-7.6.9\pwsh.exe'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "Project-managed PowerShell 7.6.9 is missing: $path"
    }
    return (Resolve-Path -LiteralPath $path).Path
}

function Import-WebSearchUserEnvironment {
    $userEnvironment = [Environment]::GetEnvironmentVariables([EnvironmentVariableTarget]::User)
    # The active container has no NO_PROXY entry; do not inherit a Windows-only
    # bypass list into the native process and change its upstream routing.
    Remove-Item -Path 'Env:NO_PROXY' -ErrorAction SilentlyContinue
    foreach ($name in $script:WebSearchCredentialVariables) {
        $value = $userEnvironment[$name]
        if ([string]::IsNullOrEmpty([string]$value)) {
            Remove-Item -Path "Env:$name" -ErrorAction SilentlyContinue
        }
        else {
            Set-Item -Path "Env:$name" -Value ([string]$value)
        }
    }

    # Compose injects APP_JINA.API_KEY from the existing JINA_API_KEY user variable.
    # Keep that same Viper override for the native process without writing another secret copy.
    $jinaKey = $userEnvironment['JINA_API_KEY']
    if ([string]::IsNullOrEmpty([string]$jinaKey)) {
        Remove-Item -Path 'Env:APP_JINA.API_KEY' -ErrorAction SilentlyContinue
    }
    else {
        Set-Item -Path 'Env:APP_JINA.API_KEY' -Value ([string]$jinaKey)
    }

    $qpdfRoot = Join-Path $script:WebSearchRuntimeRoot 'bin\qpdf-12.4.2'
    if (Test-Path -LiteralPath $qpdfRoot) {
        $qpdf = Get-ChildItem -LiteralPath $qpdfRoot -Filter 'qpdf.exe' -File -Recurse | Select-Object -First 1
        if ($qpdf) {
            $env:PATH = "$($qpdf.DirectoryName);$env:PATH"
        }
    }
}

function Test-WebSearchHealth {
    param([int]$Port = 8348)

    $handler = $null
    $client = $null
    try {
        # Windows PowerShell 5.1 does not eagerly load System.Net.Http on every host.
        Add-Type -AssemblyName System.Net.Http -ErrorAction Stop
        $handler = [System.Net.Http.HttpClientHandler]::new()
        $handler.UseProxy = $false
        $client = [System.Net.Http.HttpClient]::new($handler)
        $client.Timeout = [TimeSpan]::FromSeconds(3)
        $response = $client.GetAsync("http://127.0.0.1:$Port/__admin/health").GetAwaiter().GetResult()
        return [int]$response.StatusCode -eq 200
    }
    catch {
        return $false
    }
    finally {
        if ($client) { $client.Dispose() }
        if ($handler) { $handler.Dispose() }
    }
}

function Get-WebSearchListeners {
    param([int]$Port = 8348)

    @(Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue)
}

function Get-WebSearchStopRequestPath {
    param([int]$Port = 8348)

    # Preserve the existing maintenance marker for the default instance.
    $name = if ($Port -eq 8348) { 'stop.request' } else { "stop-$Port.request" }
    return Join-Path $script:WebSearchRuntimeRoot "logs\$name"
}

function Test-WebSearchPortOpen {
    param([int]$Port = 8348)

    $client = $null
    try {
        $client = [System.Net.Sockets.TcpClient]::new()
        $connect = $client.ConnectAsync([System.Net.IPAddress]::Loopback, $Port)
        return $connect.Wait(500) -and $client.Connected
    }
    catch {
        return $false
    }
    finally {
        if ($client) { $client.Dispose() }
    }
}

function Write-WebSearchOperationalLog {
    param([Parameter(Mandatory)][string]$Message)

    $logPath = Join-Path $script:WebSearchRuntimeRoot 'logs\recovery.log'
    $logDirectory = Split-Path -Parent $logPath
    New-Item -ItemType Directory -Path $logDirectory -Force | Out-Null
    $line = "{0:o} {1}{2}" -f [DateTimeOffset]::Now, $Message, [Environment]::NewLine
    [IO.File]::AppendAllText($logPath, $line, [Text.UTF8Encoding]::new($false))
}
