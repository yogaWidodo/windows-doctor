---
name: windows-security
description: >-
  Run a read-only defensive security audit on a Windows 10/11 host: Defender
  status and threat history, Firewall/UAC/proxy settings, hosts file integrity,
  Authenticode signatures on user-path processes, persistence sweep, WMI
  subscriptions, and non-loopback network listeners. Use when a user asks to
  check for viruses, malware, suspicious apps, or security issues on their PC.
license: MIT
---

# Windows Host Security Audit

Evidence-first, non-alarmist defensive check. Never accuse legitimate dev tools of being malware without verifying binary paths and signatures.

## Step 1: Run the Read-Only Audit

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>\scripts\Invoke-HostSecurityAudit.ps1" -Json
```

Covers 7 defensive checks:
1. **Defender & AV:** Real-Time Protection, Behavior Monitor, IOAV, Tamper Protection, definition age, `LastQuickScan` / `LastFullScan`, `Get-MpThreatDetection` history, and exclusions (`RequiresAdmin` when non-elevated).
2. **Firewall, UAC & Proxy:** Domain/Private/Public firewall profiles, `EnableLUA`, WinINET `ProxyEnable` / `AutoConfigURL`.
3. **`hosts` Integrity:** Non-comment entries separating `localhost` / `*.docker.internal` from custom overrides or activation-block lines.
4. **Process Signatures:** Authenticode status for running processes in `AppData`, `Temp`, `ProgramData`, `Downloads`, or `Users\Public`, plus scripts/executables in `%TEMP%`.
5. **Persistence Sweep:** `Run`/`RunOnce` keys, Startup folders, non-Microsoft enabled Scheduled Tasks, non-Microsoft running Services outside `C:\Windows`, and WMI `CommandLineEventConsumer` subscriptions.
6. **Network Exposure:** Non-loopback TCP listeners mapped to owning process (noting standard Windows ports and known dev tooling like Acrylic/Valet DNS on port `53`) and outbound external connections grouped by process.
7. **Risk Summary:** Findings ranked `High` / `Medium` / `Low` / `Info`.

## Step 2: Interpret Calmly & Clearly

* **Cracked software / repacks:** Flagged past detections or activation-block `hosts` entries indicate prior risk — note that third-party repacks are a common vector for info-stealers and recommend removing leftover entries/extensions.
* **Dev tools are not malware:** Verify service binary paths before flagging port `53` (`AcrylicDNSProxySvc` = Laravel Valet), Node/Python/Docker listeners, or local DBs. Suggest binding/disabling unused dev services listening on `0.0.0.0`.
* **Never bypass UAC:** Editing `hosts`, inspecting Defender exclusions, disabling services, or uninstalling machine-wide MSIs requires Administrator privileges. Batch those tasks (`GetDefenderExclusions`, `CleanHostsDomains`, `DisableService`, `UninstallMsi`, `RemoveAdminPaths`) through `windows-doctor`'s `scripts\Invoke-AdminTasks.ps1` — preview DryRun first, then run with `-Execute` so the user only clicks **Yes** once on the native Windows UAC dialog (backing up `hosts` to `hosts.<timestamp>.bak` automatically). Fall back to copy-paste Admin PowerShell only if UAC is declined (`UacCancelled`).
* **Always remind about manual checks when non-elevated:**
  * `Windows Security -> Virus & threat protection -> Manage settings -> Exclusions`
  * Run a **Full Scan** or **Microsoft Defender Offline scan** if `LastFullScan` is empty.
