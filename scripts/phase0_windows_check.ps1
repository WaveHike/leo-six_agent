# Read-only phase 0A/0B checks. No installation, configuration changes or model loads.
# Run in an ordinary Windows PowerShell terminal.
$ErrorActionPreference = 'Continue'
Write-Output ('Captured at: ' + (Get-Date -Format o))
Write-Output 'Phase 0A - Windows host'
Get-CimInstance Win32_OperatingSystem |
  Select-Object Caption, Version, BuildNumber,
    @{N='TotalGiB';E={[math]::Round($_.TotalVisibleMemorySize / 1MB, 2)}},
    @{N='FreeGiB';E={[math]::Round($_.FreePhysicalMemory / 1MB, 2)}} | Format-List
Get-CimInstance Win32_Processor |
  Select-Object Name, NumberOfCores, NumberOfLogicalProcessors | Format-List
Get-CimInstance Win32_PhysicalMemory |
  Select-Object Capacity, Speed, Manufacturer | Format-List
Get-CimInstance Win32_VideoController |
  Select-Object Name, DriverVersion, AdapterRAM | Format-List
Get-PnpDevice -PresentOnly |
  Where-Object { $_.FriendlyName -match 'Intel.*(Arc|AI Boost|NPU)' } |
  Select-Object Class, FriendlyName, Status | Format-List
Get-Volume | Where-Object DriveLetter |
  Select-Object DriveLetter, FileSystem, Size, SizeRemaining | Format-List
Get-Partition -DriveLetter D | Get-Disk |
  Select-Object Number, FriendlyName, BusType, Size | Format-List
wsl --version
wsl --status
wsl --list --verbose
Get-Command ollama, python, git, docker -ErrorAction SilentlyContinue |
  Select-Object Name, Source | Format-List
Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss' |
  Get-ItemProperty | Select-Object DistributionName, BasePath | Format-List

Write-Output 'Existing Ollama CLI (query only, no model loading)'
$phase0Ollama = Get-Command ollama -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if ($phase0Ollama) {
    if ([string]::IsNullOrWhiteSpace($env:OLLAMA_HOST) -or
        $env:OLLAMA_HOST -match '^(https?://)?(localhost|127\.0\.0\.1|\[::1\])(:[0-9]+)?/?$') {
        & $phase0Ollama.Source --version
        & $phase0Ollama.Source list
        & $phase0Ollama.Source ps
    } else {
        Write-Output 'OLLAMA_HOST is not an explicit loopback address; remote queries skipped.'
    }
} else {
    Write-Output 'Ollama CLI not found in PATH; custom installation remains unverified.'
}
Write-Output 'Phase 0B - normal Ubuntu terminal context'
$checkPath = Join-Path $PSScriptRoot 'phase0_wsl_check.sh'
$linuxPath = wsl.exe --distribution Ubuntu -- wslpath -u ($checkPath.Replace('\','/'))
if ($LASTEXITCODE -ne 0 -or -not $linuxPath) { throw 'Cannot resolve WSL check path.' }
wsl.exe --distribution Ubuntu -- bash --noprofile --norc "$linuxPath"
