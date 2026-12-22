[CmdletBinding()]
param(
    [switch]$Json,
    [double]$MinSizeMB = 50
)

$ErrorActionPreference = 'SilentlyContinue'

$dummyDst = Join-Path $env:TEMP '_wd_empty_probe'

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

function Get-ProtectedPaths {
    $cfgPath = Join-Path $HOME '.windows-doctor.json'
    $list = New-Object System.Collections.ArrayList
    if (Test-Path -LiteralPath $cfgPath) {
        try {
            $cfg = Get-Content -LiteralPath $cfgPath -Raw | ConvertFrom-Json
            if ($cfg -and $cfg.protectedPaths) {
                foreach ($p in @($cfg.protectedPaths)) {
                    $exp = Expand-UserPath ([string]$p)
                    if ($exp) { [void]$list.Add($exp) }
                }
            }
        } catch {
            # Ignore invalid optional config
        }
    }
    return @($list)
}

function Test-IsProtected {
    param([string]$Path, [string[]]$ProtectedList)
    if (-not $Path) { return $false }
    $norm = $Path.TrimEnd('\').ToLowerInvariant()
    foreach ($pp in $ProtectedList) {
        $pNorm = $pp.TrimEnd('\').ToLowerInvariant()
        if ($norm -eq $pNorm -or $norm.StartsWith($pNorm + '\')) {
            return $true
        }
    }
    return $false
}

function Get-BrowserProfiles {
    param([string]$UserDataRoot)
    if (-not (Test-Path -LiteralPath $UserDataRoot)) { return @() }
    return @(Get-ChildItem -LiteralPath $UserDataRoot -Directory -Force | Where-Object { $_.Name -eq 'Default' -or $_.Name -like 'Profile *' })
}

$protected = Get-ProtectedPaths
$tier1 = New-Object System.Collections.ArrayList
$tier2 = New-Object System.Collections.ArrayList
$tier3 = New-Object System.Collections.ArrayList

function Add-Entry {
    param(
        [System.Collections.ArrayList]$List,
        [string]$Id,
        [string]$Tier,
        [string]$Path,
        [int64]$Bytes,
        [string]$Note
    )
    $mb = [math]::Round($Bytes / 1MB, 1)
    if ($mb -lt $MinSizeMB) { return }
    [void]$List.Add([PSCustomObject]@{
        Id     = $Id
        Tier   = $Tier
        SizeMB = $mb
        SizeGB = [math]::Round($Bytes / 1GB, 2)
        Path   = $Path
        Note   = $Note
    })
}

# --- Tier 1: Pure, zero-data-loss caches ---
$t1Specs = @(
    @{ Id = 'npm-cache';      Path = "$env:LOCALAPPDATA\npm-cache";             Note = 'npm download cache' },
    @{ Id = 'yarn-cache';     Path = "$env:LOCALAPPDATA\Yarn\Cache";            Note = 'Yarn package cache' },
    @{ Id = 'pnpm-cache';     Path = "$env:LOCALAPPDATA\pnpm-cache";            Note = 'pnpm package cache' },
    @{ Id = 'pip-cache';      Path = "$env:LOCALAPPDATA\pip\Cache";             Note = 'Python pip wheel cache' },
    @{ Id = 'uv-cache';       Path = "$env:LOCALAPPDATA\uv\cache";              Note = 'Python uv package cache' },
    @{ Id = 'nuget-cache';    Path = "$env:LOCALAPPDATA\NuGet\v3-cache";        Note = '.NET NuGet package cache' },
    @{ Id = 'gradle-cache';   Path = "$env:USERPROFILE\.gradle\caches";         Note = 'Gradle dependency cache' },
    @{ Id = 'gradle-tmp';     Path = "$env:USERPROFILE\.gradle\.tmp";           Note = 'Gradle temporary files' },
    @{ Id = 'go-build-cache'; Path = "$env:LOCALAPPDATA\go-build";              Note = 'Go compiler build cache' },
    @{ Id = 'crashdumps';     Path = "$env:LOCALAPPDATA\CrashDumps";            Note = 'Application crash dump files' },
    @{ Id = 'user-temp';      Path = "$env:LOCALAPPDATA\Temp";                  Note = 'User temp files (unlocked only)' },
    @{ Id = 'wer-reports';    Path = "$env:LOCALAPPDATA\Microsoft\Windows\WER"; Note = 'Windows Error Reporting cache' },
    @{ Id = 'nvidia-dxcache'; Path = "$env:LOCALAPPDATA\NVIDIA\DXCache";        Note = 'NVIDIA DirectX shader cache (auto-rebuilds)' },
    @{ Id = 'nvidia-glcache'; Path = "$env:LOCALAPPDATA\NVIDIA\GLCache";        Note = 'NVIDIA OpenGL shader cache (auto-rebuilds)' },
    @{ Id = 'amd-dxcache';    Path = "$env:LOCALAPPDATA\AMD\DxCache";           Note = 'AMD DirectX shader cache (auto-rebuilds)' },
    @{ Id = 'chrome-temp';    Path = "$env:LOCALAPPDATA\Google\chromeTemp";     Note = 'Chrome updater temp files' }
)

foreach ($spec in $t1Specs) {
    if (Test-IsProtected -Path $spec.Path -ProtectedList $protected) { continue }
    $bytes = Get-FastDirBytes -Path $spec.Path
    Add-Entry -List $tier1 -Id $spec.Id -Tier 'Tier1_SafeCache' -Path $spec.Path -Bytes $bytes -Note $spec.Note
}

# Browser pure caches (preserves logins, cookies, bookmarks, history, extensions)
$browsers = @(
    @{ Id = 'chrome-cache'; Root = "$env:LOCALAPPDATA\Google\Chrome\User Data";                   Label = 'Chrome' },
    @{ Id = 'edge-cache';   Root = "$env:LOCALAPPDATA\Microsoft\Edge\User Data";                  Label = 'Edge' },
    @{ Id = 'brave-cache';  Root = "$env:LOCALAPPDATA\BraveSoftware\Brave-Browser\User Data";     Label = 'Brave' }
)
$cacheSubs = @('Cache', 'Code Cache', 'GPUCache', 'DawnCache', 'DawnGraphiteCache', 'DawnWebGPUCache')
$topSubs = @('component_crx_cache', 'GrShaderCache', 'ShaderCache', 'GraphiteDawnCache')

foreach ($br in $browsers) {
    if (-not (Test-Path -LiteralPath $br.Root)) { continue }
    [int64]$sumBytes = 0
    foreach ($prof in (Get-BrowserProfiles -UserDataRoot $br.Root)) {
        foreach ($sub in $cacheSubs) {
            $sumBytes += (Get-FastDirBytes -Path (Join-Path $prof.FullName $sub))
        }
    }
    foreach ($ts in $topSubs) {
        $sumBytes += (Get-FastDirBytes -Path (Join-Path $br.Root $ts))
    }
    Add-Entry -List $tier1 -Id $br.Id -Tier 'Tier1_SafeCache' -Path $br.Root -Bytes $sumBytes -Note ("{0} pure Cache/Code Cache/GPUCache (logins preserved)" -f $br.Label)
}

# --- Tier 2: Confirm first ---
# Old Android Studio cache dirs (keep newest version)
$googleRoot = "$env:LOCALAPPDATA\Google"
if (Test-Path -LiteralPath $googleRoot) {
    $asDirs = @(Get-ChildItem -LiteralPath $googleRoot -Directory -Force | Where-Object { $_.Name -match '^AndroidStudio\d' } | Sort-Object Name)
    if ($asDirs.Count -gt 1) {
        $oldAs = @($asDirs | Select-Object -First ($asDirs.Count - 1))
        [int64]$oldAsBytes = 0
        foreach ($d in $oldAs) { $oldAsBytes += (Get-FastDirBytes -Path $d.FullName) }
        $keepName = $asDirs[-1].Name
        Add-Entry -List $tier2 -Id 'old-android-studio' -Tier 'Tier2_ConfirmFirst' -Path $googleRoot -Bytes $oldAsBytes -Note ("Old Android Studio caches (keeps newest: {0})" -f $keepName)
    }
}

# Old JetBrains product cache dirs (keep newest version per product prefix)
$jbRoot = "$env:LOCALAPPDATA\JetBrains"
if (Test-Path -LiteralPath $jbRoot) {
    $jbGroups = @(Get-ChildItem -LiteralPath $jbRoot -Directory -Force | Where-Object { $_.Name -match '^([A-Za-z]+)\d' } | Group-Object { if ($_.Name -match '^([A-Za-z]+)\d') { $Matches[1] } else { $_.Name } })
    [int64]$jbOldBytes = 0
    foreach ($grp in $jbGroups) {
        $sorted = @($grp.Group | Sort-Object Name)
        if ($sorted.Count -gt 1) {
            foreach ($oldDir in ($sorted | Select-Object -First ($sorted.Count - 1))) {
                $jbOldBytes += (Get-FastDirBytes -Path $oldDir.FullName)
            }
        }
    }
    Add-Entry -List $tier2 -Id 'old-jetbrains' -Tier 'Tier2_ConfirmFirst' -Path $jbRoot -Bytes $jbOldBytes -Note 'Older JetBrains IDE cache dirs (keeps newest per product)'
}

# Browser Service Worker CacheStorage & OptGuideOnDeviceModel
foreach ($br in $browsers) {
    if (-not (Test-Path -LiteralPath $br.Root)) { continue }
    [int64]$swBytes = 0
    foreach ($prof in (Get-BrowserProfiles -UserDataRoot $br.Root)) {
        $swBytes += (Get-FastDirBytes -Path (Join-Path $prof.FullName 'Service Worker\CacheStorage'))
    }
    Add-Entry -List $tier2 -Id ($br.Label.ToLowerInvariant() + '-sw-cache') -Tier 'Tier2_ConfirmFirst' -Path $br.Root -Bytes $swBytes -Note ("{0} Service Worker CacheStorage (close browser first)" -f $br.Label)
    $optPath = Join-Path $br.Root 'OptGuideOnDeviceModel'
    if (Test-Path -LiteralPath $optPath) {
        Add-Entry -List $tier2 -Id ($br.Label.ToLowerInvariant() + '-optguide') -Tier 'Tier2_ConfirmFirst' -Path $optPath -Bytes (Get-FastDirBytes -Path $optPath) -Note ("{0} optional on-device AI model cache" -f $br.Label)
    }
}

# Google DriveFS content_cache
$dfsRoot = "$env:LOCALAPPDATA\Google\DriveFS"
if (Test-Path -LiteralPath $dfsRoot) {
    $dfsRunning = [bool](Get-Process -Name 'GoogleDriveFS' -ErrorAction SilentlyContinue)
    [int64]$dfsBytes = 0
    foreach ($acc in @(Get-ChildItem -LiteralPath $dfsRoot -Directory -Force | Where-Object { $_.Name -match '^\d+$' })) {
        $cc = Join-Path $acc.FullName 'content_cache'
        if (Test-Path -LiteralPath $cc) {
            $dfsBytes += (Get-FastDirBytes -Path $cc)
        }
    }
    $dfsNote = if ($dfsRunning) { 'DriveFS content_cache (GoogleDriveFS is RUNNING - close before clearing)' } else { 'DriveFS content_cache (confirm no unsynced offline edits)' }
    Add-Entry -List $tier2 -Id 'drivefs-cache' -Tier 'Tier2_ConfirmFirst' -Path $dfsRoot -Bytes $dfsBytes -Note $dfsNote
}

# Docker WSL2 docker_data.vhdx
$dockerVhdx = "$env:LOCALAPPDATA\Docker\wsl\disk\docker_data.vhdx"
if (Test-Path -LiteralPath $dockerVhdx) {
    $dLen = (Get-Item -LiteralPath $dockerVhdx -Force).Length
    Add-Entry -List $tier2 -Id 'docker-vhdx' -Tier 'Tier2_ConfirmFirst' -Path $dockerVhdx -Bytes ([int64]$dLen) -Note 'Docker WSL2 virtual disk (prune vs full wipe - never auto-deleted)'
}

# Downloads + top 15 preview
$dlPath = Join-Path $env:USERPROFILE 'Downloads'
$downloadsPreview = @()
if (Test-Path -LiteralPath $dlPath) {
    $dlBytes = Get-FastDirBytes -Path $dlPath
    Add-Entry -List $tier2 -Id 'downloads' -Tier 'Tier2_ConfirmFirst' -Path $dlPath -Bytes $dlBytes -Note 'User Downloads folder (review manually before deleting)'
    $dlFiles = @(Get-ChildItem -LiteralPath $dlPath -File -Force | ForEach-Object {
        [PSCustomObject]@{ Type = 'File'; SizeMB = [math]::Round($_.Length / 1MB, 1); Modified = $_.LastWriteTime.ToString('yyyy-MM-dd'); Name = $_.Name }
    })
    $dlDirs = @(Get-ChildItem -LiteralPath $dlPath -Directory -Force | ForEach-Object {
        $b = Get-FastDirBytes -Path $_.FullName
        [PSCustomObject]@{ Type = 'Dir'; SizeMB = [math]::Round($b / 1MB, 1); Modified = $_.LastWriteTime.ToString('yyyy-MM-dd'); Name = $_.Name }
    })
    $downloadsPreview = @((@($dlFiles) + @($dlDirs)) | Sort-Object SizeMB -Descending | Select-Object -First 15)
}

# Recycle Bin
$rbShell = New-Object -ComObject Shell.Application
$rbFolder = $rbShell.NameSpace(10)
if ($rbFolder) {
    $rbItems = @($rbFolder.Items())
    [int64]$rbBytes = 0
    if ($rbItems.Count -gt 0) {
        $rbSum = ($rbItems | Measure-Object -Property Size -Sum).Sum
        if ($null -ne $rbSum) { $rbBytes = [int64]$rbSum }
    }
    Add-Entry -List $tier2 -Id 'recycle-bin' -Tier 'Tier2_ConfirmFirst' -Path 'Shell:RecycleBin' -Bytes $rbBytes -Note ("Recycle Bin ({0} items)" -f $rbItems.Count)
}

# System files (informational/confirm)
foreach ($sysFile in @(
    @{ Id = 'hiberfil'; Path = 'C:\hiberfil.sys'; Note = 'Hibernate file (disable via Admin: powercfg /h off)' },
    @{ Id = 'windows-old'; Path = 'C:\Windows.old'; Note = 'Previous Windows upgrade backup (remove via Disk Cleanup)' }
)) {
    if (Test-Path -LiteralPath $sysFile.Path) {
        $item = Get-Item -LiteralPath $sysFile.Path -Force
        $bytes = if ($item.PSIsContainer) { Get-FastDirBytes -Path $sysFile.Path } else { [int64]$item.Length }
        Add-Entry -List $tier2 -Id $sysFile.Id -Tier 'Tier2_ConfirmFirst' -Path $sysFile.Path -Bytes $bytes -Note $sysFile.Note
    }
}

# --- Tier 3: Protected / Informational only ---
$seenT3 = @{}
foreach ($pp in $protected) {
    if (Test-Path -LiteralPath $pp) {
        $key = $pp.TrimEnd('\').ToLowerInvariant()
        if (-not $seenT3.ContainsKey($key)) {
            $seenT3[$key] = $true
            Add-Entry -List $tier3 -Id 'protected-path' -Tier 'Tier3_ProtectedInfo' -Path $pp -Bytes (Get-FastDirBytes -Path $pp) -Note 'Protected by ~/.windows-doctor.json'
        }
    }
}

foreach ($od in @(Get-ChildItem -LiteralPath $env:USERPROFILE -Directory -Force | Where-Object { $_.Name -like 'OneDrive*' })) {
    $key = $od.FullName.TrimEnd('\').ToLowerInvariant()
    if (-not $seenT3.ContainsKey($key)) {
        $seenT3[$key] = $true
        Add-Entry -List $tier3 -Id 'onedrive' -Tier 'Tier3_ProtectedInfo' -Path $od.FullName -Bytes (Get-FastDirBytes -Path $od.FullName) -Note 'Cloud folder (use Files On-Demand "Free up space", do not delete)'
    }
}

foreach ($ai in @(
    @{ Id = 'codebase-memory-cache'; Path = "$env:USERPROFILE\.cache\codebase-memory-mcp"; Note = 'Active MCP knowledge graph index' },
    @{ Id = 'ollama-models';         Path = "$env:USERPROFILE\.ollama";                      Note = 'Local Ollama LLM models' },
    @{ Id = 'hf-cache';              Path = "$env:USERPROFILE\.cache\huggingface";           Note = 'Local Hugging Face model cache' }
)) {
    if (Test-Path -LiteralPath $ai.Path) {
        $key = $ai.Path.TrimEnd('\').ToLowerInvariant()
        if (-not $seenT3.ContainsKey($key)) {
            $seenT3[$key] = $true
            Add-Entry -List $tier3 -Id $ai.Id -Tier 'Tier3_ProtectedInfo' -Path $ai.Path -Bytes (Get-FastDirBytes -Path $ai.Path) -Note $ai.Note
        }
    }
}

$driveC = Get-PSDrive -Name C -ErrorAction SilentlyContinue
$t1Sum = [math]::Round((($tier1 | Measure-Object -Property SizeGB -Sum).Sum), 2)
$t2Sum = [math]::Round((($tier2 | Measure-Object -Property SizeGB -Sum).Sum), 2)
if ($null -eq $t1Sum) { $t1Sum = 0 }
if ($null -eq $t2Sum) { $t2Sum = 0 }

$result = [PSCustomObject]@{
    Timestamp        = (Get-Date).ToString('o')
    DriveCFreeGB     = if ($driveC) { [math]::Round($driveC.Free / 1GB, 2) } else { $null }
    DriveCFreePct    = if ($driveC -and ($driveC.Used + $driveC.Free) -gt 0) { [math]::Round(($driveC.Free / ($driveC.Used + $driveC.Free)) * 100, 1) } else { $null }
    Totals           = [PSCustomObject]@{
        Tier1SafeCacheGB    = $t1Sum
        Tier2ConfirmFirstGB = $t2Sum
    }
    Tier1SafeCache   = @($tier1 | Sort-Object SizeMB -Descending)
    Tier2ConfirmFirst = @($tier2 | Sort-Object SizeMB -Descending)
    Tier3ProtectedInfo = @($tier3 | Sort-Object SizeMB -Descending)
    DownloadsPreview = @($downloadsPreview)
}

if ($Json) {
    $result | ConvertTo-Json -Depth 6
    exit 0
}

Write-Output ("=== DISK FOOTPRINT (C: Free: {0:N2} GB / {1}%) ===" -f $result.DriveCFreeGB, $result.DriveCFreePct)
Write-Output ''
Write-Output ("--- Tier 1: Safe Caches ({0:N2} GB total) ---" -f $t1Sum)
if ($tier1.Count -gt 0) { $result.Tier1SafeCache | Select-Object Id, SizeGB, SizeMB, Note | Format-Table -AutoSize } else { Write-Output 'None above threshold.' }

Write-Output ("--- Tier 2: Confirm First ({0:N2} GB total) ---" -f $t2Sum)
if ($tier2.Count -gt 0) { $result.Tier2ConfirmFirst | Select-Object Id, SizeGB, SizeMB, Note | Format-Table -AutoSize } else { Write-Output 'None above threshold.' }

Write-Output '--- Tier 3: Protected / Informational (never auto-deleted) ---'
if ($tier3.Count -gt 0) { $result.Tier3ProtectedInfo | Select-Object Id, SizeGB, Path, Note | Format-Table -AutoSize } else { Write-Output 'None above threshold.' }

if ($downloadsPreview.Count -gt 0) {
    Write-Output '--- Downloads Top 15 Preview ---'
    $downloadsPreview | Format-Table -AutoSize
}
