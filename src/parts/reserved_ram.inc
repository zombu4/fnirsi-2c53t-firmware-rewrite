@ reserved_ram.inc - the RAM block 0x20033DC0..0x20033FBF taken out of the allocator pool, and the
@ settings record kept in the settings page at 0x130..0x13F. Shared by every source that uses them.
@
@ Why the block is free: alloc_units_body (src/heap_15.s) scans the unit table only from entry
@ 0x15CF down to entry 0, so the units 0x15D0..0x15DF are never returned: pool base 0x200083C0
@ (word 0x20001078, ram_init.s) + 0x15D0 * 32 = 0x20033DC0, up to 0x20033FBF, directly below the
@ unit table 0x20033FC0 (word 0x2000107C, ram_init.s). Their table entries stay 0 and every free
@ is bounded by `>>10 <= 0xAE`, so no free reaches them. Reset zero-fills 0x20001240..0x20036F8F
@ (rodata.s, 0x20001240 + 0x35D50), so the whole block starts as 0.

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
	.equ	V2_CH_BASE,	0x28		@ word: key mask at screen-off (0x2C..0x2F unused)

	.equ	V3,		0x20033F20	@ variables of design r3 (features F1..F4), up to 0x20033FBF:
	.equ	V3_D_OLN,	0x00		@ F1: consecutive ".OL" diode frames (saturates at 255)
	.equ	V3_D_ARM,	0x01		@ F1: 1 = next valid diode frame beeps
	.equ	V3_D_CLS,	0x02		@ F1: diode class 0 none, 1 short, 2 Schottky, 3 silicon, 4 LED / series
	.equ	V3_M_VAL,	0x03		@ F2: 1 = V3_M_LAST holds the gauge bytes last posted
	.equ	V3_M_LAST,	0x04		@ F2: 20 bytes, copy of 0x20001024..0x20001037 (to 0x17)
	.equ	V3_P_VAL,	0x18		@ F2: 1 = V3_P_LAST holds the panel bytes last posted
	.equ	V3_P_LAST,	0x19		@ F2: 21 bytes, copy of 0x20001040..0x20001054 (to 0x2D)
	.equ	V3_TRACK,	0x2E		@ F3: 1 = cursor tracking on (not saved)
	.equ	V3_SERVO,	0x2F		@ F4: 1 = servo decoder on (not saved)
	.equ	V3_S_OK,	0x30		@ F4: result valid: 0 none ("--"), 1 width only, 2 width and rate
	.equ	V3_S_WID,	0x32		@ F4: halfword, pulse width in us (rounded to the spacing)
	.equ	V3_S_RES,	0x34		@ F4: halfword, sample spacing in us
	.equ	V3_S_RATE,	0x36		@ F4: halfword, frame rate in 0.1 Hz
	.equ	V3_S_POS,	0x38		@ F4: signed halfword, position -100..+100
	.equ	V3_S_MIN,	0x3A		@ F4: halfword, smallest width since switched on (us)
	.equ	V3_S_MAX,	0x3C		@ F4: halfword, largest width since switched on (us)
	.equ	V3_S_KEY,	0x3E		@ F4: 2 * time base index + channel of the decoded ring
	.equ	V3_END,		0x3F		@ first unused offset (block ends at 0xA0)

	.equ	REC_OFF,	0x130		@ settings record in the settings page (16 bytes)
	.equ	REC_MAGIC,	0x52534332	@ "2CSR" little-endian
	.equ	REC_VERSION,	1
	.equ	REC_LENGTH,	3
	.equ	REC_CHECK,	0x5A		@ sum of the 16 bytes
	.equ	SETTINGS_PAGE,	0x08006000	@ settings page in flash (settings_53.s)
