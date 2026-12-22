[CmdletBinding()]
param(
    [switch]$Json,
    [int]$TopProcesses = 12
)

$ErrorActionPreference = 'SilentlyContinue'

function Get-OptionalConfig {
    $cfgPath = Join-Path $HOME '.windows-doctor.json'
    if (Test-Path -LiteralPath $cfgPath) {
        try {
            return (Get-Content -LiteralPath $cfgPath -Raw | ConvertFrom-Json)
        } catch {
            return $null
        }
    }
    return $null
}

$config = Get-OptionalConfig
$findings = New-Object System.Collections.ArrayList

function Add-Finding {
    param([string]$Severity, [string]$Area, [string]$Message, [string]$NextSkill)
    [void]$findings.Add([PSCustomObject]@{
        Severity  = $Severity
        Area      = $Area
        Message   = $Message
        NextSkill = $NextSkill
    })
}

# 1. OS, hardware, uptime, pending reboot
$os = Get-CimInstance -ClassName Win32_OperatingSystem
$cs = Get-CimInstance -ClassName Win32_ComputerSystem
$bios = Get-CimInstance -ClassName Win32_BIOS
$cpuInfo = Get-CimInstance -ClassName Win32_Processor | Select-Object -First 1

$uptime = $null
$uptimeDays = 0.0
if ($os -and $os.LastBootUpTime) {
    $uptime = (Get-Date) - $os.LastBootUpTime
    $uptimeDays = [math]::Round($uptime.TotalDays, 2)
    if ($uptime.TotalDays -ge 7) {
        Add-Finding -Severity 'Warning' -Area 'Uptime' -Message ("System uptime is {0}d {1}h without a full restart. Use Start -> Restart (not Shut down) to clear stale kernel/driver state." -f $uptime.Days, $uptime.Hours) -NextSkill 'windows-tune'
    }
}

$pendingReboot = [PSCustomObject]@{
    CbsRebootPending  = (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending')
    WuRebootRequired  = (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired')
    PendingFileRename = ($null -ne (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name PendingFileRenameOperations -ErrorAction SilentlyContinue))
}
if ($pendingReboot.CbsRebootPending -or $pendingReboot.WuRebootRequired) {
    Add-Finding -Severity 'Warning' -Area 'Updates' -Message 'A Windows Update or component servicing restart is pending.' -NextSkill 'windows-doctor'
}

# 2. CPU, power plan, battery
$cpuPerf = Get-CimInstance -ClassName Win32_PerfFormattedData_Counters_ProcessorInformation -Filter "Name='_Total'"
$cpuPct = if ($cpuPerf) { [int]$cpuPerf.PercentProcessorTime } else { [int]$cpuInfo.LoadPercentage }
$cpuPerfPct = if ($cpuPerf) { [int]$cpuPerf.PercentProcessorPerformance } else { $null }

$powerPlanRaw = (powercfg /getactivescheme 2>$null) -join ' '
$powerPlan = $powerPlanRaw.Trim()

$battery = Get-CimInstance -ClassName Win32_Battery | Select-Object -First 1
$batteryWearPct = $null
$batStatic = Get-CimInstance -Namespace 'root\wmi' -ClassName BatteryStaticData | Select-Object -First 1
$batFull = Get-CimInstance -Namespace 'root\wmi' -ClassName BatteryFullChargedCapacity | Select-Object -First 1
if ($batStatic -and $batFull -and $batStatic.DesignedCapacity -gt 0) {
    $batteryWearPct = [math]::Round((1 - ($batFull.FullChargedCapacity / $batStatic.DesignedCapacity)) * 100, 1)
    if ($batteryWearPct -lt 0) { $batteryWearPct = 0 }
}

if ($cpuPct -ge 80) {
    Add-Finding -Severity 'Warning' -Area 'CPU' -Message ("High live CPU load ({0}%). Check top CPU/updater processes below." -f $cpuPct) -NextSkill 'windows-doctor'
}

# 3. Memory & paging
$memTotalGB = 0.0
$memFreeGB = 0.0
$memUsedGB = 0.0
$memUsedPct = 0.0
if ($os) {
    $memTotalGB = [math]::Round($os.TotalVisibleMemorySize / 1MB, 2)
    $memFreeGB = [math]::Round($os.FreePhysicalMemory / 1MB, 2)
    $memUsedGB = [math]::Round($memTotalGB - $memFreeGB, 2)
    if ($memTotalGB -gt 0) {
        $memUsedPct = [math]::Round(($memUsedGB / $memTotalGB) * 100, 1)
    }
}
$memPerf = Get-CimInstance -ClassName Win32_PerfFormattedData_PerfOS_Memory
$commitMB = if ($memPerf) { [math]::Round($memPerf.CommittedBytes / 1MB, 0) } else { 0 }
$commitLimitMB = if ($memPerf) { [math]::Round($memPerf.CommitLimit / 1MB, 0) } else { 0 }
$hardFaults = if ($memPerf) { [int]$memPerf.PagesInputPersec } else { 0 }
$memCompProc = Get-Process -Name 'Memory Compression' -ErrorAction SilentlyContinue
$memCompMB = if ($memCompProc) { [math]::Round($memCompProc.WorkingSet64 / 1MB, 1) } else { 0 }

if ($memUsedPct -ge 85) {
    Add-Finding -Severity 'Critical' -Area 'Memory' -Message ("RAM usage is critically high ({0}% used, {1} GB free)." -f $memUsedPct, $memFreeGB) -NextSkill 'windows-tune'
} elseif ($memUsedPct -ge 75) {
    Add-Finding -Severity 'Warning' -Area 'Memory' -Message ("RAM usage is elevated ({0}% used, {1} GB free)." -f $memUsedPct, $memFreeGB) -NextSkill 'windows-tune'
}
if ($hardFaults -ge 1000) {
    Add-Finding -Severity 'Warning' -Area 'Paging' -Message ("High hard page faults/sec ({0}/s), indicating active memory-to-disk thrashing." -f $hardFaults) -NextSkill 'windows-tune'
}

# 4. Storage health, volumes, live disk counters
$physicalDisks = @(Get-PhysicalDisk | ForEach-Object {
    [PSCustomObject]@{
        FriendlyName      = $_.FriendlyName
        MediaType         = [string]$_.MediaType
        HealthStatus      = [string]$_.HealthStatus
        OperationalStatus = [string]$_.OperationalStatus
        SizeGB            = [math]::Round($_.Size / 1GB, 1)
    }
})
foreach ($pd in $physicalDisks) {
    if ($pd.HealthStatus -and $pd.HealthStatus -ne 'Healthy') {
        Add-Finding -Severity 'Critical' -Area 'DiskHealth' -Message ("Physical disk '{0}' reports status '{1}'." -f $pd.FriendlyName, $pd.HealthStatus) -NextSkill 'windows-doctor'
    }
}

$volumes = @(Get-PSDrive -PSProvider FileSystem | Where-Object { $null -ne $_.Used -and $null -ne $_.Free -and ($_.Used + $_.Free) -gt 0 } | ForEach-Object {
    $tot = $_.Used + $_.Free
    $freePct = [math]::Round(($_.Free / $tot) * 100, 1)
    $flag = 'OK'
    if ($freePct -lt 10) {
        $flag = 'Critical'
        Add-Finding -Severity 'Critical' -Area 'Storage' -Message ("Drive {0}: is critically full ({1:N2} GB free, {2}%). Low SSD space degrades performance and breaks updates/shadow copies." -f $_.Name, ($_.Free / 1GB), $freePct) -NextSkill 'windows-cleanup'
    } elseif ($freePct -lt 15) {
        $flag = 'Warning'
        Add-Finding -Severity 'Warning' -Area 'Storage' -Message ("Drive {0}: is below 15% free ({1:N2} GB free, {2}%)." -f $_.Name, ($_.Free / 1GB), $freePct) -NextSkill 'windows-cleanup'
    }
    [PSCustomObject]@{
        Drive   = $_.Name
        UsedGB  = [math]::Round($_.Used / 1GB, 2)
        FreeGB  = [math]::Round($_.Free / 1GB, 2)
        TotalGB = [math]::Round($tot / 1GB, 1)
        FreePct = $freePct
        Status  = $flag
    }
})

$diskPerf = @(Get-CimInstance -ClassName Win32_PerfFormattedData_PerfDisk_PhysicalDisk | Where-Object { $_.Name -ne '_Total' } | ForEach-Object {
    if ([int]$_.PercentDiskTime -ge 100 -or [int]$_.CurrentDiskQueueLength -ge 2) {
        Add-Finding -Severity 'Warning' -Area 'DiskIO' -Message ("Disk '{0}' is heavily saturated ({1}% active, queue {2})." -f $_.Name, $_.PercentDiskTime, $_.CurrentDiskQueueLength) -NextSkill 'windows-doctor'
    }
    [PSCustomObject]@{
        Name                   = $_.Name
        PercentDiskTime        = [int]$_.PercentDiskTime
        CurrentDiskQueueLength = [int]$_.CurrentDiskQueueLength
    }
})

# 5. True top CPU/Disk IO processes via PerfProc (catches elevated/system workers)
$perfProcs = @(Get-CimInstance -ClassName Win32_PerfFormattedData_PerfProc_Process | Where-Object { $_.Name -notin @('_Total', 'Idle') })
$topCpu = @($perfProcs | Sort-Object PercentProcessorTime -Descending | Select-Object -First $TopProcesses | ForEach-Object {
    [PSCustomObject]@{
        Name          = $_.Name
        PID           = [int]$_.IDProcess
        CpuThreadPct  = [int]$_.PercentProcessorTime
        ReadMBs       = [math]::Round($_.IOReadBytesPersec / 1MB, 2)
        WriteMBs      = [math]::Round($_.IOWriteBytesPersec / 1MB, 2)
        PageFaultsSec = [int]$_.PageFaultsPersec
    }
})
$topIo = @($perfProcs | Where-Object { ($_.IOReadBytesPersec + $_.IOWriteBytesPersec) -gt 0 } | Sort-Object { $_.IOReadBytesPersec + $_.IOWriteBytesPersec } -Descending | Select-Object -First $TopProcesses | ForEach-Object {
    [PSCustomObject]@{
        Name         = $_.Name
        PID          = [int]$_.IDProcess
        ReadMBs      = [math]::Round($_.IOReadBytesPersec / 1MB, 2)
        WriteMBs     = [math]::Round($_.IOWriteBytesPersec / 1MB, 2)
        CpuThreadPct = [int]$_.PercentProcessorTime
    }
})
$topRam = @(Get-Process | Group-Object ProcessName | ForEach-Object {
    $sumBytes = ($_.Group | Measure-Object -Property WorkingSet64 -Sum).Sum
    [PSCustomObject]@{
        Name  = $_.Name
        Count = @($_.Group).Count
        RamMB = [math]::Round($sumBytes / 1MB, 1)
    }
} | Sort-Object RamMB -Descending | Select-Object -First $TopProcesses)

# Detect active updater/sync spikes
$activeUpdaters = @($perfProcs | Where-Object { $_.Name -match '^(TiWorker|TrustedInstaller|BackgroundDownload|OneDrive\.Sync\.Service|mscorsvw|wuauclt)' -and ($_.PercentProcessorTime -ge 15 -or ($_.IOReadBytesPersec + $_.IOWriteBytesPersec) -gt 1MB) } | ForEach-Object { $_.Name })
if ($activeUpdaters.Count -gt 0) {
    Add-Finding -Severity 'Info' -Area 'BackgroundWork' -Message ("Background updaters/sync active right now: {0}. Wait for them to finish before chasing phantom lag." -f ($activeUpdaters -join ', ')) -NextSkill 'windows-doctor'
}

# 6. GPU / Thermal / Recent critical event summary (last 7 days)
$gpus = @(Get-CimInstance -ClassName Win32_VideoController | ForEach-Object {
    [PSCustomObject]@{
        Name                   = $_.Name
        Status                 = $_.Status
        ErrorCode              = $_.ConfigManagerErrorCode
        DriverVersion          = $_.DriverVersion
        CurrentRefreshRate     = $_.CurrentRefreshRate
        VideoMode              = $_.VideoModeDescription
    }
})

$nvidiaSnapshot = $null
if (Get-Command nvidia-smi -ErrorAction SilentlyContinue) {
    $nvOut = (nvidia-smi --query-gpu=name,temperature.gpu,utilization.gpu,power.draw,clocks.current.graphics --format=csv,noheader,nounits 2>$null)
    if ($nvOut) {
        $nvidiaSnapshot = @($nvOut | ForEach-Object { $_.Trim() })
    }
}

$since = (Get-Date).AddDays(-7)
$sysEvents = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; StartTime = $since } -MaxEvents 400 -ErrorAction SilentlyContinue)
$evtThrottle = @($sysEvents | Where-Object { $_.ProviderName -eq 'Microsoft-Windows-Kernel-Processor-Power' -and $_.Id -eq 37 }).Count
$evtVolsnap = @($sysEvents | Where-Object { $_.ProviderName -eq 'Volsnap' -and $_.Id -eq 36 }).Count
$evtTdr = @($sysEvents | Where-Object { $_.ProviderName -eq 'Display' -and $_.Id -eq 4101 }).Count
$evtWhea = @($sysEvents | Where-Object { $_.ProviderName -eq 'Microsoft-Windows-WHEA-Logger' }).Count
$evtKp41 = @($sysEvents | Where-Object { $_.ProviderName -eq 'Microsoft-Windows-Kernel-Power' -and $_.Id -eq 41 }).Count

if ($evtThrottle -gt 0) {
    Add-Finding -Severity 'Warning' -Area 'ThermalPower' -Message ("Firmware CPU speed-limit event (ID 37) logged {0} time(s) in the last 7 days (can be dust/thermals, Balanced mode, or standby limits)." -f $evtThrottle) -NextSkill 'windows-tune'
}
if ($evtVolsnap -gt 0) {
    Add-Finding -Severity 'Warning' -Area 'Storage' -Message ("Volsnap Event ID 36 logged {0} time(s) in the last 7 days (shadow copies aborted due to low disk space)." -f $evtVolsnap) -NextSkill 'windows-cleanup'
}
if ($evtTdr -gt 0) {
    Add-Finding -Severity 'Warning' -Area 'GPU' -Message ("Display driver TDR reset (Event ID 4101) logged {0} time(s) in the last 7 days." -f $evtTdr) -NextSkill 'windows-gpu-recovery'
}
if ($evtWhea -gt 0) {
    Add-Finding -Severity 'Critical' -Area 'Hardware' -Message ("WHEA-Logger hardware error event(s) logged ({0}) in the last 7 days." -f $evtWhea) -NextSkill 'windows-doctor'
}

$result = [PSCustomObject]@{
    Timestamp       = (Get-Date).ToString('o')
    ConfigLoaded    = ($null -ne $config)
    System          = [PSCustomObject]@{
        OSCaption     = if ($os) { $os.Caption } else { $null }
        OSBuild       = if ($os) { $os.BuildNumber } else { $null }
        Architecture  = if ($os) { $os.OSArchitecture } else { $null }
        Manufacturer  = if ($cs) { $cs.Manufacturer } else { $null }
        Model         = if ($cs) { $cs.Model } else { $null }
        BiosVersion   = if ($bios) { $bios.SMBIOSBIOSVersion } else { $null }
        LastBoot      = if ($os -and $os.LastBootUpTime) { $os.LastBootUpTime.ToString('o') } else { $null }
        UptimeDays    = $uptimeDays
        PendingReboot = $pendingReboot
    }
    CpuAndPower     = [PSCustomObject]@{
        Name              = if ($cpuInfo) { $cpuInfo.Name.Trim() } else { $null }
        Cores             = if ($cpuInfo) { [int]$cpuInfo.NumberOfCores } else { $null }
        LogicalProcessors = if ($cpuInfo) { [int]$cpuInfo.NumberOfLogicalProcessors } else { $null }
        LiveLoadPct       = $cpuPct
        PerformancePct    = $cpuPerfPct
        PowerPlan         = $powerPlan
        BatteryPct        = if ($battery) { [int]$battery.EstimatedChargeRemaining } else { $null }
        BatteryStatus     = if ($battery) { [int]$battery.BatteryStatus } else { $null }
        BatteryWearPct    = $batteryWearPct
    }
    Memory          = [PSCustomObject]@{
        UsedGB           = $memUsedGB
        FreeGB           = $memFreeGB
        TotalGB          = $memTotalGB
        UsedPct          = $memUsedPct
        CommitMB         = $commitMB
        CommitLimitMB    = $commitLimitMB
        HardFaultsSec    = $hardFaults
        MemCompressionMB = $memCompMB
    }
    PhysicalDisks   = $physicalDisks
    Volumes         = $volumes
    DiskPerf        = $diskPerf
    TopCpuProcesses = $topCpu
    TopIoProcesses  = $topIo
    TopRamGroups    = $topRam
    Gpus            = $gpus
    NvidiaSmi       = $nvidiaSnapshot
    EventCounts7d   = [PSCustomObject]@{
        FirmwareThrottleId37 = $evtThrottle
        VolsnapId36          = $evtVolsnap
        DisplayTdrId4101     = $evtTdr
        WheaLogger           = $evtWhea
        KernelPowerId41      = $evtKp41
    }
    Findings        = @($findings)
}

if ($Json) {
    $result | ConvertTo-Json -Depth 6
    exit 0
}

Write-Output '=== WINDOWS DOCTOR: SYSTEM TRIAGE ==='
Write-Output ("OS     : {0} ({1}, Build {2})" -f $result.System.OSCaption, $result.System.Architecture, $result.System.OSBuild)
Write-Output ("Model  : {0} {1} | BIOS: {2}" -f $result.System.Manufacturer, $result.System.Model, $result.System.BiosVersion)
Write-Output ("Uptime : {0} days | PendingReboot CBS={1} WU={2} FileRename={3}" -f $uptimeDays, $pendingReboot.CbsRebootPending, $pendingReboot.WuRebootRequired, $pendingReboot.PendingFileRename)
Write-Output ("CPU    : {0} ({1}C/{2}T) | Load: {3}% | Perf: {4}%" -f $result.CpuAndPower.Name, $result.CpuAndPower.Cores, $result.CpuAndPower.LogicalProcessors, $cpuPct, $cpuPerfPct)
Write-Output ("Power  : {0}" -f $powerPlan)
if ($null -ne $result.CpuAndPower.BatteryPct) {
    Write-Output ("Battery: {0}% (Status={1}) | Wear: {2}%" -f $result.CpuAndPower.BatteryPct, $result.CpuAndPower.BatteryStatus, $result.CpuAndPower.BatteryWearPct)
}
Write-Output ("RAM    : {0:N2}/{1:N2} GB ({2}%) | Commit: {3}/{4} MB | HardFaults/s: {5} | MemComp: {6} MB" -f $memUsedGB, $memTotalGB, $memUsedPct, $commitMB, $commitLimitMB, $hardFaults, $memCompMB)

Write-Output ''
Write-Output '=== FINDINGS ==='
if ($findings.Count -eq 0) {
    Write-Output 'No major bottlenecks detected.'
} else {
    $findings | Format-Table -AutoSize -Wrap
}

Write-Output '=== VOLUMES ==='
$volumes | Format-Table -AutoSize

Write-Output '=== LIVE DISK ACTIVITY ==='
$diskPerf | Format-Table -AutoSize

Write-Output '=== TOP CPU (THREAD %) & DISK I/O (PerfProc) ==='
$topCpu | Format-Table -AutoSize

Write-Output '=== TOP RAM GROUPS ==='
$topRam | Format-Table -AutoSize

Write-Output '=== GPUS ==='
$gpus | Format-Table -AutoSize
if ($nvidiaSnapshot) {
    Write-Output ("nvidia-smi (name, tempC, util%, watts, clkMHz): {0}" -f ($nvidiaSnapshot -join ' | '))
}
Write-Output ("Events (7d): Throttle(37)={0} | Volsnap(36)={1} | DisplayTDR(4101)={2} | WHEA={3} | KernelPower(41)={4}" -f $evtThrottle, $evtVolsnap, $evtTdr, $evtWhea, $evtKp41)
