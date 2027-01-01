# FNIRSI 2C53T USB control protocol (protocol version 1)

This document specifies the control channel of this firmware: a USB serial port (CDC ACM), with the
meter's USB drive next to it while the drive is shared. It covers reading and controlling every
function of the meter, file access and firmware updates, for test tools and for a companion
application. Implemented in `src/usb_ctl.s` (transport, device, state, generator, drive, firmware
update) and `src/usb_remote.s` (multimeter, oscilloscope, settings, screen, files, events) since
firmware 1.3.0. The host side is `tools/fnirsi_ctl.py` in the development tree.

## 1. Transport

- USB device: VID `0x2E3C`, PID `0x2C53`, manufacturer "F\*\*\*nirsi", product "2C53T". Two
  configurations: CDC ACM only (interfaces 0 + 1), or, while the drive is shared (UI page 7, menu
  "USB Sharing" or the DRIVE command), mass storage (interface 0) + CDC ACM (interfaces 1 + 2). A
  change between them re-enumerates (the port disappears for about a second).
- The control channel is available whenever the meter is on and USB is connected; no menu setting is
  needed. Line settings (baud rate etc.) are accepted and ignored.
- The host opens the port and sets DTR. While DTR is set the meter does not switch itself off (the
  auto-shutdown counter is held at 0) and sends event frames. Without DTR it only answers requests
  (and stream frames when STREAM was started).

## 2. Frames

All multi-byte numbers are little-endian.

| Field | Size | Content |
|---|---|---|
| sync | 1 | `0xA5` |
| length | 2 | number of bytes from `seq` to the end of `payload` (3..515) |
| seq | 1 | request: chosen by the host; answer: the same value; stream / event: running counter |
| type | 1 | `0x01` request, `0x02` answer, `0x03` stream, `0x04` event |
| cmd | 1 | command number (section 4) |
| payload | n | command data, at most 512 bytes |
| crc | 2 | CRC-16/CCITT-FALSE (poly 0x1021, init 0xFFFF) over `length` .. `payload` |

- Every request gets exactly one answer with the same `seq` and `cmd`. The first payload byte of an
  answer is a status (section 3); data follows it.
- The host sends the next request only after the answer of the previous one. Most answers come
  within 500 ms; commands that press keys repeatedly (section 4.0) can take several seconds (each step
  waits for the meter's own handling and redraw), the screenshot about a second.
- Receivers resynchronise by searching for `0xA5` and checking the CRC; a frame with a bad CRC is
  dropped without an answer.
- A session ends with a USB bus reset or SET_CONFIGURATION(0). Both buffers and a partly received frame
  are discarded, no answer or screenshot strip of a request of that session is sent afterwards (a running
  SCREENSHOT stops; other commands already running still take effect), and a STREAM stops.
- The host should start its `seq` at a random value each time it opens the port (`tools/fnirsi_ctl.py`
  does). This makes it unlikely, not impossible, that a reply left over from an earlier run matches a new
  request: `seq` is one byte, and closing and opening the port does not end the meter's session.
- The meter never waits without limit for the host to read. A STATE stream frame that finds no room is
  dropped. Another frame waits at most 200 ms for room and is then dropped, and further ones are dropped
  without waiting until the host reads again. A gap in the stream / event counter shows a dropped frame.
- The 200 ms bound the waiting for room between services of the drive. While it waits, the meter serves
  requests of the host for the drive; a disk operation that has started is completed first and adds its
  own time (serial flash erase and program, whose ready wait has no deadline). After it the frame is sent
  if there is room by then, and dropped if there is none and the 200 ms have passed.

## 3. Status codes

| Code | Meaning |
|---|---|
| 0 | OK |
| 1 | unknown command |
| 2 | bad length or argument |
| 3 | not allowed in the current state (wrong page, drive shared, value the meter refuses) |
| 4 | busy (the meter is in a state in which it ignores keys, e.g. autoset running; try again) |
| 5 | file system error |
| 6 | refused for safety |
| 7 | CRC or length mismatch of transferred data |
| 8 | SCOPE_CHANNEL failed and the settings could not be put back; STATE tells what the meter holds |
| 9 | PAGE, KEY, DRIVE 0: the meter took the key but had not finished handling it within 500 ms; it is not to be sent again, ask with STATE |

## 4. Commands

### 4.0 How settings are changed

Commands that change a function of the meter are carried out by the meter's own key handlers, in the
meter's key task, exactly as the keys would do it (including the meter-chip and FPGA commands and
the redraws): the USB task posts a job to the key task, which runs it at its next key. While the
meter ignores keys (autoset, auto-correction or zero measurement running, until its last setting is
written, or a screenshot being saved to its drive) the job is not run and the answer is status 4. A refused
job is not kept: the host sends the request again. Values are reached by pressing the step keys until the
value matches (the selection on the scope page is moved there with key 5, as a user would). Scope
menu entries (channel on / off, probe, coupling, FFT, trigger mode / edge / source) are applied
through the menu's own handler, then the scope page is redrawn completely. Cursors -> Track and the
oscilloscope menu's Tools entries (decoders, meter box, trend, zoom, eye, Bode, capacitor ESR, UART
send, software triggers; before V1.4.22 the menu was named Decode) have no command of their own;
they are reached with KEY codes, as on the meter. UART send also has the commands 0x41 / 0x42
(section 4.5).

### 4.1 Device

| cmd | Name | Request | Answer data |
|---|---|---|---|
| 0x00 | INFO | - | protocol version (u8), capability bits (u32, below), firmware version text (16 bytes), chip UID (12 bytes), bootloader slot (u8: 0 F, 1 A, 2 B, 0xFF unknown), bootloader version (u32), application size (u32), result of the last staged update (u32: 0 none, 1 OK, 2 no file, 3 image does not match, 4 programmed image does not compare) |
| 0x01 | PING | any bytes | the same bytes |
| 0x02 | RESET | - | answer, then the meter restarts (no charging screen after a software restart) |
| 0x03 | BATTERY | - | battery level (u8, 5..100 as shown by the meter), charging flag (u8, 0: not established) |
| 0x04 | KEEP_AWAKE | on (u8) | - (auto power-off held while on, independent of DTR) |

Capability bits: 0 STATE, 1 STREAM, 2 PAGE, 3 KEY, 4 GEN_SET, 5 CAL_READ, 6 DRIVE, 7 firmware
update, 8 BATTERY, 9 KEEP_AWAKE, 10 MEM_READ, 11 DMM_*, 12 SCOPE_* settings, 13 SCOPE_WAVE,
14 SETTINGS_*, 15 SCREENSHOT, 16 FILE_*, 17 events, 18 FLASH_READ, 19 METER_LOG, 20 FLASH_ID, 21 METER_SEND, 22 TEXT_COLOUR,
23 USERCAL_*.
Firmware 1.3.0: 0x7FFFF; 1.4.8: 0x1FFFFF; 1.4.10: 0x3FFFFF; 1.4.12: 0x7FFFFF. Firmware with
USERCAL_*: 0xFFFFFF. V1.4.22 adds no capability bit (0xFFFFFF): UART_SEND / UART_REPLY are
recognised by the firmware version (older firmware answers status 1).

### 4.2 State and keys

| cmd | Name | Request | Answer data |
|---|---|---|---|
| 0x10 | STATE | - | the STATE record (4.6) |
| 0x11 | STREAM | period in ms (u16, 0 = stop) | - ; then STATE records as stream frames (cmd 0x10) at that period |
| 0x12 | PAGE | page (u8: 0 menu, 1 meter, 2 scope, 3 generator) | resulting STATE record (keys 22 / 17 / 18 / 19) |
| 0x13 | KEY | key code (u8, 1..23, table 4.7) | resulting STATE record |

PAGE and KEY hand the key to the meter's key task and answer after the key's handling has returned, so the
STATE record shows its result. While the meter ignores keys (4.0) the key is not run, not kept for later,
and the answer is status 4 (also when the key queue is full); send it again. Status 4 is also the answer
while an earlier key is still in the way: one the meter did not take in time and has not yet cleared from its
key queue, or one whose handling has not returned. A key that was taken but whose handling does not return
within 500 ms is answered with status 9.

The two bounds are elapsed time on the meter's 1 ms tick: 500 ms from the request for the meter to take the
key (else status 4), then 500 ms from the moment it took the key for the handling to return (else status 9).
The first bound is exact: the meter's key task refuses a key it reaches later, and that key does not run. While
it waits the meter serves the shared drive only when no other task is using the storage, and it starts no drive
request once a bound has passed; otherwise the host's drive request stays pending until later. A drive request
already being served when a bound passes is finished first, so the answer can be later by the length of that
one request. A host therefore waits longer than 1 s for KEY, PAGE and DRIVE (`tools/fnirsi_ctl.py`: 3 s for KEY
and PAGE, 5 s for DRIVE), and when an answer is lost, or the connection fails before it, it reads STATE before
it sends a key again: the key may have run. DRIVE disconnects the meter when it starts or ends the drive
sharing, so its answer can be cut off by that.

A key whose handling switches the meter off or restarts it (1, the power key; a reset confirmed on the meter's
menu) gets no answer: the USB connection ends first.

### 4.3 Multimeter (meter page open, else status 3)

| cmd | Name | Request | Answer data |
|---|---|---|---|
| 0x20 | DMM_FUNCTION | function (u8): 0 auto, 1 V DC, 2 V AC, 3 continuity, 4 diode, 5 resistance, 6 capacitance, 7 temperature °C, 8 temperature °F, 9 small DC current, 10 small AC current, 11 large DC current, 12 large AC current | STATE record |
| 0x21 | DMM_HOLD | on (u8) | STATE record (key 15) |
| 0x22 | DMM_RELATIVE | on (u8) | STATE record (key 7: the reading becomes value minus the reading at switch-on); status 3 where the meter refuses it (auto, diode / continuity, temperature, no reading) |

The meter's function index (0 auto, 1 voltage, 2 diode / continuity, 3 resistance, 4 capacitance,
5 temperature, 6 small current, 7 large current) is stepped with keys 14 / 13 the short way round,
the second function of an index (AC, continuity, °F) with key 4. While the meter's automatic
detection runs it ignores these keys: status 4.

### 4.4 Oscilloscope (scope page open, else status 3)

| cmd | Name | Request | Answer data |
|---|---|---|---|
| 0x30 | SCOPE_TIMEBASE | index (u8, 0..28: 10 ns .. 20 s per division, texts from SCOPE_TABLES) | STATE record |
| 0x31 | SCOPE_CHANNEL | channel (u8 0 / 1), enabled (u8), V/div step (u8 0..9), offset (s8 -100..100), coupling (u8 0 AC / 1 DC), probe (u8 0 x1 / 1 x10), FFT (u8) | STATE record; status 3 when V/div or offset differ on a channel that stays off |
| 0x32 | SCOPE_TRIGGER | source (u8 0 CH1 / 1 CH2), edge (u8 0 / 1), level (s16 -100..100), mode (u8 0 normal / 1 auto / 2 single) | STATE record; status 3 for a source change unless both channels are on (as in the menu) |
| 0x33 | SCOPE_TABLES | - | timebase count (u8, 29), V/div count (u8, 13), then the timebase texts and the V/div texts, each zero-terminated (the meter's own texts; the V/div text of a channel is entry probe × 3 + step) |
| 0x34 | SCOPE_RUN | 0 stop, 1 run | STATE record (key 15); a single shot is mode 2 + run |
| 0x35 | SCOPE_AUTOSET | - | STATE record (key 2: autoset started; the meter finishes it by itself); status 3 when nothing started (no channel on, or the low battery warning is shown) |
| 0x36 | SCOPE_WAVE | channel (u8) | channel, timebase, V/div step, probe, coupling, offset (s8), enabled, running (u8 each), start (u16), count (u16), then the 301 display samples (u8, 128 = centre line, screen row = 248 - sample), copied as one consistent set |
| 0x37 | SCOPE_AUTOCORRECT | - | STATE record (key 16: the meter's zero / offset auto-correction started); status 3 when nothing started (the low battery warning is shown) |

SCOPE_RUN, SCOPE_CHANNEL and SCOPE_TRIGGER read back what they set: status 4 when the meter did not take it.

SCOPE_CHANNEL on a channel that is off and stays off: probe, coupling and FFT are taken as on a channel that
is on; a different V/div or offset is status 3 and nothing is changed. When a SCOPE_CHANNEL command fails
after it has changed something, the meter puts the channel's fields (enabled, V/div, offset, coupling,
probe, FFT) and what changes with them (trigger level and source, selected value, key repeat) back before
it answers, and reads them all back; what did not return is tried again, three passes in all. Status 8 when
something still differs; STATE tells what the meter holds.

A low battery warning that arrives while an autoset, auto-correction or zero measurement runs does not stop
it: it finishes on the warned scope page.

A power-off (timer) while an autoset, auto-correction or zero measurement runs switches the meter off
without saving the settings page: its calibration tables are part old and part new at that moment, so the
page keeps what was saved last.

### 4.5 Signal generator

| cmd | Name | Request | Answer data |
|---|---|---|---|
| 0x40 | GEN_SET | output on (u8), waveform (u8, 0..12, the built-in waveforms; wave files cannot be selected over USB, status 2), frequency (u32 Hz, 1..50000), duty (u8 %, 0..100), amplitude (u8, 1..30 = 0.1..3.0 V) | STATE record |

The STATE record's gen.waveform is 13 + k while the k-th listed wave file (2:/Waveform) is selected.
GEN_SET is carried out in the key task (as 4.0): it answers status 4, and changes nothing, while an
open tool page drives the generator (Bode plot, capacitor ESR, UART send), or while the key task
does not take the job. Closing the tool puts the generator back as it was before.

UART send (Tools, Serial, "UART send"; status 3 while that page is not open). The generator output is
the transmit line and CH1 reads the reply. Baud rate and frame format are those of the page.

| cmd | Name | Request | Answer data |
|---|---|---|---|
| 0x41 | UART_SEND | 1..64 bytes, sent as they are; status 2 = length, 4 = a message is on its way | - |
| 0x42 | UART_REPLY | - | status 3 = the page is not open, 4 = it is not ready yet; state (u8: 0 nothing sent, 1 pending, 2 done, 3 no reply or scope not set), flags (u8, of the decoded capture: 2 starts inside a transmission, 4 cut at the end, 8 position in the stream unknown), count (u8, 0 unless done), count bytes |

The reply is decoded from one capture, at most 128 bytes; received bytes that repeat the sent
message (shared wire) are left out. A key that asks for a send, and UART_SEND, do not replace each
other: the command waiting stands.

The page reads its messages from 2:/Serial/SEND.TXT (at most 2047 bytes). The first line is
"baud format", for example "115200 8N1" (baud 1200, 2400, 4800, 9600, 19200, 31250, 38400, 57600 or
115200; data bits 5..8; parity N, E or O; stop bits 1 or 2). Up to 16 lines follow, each
"name = 01 03 FF" (hex bytes) or name = "text" (escapes \r \n \\ \"), 1..64 bytes, names of up to
15 characters. Empty lines and lines starting with # are skipped. Without the file the page sends
UART_SEND messages at 115200 8N1.

Bode plot files (key 9 on the Bode page) are 2:/Bode/BODEnnn.CSV with the header
"frequency_hz,gain_db,phase_deg,flags". Flags: 1 clipped, 2 weak signal, 4 frequency differs,
8 no cycles found.

Tool settings are kept in 2:/Settings/TOOLS.BIN and TOOLS.BAK (36 bytes each): "TOOL", version 1
(u8), body length 24 (u8), sequence number (u16), body (meter box on (u8); Bode / ESR / UART setup
(3 bytes); decoder setup (8); software trigger setup (8); eye setup (u32)), sum of all preceding
bytes (u32). A save writes the file that is not the newest valid one.

### 4.6 STATE record (50 bytes)

The record is the answer data of STATE, PAGE, KEY, the DMM / SCOPE / GEN commands and the data of
every STATE stream frame. Fields are only ever added at its end, never moved or redefined (firmware
1.3.3 to 1.4.17: 44 bytes, offsets 0..43; 1.4.18 to 1.4.21: 49 bytes; since then 50 bytes, offsets
0..48 unchanged), so the
protocol version stays 1 and no capability bit is added: a host takes the record length from the
frame (`length` - 3 - 1 status byte for an answer, `length` - 3 for a stream frame), reads the fields
it knows that lie inside that length and ignores any bytes after them.

| Offset | Field | Type | Content |
|---|---|---|---|
| 0 | page | u8 | UI page: 0 menu, 1 meter, 2 scope, 3 generator, 4 settings, 7 drive shared, 8 tool page (kind at offset 49), 9 scope menu; other values as the meter has them |
| 1 | flags | u16 | bit 0 hold, 1 relative, 2 scope running, 3 generator output on, 4 drive shared, 5 external power, 6 battery low, 7 DTR set by the host |
| 3 | battery | u8 | level 5..100 |
| 4 | dmm.function | u8 | as DMM_FUNCTION |
| 5 | dmm.value | f32 | the reading as the meter has it |
| 9 | dmm.unit | u8 | 0 none, 1 V, 2 A, 3 Ω, 4 F, 5 °C, 6 °F; from dmm.function alone (0 in auto mode), the unit shown is at 45 |
| 10 | dmm.decimals | u8 | digits after the point as shown |
| 11 | reserved | u8 | 0 |
| 12 | scope.timebase | u8 | index |
| 13 | scope.ch1 | {u8 enabled, u8 V/div step, s16 offset} | |
| 17 | scope.ch2 | same | |
| 21 | scope.trigger | {u8 source, u8 edge, s16 level, u8 mode} | |
| 26 | gen | {u8 on, u8 waveform, u32 frequency, u8 duty, u8 amplitude} | |
| 34 | time | u32 | milliseconds since the meter started |
| 38 | scope.ch1 extra | {u8 coupling, u8 probe, u8 FFT} | |
| 41 | scope.ch2 extra | same | |
| 44 | dmm.status | u8 | what the meter page shows in place of the number: 0 the reading (dmm.value with dmm.decimals), 1 "AUTO", 2 ".OL" (overload), 3 blank (no reading), 4 "CAL", 5 "PAS", 6 "Er1", 7 "Er2", 8 "Er3", 9 "ErC"; dmm.value is a reading only when this is 0 |
| 45 | dmm.shown_unit | u8 | the unit the meter page shows, in auto mode too: codes as dmm.unit (0 none, 1 V, 2 A, 3 Ω, 4 F, 5 °C, 6 °F) |
| 46 | dmm.exponent | s8 | power of 1000 of the shown unit's prefix (-3 n, -2 u, -1 m, 0 none, 1 k, 2 M): the reading in V, A, Ω, F is dmm.value × 1000^dmm.exponent; 45 and 46 are 0 when no unit is shown (or 47 is above 13) |
| 47 | dmm.unit_text | u8 | the meter's own unit text index behind 45 / 46: 0 mV, 1 V, 2 Ω, 3 kΩ, 4 MΩ, 5 nF, 6 uF, 7 mF, 8 F, 9 °C, 10 uA, 11 mA, 12 A, 13 °F; 0xFF no unit shown |
| 48 | dmm.prefix | u8 | the meter's prefix step: power of 1000 above the function's smallest unit (V: 0 mV, 1 V; Ω: 0..2 from Ω; F: 0..3 from nF; A: 0..2 from uA; temperature: 0 °C, 4 °F); for the decoded form use 45 / 46 |
| 49 | tool.kind | u8 | while page is 8: the tool shown: 0 trend view, 1 zoom view, 2 Bode plot, 3 capacitor ESR, 4 UART send, 5 eye diagram; 0 on every other page |

Bytes 44..48 are copies of the meter's own bytes (status 0x2000102D, prefix step 0x2000102F, unit
text index 0x20001030; 45 and 46 are looked up from 47 in the firmware); the meter page draws the
number or the status text and the unit text from exactly these bytes. The record is read while the
meter task may be updating them: bytes of two consecutive meter readings can be mixed in one record.

### 4.7 Key codes (KEY)

Codes as the meter's key scanner produces them (1..15 short press, 16..23 long press). The names of
the physical keys are not part of the firmware; this table gives the function on each page.

| Code | Menu | Meter | Scope | Generator | Settings |
|---|---|---|---|---|---|
| 1 | power off (saves settings) | same | same | same | same |
| 2 | | auto function | autoset | | |
| 4 | | DC/AC (or °C/°F) | other channel | | |
| 5 | | | next selection (V/div + timebase, offset, trigger level, cursors) | | |
| 7 | | relative | | | |
| 9 | | | screenshot to the drive | | |
| 10 | | | open / close the scope menu | back | back |
| 11 / 12 | | | selected value + / - (menu: item up / down) | value up / down | value up / down |
| 13 / 14 | item up / down | function back / next | timebase + / - | digit left / right | field edit |
| 15 | open item | hold | run / stop (menu: enter / apply) | next field | apply |
| 16 | | | auto-correction | | |
| 17 / 18 / 19 | meter / scope / generator page | | | | |
| 22 | | menu | menu | menu | menu |
| 23 | | | | output on / off | |

On the generator page with the waveform list selected, code 6 on a wave file asks to delete it and
code 5 asks to delete all listed wave files; in the question 15 deletes and 10 keeps, and no long
code runs a shortcut.

Long codes 16, 20, 21 and 23 on the meter page and 16, 20, 21 on the generator page can be given an
action in Settings -> Shortcuts (screenshot, relative, hold, calibration, a meter function or a
generator waveform or the trend view; by default only meter long 23 has one, the trend view). In calibration mode (Settings -> Calibration, meter page) keys
11 / 12 change the reference value, 13 / 14 the step, 15 stores the point, 7 removes the entry of the
range, 10 ends the mode; 1, 17, 18, 19 and 22 end it and act as usual; other keys do nothing.

Tools menu (oscilloscope menu, item Tools): 11 / 13 and 12 / 14 move, 15 opens a category or applies
an entry, 4 steps a setup value back, 10 goes back to the categories.

Tool pages (UI page 8; PAGE and keys 17..19 leave them): on each, 10 or 22 go back to the page it was
opened from; 1 (power), 17, 18 and 19 leave it and act from that page. A tool that changed the
channels, time base, trigger or generator puts them back.

| Kind (offset 49) | Keys on the page |
|---|---|
| 0 trend view | 15 freeze / continue, 11..14 and 5 zoom view, 7 reset the view, else clear |
| 1 zoom view | 13 / 14 zoom, 11 / 12 move, 5 axis, 7 reset, 15 run / stop the scope |
| 2 Bode plot | 15 sweep / stop, 2 through sweep, 4 gain / phase / table, 9 CSV file, 11..14, 5, 7 marker, zoom and setup |
| 3 capacitor ESR | 15 measure / stop, 2 through, 5 short, 13 / 14 series resistor |
| 4 UART send | 11 / 12 message, 15 send, 5 hex / text, 7 clear and reread the file, 13 / 14 level |
| 5 eye diagram | 13 / 14 zoom, 11 / 12 move, 5 axis, 7 view back / clear, 15 hold |

Trend view (the meter reading, CH1 and CH2 over time): opened by a long press set to it or by
Tools -> Measure -> Trend view. The scope runs with Auto trigger while it is open and gets its run
state and trigger mode back afterwards; auto shutdown does not act on it (on the other tool pages it
is held only while a sweep, measurement or UART exchange runs).

### 4.8 Settings

| cmd | Name | Request | Answer data |
|---|---|---|---|
| 0x50 | SETTINGS_GET | - | backlight (u8 25..100), sound (u8 0..10), auto shutdown (u8 0 off, 1..3 the menu's three times), startup option (u8 0..4: 0 None, 1 Multimeter, 2 Oscilloscope, 3 Signal Generator, 4 Last used), grid brightness (u8 1..10) |
| 0x51 | SETTINGS_SET | the first four bytes of SETTINGS_GET, optionally followed by grid brightness (4 or 5 bytes; any other length, or a value out of range, is refused with status 2) | the settings now in effect (in RAM, backlight applied at once, the grid from the next frame on; not saved) |
| 0x52 | SETTINGS_SAVE | - | answer; then the meter writes its settings page (the same routine as when it powers off) and restarts; the port goes away and comes back. A changed TOOLS.BIN is written first; with a tool page open, the settings saved are those from before it was opened. Status 4, nothing saved and no restart, while an autoset, auto-correction or zero measurement runs (until its last setting is written), or when the key task does not take the request. Once status 0 is sent no such adjustment starts before the restart |
| 0x53 | CAL_READ | offset (u32) | total (u32), up to 256 bytes of the settings / calibration page 0x08006000..0x080067FF |
| 0x54 | USERCAL_GET | first entry (u8) | entries in the user calibration table (u8), n (u8, at most 40), n entries |
| 0x55 | USERCAL_SET | one entry (12 bytes) | - ; stored and written to the file; status 2 outside the limits, 3 while the drive is shared or without a table, 6 table full (48 entries), 5 file error |
| 0x56 | USERCAL_RESET | none (all entries) or function, sub, step, places (4 bytes, one entry) | - ; status 3 while the drive is shared or without a table, 5 file error |

User calibration is a correction applied to the meter reading: value * gain + offset. It is kept in
`2:/Settings/USERCAL.BIN`, not in the settings page; the factory calibration is not changed. Entry:
function (u8, DMM_FUNCTION code, 7 for either temperature unit), sub-function (u8), unit step (u8),
decimal places (u8 0..4), gain (f32, 0.9..1.1), offset (f32, in the shown unit, °C for temperature,
at most 1000 counts of the last place). File: "UCAL", version 1 (u8), entry count (u8), 0 (u16), the
entries, 7 shortcut bytes, 0, sum of all preceding bytes (u32).

### 4.9 Screen

| cmd | Name | Request | Answer data |
|---|---|---|---|
| 0x60 | SCREENSHOT | - | first 480 stream frames (cmd 0x60): offset (u32) + 320 bytes, half a row each, rows top to bottom, RGB565 little-endian per pixel, read back from the display; then the answer: total (u32, 153600), width (u16, 320), height (u16, 240), format (u8, 0 = RGB565). The display is not drawn while it is read, so the picture is consistent. |

### 4.10 Files and drive (drive 2:, system pictures on 3:; status 3 while the drive is shared)

| cmd | Name | Request | Answer data |
|---|---|---|---|
| 0x70 | FILE_LIST | first entry (u16), directory path (text, e.g. `2:/` or `3:/System file`) | next entry (u16, 0xFFFF = no more), then entries {size u32, attribute u8, name length u8, name} as many as fit |
| 0x71 | FILE_READ | offset (u32), path (at most 95 characters) | file size (u32), then up to 500 bytes from the offset; the file stays open while the host reads it in order (same path, next offset) and is closed at its end or by any other command |
| 0x72 | FILE_WRITE | offset (u32), total (u32), path (zero-terminated), data | - ; offset 0 creates or truncates the file; each further chunk continues at the bytes written so far; the file is closed when the total is reached; each further chunk repeats the path and total of the open transfer: a chunk naming another path (byte for byte) or total answers status 3 and writes nothing, and the open transfer goes on (the request carries no transfer number, so a later transfer of the same path and total cannot be told from an earlier one); status 2 for data longer than what remains of the total (a first chunk so rejected closes no transfer and leaves the file as it was); status 6 for a path that is neither on `2:` nor exactly `3:/System file/` + a picture number 1..199 without leading zero + `.jpg` |
| 0x73 | FILE_DELETE | path (at most 95 characters) | - (a file or an empty directory on `2:`, or a picture `3:/System file/NNN.jpg` named as for FILE_WRITE; status 5 when it is still there afterwards, 6 for any other path) |
| 0x74 | DRIVE | on (u8) | - (shares the drive with the host: UI page 7 and the configuration with mass storage; calibration mode and an open tool page are ended first and the meter box's meter link is switched off, status 4 when the key task does not take that job. Status 4 for on and for off while an autoset, auto-correction or zero measurement runs, also for off when the drive is not shared: the page and the drive stay as they are. Status 4 for off when the key queue is full, the meter ignores keys (key 17 is not run then) or an earlier key is still in the way (4.2): the drive stays shared. Status 9 for off when key 17 was taken and its handling has not returned within 500 ms) |

Paths: `2:/DIR/NAME.EXT`, long names allowed. Drive 3: holds the meter's own system files: FILE_LIST
and FILE_READ may read all of it; FILE_WRITE and FILE_DELETE may only write or delete the user-interface pictures
`3:/System file/NNN.jpg` (NNN 1..199: 1..167 the pictures the firmware draws, 168..199 the main-menu icon frames; no leading zero; baseline JPEG, what the meter's decoder accepts
is in `src/image_20.s`). Nothing else on 3: can be written or deleted: `3:/System file/9999.bin` must
stay, because at start-up its presence selects drive 2: as the USB drive (`filesystem_startup_setup`,
src/filesystem_08.s); without it the computer would get drive 3:.

While the drive is shared the host owns it: the meter writes nothing into it (its own writes to that
drive are refused) and re-reads it from the flash when it gets it back. Eject the drive on the host
before ending the sharing; a host that is cut off in the middle of its own updates can still leave
its file system inconsistent.

### 4.11 Firmware update

| cmd | Name | Request | Answer data |
|---|---|---|---|
| 0x80 | FW_BEGIN | total length (u32), CRC-32 (u32) of the image | - (creates `2:/UPDATE/APP.BIN`) |
| 0x81 | FW_DATA | offset (u32), chunk | - |
| 0x82 | FW_END | - | - (the meter checks length and CRC-32 of the staged file) |
| 0x83 | FW_INSTALL | - | answer, then the meter restarts into the bootloader, which programs the staged image only if it is still complete and correct, and starts it; refused (status 6) unless the running bootloader supports staged updates (INFO bootloader version ≥ 2) |

The host confirms the result afterwards with INFO (new firmware version, last update OK).

### 4.12 Events (type 0x04, only while DTR is set)

The cutoff for a key event is the moment its frame is placed in the meter's transmit queue. A key whose frame
is not in that queue when DTR is cleared or the session ends is not reported afterwards, also when DTR is set
again before the meter could queue it. A frame already in the queue stays there when DTR is cleared: a key
event published before the port closed can still be delivered to the next opener if its bytes had not yet
been submitted to the USB endpoint (for example while an earlier IN packet was still waiting for the host).
A bus reset or deconfiguration empties the queue.

| cmd | Event | Data |
|---|---|---|
| 0x90 | KEY_PRESSED | key code (u8), for every key the key task carries out (also those of KEY) |
| 0x91 | PAGE_CHANGED | page (u8, as in STATE) |
| 0x92 | BATTERY_LOW | level (u8); sent once when the meter enters its low-battery state (below level 6) |

### 4.13 Diagnostics

| cmd | Name | Request | Answer data |
|---|---|---|---|
| 0xF0 | MEM_READ | address (u32), length (u16, at most 256) | bytes; read-only, only internal flash 0x08000000..0x080FFFFF and the RAM words 0x20037FB0..0x20037FFF (fault record, then the bootloader words) (status 6 otherwise) |
| 0xF2 | FLASH_READ | address (u32), length (u16, 1..256), address + length at most 16 MB | bytes of the external SPI flash (drive 3: from 0, drive 2: from 0x200000); read-only |
| 0xF3 | METER_LOG | op (u8): 1 start, 0 stop, 2 read + offset (u16) | read: count (u16), then up to 256 recorded bytes from the offset. Records the bytes the multimeter chip sends to the application (USART2, 9600 baud) into a 2048-byte buffer from the allocator, until it is full or stopped; nothing is sent to the chip; status 3 for read while not recording, 5 when no buffer is free |
| 0xF4 | FLASH_ID | - | JEDEC identification of the external SPI flash (command 0x9F): manufacturer, memory type, capacity (3 bytes); read-only |
| 0xF5 | METER_SEND | m1 (u8), m0 (u8) | - ; the multimeter chip (SDIC SD7502) gets the frame AA 55 m1 m0 00 00 00 00 00 (m1+m0), through the same queue and task as the meter's own key handlers; only on the meter page (status 3 otherwise), 4 when the queue is full |
| 0xF6 | TEXT_COLOUR | colour (u16, RGB565) | - ; every text the firmware draws in white appears in this colour from the next redraw on; 0 = the default warm white 0xFF9A (RGB 255/240/215), 0xFFFF = pure white; not stored (back to the default after a restart) |

Fault record (MEM_READ 0x20037FB0, 48 bytes, little-endian words; `src/fault.s`): +0 magic 0xFA017EC0
when valid, +4 exception number (3: hard fault; memory management, bus and usage faults are not enabled
separately (SHCSR is left at its reset value), so they arrive as hard faults with CFSR naming the cause), +8 stacked
PC, +12 stacked LR, +16 stacked xPSR, +20 CFSR, +24 HFSR, +28 MMFAR, +32 BFAR, +36 stack pointer of the
frame, +40 current task record, +44 faults since the record was first written. The meter restarts right
after writing it; the record survives restarts, not power-off.
