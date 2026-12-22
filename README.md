# Windows Doctor

[![Smoke Tests](https://github.com/yogaWidodo/windows-doctor/actions/workflows/smoke-tests.yml/badge.svg)](https://github.com/yogaWidodo/windows-doctor/actions/workflows/smoke-tests.yml)
[![Release](https://img.shields.io/github/v/release/yogaWidodo/windows-doctor)](https://github.com/yogaWidodo/windows-doctor/releases)
[![PowerShell](https://img.shields.io/badge/PowerShell-5.1%2B-blue?logo=powershell)](https://learn.microsoft.com/powershell/)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](./LICENSE)

An open-source pack of **6 agent skills and 12 zero-dependency PowerShell 5.1+ tools** to **observe live symptoms**, **diagnose battery drain & slow Windows 10/11 PCs**, **generate personalized `Rx` HTML patient charts**, **clean C: drive caches safely**, **tune startup apps, gaming, and WSL2 memory**, **recover black screens after GPU driver updates**, and **audit Windows host security**.

Designed for **Windows PowerShell 5.1+** and **PowerShell 7+** — no third-party modules, no telemetry, no blind "debloater" registry hacks, and **read-only / dry-run by default**.

![windows-doctor real-world Before vs After benchmark](./assets/before-after.png)

---

## Skills & Tools

| Skill | Purpose | Included PowerShell Tool(s) | Default Mode |
| :--- | :--- | :--- | :--- |
| **`windows-doctor`** | Full-system triage, live time-series symptom observer + local baseline chart, personalized `Rx` HTML dashboard, and single-prompt UAC elevation bridge | `scripts/Invoke-SystemTriage.ps1`<br>`scripts/Watch-PatientSymptoms.ps1`<br>`scripts/New-HealthReportHtml.ps1`<br>`scripts/Invoke-AdminTasks.ps1` | Read-only<br>Read-only (writes local history)<br>Read-only (writes HTML)<br>Dry-run (`-Execute` -> 1 UAC prompt) |
| **`windows-battery`** | Fast battery drain doctor: wear %, cycles, live discharge W, dGPU/MUX drain on battery, high refresh rate check, sampled energy hogs, Modern Standby (`S0`) wake history | `scripts/Get-BatteryDiag.ps1` | Read-only |
| **`windows-cleanup`** | Fast `robocopy` storage analyzer and 3-tier cache cleaner (dev, shader, browser, old IDE versions) | `scripts/Measure-DiskFootprint.ps1`<br>`scripts/Clear-SafeCaches.ps1` | Read-only<br>Dry-run (`-Execute` to delete) |
| **`windows-tune`** | Startup audit (joins `StartupApproved` flags + detects orphans), reversible toggling, and 5-pillar tuning check (power, refresh rate, gaming, WSL2 RAM cap, browsers) | `scripts/Get-StartupAudit.ps1`<br>`scripts/Set-StartupItem.ps1`<br>`scripts/Invoke-SystemTuneCheck.ps1` | Read-only<br>Dry-run (`-Execute` to apply)<br>Read-only |
| **`windows-gpu-recovery`** | Black-screen & driver-collision diagnostics across `Win32_VideoController`, phantom MUX devices, `pnputil`, `setupapi.dev.log`, TDR `4101`, and crash dumps | `scripts/Get-DisplayDiag.ps1`<br>`references/mux-and-driver-recovery.md` | Read-only |
| **`windows-security`** | Defensive host audit: Defender status/history, Firewall/UAC/proxy, `hosts` integrity, user-path Authenticode signatures, persistence sweep, WMI consumers, and listening ports | `scripts/Invoke-HostSecurityAudit.ps1` | Read-only |

Every script accepts `-Json` for machine-readable output (`ConvertTo-Json -Depth 6`) and human-readable formatted tables by default.

---

## Personalized Doctor Workflow

Instead of handing out generic checklists, `windows-doctor` behaves like a real diagnostic checkup:

1. **Observe:** `Watch-PatientSymptoms.ps1` samples CPU, disk queue, RAM, hard faults/s, GPU temp/watts, and battery discharge watts over time to catch intermittent spikes.
2. **Track History:** Stores lightweight local snapshots in `%USERPROFILE%\.windows-doctor\` (outside any repo) so future checkups show `BaselineDiff` deltas (`C:` free GB, RAM used, battery wear %, enabled startup count).
3. **Prescribe (`Rx` Receipt) & Visualize:** `New-HealthReportHtml.ps1 -Symptom "Your complaint" -Open` builds a self-contained, offline, printable **HTML Patient Chart** with an itemized Health Score (`0-100`), inline SVG sparklines, verified healthy checks, and patient-specific `Rx` cards with 1-click Copy commands.
4. **Treat Safely:** Dry-run preview first, `-Execute` only after confirmation, and one native Windows UAC dialog (`Invoke-AdminTasks.ps1`) when Admin rights are needed.

---

## Real-World Before vs After Benchmark

Measured on an anonymized **Windows 11 Home laptop (16 GB RAM, 512 GB NVMe SSD, dual-GPU MUX switch)** using this exact skill pack:

| Metric | Before | After | Change |
| :--- | :--- | :--- | :--- |
| **`C:` Free Space** | `20.66 GB` (`4.4%`) | **`110.86 GB` (`23.4%`)** | **`+90.20 GB` recovered** |
| **Disk Active Time / Queue** | `232-326%` (queue `3`) | **`0-16%`** (queue `0`) | Saturated SSD -> idle |
| **Hard Page Faults/sec** | `3,818-53,534/s` | **`1,489/s`** (fresh boot) | Heavy thrashing stopped |
| **RAM Used** | `13.29 GB` (`84.5%`) | **`10.71 GB` (`68.1%`)** | **`-2.58 GB` (`-16.4 pts`)** |
| **Commit Charge** | `18.2-18.9 GB` | **`14.5 GB`** | **`-4+ GB`** |
| **Uptime** | `10d 21h` | **`0d 0h 3m`** | Cleared via full Restart |
| **Competing iGPU Drivers** | `2` (`32.0.101.7095` + `31.0.101.3251`) | **`1`** OEM-validated | Hybrid mode restored (`OK`) |
| **Exposed Local Port `53`** | `1` listener (`0.0.0.0:53`) | **`0` listeners** | Disabled via 1-click UAC |
| **Stale `hosts` Block Lines** | `4` activation-block entries | **`0` entries** | Backed up & cleaned |
| **Defender Exclusions Audit** | Blocked (non-admin) | **Read in `6s`** via UAC bridge | `0` suspicious exclusions |

<details>
<summary><strong>Space reclaimed breakdown (how 90+ GB was safely freed)</strong></summary>

* Docker WSL2 `docker_data.vhdx` (explicitly confirmed full wipe): **`24.20 GB`**
* Chrome caches (`Cache`/`Code Cache`, `Service Worker\CacheStorage`, `OptGuideOnDeviceModel`; logins & bookmarks preserved): **`~12.13 GB`**
* `npm-cache`: **`8.95 GB`**
* `Google\DriveFS\*\content_cache` (confirmed synced & closed): **`7.98 GB`**
* `pip\Cache`: **`7.47 GB`**
* `Downloads` (user-reviewed, keeping selected file): **`6.30 GB`**
* `NVIDIA\DXCache`: **`6.11 GB`**
* `.gradle\caches` & `.tmp`: **`6.05 GB`**
* Old `AndroidStudio*` caches (kept newest): **`3.99 GB`**
* `uv\cache` (`0.43 GB`), unlocked `User Temp` (`0.31 GB`), `CrashDumps` (`0.12 GB`), `chromeTemp` (`0.07 GB`): **`0.93 GB`**

</details>

---

## Common Problems Solved (FAQ)

### How do I clean my Windows C: drive safely without deleting important files?
Run `windows-cleanup` (`Measure-DiskFootprint.ps1` followed by `Clear-SafeCaches.ps1`). It uses fast `robocopy /L` sizing so it never thrashes a saturated SSD, separates caches into **3 safety tiers**, runs **dry-run by default**, and preserves browser logins, cookies, bookmarks, history, and extensions.

### Why is my Windows 11 PC laggy or hitting 100% disk usage?
Run `windows-doctor` (`Invoke-SystemTriage.ps1`). Unlike `Get-Process`, it queries `Win32_PerfFormattedData_PerfProc_Process` to expose elevated/system bottlenecks (`TiWorker`, `System`, updaters, `OneDrive.Sync.Service`), low SSD headroom (`< 10%`), memory thrashing (`PagesInputPersec`), and firmware throttling (`Event ID 37`).

### How do I clear npm, pip, Gradle, NuGet, shader, and Docker caches on Windows?
`Clear-SafeCaches.ps1 -Targets Tier1` previews all safe developer and GPU shader caches (`npm`, `yarn`, `pnpm`, `pip`, `uv`, `NuGet`, `.gradle\caches`, `go-build`, `NVIDIA`/`AMD` DXCache, browser caches). Docker `docker_data.vhdx` is intentionally kept out of bulk tiers so you choose between pruning unused images and wiping volumes.

### How do I fix a black screen after updating Intel or AMD graphics drivers on a laptop?
Run `windows-gpu-recovery` (`Get-DisplayDiag.ps1`). On dual-GPU MUX-switch laptops, generic driver updaters often collide with Windows Update (`0x8024200B`) or get interrupted during shutdown (`setupapi.dev.log` `0xE0000223`). Switch BIOS to Discrete mode, remove duplicate `oemXX.inf` packages via `Invoke-AdminTasks.ps1` (`RemoveDriverInf`), return to Hybrid mode, and install the OEM-validated iGPU driver.

### Why is my Windows laptop battery draining so fast?
Run `windows-battery` (`Get-BatteryDiag.ps1`). It measures live discharge wattage (W), battery wear %, cycle count, whether a discrete GPU or Discrete-only MUX mode is preventing idle sleep, high refresh rates (`>= 120 Hz`) unplugged, sampled background CPU hogs, and Modern Standby (`S0`) wake transitions. Use `Invoke-AdminTasks.ps1` with `GetPowerRequests` to inspect `powercfg /requests` wake locks via one native Windows UAC prompt.

### How do I check for malware, suspicious ports, or Defender exclusions on Windows?
Run `windows-security` (`Invoke-HostSecurityAudit.ps1`) for a read-only audit covering Defender status, threat history, Firewall/UAC/proxy, `hosts` integrity, Authenticode signatures on processes in `AppData`/`Temp`/`ProgramData`, persistence entries, WMI consumers, and non-loopback TCP listeners. Use `Invoke-AdminTasks.ps1` with `GetDefenderExclusions` to inspect exclusions via one native Windows UAC prompt.

---

## Safety Model

1. **Read-only by default:** Diagnostic, tuning-check, GPU-diag, startup-audit, and security-audit scripts make zero changes.
2. **Dry-run by default:** `Clear-SafeCaches.ps1` and `Set-StartupItem.ps1` preview actions until `-Execute` is explicitly passed.
3. **3-tier storage cleanup:**
   * **Tier 1 (`Tier1_SafeCache`):** Pure rebuildable caches (`npm`, `yarn`, `pnpm`, `pip`, `uv`, `NuGet`, `.gradle\caches`, `go-build`, `CrashDumps`, unlocked `Temp`, `WER`, `NVIDIA`/`AMD` shader caches, browser `Cache`/`Code Cache`/`GPUCache`). Browser logins, cookies, bookmarks, history, and extensions are always preserved.
   * **Tier 2 (`Tier2_ConfirmFirst`):** Old `AndroidStudio*` / `JetBrains\*` caches (keeps newest), browser `Service Worker\CacheStorage` & `OptGuideOnDeviceModel`, `DriveFS\*\content_cache` (blocked if running), Docker `docker_data.vhdx`, `Downloads`, `Recycle Bin`, `hiberfil.sys`, `C:\Windows.old`. `Downloads` and `docker_data.vhdx` are intentionally refused from bulk deletion.
   * **Tier 3 (`Tier3_ProtectedInfo`):** Never deleted (`protectedPaths`, `OneDrive*`, `.cache\codebase-memory-mcp`, `.ollama`, `.cache\huggingface`).
4. **No UAC bypasses (One-Click Native UAC Bridge):** Actions requiring Administrator rights (`GetDefenderExclusions`, `GetPowerRequests`, `CleanHostsDomains`, `DisableService`, `UninstallMsi`, `RemoveDriverInf`, `RemoveAdminPaths`, `ClearWindowsTemp`) run through `Invoke-AdminTasks.ps1` using a **strict 8-task allowlist** (no arbitrary shell injection) and hard blocklists on critical OS services, inbox drivers, and system roots. It previews in dry-run mode first, triggers **one** native Windows UAC **"Yes / No"** dialog (`-Verb RunAs`) on `-Execute`, backs up `hosts` to `hosts.<timestamp>.bak`, and falls back gracefully if UAC is declined.

---

## Installation

### Option 1: Agent Skills CLI (Antigravity, Claude Code, Cursor, Codex, Gemini CLI)

```powershell
npx skills add yogaWidodo/windows-doctor
```

### Option 2: Antigravity Plugin or Global Skills

Clone into your global Antigravity plugin or skills directory:

```powershell
# As a single plugin bundle:
git clone https://github.com/yogaWidodo/windows-doctor.git "$HOME\.gemini\config\plugins\windows-doctor"

# Or copy individual skills directly into global skills:
Copy-Item -Recurse .\skills\* "$HOME\.gemini\config\skills\"
```

### Option 3: Standalone PowerShell CLI (No AI Agent Required)

Run any script directly on Windows 10/11:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\skills\windows-doctor\scripts\Invoke-SystemTriage.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\skills\windows-cleanup\scripts\Measure-DiskFootprint.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\skills\windows-cleanup\scripts\Clear-SafeCaches.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\skills\windows-tune\scripts\Get-StartupAudit.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\skills\windows-tune\scripts\Invoke-SystemTuneCheck.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\skills\windows-gpu-recovery\scripts\Get-DisplayDiag.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\skills\windows-security\scripts\Invoke-HostSecurityAudit.ps1
```

Add `-Json` to any command to integrate it with your own scripts or monitoring.

---

## Personal Configuration (Optional)

Copy [`examples/windows-doctor.example.json`](./examples/windows-doctor.example.json) to `%USERPROFILE%\.windows-doctor.json` to keep personal paths and startup apps protected without modifying the repository:

```json
{
  "protectedPaths": [
    "C:\\Games",
    "C:\\Program Files (x86)\\Steam\\steamapps",
    "%USERPROFILE%\\.cache\\my-tool"
  ],
  "keepStartup": [
    "SecurityHealth",
    "MyNetworkMonitor"
  ],
  "preferOemGpuDriver": true
}
```

`.windows-doctor.json` is git-ignored so personal paths are never accidentally committed.

---

## Verification & Smoke Tests

Run the automated PowerShell 5.1 AST, pure-ASCII, frontmatter, personal-data scan, and live read-only / dry-run test suite:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\Invoke-SmokeTests.ps1
```

Use `-SkipLiveRuns` for static checks only, or `-ForbiddenPatterns 'your-username','your-serial'` before opening a pull request.

---

## Contributing

See [CONTRIBUTING.md](./CONTRIBUTING.md) for guidelines on adding new cache rules, OEM MUX-switch laptop notes, or tuning checks.

## License

[MIT](./LICENSE)
