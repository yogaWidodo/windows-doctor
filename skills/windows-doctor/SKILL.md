---
name: windows-doctor
description: >-
  Full-system Windows 10/11 health triage and PC troubleshooting. Diagnose slow,
  laggy, stuttering, overheating, high-RAM, or 100% disk-usage PCs, inspect
  TiWorker/updater spikes, and run allowlisted Admin tasks through one native
  Windows UAC prompt before routing to cleanup, tuning, GPU recovery, or security.
license: MIT
---

# Windows Doctor (System Triage)

Run a single read-only diagnostic pass first so every recommendation is backed by live Windows telemetry rather than guesses.

## Step 1: Run Triage

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>\scripts\Invoke-SystemTriage.ps1" -Json
```

* Remove `-Json` for human-readable tables.
* **Sandboxed agents:** Standard Windows sandboxes block CIM/WMI, physical disks, cross-process inspection, and Event Logs. Try sandboxed first; if CIM/disks come back empty, re-run unsandboxed with read-only intent.

## Step 2: Interpret Bottlenecks & Route

| Signal in Triage Output | Likely Cause | Next Skill |
| :--- | :--- | :--- |
| `TiWorker`, `BackgroundDownload`, or `OneDrive.Sync.Service` high CPU/IO | Active updates or cloud sync | Wait for completion, then re-check before changing settings |
| Volume `FreePct < 15%` or `Volsnap Event ID 36` | SSD nearly full (slow writes, broken updates/restore points) | `windows-cleanup` |
| `RAM >= 75%`, `HardFaultsSec >= 1000`, high `MemCompressionMB` | Too many apps/browsers/startup daemons or uncapped WSL2 | `windows-tune` |
| `UptimeDays >= 7` or `PendingReboot` flags `True` | Kernel/driver updates stuck behind Fast Startup | Full **Restart** (`Start -> Power -> Restart`, not Shut down) |
| `FirmwareThrottleId37 > 0` or high GPU temp | Thermal/dust throttling, Balanced/battery limits, or standby state | `windows-tune` (thermals & power) |
| `DisplayTdrId4101 > 0`, `ErrorCode != 0`, or post-update black screen | GPU driver collision, interrupted PnP, or TDR reset | `windows-gpu-recovery` |
| Unexpected listeners, crashes, or user asks for virus/security check | Potential malware or unwanted persistence | `windows-security` |

Note on `CpuThreadPct`: `Win32_PerfFormattedData_PerfProc_Process` reports CPU per **logical thread** (e.g., `200%` on a 20-thread CPU equals `10%` total CPU). It intentionally replaces `Get-Process` delta because `Get-Process` misses elevated/kernel workers like `TiWorker`, `System`, and updaters.

## Step 3: Respect User Preferences

Scripts automatically read optional `%USERPROFILE%\.windows-doctor.json` (`protectedPaths`, `keepStartup`, `preferOemGpuDriver`). See `examples/windows-doctor.example.json` in the repo root. Never delete user files or bypass UAC.

## Step 4: Handling Administrator Actions (One-Click Windows UAC)

When a fix genuinely requires Administrator rights, do **not** make the user manually open Terminal (Admin) and copy-paste multi-line commands. Batch allowlisted actions into [`scripts/Invoke-AdminTasks.ps1`](./scripts/Invoke-AdminTasks.ps1):

1. Preview first (default **DryRun**, never prompts UAC):
   ```powershell
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>\scripts\Invoke-AdminTasks.ps1" -TasksFile "<manifest.json>" -Json
   ```
2. After the user approves the exact actions, re-run with `-Execute`. If non-elevated, it triggers **one** native Windows UAC **"Yes / No"** dialog (`Start-Process -Verb RunAs -Wait`) and returns the JSON results directly.
3. Allowed task types only (no arbitrary shell injection): `GetDefenderExclusions`, `CleanHostsDomains`, `DisableService`, `UninstallMsi`, `RemoveDriverInf`, `RemoveAdminPaths`, `ClearWindowsTemp`.
4. If the user cancels UAC (`OverallStatus: "UacCancelled"`), display the returned `FallbackHint` cleanly instead of retrying.

## Step 5: Verify Before vs After

After completing fixes in sibling skills (and any restart), re-run `Invoke-SystemTriage.ps1` and present a concise **Before vs After** table (uptime, `C:` free GB/%, disk active %, CPU %, RAM %, commit MB, hard faults/s).
