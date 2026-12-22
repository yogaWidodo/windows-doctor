[CmdletBinding()]
param(
    [switch]$SkipLiveRuns,
    [string[]]$ForbiddenPatterns = @()
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$failures = New-Object System.Collections.ArrayList
$passed = 0

function Add-Pass {
    param([string]$Label)
    $script:passed++
    Write-Output ("[PASS] {0}" -f $Label)
}

function Add-Fail {
    param([string]$Label, [string]$Reason)
    [void]$script:failures.Add([PSCustomObject]@{ Test = $Label; Reason = $Reason })
    Write-Output ("[FAIL] {0}: {1}" -f $Label, $Reason)
}

# 1. PowerShell 5.1 AST parse + pure ASCII check for every .ps1 file
$psFiles = @(Get-ChildItem -LiteralPath $repoRoot -Recurse -File -Filter '*.ps1' | Where-Object { $_.FullName -notmatch '\\\.git\\' })
if ($psFiles.Count -eq 0) {
    Add-Fail -Label 'PS1 discovery' -Reason 'No .ps1 files found.'
} else {
    foreach ($f in $psFiles) {
        $rel = $f.FullName.Substring($repoRoot.Length).TrimStart('\')
        $tokens = $null
        $parseErrors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$parseErrors)
        if ($parseErrors -and @($parseErrors).Count -gt 0) {
            $errMsg = (@($parseErrors) | ForEach-Object { "L$($_.Extent.StartLineNumber): $($_.Message)" }) -join '; '
            Add-Fail -Label ("AST {0}" -f $rel) -Reason $errMsg
        } else {
            Add-Pass -Label ("AST {0}" -f $rel)
        }

        $rawBytes = [System.IO.File]::ReadAllBytes($f.FullName)
        $nonAscii = 0
        foreach ($b in $rawBytes) {
            if ($b -gt 127) { $nonAscii++ }
        }
        if ($nonAscii -gt 0) {
            Add-Fail -Label ("ASCII {0}" -f $rel) -Reason ("Found {0} non-ASCII byte(s)." -f $nonAscii)
        } else {
            Add-Pass -Label ("ASCII {0}" -f $rel)
        }
    }
}

# 2. SKILL.md YAML frontmatter check
$skillDirs = @(Get-ChildItem -LiteralPath (Join-Path $repoRoot 'skills') -Directory)
foreach ($sd in $skillDirs) {
    $skillFile = Join-Path $sd.FullName 'SKILL.md'
    if (-not (Test-Path -LiteralPath $skillFile)) {
        Add-Fail -Label ("SKILL.md {0}" -f $sd.Name) -Reason 'Missing SKILL.md'
        continue
    }
    $text = Get-Content -LiteralPath $skillFile -Raw
    if ($text -match '(?s)^---\r?\n(.+?)\r?\n---') {
        $fm = $Matches[1]
        $hasName = ($fm -match '(?m)^name:\s*\S+')
        $hasDesc = ($fm -match '(?m)^description:\s*\S+')
        if ($hasName -and $hasDesc) {
            Add-Pass -Label ("Frontmatter skills/{0}/SKILL.md" -f $sd.Name)
        } else {
            Add-Fail -Label ("Frontmatter skills/{0}/SKILL.md" -f $sd.Name) -Reason 'Missing name or description in YAML frontmatter.'
        }
    } else {
        Add-Fail -Label ("Frontmatter skills/{0}/SKILL.md" -f $sd.Name) -Reason 'File does not start with --- YAML frontmatter.'
    }
}

# 3. Personal path leak scan across repo files
$allTextFiles = @(Get-ChildItem -LiteralPath $repoRoot -Recurse -File | Where-Object {
    $_.FullName -notmatch '\\\.git\\' -and $_.Extension -match '^\.(ps1|md|json|gitignore)$'
})
$hardcodedUserHits = New-Object System.Collections.ArrayList
foreach ($tf in $allTextFiles) {
    $rel = $tf.FullName.Substring($repoRoot.Length).TrimStart('\')
    $content = Get-Content -LiteralPath $tf.FullName -Raw
    if ($content -match 'C:\\Users\\(?!(<|Public|Default|yourname|\$))([A-Za-z0-9._-]+)') {
        [void]$hardcodedUserHits.Add(("{0} ({1})" -f $rel, $Matches[0]))
    }
    foreach ($fp in @($ForbiddenPatterns)) {
        if ($fp -and $content -match [regex]::Escape($fp)) {
            [void]$hardcodedUserHits.Add(("{0} (matched forbidden pattern)" -f $rel))
        }
    }
}
if ($hardcodedUserHits.Count -gt 0) {
    Add-Fail -Label 'Personal data scan' -Reason ($hardcodedUserHits -join '; ')
} else {
    Add-Pass -Label 'Personal data scan (no hardcoded user paths)'
}

# 4. Live read-only / dry-run script execution checks
if (-not $SkipLiveRuns) {
    $runs = @(
        @{ Name = 'Invoke-SystemTriage.ps1';     Rel = 'skills\windows-doctor\scripts\Invoke-SystemTriage.ps1';       Args = @('-Json');                                                      ExpectDryRun = $false },
        @{ Name = 'Measure-DiskFootprint.ps1';   Rel = 'skills\windows-cleanup\scripts\Measure-DiskFootprint.ps1';    Args = @('-Json');                                                      ExpectDryRun = $false },
        @{ Name = 'Clear-SafeCaches.ps1';        Rel = 'skills\windows-cleanup\scripts\Clear-SafeCaches.ps1';         Args = @('-Json');                                                      ExpectDryRun = $true },
        @{ Name = 'Get-StartupAudit.ps1';        Rel = 'skills\windows-tune\scripts\Get-StartupAudit.ps1';            Args = @('-Json');                                                      ExpectDryRun = $false },
        @{ Name = 'Set-StartupItem.ps1';         Rel = 'skills\windows-tune\scripts\Set-StartupItem.ps1';             Args = @('-Name', 'SmokeTestDummy', '-Action', 'Disable', '-Json');     ExpectDryRun = $true },
        @{ Name = 'Invoke-SystemTuneCheck.ps1';  Rel = 'skills\windows-tune\scripts\Invoke-SystemTuneCheck.ps1';      Args = @('-Json');                                                      ExpectDryRun = $false },
        @{ Name = 'Get-DisplayDiag.ps1';         Rel = 'skills\windows-gpu-recovery\scripts\Get-DisplayDiag.ps1';     Args = @('-Json');                                                      ExpectDryRun = $false },
        @{ Name = 'Invoke-HostSecurityAudit.ps1';Rel = 'skills\windows-security\scripts\Invoke-HostSecurityAudit.ps1';Args = @('-Json');                                                      ExpectDryRun = $false },
        @{ Name = 'Get-BatteryDiag.ps1';         Rel = 'skills\windows-battery\scripts\Get-BatteryDiag.ps1';          Args = @('-SampleSeconds', '1', '-Json');                               ExpectDryRun = $false },
        @{ Name = 'Watch-PatientSymptoms.ps1';   Rel = 'skills\windows-doctor\scripts\Watch-PatientSymptoms.ps1';     Args = @('-DurationSeconds', '2', '-IntervalSeconds', '1', '-NoHistory', '-Json'); ExpectDryRun = $false }
    )

    foreach ($r in $runs) {
        $scriptPath = Join-Path $repoRoot $r.Rel
        $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $scriptPath) + $r.Args
        $rawOut = & powershell.exe @argList 2>&1
        $exitCode = $LASTEXITCODE
        $outText = ($rawOut | ForEach-Object { $_.ToString() }) -join "`n"
        if ($exitCode -ne 0) {
            Add-Fail -Label ("Run {0}" -f $r.Name) -Reason ("Exit code {0}: {1}" -f $exitCode, $outText.Substring(0, [math]::Min(200, $outText.Length)))
            continue
        }
        try {
            $parsed = $outText | ConvertFrom-Json
            if ($r.ExpectDryRun) {
                if ($parsed.DryRun -ne $true) {
                    Add-Fail -Label ("Run {0}" -f $r.Name) -Reason 'Expected DryRun=true by default.'
                    continue
                }
            }
            Add-Pass -Label ("Run {0} (valid JSON)" -f $r.Name)
        } catch {
            Add-Fail -Label ("Run {0}" -f $r.Name) -Reason ("Invalid JSON output: {0}" -f $_.Exception.Message)
        }
    }

    # 5. Invoke-AdminTasks.ps1 DryRun & safety blocklist checks (never passes -Execute -> no UAC popup)
    $adminScript = Join-Path $repoRoot 'skills\windows-doctor\scripts\Invoke-AdminTasks.ps1'
    $adminCases = @(
        @{
            Label          = 'AdminTasks valid DryRun batch'
            JsonPayload    = '[{"Type":"GetDefenderExclusions"},{"Type":"GetPowerRequests"},{"Type":"CleanHostsDomains","Domains":["example.invalid"]},{"Type":"RemoveDriverInf","InfNames":["oem999.inf"]},{"Type":"ClearWindowsTemp"}]'
            ExpectedStatus = 'DryRunReady'
            ExpectDryRun   = $true
        },
        @{
            Label          = 'AdminTasks blocks WinDefend'
            JsonPayload    = '[{"Type":"DisableService","ServiceName":"WinDefend"}]'
            ExpectedStatus = 'ValidationFailed'
            ExpectDryRun   = $true
        },
        @{
            Label          = 'AdminTasks blocks system roots'
            JsonPayload    = '[{"Type":"RemoveAdminPaths","Paths":["C:\\Windows","C:\\Program Files"]}]'
            ExpectedStatus = 'ValidationFailed'
            ExpectDryRun   = $true
        },
        @{
            Label          = 'AdminTasks blocks non-OEM INF'
            JsonPayload    = '[{"Type":"RemoveDriverInf","InfNames":["display.inf"]}]'
            ExpectedStatus = 'ValidationFailed'
            ExpectDryRun   = $true
        }
    )
    foreach ($ac in $adminCases) {
        $tmpIn = Join-Path $env:TEMP ("wd-smoke-{0}.json" -f [guid]::NewGuid().ToString('N'))
        try {
            [System.IO.File]::WriteAllText($tmpIn, $ac.JsonPayload, [System.Text.Encoding]::ASCII)
            $rawOut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $adminScript -TasksFile $tmpIn -Json 2>&1
            $exitCode = $LASTEXITCODE
            $outText = ($rawOut | ForEach-Object { $_.ToString() }) -join "`n"
            if ($exitCode -ne 0) {
                Add-Fail -Label $ac.Label -Reason ("Exit code {0}: {1}" -f $exitCode, $outText.Substring(0, [math]::Min(200, $outText.Length)))
                continue
            }
            $parsed = $outText | ConvertFrom-Json
            if ($parsed.OverallStatus -eq $ac.ExpectedStatus -and $parsed.DryRun -eq $ac.ExpectDryRun) {
                Add-Pass -Label ("{0} ({1})" -f $ac.Label, $parsed.OverallStatus)
            } else {
                Add-Fail -Label $ac.Label -Reason ("Expected OverallStatus={0}, DryRun={1}; got {2}, {3}" -f $ac.ExpectedStatus, $ac.ExpectDryRun, $parsed.OverallStatus, $parsed.DryRun)
            }
        } catch {
            Add-Fail -Label $ac.Label -Reason $_.Exception.Message
        } finally {
            if (Test-Path -LiteralPath $tmpIn) { Remove-Item -LiteralPath $tmpIn -Force -ErrorAction SilentlyContinue }
        }
    }

    # 6. New-HealthReportHtml.ps1 live end-to-end check (temp output, -NoHistory)
    $reportScript = Join-Path $repoRoot 'skills\windows-doctor\scripts\New-HealthReportHtml.ps1'
    $tmpHtml = Join-Path $env:TEMP ("wd-smoke-report-{0}.html" -f [guid]::NewGuid().ToString('N'))
    try {
        $rawOut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $reportScript -Symptom 'CI smoke check' -ObserveSeconds 2 -IntervalSeconds 1 -OutputPath $tmpHtml -NoHistory -Json 2>&1
        $exitCode = $LASTEXITCODE
        $outText = ($rawOut | ForEach-Object { $_.ToString() }) -join "`n"
        if ($exitCode -ne 0) {
            Add-Fail -Label 'Run New-HealthReportHtml.ps1' -Reason ("Exit code {0}: {1}" -f $exitCode, $outText.Substring(0, [math]::Min(200, $outText.Length)))
        } else {
            $parsed = $outText | ConvertFrom-Json
            $htmlOk = $false
            if (Test-Path -LiteralPath $tmpHtml) {
                $htmlBody = Get-Content -LiteralPath $tmpHtml -Raw
                $htmlOk = ($htmlBody -match '<!DOCTYPE html>' -and $htmlBody -match 'windows-doctor')
            }
            if ($parsed.HealthScore -ge 0 -and $parsed.HealthScore -le 100 -and $htmlOk) {
                Add-Pass -Label ("Run New-HealthReportHtml.ps1 (score={0}, HTML verified)" -f $parsed.HealthScore)
            } else {
                Add-Fail -Label 'Run New-HealthReportHtml.ps1' -Reason ("Invalid score ({0}) or HTML output missing." -f $parsed.HealthScore)
            }
        }
    } catch {
        Add-Fail -Label 'Run New-HealthReportHtml.ps1' -Reason $_.Exception.Message
    } finally {
        if (Test-Path -LiteralPath $tmpHtml) { Remove-Item -LiteralPath $tmpHtml -Force -ErrorAction SilentlyContinue }
    }
}

Write-Output ''
Write-Output ("=== SMOKE TEST SUMMARY: {0} passed, {1} failed ===" -f $passed, $failures.Count)
if ($failures.Count -gt 0) {
    exit 1
}
exit 0
