# Epomaker RT100 live dashboard

A Windows telemetry feed and a custom application for the original detachable RT100 mini screen. The panel draws the keyboard battery percentage, CPU usage and package temperature, NVIDIA GPU usage and temperature, and RAM usage. The layout is rendered on the display and the PC sends small numeric updates.

## Dashboard screenshots

| On battery | Charging | Fully charged |
|:---:|:---:|:---:|
| ![RT100 dashboard showing 67% battery](docs/screenshots/battery.png) | ![RT100 dashboard showing a yellow lightning bolt and CHARGING](docs/screenshots/charging.png) | ![RT100 dashboard showing 100% battery](docs/screenshots/full.png) |

Captured at 240 × 240 pixels in the V104 firmware emulator with the same sample PC readings in all three states.

## Compatibility

Tested on wired RT100 device ID **1379** with keyboard firmware **V108** and display firmware **V104**. The display accepted the update and verified the transfer. Typing was tested while readings updated. Firmware installation can make the detachable screen unusable. The updater is specific to the tested keyboard and display versions and uses the display-controller update route through the normal USB application.

## Windows telemetry

Plug in the paired 2.4 GHz receiver and set the keyboard switch to ON in 2.4 GHz mode. The USB charging cable is optional. The feed checks the receiver link and keyboard ID before sending metrics. The tested receiver has USB ID `3151:4011`.

The feed checks the keyboard's power state about every 10 seconds and when the receiver percentage changes. The charging indicator requires the matching display and Windows updates in this revision.

| Keyboard status | Battery row |
|---|---|
| On battery (0) | Percentage reported directly by the keyboard |
| External power (1) | BAT ⚡ CHARGING |
| Full (2) | BAT 100% |
| Unknown | BAT -- with a retry after three seconds |

The keyboard can report 100% across a range of sensor readings. If all PC fields show dashes while BAT stays visible, the screen has stopped receiving fresh metrics. BAT can retain its previous value.

On the paired receiver, the Windows feed reads the V104 panel revision about every three seconds between regular updates. This read uses a separate path that releases a stuck pending clock report in the V108 emulator. The log shows successful V104 replies and total attempts for each session. A reply confirms the panel link, but Windows cannot see the pixels. No firmware update is needed to add these checks to an existing V104 dashboard.

The feed falls back to wired USB with the switch OFF. Wired V108 forces the external power flag and can retain the previous battery percentage, so CHARGING may stay visible even when the battery is full. The full indication has been tested in emulation. Firmware installation always requires wired mode.

The feed samples GPU and RAM approximately every 500 ms over the receiver and 100 ms over USB using NVML when available. CPU usage spans two sampling intervals of about half a second each, and CPU package temperature uses the last two samples. Wireless screen updates are limited to one per second to reduce stalls. A battery update takes one of those slots. If BAT shows dashes after a powered restart, unplug only the charging cable until a percentage appears, then reconnect it.

- Use Windows PowerShell and the NVIDIA driver with `nvidia-smi` on PATH.
- For CPU package temperature, install [PawnIO](https://pawnio.eu/) and put the files from the Windows [LibreHardwareMonitor release](https://github.com/LibreHardwareMonitor/LibreHardwareMonitor/releases) in `work/LibreHardwareMonitor`. The process needs administrator access to the sensor. An unavailable CPU sensor appears as dashes.
- Once the display firmware is installed, double-click `windows/Start RT100 Dashboard.cmd` to start the live feed. Use `windows/Stop RT100 Dashboard.cmd` to stop it.
- To start at sign-in, run `windows/Install RT100 Startup.ps1` from administrator Windows PowerShell. It registers **RT100 Dashboard** for the current Windows user. Use Task Scheduler to disable the trigger.

## Reproduce the display firmware

1. Extract the stock display and keyboard binaries from [RongYuan's 1379 V108/V104 package](https://api2.rongyuan.tech:3816/download/fw_upgrade_file/1379_v108_oledv104). The Python scripts verify the stock hashes. Use Zig 0.15.2 and Python with Unicorn 2.1.4.
2. From the `firmware` directory, build and test with the commands below. Replace `DISPLAY.bin` and `KEYBOARD.bin` with the extracted file paths.

```powershell
zig cc -std=c11 -Wall -Wextra -Werror dashboard.c simulator.c -o simulator.exe
.\simulator.exe preview.bmp
zig cc -target thumb-freestanding-eabi -mcpu=cortex_m0 -ffreestanding -Os -c dashboard.c -o dashboard.o
zig cc -target thumb-freestanding-eabi -mcpu=cortex_m0 -ffreestanding -Os -c v104/adapter.c -o adapter.o
zig cc -target thumb-freestanding-eabi -mcpu=cortex_m0 -ffreestanding -Os -c v104/patch_runtime.c -o runtime.o
zig cc -target thumb-freestanding-eabi -mcpu=cortex_m0 -c v104/division.S -o division.o
zig cc -target thumb-freestanding-eabi -mcpu=cortex_m0 -c v104/clock_hook.S -o clock_hook.o
zig ld.lld -T v104/patch.ld --no-undefined dashboard.o adapter.o runtime.o division.o clock_hook.o -o candidate.elf
python v104/test_candidate.py DISPLAY.bin KEYBOARD.bin candidate.elf preview.bmp
python v104/test_radio_recovery.py KEYBOARD.bin DISPLAY.bin
python v104/build_candidate.py DISPLAY.bin candidate.elf patched-display.bin
```

3. Close the Epomaker utility and stop the live feed. In Windows PowerShell, run `windows/RT100-ApplyV104.ps1` from the repository root to check the device ID and keyboard revision. Confirm the attached display is V104 in the vendor software before installing. Close that software again before transferring.
4. With the verified device attached, run `windows/RT100-ApplyV104.ps1 -Apply -ImagePath firmware/patched-display.bin` from the repository root. The updater checks the candidate's exact SHA-256 and the connected keyboard ID and V108 revision.

The firmware generator preserves the stock display bootloader. The project requires the vendor files as local build inputs. The host framing is based on the [Sharkfin ROYUAN protocol notes](https://github.com/dniminenn/sharkfin/blob/master/docs/PROTOCOL.md).
