[CmdletBinding()]
param(
    [switch]$Json
)

$ErrorActionPreference = 'SilentlyContinue'
$findings = New-Object System.Collections.ArrayList

function Add-Finding {
    param([string]$Severity, [string]$Area, [string]$Message, [string]$Remediation)
    [void]$findings.Add([PSCustomObject]@{
        Severity    = $Severity
        Area        = $Area
        Message     = $Message
        Remediation = $Remediation
    })
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

# 1. Windows Defender & Antivirus
$mp = Get-MpComputerStatus
$sigAgeHours = $null
if ($mp -and $mp.AntivirusSignatureLastUpdated) {
    $sigAgeHours = [math]::Round(((Get-Date) - $mp.AntivirusSignatureLastUpdated).TotalHours, 1)
}
$defenderInfo = [PSCustomObject]@{
    Available          = ($null -ne $mp)
    AMRunningMode      = if ($mp) { $mp.AMRunningMode } else { $null }
    AntivirusEnabled   = if ($mp) { [bool]$mp.AntivirusEnabled } else { $null }
    RealTimeProtection = if ($mp) { [bool]$mp.RealTimeProtectionEnabled } else { $null }
    BehaviorMonitor    = if ($mp) { [bool]$mp.BehaviorMonitorEnabled } else { $null }
    IoavProtection     = if ($mp) { [bool]$mp.IoavProtectionEnabled } else { $null }
    TamperProtected    = if ($mp) { [bool]$mp.IsTamperProtected } else { $null }
    SigVersion         = if ($mp) { $mp.AntivirusSignatureVersion } else { $null }
    SigAgeHours        = $sigAgeHours
    LastQuickScan      = if ($mp -and $mp.QuickScanEndTime) { $mp.QuickScanEndTime.ToString('o') } else { $null }
    LastFullScan       = if ($mp -and $mp.FullScanEndTime) { $mp.FullScanEndTime.ToString('o') } else { $null }
    Exclusions         = $null
}

if ($mp) {
    if (-not $mp.RealTimeProtectionEnabled) {
        Add-Finding -Severity 'High' -Area 'Defender' -Message 'Windows Defender Real-Time Protection is OFF.' -Remediation 'Verify whether a trusted third-party AV is installed; otherwise re-enable in Windows Security.'
    }
    if (-not $mp.IsTamperProtected) {
        Add-Finding -Severity 'Medium' -Area 'Defender' -Message 'Tamper Protection is disabled.' -Remediation 'Enable Tamper Protection in Windows Security -> Virus & threat protection -> Manage settings.'
    }
    if ($null -ne $sigAgeHours -and $sigAgeHours -gt 72) {
        Add-Finding -Severity 'Medium' -Area 'Defender' -Message ("Antivirus definitions are {0}h old." -f $sigAgeHours) -Remediation 'Run Update-MpSignature or check Windows Update.'
    }
    if (-not $mp.FullScanEndTime) {
        Add-Finding -Severity 'Low' -Area 'Defender' -Message 'No Full Defender scan is on record.' -Remediation 'Run a Full Scan or Microsoft Defender Offline scan overnight in Windows Security.'
    }
}

$prefs = Get-MpPreference
if ($isAdmin -and $prefs) {
    $defenderInfo.Exclusions = [PSCustomObject]@{
        Paths      = @($prefs.ExclusionPath)
        Processes  = @($prefs.ExclusionProcess)
        Extensions = @($prefs.ExclusionExtension)
    }
} else {
    $defenderInfo.Exclusions = 'RequiresAdmin'
    Add-Finding -Severity 'Info' -Area 'Defender' -Message 'Defender exclusions cannot be inspected without Administrator rights.' -Remediation 'Check manually: Windows Security -> Virus & threat protection -> Manage settings -> Exclusions.'
}

$threatHistory = @(Get-MpThreatDetection | Select-Object -First 20 | ForEach-Object {
    [PSCustomObject]@{
        Time          = if ($_.InitialDetectionTime) { $_.InitialDetectionTime.ToString('o') } else { $null }
        ThreatId      = $_.ThreatID
        ActionSuccess = $_.ActionSuccess
        Resources     = @($_.Resources)
    }
})
if ($threatHistory.Count -gt 0) {
    $failedThreats = @($threatHistory | Where-Object { -not $_.ActionSuccess }).Count
    if ($failedThreats -gt 0) {
        Add-Finding -Severity 'High' -Area 'Defender' -Message ("{0} past threat detection(s) did not report ActionSuccess=True." -f $failedThreats) -Remediation 'Open Windows Security -> Protection history immediately and run an Offline scan.'
    } else {
        Add-Finding -Severity 'Info' -Area 'Defender' -Message ("{0} remediated past threat detection(s) in Defender history." -f $threatHistory.Count) -Remediation 'Review sources (avoid cracks/repacks) and run a Full scan if you have not recently.'
    }
}

# 2. Firewall, UAC & Proxy
$firewall = @(Get-NetFirewallProfile | ForEach-Object {
    if (-not $_.Enabled) {
        Add-Finding -Severity 'High' -Area 'Firewall' -Message ("Windows Firewall profile '{0}' is DISABLED." -f $_.Name) -Remediation 'Re-enable in Windows Security -> Firewall & network protection.'
    }
    [PSCustomObject]@{
        Name    = $_.Name
        Enabled = [bool]$_.Enabled
    }
})
$uacReg = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' -ErrorAction SilentlyContinue
$enableLua = if ($uacReg) { [int]$uacReg.EnableLUA } else { $null }
$consentBehavior = if ($uacReg) { [int]$uacReg.ConsentPromptBehaviorAdmin } else { $null }
if ($enableLua -eq 0) {
    Add-Finding -Severity 'High' -Area 'UAC' -Message 'UAC (EnableLUA) is disabled.' -Remediation 'Re-enable User Account Control in Control Panel.'
}
$inetReg = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction SilentlyContinue
$proxyEnable = if ($inetReg) { [int]$inetReg.ProxyEnable } else { 0 }
$proxyServer = if ($inetReg) { [string]$inetReg.ProxyServer } else { '' }
$autoConfigUrl = if ($inetReg) { [string]$inetReg.AutoConfigURL } else { '' }
if ($proxyEnable -eq 1 -or $autoConfigUrl) {
    Add-Finding -Severity 'Medium' -Area 'Proxy' -Message ("System proxy or AutoConfigURL is set (ProxyEnable={0}, ProxyServer='{1}', AutoConfigURL='{2}')." -f $proxyEnable, $proxyServer, $autoConfigUrl) -Remediation 'Confirm this proxy belongs to your VPN/workplace; otherwise clear it in Settings -> Network & internet -> Proxy.'
}

# 3. hosts file integrity
$hostsPath = 'C:\Windows\System32\drivers\etc\hosts'
$hostsEntries = @()
$hostsSuspicious = @()
if (Test-Path -LiteralPath $hostsPath) {
    $hostsEntries = @(Get-Content -LiteralPath $hostsPath | Where-Object { $_ -match '\S' -and $_ -notmatch '^\s*#' } | ForEach-Object { $_.Trim() })
    foreach ($line in $hostsEntries) {
        if ($line -notmatch '^(127\.0\.0\.1|::1)\s+localhost$' -and $line -notmatch 'docker\.internal$') {
            $hostsSuspicious += $line
        }
    }
    if ($hostsSuspicious.Count -gt 0) {
        Add-Finding -Severity 'Low' -Area 'HostsFile' -Message ("{0} non-default hosts entry/entries found (e.g., license blocks or custom dev domains)." -f $hostsSuspicious.Count) -Remediation 'Inspect hosts entries; back up hosts to hosts.bak and remove unknown lines in Admin PowerShell, then run ipconfig /flushdns.'
    }
}

# 4. Process signature verification (user-writable dirs) + Temp executables
$userPathProcs = @(Get-CimInstance -ClassName Win32_Process | Where-Object {
    $_.ExecutablePath -and $_.ExecutablePath -match '\\(Temp|AppData|ProgramData|Downloads|Users\\Public)\\'
} | ForEach-Object {
    $sig = Get-AuthenticodeSignature -LiteralPath $_.ExecutablePath
    $signer = if ($sig -and $sig.SignerCertificate) { ($sig.SignerCertificate.Subject -split ',')[0] } else { '(UNSIGNED)' }
    $status = if ($sig) { [string]$sig.Status } else { 'Unknown' }
    if ($status -ne 'Valid') {
        $sev = if ($_.ExecutablePath -match '\\(Temp|Downloads|Users\\Public)\\') { 'High' } else { 'Low' }
        Add-Finding -Severity $sev -Area 'UnsignedProcess' -Message ("Process '{0}' (PID {1}) in user-writable path has signature status '{2}'." -f $_.Name, $_.ProcessId, $status) -Remediation ("Inspect file path: {0}" -f $_.ExecutablePath)
    }
    [PSCustomObject]@{
        Name      = $_.Name
        PID       = [int]$_.ProcessId
        SigStatus = $status
        Signer    = $signer
        Path      = $_.ExecutablePath
    }
} | Sort-Object SigStatus, Name)

$tempExecs = @(Get-ChildItem -LiteralPath $env:TEMP -Recurse -File -Force -ErrorAction SilentlyContinue | Where-Object {
    $_.Extension -match '^\.(exe|dll|bat|cmd|ps1|vbs|scr)$'
} | Select-Object -First 40 | ForEach-Object {
    [PSCustomObject]@{
        Modified = $_.LastWriteTime.ToString('yyyy-MM-dd HH:mm')
        SizeKB   = [math]::Round($_.Length / 1KB, 1)
        Path     = $_.FullName
    }
})

# 5. Persistence sweep (Run/RunOnce, Startup, Scheduled Tasks, Services, WMI Subscriptions)
$runEntries = @()
foreach ($rk in @(
    'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run',
    'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce',
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run',
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'
)) {
    $obj = Get-ItemProperty -Path $rk -ErrorAction SilentlyContinue
    if ($obj) {
        foreach ($prop in @($obj.PSObject.Properties | Where-Object { $_.Name -notmatch '^PS(Path|ParentPath|ChildName|Drive|Provider)$' })) {
            $runEntries += [PSCustomObject]@{ Key = $rk; Name = $prop.Name; Value = [string]$prop.Value }
        }
    }
}

$startupFiles = @()
foreach ($sf in @(
    "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Startup",
    "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\Startup"
)) {
    if (Test-Path -LiteralPath $sf) {
        foreach ($f in @(Get-ChildItem -LiteralPath $sf -File -Force | Where-Object { $_.Name -ine 'desktop.ini' })) {
            $startupFiles += [PSCustomObject]@{ Folder = $sf; Name = $f.Name; Path = $f.FullName }
        }
    }
}

$nonMsTasks = @(Get-ScheduledTask | Where-Object { $_.State -ne 'Disabled' -and $_.TaskPath -notmatch '^\\Microsoft\\' } | ForEach-Object {
    $act = ($_.Actions | Select-Object -First 1)
    [PSCustomObject]@{
        TaskPath = $_.TaskPath
        TaskName = $_.TaskName
        Execute  = if ($act) { $act.Execute } else { $null }
        Args     = if ($act) { $act.Arguments } else { $null }
    }
})

$nonMsServices = @(Get-CimInstance -ClassName Win32_Service | Where-Object {
    $_.State -eq 'Running' -and $_.PathName -and $_.PathName -notmatch 'C:\\Windows\\'
} | ForEach-Object {
    [PSCustomObject]@{
        Name        = $_.Name
        DisplayName = $_.DisplayName
        StartMode   = $_.StartMode
        PathName    = $_.PathName
    }
})

$wmiFilters = @(Get-CimInstance -Namespace 'root\subscription' -ClassName __EventFilter -ErrorAction SilentlyContinue | Select-Object Name, Query)
$wmiConsumers = @(Get-CimInstance -Namespace 'root\subscription' -ClassName CommandLineEventConsumer -ErrorAction SilentlyContinue | Select-Object Name, CommandLineTemplate)
if ($wmiConsumers.Count -gt 0) {
    Add-Finding -Severity 'Medium' -Area 'WmiPersistence' -Message ("{0} WMI CommandLineEventConsumer subscription(s) detected." -f $wmiConsumers.Count) -Remediation 'Review root\subscription consumers carefully; legitimate tools rarely use CommandLineEventConsumer.'
}

# 6. Network exposure
$listeners = @(Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue | Where-Object { $_.LocalAddress -notin @('127.0.0.1', '::1') } | ForEach-Object {
    $p = Get-Process -Id $_.OwningProcess -ErrorAction SilentlyContinue
    $pName = if ($p) { $p.ProcessName } else { 'unknown' }
    $note = ''
    if ($_.LocalPort -eq 53 -and $pName -match 'Acrylic') { $note = 'Known dev tool (Acrylic DNS / Valet)' }
    elseif ($_.LocalPort -in @(5432, 3306, 6379, 27017)) { $note = 'Local database service exposed on non-loopback' }
    elseif ($_.LocalPort -in @(135, 139, 445, 5040) -or $_.LocalPort -ge 49664) { $note = 'Standard Windows service' }
    [PSCustomObject]@{
        LocalAddress = $_.LocalAddress
        LocalPort    = [int]$_.LocalPort
        PID          = [int]$_.OwningProcess
        Process      = $pName
        Note         = $note
    }
} | Sort-Object LocalPort)

$externalConns = @(Get-NetTCPConnection -State Established -ErrorAction SilentlyContinue | Where-Object {
    $_.RemoteAddress -notmatch '^(127\.|::1|0\.0\.0\.0|192\.168\.|10\.|172\.(1[6-9]|2\d|3[01])\.)'
} | Group-Object OwningProcess | ForEach-Object {
    $p = Get-Process -Id $_.Name -ErrorAction SilentlyContinue
    [PSCustomObject]@{
        Process      = if ($p) { $p.ProcessName } else { 'unknown' }
        PID          = [int]$_.Name
        Connections  = $_.Count
        SampleRemote = (@($_.Group.RemoteAddress | Select-Object -Unique | Select-Object -First 3) -join ', ')
    }
} | Sort-Object Connections -Descending | Select-Object -First 20)

$result = [PSCustomObject]@{
    Timestamp          = (Get-Date).ToString('o')
    IsAdmin            = $isAdmin
    Defender           = $defenderInfo
    ThreatHistory      = $threatHistory
    Firewall           = $firewall
    Uac                = [PSCustomObject]@{ EnableLUA = $enableLua; ConsentPromptBehaviorAdmin = $consentBehavior }
    Proxy              = [PSCustomObject]@{ ProxyEnable = $proxyEnable; ProxyServer = $proxyServer; AutoConfigURL = $autoConfigUrl }
    HostsNonComment    = $hostsEntries
    HostsCustomLines   = @($hostsSuspicious)
    UserPathProcesses  = $userPathProcs
    TempExecutables    = $tempExecs
    RunEntries         = @($runEntries)
    StartupFiles       = @($startupFiles)
    NonMsTasks         = $nonMsTasks
    NonMsServices      = $nonMsServices
    WmiFilters         = $wmiFilters
    WmiConsumers       = $wmiConsumers
    Listeners          = $listeners
    ExternalConns      = $externalConns
    Findings           = @($findings)
}

if ($Json) {
    $result | ConvertTo-Json -Depth 6
    exit 0
}

Write-Output ("=== HOST SECURITY AUDIT (IsAdmin: {0}) ===" -f $isAdmin)
Write-Output ("Defender: AV={0} | RealTime={1} | Behavior={2} | Tamper={3} | SigAge={4}h | LastFullScan={5}" -f $defenderInfo.AntivirusEnabled, $defenderInfo.RealTimeProtection, $defenderInfo.BehaviorMonitor, $defenderInfo.TamperProtected, $sigAgeHours, $defenderInfo.LastFullScan)
Write-Output ("Firewall: {0}" -f (($firewall | ForEach-Object { "{0}={1}" -f $_.Name, $_.Enabled }) -join ', '))
Write-Output ("UAC={0} (Prompt={1}) | ProxyEnable={2}" -f $enableLua, $consentBehavior, $proxyEnable)

Write-Output ''
Write-Output '=== FINDINGS ==='
if ($findings.Count -eq 0) {
    Write-Output 'No security issues detected.'
} else {
    $findings | Format-Table -AutoSize -Wrap
}

Write-Output '=== LISTENING NON-LOOPBACK TCP PORTS ==='
$listeners | Format-Table -AutoSize

Write-Output '=== PROCESSES IN USER-WRITABLE PATHS ==='
$userPathProcs | Select-Object Name, PID, SigStatus, Signer | Format-Table -AutoSize

if ($hostsEntries.Count -gt 0) {
    Write-Output '=== HOSTS FILE (non-comment) ==='
    $hostsEntries | ForEach-Object { Write-Output ("  {0}" -f $_) }
}
if ($externalConns.Count -gt 0) {
    Write-Output '=== ESTABLISHED EXTERNAL CONNECTIONS ==='
    $externalConns | Format-Table -AutoSize
}
