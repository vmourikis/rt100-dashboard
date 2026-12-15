# Epomaker RT100 live dashboard

Turn the original RT100 mini screen into a Windows system monitor. See **CPU and NVIDIA GPU usage and temperatures**, **RAM usage**, and **keyboard battery status** at a glance. The screen draws the dashboard locally, so Windows only sends small updates.

## Dashboard screenshots

| On battery | Charging | Fully charged |
|:---:|:---:|:---:|
| ![RT100 dashboard showing 67% battery](docs/screenshots/battery.png) | ![RT100 dashboard showing a yellow lightning bolt and CHARGING](docs/screenshots/charging.png) | ![RT100 dashboard showing 100% battery](docs/screenshots/full.png) |

Captured at 240 × 240 pixels in the V104 firmware emulator using sample readings. The charging example shows the GPU warning at 84�C.

**RAM** shows used and total memory, for example `15.4/32GB`. Windows reports binary gigabytes (GiB). The dashboard rounds usable capacity to the nearest whole GiB and supports totals from 1 to 335 GiB. Three-digit capacities use smaller type to fit the row.

**Temperature colors** turn red above 80�C for the GPU and above 85�C for the CPU. These are adjustable visual reminders. Check your model's specifications for its actual limits. To customize them, edit the defaults for `$GpuRedAbove` and `$CpuRedAbove` at the top of `windows/RT100-Dashboard.ps1` and restart the feed.

## Start here

| What's on your screen? | Where to start |
|---|---|
| Original Epomaker clock or GIF | Follow [steps 1–4](#1-check-compatibility). The first installation includes a display firmware update. |
| This dashboard already shows GB immediately after the total | On a new PC, [set up Windows](#2-set-up-windows), then [start the dashboard](#4-start-the-dashboard). Skip the firmware update. |
| Upgrading from RAM percentages or GB under RAM | Install the matching [display update](#3-install-the-display-firmware) before starting the new Windows feed. |
| Dashboard works, but you want it to start automatically | Go straight to [Start at sign-in](#start-at-sign-in). |
| Dashes, missing readings, or a frozen screen | See [Troubleshooting](#troubleshooting). |

## 1. Check compatibility

This project was tested with **RT100 device ID 1379**, **V108 keyboard firmware**, and the **V104 detachable screen**. The model name alone is insufficient to identify this combination.

> [!WARNING]
> The first install replaces the software on the detachable display. A failed transfer can leave the display unusable. The updater targets the display and preserves its bootloader. It does not update the main keyboard firmware. Stop if your hardware or firmware versions differ.

- Use a Windows PC with **Windows PowerShell**, administrator access, and a USB data cable.
- GPU usage comes from Windows GPU Engine counters. Temperature comes from NVIDIA device 0 via NVML or nvidia-smi. CPU temperature needs additional sensor software.
- For wireless use, pair the 2.4 GHz receiver first. The tested receiver has USB ID `3151:4011`. Installation requires wired USB.

## 2. Set up Windows

1. On GitHub, choose **Code → Download ZIP**. Extract the archive and move the project to a permanent folder. Keep `windows` and `firmware` together. If you already use Git, you can clone the repository instead.
2. Open **Windows PowerShell** as administrator. Change to the folder containing this README. The examples below assume you named it `RT100` under Documents. Adjust the path if needed.

```powershell
Set-Location "$HOME\Documents\RT100"
Get-ChildItem -Name
```

3. Check that the NVIDIA driver is available by running `nvidia-smi`. You should see your GPU listed.
4. **For CPU temperature**, install the signed [PawnIO driver](https://pawnio.eu/) and extract the [LibreHardwareMonitor Windows release](https://github.com/LibreHardwareMonitor/LibreHardwareMonitor/releases) into `work\LibreHardwareMonitor`. Keep the library and its dependencies together. The check below should print `True`. If you skip this step, CPU temperature may show `--`.

```powershell
Test-Path .\work\LibreHardwareMonitor\LibreHardwareMonitorLib.dll
```

**Already using the current display firmware?** Skip to [step 4](#4-start-the-dashboard).

## 3. Install the display firmware

The repository contains source code. Build the display file locally before running the updater. The build and tests below do not access the keyboard.

### A. Check the keyboard

Attach the mini screen, connect the keyboard to the PC by USB, and set the switch to **OFF** for wired mode. Close the Epomaker utility. If the dashboard is running, double-click `windows\Stop RT100 Dashboard.cmd` and wait a few seconds.

Run this identification check from the project folder. Without `-Apply`, the script only reads device information.

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\windows\RT100-ApplyV104.ps1
```

Look for **`8F-63-05-00-00`** at the start of the identity report and **`80-08-01`** at the start of the revision report. The updater also checks the attached panel for **`AD-04-01`** before transferring any firmware.

### B. Get the build tools and vendor files

1. Install [Zig 0.15.2](https://ziglang.org/download/) and [Python 3](https://www.python.org/downloads/windows/). Make sure both commands work in PowerShell. If you open a new window, return to the project folder.
2. Download [RongYuan's RT100 1379 V108/V104 package](https://api2.rongyuan.tech:3816/download/fw_upgrade_file/1379_v108_oledv104). Save it as `vendor.zip` beside this README. It is a ZIP archive even if downloaded with a different extension.
3. Run these commands to install the emulator and extract the two stock files.

```powershell
zig version
python --version
python -m pip install unicorn==2.1.4
Expand-Archive -LiteralPath .\vendor.zip -DestinationPath .\firmware
Set-Location .\firmware
Get-Item firmwareFile.bin, firmwareOledFile.bin
```

| File | Purpose |
|---|---|
| `firmwareFile.bin` | Stock V108 keyboard software for the emulator only |
| `firmwareOledFile.bin` | Stock V104 display software used to build the dashboard |
| `patched-display.bin` | Output created in the next step. This is the only file to install. |

### C. Build and verify

Stay in the `firmware` folder. Run the commands in order and **stop if any command fails**. The first two commands create a desktop preview. The remaining commands build and test the display software.

```powershell
zig cc -std=c11 -Wall -Wextra -Werror dashboard.c simulator.c -o simulator.exe
.\simulator.exe preview.bmp
zig cc -target thumb-freestanding-eabi -mcpu=cortex_m0 -ffreestanding -Os -c dashboard.c -o dashboard.o
zig cc -target thumb-freestanding-eabi -mcpu=cortex_m0 -ffreestanding -Os -c v104/adapter.c -o adapter.o
zig cc -target thumb-freestanding-eabi -mcpu=cortex_m0 -ffreestanding -Os -c v104/patch_runtime.c -o runtime.o
zig cc -target thumb-freestanding-eabi -mcpu=cortex_m0 -ffreestanding -Os -c v104/division.S -o division.o
zig cc -target thumb-freestanding-eabi -mcpu=cortex_m0 -ffreestanding -Os -c v104/clock_hook.S -o clock_hook.o
zig ld.lld -T v104/patch.ld --no-undefined dashboard.o adapter.o runtime.o division.o clock_hook.o -o candidate.elf
python v104/test_candidate.py firmwareOledFile.bin firmwareFile.bin candidate.elf preview.bmp
python v104/test_radio_recovery.py firmwareFile.bin firmwareOledFile.bin
python v104/build_candidate.py firmwareOledFile.bin candidate.elf patched-display.bin
(Get-FileHash .\patched-display.bin -Algorithm SHA256).Hash
```

Check that the tests passed and the final hash matches this value exactly.

```text
8C917EC6426A102A9738C9580C9E66B968C8EDC2D2FDB0197FFB94DFDA424A8F
```

### D. Transfer the verified display file

> [!IMPORTANT]
> Keep the keyboard in **wired mode (OFF)**. Leave the USB cable and screen connected, keep the PC awake, and keep the Epomaker utility closed until verification finishes.

The first command returns to the project folder. The second starts the display update.

```powershell
Set-Location ..
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\windows\RT100-ApplyV104.ps1 -Apply -ImagePath .\firmware\patched-display.bin
```

Wait for both messages before continuing.

```text
The detachable display acknowledged checksum and readback.
The keyboard still responds on its normal USB interface.
```

If verification fails, keep the device connected and save the error message. Do not start the dashboard or bypass the updater's checks.

## 4. Start the dashboard

1. Choose your connection mode below.
2. Double-click **`windows\Start RT100 Dashboard.cmd`** and approve the Windows administrator prompt. The feed runs in the background.
3. Check that the CPU, GPU, and RAM rows appear and the numbers change. To stop the feed, double-click **`windows\Stop RT100 Dashboard.cmd`**.

| Connection | Keyboard switch | What to connect |
|---|---|---|
| 2.4 GHz | **ON**, select 2.4 GHz | Paired USB receiver. Leave the charging cable connected if desired. |
| Wired USB | **OFF** | USB data cable connected to the PC |

### Start at sign-in

From the project folder, run this once in **administrator Windows PowerShell**.

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File ".\windows\Install RT100 Startup.ps1"
```

The **RT100 Dashboard** task starts the feed when your account signs in and retries after a disconnect. The manual launcher in step 4 covers the current session. If you move the project, run the installer again from its new location.

To turn off automatic startup, open **Task Scheduler → Task Scheduler Library → RT100 Dashboard → Disable**. Use the stop command above to end the current session. Stopping the Windows feed leaves the custom display firmware installed.

## Automatic power saving

The dashboard refreshes every five seconds. After two minutes without keyboard or mouse activity in your Windows session, a green leaf appears in the top-right corner and readings refresh every ten seconds. Input clears the leaf, requests fresh readings and restores five-second updates. The app reads only the last input time.

The leaf travels with the sensor readings. The screen skips drawing unchanged cells and allows 24 seconds before showing stale metrics as dashes. Wireless recovery and battery checks continue in both modes. Actual power savings depend on the hardware.

## GPU usage

The dashboard sums process activity per GPU engine and shows the busiest engine, like Task Manager. It samples roughly one second before each refresh. Different refresh times can produce different numbers. On multi-GPU PCs, the busiest engine can belong to a different GPU than the NVIDIA temperature sensor.

## Battery and charging

| Display | Meaning |
|---|---|
| **BAT 67%** | On battery power, the keyboard supplies its own estimate. |
| **BAT ⚡ CHARGING** | External power is detected. The percentage can be stale during charging, so the dashboard hides it. |
| **BAT 100%** | The keyboard reports full or directly reports 100%, even on external power. |
| **BAT --** | No valid reading. The feed retries after three seconds. |

Wired V108 can keep reporting external power even when full. A cached receiver percentage alone cannot trigger the full indicator. Windows checks power every five seconds during use, every ten seconds while idle, and when the receiver's percentage changes.

## Troubleshooting

| Symptom | What to check |
|---|---|
| Original clock or GIF still visible | The Windows feed needs the matching [display firmware](#3-install-the-display-firmware). |
| No display interface found | For installation, check the USB data cable and switch **OFF**. For wireless use, check pairing and switch **ON**. Close the Epomaker utility. |
| CPU temperature shows dashes | Check PawnIO, the library path in [step 2](#2-set-up-windows), and administrator access. |
| GPU usage is missing | Check Windows GPU Engine performance counters. Missing usage displays as dashes. |
| GPU temperature is missing | Run `nvidia-smi` and check that the NVIDIA driver recognises the GPU. |
| All PC readings show dashes but BAT is visible | BAT can retain its last value. Check the log below. If you started manually, stop and start the feed again. |
| Dashboard already running | Use a single feed. Check Task Scheduler before starting another copy. |
| PowerShell blocks a downloaded script | Check that the download came from the repository you trust. After reviewing the script, open its **Properties** in File Explorer and choose **Unblock** if available. |
| Firmware hash or device version differs | Stop. Check the vendor package, tool versions, and model before continuing. |

From the project folder, read the latest dashboard messages with this command.

```powershell
Get-Content .\work\rt100-patched-live.log -Tail 12
```

<details>
<summary>How wireless recovery and refresh timing work</summary>

The wireless feed reads the V104 panel revision about every three seconds between updates. This separate request releases a blocked clock report in the V108 emulator. The log shows successful replies and total attempts for each session. A reply confirms the panel link, but Windows cannot see the pixels.

CPU usage covers the interval between samples. Active CPU temperature averages the last two readings. The log shows mode changes and sample intervals.

The firmware generator preserves the stock display bootloader. The host framing is based on the [Sharkfin ROYUAN protocol notes](https://github.com/dniminenn/sharkfin/blob/master/docs/PROTOCOL.md).

</details>
