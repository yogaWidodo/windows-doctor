# MUX-Switch Laptops & GPU Driver Recovery Runbook

## Why Hybrid/Optimus Laptops Black-Screen After a GPU Update

On laptops with dual GPUs (integrated Intel/AMD iGPU + discrete NVIDIA/AMD dGPU) and a **MUX switch**, the built-in display is normally wired through the **iGPU** in Hybrid/Dynamic mode.

Most post-update black screens are **software/driver failures**, not dead hardware. The two most common triggers are:

1. **Driver collision:** A generic updater (e.g., Intel Driver & Support Assistant or AMD Software) tries to install a newer generic iGPU driver while **Windows Update** simultaneously pushes an older OEM driver (`WindowsUpdateClient` Event ID `20`, error `0x8024200B`).
2. **Mid-install interruption:** Restarting or shutting down while PnP is replacing the display driver leaves the iGPU half-installed (`setupapi.dev.log` error **`0xE0000223`**: *"Plug and Play service is not available"*).

---

## Safe Recovery Procedure (Without Losing Data)

### Step 1: Regain Display Output via BIOS MUX Switch
Boot into BIOS/UEFI (common keys: `F2`, `Del`, `F10`, `Esc` depending on vendor) and switch Graphics Mode from **Hybrid / Dynamic / Switchable / MSHybrid / Optimus** to **Discrete / dGPU Only**.

Vendor locations:
* **Lenovo Legion / LOQ:** Configuration -> Graphic Device -> `Discrete Graphic` (or in Lenovo Vantage if accessible)
* **ASUS ROG / TUF:** Advanced / Armoury Crate GPU Mode -> `Ultimate` / `dGPU`
* **HP Omen / Victus:** Configuration -> Graphics Switcher -> `Discrete`
* **MSI:** Advanced -> GPU Switch -> `Discrete Graphics Mode`
* **Acer Predator / Nitro:** Main/Advanced -> Display Mode -> `Discrete GPU only`
* **Dell / Alienware:** Display -> Enable Hybrid Graphics -> `Off`

Once booted, run `Get-DisplayDiag.ps1` to confirm the discrete GPU works cleanly (`ErrorCode = 0`) and identify the conflicting `oemXX.inf` display packages.

### Step 2: Download the OEM-Validated iGPU Driver First
While still in Discrete mode, download **one** validated iGPU driver directly from your laptop manufacturer's official support page (exact model / machine type) — **not** a generic updater.

### Step 3: Remove Conflicting DriverStore Packages (Admin PowerShell)
Replace `oemXX.inf` with the conflicting iGPU packages reported by `Get-DisplayDiag.ps1`:

```powershell
pnputil /delete-driver oemXX.inf /uninstall /force
```

After removal, Windows falls back safely to the built-in **Microsoft Basic Display Adapter** when the iGPU is re-enabled.

### Step 4: Restore Hybrid Mode & Install Cleanly
1. Restart into BIOS and switch Graphics Mode back to **Hybrid / Dynamic / Switchable**.
2. Boot into Windows (screen will work via Basic Display Adapter at basic resolution).
3. Run the **OEM-validated iGPU installer** you downloaded in Step 2.
4. Wait until the installer says **100% complete** before restarting. Do not run Windows Update at the same time.

### Step 5: Prevent Repeat Collisions
* Avoid running **both** a generic GPU auto-updater (e.g., Intel Driver & Support Assistant) and Windows Update / OEM Vantage tools for the iGPU on MUX-switch laptops.
* Verify recovery with `Get-DisplayDiag.ps1`: confirm both GPUs report `Status: OK`, `ErrorCode: 0`, and only **one** `iigd_dch.inf` (or equivalent vendor INF) exists in DriverStore for that vendor.

## When to Use Safe Mode + DDU
Use **Display Driver Uninstaller (DDU)** in Windows Safe Mode (disconnected from the internet) only if:
* `pnputil /delete-driver` fails to remove a stubborn package, or
* You still experience `Display` TDR resets (Event ID `4101`), flickering, or black screens after installing the OEM-validated driver.
