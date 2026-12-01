# Phase 1 preflight only. Queries system state; no install, pull, service start,
# process stop, environment change, firewall change, or file deletion.
# Output is JSON. An error is not equivalent to an empty successful result.
$phase1Results = [ordered]@{
    captured_at = (Get-Date -Format o)
    mode = 'read-only preflight; deployment not performed'
}

function Invoke-Phase1ReadCheck {
    param([scriptblock]$Query)
    try {
        $ErrorActionPreference = 'Stop'
        $items = @(& $Query)
        return [ordered]@{ status = 'ok'; items = $items }
    } catch {
        return [ordered]@{ status = 'error'; message = $_.Exception.Message }
    }
}

$phase1Results.commands = Invoke-Phase1ReadCheck {
    @(Get-Command ollama -CommandType Application -ErrorAction SilentlyContinue) |
        Select-Object Name, Source, Version
}
$phase1Results.common_files = Invoke-Phase1ReadCheck {
    foreach ($candidate in @(
        "$env:LOCALAPPDATA\Programs\Ollama\ollama.exe",
        "$env:ProgramFiles\Ollama\ollama.exe"
    )) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            $file = Get-Item -LiteralPath $candidate
            [pscustomobject]@{ path = $file.FullName; exists = $true; version = $file.VersionInfo.FileVersion }
        } else {
            [pscustomobject]@{ path = $candidate; exists = $false; version = $null }
        }
    }
}
$phase1Results.registered_installations = Invoke-Phase1ReadCheck {
    foreach ($root in @(
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'
    )) {
        if (Test-Path -LiteralPath $root) {
            Get-ChildItem -LiteralPath $root | Get-ItemProperty |
                Where-Object { $_.DisplayName -match 'Ollama' } |
                Select-Object DisplayName, DisplayVersion, InstallLocation, Publisher
        }
    }
}
$phase1Results.processes = Invoke-Phase1ReadCheck {
    Get-Process | Where-Object { $_.ProcessName -match 'ollama' } |
        Select-Object ProcessName, Id, Path
}
$phase1Results.services = Invoke-Phase1ReadCheck {
    Get-CimInstance Win32_Service |
        Where-Object { $_.Name -match 'ollama' -or $_.DisplayName -match 'ollama' -or $_.PathName -match 'ollama' } |
        Select-Object Name, DisplayName, State, StartMode, PathName
}
$phase1Results.listeners_11434 = Invoke-Phase1ReadCheck {
    Get-NetTCPConnection -State Listen | Where-Object { $_.LocalPort -eq 11434 } |
        Select-Object LocalAddress, LocalPort, OwningProcess
}
$phase1Results.startup_entries = Invoke-Phase1ReadCheck {
    Get-CimInstance Win32_StartupCommand |
        Where-Object { $_.Name -match 'ollama' -or $_.Command -match 'ollama' } |
        Select-Object Name, Location, User
}
$phase1Results.environment_settings = Invoke-Phase1ReadCheck {
    foreach ($name in @(
        'OLLAMA_MODELS', 'OLLAMA_HOST', 'OLLAMA_NO_CLOUD', 'OLLAMA_VULKAN',
        'OLLAMA_MAX_LOADED_MODELS', 'OLLAMA_NUM_PARALLEL', 'OLLAMA_CONTEXT_LENGTH',
        'OLLAMA_LLM_LIBRARY', 'GGML_VK_VISIBLE_DEVICES'
    )) {
        [pscustomobject]@{
            name = $name
            process_value = [Environment]::GetEnvironmentVariable($name, 'Process')
            user_value = [Environment]::GetEnvironmentVariable($name, 'User')
            machine_value = [Environment]::GetEnvironmentVariable($name, 'Machine')
        }
    }
}
$phase1Results.model_volume = Invoke-Phase1ReadCheck {
    Get-Volume -DriveLetter D | Select-Object DriveLetter, FileSystem, SizeRemaining, HealthStatus
}
$phase1Results.model_directory = Invoke-Phase1ReadCheck {
    $candidate = 'D:\AI\models\ollama'
    if (Test-Path -LiteralPath $candidate) {
        Get-Item -LiteralPath $candidate | Select-Object FullName, PSIsContainer, Attributes, LinkType, Target
    } else {
        [pscustomobject]@{ path = $candidate; exists = $false }
    }
}
$phase1Results.config_file_metadata = Invoke-Phase1ReadCheck {
    $candidate = Join-Path $env:USERPROFILE '.ollama\server.json'
    if (Test-Path -LiteralPath $candidate -PathType Leaf) {
        Get-Item -LiteralPath $candidate | Select-Object FullName, Length, LastWriteTime
        Get-FileHash -LiteralPath $candidate -Algorithm SHA256 | Select-Object Path, Algorithm, Hash
    } else {
        [pscustomobject]@{ path = $candidate; exists = $false }
    }
}
$phase1Results | ConvertTo-Json -Depth 8
