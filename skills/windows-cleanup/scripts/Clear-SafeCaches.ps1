[CmdletBinding()]
param(
    [switch]$Execute,
    [string[]]$Targets = @('Tier1'),
    [string[]]$ExcludePaths = @(),
    [switch]$Json
)

$ErrorActionPreference = 'SilentlyContinue'
$dummyDst = Join-Path $env:TEMP '_wd_empty_probe'
$isDryRun = -not $Execute

function Get-FastDirBytes {
    param([string]$Path)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return [int64]0 }
    $out = robocopy $Path $dummyDst /L /S /XJ /BYTES /NFL /NDL /NJH /R:0 /W:0 2>$null
    $line = $out | Select-String 'Bytes :' | Select-Object -First 1
    if ($line -and $line.ToString() -match 'Bytes\s*:\s*(\d+)') {
        return [int64]$Matches[1]
    }
    return [int64]0
}

function Expand-UserPath {
    param([string]$Path)
    if (-not $Path) { return $null }
    return [Environment]::ExpandEnvironmentVariables($Path)
}

function Get-BlockedPaths {
    param([string[]]$ExtraExcludes)
    $blocked = New-Object System.Collections.ArrayList
    foreach ($sys in @('C:\', 'C:\Windows', 'C:\Program Files', 'C:\Program Files (x86)', 'C:\Users', $HOME)) {
        if ($sys) { [void]$blocked.Add($sys.TrimEnd('\').ToLowerInvariant()) }
    }
    $cfgPath = Join-Path $HOME '.windows-doctor.json'
    if (Test-Path -LiteralPath $cfgPath) {
        try {
            $cfg = Get-Content -LiteralPath $cfgPath -Raw | ConvertFrom-Json
            if ($cfg -and $cfg.protectedPaths) {
                foreach ($p in @($cfg.protectedPaths)) {
                    $exp = Expand-UserPath ([string]$p)
                    if ($exp) { [void]$blocked.Add($exp.TrimEnd('\').ToLowerInvariant()) }
                }
            }
        } catch {
            # Ignore invalid optional config
        }
    }
    foreach ($ep in @($ExtraExcludes)) {
        $exp = Expand-UserPath $ep
        if ($exp) { [void]$blocked.Add($exp.TrimEnd('\').ToLowerInvariant()) }
    }
    return @($blocked)
}

function Test-CanTouchPath {
    param([string]$Path, [string[]]$BlockedExactAndRoots)
    if (-not $Path) { return $false }
    $norm = $Path.TrimEnd('\').ToLowerInvariant()
    foreach ($b in @('c:', 'c:\windows', 'c:\program files', 'c:\program files (x86)', 'c:\users', $HOME.TrimEnd('\').ToLowerInvariant())) {
        if ($norm -eq $b) { return $false }
    }
    $cfgPath = Join-Path $HOME '.windows-doctor.json'
    if (Test-Path -LiteralPath $cfgPath) {
        try {
            $cfg = Get-Content -LiteralPath $cfgPath -Raw | ConvertFrom-Json
            if ($cfg -and $cfg.protectedPaths) {
                foreach ($p in @($cfg.protectedPaths)) {
                    $exp = (Expand-UserPath ([string]$p)).TrimEnd('\').ToLowerInvariant()
                    if ($norm -eq $exp -or $norm.StartsWith($exp + '\')) { return $false }
                }
            }
        } catch {
            # Ignore invalid optional config
        }
    }
    foreach ($ep in @($ExcludePaths)) {
        $exp = (Expand-UserPath $ep).TrimEnd('\').ToLowerInvariant()
        if ($norm -eq $exp -or $norm.StartsWith($exp + '\')) { return $false }
    }
    return $true
}

function Get-BrowserProfiles {
    param([string]$UserDataRoot)
    if (-not (Test-Path -LiteralPath $UserDataRoot)) { return @() }
    return @(Get-ChildItem -LiteralPath $UserDataRoot -Directory -Force | Where-Object { $_.Name -eq 'Default' -or $_.Name -like 'Profile *' })
}

$blocked = Get-BlockedPaths -ExtraExcludes $ExcludePaths
$requested = @($Targets | ForEach-Object { $_.ToLowerInvariant().Trim() })
$includeTier1 = ($requested -contains 'tier1')

$actions = New-Object System.Collections.ArrayList

function Clear-PathEntry {
    param([string]$Id, [string]$Path, [switch]$RemoveDirectory)
    if (-not (Test-Path -LiteralPath $Path)) { return }
    if (-not (Test-CanTouchPath -Path $Path -BlockedExactAndRoots $blocked)) {
        [void]$actions.Add([PSCustomObject]@{ Id = $Id; Path = $Path; Status = 'BlockedByProtection'; BeforeMB = 0; FreedMB = 0 })
        return
    }
    $beforeBytes = Get-FastDirBytes -Path $Path
    $beforeMB = [math]::Round($beforeBytes / 1MB, 1)
    if ($beforeBytes -eq 0 -and -not $RemoveDirectory) { return }
    if ($isDryRun) {
        [void]$actions.Add([PSCustomObject]@{ Id = $Id; Path = $Path; Status = 'DryRun'; BeforeMB = $beforeMB; FreedMB = 0 })
        return
    }
    if ($RemoveDirectory) {
        Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue
    } else {
        Get-ChildItem -LiteralPath $Path -Force -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
    }
    $afterBytes = if (Test-Path -LiteralPath $Path) { Get-FastDirBytes -Path $Path } else { [int64]0 }
    $freedMB = [math]::Round([math]::Max(0, $beforeBytes - $afterBytes) / 1MB, 1)
    [void]$actions.Add([PSCustomObject]@{ Id = $Id; Path = $Path; Status = 'Cleaned'; BeforeMB = $beforeMB; FreedMB = $freedMB })
}

$driveBefore = Get-PSDrive -Name C -ErrorAction SilentlyContinue
$freeBeforeGB = if ($driveBefore) { [math]::Round($driveBefore.Free / 1GB, 2) } else { $null }

# Tier 1 definitions
$tier1Map = @(
    @{ Id = 'npm-cache';      Path = "$env:LOCALAPPDATA\npm-cache" },
    @{ Id = 'yarn-cache';     Path = "$env:LOCALAPPDATA\Yarn\Cache" },
    @{ Id = 'pnpm-cache';     Path = "$env:LOCALAPPDATA\pnpm-cache" },
    @{ Id = 'pip-cache';      Path = "$env:LOCALAPPDATA\pip\Cache" },
    @{ Id = 'uv-cache';       Path = "$env:LOCALAPPDATA\uv\cache" },
    @{ Id = 'nuget-cache';    Path = "$env:LOCALAPPDATA\NuGet\v3-cache" },
    @{ Id = 'gradle-cache';   Path = "$env:USERPROFILE\.gradle\caches" },
    @{ Id = 'gradle-tmp';     Path = "$env:USERPROFILE\.gradle\.tmp" },
    @{ Id = 'go-build-cache'; Path = "$env:LOCALAPPDATA\go-build" },
    @{ Id = 'crashdumps';     Path = "$env:LOCALAPPDATA\CrashDumps" },
    @{ Id = 'temp';           Path = "$env:LOCALAPPDATA\Temp" },
    @{ Id = 'user-temp';      Path = "$env:LOCALAPPDATA\Temp" },
    @{ Id = 'wer-reports';    Path = "$env:LOCALAPPDATA\Microsoft\Windows\WER" },
    @{ Id = 'nvidia-dxcache'; Path = "$env:LOCALAPPDATA\NVIDIA\DXCache" },
    @{ Id = 'nvidia-glcache'; Path = "$env:LOCALAPPDATA\NVIDIA\GLCache" },
    @{ Id = 'amd-dxcache';    Path = "$env:LOCALAPPDATA\AMD\DxCache" },
    @{ Id = 'chrome-temp';    Path = "$env:LOCALAPPDATA\Google\chromeTemp" }
)

$seenPaths = @{}
foreach ($item in $tier1Map) {
    if ($includeTier1 -or ($requested -contains $item.Id)) {
        $pKey = $item.Path.ToLowerInvariant()
        if (-not $seenPaths.ContainsKey($pKey)) {
            $seenPaths[$pKey] = $true
            $rmDir = ($item.Id -eq 'chrome-temp')
            Clear-PathEntry -Id $item.Id -Path $item.Path -RemoveDirectory:$rmDir
        }
    }
}

# Browser pure caches (Tier 1)
$browsers = @(
    @{ Id = 'chrome-cache'; SwId = 'chrome-sw-cache'; OptId = 'chrome-optguide'; Root = "$env:LOCALAPPDATA\Google\Chrome\User Data" },
    @{ Id = 'edge-cache';   SwId = 'edge-sw-cache';   OptId = 'edge-optguide';   Root = "$env:LOCALAPPDATA\Microsoft\Edge\User Data" },
    @{ Id = 'brave-cache';  SwId = 'brave-sw-cache';  OptId = 'brave-optguide';  Root = "$env:LOCALAPPDATA\BraveSoftware\Brave-Browser\User Data" }
)
$cacheSubs = @('Cache', 'Code Cache', 'GPUCache', 'DawnCache', 'DawnGraphiteCache', 'DawnWebGPUCache')
$topSubs = @('component_crx_cache', 'GrShaderCache', 'ShaderCache', 'GraphiteDawnCache')

foreach ($br in $browsers) {
    if ($includeTier1 -or ($requested -contains 'browser-cache') -or ($requested -contains $br.Id)) {
        foreach ($prof in (Get-BrowserProfiles -UserDataRoot $br.Root)) {
            foreach ($sub in $cacheSubs) {
                Clear-PathEntry -Id $br.Id -Path (Join-Path $prof.FullName $sub)
            }
        }
        foreach ($ts in $topSubs) {
            Clear-PathEntry -Id $br.Id -Path (Join-Path $br.Root $ts)
        }
    }
    # Explicit Tier 2 opt-in browser targets
    if ($requested -contains $br.SwId) {
        foreach ($prof in (Get-BrowserProfiles -UserDataRoot $br.Root)) {
            Clear-PathEntry -Id $br.SwId -Path (Join-Path $prof.FullName 'Service Worker\CacheStorage')
        }
    }
    if ($requested -contains $br.OptId) {
        Clear-PathEntry -Id $br.OptId -Path (Join-Path $br.Root 'OptGuideOnDeviceModel') -RemoveDirectory
    }
}

# Explicit Tier 2 opt-in: old-android-studio (always keeps newest)
if ($requested -contains 'old-android-studio') {
    $gRoot = "$env:LOCALAPPDATA\Google"
    if (Test-Path -LiteralPath $gRoot) {
        $asDirs = @(Get-ChildItem -LiteralPath $gRoot -Directory -Force | Where-Object { $_.Name -match '^AndroidStudio\d' } | Sort-Object Name)
        if ($asDirs.Count -gt 1) {
            foreach ($old in ($asDirs | Select-Object -First ($asDirs.Count - 1))) {
                Clear-PathEntry -Id 'old-android-studio' -Path $old.FullName -RemoveDirectory
            }
        }
    }
}

# Explicit Tier 2 opt-in: drivefs-cache (refuses if GoogleDriveFS is running)
if ($requested -contains 'drivefs-cache') {
    $dfsRunning = [bool](Get-Process -Name 'GoogleDriveFS' -ErrorAction SilentlyContinue)
    if ($dfsRunning) {
        [void]$actions.Add([PSCustomObject]@{ Id = 'drivefs-cache'; Path = "$env:LOCALAPPDATA\Google\DriveFS"; Status = 'SkippedProcessRunning'; BeforeMB = 0; FreedMB = 0 })
    } else {
        $dfsRoot = "$env:LOCALAPPDATA\Google\DriveFS"
        if (Test-Path -LiteralPath $dfsRoot) {
            foreach ($acc in @(Get-ChildItem -LiteralPath $dfsRoot -Directory -Force | Where-Object { $_.Name -match '^\d+$' })) {
                Clear-PathEntry -Id 'drivefs-cache' -Path (Join-Path $acc.FullName 'content_cache')
            }
        }
    }
}

# Guard against dangerous bulk targets
foreach ($refused in @('downloads', 'docker-vhdx')) {
    if ($requested -contains $refused) {
        [void]$actions.Add([PSCustomObject]@{ Id = $refused; Path = ''; Status = 'RefusedManualReviewRequired'; BeforeMB = 0; FreedMB = 0 })
    }
}

$driveAfter = Get-PSDrive -Name C -ErrorAction SilentlyContinue
$freeAfterGB = if ($driveAfter) { [math]::Round($driveAfter.Free / 1GB, 2) } else { $null }
$totalFreedMB = [math]::Round((($actions | Measure-Object -Property FreedMB -Sum).Sum), 1)
if ($null -eq $totalFreedMB) { $totalFreedMB = 0 }
$totalEligibleMB = [math]::Round((($actions | Measure-Object -Property BeforeMB -Sum).Sum), 1)
if ($null -eq $totalEligibleMB) { $totalEligibleMB = 0 }

$result = [PSCustomObject]@{
    Timestamp       = (Get-Date).ToString('o')
    DryRun          = $isDryRun
    Targets         = @($Targets)
    FreeBeforeGB    = $freeBeforeGB
    FreeAfterGB     = $freeAfterGB
    TotalEligibleMB = $totalEligibleMB
    TotalFreedMB    = $totalFreedMB
    Actions         = @($actions)
}

if ($Json) {
    $result | ConvertTo-Json -Depth 6
    exit 0
}

Write-Output ("=== CLEAR SAFE CACHES ({0}) ===" -f $(if ($isDryRun) { 'DRY RUN - pass -Execute to delete' } else { 'EXECUTED' }))
Write-Output ("Drive C Free: {0:N2} GB -> {1:N2} GB | Eligible: {2:N1} MB | Freed: {3:N1} MB" -f $freeBeforeGB, $freeAfterGB, $totalEligibleMB, $totalFreedMB)
if ($actions.Count -gt 0) {
    $actions | Format-Table -AutoSize
} else {
    Write-Output 'No matching non-empty cache targets found.'
}
