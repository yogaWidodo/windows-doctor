[CmdletBinding()]
param(
    [switch]$Json
)

$ErrorActionPreference = 'SilentlyContinue'
$recommendations = New-Object System.Collections.ArrayList

function Add-Rec {
    param([string]$Pillar, [string]$Severity, [string]$Title, [string]$Action)
    [void]$recommendations.Add([PSCustomObject]@{
        Pillar   = $Pillar
        Severity = $Severity
        Title    = $Title
        Action   = $Action
    })
}

# 1. Power & Uptime
$os = Get-CimInstance -ClassName Win32_OperatingSystem
$uptimeDays = if ($os -and $os.LastBootUpTime) { [math]::Round(((Get-Date) - $os.LastBootUpTime).TotalDays, 2) } else { 0 }
$powerPlan = ((powercfg /getactivescheme 2>$null) -join ' ').Trim()
$battery = Get-CimInstance -ClassName Win32_Battery | Select-Object -First 1
$batWear = $null
$batStatic = Get-CimInstance -Namespace 'root\wmi' -ClassName BatteryStaticData | Select-Object -First 1
$batFull = Get-CimInstance -Namespace 'root\wmi' -ClassName BatteryFullChargedCapacity | Select-Object -First 1
if ($batStatic -and $batFull -and $batStatic.DesignedCapacity -gt 0) {
    $batWear = [math]::Round((1 - ($batFull.FullChargedCapacity / $batStatic.DesignedCapacity)) * 100, 1)
    if ($batWear -lt 0) { $batWear = 0 }
}
$hiberbootVal = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' -Name HiberbootEnabled -ErrorAction SilentlyContinue).HiberbootEnabled
$fastStartup = ($hiberbootVal -eq 1)

if ($uptimeDays -ge 7 -and $fastStartup) {
    Add-Rec -Pillar 'PowerAndUptime' -Severity 'Warning' -Title ("Uptime is {0} days with Fast Startup enabled" -f $uptimeDays) -Action 'Use Start -> Power -> Restart (not Shut down) to fully reset the kernel session.'
} elseif ($uptimeDays -ge 7) {
    Add-Rec -Pillar 'PowerAndUptime' -Severity 'Warning' -Title ("Uptime is {0} days" -f $uptimeDays) -Action 'Perform a full Restart to apply pending driver/system updates.'
}
if ($null -ne $batWear -and $batWear -ge 25) {
    Add-Rec -Pillar 'PowerAndUptime' -Severity 'Info' -Title ("Battery wear is {0}%" -f $batWear) -Action 'Normal aging; consider enabling battery conservation charge limit (60-80%) when mostly plugged in.'
}

# 2. Display & Gaming
$displays = @(Get-CimInstance -ClassName Win32_VideoController | Where-Object { $null -ne $_.CurrentRefreshRate -and $_.CurrentRefreshRate -gt 0 } | ForEach-Object {
    $curHz = [int]$_.CurrentRefreshRate
    $maxHz = if ($_.MaxRefreshRate -and [int]$_.MaxRefreshRate -gt 0) { [int]$_.MaxRefreshRate } else { $curHz }
    if ($maxHz -ge 90 -and $curHz -le 60) {
        Add-Rec -Pillar 'DisplayAndGaming' -Severity 'Warning' -Title ("{0} is running at {1} Hz (supports up to {2} Hz)" -f $_.Name, $curHz, $maxHz) -Action 'Settings -> System -> Display -> Advanced display -> set highest refresh rate.'
    }
    [PSCustomObject]@{
        Gpu        = $_.Name
        CurrentHz  = $curHz
        MaxHz      = $maxHz
        Resolution = $_.VideoModeDescription
    }
})

$hwSchMode = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' -Name HwSchMode -ErrorAction SilentlyContinue).HwSchMode
$gameMode = (Get-ItemProperty -Path 'HKCU:\Software\Microsoft\GameBar' -Name AutoGameModeEnabled -ErrorAction SilentlyContinue).AutoGameModeEnabled
$gameDvr = (Get-ItemProperty -Path 'HKCU:\System\GameConfigStore' -Name GameDVR_Enabled -ErrorAction SilentlyContinue).GameDVR_Enabled
$appCapture = (Get-ItemProperty -Path 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\GameDVR' -Name AppCaptureEnabled -ErrorAction SilentlyContinue).AppCaptureEnabled

if ($appCapture -eq 1 -or $gameDvr -eq 1) {
    Add-Rec -Pillar 'DisplayAndGaming' -Severity 'Info' -Title 'Xbox Game DVR background recording is enabled' -Action 'If you do not record clips, disable Game Bar background capture in Settings -> Gaming -> Captures.'
}

# 3. Memory, Virtualization & WSL2
$ramTotalGB = if ($os) { [math]::Round($os.TotalVisibleMemorySize / 1MB, 1) } else { 0 }
$ramFreeGB = if ($os) { [math]::Round($os.FreePhysicalMemory / 1MB, 1) } else { 0 }
$ramUsedPct = if ($os -and $os.TotalVisibleMemorySize -gt 0) { [math]::Round((($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) / $os.TotalVisibleMemorySize) * 100, 1) } else { 0 }
$cs = Get-CimInstance -ClassName Win32_ComputerSystem
$autoPagefile = if ($cs) { [bool]$cs.AutomaticManagedPagefile } else { $null }
$dg = Get-CimInstance -Namespace 'root\Microsoft\Windows\DeviceGuard' -ClassName Win32_DeviceGuard -ErrorAction SilentlyContinue
$vbsStatus = if ($dg) { [int]$dg.VirtualizationBasedSecurityStatus } else { $null }
$wslConfigPath = Join-Path $HOME '.wslconfig'
$hasWslConfig = Test-Path -LiteralPath $wslConfigPath
$wslInstalled = ($null -ne (Get-Command wsl.exe -ErrorAction SilentlyContinue))

if ($wslInstalled -and -not $hasWslConfig -and $ramTotalGB -gt 0 -and $ramTotalGB -le 16) {
    Add-Rec -Pillar 'MemoryAndWSL2' -Severity 'Warning' -Title ("No .wslconfig memory cap on a {0} GB RAM machine with WSL installed" -f $ramTotalGB) -Action 'Create %USERPROFILE%\.wslconfig with [wsl2] memory=4GB (or 6GB) so Docker/WSL cannot starve Windows RAM.'
}
if ($vbsStatus -eq 2) {
    Add-Rec -Pillar 'MemoryAndWSL2' -Severity 'Info' -Title 'VBS / Memory Integrity (HVCI) is running' -Action 'Improves security (recommended default). Note it can trade ~3-5% gaming FPS; only disable if you explicitly accept lower kernel security.'
}

# 4. Storage & Filesystem
$trimRaw = (fsutil behavior query DisableDeleteNotify 2>$null) -join ' '
$driveC = Get-PSDrive -Name C -ErrorAction SilentlyContinue
$cFreePct = if ($driveC -and ($driveC.Used + $driveC.Free) -gt 0) { [math]::Round(($driveC.Free / ($driveC.Used + $driveC.Free)) * 100, 1) } else { $null }
$storageSenseVal = (Get-ItemProperty -Path 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\StorageSense\Parameters\StoragePolicy' -Name '01' -ErrorAction SilentlyContinue).'01'
$storageSenseOn = ($storageSenseVal -eq 1)

if ($null -ne $cFreePct -and $cFreePct -lt 15) {
    Add-Rec -Pillar 'Storage' -Severity 'Warning' -Title ("Drive C: free space is {0}% (below 15%)" -f $cFreePct) -Action 'Run windows-cleanup (Measure-DiskFootprint.ps1) to reclaim safe cache space.'
}
if (-not $storageSenseOn) {
    Add-Rec -Pillar 'Storage' -Severity 'Info' -Title 'Storage Sense automatic cleanup is off' -Action 'Optional: enable in Settings -> System -> Storage -> Storage Sense.'
}

# 5. Dev & Browser Overhead
$browserNames = @('chrome', 'msedge', 'brave', 'firefox')
$browserSummary = @()
$activeBrowsers = 0
foreach ($bn in $browserNames) {
    $procs = @(Get-Process -Name $bn -ErrorAction SilentlyContinue)
    if ($procs.Count -gt 0) {
        $activeBrowsers++
        $ramMB = [math]::Round((($procs | Measure-Object -Property WorkingSet64 -Sum).Sum) / 1MB, 1)
        $browserSummary += [PSCustomObject]@{ Browser = $bn; Processes = $procs.Count; RamMB = $ramMB }
    }
}
if ($activeBrowsers -ge 2) {
    Add-Rec -Pillar 'DevAndBrowser' -Severity 'Warning' -Title ("{0} browser engines are running simultaneously" -f $activeBrowsers) -Action 'Close unused browsers and enable Memory Saver (Chrome) / Sleeping Tabs (Edge) to recover 1-2+ GB RAM.'
}

$port53Listeners = @(Get-NetTCPConnection -State Listen -LocalPort 53 -ErrorAction SilentlyContinue | ForEach-Object {
    $p = Get-Process -Id $_.OwningProcess -ErrorAction SilentlyContinue
    [PSCustomObject]@{ Address = $_.LocalAddress; PID = $_.OwningProcess; Process = if ($p) { $p.ProcessName } else { 'unknown' } }
})
if ($port53Listeners.Count -gt 0) {
    Add-Rec -Pillar 'DevAndBrowser' -Severity 'Info' -Title ("Local DNS proxy listening on port 53 ({0})" -f (($port53Listeners.Process | Select-Object -Unique) -join ', ')) -Action 'Disable the service (Admin) if you no longer use local dev DNS tooling (e.g., Laravel Valet/Acrylic).'
}

$result = [PSCustomObject]@{
    Timestamp       = (Get-Date).ToString('o')
    PowerAndUptime  = [PSCustomObject]@{
        UptimeDays     = $uptimeDays
        PowerPlan      = $powerPlan
        FastStartup    = $fastStartup
        BatteryWearPct = $batWear
    }
    DisplayAndGaming = [PSCustomObject]@{
        Displays       = $displays
        HwSchMode      = $hwSchMode
        GameMode       = $gameMode
        GameDvrEnabled = $gameDvr
        AppCapture     = $appCapture
    }
    MemoryAndWSL2   = [PSCustomObject]@{
        RamTotalGB    = $ramTotalGB
        RamFreeGB     = $ramFreeGB
        RamUsedPct    = $ramUsedPct
        AutoPagefile  = $autoPagefile
        VbsStatus     = $vbsStatus
        WslInstalled  = $wslInstalled
        HasWslConfig  = $hasWslConfig
    }
    Storage         = [PSCustomObject]@{
        DriveCFreePct  = $cFreePct
        TrimQuery      = $trimRaw.Trim()
        StorageSenseOn = $storageSenseOn
    }
    DevAndBrowser   = [PSCustomObject]@{
        ActiveBrowsers  = @($browserSummary)
        Port53Listeners = @($port53Listeners)
    }
    Recommendations = @($recommendations)
}

if ($Json) {
    $result | ConvertTo-Json -Depth 6
    exit 0
}

Write-Output '=== WINDOWS TUNE CHECK ==='
Write-Output ("Power/Uptime : {0}d | FastStartup={1} | BatteryWear={2}% | Plan={3}" -f $uptimeDays, $fastStartup, $batWear, $powerPlan)
Write-Output ("Memory/WSL2  : {0}% used ({1} GB free / {2} GB) | AutoPagefile={3} | VBS={4} | WSL={5} (.wslconfig={6})" -f $ramUsedPct, $ramFreeGB, $ramTotalGB, $autoPagefile, $vbsStatus, $wslInstalled, $hasWslConfig)
Write-Output ("Storage      : C: Free={0}% | StorageSense={1} | TRIM={2}" -f $cFreePct, $storageSenseOn, $result.Storage.TrimQuery)
Write-Output ''
Write-Output '=== DISPLAYS ==='
$displays | Format-Table -AutoSize
if ($browserSummary.Count -gt 0) {
    Write-Output '=== ACTIVE BROWSERS ==='
    $browserSummary | Format-Table -AutoSize
}
Write-Output '=== RECOMMENDATIONS ==='
if ($recommendations.Count -eq 0) {
    Write-Output 'Everything looks well tuned.'
} else {
    $recommendations | Format-Table -AutoSize -Wrap
}
