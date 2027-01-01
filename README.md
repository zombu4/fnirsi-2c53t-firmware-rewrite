# FNIRSI 2C53T firmware rewrite

Firmware for the **FNIRSI 2C53T** (oscilloscope / multimeter / signal generator), written in native
**Thumb-2 assembly** for its ARM Cortex-M4F microcontroller.

The project contains:

- the **application firmware**,
- a port of the meter's **stock bootloader**,
- a new **two-part bootloader** that keeps the meter recoverable whatever happens to its flash.

[![build](https://github.com/zombu4/fnirsi-2c53t-firmware-rewrite/actions/workflows/build.yml/badge.svg)](https://github.com/zombu4/fnirsi-2c53t-firmware-rewrite/actions/workflows/build.yml)

---

## Screenshots

<p align="center"><img src="docs/screenshots/boot_animation.gif" alt="Boot animation"></p>

<p align="center"><img src="docs/screenshots/menu_animation.gif" alt="Main menu with animated icons"></p>

The boot animation, rendered by running the firmware's own start-up code in an emulator and
recording what it writes to the display (timing from its delay calls; drawing time not included).
Below it the main menu with its animated icons: screenshots of the meter's menu with the eight
frames of each icon (pictures 168..199) at the firmware's 125 ms frame time.

Taken from the meter over USB (SCREENSHOT command), application V1.4.12 with our own pictures,
fonts and texts; shown at twice the size.

| | |
|---|---|
| ![Main menu](docs/screenshots/1_menu.png) | ![Multimeter](docs/screenshots/2_meter.png) |
| ![Oscilloscope](docs/screenshots/3_scope.png) | ![Oscilloscope settings](docs/screenshots/4_scope_settings.png) |
| ![Signal generator](docs/screenshots/5_generator.png) | ![System settings](docs/screenshots/6_settings.png) |

All user-interface pictures: [docs/screenshots/ui_pictures.png](docs/screenshots/ui_pictures.png).

---

## Status

### Application

- Runs on the meter as assembly firmware (About shows **V1.4.21**). It started as a byte-identical
  port of the vendor application V1.2.0 and is now developed on its own.
- **Diode test** (V1.4.20, `src/diode.s`): beeps once when a diode is connected (the first reading
  after two or more open readings), at the fixed continuity level, whatever the sound setting; the
  reading is coloured by its forward voltage: red below 150 mV (short), yellow up to 450 mV
  (Schottky, also germanium), green up to 900 mV (silicon), blue above (LED or series), 10 mV
  hysteresis.
- **Meter redraw** (V1.4.20, `src/misc_40.s`): the gauge and the statistics panel are posted to the
  display only when their values changed.
- **Software calibration** (V1.4.21, `src/usercal.s`): Settings -> Calibration -> Calibrate opens
  the multimeter in calibration mode. For the function and range shown, apply a known value, enter it
  with the value and digit keys and store the point (the mean of 8 readings); a second point gives a
  gain as well as an offset. Each function, AC / DC, unit and decimal places (range) has its own
  correction: gain 0.9..1.1, offset at most 1000 counts of the last digit; "CAL" shows on the meter
  while one is in use. Reset per entry in calibration mode, or Settings -> Calibration -> Reset all
  (the item opens with Calibrate selected; Reset all has to be chosen). Sharing the drive over USB
  ends calibration mode.
  Kept in `2:/Settings/USERCAL.BIN`; the factory calibration in the settings page is never written.
  Also over USB (USERCAL_GET / _SET / _RESET, PROTOCOL.md).
- **Shortcuts** (V1.4.21, `src/usercal.s`): Settings -> Shortcuts gives each long press that does
  nothing today on the multimeter page (the long forms of four keys) and the generator page (three
  keys) an action: screenshot, trend view, relative, hold, calibration, a meter function, or a
  generator waveform. Long HOLD on the multimeter page opens the trend view unless changed.
- **Trend view** (V1.4.21, `src/trend.s`): meter reading, CH1 and CH2 recorded over time (minimum, maximum
  and average per column; the columns start at one second each and double as they fill). Long press
  HOLD on the meter page, or oscilloscope menu -> Decode -> Trend view. HOLD freezes, REL clears.
  Not saved.
- **Wave files** (V1.4.21, `src/wavefiles.s`): `*.CSV` files in `2:/Waveform` are listed on the signal
  generator page after the 13 built-in waveforms (at most 32). One number per line (sign, decimal
  point, exponent; blank and `#` lines skipped; of a line with commas the first column), 2 to 4096
  values, at most 256 KB; they are resampled to the 100-point output table, scaled from minimum to
  maximum and then by the amplitude. With the list selected, key 6 deletes the selected file and
  key 5 all listed files, each after a question. Refused while a computer has the drive. A file
  selection is not kept over power-off (Sine at the next start).
- **Cursor tracking** (V1.4.20, `src/cursor_track.s`): oscilloscope Cursors -> Track, with the
  X1-X2 cursors on (not in X-Y), puts Y1 / Y2 on the trace of the selected channel at X1 / X2
  (limited to -100..+100), with the Y lines and readouts; the cursor keys keep moving X1 / X2, and
  Y values set by hand are replaced at the next pass. Not saved.
- **Servo PWM decoder** (V1.4.20, `src/servo.s`): oscilloscope menu -> Decode -> Servo PWM shows the
  pulse width, the position (-100..+100 for 1000..2000 us) and the min / max width at time bases
  200 us..5 ms per division, and the frame rate at 1, 2 and 5 ms, while the scope runs (not stopped,
  Single or X-Y). The width is counted in whole samples: 8, 20, 40, 80 or 200 us by time base, so at
  5 ms the position moves in steps of 40; 1 ms or faster is advised. "--" means less than 12 counts
  of signal, no complete pulse, or a width outside 500..2500 us. Not saved; set by keys only (the USB
  channel has no command for it, nor for Track).
- **Serial bus decoders** (V1.4.21, `src/decode.s`): oscilloscope menu -> Decode -> S.Port, M-Bus,
  PROFIBUS CH1 or PROFIBUS CH1-CH2; one decoder at a time, on every running capture and on a Single
  capture (time bases up to 20 ms per division, not in X-Y). Telegrams are listed over the traces
  with checksum, parity, framing and cut marks. S.Port: 57600 8N1, inverted, on the selected
  channel. M-Bus: 300 to 9600 8E1 on the selected channel; master requests are seen on the bus
  voltage, meter replies across a resistor in series; the polarity follows the idle level. The probe
  ground joins the M-Bus to the instrument (and to a computer on USB). PROFIBUS: 9.6 k to 12 M
  8E1, CH1 to line B with the ground on the bus reference, or CH1 (line B) minus CH2 (line A). The
  M-Bus and PROFIBUS rates are found from the capture ("rate?" when two fit alike); under 4 samples
  per bit the time base needed is named. The sample spacing is the firmware's own time mapping and
  has not been checked against the meter. Not saved.
- **Remembers where you were** (V1.4.19): Settings -> Startup on Boot has a "Last used" choice that
  opens the instrument (multimeter, oscilloscope or signal generator) used last before power-off; the
  multimeter returns to its last function every time it is entered. Kept in 16 spare bytes of the
  settings page; the calibration values are kept unchanged (the page is rewritten as a whole at
  power-off when something changed, as before; an emulator test compares every byte of the page).
- **Grid brightness** (V1.4.19): Settings -> Sound and light, 10 steps (5 = the original grid).
- **Screenshots**: up to 254 (the vendor list overwrote the signal generator settings from the 52nd
  file; compare items 2 and 3 of FNIRSI's V1.3.0 changelog, quoted in issue #4); the list is built
  without searching the folder once per file; a free number is reused when the highest is taken.
- **Charging while off**: the screen goes dark after 30 s without a key; any key wakes it, the power
  key still starts the meter.
- **Offset reset while running** at the slow timebases restarts the trace as an offset step does
  (V1.2.0 kept samples taken at the old offset; compare item 4 of FNIRSI's V1.3.0 changelog, quoted in issue #4).
- **USB control channel** (`src/usb_ctl.s`, `src/usb_remote.s`): a serial port next to the drive,
  no menu setting needed: every function of the meter (multimeter, oscilloscope, generator,
  settings), screenshots, files, events and firmware updates without touching the meter.
  Protocol: **[PROTOCOL.md](PROTOCOL.md)**.
- **Storage fix** (`src/storage.s`): one lock for the external flash and the file system, the USB
  drive handled outside the interrupt, the drive flushed before it is shared and re-read after, and
  the flash idle before every power-off and reset (the vendor firmware could corrupt the drive when
  the host wrote to it, e.g. a Mac, or when the meter was switched off or restarted on USB).
- No charging screen after a software restart; the power hold stays on until the meter is switched
  off.
- **Own data**: English-only texts typed in `src/text.s`, own fonts (DejaVu Sans Condensed, the 20 px one Bold, rendered
  at 4 bits per pixel; own 7-segment digits; white text drawn in a warm white that reads better on
  the meter's LCD), own boot logo "FU**NIRSi" with the falling-dot animation,
  own pictures and computed tables; the language page and the language menu item are gone. Every
  address between code and data is a symbol, so both can move freely. Only the FPGA configuration and
  the filter coefficients are still the vendor's (`assets/vendor_kept/`).
- Start-up hooks for the bootloader installer and the flash dump (`src/boot_install.s`,
  `src/boot_dump.s`).

### Bootloaders

| Part | Build | State |
|---|---|---|
| Stock bootloader port | `make -C bootloader vendor-data DUMP=…` then `make -C bootloader check` | byte-identical to a dump of the meter's bootloader (needs that meter's dump) |
| Two-part bootloader | `make -C bootloader slot`, `starter/` | installed and running on a meter |

How to install the two-part bootloader: **[FLASHING_BOOTLOADER.md](FLASHING_BOOTLOADER.md)**.

### Next steps

- Smaller and faster code
- Own FPGA configuration and filter coefficients

---

## Hardware

| Item | Value |
|---|---|
| MCU | Artery AT32F403A, Cortex-M4F, chip ID 0x70050344 ("AT32F403AVGT7" in Artery's ID tables) |
| Flash | 1024 KB, 2 KB pages, two banks (0x08000000, 0x08080000) |
| RAM | 224 KB (option byte 0x1FFFF810 = FE), application stack top 0x20036F90 |
| Board | marking "2C53T-V1.4_20250507" |
| SWD header | from the square pad: 3V3, SWDIO, GND, SWCLK |
| Power | the meter stays on only while the firmware drives the power-hold line (port C pin 9); without firmware only while the power button is held |

The vendor firmware leaves the flash access protection on; installing the two-part bootloader turns
it off.

### Flash layout (two-part bootloader, `common/layout.inc`)

| Address | Contents |
|---|---|
| `0x08000000` – `0x080007FF` | starter (page 0) |
| `0x08006000` – `0x080067FF` | settings / calibration page (individual to each meter) |
| `0x08006800` | "8KTA" mark: application update complete |
| `0x08007000` – `0x080E6FFF` | application |
| `0x080E7000`, `0x080E7800` | record pages (INSTALL / TRIAL / OK, CRC-32) |
| `0x080E8000` | slot F: factory bootloader, written once |
| `0x080F0000`, `0x080F8000` | slots A, B: bootloader updates |

---

## Two-part bootloader

### Starter

Page 0, about 1.4 KB, written once. At every reset:

1. Update key (MENU) held, or a fault flag set → **slot F**.
2. Otherwise the newest record decides:
   - none → slot A
   - OK → that slot
   - INSTALL → that slot, once, recorded as TRIAL
   - TRIAL (started once, never confirmed) → back to the last confirmed slot
3. A slot starts only when its header checks out (magic, link address, length, CRC-32, stack
   pointer, reset vector); otherwise slot F.

### Slot bootloader

The stock bootloader's code, relinked for the slots, with these changes:

- starts the application only when the "8KTA" mark, its stack pointer and its reset vector check
  out, with every interrupt off
- confirms its slot (OK record) when it starts the application or has started USB
- writes flash only inside `0x08006800` – `0x080E6FFF`; never touches the option bytes
- checks the file size against the target before it erases anything
- takes the largest regular file on the drive (not a macOS "._" file) and only accepts content that
  starts with an application vector table

### Installer (in the application)

Controlled by files on the application's USB drive; the report goes to `BOOTINST.LOG`.

| File | Action |
|---|---|
| `BOOTINST.TXT` | Starter in page 0: writes this build's bootloader into the free slot A / B and records INSTALL. Slot F and page 0 are never written. |
| `BOOTTEST.TXT` | Dry run: all checks, page 0 never written (wins over BOOTINST.TXT). |
| `BOOTDUMP.TXT` | Writes `BOOTDUMP.BIN` (flash 0x08000000 – 0x08006FFF, incl. the calibration page), `SYSINFO.BIN` (option bytes), `FLASHREG.BIN`. |

The first install needs the SWD header: with the vendor's access protection on, the chip refuses to
erase page 0 (the installer then changes nothing).

---

## Building

Requires the GNU Arm Embedded toolchain (`arm-none-eabi-as`, `-ld`, `-objcopy`), binutils 2.39 or
newer.

```sh
make                       # build/APP_2C53T.bin (also builds starter/ and bootloader/)
make -C bootloader vendor-data DUMP=BOOTDUMP.BIN && make -C bootloader check
                           # byte proof of the stock bootloader port (data from your own dump)
make -C swd                # SWD loader for the first bootloader install
```

## Installing the application

1. Switch the meter off and connect it by USB.
2. Hold **MENU** and press **Power**: "Firmware upgrade" appears, and a USB drive named `IAP`.
3. Copy the application `.bin` onto the drive. The meter installs it and starts it.

File names in the vendor pattern (`APP_2C53T_V1.2.5_261117.bin`) are accepted by both bootloaders.

**macOS:** with the stock bootloader, copying with Finder or `cp` did not work. The stock bootloader
takes the first file entry followed by an unused one, which fits the macOS "._" file being taken
instead of the firmware (the order macOS writes them in is not proven). What worked: unmount the
drive, read the volume with `dd`, add the file with `mcopy` (mtools, `MTOOLS_SKIP_CHECK=1`), remove
the macOS entries, and write back only the changed 2048-byte sectors with `dd`. The new bootloader
ignores "._" files by their content.

### User-interface pictures

The menus, buttons and dialogs are JPEG pictures that the firmware loads from the meter's own drive
`3:/System file/NNN.jpg`; the meter keeps them there, they are not part of the application image.
`assets/ui/` holds our own set (151 pictures: the numbers and sizes the firmware draws; the vendor's 1, 81,
83, 85, 121, 141, 144, 151 and 152 are never drawn and are not kept), plus 168..199: eight frames
per main-menu icon, played on the main menu (`src/menu_anim.s`). With
application 1.4.0 or later each one can be written over USB with FILE_WRITE to
`3:/System file/NNN.jpg` and read back with FILE_READ to check it (`PROTOCOL.md` 4.10).

---

## Repository layout

| Path | Contents |
|---|---|
| `src/` | application: vector table, functions by subsystem, fixed data, installer, flash dump |
| `src/parts/` | continuation parts of very large functions |
| `assets/` | binary data included by the sources |
| `assets/fonts/` | application fonts: DejaVu Sans Condensed 2.37 rendered at 4 bpp (`LICENSE-DejaVu.txt`), own 7-segment font |
| `assets/pictures/` | own boot logo, boot animation sprites, trigger icons, value panel and message box frames |
| `assets/tables/` | computed tables (sine, FFT twiddles and swap order, JPEG IDCT scale and clamp, signal generator waveforms) and the FatFs code page / case tables (`LICENSE-FatFs.txt`) |
| `assets/ui/` | own user-interface pictures for the meter's drive 3: (`3:/System file/NNN.jpg`) |
| `assets/vendor_kept/` | `fpga.bin` (FPGA configuration stream) and `filter_bank.bin` (filter coefficients): the vendor's data, kept for now |
| `bootloader/` | stock bootloader port (`make check`) and its slot build (`make slot`) |
| `starter/` | the starter (page 0) |
| `common/` | flash layout and record code shared by starter, bootloader and installer |
| `bootloader/assets/` | bootloader font: Terminus Font 12x24 (OFL 1.1, `OFL.txt`), converted to the glyph layout |
| `docs/screenshots/` | screenshots of the meter's pages and a sheet of all user-interface pictures |
| `swd/` | SWD loader and OpenOCD scripts for the first bootloader install |
| `FLASHING_BOOTLOADER.md` | step-by-step bootloader flashing guide |
| `link.ld`, `Makefile` | memory layout, build |
| `.github/workflows/` | continuous build |

## License

Free for **personal, home, hobby and enthusiast** use that is not commercial: use, study, modify and
share free of charge, with the license kept. **Not permitted without written authorization** from the
author: use by companies or for commercial purposes, selling or reselling, bundling or pre-installing
with hardware or other products, and paid flashing services. Full terms: [LICENSE](LICENSE).

The bootloader font is Terminus Font 4.49.1, Copyright (C) 2020 Dimitar Toshkov Zhekov, under the
SIL Open Font License 1.1 (`bootloader/assets/OFL.txt`).

The application's text fonts (`assets/fonts/`) are rendered from DejaVu Sans Condensed 2.37: Bitstream
Vera Fonts Copyright (c) 2003 by Bitstream, Inc., Arev Fonts Copyright (c) 2006 by Tavmjong Bah,
DejaVu changes in the public domain; license text in `assets/fonts/LICENSE-DejaVu.txt`. The words drawn
into the user-interface pictures (`assets/ui/`) use the same fonts.

The file system code page and case conversion tables (`assets/tables/fat_*.bin`) are data of FatFs
R0.15, Copyright (C) ChaN, under the FatFs license (`assets/tables/LICENSE-FatFs.txt`).

This is an independent project, not affiliated with or endorsed by FNIRSI. FNIRSI and the product
names are trademarks of their owners. Content derived from the vendor's firmware (the application
port, the stock bootloader port, and `assets/vendor_kept/`) is not licensed by
this project.
