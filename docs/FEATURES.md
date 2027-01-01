# Features

What the firmware adds to the vendor application V1.2.0, by page. Version in brackets: where it came in.

- [Oscilloscope: Tools menu](#oscilloscope-tools-menu)
- [Decoders](#decoders)
- [Multimeter](#multimeter)
- [Signal generator](#signal-generator)
- [System](#system)
- [Fixed](#fixed)
- [Limits of V1.4.22](#limits-of-v1422)

---

## Oscilloscope: Tools menu

The menu item "Decode" is now **Tools** (`src/tools.s`).

| Category | Entries |
|---|---|
| Serial | UART, RS-485, MIDI, DMX512, S.Port, UART send |
| Field bus | Modbus RTU, Modbus ASCII, M-Bus, PROFIBUS CH1, PROFIBUS CH1-CH2 |
| Chip bus | 1-Wire, SWD, I3C SDR, Servo PWM |
| Measure | Trend view, Meter box, Zoom view, Eye, Bode, Cap ESR |
| SW trigger | runt, pulse width, rise / fall time, video |
| Setup | settings of the decoder that is on, else of the meter box |

Keys: **15** opens / applies, **10** back to the categories, **4** steps a setup value back.

Tool settings are kept in `2:/Settings/TOOLS.BIN` and `TOOLS.BAK`, written in turn. Which tool is on is not saved.

### Meter box (1.4.22)

The multimeter keeps running in a box over the traces: function, reading, unit, AUTO, HOLD, and "!" from 30 V.

- "--" when no meter frame arrived for 1 s.
- Tools -> Setup steps the meter function and hold.
- Decoder rows start below the box (6 rows instead of 9).
- Which ground the meter jacks share with the probes is not established: check grounds.

### Zoom view (1.4.22)

Zooms a copy of one capture: Y-T, spectrum (FFT on) or X-Y. Not in roll.

| Key | Action |
|---|---|
| 13 / 14 | zoom |
| 11 / 12 | move |
| 5 | other axis |
| 7 | reset |
| 15 | run / stop |
| 10 | back |

The trend view zooms with the same keys.

### Bode plot (1.4.22)

Generator and CH1 at the circuit input, CH2 at its output. 7 Hz to 50 kHz, 5 / 10 / 20 points per decade, AC coupled.

1. Through sweep: CH2 probe on the CH1 point, key **2**.
2. Circuit sweep: key **15**.

Shows gain, phase (key 4, or a table), -3 dB points, marker and zoom. Key **9** writes `2:/Bode/BODEnnn.CSV`.

### Capacitor ESR (1.4.22)

Generator through a series resistor to the capacitor (discharge it first). CH1 on the generator side of the resistor, CH2 across the capacitor.

1. Through step: both probes on the generator side, key **2**.
2. Short step (optional): wire in place of the capacitor, key **5**.
3. Measure: key **15**.

- Shows ESR, capacitance, impedance and phase at 1, 10 and 50 kHz; "open: no ESR" for an open circuit.
- Resistor 10, 47, 100, 470, **1000** (default) or 5100 ohm, keys 13 / 14.
- Values below 1000 ohm stay locked until the generator output drive is checked on the meter.
- Waits up to 30 s while a large capacitor charges.

### UART send (1.4.22)

The generator output sends a message once as serial bits; CH1 reads the reply.

- Up to 16 messages from `2:/Serial/SEND.TXT`, or bytes from USB:
  ```
  115200 8N1
  read = 01 03 FF
  hello = "text"
  ```
- Keys: 11 / 12 choose, 15 send, 5 hex / text, 7 reload, 13 / 14 level 0.1..3.0 V.
- Logic level only, no RS-232 levels. Measure the output level before wiring a device.
- On one shared wire, add a series resistor; the sent bytes are removed from the reply.

### Eye diagram (1.4.22)

CH1, CH2 or CH1-CH2; bit rate automatic, from a list or as a value. Two bit times of hit density over many captures.

- Shows UI (fitted bit time), eye height and width (3 sigma), jitter rms and peak to peak, both levels, capture count.
- Needs at least 4 samples per bit. Key 15 holds, 7 clears.

### Software triggers (1.4.22)

Runt, pulse width, rise / fall time, and video (PAL / NTSC: any line, vertical sync, field 1 / 2, line n). Times 10 ns to 1 s, with a second level (`src/trigger2.s`).

- Each capture is tested after it is taken: the scope is blind between captures, rare events are missed.
- Video needs 800 ns per sample or faster (vertical sync also at 2 us). Off in roll and X-Y.
- Normal keeps the old trace until a capture qualifies; Auto shows "unqualified"; Single arms again.

### Trend view (1.4.21)

Meter reading, CH1 and CH2 over time (min / max / average per column; columns start at 1 s and double as they fill).

- Open: long HOLD on the meter page, or Tools -> Measure -> Trend view.
- HOLD freezes; REL resets a zoomed view, else clears. Not saved.

### Cursor tracking (1.4.20)

Cursors -> Track puts Y1 / Y2 on the selected trace at X1 / X2 (not in X-Y). Not saved.

### Other scope changes

- Offset reset at the slow time bases restarts the trace (V1.2.0 kept samples taken at the old offset).

---

## Decoders

One decoder at a time, on running and Single captures. Each result comes from one capture, so decoding has gaps between captures. The sample spacing is the firmware's own time mapping, not yet checked against the meter.

| Decoder | Wiring / format | Notes |
|---|---|---|
| UART (1.4.22) | fixed or auto rate, 5..9 bits, parity, 1 / 2 stop, LSB / MSB, inverted | hex or text; breaks, parity and framing errors marked |
| RS-485 (1.4.22) | CH1 minus CH2, or one channel | needs a common reference |
| MIDI (1.4.22) | 31250 8N1, logic side | notes, controllers, running status, SysEx |
| DMX512 (1.4.22) | 250000 8N2 | about 18 of 513 slots per capture |
| Modbus RTU / ASCII (1.4.22) | 19200 8E1 / 7E1 default | CRC / LRC check; long frames cut |
| 1-Wire (1.4.22) | standard speed | reset, presence, ROM command; no overdrive |
| SWD (1.4.22) | SWCLK CH1, SWDIO CH2 | request, ACK, data, parity, line reset |
| I3C (1.4.22) | SCL CH1, SDA CH2 | SDR only; ENTDAA |
| S.Port (1.4.21) | 57600 8N1 inverted | |
| M-Bus (1.4.21) | 300..9600 8E1 | rate found from the capture |
| PROFIBUS (1.4.21) | 9.6 k..12 M 8E1, CH1 or CH1-CH2 | rate found from the capture |
| Servo PWM (1.4.20) | one channel, 200 us..5 ms / div | width, position -100..+100, frame rate |

The M-Bus probe ground joins the bus to the instrument, and to a computer on USB.

---

## Multimeter

| Feature | Since | What it does |
|---|---|---|
| Software calibration | 1.4.21 | Settings -> Calibration -> Calibrate: one or two known points per function and range. "CAL" shows while in use. Kept in `2:/Settings/USERCAL.BIN`; the factory calibration is never written. |
| Shortcuts | 1.4.21 | Settings -> Shortcuts: actions for the unused long presses on the meter and generator pages. |
| Diode test | 1.4.20 | Beeps once on connect; reading coloured by forward voltage (red short, yellow Schottky, green silicon, blue LED). |
| Meter redraw | 1.4.20 | Gauge and statistics are redrawn only when their values change. |

---

## Signal generator

- **Wave files (1.4.21):** `*.CSV` files in `2:/Waveform` appear after the 13 built-in waveforms (up to 32 files).
  - One number per line, 2 to 4096 values, up to 256 KB; resampled to 100 points and scaled by the amplitude.
  - Key 6 deletes the selected file, key 5 all listed files, each after a question.

---

## System

- **Last used (1.4.19):** Settings -> Startup on Boot can open the instrument used last.
- **Grid brightness (1.4.19):** Settings -> Sound and light, 10 steps.
- **Screenshots:** up to 254 files; free numbers are reused.
- **Charging while off:** the screen goes dark after 30 s; any key wakes it.
- **USB control channel:** a serial port next to the drive for every function of the meter, screenshots, files and updates. See [PROTOCOL.md](../PROTOCOL.md).
- **Storage fix:** one lock for the external flash and the file system; the drive is flushed before sharing and the flash is idle before power-off (the vendor firmware could corrupt the drive).
- **Own data:** English texts, own fonts (DejaVu Sans Condensed), boot logo, pictures and tables. Only the FPGA configuration and filter coefficients are still the vendor's (`assets/vendor_kept/`).

---

## Fixed

### In V1.4.22 (present in V1.4.21)

- Trend view set the trigger to Normal instead of Auto.
- The calibration count text passed no argument for its text field.
- USB task stack: 512 bytes, against a deepest path of 596 bytes plus 208 for a task switch. Now 872 bytes.
- USB: a waiting drive command could be dropped by another class request (e.g. GET_MAX_LUN).
- USB: a bus reset kept drive events, configured state and DTR; an old answer could reach the next session.
- USB: a reply could wait without limit for the host, blocking the drive.
- USB FILE_WRITE: a late chunk could land in another file; the file was truncated before the first chunk was checked.

### USB protocol changes in V1.4.22

- New status **8**: a failed SCOPE_CHANNEL could not be undone.
- New status **9**: a key was taken, its handling did not return within 500 ms.
- During autoset, auto-correction or zero measurement, key / setting / save / drive commands answer busy (**4**): send again.
- PAGE, KEY and DRIVE can take longer than 1 s.
- A bus reset or deconfiguration ends the session; its pending replies are dropped.

---

## Limits of V1.4.22

- Tested in the emulator. Open meter checks: generator output level and drive, channel phase, analog side of ESR / Bode / UART send.
- Opening UART send, Bode, Cap ESR or Eye replaces a held scope capture.
- Memory: task stacks redistributed, the kernel heap gained a 1 KB region, the allocator pool is 2 KB smaller than V1.4.21.
- Not yet: protection of the settings page against power loss while it is rewritten (planned for V1.4.23).
