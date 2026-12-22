---
name: windows-battery
description: >-
  Diagnose fast laptop battery drain, overheating during sleep or Modern Standby
  (S0), dGPU wake locks, high discharge wattage, battery wear %, cycle count,
  and background power hogs on Windows 10/11. Generates a personalized Rx plan
  based on live telemetry rather than generic power tips.
license: MIT
---

# Windows Battery & Power Doctor

Observe real power draw and sleep behavior first, then prescribe fixes tied directly to what is draining *this* PC.

## Step 1: Run Live Battery & Power Diagnostics (Read-Only)

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>\scripts\Get-BatteryDiag.ps1" -SampleSeconds 5 -Json
```

Collects:
1. **Battery Health:** Designed vs full-charge capacity (mWh), wear %, cycle count, remaining %.
2. **Live Power Telemetry:** AC vs DC state, live discharge wattage (W), voltage, estimated runtime.
3. **dGPU & MUX Drain:** Checks `nvidia-smi` wattage/compute processes and flags Discrete-only MUX mode when the iGPU is disconnected.
4. **Display & Power Scheme:** Flags `>= 120 Hz` refresh rate on battery, active power scheme, and Modern Standby (`S0`) vs `S3`.
5. **Sampled Energy Hogs:** Measures real CPU% delta across logical cores over `$SampleSeconds`.
6. **Sleep & Wake History:** Counts 7-day Modern Standby transitions (`Kernel-Power` ID `506`/`507`), last wake source, and active `powercfg /requests` wake locks (when elevated).

## Step 2: Check Active Wake Locks (Optional 1-Click UAC)

If the laptop drains or gets warm while asleep, run `windows-doctor`'s `scripts\Invoke-AdminTasks.ps1` with:

```json
[{ "Type": "GetPowerRequests" }]
```

Preview dry-run first, then pass `-Execute` for one native Windows UAC prompt to inspect `powercfg /requests` directly.

## Step 3: Apply Personalized `Rx` Prescriptions

Only recommend the items present in `Prescriptions` from `Get-BatteryDiag.ps1` (do not give generic boilerplate):
* **Discrete-only MUX on battery:** Switch BIOS/OEM utility back to Hybrid/Dynamic/Optimus mode.
* **dGPU awake on battery:** Assign offending apps to **Power saving** in `Settings -> System -> Display -> Graphics`.
* **High refresh rate unplugged:** Drop to `60 Hz` or Dynamic Refresh Rate on battery.
* **Modern Standby drain in bag:** Prefer **Hibernate** over Sleep for travel.
* **High battery wear (`>= 25%`):** Enable OEM charge limit (`60-80%`) when mostly plugged in.

For a full visual HTML chart combining battery draw, CPU/disk/RAM observation, and `Rx` cards, run `windows-doctor`'s `scripts\New-HealthReportHtml.ps1 -Symptom "Battery draining quickly" -Open`.
