[CmdletBinding()]
param(
    [switch]$Json
)

$ErrorActionPreference = 'SilentlyContinue'

function Get-KeepStartupList {
    $list = New-Object System.Collections.ArrayList
    [void]$list.Add('SecurityHealth')
    $cfgPath = Join-Path $HOME '.windows-doctor.json'
    if (Test-Path -LiteralPath $cfgPath) {
        try {
            $cfg = Get-Content -LiteralPath $cfgPath -Raw | ConvertFrom-Json
            if ($cfg -and $cfg.keepStartup) {
                foreach ($k in @($cfg.keepStartup)) {
                    if ($k) { [void]$list.Add([string]$k) }
                }
            }
        } catch {
            # Ignore invalid optional config
        }
    }
    return @($list)
}

function Get-ApprovedState {
    param([string]$RegistryPath, [string]$ValueName)
    if (-not (Test-Path -LiteralPath $RegistryPath)) { return 'Enabled' }
    $props = Get-ItemProperty -Path $RegistryPath -Name $ValueName -ErrorAction SilentlyContinue
    if ($null -eq $props) { return 'Enabled' }
    $bytes = $props.$ValueName
    if ($null -eq $bytes -or @($bytes).Count -eq 0) { return 'Enabled' }
    $b0 = [int]$bytes[0]
    if ($b0 -eq 2 -or $b0 -eq 6) { return 'Enabled' }
    if ($b0 -eq 1 -or $b0 -eq 3) { return 'Disabled' }
    return ("Unknown({0})" -f $b0)
}

function Resolve-ExecutablePath {
    param([string]$CommandLine)
    if (-not $CommandLine) { return $null }
    $cmd = [Environment]::ExpandEnvironmentVariables($CommandLine.Trim())
    if ($cmd.StartsWith('"')) {
        $endQuote = $cmd.IndexOf('"', 1)
        if ($endQuote -gt 1) { return $cmd.Substring(1, $endQuote - 1) }
    }
    if ($cmd -match '^([A-Za-z]:\\.+?\.(exe|cmd|bat|lnk|ps1|vbs|msc))(\s|$)') {
        return $Matches[1]
    }
    $first = ($cmd -split '\s+')[0]
    if ($first -match '^[A-Za-z]:\\') { return $first }
    return $null
}

$keepList = Get-KeepStartupList
$items = New-Object System.Collections.ArrayList

function Test-IsKeep {
    param([string]$Name)
    foreach ($k in $keepList) {
        if ($Name -ieq $k) { return $true }
    }
    return $false
}

$runSources = @(
    @{ Scope = 'HKCU_Run';    RunPath = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run';                  AppPath = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run' },
    @{ Scope = 'HKLM_Run';    RunPath = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run';                  AppPath = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run' },
    @{ Scope = 'HKLM_Run32';  RunPath = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run';      AppPath = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run32' }
)

$seenApproved = @{}
foreach ($src in $runSources) {
    $regObj = Get-ItemProperty -Path $src.RunPath -ErrorAction SilentlyContinue
    if ($regObj) {
        foreach ($prop in @($regObj.PSObject.Properties | Where-Object { $_.Name -notmatch '^PS(Path|ParentPath|ChildName|Drive|Provider)$' })) {
            $state = Get-ApprovedState -RegistryPath $src.AppPath -ValueName $prop.Name
            $exePath = Resolve-ExecutablePath -CommandLine ([string]$prop.Value)
            $orphaned = $false
            if ($exePath) {
                $orphaned = -not (Test-Path -LiteralPath $exePath)
            }
            $seenApproved[($src.AppPath + '|' + $prop.Name).ToLowerInvariant()] = $true
            [void]$items.Add([PSCustomObject]@{
                Name      = $prop.Name
                Scope     = $src.Scope
                State     = $state
                Protected = (Test-IsKeep -Name $prop.Name)
                Orphaned  = $orphaned
                Target    = $exePath
                Command   = [string]$prop.Value
            })
        }
    }
}

# Detect orphaned StartupApproved\Run entries whose Run command is already gone
foreach ($src in $runSources) {
    $appObj = Get-ItemProperty -Path $src.AppPath -ErrorAction SilentlyContinue
    if ($appObj) {
        foreach ($prop in @($appObj.PSObject.Properties | Where-Object { $_.Name -notmatch '^PS(Path|ParentPath|ChildName|Drive|Provider)$' })) {
            $key = ($src.AppPath + '|' + $prop.Name).ToLowerInvariant()
            if (-not $seenApproved.ContainsKey($key)) {
                $state = Get-ApprovedState -RegistryPath $src.AppPath -ValueName $prop.Name
                [void]$items.Add([PSCustomObject]@{
                    Name      = $prop.Name
                    Scope     = ($src.Scope + '_ApprovedOnly')
                    State     = $state
                    Protected = (Test-IsKeep -Name $prop.Name)
                    Orphaned  = $true
                    Target    = $null
                    Command   = '(no matching Run entry)'
                })
            }
        }
    }
}

# Startup folders (User + Common)
$wsh = New-Object -ComObject WScript.Shell
$sfSources = @(
    @{ Scope = 'User_StartupFolder';   Dir = "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Startup";      AppPath = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder' },
    @{ Scope = 'Common_StartupFolder'; Dir = "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\Startup";  AppPath = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder' }
)

foreach ($sf in $sfSources) {
    if (-not (Test-Path -LiteralPath $sf.Dir)) { continue }
    foreach ($f in @(Get-ChildItem -LiteralPath $sf.Dir -File -Force | Where-Object { $_.Name -ine 'desktop.ini' })) {
        $state = Get-ApprovedState -RegistryPath $sf.AppPath -ValueName $f.Name
        $target = $f.FullName
        $orphaned = $false
        if ($f.Extension -ieq '.lnk') {
            try {
                $sc = $wsh.CreateShortcut($f.FullName)
                if ($sc.TargetPath) {
                    $target = $sc.TargetPath
                    $orphaned = -not (Test-Path -LiteralPath $sc.TargetPath)
                }
            } catch {
                # Keep shortcut path if unreadable
            }
        }
        [void]$items.Add([PSCustomObject]@{
            Name      = $f.Name
            Scope     = $sf.Scope
            State     = $state
            Protected = (Test-IsKeep -Name $f.Name)
            Orphaned  = $orphaned
            Target    = $target
            Command   = $f.FullName
        })
    }
}

$enabledCount = @($items | Where-Object { $_.State -eq 'Enabled' -and -not $_.Orphaned }).Count
$disabledCount = @($items | Where-Object { $_.State -eq 'Disabled' -and -not $_.Orphaned }).Count
$orphanCount = @($items | Where-Object { $_.Orphaned }).Count

$result = [PSCustomObject]@{
    Timestamp     = (Get-Date).ToString('o')
    TotalEntries  = $items.Count
    EnabledActive = $enabledCount
    Disabled      = $disabledCount
    Orphaned      = $orphanCount
    Items         = @($items | Sort-Object Orphaned, State, Scope, Name)
}

if ($Json) {
    $result | ConvertTo-Json -Depth 5
    exit 0
}

Write-Output ("=== STARTUP AUDIT (Active Enabled: {0} | Disabled: {1} | Orphaned: {2}) ===" -f $enabledCount, $disabledCount, $orphanCount)
$result.Items | Select-Object State, Scope, Name, Protected, Orphaned, Target | Format-Table -AutoSize
