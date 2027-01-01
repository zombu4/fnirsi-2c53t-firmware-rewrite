@ reserved_ram.inc - the RAM block 0x200335C0..0x20033FBF taken out of the allocator pool, and the
@ settings record kept in the settings page at 0x130..0x13F. Shared by every source that uses them.
@
@ Why the block is free: alloc_units_body (src/heap_15.s) scans the unit table only from entry
@ 0x158F down to entry 0, so the units 0x1590..0x15DF are never returned: pool base 0x200083C0
@ (word 0x20001078, ram_init.s) + 0x1590 * 32 = 0x200335C0, up to 0x20033FBF, directly below the
@ unit table 0x20033FC0 (word 0x2000107C, ram_init.s). 0x200335C0..0x200339BF is the second region of
@ the kernel heap (HEAP2_LOW..HEAP2_HIGH, heap_init_free_list). 0x200339C0..0x20033DBF is the stack of the USB
@ jobs (JOB_STACK_TOP 0x20033DC0, parts/usb_ctl.inc); the variables below start at 0x20033DC0. Their table entries stay 0 and every free
@ is bounded by `>>10 <= 0xAE`, so no free reaches them. Reset zero-fills 0x20001240..0x20036F8F
@ (rodata.s, 0x20001240 + 0x35D50), so the whole block starts as 0.

	.equ	HEAP2_LOW,	0x200335C0	@ second region of the kernel heap: 1024 bytes
	.equ	HEAP2_HIGH,	0x200339C0	@ its end (= JOB_STACK_LOW); the heap's end marker is below it
	.equ	SHOT_LIST,	0x20033DC0	@ 256 bytes: screenshot numbers, ascending, at most SHOT_MAX
	.equ	SHOT_SEL,	0x20033EC0	@ 48 bytes: gallery marks, byte cursor/6, bit cursor%6
	.equ	SHOT_MAX,	254		@ list limit: the cursor step +3 (ui_keys_64.s) wraps at 255
	.equ	SHOT_PAGES,	43		@ ceil(254 / 6): mark bytes in use
	.equ	V2,		0x20033EF0	@ variables of the features of design r2 (48 bytes):
	.equ	V2_LMODE,	0x00		@ last instrument page 1/2/3 (0 = none yet)
	.equ	V2_FSAVE,	0x01		@ meter function + 1 (1..13), 0 = not loaded / none
	.equ	V2_GRIDLVL,	0x02		@ grid brightness 1..10 (0 draws as 5)
	.equ	V2_RST,		0x03		@ meter restore: 0 idle, 1 pending, 2 posted to the key task
	.equ	V2_TRIES,	0x04		@ restore attempts that failed
	.equ	V2_RST_MS,	0x06		@ halfword: ms since the restore code was posted
	.equ	V2_CH_STATE,	0x08		@ charging screen-off (charge_screen.s): 0 not started, 1 counting,
						@ 2 no CYCCNT, 3 started, CYCCNT not yet seen moving
	.equ	V2_CH_OFF,	0x09		@ 1 while the backlight is off
	.equ	V2_CH_HITS,	0x0A		@ consecutive scans that saw a new key
	.equ	V2_CH_LAST,	0x0C		@ CYCCNT at the previous pass
	.equ	V2_CH_ACC,	0x10		@ cycles not yet converted to ms
	.equ	V2_CH_MS,	0x14		@ ms idle
	.equ	V2_CH_SCAN,	0x18		@ halfword: scan state of key_matrix_mask (fn_080400b8's 0x20002D56)
	.equ	V2_CH_MAXP,	0x1C		@ longest pass in cycles (read by MEM_READ)
	.equ	V2_CH_DEMCR,	0x20		@ DEMCR at the first pass
	.equ	V2_CH_DWTC,	0x24		@ DWT_CTRL at the first pass
	.equ	V2_CH_BASE,	0x28		@ word: key mask at screen-off
	.equ	V2_ADJ,		0x2C		@ 1 from the start of autoset / auto-correction / zero measurement
						@ until the routine's last setting is written (storage.s adj_begin)
	.equ	V2_SAVING,	0x2D		@ 1 once SETTINGS_SAVE is admitted: no adjustment starts before the
						@ restart (usb_remote.s job_save_reserve)
	.equ	V2_UKEY,	0x2E		@ mailbox of the key the usb task hands to the key task (KEYIN_CODE): 0 free,
						@ 1..UK_KEYS published and not yet taken, or a UK_ state below; one queue code
						@ is outstanding at most (usb_ctl.s post_key; 0x2F unused)
	.equ	UK_KEYS,	23		@ highest key code
	.equ	UK_RUN,		0x80		@ taken: the key's handler is running; the key task frees it on return
	.equ	UK_CANCEL,	0x81		@ given up by the usb task, its queue code not yet read: the reader frees it
	.equ	UK_DROP,	0x82		@ the key task's gates dropped the code: the waiting usb task frees it

	.equ	V3,		0x20033F20	@ variables of design r3 (features F1..F4), up to 0x20033FBF:
	.equ	V3_D_OLN,	0x00		@ F1: consecutive ".OL" diode frames (saturates at 255)
	.equ	V3_D_ARM,	0x01		@ F1: 1 = next valid diode frame beeps
	.equ	V3_D_CLS,	0x02		@ F1: diode class 0 none, 1 short, 2 Schottky, 3 silicon, 4 LED / series
	.equ	V3_M_VAL,	0x03		@ F2: 1 = V3_M_LAST holds the gauge bytes last posted
	.equ	V3_M_LAST,	0x04		@ F2: 20 bytes, copy of 0x20001024..0x20001037 (to 0x17)
	.equ	V3_P_VAL,	0x18		@ F2: 1 = V3_P_LAST holds the panel bytes last posted
	.equ	V3_P_LAST,	0x19		@ F2: 21 bytes, copy of 0x20001040..0x20001054 (to 0x2D)
	.equ	V3_TRACK,	0x2E		@ F3: 1 = cursor tracking on (not saved)
	.equ	V3_SERVO,	0x2F		@ F4: decoder on: 0 none, 1 servo PWM, 2 S.Port, 3 M-Bus,
						@ 4 PROFIBUS CH1, 5 PROFIBUS CH1-CH2, 6 UART, 7 RS-485, 8 MIDI,
						@ 9 DMX512, 10 Modbus RTU, 11 Modbus ASCII, 12 1-Wire, 13 SWD,
						@ 14 I3C (decode.inc D_*; not saved)
	.equ	V3_S_OK,	0x30		@ F4: result valid: 0 none ("--"), 1 width only, 2 width and rate
	.equ	V3_S_WID,	0x32		@ F4: halfword, pulse width in us (rounded to the spacing)
	.equ	V3_S_RES,	0x34		@ F4: halfword, sample spacing in us
	.equ	V3_S_RATE,	0x36		@ F4: halfword, frame rate in 0.1 Hz
	.equ	V3_S_POS,	0x38		@ F4: signed halfword, position -100..+100
	.equ	V3_S_MIN,	0x3A		@ F4: halfword, smallest width since switched on (us)
	.equ	V3_S_MAX,	0x3C		@ F4: halfword, largest width since switched on (us)
	.equ	V3_S_KEY,	0x3E		@ F4: 2 * time base index + channel of the decoded ring
	.equ	V3_END,		0x3F		@ first unused offset (block ends at 0xA0)

	.equ	V4,		0x20033F60	@ variables of design r4, 96 bytes up to 0x20033FBF; src/usercal.s
	.equ	V4_UC_PTR,	0x00		@ word: calibration block (allocated at boot), 0 none
	.equ	V4_UC_SC,	0x04		@ 7 bytes: shortcut actions, meter 16 20 21 23, generator 16 20 21
	.equ	V4_UC_DIRTY,	0x0B		@ 1 = USERCAL.BIN to be written
	.equ	V4_UC_FRESH,	0x0C		@ 1 = this meter frame stored a new number
	.equ	V4_UC_MARK,	0x0D		@ 1 = a calibration entry corrects the shown reading
	.equ	V4_CAL,		0x0E		@ calibration mode: 0 off, 1 point 1, 2 point 2
	.equ	V4_CAL_MSG,	0x0F		@ UC_MSG_* shown in the panel
	.equ	V4_CAL_EXP,	0x10		@ editor step 10^n counts
	.equ	V4_CAL_RCNT,	0x11		@ readings in the ring, up to 8
	.equ	V4_CAL_RIDX,	0x12		@ next ring slot
	.equ	V4_CAL_OMASK,	0x14		@ halfword: key repeat mask before calibration mode
	.equ	V4_CAL_EDIT,	0x18		@ signed word: reference in counts of the last place
	.equ	V4_CAL_RKEY,	0x1C		@ key word of the readings in the ring, -1 none
	.equ	V4_CAL_PKEY,	0x20		@ key word of point 1, -1 none
	.equ	V4_CAL_RAW1,	0x24		@ f32: point 1 reading, as shown
	.equ	V4_CAL_REF1,	0x28		@ f32: point 1 reference, as shown
	.equ	V4_CAL_LAST,	0x2C		@ f32 bits: last raw reading
	.equ	V4_TR_PTR,	0x30		@ word: trend block (src/trend.s), 0 none; display task only
	.equ	V4_TR_ON,	0x34		@ 1 = the trend page is open (UI page 8)
	.equ	V4_TR_ORIGIN,	0x35		@ page it was opened from: 1, 2 or 3
	.equ	V4_TR_SUB,	0x36		@ bytes 0x20001061..63 of that page
	.equ	V4_TR_ITEM,	0x37
	.equ	V4_TR_VAL,	0x38
	.equ	V4_TR_SEEN,	0x39		@ 1 = a meter frame arrived since the page opened
	.equ	V4_TR_REPEAT,	0x3A		@ halfword: key repeat mask before the page opened
	.equ	V4_TR_FRESH,	0x3C		@ 1 = this meter frame stored a new number
	.equ	V4_TR_FROZEN,	0x3D		@ 1 = recording frozen (key 15)
	.equ	V4_TR_CMD,	0x3E		@ 1 = clear the recording (key 7)
	.equ	V4_TR_LINK,	0x3F		@ 1 = the trend switched the meter link on
	.equ	V4_TR_SESSION,	0x40		@ 1..255, counted up at every opening
	.equ	V4_TR_SAVED_A,	0x41		@ scope run flag 0x20000126 before the page opened
	.equ	V4_TR_SAVED_M,	0x42		@ trigger mode 0x2000010f before the page opened
	.equ	V4_TR_NOMEM,	0x43		@ session in which the block could not be taken
	.equ	V4_WV_CACHE,	0x44		@ word: 100 halfwords of the loaded wave file (src/wavefiles.s)
	.equ	V4_WV_NAMES,	0x48		@ word: name block, 0 none; display task only
	.equ	V4_WV_COUNT,	0x4C		@ wave files listed, 0..32
	.equ	V4_WV_LOADED,	0x4D		@ waveform (13..44) the cache holds, 0 none
	.equ	V4_WV_ASK,	0x4E		@ WV_ASK_*: delete question of the waveform list
	.equ	V4_WV_MSG,	0x4F		@ WV_MSG_* shown over the list, 0 none
	.equ	V4_WV_IDX,	0x50		@ file index to delete, WV_IDX_ALL all
	.equ	V4_DC_BUSY,	0x51		@ 1 = the display task reads the decoder block (src/decode.s)
	.equ	V4_DC_SEQ,	0x52		@ counted at every published result, bit 0 = its area
	.equ	V4_DC_EPOCH,	0x53		@ counted at every decoder selection: older results are void
	.equ	V4_DC_PTR,	0x54		@ word: decoder block, 0 none; taken and freed by the osc task
	.equ	V4_DC_NOMEM,	0x58		@ 1 = the block could not be taken since the selection
	.equ	V5_KIND,	0x59		@ tool kind of UI page 8 while V4_TR_ON is 1 (parts/tools.inc TK_*)
	.equ	V5_MENU_CAT,	0x5A		@ Tools menu category shown in the open submenu, 0 = categories
	.equ	V5_PTR,		0x5C		@ word: tools block (src/tools.s, allocated at boot), 0 none
	.equ	V4_END,		0x60		@ first unused offset (0x5B unused; the block ends at 0x60)
	.equ	WV_CODE_DELETE,	49		@ display queue code: delete the asked wave files
	.equ	WV_ASK_ONE,	1
	.equ	WV_ASK_ALL,	2
	.equ	WV_ASK_BUSY,	3
	.equ	WV_IDX_ALL,	0xFF
	.equ	WV_MSG_DRIVE,	1		@ wave list messages
	.equ	WV_MSG_BAD,	2
	.equ	WV_MSG_DELETE,	3
	.equ	WV_MSG_NOMEM,	4
	.equ	WV_MSG_READ,	5
	.equ	WV_MSG_LAST,	5
	.equ	TR_CODE_SYNC,	48		@ display queue code: trend block taken / freed / page drawn
	.equ	TR_WAIT_TICKS,	20		@ display queue wait while the trend page is open
	.equ	ACT_TREND,	31		@ shortcut action "Trend view"

	.equ	UC_CODE_DRAW,	45		@ display queue codes: calibration panel
	.equ	UC_CODE_SAVE,	46		@ write USERCAL.BIN when changed
	.equ	UC_CODE_SHOT,	47		@ save the screen as a BMP
	.equ	UC_MSG_KEYS,	0		@ calibration panel messages
	.equ	UC_MSG_WAIT,	1
	.equ	UC_MSG_STORED,	2
	.equ	UC_MSG_RANGE,	3
	.equ	UC_MSG_CHANGED,	4
	.equ	UC_MSG_CLOSE,	5
	.equ	UC_MSG_POINT1,	6
	.equ	UC_MSG_RESET,	7
	.equ	UC_MSG_FULL,	8
	.equ	UC_MSG_NONUM,	9
	.equ	UC_MSG_LAST,	9

	.equ	REC_OFF,	0x130		@ settings record in the settings page (16 bytes)
	.equ	REC_MAGIC,	0x52534332	@ "2CSR" little-endian
	.equ	REC_VERSION,	1
	.equ	REC_LENGTH,	3
	.equ	REC_CHECK,	0x5A		@ sum of the 16 bytes
	.equ	SETTINGS_PAGE,	0x08006000	@ settings page in flash (settings_53.s)
