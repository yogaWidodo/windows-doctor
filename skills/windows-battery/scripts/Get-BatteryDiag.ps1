[CmdletBinding()]
param(
    [int]$SampleSeconds = 5,
    [switch]$Json
)

$ErrorActionPreference = 'SilentlyContinue'
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$prescriptions = New-Object System.Collections.ArrayList

function Add-Rx {
    param(
        [string]$Id,
        [string]$Priority,
        [string]$ObservedEvidence,
        [string]$Prescription,
        [string]$FixType,
        [string]$EstimatedImpact
    )
    [void]$prescriptions.Add([PSCustomObject]@{
        Id               = $Id
        Priority         = $Priority
        ObservedEvidence = $ObservedEvidence
        Prescription     = $Prescription
        FixType          = $FixType
        EstimatedImpact  = $EstimatedImpact
    })
}

# 1. Battery presence & health
$winBat = Get-CimInstance -ClassName Win32_Battery | Select-Object -First 1
$hasBattery = ($null -ne $winBat)

$health = [PSCustomObject]@{
    HasBattery        = $hasBattery
    DesignedCapMWh    = $null
    FullChargedCapMWh = $null
    WearPct           = $null
    CycleCount        = $null
    EstimatedPct      = if ($winBat) { [int]$winBat.EstimatedChargeRemaining } else { $null }
    BatteryStatusCode = if ($winBat) { [int]$winBat.BatteryStatus } else { $null }
}

$livePower = [PSCustomObject]@{
    PowerOnline           = $null
    Charging              = $null
    Discharging           = $null
    RemainingCapMWh       = $null
    VoltageMV             = $null
    DischargeRateMW       = $null
    DischargeWatts        = $null
    ChargeRateWatts       = $null
    EstimatedRuntimeHours = $null
}

if ($hasBattery) {
    $batStatic = Get-CimInstance -Namespace 'root\wmi' -ClassName BatteryStaticData | Select-Object -First 1
    $batFull = Get-CimInstance -Namespace 'root\wmi' -ClassName BatteryFullChargedCapacity | Select-Object -First 1
    $batCycle = Get-CimInstance -Namespace 'root\wmi' -ClassName BatteryCycleCount | Select-Object -First 1
    $batStat = Get-CimInstance -Namespace 'root\wmi' -ClassName BatteryStatus | Select-Object -First 1

    if ($batStatic -and $batStatic.DesignedCapacity -gt 0) {
        $health.DesignedCapMWh = [int]$batStatic.DesignedCapacity
    }
    if ($batFull -and $batFull.FullChargedCapacity -gt 0) {
        $health.FullChargedCapMWh = [int]$batFull.FullChargedCapacity
    }
    if ($health.DesignedCapMWh -and $health.FullChargedCapMWh) {
        $wear = [math]::Round((1 - ($health.FullChargedCapMWh / $health.DesignedCapMWh)) * 100, 1)
        if ($wear -lt 0) { $wear = 0 }
        $health.WearPct = $wear
    }
    if ($batCycle -and $null -ne $batCycle.CycleCount) {
        $health.CycleCount = [int]$batCycle.CycleCount
    }

    if ($batStat) {
        $livePower.PowerOnline = [bool]$batStat.PowerOnline
        $livePower.Charging = [bool]$batStat.Charging
        $livePower.Discharging = [bool]$batStat.Discharging
        $livePower.RemainingCapMWh = [int]$batStat.RemainingCapacity
        $livePower.VoltageMV = [int]$batStat.Voltage
        if ($batStat.Discharging -and [int]$batStat.DischargeRate -gt 0) {
            $dRate = [int]$batStat.DischargeRate
            $livePower.DischargeRateMW = $dRate
            $livePower.DischargeWatts = [math]::Round($dRate / 1000.0, 2)
            if ($livePower.RemainingCapMWh -gt 0) {
                $livePower.EstimatedRuntimeHours = [math]::Round($livePower.RemainingCapMWh / $dRate, 2)
            }
        }
        if ($batStat.Charging -and [int]$batStat.ChargeRate -gt 0) {
            $livePower.ChargeRateWatts = [math]::Round(([int]$batStat.ChargeRate) / 1000.0, 2)
        }
    }

    if ($null -ne $health.WearPct -and $health.WearPct -ge 25) {
        Add-Rx -Id 'battery-wear' -Priority 'Preventive' `
            -ObservedEvidence ("Battery wear is {0}% ({1} mWh / {2} mWh designed)." -f $health.WearPct, $health.FullChargedCapMWh, $health.DesignedCapMWh) `
            -Prescription 'Enable OEM battery conservation limit (60-80% max charge) while mostly plugged in; consider battery replacement if runtime falls below your needs.' `
            -FixType 'Manual Habit' -EstimatedImpact 'Slows further capacity degradation'
    }
    if ($livePower.Discharging -and $null -ne $livePower.DischargeWatts -and $livePower.DischargeWatts -ge 20) {
        Add-Rx -Id 'high-discharge-rate' -Priority 'Urgent' `
            -ObservedEvidence ("High live battery discharge: {0} W (est. {1} h left)." -f $livePower.DischargeWatts, $livePower.EstimatedRuntimeHours) `
            -Prescription 'Reduce screen brightness, close top background CPU/dGPU apps listed below, switch to Balanced/Quiet power mode, and ensure the discrete GPU is idle on battery.' `
            -FixType 'Windows Setting / BIOS' -EstimatedImpact 'Can cut idle draw by 5-15 W'
    }
}

# 2. Discrete GPU awake / MUX mode check
$activeGpus = @(Get-CimInstance -ClassName Win32_VideoController)
$pnpGpus = @(Get-PnpDevice -Class Display)
$phantomIgpu = @($pnpGpus | Where-Object { $_.Status -ne 'OK' -and $_.Problem -eq 'CM_PROB_PHANTOM' -and $_.FriendlyName -match 'Intel|AMD Radeon\(TM\) Graphics|Radeon Graphics' })
$muxDiscreteOnly = ($activeGpus.Count -eq 1 -and $phantomIgpu.Count -gt 0 -and $activeGpus[0].Name -match 'NVIDIA|GeForce|RTX|GTX|Radeon RX')

$nvidiaState = $null
$nvidiaComputeApps = @()
if (Get-Command nvidia-smi -ErrorAction SilentlyContinue) {
    $nvCsv = (nvidia-smi --query-gpu=name,power.draw,utilization.gpu,temperature.gpu,clocks.current.graphics --format=csv,noheader,nounits 2>$null)
    if ($nvCsv) {
        $first = ($nvCsv | Select-Object -First 1).ToString().Trim()
        $parts = @($first -split ',')
        if ($parts.Count -ge 5) {
            $dWatts = 0.0
            $dUtil = 0
            $dTemp = 0.0
            [void][double]::TryParse($parts[1].Trim(), [System.Globalization.NumberStyles]::Any, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$dWatts)
            [void][int]::TryParse($parts[2].Trim(), [ref]$dUtil)
            [void][double]::TryParse($parts[3].Trim(), [System.Globalization.NumberStyles]::Any, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$dTemp)
            $nvidiaState = [PSCustomObject]@{
                Name    = $parts[0].Trim()
                Watts   = [math]::Round($dWatts, 2)
                UtilPct = $dUtil
                TempC   = [math]::Round($dTemp, 1)
                ClockMHz = $parts[4].Trim()
            }
        }
    }
    $appCsv = (nvidia-smi --query-compute-apps=pid,process_name,used_memory --format=csv,noheader,nounits 2>$null)
    if ($appCsv) {
        $nvidiaComputeApps = @($appCsv | Where-Object { $_ -and $_.ToString().Trim() -ne '' } | ForEach-Object { $_.ToString().Trim() })
    }
}

if ($muxDiscreteOnly -and $hasBattery) {
    $prio = if ($livePower.PowerOnline -eq $false) { 'Urgent' } else { 'Recommended' }
    Add-Rx -Id 'mux-discrete-only' -Priority $prio `
        -ObservedEvidence ("Only dGPU '{0}' is active while iGPU is disconnected (Discrete-only MUX mode)." -f $activeGpus[0].Name) `
        -Prescription 'Switch BIOS/OEM utility Graphics Mode back to Hybrid/Dynamic/Optimus when traveling on battery so the dGPU can sleep.' `
        -FixType 'Windows Setting / BIOS' -EstimatedImpact 'Often +1.5 to +3 hours battery life'
}
if ($nvidiaState -and $hasBattery -and $livePower.PowerOnline -eq $false -and $nvidiaState.Watts -ge 10) {
    Add-Rx -Id 'dgpu-awake-on-battery' -Priority 'Urgent' `
        -ObservedEvidence ("NVIDIA dGPU '{0}' is drawing {1} W ({2}% util) while on battery." -f $nvidiaState.Name, $nvidiaState.Watts, $nvidiaState.UtilPct) `
        -Prescription 'Close GPU-accelerated background apps or assign them to Power Saving (iGPU) in Settings -> System -> Display -> Graphics.' `
        -FixType 'Windows Setting / BIOS' -EstimatedImpact ("Saves ~{0:N1} W continuously" -f $nvidiaState.Watts)
}

# 3. High refresh rate on battery
$displays = @($activeGpus | Where-Object { $null -ne $_.CurrentRefreshRate -and [int]$_.CurrentRefreshRate -gt 0 } | ForEach-Object {
    [PSCustomObject]@{
        Gpu        = $_.Name
        RefreshHz  = [int]$_.CurrentRefreshRate
        Resolution = $_.VideoModeDescription
    }
})
$highHz = @($displays | Where-Object { $_.RefreshHz -ge 120 })
if ($hasBattery -and $livePower.PowerOnline -eq $false -and $highHz.Count -gt 0) {
    Add-Rx -Id 'high-refresh-on-battery' -Priority 'Recommended' `
        -ObservedEvidence ("Display running at {0} Hz while unplugged." -f $highHz[0].RefreshHz) `
        -Prescription 'Drop refresh rate to 60 Hz on battery (or enable Dynamic Refresh Rate if supported) in Settings -> System -> Display -> Advanced display.' `
        -FixType 'Windows Setting / BIOS' -EstimatedImpact 'Often +30 to +60 min battery life'
}

# 4. Power scheme & sleep states (Modern Standby S0 vs S3)
$powerPlan = ((powercfg /getactivescheme 2>$null) -join ' ').Trim()
$sleepStatesRaw = ((powercfg /a 2>$null) -join "`n").Trim()
$modernStandby = ($sleepStatesRaw -match 'S0 Low Power Idle')

if ($hasBattery -and $powerPlan -match 'High performance|Ultimate Performance|Performance Mode') {
    $prio = if ($livePower.PowerOnline -eq $false) { 'Urgent' } else { 'Preventive' }
    Add-Rx -Id 'perf-power-plan' -Priority $prio `
        -ObservedEvidence ("Active power plan is '{0}'." -f $powerPlan) `
        -Prescription 'Switch Windows Power Mode to Best Power Efficiency / Balanced when unplugged.' `
        -FixType 'Windows Setting / BIOS' -EstimatedImpact 'Lowers idle CPU clocks and heat'
}

# 5. Live background energy consumers (sampled CPU delta across logical cores)
$cpuInfo = Get-CimInstance -ClassName Win32_Processor | Select-Object -First 1
$logicalCores = if ($cpuInfo -and $cpuInfo.NumberOfLogicalProcessors -gt 0) { [int]$cpuInfo.NumberOfLogicalProcessors } else { 1 }
$waitSec = if ($SampleSeconds -lt 1) { 1 } else { $SampleSeconds }

$snap1 = @{}
foreach ($p in @(Get-Process)) {
    if ($null -ne $p.CPU) {
        $snap1[$p.Id] = [double]$p.CPU
    }
}
Start-Sleep -Seconds $waitSec
$deltas = New-Object System.Collections.ArrayList
foreach ($p in @(Get-Process)) {
    if ($snap1.ContainsKey($p.Id) -and $null -ne $p.CPU) {
        $d = [double]$p.CPU - $snap1[$p.Id]
        if ($d -gt 0) {
            [void]$deltas.Add([PSCustomObject]@{
                Name   = $p.ProcessName
                CpuPct = [math]::Round(($d / $waitSec / $logicalCores) * 100, 2)
                RamMB  = [math]::Round($p.WorkingSet64 / 1MB, 1)
            })
        }
    }
}
$topEnergyProcs = @($deltas | Group-Object Name | ForEach-Object {
    [PSCustomObject]@{
        Name      = $_.Name
        Count     = @($_.Group).Count
        CpuPct    = [math]::Round((($_.Group | Measure-Object -Property CpuPct -Sum).Sum), 2)
        RamMB     = [math]::Round((($_.Group | Measure-Object -Property RamMB -Sum).Sum), 1)
    }
} | Sort-Object CpuPct -Descending | Select-Object -First 10)

$cpuHog = @($topEnergyProcs | Where-Object { $_.CpuPct -ge 10 })
if ($hasBattery -and $livePower.PowerOnline -eq $false -and $cpuHog.Count -gt 0) {
    Add-Rx -Id 'background-cpu-drain' -Priority 'Recommended' `
        -ObservedEvidence ("Top active process on battery: '{0}' ({1}% total CPU)." -f $cpuHog[0].Name, $cpuHog[0].CpuPct) `
        -Prescription ("Inspect or close '{0}' while unplugged, or pause background sync/indexing if active." -f $cpuHog[0].Name) `
        -FixType 'Manual Habit' -EstimatedImpact 'Reduces sustained CPU wattage'
}

# 6. Modern Standby / wake events (last 7 days) + powercfg /requests
$since7d = (Get-Date).AddDays(-7)
$pwrEvents = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; StartTime = $since7d } -MaxEvents 400 -ErrorAction SilentlyContinue)
$msEnterCount = @($pwrEvents | Where-Object { $_.ProviderName -eq 'Microsoft-Windows-Kernel-Power' -and $_.Id -eq 506 }).Count
$msExitCount = @($pwrEvents | Where-Object { $_.ProviderName -eq 'Microsoft-Windows-Kernel-Power' -and $_.Id -eq 507 }).Count
$lastWake = $pwrEvents | Where-Object { $_.ProviderName -eq 'Microsoft-Windows-Power-Troubleshooter' -and $_.Id -eq 1 } | Select-Object -First 1
$lastWakeSource = ''
if ($lastWake -and $lastWake.Message -match 'Wake Source:\s*(.+)') {
    $lastWakeSource = $Matches[1].Trim()
}

$powerRequests = $null
if ($isAdmin) {
    $powerRequests = ((& powercfg.exe /requests 2>&1) -join "`n").Trim()
} else {
    $powerRequests = 'RequiresAdmin (use Invoke-AdminTasks.ps1 with Type=GetPowerRequests)'
}

if ($modernStandby -and $msEnterCount -ge 10) {
    Add-Rx -Id 'modern-standby-drain' -Priority 'Recommended' `
        -ObservedEvidence ("Modern Standby (S0) supported; {0} sleep-entry events in last 7 days." -f $msEnterCount) `
        -Prescription 'If the laptop gets warm or drains in your bag, use Hibernate instead of Sleep and run GetPowerRequests via Invoke-AdminTasks.ps1 to catch active wake locks.' `
        -FixType '1-Click Windows UAC' -EstimatedImpact 'Eliminates warm-bag sleep drain'
}

$result = [PSCustomObject]@{
    Timestamp         = (Get-Date).ToString('o')
    IsAdmin           = $isAdmin
    HasBattery        = $hasBattery
    Health            = $health
    LivePower         = $livePower
    PowerPlan         = $powerPlan
    ModernStandbyS0   = $modernStandby
    MuxDiscreteOnly   = $muxDiscreteOnly
    NvidiaState       = $nvidiaState
    NvidiaComputeApps = $nvidiaComputeApps
    Displays          = $displays
    TopEnergyProcs    = $topEnergyProcs
    Standby7d         = [PSCustomObject]@{
        EnterCount     = $msEnterCount
        ExitCount      = $msExitCount
        LastWakeSource = $lastWakeSource
    }
    PowerRequests     = $powerRequests
    Prescriptions     = @($prescriptions)
}

if ($Json) {
    $result | ConvertTo-Json -Depth 6
    exit 0
}

Write-Output '=== WINDOWS BATTERY & POWER DOCTOR ==='
if (-not $hasBattery) {
    Write-Output 'Battery: Not detected (desktop or VM environment).'
} else {
    Write-Output ("Battery: {0}% | Wear: {1}% ({2}/{3} mWh) | Cycles: {4}" -f $health.EstimatedPct, $health.WearPct, $health.FullChargedCapMWh, $health.DesignedCapMWh, $health.CycleCount)
    Write-Output ("Power  : Online={0} | Charging={1} | Discharging={2} | Drain={3} W | EstRuntime={4} h" -f $livePower.PowerOnline, $livePower.Charging, $livePower.Discharging, $livePower.DischargeWatts, $livePower.EstimatedRuntimeHours)
}
Write-Output ("Plan   : {0} | ModernStandbyS0={1} | MuxDiscreteOnly={2}" -f $powerPlan, $modernStandby, $muxDiscreteOnly)
if ($nvidiaState) {
    Write-Output ("dGPU   : {0} | {1} W | {2}% util | {3} C" -f $nvidiaState.Name, $nvidiaState.Watts, $nvidiaState.UtilPct, $nvidiaState.TempC)
}
if ($topEnergyProcs.Count -gt 0) {
    Write-Output ''
    Write-Output ("=== TOP ENERGY PROCESSES ({0}s sample) ===" -f $waitSec)
    $topEnergyProcs | Format-Table -AutoSize
}
Write-Output '=== PERSONALIZED PRESCRIPTIONS (Rx) ==='
if ($prescriptions.Count -eq 0) {
    Write-Output 'No active battery-drain culprits detected right now.'
} else {
    @($prescriptions) | Select-Object Priority, Id, ObservedEvidence, Prescription | Format-Table -AutoSize -Wrap
}
