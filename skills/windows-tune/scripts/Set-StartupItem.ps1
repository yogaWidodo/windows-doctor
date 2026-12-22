[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Name,

    [Parameter(Mandatory = $true)]
    [ValidateSet('Enable', 'Disable', 'RemoveOrphan')]
    [string]$Action,

    [ValidateSet('Run', 'StartupFolder')]
    [string]$Scope = 'Run',

    [switch]$Force,
    [switch]$Execute,
    [switch]$Json
)

$ErrorActionPreference = 'Stop'
$isDryRun = -not $Execute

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

function New-StartupApprovedBytes {
    param([bool]$Enabled)
    $bytes = [byte[]](0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00)
    if (-not $Enabled) {
        $bytes[0] = 0x03
        $nowFt = [BitConverter]::GetBytes([DateTime]::UtcNow.ToFileTimeUtc())
        [Array]::Copy($nowFt, 0, $bytes, 4, 8)
    }
    return $bytes
}

$keepList = Get-KeepStartupList
$isProtected = $false
foreach ($k in $keepList) {
    if ($Name -ieq $k) { $isProtected = $true; break }
}

$appKey = if ($Scope -eq 'Run') {
    'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run'
} else {
    'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder'
}

$runKey = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'
$sfDir = "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Startup"

$status = ''
$detail = ''

if (($Action -eq 'Disable' -or $Action -eq 'RemoveOrphan') -and $isProtected -and -not $Force) {
    $status = 'RefusedProtected'
    $detail = ("'{0}' is protected (SecurityHealth or keepStartup in ~/.windows-doctor.json). Pass -Force to override." -f $Name)
} elseif ($Action -eq 'RemoveOrphan') {
    $hasBacking = $false
    if ($Scope -eq 'Run') {
        $hasBacking = ($null -ne (Get-ItemProperty -Path $runKey -Name $Name -ErrorAction SilentlyContinue))
    } else {
        $hasBacking = (Test-Path -LiteralPath (Join-Path $sfDir $Name))
    }
    if ($hasBacking) {
        $status = 'RefusedNotOrphaned'
        $detail = ("Backing Run/Startup entry still exists for '{0}'. Use Disable instead of RemoveOrphan." -f $Name)
    } elseif ($isDryRun) {
        $status = 'DryRun'
        $detail = ("Would remove stale StartupApproved value '{0}' from {1}." -f $Name, $appKey)
    } else {
        Remove-ItemProperty -Path $appKey -Name $Name -ErrorAction SilentlyContinue
        $status = 'Removed'
        $detail = ("Removed stale StartupApproved value '{0}' from {1}." -f $Name, $appKey)
    }
} else {
    $enableFlag = ($Action -eq 'Enable')
    if ($isDryRun) {
        $status = 'DryRun'
        $detail = ("Would set '{0}' to {1} in {2}." -f $Name, $(if ($enableFlag) { 'Enabled (0x02)' } else { 'Disabled (0x03)' }), $appKey)
    } else {
        if (-not (Test-Path -LiteralPath $appKey)) {
            New-Item -Path $appKey -Force | Out-Null
        }
        $bytes = New-StartupApprovedBytes -Enabled $enableFlag
        Set-ItemProperty -Path $appKey -Name $Name -Value $bytes -Type Binary
        $status = 'Updated'
        $detail = ("Set '{0}' to {1} in {2}." -f $Name, $(if ($enableFlag) { 'Enabled' } else { 'Disabled' }), $appKey)
    }
}

$result = [PSCustomObject]@{
    Name      = $Name
    Action    = $Action
    Scope     = $Scope
    DryRun    = $isDryRun
    Protected = $isProtected
    Status    = $status
    Detail    = $detail
}

if ($Json) {
    $result | ConvertTo-Json -Depth 4
    exit 0
}

Write-Output ("[{0}] {1}" -f $status, $detail)
