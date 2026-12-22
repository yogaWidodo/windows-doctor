[CmdletBinding()]
param(
    [int]$LookbackHours = 24,
    [switch]$Json
)

$ErrorActionPreference = 'SilentlyContinue'
$since = (Get-Date).AddHours(-$LookbackHours)
$findings = New-Object System.Collections.ArrayList

function Add-Finding {
    param([string]$Severity, [string]$Area, [string]$Message)
    [void]$findings.Add([PSCustomObject]@{
        Severity = $Severity
        Area     = $Area
        Message  = $Message
    })
}

# 1. Active display controllers
$controllers = @(Get-CimInstance -ClassName Win32_VideoController | ForEach-Object {
    if ($_.ConfigManagerErrorCode -and [int]$_.ConfigManagerErrorCode -ne 0) {
        Add-Finding -Severity 'Critical' -Area 'ActiveGPU' -Message ("'{0}' reports ConfigManagerErrorCode {1}." -f $_.Name, $_.ConfigManagerErrorCode)
    }
    [PSCustomObject]@{
        Name          = $_.Name
        Status        = $_.Status
        ErrorCode     = [int]$_.ConfigManagerErrorCode
        DriverVersion = $_.DriverVersion
        DriverDate    = if ($_.DriverDate) { $_.DriverDate.ToString('yyyy-MM-dd') } else { $null }
        RefreshHz     = $_.CurrentRefreshRate
        VideoMode     = $_.VideoModeDescription
    }
})

# 2. All Display PnP devices (including disconnected/phantom - exposes BIOS MUX switch state)
$pnpDevices = @(Get-PnpDevice -Class Display | ForEach-Object {
    [PSCustomObject]@{
        Status       = [string]$_.Status
        FriendlyName = $_.FriendlyName
        InstanceId   = $_.InstanceId
        Problem      = [string]$_.Problem
    }
})
$disconnectedGpus = @($pnpDevices | Where-Object { $_.Status -ne 'OK' -and $_.Problem -eq 'CM_PROB_PHANTOM' })
if ($disconnectedGpus.Count -gt 0 -and $controllers.Count -eq 1) {
    Add-Finding -Severity 'Info' -Area 'MuxSwitch' -Message ("1 active GPU detected while {0} display device(s) are disconnected/phantom (typical when BIOS MUX switch is set to Discrete-only mode)." -f $disconnectedGpus.Count)
}

# 3. Parse pnputil /enum-drivers for Display class packages
$rawDrivers = (pnputil /enum-drivers 2>$null) -join "`n"
$blocks = @($rawDrivers -split "(`r?`n){2,}")
$displayDrivers = New-Object System.Collections.ArrayList

foreach ($blk in $blocks) {
    if ($blk -match 'Class Name\s*:\s*Display') {
        $pubName = if ($blk -match 'Published Name\s*:\s*(\S+)') { $Matches[1].Trim() } else { '' }
        $origName = if ($blk -match 'Original Name\s*:\s*(\S+)') { $Matches[1].Trim() } else { '' }
        $provider = if ($blk -match 'Provider Name\s*:\s*(.+)') { $Matches[1].Trim() } else { '' }
        $verLine = if ($blk -match 'Driver Version\s*:\s*(.+)') { $Matches[1].Trim() } else { '' }
        $signer = if ($blk -match 'Signer Name\s*:\s*(.+)') { $Matches[1].Trim() } else { '' }
        $vendor = if ($provider -match 'Intel') { 'Intel' }
                  elseif ($provider -match 'NVIDIA') { 'NVIDIA' }
                  elseif ($provider -match 'AMD|Advanced Micro') { 'AMD' }
                  else { $provider }
        [void]$displayDrivers.Add([PSCustomObject]@{
            Vendor        = $vendor
            PublishedName = $pubName
            OriginalName  = $origName
            Provider      = $provider
            DriverVersion = $verLine
            Signer        = $signer
        })
    }
}

$competingGroups = @($displayDrivers | Group-Object Vendor | Where-Object { $_.Count -gt 1 })
foreach ($grp in $competingGroups) {
    $list = ($grp.Group | ForEach-Object { "{0} ({1})" -f $_.PublishedName, $_.DriverVersion }) -join ', '
    Add-Finding -Severity 'Warning' -Area 'DriverStoreCollision' -Message ("Multiple {0} display driver packages found in DriverStore: {1}" -f $grp.Name, $list)
}

# 4. Inspect setupapi.dev.log for recent display INF errors (especially 0xE0000223 interrupted PnP)
$setupLogPath = 'C:\Windows\INF\setupapi.dev.log'
$setupMatches = @()
if (Test-Path -LiteralPath $setupLogPath) {
    $hits = @(Select-String -LiteralPath $setupLogPath -Pattern 'iigd|igfx|nvlti|nvldd|amddv|0xE0000223|Plug and Play service is not available|EXIT STATUS:\s*FAILURE' -ErrorAction SilentlyContinue | Select-Object -Last 25)
    $setupMatches = @($hits | ForEach-Object {
        [PSCustomObject]@{
            LineNumber = $_.LineNumber
            Line       = $_.Line.Trim()
        }
    })
    $interruptedHits = @($setupMatches | Where-Object { $_.Line -match '0xE0000223|Plug and Play service is not available' })
    if ($interruptedHits.Count -gt 0) {
        Add-Finding -Severity 'Critical' -Area 'InterruptedInstall' -Message 'setupapi.dev.log contains error 0xE0000223 (PnP shut down mid-install). Do not assume hardware failure; cleanly remove the broken OEM INF and reinstall.'
    }
}

# 5. Event Logs (WindowsUpdateClient driver failures, Display TDR, driver crashes)
$sysEvents = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; StartTime = $since } -MaxEvents 400 -ErrorAction SilentlyContinue)
$gpuSysEvents = @($sysEvents | Where-Object {
    ($_.ProviderName -eq 'Microsoft-Windows-WindowsUpdateClient' -and $_.Id -eq 20 -and $_.Message -match 'Display|Intel|NVIDIA|AMD|Graphics') -or
    ($_.ProviderName -match '^(Display|nvlddmkm|igfx|amdkmdag)') -or
    ($_.ProviderName -eq 'Microsoft-Windows-Kernel-Power' -and $_.Id -eq 41)
} | Select-Object -First 25 | ForEach-Object {
    $msg = if ($_.Message) { ($_.Message -replace '\s+', ' ').Trim() } else { '' }
    if ($msg.Length -gt 180) { $msg = $msg.Substring(0, 180) }
    [PSCustomObject]@{
        TimeCreated = $_.TimeCreated.ToString('o')
        Provider    = $_.ProviderName
        Id          = $_.Id
        Level       = $_.LevelDisplayName
        Message     = $msg
    }
})

$wuDisplayFail = @($gpuSysEvents | Where-Object { $_.Provider -eq 'Microsoft-Windows-WindowsUpdateClient' -and $_.Id -eq 20 })
if ($wuDisplayFail.Count -gt 0) {
    Add-Finding -Severity 'Warning' -Area 'WindowsUpdateCollision' -Message ("Windows Update failed {0} display driver install(s) in the last {1}h." -f $wuDisplayFail.Count, $LookbackHours)
}

$appEvents = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Level = 1, 2; StartTime = $since } -MaxEvents 200 -ErrorAction SilentlyContinue)
$gpuAppCrashes = @($appEvents | Where-Object {
    $_.Message -match 'IntelGraphicsSoftware|igfx|nvcontainer|RadeonSoftware|amddvr|dwm\.exe'
} | Select-Object -First 15 | ForEach-Object {
    $msg = if ($_.Message) { ($_.Message -replace '\s+', ' ').Trim() } else { '' }
    if ($msg.Length -gt 180) { $msg = $msg.Substring(0, 180) }
    [PSCustomObject]@{
        TimeCreated = $_.TimeCreated.ToString('o')
        Provider    = $_.ProviderName
        Id          = $_.Id
        Message     = $msg
    }
})

# 6. Minidump & LiveKernelReports
$crashFiles = @()
foreach ($dumpDir in @('C:\Windows\Minidump', 'C:\Windows\LiveKernelReports')) {
    if (Test-Path -LiteralPath $dumpDir) {
        $found = @(Get-ChildItem -LiteralPath $dumpDir -Recurse -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -gt $since })
        foreach ($f in $found) {
            $crashFiles += [PSCustomObject]@{
                Modified = $f.LastWriteTime.ToString('o')
                SizeMB   = [math]::Round($f.Length / 1MB, 1)
                Path     = $f.FullName
            }
        }
    }
}
if ($crashFiles.Count -gt 0) {
    Add-Finding -Severity 'Critical' -Area 'CrashDumps' -Message ("{0} BSOD/LiveKernelReport dump file(s) created in the last {1}h." -f $crashFiles.Count, $LookbackHours)
}

$result = [PSCustomObject]@{
    Timestamp          = (Get-Date).ToString('o')
    LookbackHours      = $LookbackHours
    ActiveControllers  = $controllers
    DisplayPnpDevices  = $pnpDevices
    DriverStoreDisplay = @($displayDrivers)
    SetupApiHighlights = $setupMatches
    SystemGpuEvents    = $gpuSysEvents
    AppGpuCrashes      = $gpuAppCrashes
    CrashDumps         = @($crashFiles)
    Findings           = @($findings)
}

if ($Json) {
    $result | ConvertTo-Json -Depth 6
    exit 0
}

Write-Output ("=== DISPLAY DIAGNOSTICS (Last {0}h) ===" -f $LookbackHours)
Write-Output '--- Active Video Controllers ---'
$controllers | Format-Table -AutoSize
Write-Output '--- All Display PnP Devices (incl. Disconnected/MUX) ---'
$pnpDevices | Format-Table -AutoSize -Wrap
Write-Output '--- Display Drivers in DriverStore ---'
@($displayDrivers) | Format-Table -AutoSize
Write-Output '--- Findings ---'
if ($findings.Count -eq 0) {
    Write-Output 'No GPU driver collisions, TDRs, or crash dumps detected.'
} else {
    $findings | Format-Table -AutoSize -Wrap
}
if ($gpuSysEvents.Count -gt 0) {
    Write-Output '--- System GPU / Update Events ---'
    $gpuSysEvents | Format-Table -AutoSize -Wrap
}
if ($gpuAppCrashes.Count -gt 0) {
    Write-Output '--- Application GPU Crashes ---'
    $gpuAppCrashes | Format-Table -AutoSize -Wrap
}
if ($crashFiles.Count -gt 0) {
    Write-Output '--- Recent Crash Dumps ---'
    $crashFiles | Format-Table -AutoSize
}
