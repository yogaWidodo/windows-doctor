---
name: windows-tune
description: >-
  Audit and tune Windows 10/11 startup apps, power plans, uptime, display refresh
  rates, gaming settings, WSL2 memory limits, SSD settings, and browser overhead.
  Use when a PC feels sluggish at boot, runs high on RAM, stutters in games, or
  the user wants safe performance tuning without risky registry hacks.
license: MIT
---

# Windows Tune

Focus on measurable, reversible Windows settings — never blind "debloater" scripts that break updates or security.

## 1. Audit Startup Apps

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>\scripts\Get-StartupAudit.ps1" -Json
```

Windows stores Task Manager's toggle in `StartupApproved\Run`, `StartupApproved\Run32`, and `StartupApproved\StartupFolder` (`byte[0]` = `2`/`6` Enabled, `1`/`3` Disabled). Always inspect those flags before claiming an entry in `Run` is actively launching.

To toggle reversibly (defaults to **DryRun**):

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>\scripts\Set-StartupItem.ps1" -Name "<AppName>" -Action Disable -Scope Run
```

Add `-Execute` after user confirmation. Protected items (`SecurityHealth` and anything in `%USERPROFILE%\.windows-doctor.json` `keepStartup`) are refused unless `-Force` is passed. Use `-Action RemoveOrphan` only for stale `StartupApproved` values with no backing `Run` command or Startup file.

## 2. Run the 5-Pillar Tuning Check

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>\scripts\Invoke-SystemTuneCheck.ps1" -Json
```

Checks:
1. **Power & Uptime:** Power plan, Fast Startup (`HiberbootEnabled`), uptime >= 7 days, battery wear %.
2. **Display & Gaming:** High-refresh panels stuck at `60 Hz`, Hardware-Accelerated GPU Scheduling (`HwSchMode`), Game Mode, Xbox Game DVR background capture.
3. **Memory, Virtualization & WSL2:** RAM pressure, pagefile auto-management, VBS/HVCI trade-off (informational — keep on unless user explicitly accepts reduced kernel security), and missing `%USERPROFILE%\.wslconfig` cap on <=16 GB RAM dev laptops.
4. **Storage & Filesystem:** SSD TRIM (`DisableDeleteNotify`), free space `< 15%`, Storage Sense.
5. **Dev & Browser Overhead:** Multiple simultaneous browser engines, local dev DNS listeners on port `53`.

## 3. Common Safe Fixes

* **WSL2 RAM cap (16 GB laptops):** Create `%USERPROFILE%\.wslconfig`:
  ```ini
  [wsl2]
  memory=4GB
  swap=2GB
  ```
* **Browsers:** Stick to one browser at a time; enable **Memory Saver** (`chrome://settings/performance`) or **Sleeping Tabs** (`edge://settings/system`).
* **Long uptime:** Use `Start -> Power -> Restart` (not Shut down) when Fast Startup is enabled so pending driver/kernel updates complete cleanly.
* **Thermals & fans:** When `Kernel-Processor-Power` Event ID `37` appears, check dust in intake vents/heatsink fins. Clean with short bursts of compressed air while powered off, unplugged, and **holding fan blades still**. Use HWiNFO64 (Sensors-only) for exact CPU temps and fan RPMs.
