# Unbricking the ITE IT5702 RGB controller on a Gigabyte Z790 AORUS XTREME — in software, from Windows

*Türkçe: [README.tr.md](README.tr.md)*

The motherboard's RGB controller (ITE IT5702, USB `048D:5702`) disappeared after Gigabyte's "IT5701/IT5702 firmware
update" was interrupted. RGB Fusion / GCC no longer saw the board, the USB device was gone, and cutting power did
not bring it back. This repository contains what was found, the scripts that rewrote the firmware over the board's
own I2C bus without any hardware programmer, and a step-by-step guide to repeat it.

> **Read this first**
>
> - This worked **once, on one board**: Z790 AORUS XTREME (rev. 1.0, not the "X"), BIOS F15a, image
>   `5702_V1.10.2_700S_XTREME_MCU1.bin`. Everything else is untested.
> - A wrong erase address can destroy the chip's boot block. After that only a hardware programmer helps. The
>   scripts have several guards against this, but there is no guarantee. See [Risks](#risks).
> - Talking to this chip from Windows crashed the test system once (graphics card dropped off the bus, blue screen
>   `0x116`). The procedure below was built around that.
> - Not affiliated with Gigabyte or ITE. No warranty of any kind. If your board is under warranty, contacting
>   Gigabyte support is the safe option.

## Is this your problem?

All of these were true on the affected board:

1. Gigabyte's IT5701/IT5702 RGB firmware update (`mb_utility_GBTIT5701-5702Update`) did not finish (here it
   stopped at about 47 %; why it stopped is not known).
2. Afterwards the motherboard RGB could no longer be controlled.
3. No USB device with `VID_048D&PID_5702` is present any more:

   ```powershell
   Get-PnpDevice -PresentOnly | Where-Object InstanceId -match 'VID_048D&PID_5702'
   ```

   returns nothing.
4. A full power cut (PSU switched off or unplugged) changed nothing.
5. `diagnostics\probe-checksum.ps1` (read-only, see step 3 of the guide) answers **`EE`**.

If point 5 says `00`, or nothing answers at all after a full power cut, your situation is different and this tool
is not what you need.

## What was actually wrong

The chip has a small boot block that the updater never rewrites. At every power-up the boot block checks the
checksum of the main firmware. If it does not add up, the chip stays in "upgrade mode": it does not show up on USB,
but it answers on the board's internal I2C bus at address `0x5B`.

A dump of the flash showed exactly how the update had died:

| Flash range | Content found |
|---|---|
| `0x2000–0xF7FF` | the new firmware (V1.10.2), intact |
| sector `0xF800` | first 612 bytes written, the rest blank — the updater had sent 3 of the 5 data chunks of this sector |
| `0xFC00` and up | leftovers of the previous, longer firmware |

So the firmware was half new, half old, the checksum was wrong, and the boot block refused to start it. The fix
is to finish the write: rewrite the sectors from `0xF800` up, erase the ones that must be blank, and let the chip
re-check its checksum. Protocol details are in [docs/protocol.md](docs/protocol.md).

## Why a boot-time service

The straightforward approach — talk to the chip from a normally running Windows — failed repeatedly:

- A read in SPI "follow mode" from the running desktop: the chip stopped answering after two successful reads, the
  graphics card dropped off the PCIe bus in the same second, and Windows crashed with `VIDEO_TDR_FAILURE (0x116)`.
- A gentler read with the monitoring software stopped: no crash, but the chip went silent again after about 10
  seconds of traffic, and there was again a corrected PCIe error on the graphics slot.
- Once silent, the chip stayed silent across reboots. Only a **full power cut** brought it back.

The run that worked did three things differently, and it is not known which of them mattered:

1. It ran **during boot**, from a temporary Windows service, about 15 seconds into the Windows start-up.
2. It **stopped every RGB / sensor / monitoring service and process** it found before touching the bus.
3. The **discrete graphics card was disabled** in Device Manager for that one boot, so a hiccup on the PCIe slot
   could not turn into a display driver crash.

Result of that run: 10 sectors written and verified, 54 sectors erased, 1593 I2C transactions in 7.5 seconds, the
chip reported checksum `00`, was reset, and both `048D:5702` USB devices reappeared. One byte failed verification
once (in the same second as another corrected PCIe error); the sector was rewritten and verified. The log of that
run is in [docs/example-logs](docs/example-logs/2026-12-05-successful-run.md).

## Tested configuration

| | |
|---|---|
| Board | Gigabyte Z790 AORUS XTREME (rev. 1.0), BIOS F15a |
| Controller | ITE IT5702, USB `048D:5702`, upgrade mode at I2C bus `I2C1`, address `0x5B` |
| Image | `5702_V1.10.2_700S_XTREME_MCU1.bin`, 129,024 bytes, SHA-256 `A5843456870C4C4142DEBE87952FDC4E2EF6D46ABE36E65ED9D2B103C8D7FC5F` |
| Graphics | NVIDIA card in the x16 slot, Intel iGPU enabled |
| OS | Windows 11 Pro, Windows PowerShell 5.1 |

## Guide

### 0. Requirements

- Windows 10/11 x64 with **Windows PowerShell 5.1** (`powershell.exe`; the scripts do not work in PowerShell 7).
- An administrator account.
- The Intel Serial IO I2C driver installed (in Device Manager: "Intel(R) Serial IO I2C Host Controller"). The
  vendor updater needs it too, so it is normally there.
- This repository on a local disk, in a folder the SYSTEM account can write to (not a network or cloud-synced
  folder): the boot service writes its logs next to the scripts.
- A stable system. If your PC crashes on its own, fix that first; an interrupted write is what caused this problem.

### 1. Get the official firmware image

The firmware is Gigabyte's and is **not** included here. Download the IT5701/IT5702 update utility from the
*Support → Utility* section of your board's page on gigabyte.com (at the time of writing:
`mb_utility_GBTIT5701-5702Update_v1.0.1.4.zip`) and extract it. **Do not run it.**

The package contains one `.bin` per board family. For the Z790 AORUS XTREME (rev. 1.0) it is
`5702_V1.10.2_700S_XTREME_MCU1.bin`. Check it:

```powershell
Get-FileHash .\5702_V1.10.2_700S_XTREME_MCU1.bin -Algorithm SHA256
```

Expected: `A5843456870C4C4142DEBE87952FDC4E2EF6D46ABE36E65ED9D2B103C8D7FC5F`.

For any other board you are on your own in choosing the image. Two things help: `install.ps1` prints the product
string and firmware code of the image you give it, and `flash.ps1` refuses to write unless the header still present
in your chip matches the image. An image other than the tested one is only accepted with `-AllowUntestedImage`.

### 2. Full power cut

Shut down, switch the PSU off (or unplug it) and wait until every standby LED on the board is dark. Then boot
normally. The chip only answers reliably after this.

### 3. Diagnose (read-only)

Close GCC / RGB Fusion and any other RGB or monitoring tool, then, in a normal (non-admin) PowerShell:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\diagnostics\probe-checksum.ps1
```

It sends one byte (`FA`) and reads one byte back.

| Result | Meaning |
|---|---|
| `checksum BAD (EE)` | Same state as described here. Continue. |
| `checksum GOOD (00)` | The firmware is intact; the chip is in upgrade mode for another reason. Not covered here. |
| `nothing answers` | Chip is silent (repeat the full power cut), or it is running normally (then the USB device exists), or your board uses a different bus/address. |
| `bus I2C1 not found` | The bus is not exposed on your system. The script lists the buses it does see. |

After this step, do another full power cut before continuing.

### 4. Arm the boot-time flasher

In an **elevated** PowerShell:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\boot-flasher\install.ps1 -Mode write -ImagePath "C:\path\to\5702_V1.10.2_700S_XTREME_MCU1.bin" -DisableGpu
```

What happens:

- The image is checked (size, internal checksum, SHA-256).
- A small service executable is compiled from `service.cs` with the C# compiler that ships with Windows.
- The files are copied to `C:\Program Files\It5702Recovery` and the service `It5702Recovery` is created (automatic
  start, LocalSystem).
- With `-DisableGpu`, the NVIDIA/AMD card is disabled in Device Manager. The screen goes black for a moment and
  returns in low resolution; a window asks you to press **Yes**. If you do not answer within 60 seconds (because you
  cannot see anything), the card is re-enabled and nothing is armed.

Nothing has been written to the chip at this point.

Optional rehearsal before arming: `install.ps1 -Mode probe -ImagePath … -StartNow` runs only the checksum query
through the service, as SYSTEM, and writes the result to `flash_log.txt`. It verifies that the service path works
on your system.

### 5. Full shutdown, full power cut, boot

```powershell
shutdown /s /t 0
```

Use this command rather than the Start menu: with Fast Startup enabled the Start menu does not perform a real
shutdown. Then switch the PSU off, wait for the standby LEDs to go dark, switch it on and boot. Log in as usual.
The desktop is in low resolution for about a minute, then the graphics card is re-enabled automatically.

### 6. Read the result

`boot-flasher\flash_log.txt` and `boot-flasher\service_log.txt`. The last lines of `service_log.txt` give the exit
code:

| Code | Meaning | What to do |
|---|---|---|
| 0 | Done. Chip reported checksum `00` and was reset. | Go to step 7. |
| 2 | Chip did not answer. Nothing was written. | Full power cut and boot again. The service retries by itself, up to 3 boots in total. |
| 3 | Chip went silent midway. Progress is saved. | Full power cut and boot again; it continues with the remaining sectors. |
| 4 | Safety stop: a bus error was seen before the risky sectors. | Full power cut and boot again. |
| 1 | Other error. | Read `flash_log.txt`. Nothing is retried blindly. |

After 3 attempts, or after success, the service disables itself. To get three new attempts, run the install
command from step 4 again.

If the graphics card is still disabled (it is left disabled on purpose while retries are pending), run
`boot-flasher\enable-gpu.cmd`.

### 7. Verify

```powershell
Get-PnpDevice -PresentOnly | Where-Object InstanceId -match 'VID_048D&PID_5702'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\diagnostics\query-rgb-usb.ps1
```

The first command should list the USB devices again. The second asks each controller for its product string over
USB; on the tested board both answered `IT5702-Z490XE   V1.10.2.0`. Then open GCC / RGB Fusion and look at the
board. (`query-rgb-usb.ps1 -ColorTest` cycles all zones through red, green and blue without the vendor software;
it was written but never needed, so it is untested.)

Reboot once more: helper processes that the flasher had to kill, rather than stop as services, only come back with
a reboot.

### 8. Clean up

In an elevated PowerShell:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\boot-flasher\uninstall.ps1
```

This removes the service and `C:\Program Files\It5702Recovery`. Do **not** run the vendor's firmware update again
afterwards unless you have a reason to.

## Risks

- **Boot block.** The chip's erase command has no address check in the boot block code. An erase that lands in
  `0x0000–0x1FFF` removes the upgrade code and makes the chip unrecoverable in software. Guards in `flash.ps1`:
  every erase/program address is validated immediately before it is sent; only `0x2000–0x1F7FF` is ever addressed;
  the sectors whose address differs from a boot block address by a single bit (`0x10000–0x11FFF`) are not written
  in a session in which any bus error occurred. In all simulated failure scenarios the boot block stayed
  untouched. On real hardware this was exercised once.
- **System crash.** See above. Disable the discrete GPU for the flash (`-DisableGpu`) and save your work first.
- **Killed software.** At boot the flasher stops a long list of RGB, sensor, overlay and update services (see the
  two pattern lists at the top of `flash.ps1`) and restarts the services afterwards. Review the lists; remove
  anything you need running during boot.
- **Wrong image.** Writing another board's image is prevented only by the header comparison and by your own care.
- **A possible side effect.** About 10 minutes after the graphics card had been re-enabled, the test system
  crashed with `DRIVER_POWER_STATE_FAILURE (0x9F)`; the dump blamed the Intel iGPU driver, not the RGB controller.
  The same crash happened again later on an ordinary boot, so it is probably unrelated — but it is mentioned here
  because it cannot be ruled out.

## If something goes wrong

| Situation | What to do |
|---|---|
| Black screen after the install step | Wait 60 seconds; the card is re-enabled automatically. |
| Graphics card still disabled after boot | `boot-flasher\enable-gpu.cmd`, or enable it in Device Manager. |
| Chip no longer answers | Full power cut. A warm reboot is not enough. |
| You want to abort | `uninstall.ps1`. Nothing happens to the chip unless the service runs in write mode at boot. |
| Service keeps running at every boot | It cannot: it disables itself after success or after the third attempt. |

## How the tool works

- `boot-flasher/service.cs` — a minimal Windows service. While it stays in the *start pending* state, the service
  manager does not move on, which gives the flasher a quiet window early in the boot. It starts `flash.ps1`, then
  reports *running*, runs the post-boot step and stops itself.
- `boot-flasher/flash.ps1` — the flasher. Opens `I2C1` / `0x5B` through `Windows.Devices.I2c`, asks the chip for
  its checksum status, compares the header in the chip with the image, writes and verifies sector by sector, saves
  progress after every sector, asks for the checksum again and resets the chip only if it reports `00`. Because the
  service manager is locked while it runs, it uses no WMI/CIM and starts no services during that phase. It also
  contains a simulated chip (`-Simulate`).
- `boot-flasher/install.ps1`, `uninstall.ps1`, `enable-gpu.*` — installation, removal, manual GPU re-enable.
- `diagnostics/probe-checksum.ps1` — the read-only checksum query.
- `diagnostics/query-rgb-usb.ps1` — asks the revived controller for its version over USB HID.
- `tests/run-simulation.ps1` — runs the flasher against the simulated chip in 7 scenarios (clean run, chip going
  silent, read noise, extra corruption, early and late bus errors, chip silent from the start) and checks that the
  result equals the image and that the boot block is unchanged.

  ```powershell
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\run-simulation.ps1 -ImagePath "C:\path\to\image.bin"
  ```

## What is and is not verified

- The recovery itself was performed once, with the original version of these scripts, whose messages and file
  names were in Turkish. The versions published here were renamed and translated to English and made
  board-independent in two places (the image path is a parameter; the tested image is no longer hard-wired).
- After that change: all 7 simulation scenarios pass, the service compiles, and install → uninstall was run on the
  test system in probe mode. The translated scripts have **not** flashed a real chip, because the only bricked chip
  available had already been fixed.
- Boards other than the Z790 AORUS XTREME, IT5701 chips, other bus names and other images are untested.
- It is unknown why exactly the chip went silent in earlier attempts and how the I2C traffic disturbs the PCIe
  slot.

## Alternatives

If the software route is closed (for example because the boot block is gone), ITE controllers can be programmed
through their hardware debug interface. Two open-source RP2040-based programmers exist:
[raczzoli/spark](https://github.com/raczzoli/spark) and
[JohnDoe150489/I2C-Pico-USB-ITE-EC-prog](https://github.com/JohnDoe150489/I2C-Pico-USB-ITE-EC-prog). Neither was
tried here, and the pinout of this board was not found.

## Credits and license

The diagnosis and the scripts were developed on the affected machine in a session with Claude Code, Anthropic's
coding agent, with the board's owner approving each step that touched hardware.

Scripts and documentation: [MIT License](LICENSE). The firmware images and the vendor updater belong to their
owners and are not part of this repository.
