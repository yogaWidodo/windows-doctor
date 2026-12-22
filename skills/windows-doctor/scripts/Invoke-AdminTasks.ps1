[CmdletBinding()]
param(
    [string]$TasksJson,
    [string]$TasksFile,
    [string]$ResultFile,
    [switch]$Execute,
    [switch]$Json
)

$ErrorActionPreference = 'Stop'
$isDryRun = -not $Execute
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

$criticalServices = @(
    'WinDefend', 'WdNisSvc', 'mpssvc', 'bfe', 'EventLog', 'RpcSs',
    'DcomLaunch', 'LSM', 'SamSs', 'Dhcp', 'Dnscache', 'NlaSvc',
    'PlugPlay', 'Power', 'ProfSvc', 'Schedule', 'SystemEventsBroker',
    'UserManager', 'wuauserv', 'CryptSvc', 'TrustedInstaller',
    'LanmanWorkstation', 'nsi', 'SecurityHealthService'
)

function Expand-UserPath {
    param([string]$Path)
    if (-not $Path) { return $null }
    return [Environment]::ExpandEnvironmentVariables($Path)
}

function Get-ProtectedPaths {
    $list = New-Object System.Collections.ArrayList
    $cfgPath = Join-Path $HOME '.windows-doctor.json'
    if (Test-Path -LiteralPath $cfgPath) {
        try {
            $cfg = Get-Content -LiteralPath $cfgPath -Raw | ConvertFrom-Json
            if ($cfg -and $cfg.protectedPaths) {
                foreach ($p in @($cfg.protectedPaths)) {
                    $exp = Expand-UserPath ([string]$p)
                    if ($exp) { [void]$list.Add($exp.TrimEnd('\').ToLowerInvariant()) }
                }
            }
        } catch {
            # Ignore invalid optional config
        }
    }
    return @($list)
}

function Test-AllowedAdminRemovePath {
    param([string]$Path, [string[]]$ProtectedList)
    if (-not $Path) { return [PSCustomObject]@{ Allowed = $false; Reason = 'Path is empty.' } }
    $exp = Expand-UserPath $Path.Trim()
    if ($exp -notmatch '^[A-Za-z]:\\') {
        return [PSCustomObject]@{ Allowed = $false; Reason = 'Path must be rooted on a local drive (e.g. C:\...).' }
    }
    if ($exp -match '\.\.') {
        return [PSCustomObject]@{ Allowed = $false; Reason = 'Path must not contain parent traversal (..).' }
    }
    $norm = $exp.TrimEnd('\').ToLowerInvariant()
    $segments = @($norm -split '\\' | Where-Object { $_ -ne '' })
    if ($segments.Count -lt 3) {
        return [PSCustomObject]@{ Allowed = $false; Reason = 'Path is too shallow (must be a specific subfolder, at least 3 segments).' }
    }
    $blockedExact = @(
        'c:', 'c:\windows', 'c:\users', 'c:\program files',
        'c:\program files (x86)', 'c:\programdata', 'c:\recovery',
        'c:\system volume information', $HOME.TrimEnd('\').ToLowerInvariant()
    )
    if ($blockedExact -contains $norm) {
        return [PSCustomObject]@{ Allowed = $false; Reason = 'Path is a protected Windows root or user root.' }
    }
    if ($norm -eq 'c:\windows' -or $norm.StartsWith('c:\windows\')) {
        return [PSCustomObject]@{ Allowed = $false; Reason = 'Deleting paths inside C:\Windows is blocked.' }
    }
    foreach ($prefix in @('c:\recovery\', 'c:\system volume information\')) {
        if ($norm.StartsWith($prefix)) {
            return [PSCustomObject]@{ Allowed = $false; Reason = 'Deleting system recovery/volume folders is blocked.' }
        }
    }
    $allowedParents = @(
        'c:\programdata\',
        'c:\program files\',
        'c:\program files (x86)\'
    )
    if ($env:LOCALAPPDATA) {
        $allowedParents += ($env:LOCALAPPDATA.TrimEnd('\').ToLowerInvariant() + '\')
    }
    $inAllowedParent = $false
    foreach ($ap in $allowedParents) {
        if ($norm.StartsWith($ap)) { $inAllowedParent = $true; break }
    }
    if (-not $inAllowedParent) {
        return [PSCustomObject]@{ Allowed = $false; Reason = 'Path must reside under ProgramData, Program Files, Program Files (x86), or LOCALAPPDATA.' }
    }
    foreach ($pp in $ProtectedList) {
        if ($norm -eq $pp -or $norm.StartsWith($pp + '\') -or $pp.StartsWith($norm + '\')) {
            return [PSCustomObject]@{ Allowed = $false; Reason = 'Path conflicts with protectedPaths in ~/.windows-doctor.json.' }
        }
    }
    return [PSCustomObject]@{ Allowed = $true; Reason = '' }
}

function Write-ResultAndExit {
    param([PSCustomObject]$Payload, [string]$OutFile, [switch]$AsJson, [int]$ExitCode = 0)
    $jsonText = $Payload | ConvertTo-Json -Depth 7
    if ($OutFile) {
        [System.IO.File]::WriteAllText($OutFile, $jsonText, [System.Text.Encoding]::UTF8)
    }
    if ($AsJson) {
        Write-Output $jsonText
    } else {
        Write-Output ("=== ADMIN TASKS ({0} | IsAdmin={1} | DryRun={2}) ===" -f $Payload.OverallStatus, $Payload.IsAdmin, $Payload.DryRun)
        if ($Payload.Detail) { Write-Output $Payload.Detail }
        if ($Payload.FallbackHint) { Write-Output ("Fallback: {0}" -f $Payload.FallbackHint) }
        if ($Payload.Tasks -and @($Payload.Tasks).Count -gt 0) {
            @($Payload.Tasks) | Select-Object Type, Status, Detail | Format-Table -AutoSize -Wrap
        }
    }
    exit $ExitCode
}

function Quote-Arg {
    param([string]$Value)
    if ($null -eq $Value) { return '""' }
    if ($Value -match '[\s"]') {
        return '"' + ($Value -replace '"', '\"') + '"'
    }
    return $Value
}

# 1. Load task list
$rawJson = $null
if ($TasksFile) {
    if (-not (Test-Path -LiteralPath $TasksFile)) {
        $errRes = [PSCustomObject]@{
            Timestamp     = (Get-Date).ToString('o')
            IsAdmin       = $isAdmin
            DryRun        = $isDryRun
            OverallStatus = 'ValidationFailed'
            Detail        = ("TasksFile not found: {0}" -f $TasksFile)
            Tasks         = @()
        }
        Write-ResultAndExit -Payload $errRes -OutFile $ResultFile -AsJson:$Json -ExitCode 1
    }
    $rawJson = Get-Content -LiteralPath $TasksFile -Raw
} elseif ($TasksJson) {
    $rawJson = $TasksJson
} else {
    $errRes = [PSCustomObject]@{
        Timestamp     = (Get-Date).ToString('o')
        IsAdmin       = $isAdmin
        DryRun        = $isDryRun
        OverallStatus = 'ValidationFailed'
        Detail        = 'Provide either -TasksJson or -TasksFile.'
        Tasks         = @()
    }
    Write-ResultAndExit -Payload $errRes -OutFile $ResultFile -AsJson:$Json -ExitCode 1
}

try {
    $parsedInput = $rawJson | ConvertFrom-Json
} catch {
    $errRes = [PSCustomObject]@{
        Timestamp     = (Get-Date).ToString('o')
        IsAdmin       = $isAdmin
        DryRun        = $isDryRun
        OverallStatus = 'ValidationFailed'
        Detail        = ("Invalid JSON input: {0}" -f $_.Exception.Message)
        Tasks         = @()
    }
    Write-ResultAndExit -Payload $errRes -OutFile $ResultFile -AsJson:$Json -ExitCode 1
}

$rawTasks = @($parsedInput)
if ($rawTasks.Count -eq 0) {
    $errRes = [PSCustomObject]@{
        Timestamp     = (Get-Date).ToString('o')
        IsAdmin       = $isAdmin
        DryRun        = $isDryRun
        OverallStatus = 'ValidationFailed'
        Detail        = 'Task list is empty.'
        Tasks         = @()
    }
    Write-ResultAndExit -Payload $errRes -OutFile $ResultFile -AsJson:$Json -ExitCode 1
}

# 2. Validate every task strictly before dry-run output or UAC prompt
$protectedPaths = Get-ProtectedPaths
$validatedTasks = New-Object System.Collections.ArrayList
$validationErrors = 0

foreach ($t in $rawTasks) {
    $type = if ($t -and $t.Type) { ([string]$t.Type).Trim() } else { '' }
    $ok = $true
    $reason = ''
    $preview = ''

    switch ($type) {
        'GetDefenderExclusions' {
            $preview = 'Read Windows Defender ExclusionPath, ExclusionProcess, and ExclusionExtension.'
        }
        'GetPowerRequests' {
            $preview = 'Run powercfg /requests to list active display, system, and awaymode wake locks.'
        }
        'CleanHostsDomains' {
            $domains = @($t.Domains | Where-Object { $_ })
            if ($domains.Count -eq 0) {
                $ok = $false
                $reason = 'CleanHostsDomains requires a non-empty Domains array.'
            } else {
                foreach ($dom in $domains) {
                    $ds = ([string]$dom).Trim().ToLowerInvariant()
                    if ($ds -notmatch '^[a-z0-9.-]+\.[a-z]{2,}$') {
                        $ok = $false; $reason = ("Invalid domain format: '{0}'." -f $ds); break
                    }
                    if ($ds -eq 'localhost' -or $ds.EndsWith('.docker.internal')) {
                        $ok = $false; $reason = ("Refusing to remove protected local/dev domain: '{0}'." -f $ds); break
                    }
                }
                if ($ok) {
                    $preview = ("Backup hosts to hosts.<timestamp>.bak, remove lines matching [{0}], and flush DNS." -f ($domains -join ', '))
                }
            }
        }
        'DisableService' {
            $svcName = if ($t.ServiceName) { ([string]$t.ServiceName).Trim() } else { '' }
            if ($svcName -notmatch '^[A-Za-z0-9_.-]+$') {
                $ok = $false
                $reason = ("Invalid ServiceName: '{0}'." -f $svcName)
            } else {
                $blocked = $false
                foreach ($cs in $criticalServices) {
                    if ($svcName -ieq $cs) { $blocked = $true; break }
                }
                if ($blocked) {
                    $ok = $false
                    $reason = ("Refusing to disable critical OS/security service '{0}'." -f $svcName)
                } else {
                    $preview = ("Stop and disable service '{0}'." -f $svcName)
                }
            }
        }
        'UninstallMsi' {
            $codes = @($t.ProductCodes | Where-Object { $_ })
            if ($codes.Count -eq 0) {
                $ok = $false
                $reason = 'UninstallMsi requires a non-empty ProductCodes array.'
            } else {
                foreach ($c in $codes) {
                    $cs = ([string]$c).Trim()
                    if ($cs -notmatch '^\{[0-9A-Fa-f]{8}-([0-9A-Fa-f]{4}-){3}[0-9A-Fa-f]{12}\}$') {
                        $ok = $false; $reason = ("Invalid MSI GUID: '{0}'." -f $cs); break
                    }
                }
                if ($ok) {
                    $preview = ("Run msiexec /x <guid> /qn /norestart for: {0}" -f ($codes -join ', '))
                }
            }
        }
        'RemoveDriverInf' {
            $infs = @($t.InfNames | Where-Object { $_ })
            if ($infs.Count -eq 0) {
                $ok = $false
                $reason = 'RemoveDriverInf requires a non-empty InfNames array.'
            } else {
                foreach ($inf in $infs) {
                    $is = ([string]$inf).Trim().ToLowerInvariant()
                    if ($is -notmatch '^oem\d+\.inf$') {
                        $ok = $false; $reason = ("Refusing non-OEM INF '{0}' (must match oem<N>.inf)." -f $is); break
                    }
                }
                if ($ok) {
                    $preview = ("Run pnputil /delete-driver <inf> /uninstall /force for: {0}" -f ($infs -join ', '))
                }
            }
        }
        'RemoveAdminPaths' {
            $paths = @($t.Paths | Where-Object { $_ })
            if ($paths.Count -eq 0) {
                $ok = $false
                $reason = 'RemoveAdminPaths requires a non-empty Paths array.'
            } else {
                foreach ($rp in $paths) {
                    $chk = Test-AllowedAdminRemovePath -Path ([string]$rp) -ProtectedList $protectedPaths
                    if (-not $chk.Allowed) {
                        $ok = $false
                        $reason = ("Blocked path '{0}': {1}" -f $rp, $chk.Reason)
                        break
                    }
                }
                if ($ok) {
                    $preview = ("Remove folder(s): {0}" -f ($paths -join ', '))
                }
            }
        }
        'ClearWindowsTemp' {
            $preview = 'Delete unlocked files and folders inside C:\Windows\Temp.'
        }
        default {
            $ok = $false
            $reason = ("Unsupported task Type '{0}'. Allowed: GetDefenderExclusions, GetPowerRequests, CleanHostsDomains, DisableService, UninstallMsi, RemoveDriverInf, RemoveAdminPaths, ClearWindowsTemp." -f $type)
        }
    }

    if (-not $ok) { $validationErrors++ }
    [void]$validatedTasks.Add([PSCustomObject]@{
        Type    = $type
        Valid   = $ok
        Status  = if ($ok) { 'DryRunReady' } else { 'RejectedValidation' }
        Detail  = if ($ok) { $preview } else { $reason }
        RawTask = $t
    })
}

if ($validationErrors -gt 0) {
    $outTasks = @($validatedTasks | ForEach-Object {
        [PSCustomObject]@{ Type = $_.Type; Status = $_.Status; Detail = $_.Detail }
    })
    $res = [PSCustomObject]@{
        Timestamp     = (Get-Date).ToString('o')
        IsAdmin       = $isAdmin
        DryRun        = $isDryRun
        OverallStatus = 'ValidationFailed'
        Detail        = ("{0} task(s) failed safety validation. Elevation refused." -f $validationErrors)
        Tasks         = $outTasks
    }
    Write-ResultAndExit -Payload $res -OutFile $ResultFile -AsJson:$Json -ExitCode 0
}

# 3. DryRun mode: never elevate, return clear preview
if ($isDryRun) {
    $outTasks = @($validatedTasks | ForEach-Object {
        [PSCustomObject]@{ Type = $_.Type; Status = 'DryRunReady'; Detail = $_.Detail }
    })
    $res = [PSCustomObject]@{
        Timestamp     = (Get-Date).ToString('o')
        IsAdmin       = $isAdmin
        DryRun        = $true
        OverallStatus = 'DryRunReady'
        Detail        = ("All {0} task(s) passed validation. Pass -Execute to run (triggers one native Windows UAC prompt if not already elevated)." -f $outTasks.Count)
        Tasks         = $outTasks
    }
    Write-ResultAndExit -Payload $res -OutFile $ResultFile -AsJson:$Json -ExitCode 0
}

# 4. Execute requested while non-elevated -> single native Windows UAC prompt (-Verb RunAs)
if (-not $isAdmin) {
    $runId = [guid]::NewGuid().ToString('N')
    $inFile = Join-Path $env:TEMP ("wd-admin-in-{0}.json" -f $runId)
    $outFile = Join-Path $env:TEMP ("wd-admin-out-{0}.json" -f $runId)
    try {
        $normalized = @($rawTasks) | ConvertTo-Json -Depth 7
        [System.IO.File]::WriteAllText($inFile, $normalized, [System.Text.Encoding]::UTF8)

        $argString = "-NoProfile -ExecutionPolicy Bypass -File {0} -TasksFile {1} -ResultFile {2} -Execute -Json" -f (Quote-Arg $PSCommandPath), (Quote-Arg $inFile), (Quote-Arg $outFile)
        Start-Process -FilePath 'powershell.exe' -Verb RunAs -WindowStyle Hidden -Wait -ArgumentList $argString | Out-Null

        if (Test-Path -LiteralPath $outFile) {
            $elevatedJson = Get-Content -LiteralPath $outFile -Raw -Encoding UTF8
            $elevatedObj = $elevatedJson | ConvertFrom-Json
            Write-ResultAndExit -Payload $elevatedObj -OutFile $ResultFile -AsJson:$Json -ExitCode 0
        } else {
            $res = [PSCustomObject]@{
                Timestamp     = (Get-Date).ToString('o')
                IsAdmin       = $false
                DryRun        = $false
                OverallStatus = 'ElevationNoOutput'
                Detail        = 'Elevated worker exited without writing a result file.'
                FallbackHint  = ("Run in PowerShell (Admin): powershell.exe -NoProfile -ExecutionPolicy Bypass -File {0} -TasksJson '<json>' -Execute" -f (Quote-Arg $PSCommandPath))
                Tasks         = @()
            }
            Write-ResultAndExit -Payload $res -OutFile $ResultFile -AsJson:$Json -ExitCode 0
        }
    } catch {
        $res = [PSCustomObject]@{
            Timestamp     = (Get-Date).ToString('o')
            IsAdmin       = $false
            DryRun        = $false
            OverallStatus = 'UacCancelled'
            Detail        = ("User declined the Windows UAC prompt or elevation failed: {0}" -f $_.Exception.Message)
            FallbackHint  = ("Open Terminal (Admin) and run: powershell.exe -NoProfile -ExecutionPolicy Bypass -File {0} -TasksJson '<json>' -Execute" -f (Quote-Arg $PSCommandPath))
            Tasks         = @()
        }
        Write-ResultAndExit -Payload $res -OutFile $ResultFile -AsJson:$Json -ExitCode 0
    } finally {
        if (Test-Path -LiteralPath $inFile) { Remove-Item -LiteralPath $inFile -Force -ErrorAction SilentlyContinue }
        if (Test-Path -LiteralPath $outFile) { Remove-Item -LiteralPath $outFile -Force -ErrorAction SilentlyContinue }
    }
}

# 5. Elevated execution (running as Administrator)
$results = New-Object System.Collections.ArrayList

foreach ($vt in $validatedTasks) {
    $t = $vt.RawTask
    try {
        switch ($vt.Type) {
            'GetDefenderExclusions' {
                $prefs = Get-MpPreference -ErrorAction Stop
                [void]$results.Add([PSCustomObject]@{
                    Type   = $vt.Type
                    Status = 'Completed'
                    Detail = 'Read Defender exclusions.'
                    Data   = [PSCustomObject]@{
                        ExclusionPath      = @($prefs.ExclusionPath)
                        ExclusionProcess   = @($prefs.ExclusionProcess)
                        ExclusionExtension = @($prefs.ExclusionExtension)
                    }
                })
            }
            'GetPowerRequests' {
                $reqOut = (& powercfg.exe /requests 2>&1) -join "`n"
                [void]$results.Add([PSCustomObject]@{
                    Type   = $vt.Type
                    Status = 'Completed'
                    Detail = 'Read powercfg /requests wake locks.'
                    Data   = [PSCustomObject]@{
                        RawOutput = $reqOut.Trim()
                    }
                })
            }
            'CleanHostsDomains' {
                $hostsPath = 'C:\Windows\System32\drivers\etc\hosts'
                $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
                $backupPath = ("{0}.{1}.bak" -f $hostsPath, $stamp)
                Copy-Item -LiteralPath $hostsPath -Destination $backupPath -Force
                $domains = @($t.Domains | ForEach-Object { ([string]$_).Trim().ToLowerInvariant() })
                $lines = @(Get-Content -LiteralPath $hostsPath)
                $kept = New-Object System.Collections.ArrayList
                $removedCount = 0
                foreach ($line in $lines) {
                    $matched = $false
                    if ($line -notmatch '^\s*#' -and $line -match '\S') {
                        foreach ($dom in $domains) {
                            $pattern = '(^|\s|\.)' + [regex]::Escape($dom) + '(\s|$)'
                            if ($line.ToLowerInvariant() -match $pattern) { $matched = $true; break }
                        }
                    }
                    if ($matched) { $removedCount++ } else { [void]$kept.Add($line) }
                }
                Set-Content -LiteralPath $hostsPath -Value @($kept) -Encoding ASCII
                ipconfig /flushdns | Out-Null
                [void]$results.Add([PSCustomObject]@{
                    Type   = $vt.Type
                    Status = 'Completed'
                    Detail = ("Removed {0} line(s) from hosts and flushed DNS. Backup: {1}" -f $removedCount, $backupPath)
                    Data   = [PSCustomObject]@{ RemovedLines = $removedCount; BackupPath = $backupPath }
                })
            }
            'DisableService' {
                $svcName = ([string]$t.ServiceName).Trim()
                $svc = Get-Service -Name $svcName -ErrorAction SilentlyContinue
                if (-not $svc) {
                    [void]$results.Add([PSCustomObject]@{ Type = $vt.Type; Status = 'NotFound'; Detail = ("Service '{0}' not found." -f $svcName); Data = $null })
                } else {
                    if ($svc.Status -ne 'Stopped') {
                        Stop-Service -Name $svcName -Force -ErrorAction SilentlyContinue
                    }
                    Set-Service -Name $svcName -StartupType Disabled -ErrorAction Stop
                    $after = Get-Service -Name $svcName
                    [void]$results.Add([PSCustomObject]@{
                        Type   = $vt.Type
                        Status = 'Completed'
                        Detail = ("Service '{0}' is now {1} / {2}." -f $svcName, $after.Status, $after.StartType)
                        Data   = [PSCustomObject]@{ ServiceName = $svcName; State = [string]$after.Status; StartType = [string]$after.StartType }
                    })
                }
            }
            'UninstallMsi' {
                $msiResults = @()
                foreach ($c in @($t.ProductCodes)) {
                    $code = ([string]$c).Trim()
                    $proc = Start-Process -FilePath 'msiexec.exe' -ArgumentList ("/x {0} /qn /norestart" -f $code) -Wait -PassThru
                    $msiResults += [PSCustomObject]@{ ProductCode = $code; ExitCode = [int]$proc.ExitCode }
                }
                [void]$results.Add([PSCustomObject]@{
                    Type   = $vt.Type
                    Status = 'Completed'
                    Detail = ("Processed {0} MSI uninstall(s)." -f $msiResults.Count)
                    Data   = $msiResults
                })
            }
            'RemoveDriverInf' {
                $drvResults = @()
                foreach ($inf in @($t.InfNames)) {
                    $infName = ([string]$inf).Trim().ToLowerInvariant()
                    $out = (& pnputil.exe /delete-driver $infName /uninstall /force 2>&1) -join ' '
                    $drvResults += [PSCustomObject]@{ InfName = $infName; ExitCode = [int]$LASTEXITCODE; Output = $out.Trim() }
                }
                [void]$results.Add([PSCustomObject]@{
                    Type   = $vt.Type
                    Status = 'Completed'
                    Detail = ("Processed {0} driver INF removal(s)." -f $drvResults.Count)
                    Data   = $drvResults
                })
            }
            'RemoveAdminPaths' {
                $pathResults = @()
                foreach ($rp in @($t.Paths)) {
                    $exp = Expand-UserPath ([string]$rp).Trim()
                    if (-not (Test-Path -LiteralPath $exp)) {
                        $pathResults += [PSCustomObject]@{ Path = $exp; Removed = $true; Note = 'Already absent' }
                    } else {
                        Remove-Item -LiteralPath $exp -Recurse -Force -ErrorAction SilentlyContinue
                        $gone = -not (Test-Path -LiteralPath $exp)
                        $pathResults += [PSCustomObject]@{ Path = $exp; Removed = $gone; Note = if ($gone) { 'Removed' } else { 'Locked or partially remaining' } }
                    }
                }
                [void]$results.Add([PSCustomObject]@{
                    Type   = $vt.Type
                    Status = 'Completed'
                    Detail = ("Processed {0} path(s)." -f $pathResults.Count)
                    Data   = $pathResults
                })
            }
            'ClearWindowsTemp' {
                $winTemp = 'C:\Windows\Temp'
                [int64]$beforeBytes = 0
                [int64]$afterBytes = 0
                if (Test-Path -LiteralPath $winTemp) {
                    $bSum = (Get-ChildItem -LiteralPath $winTemp -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
                    if ($null -ne $bSum) { $beforeBytes = [int64]$bSum }
                    Get-ChildItem -LiteralPath $winTemp -Force -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
                    $aSum = (Get-ChildItem -LiteralPath $winTemp -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
                    if ($null -ne $aSum) { $afterBytes = [int64]$aSum }
                }
                $freedMB = [math]::Round([math]::Max(0, $beforeBytes - $afterBytes) / 1MB, 1)
                [void]$results.Add([PSCustomObject]@{
                    Type   = $vt.Type
                    Status = 'Completed'
                    Detail = ("Cleared C:\Windows\Temp (freed {0:N1} MB)." -f $freedMB)
                    Data   = [PSCustomObject]@{ FreedMB = $freedMB }
                })
            }
        }
    } catch {
        [void]$results.Add([PSCustomObject]@{
            Type   = $vt.Type
            Status = 'Error'
            Detail = $_.Exception.Message
            Data   = $null
        })
    }
}

$finalRes = [PSCustomObject]@{
    Timestamp     = (Get-Date).ToString('o')
    IsAdmin       = $true
    DryRun        = $false
    OverallStatus = 'Completed'
    Detail        = ("Executed {0} admin task(s)." -f $results.Count)
    Tasks         = @($results)
}
Write-ResultAndExit -Payload $finalRes -OutFile $ResultFile -AsJson:$Json -ExitCode 0
