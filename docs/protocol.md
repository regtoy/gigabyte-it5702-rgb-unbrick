# IT5702 upgrade-mode protocol notes

These notes describe what was observed on one board (Gigabyte Z790 AORUS XTREME, IT5702 "MCU1") while recovering
it. They come from three sources: watching what the vendor updater (`ITERHPGen.exe`) sends, reading the boot block
that is identical in every vendor image, and the behaviour of the real chip. Each item says which. Nothing here is
vendor documentation.

## Layout of a firmware image

All 19 images in the vendor package (`5701_*.bin`, `5702_*.bin`) are 0x1F800 bytes (129,024).

| Range | Content |
|---|---|
| `0x0000–0x1FFF` | Boot block. Byte-identical in all 19 images. Contains the upgrade code (strings `ITE5701-IC-V0.01`, `ITE-UPGRADE-V0.5`). RISC-V code. **Never rewritten by the vendor tool, never touched by this tool.** |
| `0x2000–0x1F7FF` | Main firmware. Product string at `0x2014`, the marker `$FWC` at `0x2030`, the 32-bit little-endian firmware code ("FWC") at `0x2034`. |

For the Z790 AORUS XTREME image `5702_V1.10.2_700S_XTREME_MCU1.bin`: product string `IT5702-Z490XE   V1.10.2.0`,
FWC `0x0D000201`. In that image `0x11C00–0x1F3FF` is blank (`FF`).

### Checksum rule (verified on the vendor images and on the real chip)

Sum all bytes from `0x2000` to the end of the image as a 16-bit value, counting the last two bytes as `0xFF` each,
then add the last two bytes read as one big-endian 16-bit number. The result must be `0` modulo 65536.

```
s = sum(image[0x2000 .. 0x1F7FD]) + 0xFF + 0xFF + (image[0x1F7FE] << 8 | image[0x1F7FF])
s & 0xFFFF == 0
```

## What the boot block does at power-up (from reading the boot block code)

It stays in upgrade mode instead of jumping to the main firmware (entry at `0x2400`) if either

- bit 0 of a flag register is set, or
- the checksum of the main firmware does not add up.

In upgrade mode the chip does not appear on USB. It answers on I2C at address **`0x5B`** with a software I2C slave
implemented in the boot block. That is why an interrupted firmware update leaves the controller "dead" for the
operating system while it is still fully reachable on I2C, and why cutting power does not help: the checksum is
still wrong at the next power-up.

The vendor's batch files address the running firmware at I2C `0x64` (IT5702) and `0x48` (IT5701). In the bricked
state neither of those addresses acknowledged; only `0x5B` did.

## How Windows reaches the bus

The board's ACPI tables expose the bus through the in-box Resource Hub Proxy driver (`rhproxy`), which makes it
available to user mode as `Windows.Devices.I2c` bus **`I2C1`**. No kernel driver of our own and, for plain access,
no administrator rights are needed. The Intel Serial IO I2C host controller driver must be installed (the vendor
updater needs it as well).

## Commands accepted at 0x5B

Every line is one separate I2C transaction. "W" = write to the chip, "R" = read from it.

| Bytes | Meaning | Source |
|---|---|---|
| W `FA`, wait ~1.5 s, R 1 byte | Checksum status of the main firmware: `00` = good, `EE` = bad. Does not enter follow mode. | boot block code, real chip |
| W `14 A2 A1 A0`, W `16`, R n bytes | Set a 24-bit address (big-endian) and read the flash through the MCU's own memory mapping, address auto-increments. Does not enter follow mode. | boot block code, real chip |
| W `17 00` | Raise chip select of the internal SPI flash (ends the current SPI command). | vendor tool, real chip |
| W `18 <opcode> <data…>` | Send one SPI flash command ("follow mode"). | vendor tool, real chip |
| W `AD <data…>` | Continue an AAI programming sequence with more data bytes. | vendor tool, real chip |
| W `5A A5` | Reset the chip. | vendor tool, real chip |
| W `FD` … | Chip id query. | boot block code only, **never tried** |

SPI opcodes used through `18`: `05` read status (bit 0 = BUSY, bit 1 = WEL), `06` write enable, `04` write disable,
`D7` erase one 1 KB sector, `AD` AAI program, `0B` fast read (3 address bytes + 1 dummy byte).

### Sequences (as sent by the vendor tool and by `flash.ps1`)

Read 256 bytes:

```
W 17 00
W 18 0B A2 A1 A0 00
R 256 bytes
```

Erase one 1 KB sector:

```
W 17 00 ; W 18 06            (write enable)
W 17 00 ; W 18 05 ; R 1      (repeat until WEL is set)
W 17 00 ; W 18 D7 A2 A1 A0   (sector erase)
W 17 00 ; W 18 05 ; R 1      (repeat until BUSY is clear)
W 17 00 ; W 18 04            (write disable)
```

Program one 1 KB sector (1024 = 2 + 198 + 4 × 206):

```
W 17 00 ; W 18 06                       (write enable, wait for WEL)
W 17 00 ; W 18 AD A2 A1 A0 D0 D1        (AAI start with the first two data bytes)
W 17 00 ; W 18 05 ; R 1                 (wait until not BUSY)
W 17 00
W AD + 198 data bytes
W AD + 206 data bytes   (4 times)
W 17 00 ; W 18 04                       (write disable)
```

The vendor tool writes `0x2000` to the end of the image sector by sector, verifies by reading back, and finishes
with `5A A5`.

## Two things that matter for safety

1. **The erase / program handler in the boot block has no address check** (seen in the boot block code; whether the
   flash has any hardware protection is unknown). An erase command with an address inside `0x0000–0x1FFF` would
   erase the upgrade code itself, and then only a hardware programmer can help. `flash.ps1` therefore validates
   every address right before sending it, and refuses to touch the sectors `0x10000–0x11FFF` (whose address becomes
   a boot block address if one bit of the top address byte flips) if any transient bus error occurred in the same
   session.
2. **Reads on this bus were noisy in one direction only.** In a 76 KB dump 0.62 % of the bytes were wrong, every
   single one with bits flipped from 1 to 0, at the same rate inside the never-written boot block. `flash.ps1`
   therefore verifies by OR-ing up to three reads; a byte that shows a 1 where the image has a 0 can never be
   explained by this noise and counts as a real mismatch immediately. Corruption in the write direction was not
   observed (0 of 214 address commands in the dump).

## Side effects seen on the real system

- Every session of heavier traffic with the chip coincided, to the second, with a corrected PCIe error (WHEA
  event 17) on the root port of the x16 graphics slot. Once, during a follow-mode read from a fully booted Windows,
  the graphics card dropped off the bus and Windows crashed with `VIDEO_TDR_FAILURE (0x116)` two minutes later.
  The mechanism is not understood.
- After such an event the chip stops answering at `0x5B` and stays silent across warm reboots. It came back only
  after a full power cut (PSU off / unplugged until standby power is gone).

## Normal-mode commands (vendor tool, not used by this tool)

At the firmware addresses (`0x48` IT5701, `0x64` IT5702): `EC` + read 5 bytes = version, `EF` = enter flash mode.
The vendor tool does not check for an acknowledge on the version query, so on a dead chip it prints garbage as the
"version".

## USB side (once the main firmware runs)

The controller enumerates as USB `048D:5702` with two HID collections. The vendor collection has usage page
`0xFF89`, usage `0xCC` and 64-byte feature reports with report id `0xCC`. `CC 60 00` (SetFeature) followed by
GetFeature returns an info block with the product string at offset 12 and the version bytes at offsets 4–7; this
is what `diagnostics/query-rgb-usb.ps1` uses to confirm that the firmware is alive.
