[CmdletBinding()]
param(
    [string]$Symptom = 'General system health checkup',
    [int]$ObserveSeconds = 6,
    [int]$IntervalSeconds = 2,
    [string]$OutputPath = '',
    [switch]$Open,
    [switch]$NoHistory,
    [switch]$Json
)

$ErrorActionPreference = 'SilentlyContinue'

function Encode-Html {
    param([object]$Value)
    if ($null -eq $Value) { return '' }
    return [System.Net.WebUtility]::HtmlEncode([string]$Value)
}

function Invoke-SiblingJson {
    param([string]$ScriptPath, [string[]]$ExtraArgs = @())
    if (-not (Test-Path -LiteralPath $ScriptPath)) { return $null }
    $callArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $ScriptPath) + $ExtraArgs + @('-Json')
    $raw = (& powershell.exe @callArgs 2>$null) -join "`n"
    if (-not $raw) { return $null }
    try {
        return ($raw | ConvertFrom-Json)
    } catch {
        return $null
    }
}

$scriptsDir = $PSScriptRoot
$skillsRoot = Split-Path -Parent (Split-Path -Parent $scriptsDir)

$triageScript = Join-Path $scriptsDir 'Invoke-SystemTriage.ps1'
$watchScript = Join-Path $scriptsDir 'Watch-PatientSymptoms.ps1'
$batteryScript = Join-Path $skillsRoot 'windows-battery\scripts\Get-BatteryDiag.ps1'
$startupScript = Join-Path $skillsRoot 'windows-tune\scripts\Get-StartupAudit.ps1'

$triage = Invoke-SiblingJson -ScriptPath $triageScript
$watchArgs = @('-DurationSeconds', [string]([math]::Max(1, $ObserveSeconds)), '-IntervalSeconds', [string]([math]::Max(1, $IntervalSeconds)))
if ($NoHistory) { $watchArgs += '-NoHistory' }
$watch = Invoke-SiblingJson -ScriptPath $watchScript -ExtraArgs $watchArgs
$battery = Invoke-SiblingJson -ScriptPath $batteryScript -ExtraArgs @('-SampleSeconds', '2')
$startup = Invoke-SiblingJson -ScriptPath $startupScript

# 1. Personalized Health Score & Deduplicated Rx Prescriptions
$score = 100
$deductions = New-Object System.Collections.ArrayList
$prescriptions = New-Object System.Collections.ArrayList
$healthyChecks = New-Object System.Collections.ArrayList
$rxSeen = @{}

function Add-Deduction {
    param([int]$Points, [string]$Reason)
    $script:score -= $Points
    if ($script:score -lt 0) { $script:score = 0 }
    [void]$deductions.Add([PSCustomObject]@{ Points = $Points; Reason = $Reason })
}

function Add-Prescription {
    param(
        [string]$Key,
        [string]$Priority,
        [string]$Title,
        [string]$ObservedOnYourPc,
        [string]$Prescription,
        [string]$Command,
        [string]$ExecutionMode,
        [string]$ExpectedImpact
    )
    if ($rxSeen.ContainsKey($Key)) { return }
    $rxSeen[$Key] = $true
    $rxNum = ("Rx-{0}" -f ($prescriptions.Count + 1))
    [void]$prescriptions.Add([PSCustomObject]@{
        RxNumber         = $rxNum
        Priority         = $Priority
        Title            = $Title
        ObservedOnYourPc = $ObservedOnYourPc
        Prescription     = $Prescription
        Command          = $Command
        ExecutionMode    = $ExecutionMode
        ExpectedImpact   = $ExpectedImpact
    })
}

# Storage checks
if ($triage -and $triage.Volumes) {
    $lowVol = @($triage.Volumes | Where-Object { $_.FreePct -lt 15 })
    if ($lowVol.Count -gt 0) {
        $v = $lowVol[0]
        if ($v.FreePct -lt 10) {
            Add-Deduction -Points 25 -Reason ("Drive {0}: critically full ({1}% free)" -f $v.Drive, $v.FreePct)
            Add-Prescription -Key 'storage-low' -Priority 'Urgent' -Title ("Free space on drive {0}:" -f $v.Drive) `
                -ObservedOnYourPc ("Drive {0}: has {1} GB free ({2}% of {3} GB)." -f $v.Drive, $v.FreeGB, $v.FreePct, $v.TotalGB) `
                -Prescription 'Scan caches with Measure-DiskFootprint.ps1 and preview Tier 1 safe cleanup.' `
                -Command '.\skills\windows-cleanup\scripts\Clear-SafeCaches.ps1 -Targets Tier1' `
                -ExecutionMode 'Dry-Run Script' -ExpectedImpact 'Restores SSD write speed and prevents Volsnap/update failures'
        } else {
            Add-Deduction -Points 10 -Reason ("Drive {0}: below 15% free ({1}% free)" -f $v.Drive, $v.FreePct)
            Add-Prescription -Key 'storage-low' -Priority 'Recommended' -Title ("Reclaim space on drive {0}:" -f $v.Drive) `
                -ObservedOnYourPc ("Drive {0}: has {1} GB free ({2}%)." -f $v.Drive, $v.FreeGB, $v.FreePct) `
                -Prescription 'Run the fast robocopy storage scan to reclaim old dev/browser/shader caches.' `
                -Command '.\skills\windows-cleanup\scripts\Measure-DiskFootprint.ps1' `
                -ExecutionMode 'Dry-Run Script' -ExpectedImpact 'Brings SSD headroom above 15-20%'
        }
    } else {
        $cVol = $triage.Volumes | Where-Object { $_.Drive -eq 'C' } | Select-Object -First 1
        if ($cVol) {
            [void]$healthyChecks.Add(("Drive C: has healthy headroom ({0} GB free, {1}%)." -f $cVol.FreeGB, $cVol.FreePct))
        }
    }
}

# Physical disk health
if ($triage -and $triage.PhysicalDisks) {
    $badDisk = @($triage.PhysicalDisks | Where-Object { $_.HealthStatus -and $_.HealthStatus -ne 'Healthy' })
    if ($badDisk.Count -gt 0) {
        Add-Deduction -Points 30 -Reason ("Disk health warning: {0}" -f $badDisk[0].FriendlyName)
        Add-Prescription -Key 'disk-health' -Priority 'Urgent' -Title 'Back up data and check SSD/HDD health' `
            -ObservedOnYourPc ("Disk '{0}' reports status '{1}'." -f $badDisk[0].FriendlyName, $badDisk[0].HealthStatus) `
            -Prescription 'Back up important files immediately and inspect full SMART attributes.' `
            -Command 'Get-PhysicalDisk | Get-StorageReliabilityCounter | Format-List' `
            -ExecutionMode 'Manual Habit' -ExpectedImpact 'Prevents unexpected data loss'
    } else {
        [void]$healthyChecks.Add('All physical disks report Healthy operational status.')
    }
}

# Memory & paging
if ($triage -and $triage.Memory) {
    $m = $triage.Memory
    if ($m.UsedPct -ge 85) {
        Add-Deduction -Points 18 -Reason ("High RAM usage ({0}%)" -f $m.UsedPct)
        Add-Prescription -Key 'ram-high' -Priority 'Urgent' -Title 'Reduce memory pressure and paging' `
            -ObservedOnYourPc ("RAM is {0}% used ({1}/{2} GB) with {3} hard faults/s." -f $m.UsedPct, $m.UsedGB, $m.TotalGB, $m.HardFaultsSec) `
            -Prescription 'Close unused browser engines, cap WSL2 RAM via .wslconfig, and trim background startup apps.' `
            -Command '.\skills\windows-tune\scripts\Invoke-SystemTuneCheck.ps1' `
            -ExecutionMode 'Dry-Run Script' -ExpectedImpact 'Frees 1-3 GB RAM and reduces stutter'
    } elseif ($m.UsedPct -ge 75) {
        Add-Deduction -Points 8 -Reason ("Elevated RAM usage ({0}%)" -f $m.UsedPct)
        Add-Prescription -Key 'ram-high' -Priority 'Recommended' -Title 'Tune browser and background RAM usage' `
            -ObservedOnYourPc ("RAM is {0}% used ({1}/{2} GB)." -f $m.UsedPct, $m.UsedGB, $m.TotalGB) `
            -Prescription 'Enable Chrome Memory Saver / Edge Sleeping Tabs and review startup apps.' `
            -Command '.\skills\windows-tune\scripts\Invoke-SystemTuneCheck.ps1' `
            -ExecutionMode 'Dry-Run Script' -ExpectedImpact 'Improves multitasking headroom'
    } else {
        [void]$healthyChecks.Add(("RAM usage is comfortable ({0}% used, {1} GB free)." -f $m.UsedPct, $m.FreeGB))
    }
}

# Uptime & pending reboot
if ($triage -and $triage.System) {
    if ($triage.System.UptimeDays -ge 7) {
        Add-Deduction -Points 8 -Reason ("Long uptime ({0} days)" -f $triage.System.UptimeDays)
        Add-Prescription -Key 'uptime-reboot' -Priority 'Recommended' -Title 'Perform a full Restart' `
            -ObservedOnYourPc ("System uptime is {0} days without a full kernel reset." -f $triage.System.UptimeDays) `
            -Prescription 'Use Start -> Power -> Restart (not Shut down) so Fast Startup does not keep stale kernel/driver state.' `
            -Command 'Restart-Computer -Confirm' `
            -ExecutionMode 'Manual Habit' -ExpectedImpact 'Clears memory leaks and pending file renames'
    } else {
        [void]$healthyChecks.Add(("Fresh boot session (uptime {0} days)." -f $triage.System.UptimeDays))
    }
}

# Live observation spikes
if ($watch -and $watch.Summary -and $watch.Summary.SpikeDetected) {
    Add-Deduction -Points 10 -Reason 'Live CPU/disk/paging spike observed'
    Add-Prescription -Key 'live-spike' -Priority 'Recommended' -Title 'Inspect live CPU/disk spike source' `
        -ObservedOnYourPc ("Observed peak CPU {0}%, peak Disk {1}%, peak HardFaults {2}/s." -f $watch.Summary.PeakCpuPct, $watch.Summary.PeakDiskActivePct, $watch.Summary.PeakHardFaultsSec) `
        -Prescription 'Run a longer observation window while reproducing the stutter to pinpoint the exact process.' `
        -Command '.\skills\windows-doctor\scripts\Watch-PatientSymptoms.ps1 -DurationSeconds 30 -IntervalSeconds 3 -Symptom lag-spikes' `
        -ExecutionMode 'Dry-Run Script' -ExpectedImpact 'Captures intermittent lag culprits directly'
} elseif ($watch -and $watch.Summary) {
    [void]$healthyChecks.Add(("Live {0}s observation stayed smooth (avg CPU {1}%, avg Disk {2}%)." -f $watch.DurationSeconds, $watch.Summary.AvgCpuPct, $watch.Summary.AvgDiskActivePct))
}

# GPU health & thermal events
if ($triage -and $triage.Gpus) {
    $badGpus = @($triage.Gpus | Where-Object { $_.ErrorCode -and [int]$_.ErrorCode -ne 0 })
    if ($badGpus.Count -gt 0) {
        Add-Deduction -Points 20 -Reason 'GPU reporting device error'
        Add-Prescription -Key 'gpu-error' -Priority 'Urgent' -Title 'Diagnose GPU driver error' `
            -ObservedOnYourPc ("'{0}' reports error code {1}." -f $badGpus[0].Name, $badGpus[0].ErrorCode) `
            -Prescription 'Inspect DriverStore collisions and setupapi.dev.log with Get-DisplayDiag.ps1.' `
            -Command '.\skills\windows-gpu-recovery\scripts\Get-DisplayDiag.ps1' `
            -ExecutionMode 'Dry-Run Script' -ExpectedImpact 'Fixes display crashes/flicker without wiping data'
    } else {
        [void]$healthyChecks.Add('All active display adapters report Status OK (error code 0).')
    }
}
if ($triage -and $triage.EventCounts7d -and $triage.EventCounts7d.FirmwareThrottleId37 -gt 0) {
    Add-Deduction -Points 5 -Reason 'Firmware CPU throttle event (ID 37) in last 7 days'
    Add-Prescription -Key 'thermal-throttle' -Priority 'Preventive' -Title 'Check laptop cooling and dust buildup' `
        -ObservedOnYourPc ("Kernel-Processor-Power Event ID 37 logged {0} time(s) in the last 7 days." -f $triage.EventCounts7d.FirmwareThrottleId37) `
        -Prescription 'Clean intake vents/fan fins with short compressed-air bursts (power off, hold blades still) and monitor CPU temps with HWiNFO64.' `
        -Command 'Get-WinEvent -FilterHashtable @{LogName=''System'';Id=37} -MaxEvents 5' `
        -ExecutionMode 'Manual Habit' -ExpectedImpact 'Reduces thermal throttling under sustained load'
}

# Battery prescriptions
if ($battery -and $battery.HasBattery -and $battery.Prescriptions) {
    foreach ($bp in @($battery.Prescriptions)) {
        $pts = if ($bp.Priority -eq 'Urgent') { 12 } elseif ($bp.Priority -eq 'Recommended') { 6 } else { 3 }
        Add-Deduction -Points $pts -Reason ("Battery: {0}" -f $bp.Id)
        $bCmd = if ($bp.Id -eq 'modern-standby-drain') {
            '.\skills\windows-doctor\scripts\Invoke-AdminTasks.ps1 -TasksJson ''[{"Type":"GetPowerRequests"}]'''
        } else {
            '.\skills\windows-battery\scripts\Get-BatteryDiag.ps1 -SampleSeconds 10'
        }
        Add-Prescription -Key ("bat-" + $bp.Id) -Priority $bp.Priority -Title ("Battery: {0}" -f $bp.Id) `
            -ObservedOnYourPc $bp.ObservedEvidence `
            -Prescription $bp.Prescription `
            -Command $bCmd `
            -ExecutionMode $bp.FixType -ExpectedImpact $bp.EstimatedImpact
    }
} elseif ($battery -and $battery.HasBattery) {
    [void]$healthyChecks.Add(("Battery health checked ({0}% charge, wear {1}%)." -f $battery.Health.EstimatedPct, $battery.Health.WearPct))
}

# Startup orphans / bloat
if ($startup -and $startup.Orphaned -gt 0) {
    Add-Deduction -Points 3 -Reason ("{0} orphaned startup entry/entries" -f $startup.Orphaned)
    Add-Prescription -Key 'startup-orphans' -Priority 'Preventive' -Title 'Clean stale orphaned startup entries' `
        -ObservedOnYourPc ("{0} orphaned startup entry/entries left by uninstalled apps." -f $startup.Orphaned) `
        -Prescription 'Inspect orphaned entries and remove stale StartupApproved flags safely.' `
        -Command '.\skills\windows-tune\scripts\Get-StartupAudit.ps1' `
        -ExecutionMode 'Dry-Run Script' -ExpectedImpact 'Keeps Task Manager Startup tab clean'
} elseif ($startup) {
    [void]$healthyChecks.Add(("Startup tab is clean ({0} active enabled, 0 orphaned)." -f $startup.EnabledActive))
}

$grade = if ($score -ge 85) { 'Healthy' } elseif ($score -ge 65) { 'Needs Attention' } else { 'Action Required' }
$gradeColor = if ($score -ge 85) { '#3fb950' } elseif ($score -ge 65) { '#d29922' } else { '#f85149' }

# 2. Build SVG chart helper for observed samples
function Build-SparkSvg {
    param([object[]]$SampleList, [string]$PropName, [string]$StrokeColor, [double]$MaxCap)
    if (-not $SampleList -or $SampleList.Count -eq 0) {
        return '<div class="muted">No samples</div>'
    }
    $w = 340
    $h = 74
    $pad = 8
    $count = $SampleList.Count
    $vals = @($SampleList | ForEach-Object { [double]$_.$PropName })
    $maxObserved = [double](($vals | Measure-Object -Maximum).Maximum)
    $top = [math]::Max($MaxCap, $maxObserved)
    if ($top -le 0) { $top = 100 }

    $pts = New-Object System.Collections.ArrayList
    $bars = New-Object System.Collections.ArrayList
    for ($idx = 0; $idx -lt $count; $idx++) {
        $v = [double]$vals[$idx]
        $x = if ($count -eq 1) { [math]::Round($w / 2, 1) } else { [math]::Round($pad + ($idx * (($w - 2 * $pad) / ($count - 1))), 1) }
        $y = [math]::Round(($h - $pad) - (($v / $top) * ($h - 2 * $pad)), 1)
        [void]$pts.Add(("{0},{1}" -f $x, $y))
        [void]$bars.Add(('<circle cx="{0}" cy="{1}" r="3" fill="{2}" />' -f $x, $y, $StrokeColor))
    }
    $polyStr = ($pts -join ' ')
    $circles = ($bars -join '')
    return ('<svg viewBox="0 0 {0} {1}" width="100%" height="{1}" xmlns="http://www.w3.org/2000/svg"><line x1="{2}" y1="{3}" x2="{4}" y2="{3}" stroke="#262c36" stroke-width="1" /><polyline fill="none" stroke="{5}" stroke-width="2.2" points="{6}" />{7}</svg>' -f $w, $h, $pad, ($h - $pad), ($w - $pad), $StrokeColor, $polyStr, $circles)
}

$samplesArr = if ($watch -and $watch.Samples) { @($watch.Samples) } else { @() }
$cpuSvg = Build-SparkSvg -SampleList $samplesArr -PropName 'CpuPct' -StrokeColor '#58a6ff' -MaxCap 100
$diskSvg = Build-SparkSvg -SampleList $samplesArr -PropName 'DiskActivePct' -StrokeColor '#3fb950' -MaxCap 100
$ramSvg = Build-SparkSvg -SampleList $samplesArr -PropName 'RamUsedPct' -StrokeColor '#d29922' -MaxCap 100

# 3. Render HTML fragments safely (all dynamic values HTML-encoded!)
$hostLabel = if ($triage -and $triage.System) { "{0} {1}" -f $triage.System.Manufacturer, $triage.System.Model } else { 'Windows PC' }
$osLabel = if ($triage -and $triage.System) { "{0} (Build {1})" -f $triage.System.OSCaption, $triage.System.OSBuild } else { 'Windows 10/11' }
$tsLabel = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')

$cVolCard = $null
if ($triage -and $triage.Volumes) { $cVolCard = $triage.Volumes | Where-Object { $_.Drive -eq 'C' } | Select-Object -First 1 }
$batLabel = if ($battery -and $battery.HasBattery) {
    $stateTxt = if ($battery.LivePower.Discharging) { ("Discharging {0} W" -f $battery.LivePower.DischargeWatts) } elseif ($battery.LivePower.Charging) { 'Charging (AC)' } else { 'Plugged In (AC)' }
    ("{0}% &middot; {1}" -f $battery.Health.EstimatedPct, (Encode-Html $stateTxt))
} else {
    'No Battery (AC / Desktop)'
}
$batSub = if ($battery -and $battery.HasBattery -and $null -ne $battery.Health.WearPct) {
    ("Wear: {0}% ({1}/{2} mWh)" -f $battery.Health.WearPct, $battery.Health.FullChargedCapMWh, $battery.Health.DesignedCapMWh)
} else {
    'Power health checked'
}

$baselineHtml = ''
if ($watch -and $watch.BaselineDiff) {
    $bd = $watch.BaselineDiff
    $baselineHtml = ('<div class="baseline-strip"><strong>Changes Since Baseline ({0}):</strong> C: Free {1} GB &middot; RAM Used {2} GB &middot; Battery Wear {3}% &middot; Enabled Startup {4}</div>' -f `
        (Encode-Html $bd.BaselineDate), (Encode-Html $bd.DriveCFreeDeltaGB), (Encode-Html $bd.RamUsedDeltaGB), (Encode-Html $bd.BatteryWearDeltaPct), (Encode-Html $bd.EnabledStartupDelta))
}

$rxHtml = ''
if ($prescriptions.Count -eq 0) {
    $rxHtml = '<div class="clean-banner"><strong>Clean Bill of Health</strong> &mdash; No urgent prescriptions needed based on live telemetry.</div>'
} else {
    $sbRx = New-Object System.Text.StringBuilder
    $idx = 0
    foreach ($rx in @($prescriptions)) {
        $pClass = if ($rx.Priority -eq 'Urgent') { 'prio-urgent' } elseif ($rx.Priority -eq 'Recommended') { 'prio-rec' } else { 'prio-prev' }
        $cmdId = "rx-cmd-$idx"
        $idx++
        [void]$sbRx.AppendLine('<div class="rx-card">')
        [void]$sbRx.AppendLine(('<div class="rx-head"><div><span class="rx-num">{0}</span> <span class="rx-title">{1}</span></div><div class="rx-badges"><span class="badge {2}">{3}</span><span class="badge mode">{4}</span></div></div>' -f (Encode-Html $rx.RxNumber), (Encode-Html $rx.Title), $pClass, (Encode-Html $rx.Priority), (Encode-Html $rx.ExecutionMode)))
        [void]$sbRx.AppendLine(('<div class="rx-obs"><strong>Observed:</strong> {0}</div>' -f (Encode-Html $rx.ObservedOnYourPc)))
        [void]$sbRx.AppendLine(('<div class="rx-body"><strong>Prescription:</strong> {0} <span class="rx-imp">({1})</span></div>' -f (Encode-Html $rx.Prescription), (Encode-Html $rx.ExpectedImpact)))
        if ($rx.Command) {
            [void]$sbRx.AppendLine(('<div class="rx-cmd-row"><code id="{0}">{1}</code><button type="button" class="copy-btn" onclick="copyCmd(''{0}'', this)">Copy</button></div>' -f $cmdId, (Encode-Html $rx.Command)))
        }
        [void]$sbRx.AppendLine('</div>')
    }
    $rxHtml = $sbRx.ToString()
}

$procRowsHtml = ''
if ($triage -and $triage.TopCpuProcesses) {
    $sbPr = New-Object System.Text.StringBuilder
    foreach ($pr in @($triage.TopCpuProcesses | Select-Object -First 8)) {
        [void]$sbPr.AppendLine(('<tr><td class="mono">{0}</td><td class="num">{1}%</td><td class="num">{2} MB/s</td><td class="num">{3} MB/s</td><td class="num">{4}</td></tr>' -f (Encode-Html $pr.Name), (Encode-Html $pr.CpuThreadPct), (Encode-Html $pr.ReadMBs), (Encode-Html $pr.WriteMBs), (Encode-Html $pr.PageFaultsSec)))
    }
    $procRowsHtml = $sbPr.ToString()
}

$healthyHtml = ''
if ($healthyChecks.Count -gt 0) {
    $sbH = New-Object System.Text.StringBuilder
    foreach ($hc in @($healthyChecks)) {
        [void]$sbH.AppendLine(('<li><span class="ok-dot">OK</span>{0}</li>' -f (Encode-Html $hc)))
    }
    $healthyHtml = $sbH.ToString()
}

$deductHtml = ''
if ($deductions.Count -gt 0) {
    $sbD = New-Object System.Text.StringBuilder
    foreach ($dd in @($deductions)) {
        [void]$sbD.AppendLine(('<span>-{0} {1}</span>' -f (Encode-Html $dd.Points), (Encode-Html $dd.Reason)))
    }
    $deductHtml = ('<div class="deduct-row">{0}</div>' -f $sbD.ToString())
}

if (-not $OutputPath) {
    $OutputPath = Join-Path $env:TEMP ("windows-doctor-report-{0}.html" -f (Get-Date).ToString('yyyyMMdd-HHmmss'))
}
$outDir = Split-Path -Parent $OutputPath
if ($outDir -and -not (Test-Path -LiteralPath $outDir)) {
    New-Item -ItemType Directory -Path $outDir -Force | Out-Null
}

$html = @"
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>windows-doctor Patient Chart &amp; Rx Receipt</title>
<style>
  * { box-sizing: border-box; margin: 0; padding: 0; }
  body {
    background: #0d1117;
    color: #e6edf3;
    font-family: 'Segoe UI', -apple-system, BlinkMacSystemFont, Roboto, sans-serif;
    padding: 28px 20px 44px;
    line-height: 1.5;
  }
  .wrap { max-width: 1120px; margin: 0 auto; }
  .header {
    display: flex; justify-content: space-between; align-items: center; gap: 20px;
    padding: 22px 26px; background: #131820; border: 1px solid #262c36; border-radius: 12px;
    margin-bottom: 18px;
  }
  .brand h1 { font-family: 'Cascadia Mono', 'Consolas', monospace; font-size: 26px; color: #f0f6fc; }
  .brand .meta { color: #8b949e; font-size: 13px; margin-top: 4px; }
  .symptom { margin-top: 10px; font-size: 14px; color: #c9d1d9; }
  .symptom strong { color: #79c0ff; }
  .score-box { display: flex; align-items: center; gap: 18px; }
  .score-ring {
    width: 92px; height: 92px; border-radius: 50%; border: 5px solid $gradeColor;
    display: flex; flex-direction: column; align-items: center; justify-content: center;
    background: #0d1117; flex-shrink: 0;
  }
  .score-ring .num { font-family: 'Cascadia Mono', 'Consolas', monospace; font-size: 28px; font-weight: 700; color: $gradeColor; line-height: 1; }
  .score-ring .den { font-size: 11px; color: #8b949e; margin-top: 2px; }
  .grade-meta .grade { font-size: 16px; font-weight: 700; color: $gradeColor; }
  .print-btn {
    margin-top: 8px; background: #21262d; color: #e6edf3; border: 1px solid #30363d;
    padding: 6px 12px; border-radius: 6px; cursor: pointer; font-size: 12px;
  }
  .print-btn:hover { background: #30363d; }
  .deduct-row {
    display: flex; flex-wrap: wrap; gap: 8px; margin-bottom: 16px; font-size: 12px;
  }
  .deduct-row span {
    background: rgba(248, 81, 73, 0.1); border: 1px solid rgba(248, 81, 73, 0.3);
    color: #ffa198; padding: 3px 9px; border-radius: 5px; font-family: 'Cascadia Mono', 'Consolas', monospace;
  }
  .vitals { display: grid; grid-template-columns: repeat(4, 1fr); gap: 14px; margin-bottom: 18px; }
  .vcard { background: #131820; border: 1px solid #262c36; border-radius: 10px; padding: 15px 17px; }
  .vcard .lbl { font-size: 11.5px; text-transform: uppercase; letter-spacing: 0.7px; color: #8b949e; font-family: 'Cascadia Mono', 'Consolas', monospace; }
  .vcard .val { font-family: 'Cascadia Mono', 'Consolas', monospace; font-size: 20px; font-weight: 700; color: #f0f6fc; margin-top: 5px; }
  .vcard .sub { font-size: 12px; color: #7d8590; margin-top: 4px; }
  .baseline-strip {
    background: #161b22; border: 1px solid #30363d; border-radius: 8px;
    padding: 10px 14px; font-size: 12.5px; color: #c9d1d9; margin-bottom: 18px;
    font-family: 'Cascadia Mono', 'Consolas', monospace;
  }
  .section { background: #131820; border: 1px solid #262c36; border-radius: 12px; padding: 20px 22px; margin-bottom: 18px; }
  .section h2 {
    font-family: 'Cascadia Mono', 'Consolas', monospace; font-size: 13px; text-transform: uppercase;
    letter-spacing: 0.8px; color: #8b949e; margin-bottom: 14px;
  }
  .sparks { display: grid; grid-template-columns: repeat(3, 1fr); gap: 14px; margin-bottom: 16px; }
  .spark-card { background: #0d1117; border: 1px solid #21262d; border-radius: 8px; padding: 12px 14px; }
  .spark-head { display: flex; justify-content: space-between; font-size: 12px; margin-bottom: 6px; color: #c9d1d9; }
  table { width: 100%; border-collapse: collapse; font-size: 12.5px; }
  th { text-align: left; color: #8b949e; font-size: 11px; text-transform: uppercase; padding: 8px 10px; border-bottom: 1px solid #262c36; }
  td { padding: 7px 10px; border-bottom: 1px solid #1c222b; color: #c9d1d9; }
  .mono { font-family: 'Cascadia Mono', 'Consolas', monospace; }
  .num { text-align: right; font-family: 'Cascadia Mono', 'Consolas', monospace; }
  .rx-card { background: #0d1117; border: 1px solid #262c36; border-radius: 9px; padding: 14px 16px; margin-bottom: 12px; }
  .rx-head { display: flex; justify-content: space-between; align-items: center; gap: 12px; margin-bottom: 8px; }
  .rx-num { font-family: 'Cascadia Mono', 'Consolas', monospace; font-weight: 700; color: #79c0ff; margin-right: 6px; }
  .rx-title { font-size: 15px; font-weight: 600; color: #f0f6fc; }
  .rx-badges { display: flex; gap: 6px; flex-shrink: 0; }
  .badge { font-family: 'Cascadia Mono', 'Consolas', monospace; font-size: 11px; padding: 2px 8px; border-radius: 5px; font-weight: 600; }
  .prio-urgent { background: rgba(248,81,73,0.14); color: #ff7b72; border: 1px solid rgba(248,81,73,0.4); }
  .prio-rec { background: rgba(210,153,34,0.14); color: #e3b341; border: 1px solid rgba(210,153,34,0.4); }
  .prio-prev { background: rgba(88,166,255,0.14); color: #79c0ff; border: 1px solid rgba(88,166,255,0.35); }
  .mode { background: #161b22; color: #8b949e; border: 1px solid #30363d; }
  .rx-obs, .rx-body { font-size: 13px; color: #c9d1d9; margin-bottom: 5px; }
  .rx-imp { color: #8b949e; font-size: 12px; }
  .rx-cmd-row { display: flex; align-items: center; gap: 10px; margin-top: 8px; background: #161b22; border: 1px solid #30363d; border-radius: 6px; padding: 7px 10px; }
  .rx-cmd-row code { font-family: 'Cascadia Mono', 'Consolas', monospace; font-size: 12px; color: #79c0ff; flex: 1; overflow-x: auto; }
  .copy-btn { background: #21262d; color: #e6edf3; border: 1px solid #30363d; border-radius: 4px; padding: 3px 9px; font-size: 11px; cursor: pointer; }
  .copy-btn:hover { background: #30363d; }
  .clean-banner { background: rgba(63,185,80,0.1); border: 1px solid rgba(63,185,80,0.35); color: #3fb950; padding: 14px 16px; border-radius: 8px; font-size: 14px; }
  .healthy-list { list-style: none; display: grid; grid-template-columns: repeat(2, 1fr); gap: 8px 18px; font-size: 13px; color: #c9d1d9; }
  .ok-dot { font-family: 'Cascadia Mono', 'Consolas', monospace; font-size: 10.5px; font-weight: 700; color: #3fb950; background: rgba(63,185,80,0.12); border: 1px solid rgba(63,185,80,0.3); padding: 1px 6px; border-radius: 4px; margin-right: 8px; }
  .foot { text-align: center; font-size: 12px; color: #6e7681; margin-top: 10px; }
  .muted { color: #6e7681; font-size: 12px; }
  @media (max-width: 820px) { .vitals, .sparks, .healthy-list { grid-template-columns: 1fr; } .header { flex-direction: column; align-items: flex-start; } }
  @media print {
    body { background: #ffffff; color: #111827; padding: 12px; }
    .header, .section, .vcard, .rx-card, .spark-card, .baseline-strip { background: #ffffff; border-color: #d1d5db; color: #111827; }
    .brand h1, .vcard .val, .rx-title { color: #111827; }
    .print-btn, .copy-btn { display: none; }
    .rx-cmd-row { background: #f3f4f6; border-color: #d1d5db; }
    .rx-cmd-row code { color: #1d4ed8; }
  }
</style>
</head>
<body>
<div class="wrap">
  <div class="header">
    <div class="brand">
      <h1>windows-doctor &middot; Patient Chart</h1>
      <div class="meta">$(Encode-Html $hostLabel) &middot; $(Encode-Html $osLabel) &middot; $(Encode-Html $tsLabel)</div>
      <div class="symptom">Reported symptom: <strong>$(Encode-Html $Symptom)</strong></div>
    </div>
    <div class="score-box">
      <div class="score-ring">
        <span class="num">$score</span>
        <span class="den">/ 100</span>
      </div>
      <div class="grade-meta">
        <div class="grade">$(Encode-Html $grade)</div>
        <div class="muted">$($prescriptions.Count) prescription(s)</div>
        <button type="button" class="print-btn" onclick="window.print()">Print / Save PDF</button>
      </div>
    </div>
  </div>

  $deductHtml
  $baselineHtml

  <div class="vitals">
    <div class="vcard">
      <div class="lbl">CPU &amp; Uptime</div>
      <div class="val">$(if ($triage) { "{0}%" -f $triage.CpuAndPower.LiveLoadPct } else { 'N/A' })</div>
      <div class="sub">Uptime: $(if ($triage) { "{0} days" -f $triage.System.UptimeDays } else { 'N/A' })</div>
    </div>
    <div class="vcard">
      <div class="lbl">RAM Used</div>
      <div class="val">$(if ($triage) { "{0}%" -f $triage.Memory.UsedPct } else { 'N/A' })</div>
      <div class="sub">$(if ($triage) { "{0}/{1} GB &middot; {2} faults/s" -f $triage.Memory.UsedGB, $triage.Memory.TotalGB, $triage.Memory.HardFaultsSec } else { '' })</div>
    </div>
    <div class="vcard">
      <div class="lbl">Drive C: Free</div>
      <div class="val">$(if ($cVolCard) { "{0}%" -f $cVolCard.FreePct } else { 'N/A' })</div>
      <div class="sub">$(if ($cVolCard) { "{0} / {1} GB free" -f $cVolCard.FreeGB, $cVolCard.TotalGB } else { '' })</div>
    </div>
    <div class="vcard">
      <div class="lbl">Battery / Power</div>
      <div class="val" style="font-size:15px;">$batLabel</div>
      <div class="sub">$(Encode-Html $batSub)</div>
    </div>
  </div>

  <div class="section">
    <h2>Live Symptom Observation ($(if ($watch) { "{0} samples / {1}s" -f $watch.SampleCount, $watch.DurationSeconds } else { 'N/A' }))</h2>
    <div class="sparks">
      <div class="spark-card">
        <div class="spark-head"><span>CPU Load (%)</span><strong>Avg $(if ($watch) { $watch.Summary.AvgCpuPct } else { 0 })% / Peak $(if ($watch) { $watch.Summary.PeakCpuPct } else { 0 })%</strong></div>
        $cpuSvg
      </div>
      <div class="spark-card">
        <div class="spark-head"><span>Disk Active (%)</span><strong>Avg $(if ($watch) { $watch.Summary.AvgDiskActivePct } else { 0 })% / Peak $(if ($watch) { $watch.Summary.PeakDiskActivePct } else { 0 })%</strong></div>
        $diskSvg
      </div>
      <div class="spark-card">
        <div class="spark-head"><span>RAM Used (%)</span><strong>Peak HF $(if ($watch) { $watch.Summary.PeakHardFaultsSec } else { 0 })/s</strong></div>
        $ramSvg
      </div>
    </div>
    <table>
      <thead><tr><th>Process (PerfProc)</th><th style="text-align:right">Thread CPU</th><th style="text-align:right">Read</th><th style="text-align:right">Write</th><th style="text-align:right">Page Faults/s</th></tr></thead>
      <tbody>
        $procRowsHtml
      </tbody>
    </table>
  </div>

  <div class="section">
    <h2>Personalized Prescription Receipt (Rx)</h2>
    $rxHtml
  </div>

  <div class="section">
    <h2>Verified Healthy Checks</h2>
    <ul class="healthy-list">
      $healthyHtml
    </ul>
  </div>

  <div class="foot">Generated offline by windows-doctor &middot; Zero telemetry &middot; Read-only diagnostic snapshot</div>
</div>
<script>
function copyCmd(id, btn) {
  var el = document.getElementById(id);
  if (!el) return;
  if (navigator.clipboard && navigator.clipboard.writeText) {
    navigator.clipboard.writeText(el.innerText).then(function() {
      btn.innerText = 'Copied';
      setTimeout(function() { btn.innerText = 'Copy'; }, 1500);
    });
  }
}
</script>
</body>
</html>
"@

[System.IO.File]::WriteAllText($OutputPath, $html, [System.Text.Encoding]::UTF8)

if ($Open) {
    Start-Process -FilePath $OutputPath
}

$summaryObj = [PSCustomObject]@{
    Timestamp     = (Get-Date).ToString('o')
    Symptom       = $Symptom
    ReportPath    = $OutputPath
    HealthScore   = $score
    Grade         = $grade
    Deductions    = @($deductions)
    Prescriptions = @($prescriptions)
    HealthyChecks = @($healthyChecks)
    BaselineDiff  = if ($watch) { $watch.BaselineDiff } else { $null }
}

if ($Json) {
    $summaryObj | ConvertTo-Json -Depth 6
    exit 0
}

Write-Output ("=== WINDOWS DOCTOR REPORT: {0}/100 ({1}) ===" -f $score, $grade)
Write-Output ("Report saved : {0}" -f $OutputPath)
if ($prescriptions.Count -eq 0) {
    Write-Output 'Clean bill of health - no prescriptions needed.'
} else {
    @($prescriptions) | Select-Object RxNumber, Priority, Title, ExecutionMode | Format-Table -AutoSize
}
