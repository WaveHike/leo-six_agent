# Windows PowerShell 5.1+. Run normally, not as Administrator, and do not dot-source.
# Uses the official Windows native ZIP to avoid installer cleanup/startup actions.
# Install: backup -> recheck -> official digest-verified download -> new directory.
# Serve: backup -> process-only environment -> foreground CPU-intended service.
# No deletion, persistent environment writes, PATH edits, driver installs or WSL edits.
[CmdletBinding()]
param([Parameter(Mandatory = $true)][ValidateSet('Install', 'Serve')][string]$Mode)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$phase1ModelDir = 'D:\AI\models\ollama'
$phase1ReportDir = Join-Path (Split-Path -Parent $PSScriptRoot) 'reports'
$phase1StatePath = Join-Path $phase1ReportDir 'phase1_windows_deployment.json'
$phase1Variables = @(
    'OLLAMA_MODELS', 'OLLAMA_HOST', 'OLLAMA_NO_CLOUD', 'OLLAMA_VULKAN',
    'OLLAMA_MAX_LOADED_MODELS', 'OLLAMA_NUM_PARALLEL', 'OLLAMA_CONTEXT_LENGTH',
    'OLLAMA_LLM_LIBRARY', 'GGML_VK_VISIBLE_DEVICES'
)

function Write-NewPhase1Json {
    param([string]$Path, [object]$Value)
    $stream = [IO.File]::Open($Path, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes(($Value | ConvertTo-Json -Depth 12))
        $stream.Write($bytes, 0, $bytes.Length)
    } finally { $stream.Dispose() }
}

function Assert-Phase1OrdinaryDirectory {
    param([string]$Path)
    $cursor = [IO.Path]::GetFullPath($Path)
    while ($cursor) {
        if (Test-Path -LiteralPath $cursor) {
            $item = Get-Item -LiteralPath $cursor -Force
            if (-not $item.PSIsContainer -or
                ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                throw "Expected a normal directory (no junction/symlink/file): $cursor"
            }
        }
        $parent = [IO.Directory]::GetParent($cursor)
        if ($null -eq $parent) { break }
        $cursor = $parent.FullName
    }
}

function Assert-Phase1Idle {
    $running = @(Get-Process | Where-Object { $_.ProcessName -match 'ollama|llama-server' })
    $listening = @(Get-NetTCPConnection -State Listen | Where-Object { $_.LocalPort -eq 11434 })
    if ($running.Count -or $listening.Count) {
        throw 'An Ollama/llama-server process or port 11434 listener exists. Stop here and inspect it; no process was terminated.'
    }
}

function New-Phase1Snapshot {
    param([string]$RunDirectory)
    $envRows = foreach ($name in $phase1Variables) {
        [pscustomobject]@{
            name = $name
            process_value = [Environment]::GetEnvironmentVariable($name, 'Process')
            user_value = [Environment]::GetEnvironmentVariable($name, 'User')
            machine_value = [Environment]::GetEnvironmentVariable($name, 'Machine')
        }
    }
    $config = Join-Path $env:USERPROFILE '.ollama\server.json'
    $configExists = Test-Path -LiteralPath $config -PathType Leaf
    $snapshot = [ordered]@{
        captured_at = (Get-Date -Format o)
        operation = $Mode
        environment = @($envRows)
        config_path = $config
        config_exists = $configExists
        model_directory_existed = (Test-Path -LiteralPath $phase1ModelDir)
        persistent_configuration_writes_planned = $false
    }
    if ($configExists) {
        [IO.File]::Copy($config, (Join-Path $RunDirectory 'server.json.backup'), $false)
        $snapshot.config_sha256 = (Get-FileHash -LiteralPath $config -Algorithm SHA256).Hash
    }
    Write-NewPhase1Json (Join-Path $RunDirectory 'before.json') $snapshot
    return $snapshot
}

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = [Security.Principal.WindowsPrincipal]::new($identity)
if ($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Use a normal, non-administrator PowerShell. Elevation is not needed for this deployment.'
}
$volume = Get-Volume -DriveLetter D
if ($volume.FileSystem -ne 'NTFS' -or $volume.HealthStatus -ne 'Healthy') {
    throw 'D: must be a healthy NTFS volume. No disk changes were made.'
}
Assert-Phase1OrdinaryDirectory $phase1ReportDir
Assert-Phase1OrdinaryDirectory 'D:\AI'
Assert-Phase1OrdinaryDirectory $phase1ModelDir
Assert-Phase1Idle

if ($Mode -eq 'Install') {
    if (Test-Path -LiteralPath $phase1StatePath) {
        throw 'A deployment record already exists. Use Serve for that deployment, or inspect it before another installation.'
    }
    $commands = @(Get-Command ollama -CommandType Application -ErrorAction SilentlyContinue)
    $services = @(Get-CimInstance Win32_Service | Where-Object {
        $_.Name -match 'ollama' -or $_.DisplayName -match 'ollama' -or $_.PathName -match 'ollama'
    })
    $registered = @(foreach ($key in @(
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'
    )) {
        if (Test-Path -LiteralPath $key) {
            Get-ChildItem -LiteralPath $key | Get-ItemProperty | Where-Object { $_.DisplayName -match 'Ollama' }
        }
    })
    $commonFiles = @("$env:LOCALAPPDATA\Programs\Ollama\ollama.exe", "$env:ProgramFiles\Ollama\ollama.exe")
    $existingFiles = @($commonFiles | Where-Object { Test-Path -LiteralPath $_ })
    if ($commands.Count -or $services.Count -or $registered.Count -or $existingFiles.Count) {
        throw 'An existing Ollama installation/service was found. No reinstall will be attempted.'
    }
    if ($volume.SizeRemaining -lt 15GB) { throw 'Less than the planned 15 GiB free-space reserve on D:.' }
} else {
    if (-not (Test-Path -LiteralPath $phase1StatePath -PathType Leaf)) {
        throw 'No deployment record. Run Install first and inspect its result.'
    }
}

$phase1RunId = (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [Guid]::NewGuid().ToString('N').Substring(0, 8)
$phase1RunRoot = Join-Path $phase1ReportDir ('phase1_runs\' + $phase1RunId)
Assert-Phase1OrdinaryDirectory $phase1RunRoot
New-Item -ItemType Directory -Path $phase1RunRoot | Out-Null
$phase1Snapshot = New-Phase1Snapshot $phase1RunRoot
Write-Host "Configuration snapshot saved BEFORE changes: $phase1RunRoot\before.json"

if ($Mode -eq 'Install') {
    $headers = @{ 'User-Agent' = 'personal-agent-local-deployment'; 'Accept' = 'application/vnd.github+json' }
    $release = Invoke-RestMethod -Uri 'https://api.github.com/repos/ollama/ollama/releases/latest' -Headers $headers -TimeoutSec 60
    if ($release.draft -or $release.prerelease -or $release.tag_name -notmatch '^v[0-9]+\.[0-9]+\.[0-9]+([.-][A-Za-z0-9.]+)?$') {
        throw 'Unexpected release metadata; no package will be installed.'
    }
    $assets = @($release.assets | Where-Object { $_.name -eq 'ollama-windows-amd64.zip' })
    if ($assets.Count -ne 1 -or $assets[0].digest -notmatch '^sha256:[0-9a-fA-F]{64}$') {
        throw 'Official Windows ZIP or official SHA-256 digest is unavailable. Stop for review; do not skip integrity verification.'
    }
    $asset = $assets[0]
    $url = [Uri]$asset.browser_download_url
    $expectedPath = '/ollama/ollama/releases/download/' + $release.tag_name + '/ollama-windows-amd64.zip'
    if ($url.Scheme -ne 'https' -or $url.Host -ne 'github.com' -or $url.AbsolutePath -ne $expectedPath) {
        throw 'Unexpected asset download location.'
    }
    $installDir = 'D:\AI\apps\ollama\' + $release.tag_name
    Assert-Phase1OrdinaryDirectory $installDir
    if (Test-Path -LiteralPath $installDir) { throw "Directory already exists; no overwrite: $installDir" }
    $downloadDir = 'D:\AI\downloads\ollama\' + $phase1RunId
    Assert-Phase1OrdinaryDirectory $downloadDir
    New-Item -ItemType Directory -Path $downloadDir | Out-Null
    $archivePath = Join-Path $downloadDir $asset.name
    Write-NewPhase1Json (Join-Path $phase1RunRoot 'official-release.json') ([ordered]@{
        tag = $release.tag_name; url = $asset.browser_download_url
        digest = $asset.digest; size = $asset.size; release_page = $release.html_url
    })
    Write-Host "Downloading official Windows native package $($release.tag_name); model download is a later step."
    Invoke-WebRequest -UseBasicParsing -Uri $url.AbsoluteUri -OutFile $archivePath -TimeoutSec 3600
    $hash = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($hash -ne $asset.digest.Substring(7).ToLowerInvariant()) {
        throw 'Archive SHA-256 mismatch. File retained for investigation; no extraction/execution occurred.'
    }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [IO.Compression.ZipFile]::OpenRead($archivePath)
    try {
        $root = [IO.Path]::GetFullPath($installDir).TrimEnd('\') + '\'
        $seen = @{}
        [long]$expandedBytes = 0
        foreach ($entry in $archive.Entries) {
            $name = $entry.FullName.Replace('/', '\')
            if ([IO.Path]::IsPathRooted($name) -or $name.Contains(':')) { throw 'Unsafe absolute/stream path in archive.' }
            $dest = [IO.Path]::GetFullPath([IO.Path]::Combine($root, $name))
            if (-not $dest.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { throw 'Archive path escapes installation root.' }
            if ($seen.ContainsKey($dest)) { throw 'Duplicate archive destination.' }
            $seen[$dest] = $true
            $expandedBytes += $entry.Length
        }
        if ((Get-Volume -DriveLetter D).SizeRemaining -lt ($expandedBytes + 15GB)) {
            throw 'Insufficient free space for extraction plus the model reserve.'
        }
    } finally { $archive.Dispose() }
    # ExtractToDirectory refuses to overwrite files; target must still be absent.
    if (Test-Path -LiteralPath $installDir) { throw 'Installation target appeared during download; stopped.' }
    [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($installDir)) | Out-Null
    [IO.Compression.ZipFile]::ExtractToDirectory($archivePath, $installDir)
    $exe = Join-Path $installDir 'ollama.exe'
    if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { throw 'Unexpected package layout: ollama.exe not at root.' }
    if (-not (Test-Path -LiteralPath $phase1ModelDir)) {
        New-Item -ItemType Directory -Path $phase1ModelDir | Out-Null
    }
    $state = [ordered]@{
        created_at = (Get-Date -Format o); distribution = 'official-windows-native-zip'
        release_tag = $release.tag_name; executable = $exe
        executable_sha256 = (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash
        archive_sha256 = $hash; archive = $archivePath; models = $phase1ModelDir
        evidence_directory = $phase1RunRoot; runtime_version = $null
        model_downloaded = $false; cpu_backend_verified = $false
    }
    Write-NewPhase1Json $phase1StatePath $state
    $state | ConvertTo-Json -Depth 6
    Write-Host 'Package extracted and hash-verified. Runtime/API/model tests have NOT run.'
    Write-Host "Next, keep this window open: & '$PSCommandPath' -Mode Serve"
    return
}

$state = Get-Content -LiteralPath $phase1StatePath -Raw | ConvertFrom-Json
$exe = [IO.Path]::GetFullPath([string]$state.executable)
if (-not $exe.StartsWith('D:\AI\apps\ollama\', [StringComparison]::OrdinalIgnoreCase) -or
    [IO.Path]::GetFileName($exe) -ne 'ollama.exe' -or $state.models -ne $phase1ModelDir) {
    throw 'Unexpected deployment record paths.'
}
Assert-Phase1OrdinaryDirectory ([IO.Path]::GetDirectoryName($exe))
if ((Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash -ne $state.executable_sha256) {
    throw 'Executable hash differs from the verified deployment record.'
}
if (-not (Test-Path -LiteralPath $phase1ModelDir -PathType Container)) { throw 'Model directory is missing.' }
if (-not [string]::IsNullOrEmpty([Environment]::GetEnvironmentVariable('OLLAMA_LLM_LIBRARY', 'Process'))) {
    throw 'An existing library override needs review before the CPU baseline.'
}
$settings = [ordered]@{
    OLLAMA_MODELS = $phase1ModelDir; OLLAMA_HOST = '127.0.0.1:11434'
    OLLAMA_NO_CLOUD = '1'; OLLAMA_VULKAN = '0'; OLLAMA_MAX_LOADED_MODELS = '1'
    OLLAMA_NUM_PARALLEL = '1'; OLLAMA_CONTEXT_LENGTH = '4096'
}
$logPath = Join-Path $phase1RunRoot 'server.log'
Write-NewPhase1Json (Join-Path $phase1RunRoot 'intended-service-settings.json') $settings
Write-Host "Starting dedicated service. Keep this window open. Log: $logPath"
Write-Host 'Only this PowerShell process and its child receive these values; originals restore on normal exit.'
Write-Host 'CPU is intended, NOT yet verified. Do not enable Vulkan/SYCL/OpenVINO or open the tray app.'
try {
    foreach ($name in $settings.Keys) { [Environment]::SetEnvironmentVariable($name, $settings[$name], 'Process') }
    # Windows PowerShell treats native stderr as ErrorRecord; Ollama logs to stderr.
    $ErrorActionPreference = 'Continue'
    & $exe serve 2>&1 | Tee-Object -FilePath $logPath
    $phase1ExitCode = $LASTEXITCODE
    if ($phase1ExitCode -ne 0) { Write-Warning "Ollama exited with code $phase1ExitCode. Inspect the saved log." }
} finally {
    foreach ($row in $phase1Snapshot.environment) {
        if ($settings.Contains($row.name)) {
            [Environment]::SetEnvironmentVariable($row.name, $row.process_value, 'Process')
        }
    }
}
