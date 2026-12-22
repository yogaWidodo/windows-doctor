[CmdletBinding()]
param(
    [int]$DurationSeconds = 12,
    [int]$IntervalSeconds = 3,
    [ValidateSet('general', 'lag-spikes', 'battery-drain', 'fan-noise', 'memory-pressure')]
    [string]$Symptom = 'general',
    [switch]$SaveBaseline,
    [switch]$NoHistory,
    [switch]$Json
)

$ErrorActionPreference = 'SilentlyContinue'

$dur = [math]::Max(1, $DurationSeconds)
$intv = [math]::Max(1, $IntervalSeconds)
$sampleCount = [math]::Max(1, [int][math]::Ceiling($dur / $intv))
$hasNvidiaSmi = ($null -ne (Get-Command nvidia-smi -ErrorAction SilentlyContinue))
$hasBattery = ($null -ne (Get-CimInstance -ClassName Win32_Battery | Select-Object -First 1))

$samples = New-Object System.Collections.ArrayList

for ($i = 1; $i -le $sampleCount; $i++) {
    $cpuPerf = Get-CimInstance -ClassName Win32_PerfFormattedData_Counters_ProcessorInformation -Filter "Name='_Total'"
    $diskPerf = Get-CimInstance -ClassName Win32_PerfFormattedData_PerfDisk_PhysicalDisk | Where-Object { $_.Name -ne '_Total' } | Select-Object -First 1
    $os = Get-CimInstance -ClassName Win32_OperatingSystem
    $memPerf = Get-CimInstance -ClassName Win32_PerfFormattedData_PerfOS_Memory

    $cpuPct = if ($cpuPerf) { [int]$cpuPerf.PercentProcessorTime } else { 0 }
    $cpuPerfPct = if ($cpuPerf) { [int]$cpuPerf.PercentProcessorPerformance } else { 0 }
    $diskActive = if ($diskPerf) { [int]$diskPerf.PercentDiskTime } else { 0 }
    $diskQueue = if ($diskPerf) { [int]$diskPerf.CurrentDiskQueueLength } else { 0 }
    $ramUsedGB = if ($os) { [math]::Round(($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) / 1MB, 2) } else { 0.0 }
    $ramUsedPct = if ($os -and $os.TotalVisibleMemorySize -gt 0) { [math]::Round((($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) / $os.TotalVisibleMemorySize) * 100, 1) } else { 0.0 }
    $hardFaults = if ($memPerf) { [int]$memPerf.PagesInputPersec } else { 0 }

    $gpuTempC = $null
    $gpuWatts = $null
    if ($hasNvidiaSmi) {
        $nvCsv = (nvidia-smi --query-gpu=temperature.gpu,power.draw --format=csv,noheader,nounits 2>$null)
        if ($nvCsv) {
            $first = ($nvCsv | Select-Object -First 1).ToString().Trim()
            $parts = @($first -split ',')
            if ($parts.Count -ge 2) {
                $tVal = 0.0
                $wVal = 0.0
                if ([double]::TryParse($parts[0].Trim(), [System.Globalization.NumberStyles]::Any, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$tVal)) {
                    $gpuTempC = [math]::Round($tVal, 1)
                }
                if ([double]::TryParse($parts[1].Trim(), [System.Globalization.NumberStyles]::Any, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$wVal)) {
                    $gpuWatts = [math]::Round($wVal, 2)
                }
            }
        }
    }

    $batDischargeW = $null
    if ($hasBattery) {
        $batStat = Get-CimInstance -Namespace 'root\wmi' -ClassName BatteryStatus | Select-Object -First 1
        if ($batStat -and $batStat.Discharging -and [int]$batStat.DischargeRate -gt 0) {
            $batDischargeW = [math]::Round(([int]$batStat.DischargeRate) / 1000.0, 2)
        }
    }

    $perfProcs = @(Get-CimInstance -ClassName Win32_PerfFormattedData_PerfProc_Process | Where-Object { $_.Name -notin @('_Total', 'Idle') })
    $topCpuObj = $perfProcs | Sort-Object PercentProcessorTime -Descending | Select-Object -First 1
    $topIoObj = $perfProcs | Where-Object { ($_.IOReadBytesPersec + $_.IOWriteBytesPersec) -gt 0 } | Sort-Object { $_.IOReadBytesPersec + $_.IOWriteBytesPersec } -Descending | Select-Object -First 1

    [void]$samples.Add([PSCustomObject]@{
        SampleIndex           = $i
        Time                  = (Get-Date).ToString('HH:mm:ss')
        CpuPct                = $cpuPct
        CpuPerfPct            = $cpuPerfPct
        DiskActivePct         = $diskActive
        DiskQueue             = $diskQueue
        RamUsedGB             = $ramUsedGB
        RamUsedPct            = $ramUsedPct
        HardFaultsSec         = $hardFaults
        GpuTempC              = $gpuTempC
        GpuWatts              = $gpuWatts
        BatteryDischargeWatts = $batDischargeW
        TopCpuProc            = if ($topCpuObj) { $topCpuObj.Name } else { '' }
        TopIoProc             = if ($topIoObj) { $topIoObj.Name } else { '' }
    })

    if ($i -lt $sampleCount) {
        Start-Sleep -Seconds $intv
    }
}

$avgCpu = [math]::Round((($samples | Measure-Object -Property CpuPct -Average).Average), 1)
$peakCpu = [int](($samples | Measure-Object -Property CpuPct -Maximum).Maximum)
$avgDisk = [math]::Round((($samples | Measure-Object -Property DiskActivePct -Average).Average), 1)
$peakDisk = [int](($samples | Measure-Object -Property DiskActivePct -Maximum).Maximum)
$peakFaults = [int](($samples | Measure-Object -Property HardFaultsSec -Maximum).Maximum)

$gpuTemps = @($samples | Where-Object { $null -ne $_.GpuTempC } | ForEach-Object { [double]$_.GpuTempC })
$peakGpuTemp = if ($gpuTemps.Count -gt 0) { [math]::Round((($gpuTemps | Measure-Object -Maximum).Maximum), 1) } else { $null }

$batWattsArr = @($samples | Where-Object { $null -ne $_.BatteryDischargeWatts } | ForEach-Object { [double]$_.BatteryDischargeWatts })
$avgBatWatts = if ($batWattsArr.Count -gt 0) { [math]::Round((($batWattsArr | Measure-Object -Average).Average), 2) } else { $null }

$spikeDetected = ($peakCpu -ge 85 -or $peakDisk -ge 100 -or $peakFaults -ge 1500)

$summary = [PSCustomObject]@{
    AvgCpuPct         = $avgCpu
    PeakCpuPct        = $peakCpu
    AvgDiskActivePct  = $avgDisk
    PeakDiskActivePct = $peakDisk
    PeakHardFaultsSec = $peakFaults
    PeakGpuTempC      = $peakGpuTemp
    AvgBatteryWatts   = $avgBatWatts
    SpikeDetected     = $spikeDetected
}

# Local Longitudinal Patient Chart ($HOME\.windows-doctor\)
$baselineDiff = $null
$historySaved = $false
$baselineSaved = $false

if (-not $NoHistory) {
    $wdRoot = Join-Path $HOME '.windows-doctor'
    $histDir = Join-Path $wdRoot 'history'
    if (-not (Test-Path -LiteralPath $histDir)) {
        New-Item -ItemType Directory -Path $histDir -Force | Out-Null
    }
    $baselinePath = Join-Path $wdRoot 'baseline.json'

    $driveC = Get-PSDrive -Name C -ErrorAction SilentlyContinue
    $cFreeGB = if ($driveC) { [math]::Round($driveC.Free / 1GB, 2) } else { $null }
    $lastRamGB = if ($samples.Count -gt 0) { [double]$samples[-1].RamUsedGB } else { 0.0 }

    $batWear = $null
    if ($hasBattery) {
        $bs = Get-CimInstance -Namespace 'root\wmi' -ClassName BatteryStaticData | Select-Object -First 1
        $bf = Get-CimInstance -Namespace 'root\wmi' -ClassName BatteryFullChargedCapacity | Select-Object -First 1
        if ($bs -and $bf -and $bs.DesignedCapacity -gt 0) {
            $batWear = [math]::Round((1 - ($bf.FullChargedCapacity / $bs.DesignedCapacity)) * 100, 1)
            if ($batWear -lt 0) { $batWear = 0 }
        }
    }

    $enabledStartup = 0
    $saScript = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'windows-tune\scripts\Get-StartupAudit.ps1'
    if (Test-Path -LiteralPath $saScript) {
        $saRaw = (& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $saScript -Json 2>$null) -join "`n"
        if ($saRaw) {
            try {
                $saObj = $saRaw | ConvertFrom-Json
                if ($null -ne $saObj.EnabledActive) { $enabledStartup = [int]$saObj.EnabledActive }
            } catch {
                # Ignore parse error in optional startup diff
            }
        }
    }

    $currentVitals = [PSCustomObject]@{
        Date           = (Get-Date).ToString('o')
        Symptom        = $Symptom
        DriveCFreeGB   = $cFreeGB
        RamUsedGB      = $lastRamGB
        BatteryWearPct = $batWear
        EnabledStartup = $enabledStartup
        Summary        = $summary
    }

    if (Test-Path -LiteralPath $baselinePath) {
        try {
            $base = Get-Content -LiteralPath $baselinePath -Raw | ConvertFrom-Json
            $cDelta = if ($null -ne $cFreeGB -and $null -ne $base.DriveCFreeGB) { [math]::Round($cFreeGB - [double]$base.DriveCFreeGB, 2) } else { $null }
            $rDelta = if ($null -ne $base.RamUsedGB) { [math]::Round($lastRamGB - [double]$base.RamUsedGB, 2) } else { $null }
            $wDelta = if ($null -ne $batWear -and $null -ne $base.BatteryWearPct) { [math]::Round($batWear - [double]$base.BatteryWearPct, 1) } else { $null }
            $sDelta = if ($null -ne $base.EnabledStartup) { $enabledStartup - [int]$base.EnabledStartup } else { $null }
            $baselineDiff = [PSCustomObject]@{
                BaselineDate        = $base.Date
                DriveCFreeDeltaGB   = $cDelta
                RamUsedDeltaGB      = $rDelta
                BatteryWearDeltaPct = $wDelta
                EnabledStartupDelta = $sDelta
            }
        } catch {
            $baselineDiff = $null
        }
    }

    $visitFile = Join-Path $histDir ("visit-{0}.json" -f (Get-Date).ToString('yyyyMMdd-HHmmss'))
    $currentVitals | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $visitFile -Encoding UTF8
    $historySaved = $true

    # Keep only the 20 newest visit files
    $oldVisits = @(Get-ChildItem -LiteralPath $histDir -File -Filter 'visit-*.json' | Sort-Object LastWriteTime -Descending | Select-Object -Skip 20)
    foreach ($ov in $oldVisits) {
        Remove-Item -LiteralPath $ov.FullName -Force -ErrorAction SilentlyContinue
    }

    if ($SaveBaseline -or -not (Test-Path -LiteralPath $baselinePath)) {
        $currentVitals | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $baselinePath -Encoding UTF8
        $baselineSaved = $true
    }
}

$result = [PSCustomObject]@{
    Timestamp       = (Get-Date).ToString('o')
    Symptom         = $Symptom
    DurationSeconds = $dur
    IntervalSeconds = $intv
    SampleCount     = $samples.Count
    Samples         = @($samples)
    Summary         = $summary
    BaselineDiff    = $baselineDiff
    HistorySaved    = $historySaved
    BaselineSaved   = $baselineSaved
}

if ($Json) {
    $result | ConvertTo-Json -Depth 6
    exit 0
}

Write-Output ("=== PATIENT SYMPTOM OBSERVER ({0} | {1} samples over {2}s) ===" -f $Symptom, $samples.Count, $dur)
@($samples) | Select-Object SampleIndex, Time, CpuPct, DiskActivePct, RamUsedPct, HardFaultsSec, GpuTempC, BatteryDischargeWatts, TopCpuProc | Format-Table -AutoSize
Write-Output ("Summary: AvgCPU={0}% (Peak {1}%) | AvgDisk={2}% (Peak {3}%) | PeakHardFaults={4}/s | SpikeDetected={5}" -f $avgCpu, $peakCpu, $avgDisk, $peakDisk, $peakFaults, $spikeDetected)
if ($baselineDiff) {
    Write-Output ("Baseline ({0}): C: Delta={1} GB | RAM Delta={2} GB | BatWear Delta={3}% | Startup Delta={4}" -f $baselineDiff.BaselineDate, $baselineDiff.DriveCFreeDeltaGB, $baselineDiff.RamUsedDeltaGB, $baselineDiff.BatteryWearDeltaPct, $baselineDiff.EnabledStartupDelta)
}
