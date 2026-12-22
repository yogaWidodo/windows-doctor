# Windows Doctor

An open-source pack of **5 agent skills and 9 zero-dependency PowerShell 5.1+ tools** for diagnosing lag, reclaiming disk space safely, tuning Windows 10/11 performance, recovering black-screen GPU driver collisions on MUX-switch laptops, and running defensive host security audits.

Designed for **Windows PowerShell 5.1+** and **PowerShell 7+** — no third-party modules, no telemetry, no blind "debloater" registry hacks, and **read-only / dry-run by default**.

---

## Skills & Tools

| Skill | Purpose | Included PowerShell Tool(s) | Default Mode |
| :--- | :--- | :--- | :--- |
| **`windows-doctor`** | Full-system triage (OS/uptime, CPU, power/battery wear, RAM/paging, SSD health, true `PerfProc` CPU/IO hogs, GPU temps, 7-day events) + single-prompt UAC elevation bridge | `scripts/Invoke-SystemTriage.ps1`<br>`scripts/Invoke-AdminTasks.ps1` | Read-only<br>Dry-run (`-Execute` -> 1 UAC prompt) |
| **`windows-cleanup`** | Fast `robocopy` storage analyzer and 3-tier cache cleaner (dev, shader, browser, old IDE versions) | `scripts/Measure-DiskFootprint.ps1`<br>`scripts/Clear-SafeCaches.ps1` | Read-only<br>Dry-run (`-Execute` to delete) |
| **`windows-tune`** | Startup audit (joins `StartupApproved` flags + detects orphans), reversible toggling, and 5-pillar tuning check (power, refresh rate, gaming, WSL2 RAM cap, browsers) | `scripts/Get-StartupAudit.ps1`<br>`scripts/Set-StartupItem.ps1`<br>`scripts/Invoke-SystemTuneCheck.ps1` | Read-only<br>Dry-run (`-Execute` to apply)<br>Read-only |
| **`windows-gpu-recovery`** | Black-screen & driver-collision diagnostics across `Win32_VideoController`, phantom MUX devices, `pnputil`, `setupapi.dev.log`, TDR `4101`, and crash dumps | `scripts/Get-DisplayDiag.ps1`<br>`references/mux-and-driver-recovery.md` | Read-only |
| **`windows-security`** | Defensive host audit: Defender status/history, Firewall/UAC/proxy, `hosts` integrity, user-path Authenticode signatures, persistence sweep, WMI consumers, and listening ports | `scripts/Invoke-HostSecurityAudit.ps1` | Read-only |

Every script accepts `-Json` for machine-readable output (`ConvertTo-Json -Depth 6`) and human-readable formatted tables by default.

---

## Safety Model

1. **Read-only by default:** Diagnostic, tuning-check, GPU-diag, startup-audit, and security-audit scripts make zero changes.
2. **Dry-run by default:** `Clear-SafeCaches.ps1` and `Set-StartupItem.ps1` preview actions until `-Execute` is explicitly passed.
3. **3-tier storage cleanup:**
   * **Tier 1 (`Tier1_SafeCache`):** Pure rebuildable caches (`npm`, `yarn`, `pnpm`, `pip`, `uv`, `NuGet`, `.gradle\caches`, `go-build`, `CrashDumps`, unlocked `Temp`, `WER`, `NVIDIA`/`AMD` shader caches, browser `Cache`/`Code Cache`/`GPUCache`). Browser logins, cookies, bookmarks, history, and extensions are always preserved.
   * **Tier 2 (`Tier2_ConfirmFirst`):** Old `AndroidStudio*` / `JetBrains\*` caches (keeps newest), browser `Service Worker\CacheStorage` & `OptGuideOnDeviceModel`, `DriveFS\*\content_cache` (blocked if running), Docker `docker_data.vhdx`, `Downloads`, `Recycle Bin`, `hiberfil.sys`, `C:\Windows.old`. `Downloads` and `docker_data.vhdx` are intentionally refused from bulk deletion.
   * **Tier 3 (`Tier3_ProtectedInfo`):** Never deleted (`protectedPaths`, `OneDrive*`, `.cache\codebase-memory-mcp`, `.ollama`, `.cache\huggingface`).
4. **No UAC bypasses (One-Click Native UAC Bridge):** Actions requiring Administrator rights (`GetDefenderExclusions`, `CleanHostsDomains`, `DisableService`, `UninstallMsi`, `RemoveDriverInf`, `RemoveAdminPaths`, `ClearWindowsTemp`) run through `Invoke-AdminTasks.ps1` using a **strict 7-task allowlist** (no arbitrary shell injection) and hard blocklists on critical OS services, inbox drivers, and system roots. It previews in dry-run mode first, triggers **one** native Windows UAC **"Yes / No"** dialog (`-Verb RunAs`) on `-Execute`, backs up `hosts` to `hosts.<timestamp>.bak`, and falls back gracefully if UAC is declined.

---

## Installation

### Option 1: Agent Skills CLI (Antigravity, Claude Code, Cursor, Codex, Gemini CLI)

```powershell
npx skills add <your-username>/windows-doctor
```

### Option 2: Antigravity Plugin or Global Skills

Clone into your global Antigravity plugin or skills directory:

```powershell
# As a single plugin bundle:
git clone https://github.com/<your-username>/windows-doctor.git "$HOME\.gemini\config\plugins\windows-doctor"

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
