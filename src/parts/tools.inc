@ tools.inc - the tool framework (design r5): the 512-byte tools block, the tool kinds of UI page 8 and
@ the queue codes. Shared by src/tools.s, src/meterbox.s, src/view.s and the files that call them.
@
@ The tools block is taken from the allocator at boot (tools_boot_load) and never freed; its address is the
@ word V4 + V5_PTR (reserved_ram.inc). V5_PTR = 0 (no memory at boot) reads as "no tool, no meter box".
@ The byte V4 + V5_KIND names the kind of the tool page while V4_TR_ON is 1.

	.equ	TK_TREND,	0		@ tool kinds: trend view (src/trend.s)
	.equ	TK_ZOOM,	1		@ zoom view
	.equ	TK_BODE,	2		@ Bode plot
	.equ	TK_ESR,		3		@ capacitor ESR
	.equ	TK_UART,	4		@ UART send
	.equ	TK_EYE,		5		@ eye diagram

	.equ	TKF_GEN,	1		@ kind flag: the tool owns the generator (T_GENOWN while open)
	.equ	TKF_SCOPE,	2		@ kind flag: the tool changes channels / time base: put back by
						@ tool_restore_hw when it closes

	.equ	TE_OPEN,	0		@ tool_kinds entry: open hook, r0 = page opened from (1, 2, 3)
	.equ	TE_CLOSE,	4		@ close hook (key task)
	.equ	TE_DISPLAY,	8		@ display hook, r0 = display code or 0 (display task)
	.equ	TE_KEY,		12		@ key hook, r0 = key, returns r0 = 1 consumed (key task)
	.equ	TE_FLAGS,	16		@ word of TKF_* bits
	.equ	TE_SIZE,	20		@ bytes of an entry

	.equ	T_BOX,		0x00		@ 1 = the meter box is on (saved in TOOLS.BIN)
	.equ	T_DIRTY,	0x01		@ 1 = a saved setting changed, TOOLS.BIN to be written
	.equ	T_BORROW,	0x02		@ 1 = the page byte reads 1 for a meter key handler
	.equ	T_GENOWN,	0x03		@ 1 = the open tool owns the generator
	.equ	T_NOSLEEP,	0x04		@ 1 = a tool measurement runs: no auto shutdown
	.equ	T_SNAPOK,	0x05		@ 1 = T_SNAP holds the settings from before the tool opened
	.equ	T_REST,		0x36		@ 1 from tool_open until the settings are back: saves take them
						@ from T_SNAP; still 1 with no tool open: the restore is pending
	.equ	T_RFAIL,	0x34		@ 0, else what the last restore could not put back: 1 CH1,
						@ 2 CH2, 3 trigger, 4 time base, 5 run state (tool_restore_hw)
	.equ	T_SAVES,	0x35		@ counts the TOOLS.BIN write attempts of the display task
	.equ	T_RKIND,	0x37		@ the tool to open once a pending restore is done
	.equ	T_FSEEN,	0x06		@ 1 = a meter frame arrived since the link was switched on
	.equ	T_WAIT,		0x07		@ 1 = link just switched on: the function restore waits
	.equ	T_LTICK,	0x08		@ word: tick at which meter_link_sync switched the link on
	.equ	T_FTICK,	0x0C		@ word: tick of the last meter frame
	.equ	T_PEND,		0x10		@ halfword: ticks since LINK_CODE was posted, 0 = none pending
	.equ	T_SNAP,		0x14		@ 31 bytes: settings snapshot (tool_segments, src/tools.s)
	.equ	T_VIEW,		0x40		@ view state of the open tool (src/view.s, 12 bytes)
	.equ	T_DEC,		0x50		@ 8 decoder setup bytes (decode.inc O_*, saved in TOOLS.BIN)
	.equ	T_TEXT,		0x60		@ 16 bytes: a setup value shown as text (src/tools.s)
	.equ	T_ZPTR,		0x70		@ word: block of the zoom view (src/zoom.s), 0 none
	.equ	T_TCFG,		0x80		@ word: Bode / ESR / UART setup, saved in TOOLS.BIN body bytes 9..11
						@ (stored value 0 = default): byte 0 Bode start | stop << 4, byte 1
						@ points per decade | amplitude << 2, byte 2 ESR resistor | UART level << 3
	.equ	T_MPTR,		0x84		@ word: block of Bode / ESR (src/sweep.s), 0 none
	.equ	T_UPTR,		0x88		@ word: block of UART send (src/uartsend.s), 0 none
	.equ	T_QSAVE,	0x8C		@ software trigger type kept while Bode / ESR / UART is open
	.equ	Q_TYPE,		0xC0		@ software trigger (src/trigger2.s): QT_*, 0 off (not saved)
	.equ	Q_VERDICT,	0xC1		@ 1 = the last capture was rejected
	.equ	Q_REARM,	0xC2		@ Single to be armed again: 1 code posted, 2 to be posted
	.equ	T_ACT,		0xC3		@ the open kind's hardware change, done once its block exists:
						@ 1 owed, 2 posted to the key task, 0 none (tool_job)
	.equ	Q_CFG,		0xC4		@ 8 setup bytes QF_* (saved in TOOLS.BIN), 0 = default
	.equ	QT_RUNT,	1		@ software trigger types
	.equ	QT_PULSE,	2		@ pulse width
	.equ	QT_RISE,	3		@ rise / fall time
	.equ	QT_VIDEO,	4		@ video line / field
	.equ	QF_POL,		0		@ setting: 0 positive, 1 negative
	.equ	QF_COND,	1		@ 0 any, 1 less, 2 greater, 3 inside, 4 outside
	.equ	QF_T1,		2		@ time 1, index of the 1-2-5 list 10 ns .. 1 s
	.equ	QF_T2,		3		@ time 2, the same list
	.equ	QF_LVL2,	4		@ level 2: 0..40 = -100..100 in steps of 5
	.equ	QF_STD,		5		@ video: 0 PAL, 1 NTSC
	.equ	QF_VMODE,	6		@ video: QV_*
	.equ	QF_LINE,	7		@ video: line number - 1
	.equ	QF_COUNT,	8		@ number of settings
	.equ	QV_LINE,	0		@ any line
	.equ	QV_VSYNC,	1		@ vertical sync of either field
	.equ	QV_FIELD1,	2		@ field 1
	.equ	QV_FIELD2,	3		@ field 2
	.equ	QV_NTH,		4		@ line n after the vertical sync
	.equ	CAT_TRIG,	7		@ Tools menu: the trigger setup panel (no category row)
	.equ	CAT_EYE,	8		@ Tools menu: the eye panel (opened by "Measure", "Eye")
	.equ	T_EPTR,		0xE0		@ word: block of the eye diagram (src/eye.s), 0 none
	.equ	T_ECFG,		0xE4		@ word: eye setup, saved in TOOLS.BIN: input | scale << 4,
						@ rate, value, 0 (0 = default)
	.equ	T_EFORCED,	0xE8		@ 1 = the eye page started a stopped scope
	.equ	T_EROW,		0xE9		@ the "Measure" row of "Eye", for key 10 on the eye panel
	.equ	T_ZENTRY,	0xEA		@ zoom view: run flag when it opened
	.equ	T_ZLEFT,	0xEB		@ zoom view: run flag as its key 15 left it, 0xFF = key 15 unused
	.equ	T_ZPEND,	0xEC		@ zoom view closed but the run state did not come back: the state
						@ wanted + 1 (1 stopped, 2 running), 0 = none
	.equ	T_STOPFAIL,	0xED		@ 1 = the scope did not stop after a failed restore
	.equ	T_IMAGE,	0x100		@ TOOLS.BIN image (36 bytes)
	.equ	T_VERIFY,	0x130		@ TOOLS.BIN read back (36 bytes)
	.equ	T_SEEN,		0x160		@ 23 bytes: the scope settings in RAM as a failed restore left them
	.equ	T_SEENOK,	0x177		@ 1 = T_SEEN holds such a copy
	.equ	T_EDIT,		0x178		@ 24 bytes, one per TOOLS.BIN body byte: the bits of the fields the
						@ user set since boot (each setting's writer ORs its mask)
	.equ	T_BOOTBAD,	0x190		@ 1 while a boot left a slot unread and a save still has to merge
	.equ	T_SIZE,		0x200		@ bytes of the block

	.equ	CFG_CODE,	50		@ display queue code: write TOOLS.BIN when T_DIRTY
	.equ	RESTMSG_CODE,	51		@ display queue code: say what a restore could not put back
	.equ	CLOSE_CODE,	0x85		@ key queue code: close the tool page that got no memory
	.equ	RETRY_CODE,	0x86		@ key queue code: try a pending restore, then open the tool
	.equ	MSG_BYTES,	6400		@ pixels of that message: 200 x 16 x 2
	.equ	METER_LINK_MS,	1500		@ ms from the link switched on to the meter function restore
