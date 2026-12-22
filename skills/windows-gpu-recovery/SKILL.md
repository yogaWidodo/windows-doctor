---
name: windows-gpu-recovery
description: >-
  Diagnose Windows black screens after GPU driver updates, driver collisions
  between Windows Update and vendor updaters, TDR resets (Event ID 4101), and
  laptop MUX-switch Hybrid/Discrete recovery. Use when a user reports a black
  screen, flickering, failed Intel/NVIDIA/AMD display update, or GPU error codes.
license: MIT
---

# Windows GPU & MUX-Switch Recovery

Diagnose first using logs before assuming a GPU hardware failure.

## Step 1: Run Display Diagnostics (Read-Only)

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>\scripts\Get-DisplayDiag.ps1" -LookbackHours 24 -Json
```

Checks:
1. Active `Win32_VideoController` entries (`ErrorCode`, driver version, refresh rate).
2. All `Get-PnpDevice -Class Display` devices including `CM_PROB_PHANTOM` / disconnected GPUs (reveals BIOS MUX switch state).
3. `pnputil /enum-drivers` for **multiple competing** Intel, NVIDIA, or AMD display driver packages in DriverStore.
4. `C:\Windows\INF\setupapi.dev.log` for interrupted installs (`0xE0000223` / `Plug and Play service is not available`).
5. System/Application Event Logs for Windows Update display failures (`0x8024200B`), TDR resets (`4101`), GPU control-panel crashes (`1000`), and recent `Minidump` / `LiveKernelReports`.

## Decision Tree

* **`0xE0000223` in `setupapi.dev.log` + `WindowsUpdateClient` ID `20`:** Software collision + mid-install shutdown (not hardware failure). Follow [mux-and-driver-recovery.md](./references/mux-and-driver-recovery.md).
* **Duplicate `oemXX.inf` packages for the same vendor:** Remove conflicting packages cleanly before reinstalling the OEM-validated driver. Prefer `windows-doctor`'s `scripts\Invoke-AdminTasks.ps1` with a `RemoveDriverInf` task (preview DryRun, then `-Execute` for one native Windows UAC prompt; only `oem<N>.inf` names are permitted), or provide `pnputil /delete-driver oemXX.inf /uninstall /force` as fallback if UAC is declined.
* **No crash dumps, `ErrorCode = 0` on Discrete GPU, iGPU shows `Disconnected`:** Normal Discrete-only MUX mode; safe to run on AC while preparing a clean OEM iGPU reinstall.
* **Repeated `Display` Event ID `4101`, `nvlddmkm`/`igfx`/`amdkmdag` crashes, or `Minidump` files:** Perform a clean driver reinstall via Safe Mode + DDU, or suspect unstable clocks/thermals/hardware if crashes persist.

## Key Rule for MUX-Switch Laptops

Never let a generic GPU auto-updater (e.g., Intel Driver & Support Assistant) race against Windows Update on a MUX-switch gaming laptop. Prefer the laptop manufacturer's validated OEM iGPU package, keep the newer working dGPU driver unless it is causing faults, and never recommend flashing VBIOS unless troubleshooting a confirmed firmware defect.
