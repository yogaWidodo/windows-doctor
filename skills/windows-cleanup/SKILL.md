---
name: windows-cleanup
description: >-
  Clean Windows C: drive and free up disk space safely with a fast robocopy
  scanner, 3-tier safety model, and dry-run defaults. Clear npm, pip, uv, yarn,
  pnpm, Gradle, NuGet, Go, shader (NVIDIA/AMD DXCache), Chrome/Edge/Brave, temp,
  CrashDumps, and old IDE caches; review Downloads, DriveFS, and Docker WSL2 disks.
license: MIT
---

# Windows Cleanup

Always measure first, classify by safety tier, preview a **dry run**, and confirm with the user before touching anything in Tier 2 or Tier 3.

## Step 1: Fast Footprint Scan (Read-Only)

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>\scripts\Measure-DiskFootprint.ps1" -Json
```

Uses `robocopy /L /S /XJ /BYTES` instead of recursive `Get-ChildItem`, so it finishes quickly without saturating a busy SSD.

### The 3-Tier Safety Model

* **Tier 1 (`Tier1_SafeCache`):** Zero data-loss downloadable/rebuildable caches (`npm`, `yarn`, `pnpm`, `pip`, `uv`, `NuGet`, `.gradle\caches`, `go-build`, `CrashDumps`, unlocked `User Temp`, `WER`, `NVIDIA`/`AMD` shader caches, browser `Cache`/`Code Cache`/`GPUCache`/`component_crx_cache`). Preserves browser logins, cookies, bookmarks, history, and extensions.
* **Tier 2 (`Tier2_ConfirmFirst`):** Ask before cleaning — old `AndroidStudio*` / `JetBrains\*` versions (keeps newest), browser `Service Worker\CacheStorage` & `OptGuideOnDeviceModel`, `DriveFS\*\content_cache` (check no unsynced offline edits), Docker WSL2 `docker_data.vhdx`, `Downloads`, `Recycle Bin`, `hiberfil.sys`, `C:\Windows.old`.
* **Tier 3 (`Tier3_ProtectedInfo`):** Informational only — never deleted. Includes `protectedPaths` from `%USERPROFILE%\.windows-doctor.json`, `OneDrive*` (suggest right-click -> **Free up space** Files On-Demand), and local AI/MCP indexes (`.cache\codebase-memory-mcp`, `.ollama`, `.cache\huggingface`).

## Step 2: Dry-Run Preview

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>\scripts\Clear-SafeCaches.ps1"
```

Defaults to **DryRun** (`DryRun: true`). Pass specific targets as needed (e.g., `-Targets Tier1,old-android-studio,chrome-optguide,chrome-sw-cache,drivefs-cache`).

## Step 3: Execute Safe Cleanup

Only after confirming the targets with the user, add `-Execute`:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>\scripts\Clear-SafeCaches.ps1" -Targets Tier1 -Execute
```

* `downloads` and `docker-vhdx` are intentionally refused from bulk deletion.
* For **Docker**, prefer checking `docker system df` and pruning unused images/build cache (`docker system prune -af`) unless the user explicitly confirms wiping all containers, images, and volumes (`wsl --shutdown` then delete `docker_data.vhdx`).
* For **`Downloads`**, present the `DownloadsPreview` top 15 items and only delete what the user explicitly approves.
* Locked files are skipped cleanly without aborting the run.
* For Admin-only cleanup (`C:\Windows\Temp` or leftover uninstalled vendor folders under `ProgramData`, `Program Files`, or `Program Files (x86)`), batch `ClearWindowsTemp` / `RemoveAdminPaths` via `windows-doctor`'s `scripts\Invoke-AdminTasks.ps1` (DryRun preview first, then `-Execute` for a single native Windows UAC prompt).
* Aim for at least **15-20% free space** on NVMe SSDs to prevent write slowdown and `Volsnap Event ID 36` errors.
