# FNIRSI 2C53T firmware rewrite

[![build](https://github.com/zombu4/fnirsi-2c53t-firmware-rewrite/actions/workflows/build.yml/badge.svg)](https://github.com/zombu4/fnirsi-2c53t-firmware-rewrite/actions/workflows/build.yml)

Firmware for the **FNIRSI 2C53T** oscilloscope / multimeter / signal generator, written in native **Thumb-2 assembly**.

- **Application**: started as a port of vendor V1.2.0, now developed on its own. Current: **V1.4.22**.
- **Stock bootloader port**: matches a dump of the meter's bootloader (`make -C bootloader check`).
- **Two-part bootloader**: keeps the meter recoverable whatever happens to its flash.

<p align="center">
  <img src="docs/screenshots/boot_animation.gif" alt="Boot animation">
  <img src="docs/screenshots/menu_animation.gif" alt="Main menu">
</p>

| | |
|---|---|
| ![Main menu](docs/screenshots/1_menu.png) | ![Multimeter](docs/screenshots/2_meter.png) |
| ![Oscilloscope](docs/screenshots/3_scope.png) | ![Oscilloscope settings](docs/screenshots/4_scope_settings.png) |
| ![Signal generator](docs/screenshots/5_generator.png) | ![System settings](docs/screenshots/6_settings.png) |

---

## What's new in V1.4.22

The scope menu item "Decode" is now **Tools**:

| Category | Adds |
|---|---|
| Measure | Meter box (meter beside the scope), Zoom view, Bode plot, Capacitor ESR, Eye diagram |
| Serial | UART, RS-485, MIDI, DMX512 decoders; UART send (request / reply) |
| Field bus | Modbus RTU / ASCII |
| Chip bus | SWD, I3C, 1-Wire |
| SW trigger | runt, pulse width, rise / fall time, video |

<p align="center">
  <img src="docs/screenshots/eye.gif" alt="Eye diagram building up" width="400">
  <img src="docs/screenshots/bode.gif" alt="Bode sweep" width="400">
</p>

| | |
|---|---|
| ![Tools menu](docs/screenshots/tool_menu.png) | ![Meter box](docs/screenshots/meter_box.png) |
| ![Zoom view](docs/screenshots/zoom.png) | ![Bode plot](docs/screenshots/bode.png) |
| ![Capacitor ESR](docs/screenshots/esr.png) | ![UART send](docs/screenshots/uart_send.png) |
| ![Eye diagram](docs/screenshots/eye.png) | ![UART decoder](docs/screenshots/decoder_uart.png) |
| ![Software trigger](docs/screenshots/sw_trigger.png) | |

<sub>Rendered in an emulator by the firmware's own drawing code, with synthetic signals.</sub>

Also fixed: the trend view trigger mode, a calibration text, the USB task stack size, and several USB drive and file-write issues.

Tested in the emulator; meter checks are still open. Details and limits: **[docs/FEATURES.md](docs/FEATURES.md)**.

## Features

| Area | Highlights |
|---|---|
| Oscilloscope | Tools menu, bus decoders, software triggers, trend view, cursor tracking |
| Multimeter | software calibration, shortcuts, diode test with colour by forward voltage |
| Generator | your own waveforms from `*.CSV` files |
| System | last-used start page, grid brightness, 254 screenshots, USB drive storage fix |
| USB | control channel for every function, files and updates: **[PROTOCOL.md](PROTOCOL.md)** |

Full list: **[docs/FEATURES.md](docs/FEATURES.md)**.

---

## Install

1. Download `APP_2C53T_V*.bin` from [Releases](https://github.com/zombu4/fnirsi-2c53t-firmware-rewrite/releases).
2. Switch the meter off and connect it by USB.
3. Hold **MENU** and press **Power**: a drive named `IAP` appears.
4. Copy the `.bin` onto the drive. The meter installs and starts it.

> **macOS with the stock bootloader:** Finder and `cp` do not work (the "._" file is taken instead). Use `mcopy` (mtools), or install the two-part bootloader, which ignores "._" files.

Two-part bootloader: **[FLASHING_BOOTLOADER.md](FLASHING_BOOTLOADER.md)** (the first install needs the SWD header).

## Build

Needs the GNU Arm Embedded toolchain (binutils 2.39 or newer).

```sh
make              # build/APP_2C53T.bin, plus starter/ and bootloader/
make -C swd       # SWD loader for the first bootloader install
make -C bootloader vendor-data DUMP=BOOTDUMP.BIN && make -C bootloader check
```

---

## Hardware

| Item | Value |
|---|---|
| MCU | Artery AT32F403A, Cortex-M4F |
| Flash | 1024 KB, 2 KB pages |
| RAM | 224 KB |
| Board | "2C53T-V1.4_20250507" |
| SWD header | from the square pad: 3V3, SWDIO, GND, SWCLK |

### Flash layout

| Address | Contents |
|---|---|
| `0x08000000` | starter (page 0) |
| `0x08006000` | settings / calibration page (unique to each meter) |
| `0x08007000` | application |
| `0x080E7000` | update records |
| `0x080E8000` | slot F: factory bootloader |
| `0x080F0000`, `0x080F8000` | slots A, B: bootloader updates |

### How the two-part bootloader boots

1. MENU held, or a fault flag → **slot F**.
2. Otherwise the newest record picks the slot; an update that never confirmed falls back to the last good slot.
3. A slot starts only when its header and CRC-32 check out; otherwise slot F.

## Repository layout

| Path | Contents |
|---|---|
| `src/` | application source |
| `bootloader/`, `starter/`, `common/` | bootloaders and shared flash layout |
| `assets/` | fonts, pictures, tables, UI pictures (`assets/vendor_kept/`: FPGA stream and filters, still the vendor's) |
| `swd/` | SWD loader and OpenOCD scripts |
| `docs/` | features and screenshots |

---

## License

Free for **personal, home, hobby and enthusiast** use that is not commercial: use, study, modify and share free of charge, with the license kept. **Not permitted without written authorization** from the author: use by companies or for commercial purposes, selling or reselling, bundling or pre-installing with hardware or other products, and paid flashing services. Full terms: [LICENSE](LICENSE).

Third-party data:
- Bootloader font: Terminus Font 4.49.1, Copyright (C) 2020 Dimitar Toshkov Zhekov, SIL Open Font License 1.1 (`bootloader/assets/OFL.txt`).
- Application fonts: DejaVu Sans Condensed 2.37; Bitstream Vera Fonts Copyright (c) 2003 by Bitstream, Inc., Arev Fonts Copyright (c) 2006 by Tavmjong Bah, DejaVu changes in the public domain (`assets/fonts/LICENSE-DejaVu.txt`). The UI pictures use the same fonts.
- File system tables: FatFs R0.15, Copyright (C) ChaN (`assets/tables/LICENSE-FatFs.txt`).

Independent project, not affiliated with or endorsed by FNIRSI. FNIRSI and the product names are trademarks of their owners. Content derived from the vendor's firmware (the application port, the stock bootloader port, and `assets/vendor_kept/`) is not licensed by this project.
