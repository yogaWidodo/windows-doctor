# Contributing to Windows Doctor

Thank you for helping make Windows troubleshooting safer, faster, and more transparent for everyone.

## Principles

1. **Zero personal data:** Never commit usernames, machine serial numbers, private domains, or hardcoded `C:\Users\<name>\` paths. Use `$env:USERPROFILE`, `$env:LOCALAPPDATA`, `$env:APPDATA`, or `$HOME`.
2. **Read-only / Dry-run by default:** Any script that modifies files, registry entries, or services must default to dry-run and require an explicit `-Execute` switch.
3. **Never bypass UAC:** For Administrator-only actions, output exact copy-paste PowerShell commands (with backup steps like `hosts.bak`) instead of attempting hidden elevation.
4. **No blind debloating:** Only add reversible, measurable, well-explained optimizations. Never disable Windows Defender, Firewall, Windows Update, or core OS services.

## PowerShell 5.1 Compatibility Checklist

Every `.ps1` script **must** work on stock Windows PowerShell 5.1:

* **Pure ASCII only** (bytes `0-127`). PowerShell 5.1 parses BOM-less UTF-8 as Windows-1252, so em-dashes, arrows, or emoji break syntax parsing.
* Do **not** use PowerShell 7+ operators (`??`, `?.`, ternary `? :`, `&&`, `||`).
* Always wrap collections in `@(...)` before reading `.Count`.
* Support `[CmdletBinding()]` and a `-Json` switch returning valid `ConvertTo-Json -Depth 6`.
* Use `robocopy ... /L /S /XJ /BYTES` instead of recursive `Get-ChildItem` when sizing large directories.

## What to Contribute

* **Cache rules (`windows-cleanup`):** Add new developer/IDE/creative-tool cache paths to both `Measure-DiskFootprint.ps1` and `Clear-SafeCaches.ps1` under the appropriate tier (`Tier1_SafeCache` only for zero data-loss rebuildable caches).
* **Tuning checks (`windows-tune`):** Add safe, read-only recommendations to `Invoke-SystemTuneCheck.ps1`.
* **OEM MUX-switch notes (`windows-gpu-recovery`):** Expand `references/mux-and-driver-recovery.md` with verified BIOS menu paths and recovery tips for additional laptop vendors.
* **Security checks (`windows-security`):** Add defensive, evidence-first checks to `Invoke-HostSecurityAudit.ps1` without false-positive alarmism on legitimate dev tools.

## Before Opening a Pull Request

Run the smoke test suite on Windows PowerShell 5.1:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\Invoke-SmokeTests.ps1 -ForbiddenPatterns 'your-username','your-host-serial'
```

All AST, ASCII, frontmatter, personal-data, and live JSON checks must pass with `0 failed`.
