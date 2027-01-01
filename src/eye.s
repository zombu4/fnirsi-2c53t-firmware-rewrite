@ eye.s - the eye diagram (UI page 8, tool kind TK_EYE; design r5.5 L7 with the corrections R8, R10, R21).
@ Part of the FNIRSI 2C53T firmware rewrite (hand-written Thumb-2 assembly).  The settings page 0x08006000 and
@ the calibration words are neither written nor read here.
@
@ Data: the osc task adds each complete capture (eye_capture, from acq_decoders while running and from
@ decode_single after a Single; a capture the software trigger rejected in Normal or Single reaches neither)
@ unless the block is held or being drawn.  One capture:
@   samples  volts = (code - zero) x volts per count; source CH1, CH2 (rings as they are, or both rings
@            interleaved at time base 0..3 with one channel, offsets 0x20000448 / 449 as the decoders) or
@            CH1 - CH2 (both channels on).  Zero = 128 + the signed offset byte 0x200000FC + channel.
@   edges    threshold = middle of smallest and largest sample, hysteresis = swing / 16, crossing time
@            interpolated between the two samples that straddle the threshold; swing below 12 counts: none.
@   UI       rate of the setup (decoder rate table, or value x scale), or auto = mean of the edge intervals
@            below 1.5 x the shortest; then the least-squares fit time = a + T x k, where the bit number k
@            adds up round(interval / UI) edge to edge.
@            Refused: T below 4 samples, or with a fixed rate T away from the setup's UI by more than 1/10.
@   map      150 columns (two UI) x 100 rows of u8, saturating; column from (t - a) / T + 0.5 modulo 2, so the
@            crossings lie at columns 37.5 and 112.5 and the sampling instant at column 75 (and 0).  The
@            vertical range is fixed by the first capture added (smallest and largest -/+ swing / 8).
@   jitter   edge time minus the fitted time, running mean and variance (Welford), smallest and largest.
@   levels   at every sampling instant a + T x (k + 0.5) inside the capture, value interpolated between the
@            neighbouring samples, above the threshold = level 1, else level 0; Welford per level.
@ Measures (display task):
@   UI            mean of the fitted T over the captures added
@   eye height    (mean1 - 3 sigma1) - (mean0 + 3 sigma0); 0 or less: "closed"
@   eye width     UI - 6 sigma of the edge time error; 0 or less: "closed"
@   jitter        rms = sigma of the edge time error, p-p = largest - smallest error
@   high / low    mean1 / mean0;  CAP = captures added
@   "few samples" the last capture had fewer than 8 samples per UI
@ The map and the statistics are cleared when the time base, channel mode, V/div, offsets or probes change
@ and by key 7 on an unzoomed view.
@
@ Block (EY_SIZE bytes from the allocator, published in the tools block at T_EPTR): the display task alone
@ takes it, draws from it and frees it (eye_gc); the osc task writes into a published block only and does
@ not block between reading the pointer and its last write.
@
@ Open: a stopped scope is started with Auto trigger (the held capture is replaced) and gets its run state
@ and trigger mode back at close; a running scope is left as it is.
@ Keys: 13 zoom out, 14 zoom in, 11 / 12 move, 5 other axis, 7 view back / clear, 15 hold, 10 / 22 back,
@ 1 / 17..19 leave and then act from the page it was opened from.
@ Setup (Tools menu, Measure, Eye): Input CH1 / CH2 / CH1-CH2; Rate auto, the decoder rate table, or
@ "value": Value (10..99) x Scale (x10 .. x1M) bit/s.  Saved in TOOLS.BIN.

	.syntax unified
	.arch armv7e-m
	.fpu fpv4-sp-d16
	.thumb

	.include "src/parts/reserved_ram.inc"
	.include "src/parts/tools.inc"
	.include "src/parts/usb_ctl.inc"

	.equ	RAM_BASE,	0x200000F8	@ settings block of the scope
	.equ	UI_PAGE,	0x20001060	@ the page byte
	.equ	SET_VALUE,	0x20001063	@ menu cursor byte
	.equ	TEXT_BUF,	0x20008360	@ the shared format buffer (display task)
	.equ	TICKS,		0x200062D4	@ kernel tick count, 1 ms
	.equ	CAT_MEASURE,	4		@ the Tools category "Measure"

@ the block
	.equ	EY_TAG,		0x00		@ word: (TK_EYE << 8) | session
	.equ	EY_READ,	0x04		@ 1 while the display task draws or clears
	.equ	EY_HELD,	0x05		@ 1 = held with key 15
	.equ	EY_CLR,		0x06		@ 1 = clear asked (key task), done by the display task
	.equ	EY_SEQ,		0x07		@ counts the captures seen by the osc task
	.equ	EY_DRAWN,	0x08		@ EY_SEQ of the drawing on the screen
	.equ	EY_STATUS,	0x09		@ ES_* of the last capture
	.equ	EY_FEW,		0x0A		@ 1 = the last capture had fewer than 8 samples per UI
	.equ	EY_PEAK,	0x0B		@ largest count of the map
	.equ	EY_SIG0,	0x0C		@ word: channel mode, time base, V/div of the data
	.equ	EY_SIG1,	0x10		@ word: offsets and probes of the data
	.equ	EY_TICK,	0x14		@ word: tick of the last drawing
	.equ	EY_VIEW,	0x18		@ 12 bytes: the view state of this drawing
	.equ	EY_CAPS,	0x24		@ word: captures added
	.equ	EY_L0,		0x28		@ level 0: {u32 n, f32 mean, f32 sum of squared distances}
	.equ	EY_L1,		0x34		@ level 1, same
	.equ	EY_JIT,		0x40		@ edge time error in ns, same
	.equ	EY_JMIN,	0x4C		@ f32: smallest error in ns
	.equ	EY_JMAX,	0x50		@ f32: largest error in ns
	.equ	EY_UIS,		0x54		@ fitted UI in ns, same three words
	.equ	EY_LO,		0x60		@ f32: volts of the bottom row of the map
	.equ	EY_HI,		0x64		@ f32: volts of the top row
	.equ	EY_STATS_END,	0x68		@ end of the words a clear zeroes (from EY_CAPS)
	.equ	EY_TYPE,	0x68		@ source: 0 one ring, 1 interleaved, 2 CH1 - CH2
	.equ	EY_P1,		0x6C		@ first ring
	.equ	EY_P2,		0x70		@ second ring
	.equ	EY_A1,		0x74		@ f32: code of 0 V of the first ring
	.equ	EY_A2,		0x78		@ f32: of the second
	.equ	EY_K1,		0x7C		@ f32: volts per count of the first
	.equ	EY_K2,		0x80		@ f32: of the second
	.equ	EY_N,		0x84		@ word: samples of the record
	.equ	EY_SPACE,	0x88		@ f32: ns per sample
	.equ	EY_I,		0x8C		@ edge search: next sample
	.equ	EY_LV,		0x90		@ edge search: level 0 / 1
	.equ	EY_PV,		0x94		@ edge search: sample before (f32)
	.equ	EY_CX,		0x98		@ edge search: last crossing in samples (f32)
	.equ	EY_THR,		0x9C		@ f32: threshold in volts
	.equ	EY_HY,		0xA0		@ f32: hysteresis in volts
	.equ	EY_ROWS,	0x100		@ 100 x {u8 first, u8 last screen row of a map row}, 255 hidden
	.equ	EY_MAP,		0x200		@ 150 x 100 bytes, column first: column x 100 + row (0 = top)
	.equ	EY_SIZE,	0x3CA0		@ bytes of the block
	.equ	MAP_BYTES,	15000		@ 150 x 100

	.equ	ES_OK,		0		@ added
	.equ	ES_ROLL,	1		@ roll time base
	.equ	ES_OFF,		2		@ the source channel is off
	.equ	ES_BOTH,	3		@ CH1 - CH2 needs both channels
	.equ	ES_SIGNAL,	4		@ swing below 12 counts
	.equ	ES_EDGES,	5		@ too few edges
	.equ	ES_FAST,	6		@ fewer than 4 samples per UI
	.equ	ES_RATE,	7		@ the fit does not match the rate of the setup

	.equ	STRIP_BYTES,	26880		@ 320 x 42 x 2
	.equ	STRIP_ROWS,	42		@ rows of a drawing strip
	.equ	PLOT_TOP,	18		@ first row of the plot strips
	.equ	PLOT_END,	182		@ one past the last
	.equ	PLOT_Y,		20		@ screen row of the map's top
	.equ	PLOT_H,		160		@ screen rows of the map
	.equ	PLOT_X,		10		@ screen column of the map's left edge
	.equ	PLOT_W,		300		@ screen columns of the map
	.equ	MAP_COLS,	150		@ map columns (items of the horizontal axis)
	.equ	MAP_ROWS,	100		@ map rows
	.equ	EYE_MS,		250		@ shortest time between two drawings of new captures
	.equ	C_WHITE,	0xFFFF
	.equ	C_CH1,		0xFFE0
	.equ	C_MARK,		0x07E0
	.equ	C_GRID,		0x39E7

	.section .text.eye,"ax",%progbits
	.p2align 2

@ ============================================================================
@ key task: open, close, keys
@ ============================================================================

@ ----------------------------------------------------------------------------
@ eye_open_hook - r0 = page opened from (tool_open, page 8 already set): whole map in view. A stopped scope
@ is started with Auto trigger once the map block is allocated (T_ACT, tool_job, which sets T_EFORCED) and
@ the snapshot kept; a running one keeps no snapshot, so a Single that completes under the page stays.
@ Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	eye_open_hook
	.thumb_func
	.type	eye_open_hook, %function
eye_open_hook:
	push	{r4, lr}			@ r4 = tools block
	ldr	r0, =V4 + V5_PTR		@ the pointer word
	ldr	r4, [r0]			@ the block (tool_open checked it)
	add	r0, r4, #T_VIEW			@ the view state
	bl	view_reset			@ whole map
	ldr	r0, =RAM_BASE			@ settings
	ldrb	r0, [r0, #0x2e]			@ run flag
	movs	r1, #0				@ nothing forced yet
	strb	r1, [r4, #T_EFORCED]		@ nothing to put back
	cbnz	r0, 1f				@ running
	movs	r1, #1				@ stopped: started once the map block is there
	strb	r1, [r4, #T_ACT]		@ (tool_job sets T_EFORCED)
	pop	{r4, pc}			@ done
1:	strb	r1, [r4, #T_SNAPOK]		@ running: no snapshot to copy back
	pop	{r4, pc}			@ done

@ ----------------------------------------------------------------------------
@ eye_close_hook - a scope the eye started is stopped again with its trigger mode (tool_end). eye_gc frees
@ the block. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	eye_close_hook
	.thumb_func
	.type	eye_close_hook, %function
eye_close_hook:
	ldr	r0, =V4 + V5_PTR		@ the pointer word
	ldr	r0, [r0]			@ the tools block
	cbz	r0, 9f				@ none
	ldrb	r1, [r0, #T_EFORCED]		@ started by the eye?
	cbz	r1, 9f				@ no
	movs	r1, #0				@ handled
	strb	r1, [r0, #T_EFORCED]		@ once
	b.w	trend_scope_restore		@ mode and run state back
9:	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ eye_key - r0 = key (key task, tool_key). Output: r0 = 1 consumed, 0 the key goes on. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	eye_key
	.thumb_func
	.type	eye_key, %function
eye_key:
	push	{r4, r5, r6, lr}		@ work registers
	mov	r4, r0				@ r4 = key
	ldr	r0, =UI_PAGE			@ the page byte
	ldrb	r0, [r0]			@ read it
	and	r0, r0, #0x7F			@ without the low battery bit
	cmp	r0, #8				@ still the tool page?
	beq	1f				@ yes
	bl	tool_abandon			@ changed elsewhere: close, the key passes
	b	90f				@ not consumed
1:	ldr	r0, =V4 + V5_PTR		@ the tools block
	ldr	r6, [r0]			@ r6 = tools block
	ldr	r5, [r6, #T_EPTR]		@ r5 = eye block, 0 before the first drawing
	cmp	r4, #10				@ back
	beq	2f				@ close
	cmp	r4, #22				@ main menu key
	bne	3f				@ no
2:	bl	tool_close			@ back to the page it was opened from
	b	80f				@ consumed
3:	cmp	r4, #1				@ power
	beq	4f				@ leave, then act
	cmp	r4, #17				@ page keys 17..19
	blo	5f				@ below
	cmp	r4, #19				@ up to 19
	bhi	5f				@ above
4:	bl	tool_close			@ leave
	b	90f				@ the key goes on
5:	cmp	r5, #0				@ nothing on the screen yet?
	beq	80f				@ every other key is taken
	cmp	r4, #15				@ hold / release?
	bne	6f				@ no
	ldrb	r0, [r5, #EY_HELD]		@ held
	eor	r0, r0, #1			@ the other
	strb	r0, [r5, #EY_HELD]		@ store
	b	70f				@ draw
6:	add	r0, r6, #T_VIEW			@ the view state
	mov	r1, r4				@ key
	movs	r2, #MAP_COLS			@ items
	bl	view_key			@ zoom, move, axis, reset
	cmp	r0, #1				@ changed?
	beq	70f				@ draw
	cmp	r0, #2				@ key 7 on an unzoomed view?
	bne	80f				@ nothing to draw
	movs	r0, #1				@ clear asked
	strb	r0, [r5, #EY_CLR]		@ the display task does it
70:	bl	trend_post			@ TR_CODE_SYNC: draw now
80:	movs	r0, #1				@ consumed
	pop	{r4, r5, r6, pc}		@ done
90:	movs	r0, #0				@ the key goes on
	pop	{r4, r5, r6, pc}		@ done

	.ltorg

@ ============================================================================
@ setup (Tools menu, key task and display task)
@ ============================================================================

@ ----------------------------------------------------------------------------
@ eye_menu_rows - r0 = 5 rows, r1 = the entries of the eye panel (tools.s tools_rows). Leaf.
@ ----------------------------------------------------------------------------
	.global	eye_menu_rows
	.thumb_func
	.type	eye_menu_rows, %function
eye_menu_rows:
	movs	r0, #5				@ open, input, rate, value, scale
	ldr	r1, =eye_rows			@ the entries
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ apply_eye_menu - the "Eye" row of "Measure" (key task): the eye panel at its first row; the row is kept
@ for key 10. r0 = 1 (repaint). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	apply_eye_menu
	.thumb_func
	.type	apply_eye_menu, %function
apply_eye_menu:
	ldr	r1, =SET_VALUE			@ cursor byte
	ldrb	r2, [r1]			@ the row of "Eye"
	ldr	r0, =V4 + V5_PTR		@ the block
	ldr	r0, [r0]			@ read it
	cbz	r0, 1f				@ none
	strb	r2, [r0, #T_EROW]		@ kept
1:	movs	r2, #0				@ first row
	strb	r2, [r1]			@ cursor
	ldr	r1, =V4				@ variables
	movs	r0, #CAT_EYE			@ the panel
	strb	r0, [r1, #V5_MENU_CAT]		@ shown
	movs	r0, #1				@ repaint
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ eye_menu_back - key 10 on the eye panel (tools_menu_key): "Measure" with the cursor on "Eye". Leaf;
@ changes r0..r2.
@ ----------------------------------------------------------------------------
	.global	eye_menu_back
	.thumb_func
	.type	eye_menu_back, %function
eye_menu_back:
	movs	r2, #0				@ first row without a block
	ldr	r0, =V4 + V5_PTR		@ the block
	ldr	r0, [r0]			@ read it
	cbz	r0, 1f				@ none
	ldrb	r2, [r0, #T_EROW]		@ the row kept
1:	ldr	r1, =SET_VALUE			@ cursor
	strb	r2, [r1]			@ back on "Eye"
	ldr	r1, =V4				@ variables
	movs	r0, #CAT_MEASURE		@ "Measure"
	strb	r0, [r1, #V5_MENU_CAT]		@ shown
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ apply_eye_open - the panel's first row: writes a changed setup (TOOLS.BIN) and opens the page. Output:
@ r0 = 1 the menu stays (key 4, or refused), 0 the page changed. r0 = direction. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	apply_eye_open, %function
apply_eye_open:
	push	{r4, lr}			@ keep lr
	cmp	r0, #0				@ stepping back (key 4)?
	blt	8f				@ nothing
	ldr	r0, =V4 + V5_PTR		@ the block
	ldr	r0, [r0]			@ read it
	cbz	r0, 8f				@ none
	ldrb	r0, [r0, #T_DIRTY]		@ a saved value changed?
	cbz	r0, 1f				@ no
	movs	r0, #CFG_CODE			@ write TOOLS.BIN
	bl	eye_post			@ display task
1:	movs	r0, #TK_EYE			@ the eye diagram
	bl	tool_open			@ open it
	ldr	r0, =UI_PAGE			@ page byte
	ldrb	r0, [r0]			@ read it
	and	r0, r0, #0x7F			@ without the low battery bit
	subs	r0, #9				@ zero while the menu is still shown
	clz	r0, r0				@ 32 when zero
	lsrs	r0, r0, #5			@ 1 = repaint, 0 = the page changed
	pop	{r4, pc}			@ done
8:	movs	r0, #1				@ repaint
	pop	{r4, pc}			@ done

@ eye_post - r0 = display code: into the display queue (waits). Keeps r4..r11.
	.thumb_func
	.type	eye_post, %function
eye_post:
	push	{r0, lr}			@ the code on the stack
	mov	r1, sp				@ its address
	ldr	r0, =DISPLAY_QUEUE		@ the queue
	ldr	r0, [r0]			@ handle
	mov	r2, #0xFFFFFFFF			@ wait
	bl	queue_send_timeout		@ send
	pop	{r0, pc}			@ done

@ ----------------------------------------------------------------------------
@ eye_opt_step - r0 = +1 / -1, r1 = field 0 input, 1 rate, 2 value, 3 scale: stepped with wrap and marked
@ for TOOLS.BIN. Output: r0 = 1 (repaint). The setup bytes at T_ECFG: {input | scale << 4, rate, value}.
@ Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	eye_opt_step, %function
eye_opt_step:
	push	{r4, r5}			@ work registers
	ldr	r2, =V4 + V5_PTR		@ the block
	ldr	r2, [r2]			@ read it
	cmp	r2, #0				@ none?
	beq	9f				@ nothing to keep it in
	adr	r3, eye_opt_tab			@ {byte, first bit, bits, values}
	add	r3, r3, r1, lsl #2		@ the field's entry
	ldrb	r4, [r3, #0]			@ byte of the field
	add	r4, r4, #T_ECFG			@ its offset in the block
	ldrb	r5, [r2, r4]			@ stored byte
	ldrb	r1, [r3, #1]			@ first bit
	ldrb	r12, [r3, #2]			@ bits
	lsr	r4, r5, r1			@ the field
	movs	r1, #1				@ mask of it
	lsl	r1, r1, r12			@ 1 << bits
	subs	r1, #1				@ mask
	ands	r4, r1				@ the field alone
	ldrb	r12, [r3, #3]			@ number of values
	add	r4, r4, r0			@ step
	add	r4, r4, r12			@ not below zero
	udiv	r1, r4, r12			@ quotient
	mls	r4, r12, r1, r4			@ remainder
	ldrb	r1, [r3, #2]			@ bits
	movs	r0, #1				@ mask
	lsls	r0, r1				@ 1 << bits
	subs	r0, #1				@ mask
	ldrb	r1, [r3, #1]			@ first bit
	lsls	r0, r1				@ mask in place
	bics	r5, r0				@ field cleared
	lsls	r4, r1				@ new value in place
	orrs	r5, r4				@ inserted
	ldrb	r4, [r3, #0]			@ byte of the field
	add	r4, r4, #T_ECFG			@ its offset
	strb	r5, [r2, r4]			@ store
	sub	r4, r4, #T_ECFG			@ byte of the field
	add	r4, r4, r2			@ in the block
	ldrb	r5, [r4, #T_EDIT + 20]		@ user's bits of that body byte
	orrs	r5, r0				@ with this field (r0 = mask in place)
	strb	r5, [r4, #T_EDIT + 20]		@ marked for the merge
	movs	r0, #1				@ changed
	strb	r0, [r2, #T_DIRTY]		@ to be written
9:	movs	r0, #1				@ repaint
	pop	{r4, r5}			@ restore
	bx	lr				@ done
	.p2align 2
eye_opt_tab:	@ {byte, first bit, bits, values} for input, rate, value, scale
	.byte	0, 0, 4, 3
	.byte	1, 0, 8, 23
	.byte	2, 0, 8, 90
	.byte	0, 4, 4, 6

	.macro	EYE_OPT name, field
	.thumb_func
	.type	apply_eye_\name, %function
apply_eye_\name:
	movs	r1, #\field			@ the setup field
	b	eye_opt_step			@ step it
	.endm
	EYE_OPT	input, 0
	EYE_OPT	rate, 1
	EYE_OPT	value, 2
	EYE_OPT	scale, 3

@ eye_cfg_byte - r0 = setup byte 0..2: r0 = its value (0 without a block). Leaf; changes r1.
	.thumb_func
	.type	eye_cfg_byte, %function
eye_cfg_byte:
	ldr	r1, =V4 + V5_PTR		@ the block
	ldr	r1, [r1]			@ read it
	cmp	r1, #0				@ none?
	beq	1f				@ yes
	add	r1, r1, r0			@ the byte
	ldrb	r0, [r1, #T_ECFG]		@ its value
	bx	lr				@ done
1:	movs	r0, #0				@ default
	bx	lr				@ done

@ value_eye_* - (display task) the text of a setup row.
	.thumb_func
	.type	value_eye_input, %function
value_eye_input:
	push	{r4, lr}			@ keep lr
	movs	r0, #0				@ input | scale
	bl	eye_cfg_byte			@ the byte
	and	r0, r0, #3			@ input
	ldr	r1, =eye_v_input		@ "CH1", "CH2", "CH1-CH2"
	ldr	r0, [r1, r0, lsl #2]		@ its text
	pop	{r4, pc}			@ done
	.thumb_func
	.type	value_eye_rate, %function
value_eye_rate:
	push	{r4, lr}			@ keep lr
	movs	r0, #1				@ rate byte
	bl	eye_cfg_byte			@ the byte
	cbz	r0, 1f				@ auto
	cmp	r0, #22				@ value x scale?
	beq	2f				@ yes
	ldr	r1, =dc_rate_names		@ the decoder rate texts
	subs	r0, #1				@ index
	ldr	r0, [r1, r0, lsl #2]		@ the text
	pop	{r4, pc}			@ done
1:	ldr	r0, =eye_t_auto			@ "auto"
	pop	{r4, pc}			@ done
2:	ldr	r0, =eye_t_value		@ "value"
	pop	{r4, pc}			@ done
	.thumb_func
	.type	value_eye_value, %function
value_eye_value:
	push	{r4, lr}			@ r4 = tools block
	ldr	r4, =V4 + V5_PTR		@ the block
	ldr	r4, [r4]			@ read it
	cbz	r4, 1f				@ none
	movs	r0, #2				@ value byte
	bl	eye_cfg_byte			@ the byte
	add	r2, r0, #10			@ 10..99
	add	r0, r4, #T_TEXT			@ text buffer
	ldr	r1, =eye_f_u			@ "%u"
	bl	format_to_buffer_080073b4	@ format
	add	r0, r4, #T_TEXT			@ the text
	pop	{r4, pc}			@ done
1:	ldr	r0, =eye_t_none			@ nothing
	pop	{r4, pc}			@ done
	.thumb_func
	.type	value_eye_scale, %function
value_eye_scale:
	push	{r4, lr}			@ keep lr
	movs	r0, #0				@ input | scale
	bl	eye_cfg_byte			@ the byte
	lsrs	r0, r0, #4			@ stored scale
	adds	r0, #3				@ default: x10k, as eye_ui_setup
	cmp	r0, #6				@ past x1M?
	it	hs				@ yes
	subhs	r0, r0, #6			@ wrap
	ldr	r1, =eye_v_scale		@ "x10" ..
	ldr	r0, [r1, r0, lsl #2]		@ its text
	pop	{r4, pc}			@ done

	.ltorg

@ ============================================================================
@ the samples (osc task)
@ ============================================================================

@ ----------------------------------------------------------------------------
@ eye_sample - r0 = sample index 0..N-1, r4 = eye block: s0 = volts. Leaf; changes r0..r3, s1, s2.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	eye_sample, %function
eye_sample:
	ldr	r1, [r4, #EY_TYPE]		@ source type
	cmp	r1, #1				@ interleaved?
	beq	2f				@ yes
	bhi	3f				@ difference
	ldr	r2, [r4, #EY_P1]		@ one ring
	ldrb	r0, [r2, r0]			@ the code
	vmov	s0, r0				@ as integer
	vcvt.f32.u32	s0, s0			@ as float
	vldr	s1, [r4, #EY_A1]		@ code of 0 V
	vsub.f32	s0, s0, s1		@ counts from 0 V
	vldr	s1, [r4, #EY_K1]		@ volts per count
	vmul.f32	s0, s0, s1		@ volts
	bx	lr				@ done
2:	lsrs	r3, r0, #1			@ index in a ring, carry = odd sample
	bcs	4f				@ odd: the second ring
	ldr	r2, [r4, #EY_P1]		@ even: the first
	ldrb	r0, [r2, r3]			@ the code
	vmov	s0, r0				@ as integer
	vcvt.f32.u32	s0, s0			@ as float
	vldr	s1, [r4, #EY_A1]		@ code of 0 V
	vsub.f32	s0, s0, s1		@ counts from 0 V
	vldr	s1, [r4, #EY_K1]		@ volts per count
	vmul.f32	s0, s0, s1		@ volts
	bx	lr				@ done
4:	ldr	r2, [r4, #EY_P2]		@ odd sample
	ldrb	r0, [r2, r3]			@ the code
	vmov	s0, r0				@ as integer
	vcvt.f32.u32	s0, s0			@ as float
	vldr	s1, [r4, #EY_A2]		@ code of 0 V
	vsub.f32	s0, s0, s1		@ counts from 0 V
	vldr	s1, [r4, #EY_K2]		@ volts per count
	vmul.f32	s0, s0, s1		@ volts
	bx	lr				@ done
3:	ldr	r2, [r4, #EY_P1]		@ CH1 - CH2
	ldrb	r3, [r2, r0]			@ CH1 code
	vmov	s0, r3				@ as integer
	vcvt.f32.u32	s0, s0			@ as float
	vldr	s1, [r4, #EY_A1]		@ its 0 V
	vsub.f32	s0, s0, s1		@ counts
	vldr	s1, [r4, #EY_K1]		@ volts per count
	vmul.f32	s0, s0, s1		@ CH1 volts
	ldr	r2, [r4, #EY_P2]		@ CH2
	ldrb	r3, [r2, r0]			@ its code
	vmov	s1, r3				@ as integer
	vcvt.f32.u32	s1, s1			@ as float
	vldr	s2, [r4, #EY_A2]		@ its 0 V
	vsub.f32	s1, s1, s2		@ counts
	vldr	s2, [r4, #EY_K2]		@ volts per count
	vmul.f32	s1, s1, s2		@ CH2 volts
	vsub.f32	s0, s0, s1		@ difference
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ eye_edge_start - r4 = eye block, EY_THR set: the edge search back at sample 0. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	eye_edge_start, %function
eye_edge_start:
	push	{r5, lr}			@ keep lr
	movs	r0, #0				@ sample 0
	bl	eye_sample			@ its volts
	vstr	s0, [r4, #EY_PV]		@ sample before the next one
	vldr	s1, [r4, #EY_THR]		@ threshold
	vcmp.f32	s0, s1			@ above it?
	vmrs	APSR_nzcv, fpscr		@ flags
	ite	gt				@ which side
	movgt	r0, #1				@ level 1
	movle	r0, #0				@ level 0
	str	r0, [r4, #EY_LV]		@ store
	movs	r0, #1				@ next sample
	str	r0, [r4, #EY_I]			@ store
	movs	r0, #0				@ no crossing yet
	str	r0, [r4, #EY_CX]		@ store
	pop	{r5, pc}			@ done

@ ----------------------------------------------------------------------------
@ eye_edge - r4 = eye block: the next edge. Output: r0 = 1 and s0 = its time in samples, or r0 = 0 at the
@ end of the record. A level changes when the samples pass threshold +/- hysteresis; the time is the latest
@ interpolated crossing of the threshold before that. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	eye_edge, %function
eye_edge:
	push	{r5, r6, r7, lr}		@ work registers
	ldr	r5, [r4, #EY_I]			@ r5 = sample index
	ldr	r6, [r4, #EY_N]			@ r6 = samples
1:	cmp	r5, r6				@ at the end?
	bhs	8f				@ no more edges
	mov	r0, r5				@ sample
	bl	eye_sample			@ s0 = volts
	vldr	s4, [r4, #EY_PV]		@ sample before
	vldr	s5, [r4, #EY_THR]		@ threshold
	vstr	s0, [r4, #EY_PV]		@ for the next step
	vsub.f32	s6, s4, s5		@ distance before
	vsub.f32	s7, s0, s5		@ distance now
	vmul.f32	s6, s6, s7		@ sign product
	vcmp.f32	s6, #0.0		@ opposite sides (or on it)?
	vmrs	APSR_nzcv, fpscr		@ flags
	bgt	2f				@ same side
	vsub.f32	s6, s0, s4		@ step between the samples
	vcmp.f32	s6, #0.0		@ flat?
	vmrs	APSR_nzcv, fpscr		@ flags
	beq	2f				@ no crossing in a flat step
	vsub.f32	s7, s5, s4		@ threshold from the sample before
	vdiv.f32	s7, s7, s6		@ part of a sample
	subs	r7, r5, #1			@ index of the sample before
	vmov	s6, r7				@ as integer
	vcvt.f32.u32	s6, s6			@ as float
	vadd.f32	s7, s7, s6		@ crossing time
	vstr	s7, [r4, #EY_CX]		@ the latest crossing
2:	adds	r5, #1				@ next sample
	vldr	s6, [r4, #EY_HY]		@ hysteresis
	ldr	r7, [r4, #EY_LV]		@ level
	cbnz	r7, 3f				@ high: look for the fall
	vadd.f32	s6, s5, s6		@ upper limit
	vcmp.f32	s0, s6			@ passed?
	vmrs	APSR_nzcv, fpscr		@ flags
	ble	1b				@ no
	movs	r7, #1				@ now high
	b	4f				@ edge found
3:	vsub.f32	s6, s5, s6		@ lower limit
	vcmp.f32	s0, s6			@ passed?
	vmrs	APSR_nzcv, fpscr		@ flags
	bpl	1b				@ no
	movs	r7, #0				@ now low
4:	str	r7, [r4, #EY_LV]		@ store the level
	str	r5, [r4, #EY_I]			@ next sample
	vldr	s0, [r4, #EY_CX]		@ the edge time
	movs	r0, #1				@ found
	pop	{r5, r6, r7, pc}		@ done
8:	str	r5, [r4, #EY_I]			@ stays at the end
	movs	r0, #0				@ none
	pop	{r5, r6, r7, pc}		@ done

@ ----------------------------------------------------------------------------
@ eye_welford - r0 = {u32 n, f32 mean, f32 sum of squared distances}, s0 = value. Leaf; changes r1 and
@ s1..s3.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	eye_welford, %function
eye_welford:
	ldr	r1, [r0, #0]			@ n
	adds	r1, #1				@ one more
	str	r1, [r0, #0]			@ store
	vmov	s1, r1				@ as integer
	vcvt.f32.u32	s1, s1			@ n as float
	vldr	s2, [r0, #4]			@ mean
	vsub.f32	s3, s0, s2		@ distance from the old mean
	vdiv.f32	s1, s3, s1		@ change of the mean
	vadd.f32	s2, s2, s1		@ new mean
	vstr	s2, [r0, #4]			@ store
	vsub.f32	s1, s0, s2		@ distance from the new mean
	vmul.f32	s1, s1, s3		@ product
	vldr	s2, [r0, #8]			@ sum
	vadd.f32	s2, s2, s1		@ updated
	vstr	s2, [r0, #8]			@ store
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ eye_volts - r0 = channel: s0 = volts per count, (400, 800, 2000)[step mod 3] uV x
@ 10^(step / 3 + probe) from the bytes 0x200000FA / FE. Changes r0..r3 and s1.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	eye_volts, %function
eye_volts:
	ldr	r1, =RAM_BASE			@ settings
	add	r1, r1, r0			@ per channel
	ldrb	r2, [r1, #2]			@ V/div step
	ldrb	r0, [r1, #6]			@ probe
	movs	r3, #3				@ steps per decade
	udiv	r3, r2, r3			@ decade
	add	r0, r0, r3			@ powers of ten
	add	r3, r3, r3, lsl #1		@ 3 x decade
	subs	r2, r2, r3			@ step in the decade
	adr	r3, eye_uv			@ uV per count
	ldrh	r1, [r3, r2, lsl #1]		@ of the first decade
	movs	r3, #10				@ ten
1:	cbz	r0, 2f				@ done
	muls	r1, r3, r1			@ next decade
	subs	r0, #1				@ count
	b	1b				@ more
2:	vmov	s0, r1				@ uV
	vcvt.f32.u32	s0, s0			@ as float
	ldr	r1, =0x358637BD			@ 1e-6
	vmov	s1, r1				@ factor
	vmul.f32	s0, s0, s1		@ volts
	bx	lr				@ done
	.p2align 2
eye_uv:	.short	400, 800, 2000, 0
	.ltorg

@ ----------------------------------------------------------------------------
@ eye_reset - r4 = eye block: statistics, map and marks cleared. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	eye_reset, %function
eye_reset:
	push	{lr}				@ keep lr
	sub	sp, #4				@ sp 8-byte aligned
	add	r0, r4, #EY_CAPS		@ the statistics
	movs	r1, #EY_STATS_END - EY_CAPS	@ their bytes
	bl	trend_zero			@ cleared
	add	r0, r4, #EY_MAP			@ the map
	movw	r1, #MAP_BYTES			@ its bytes
	bl	trend_zero			@ cleared
	movs	r0, #0				@ zero
	strb	r0, [r4, #EY_PEAK]		@ no count
	strb	r0, [r4, #EY_STATUS]		@ no reason
	strb	r0, [r4, #EY_FEW]		@ no warning
	add	sp, #4				@ drop
	pop	{pc}				@ done

@ ----------------------------------------------------------------------------
@ eye_prepare - r4 = eye block: the source of this capture from the settings (EY_TYPE .. EY_SPACE), the
@ data cleared first when the settings that scale it changed. Output: r0 = ES_OK or why it is refused.
@ Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	eye_prepare, %function
eye_prepare:
	push	{r5, r6, r7, r8, r9, lr}	@ six words
	ldr	r5, =RAM_BASE			@ r5 = settings
	ldrb	r6, [r5, #0x2d]			@ r6 = time base index
	movs	r0, #ES_ROLL			@ roll has no rings
	cmp	r6, #20				@ roll?
	bhs	99f				@ refused
	ldrb	r7, [r5, #0x14]			@ channel mode
	and	r7, r7, #3			@ r7 = channels on
	orr	r0, r7, r6, lsl #8		@ signature word 0
	ldrb	r1, [r5, #2]			@ V/div of channel 1
	orr	r0, r0, r1, lsl #16		@ added
	ldrb	r1, [r5, #3]			@ of channel 2
	orr	r0, r0, r1, lsl #24		@ added
	ldr	r1, [r5, #4]			@ offsets and probes
	ldr	r2, [r4, #EY_SIG0]		@ settings of the data
	ldr	r3, [r4, #EY_SIG1]		@ second word
	cmp	r0, r2				@ same settings?
	it	eq				@ and
	cmpeq	r1, r3				@ the second
	beq	1f				@ yes
	str	r0, [r4, #EY_SIG0]		@ the new ones
	str	r1, [r4, #EY_SIG1]		@ both
	bl	eye_reset			@ data of other settings is void
1:	movs	r0, #0				@ setup byte 0
	bl	eye_cfg_byte			@ input | scale
	and	r8, r0, #3			@ r8 = source
	cmp	r8, #2				@ CH1 - CH2?
	beq	2f				@ yes
	movs	r0, #ES_OFF			@ channel off
	lsr.w	r1, r7, r8			@ enable bit of the channel
	tst	r1, #1				@ on?
	beq	99f				@ no
	b	3f				@ go on
2:	movs	r0, #ES_BOTH			@ needs both
	cmp	r7, #3				@ both on?
	bne	99f				@ no
3:	addw	r1, r5, #0x5b0			@ ring 1 (0x200006a8)
	add	r2, r1, #1024			@ ring 2
	cmp	r8, #1				@ CH2?
	bne	31f				@ no
	str	r2, [r4, #EY_P1]		@ its ring
	b	32f				@ go on
31:	str	r1, [r4, #EY_P1]		@ ring 1
32:	str	r2, [r4, #EY_P2]		@ ring 2
	mov.w	r9, #1024			@ r9 = samples
	movs	r0, #0				@ one ring
	cmp	r8, #2				@ difference?
	bne	33f				@ no
	movs	r0, #2				@ a difference is never interleaved
	b	4f				@ store
33:	cmp	r6, #3				@ time base 0..3 ..
	bhi	4f				@ no
	cmp	r7, #3				@ .. with one channel: interleaved
	beq	4f				@ both channels: one ring each
	movs	r0, #1				@ interleaved
	str	r1, [r4, #EY_P1]		@ even samples from ring 1
	mov.w	r9, #2048			@ both rings
4:	str	r0, [r4, #EY_TYPE]		@ source type
	str.w	r9, [r4, #EY_N]			@ samples
	movs	r0, #4				@ ns per sample at 0..3, one channel
	cmp	r6, #3				@ fast time base?
	bhi	41f				@ table
	cmp	r7, #3				@ both channels?
	it	eq				@ yes
	moveq	r0, #8				@ 8 ns
	b	42f				@ store
41:	ldr	r1, =dc_spacing_ns		@ decode.s: ns per sample
	ldr	r0, [r1, r6, lsl #2]		@ of this index
42:	vmov	s0, r0				@ as integer
	vcvt.f32.u32	s0, s0			@ as float
	vstr	s0, [r4, #EY_SPACE]		@ store
	mov	r9, r8				@ r9 = channel of the first ring
	cmp	r9, #2				@ difference?
	it	eq				@ yes
	moveq	r9, #0				@ CH1 first
	mov	r0, r9				@ channel
	bl	eye_volts			@ volts per count
	vstr	s0, [r4, #EY_K1]		@ first ring
	vstr	s0, [r4, #EY_K2]		@ interleaved: both rings of the channel
	add	r1, r5, r9			@ per channel
	ldrsb	r0, [r1, #4]			@ vertical offset
	add	r0, r0, #128			@ code of 0 V
	vmov	s0, r0				@ as integer
	vcvt.f32.s32	s0, s0			@ as float
	vstr	s0, [r4, #EY_A1]		@ first ring
	vstr	s0, [r4, #EY_A2]		@ second ring of the same channel
	cmp	r8, #2				@ difference?
	bne	5f				@ no
	movs	r0, #1				@ channel 2
	bl	eye_volts			@ volts per count
	vstr	s0, [r4, #EY_K2]		@ second ring
	ldrsb	r0, [r5, #5]			@ offset of channel 2
	add	r0, r0, #128			@ code of 0 V
	vmov	s0, r0				@ as integer
	vcvt.f32.s32	s0, s0			@ as float
	vstr	s0, [r4, #EY_A2]		@ store
	b	7f				@ done
5:	ldr	r0, [r4, #EY_TYPE]		@ source type
	cmp	r0, #1				@ interleaved: the phase offsets, as the decoders
	bne	7f				@ no
	cmp	r7, #1				@ CH1 alone?
	bne	6f				@ no
	ldrsb	r0, [r5, #0x350]		@ byte 0x20000448: odd samples
	vmov	s0, r0				@ as integer
	vcvt.f32.s32	s0, s0			@ as float
	vldr	s1, [r4, #EY_A2]		@ zero of the odd samples
	vadd.f32	s1, s1, s0		@ with the offset
	vstr	s1, [r4, #EY_A2]		@ store
	b	7f				@ done
6:	ldrsb	r0, [r5, #0x351]		@ byte 0x20000449: even samples
	vmov	s0, r0				@ as integer
	vcvt.f32.s32	s0, s0			@ as float
	vldr	s1, [r4, #EY_A1]		@ zero of the even samples
	vadd.f32	s1, s1, s0		@ with the offset
	vstr	s1, [r4, #EY_A1]		@ store
7:	movs	r0, #ES_OK			@ ready
99:	pop	{r5, r6, r7, r8, r9, pc}	@ done

	.ltorg

@ ----------------------------------------------------------------------------
@ eye_ui_setup - r4 = eye block (EY_SPACE set): s0 = UI of the setup's rate in samples, 0 for auto.
@ Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	eye_ui_setup, %function
eye_ui_setup:
	push	{r5, r6, r7, lr}		@ work registers
	movs	r0, #1				@ rate byte
	bl	eye_cfg_byte			@ the choice
	mov	r5, r0				@ r5 = rate choice
	movs	r0, #0				@ zero
	vmov	s0, r0				@ auto: 0
	cmp	r5, #0				@ auto?
	beq	9f				@ yes
	cmp	r5, #22				@ value x scale?
	beq	2f				@ yes
	ldr	r1, =dc_bit_ns16		@ bit time x 16 in ns
	subs	r0, r5, #1			@ index
	ldr	r0, [r1, r0, lsl #2]		@ of this rate
	vmov	s0, r0				@ as integer
	vcvt.f32.u32	s0, s0			@ as float
	ldr	r0, =0x3D800000			@ 1/16
	vmov	s1, r0				@ factor
	vmul.f32	s0, s0, s1		@ ns
	b	4f				@ in samples
2:	movs	r0, #2				@ value byte
	bl	eye_cfg_byte			@ the byte
	add	r6, r0, #10			@ r6 = 10..99
	movs	r0, #0				@ input | scale
	bl	eye_cfg_byte			@ the byte
	lsrs	r0, r0, #4			@ stored scale
	adds	r0, #3				@ default: x10k
	movs	r1, #6				@ six scales
	udiv	r2, r0, r1			@ quotient
	mls	r7, r1, r2, r0			@ r7 = 0..5: x10^(r7 + 1)
	movs	r1, #10				@ ten
3:	muls	r6, r1, r6			@ x10
	subs	r7, #1				@ count
	bpl	3b				@ r7 + 1 times
	vmov	s1, r6				@ bit/s
	vcvt.f32.u32	s1, s1			@ as float
	ldr	r0, =0x4E6E6B28			@ 1e9
	vmov	s0, r0				@ ns per second
	vdiv.f32	s0, s0, s1		@ ns per bit
4:	vldr	s1, [r4, #EY_SPACE]		@ ns per sample
	vdiv.f32	s0, s0, s1		@ samples per bit
9:	pop	{r5, r6, r7, pc}		@ done

	.ltorg

@ ----------------------------------------------------------------------------
@ eye_accumulate - r0 = eye block: this capture added to the map and the statistics, or refused; EY_STATUS
@ and EY_SEQ say which. Keeps r4..r11 and s16..s31.
@ In the body: s16 UI estimate in samples, s17 time of the first edge, s18 time of the edge before,
@ s19 fitted UI T, s20 fitted time a of bit 0, s21 mean k, s22 mean t, s23 sum dk^2, s24 sum dk dt,
@ s25 bit number k, s26 smallest sample, s27 largest; r5 sample index, r6 count.
@ ----------------------------------------------------------------------------
	.global	eye_accumulate
	.thumb_func
	.type	eye_accumulate, %function
eye_accumulate:
	push	{r4, r5, r6, r7, r8, r9, r10, lr}
	vpush	{s16, s17, s18, s19, s20, s21, s22, s23, s24, s25, s26, s27}
	mov	r4, r0				@ r4 = block
	bl	eye_prepare			@ source and scaling
	cmp	r0, #ES_OK			@ usable?
	bne	98f				@ refused

@ --- range of the samples
	movs	r0, #0				@ first sample
	bl	eye_sample			@ its volts
	vmov.f32	s26, s0			@ smallest
	vmov.f32	s27, s0			@ largest
	movs	r5, #1				@ next
1:	mov	r0, r5				@ sample
	bl	eye_sample			@ volts
	vcmp.f32	s0, s26			@ smaller?
	vmrs	APSR_nzcv, fpscr		@ flags
	it	mi				@ yes
	vmovmi.f32	s26, s0			@ smallest
	vcmp.f32	s0, s27			@ larger?
	vmrs	APSR_nzcv, fpscr		@ flags
	it	gt				@ yes
	vmovgt.f32	s27, s0			@ largest
	adds	r5, #1				@ next
	ldr	r0, [r4, #EY_N]			@ samples
	cmp	r5, r0				@ all?
	blo	1b				@ more
	vldr	s0, [r4, #EY_K1]		@ volts per count
	vldr	s1, [r4, #EY_K2]		@ of the second ring
	vcmp.f32	s1, s0			@ the larger step of the two
	vmrs	APSR_nzcv, fpscr		@ flags
	it	gt				@ second larger
	vmovgt.f32	s0, s1			@ take it
	vmov.f32	s1, #12.0		@ counts
	vmul.f32	s0, s0, s1		@ smallest swing
	vsub.f32	s1, s27, s26		@ swing
	movs	r0, #ES_SIGNAL			@ too small
	vcmp.f32	s1, s0			@ enough?
	vmrs	APSR_nzcv, fpscr		@ flags
	bmi	98f				@ no
	vmov.f32	s0, #0.5		@ half
	vadd.f32	s2, s26, s27		@ sum of the ends
	vmul.f32	s2, s2, s0		@ threshold: the middle
	vstr	s2, [r4, #EY_THR]		@ store
	ldr	r0, =0x3D800000			@ 1/16
	vmov	s0, r0				@ factor
	vmul.f32	s1, s1, s0		@ hysteresis: swing / 16
	vstr	s1, [r4, #EY_HY]		@ store
	bl	eye_ui_setup			@ s0 = UI of the setup, 0 auto
	vmov.f32	s16, s0			@ estimate
	vcmp.f32	s16, #0.0		@ auto?
	vmrs	APSR_nzcv, fpscr		@ flags
	bne	20f				@ fixed rate

@ --- auto: the shortest interval between edges
	bl	eye_edge_start			@ from sample 0
	bl	eye_edge			@ first edge
	cmp	r0, #0				@ none?
	beq	97f				@ too few edges
	vmov.f32	s18, s0			@ edge before
	ldr	r0, =0x49742400			@ 1e6 samples: larger than any interval
	vmov	s26, r0				@ shortest so far (the sample range is done with)
	movs	r6, #1				@ edges
2:	bl	eye_edge			@ next edge
	cbz	r0, 3f				@ none left
	vsub.f32	s1, s0, s18		@ interval
	vmov.f32	s18, s0			@ edge before
	vcmp.f32	s1, s26			@ shorter?
	vmrs	APSR_nzcv, fpscr		@ flags
	it	mi				@ yes
	vmovmi.f32	s26, s1			@ shortest
	adds	r6, #1				@ count
	b	2b				@ more
3:	cmp	r6, #3				@ three edges?
	blo	97f				@ no
	vmov.f32	s1, #1.5		@ factor
	vmul.f32	s26, s26, s1		@ limit of a single bit
	movs	r0, #0				@ zero
	vmov	s27, r0				@ sum of the single intervals
	movs	r6, #0				@ their count
	bl	eye_edge_start			@ again
	bl	eye_edge			@ first edge
	vmov.f32	s18, s0			@ edge before
4:	bl	eye_edge			@ next edge
	cbz	r0, 5f				@ none left
	vsub.f32	s1, s0, s18		@ interval
	vmov.f32	s18, s0			@ edge before
	vcmp.f32	s1, s26			@ a single bit?
	vmrs	APSR_nzcv, fpscr		@ flags
	bpl	4b				@ no
	vadd.f32	s27, s27, s1		@ sum
	adds	r6, #1				@ count
	b	4b				@ more
5:	vmov	s0, r6				@ count
	vcvt.f32.u32	s0, s0			@ as float
	vdiv.f32	s16, s27, s0		@ UI estimate: their mean

20:	movs	r0, #ES_FAST			@ too fast
	vmov.f32	s0, #4.0		@ samples per bit
	vcmp.f32	s16, s0			@ 4 at least
	vmrs	APSR_nzcv, fpscr		@ flags
	bmi	98f				@ no

@ --- least-squares fit of time against bit number
	bl	eye_edge_start			@ from sample 0
	bl	eye_edge			@ first edge
	cmp	r0, #0				@ none?
	beq	97f				@ too few
	vmov.f32	s17, s0			@ first edge
	vmov.f32	s18, s0			@ edge before
	movs	r0, #0				@ zero
	vmov	s21, r0				@ mean k
	vmov	s22, r0				@ mean t (from the first edge)
	vmov	s23, r0				@ sum dk^2
	vmov	s24, r0				@ sum dk dt
	vmov	s25, r0				@ k
	movs	r6, #1				@ edges
6:	bl	eye_edge			@ next edge
	cmp	r0, #0				@ none left?
	beq	7f				@ finish
	vsub.f32	s1, s0, s18		@ interval
	vmov.f32	s18, s0			@ edge before
	vdiv.f32	s1, s1, s16		@ in UI
	vmov.f32	s2, #0.5		@ half
	vadd.f32	s1, s1, s2		@ for rounding
	vcvt.u32.f32	s1, s1			@ rounded bits
	vcvt.f32.u32	s1, s1			@ as float
	vadd.f32	s25, s25, s1		@ bit number
	vsub.f32	s2, s0, s17		@ t from the first edge
	adds	r6, #1				@ n
	vmov	s3, r6				@ as integer
	vcvt.f32.u32	s3, s3			@ as float
	vsub.f32	s4, s25, s21		@ dk
	vdiv.f32	s5, s4, s3		@ dk / n
	vadd.f32	s21, s21, s5		@ new mean k
	vsub.f32	s5, s2, s22		@ dt
	vdiv.f32	s6, s5, s3		@ dt / n
	vadd.f32	s22, s22, s6		@ new mean t
	vsub.f32	s6, s25, s21		@ k from the new mean
	vmla.f32	s23, s4, s6		@ sum dk^2
	vsub.f32	s6, s2, s22		@ t from the new mean
	vmla.f32	s24, s4, s6		@ sum dk dt
	b	6b				@ more
7:	cmp	r6, #3				@ three edges?
	blo	97f				@ no
	vcmp.f32	s23, #0.0		@ all in one bit?
	vmrs	APSR_nzcv, fpscr		@ flags
	beq	97f				@ no slope
	vdiv.f32	s19, s24, s23		@ T
	movs	r0, #1				@ rate byte
	bl	eye_cfg_byte			@ auto or fixed
	cbz	r0, 8f				@ auto
	vsub.f32	s0, s19, s16		@ fitted against the setup
	vabs.f32	s0, s0			@ distance
	vmov.f32	s1, #10.0		@ ten
	vmul.f32	s0, s0, s1		@ times ten
	movs	r0, #ES_RATE			@ does not fit
	vcmp.f32	s0, s16			@ more than 1/10 away?
	vmrs	APSR_nzcv, fpscr		@ flags
	bgt	98f				@ yes
8:	movs	r0, #ES_FAST			@ too fast
	vmov.f32	s0, #4.0		@ samples per bit
	vcmp.f32	s19, s0			@ the fit: 4 at least
	vmrs	APSR_nzcv, fpscr		@ flags
	bmi	98f				@ no
	vmls.f32	s22, s19, s21		@ a = mean t - T x mean k
	vadd.f32	s20, s22, s17		@ in samples of the record

@ --- the vertical range from the first capture added
	ldr	r0, [r4, #EY_CAPS]		@ captures added
	cbnz	r0, 9f				@ the range stands
	vldr	s0, [r4, #EY_HY]		@ swing / 16
	vadd.f32	s0, s0, s0		@ margin: swing / 8
	vldr	s1, [r4, #EY_THR]		@ middle
	vldr	s2, [r4, #EY_HY]		@ swing / 16
	vmov.f32	s3, #8.0		@ factor
	vmul.f32	s2, s2, s3		@ swing / 2
	vsub.f32	s3, s1, s2		@ smallest sample
	vsub.f32	s3, s3, s0		@ less the margin
	vstr	s3, [r4, #EY_LO]		@ bottom of the map
	vadd.f32	s3, s1, s2		@ largest sample
	vadd.f32	s3, s3, s0		@ plus the margin
	vstr	s3, [r4, #EY_HI]		@ top of the map

@ --- jitter: every edge against the fitted time
9:	bl	eye_edge_start			@ from sample 0
	bl	eye_edge			@ first edge
	vmov.f32	s18, s0			@ edge before
	movs	r0, #0				@ zero
	vmov	s25, r0				@ k of the first edge
10:	vmov.f32	s1, s20			@ a
	vmla.f32	s1, s25, s19		@ a + T k
	vsub.f32	s1, s0, s1		@ error in samples
	vldr	s2, [r4, #EY_SPACE]		@ ns per sample
	vmul.f32	s0, s1, s2		@ error in ns
	add	r0, r4, #EY_JIT			@ its statistics
	bl	eye_welford			@ added
	ldr	r0, [r4, #EY_JIT]		@ n
	cmp	r0, #1				@ the first error?
	bne	11f				@ no
	vstr	s0, [r4, #EY_JMIN]		@ smallest
	vstr	s0, [r4, #EY_JMAX]		@ largest
11:	vldr	s1, [r4, #EY_JMIN]		@ smallest so far
	vcmp.f32	s0, s1			@ smaller?
	vmrs	APSR_nzcv, fpscr		@ flags
	it	mi				@ yes
	vstrmi	s0, [r4, #EY_JMIN]		@ store
	vldr	s1, [r4, #EY_JMAX]		@ largest so far
	vcmp.f32	s0, s1			@ larger?
	vmrs	APSR_nzcv, fpscr		@ flags
	it	gt				@ yes
	vstrgt	s0, [r4, #EY_JMAX]		@ store
	bl	eye_edge			@ next edge
	cbz	r0, 12f				@ none left
	vsub.f32	s1, s0, s18		@ interval
	vmov.f32	s18, s0			@ edge before
	vdiv.f32	s1, s1, s16		@ in UI, as in the fit
	vmov.f32	s2, #0.5		@ half
	vadd.f32	s1, s1, s2		@ for rounding
	vcvt.u32.f32	s1, s1			@ rounded bits
	vcvt.f32.u32	s1, s1			@ as float
	vadd.f32	s25, s25, s1		@ bit number
	b	10b				@ next error

@ --- the map: every sample at its phase
12:	movs	r5, #0				@ sample
13:	mov	r0, r5				@ sample
	bl	eye_sample			@ s0 = volts
	vmov	s1, r5				@ index
	vcvt.f32.u32	s1, s1			@ as float
	vsub.f32	s1, s1, s20		@ from bit 0
	vdiv.f32	s1, s1, s19		@ bit time
	vmov.f32	s2, #0.5		@ half
	vadd.f32	s1, s1, s2		@ crossings at .5
	vmul.f32	s3, s1, s2		@ halved
	vcvt.s32.f32	s4, s3			@ toward zero
	vcvt.f32.s32	s4, s4			@ as float
	vcmp.f32	s4, s3			@ rounded up?
	vmrs	APSR_nzcv, fpscr		@ flags
	vmov.f32	s5, #1.0		@ one
	it	gt				@ yes
	vsubgt.f32	s4, s4, s5		@ floor
	vadd.f32	s4, s4, s4		@ twice the floor
	vsub.f32	s1, s1, s4		@ 0 .. 2
	ldr	r0, =0x42960000			@ 75 columns per UI
	vmov	s3, r0				@ factor
	vmul.f32	s1, s1, s3		@ column
	vcvt.u32.f32	s1, s1			@ whole
	vmov	r6, s1				@ column
	cmp	r6, #MAP_COLS - 1		@ past the map?
	it	hi				@ yes
	movhi	r6, #MAP_COLS - 1		@ last column
	vldr	s2, [r4, #EY_HI]		@ top volts
	vldr	s3, [r4, #EY_LO]		@ bottom volts
	vsub.f32	s1, s2, s0		@ below the top
	vsub.f32	s2, s2, s3		@ range
	vdiv.f32	s1, s1, s2		@ part of the range
	ldr	r0, =0x42C80000			@ 100 rows
	vmov	s3, r0				@ factor
	vmul.f32	s1, s1, s3		@ row
	vcvt.u32.f32	s1, s1			@ above the top: 0
	vmov	r7, s1				@ row
	cmp	r7, #MAP_ROWS - 1		@ below the map?
	it	hi				@ yes
	movhi	r7, #MAP_ROWS - 1		@ last row
	movs	r0, #MAP_ROWS			@ rows of a column
	mla	r7, r6, r0, r7			@ column x 100 + row
	add	r7, r7, r4			@ in the block
	ldrb	r0, [r7, #EY_MAP]		@ count
	cmp	r0, #255			@ full?
	beq	14f				@ it stays
	adds	r0, #1				@ one more
	strb	r0, [r7, #EY_MAP]		@ store
	ldrb	r1, [r4, #EY_PEAK]		@ largest count
	cmp	r0, r1				@ new peak?
	it	hi				@ yes
	strbhi	r0, [r4, #EY_PEAK]		@ store
14:	adds	r5, #1				@ next sample
	ldr	r0, [r4, #EY_N]			@ samples
	cmp	r5, r0				@ all?
	blo	13b				@ more

@ --- levels at the sampling instants a + T (k + 1/2)
	vdiv.f32	s0, s20, s19		@ a / T
	vmov.f32	s1, #0.5		@ half
	vadd.f32	s0, s0, s1		@ a / T + 1/2
	vneg.f32	s0, s0			@ first k with a + T (k + 1/2) >= 0
	vcvt.s32.f32	s25, s0			@ toward zero
	vcvt.f32.s32	s25, s25		@ as float
	vcmp.f32	s25, s0			@ below it?
	vmrs	APSR_nzcv, fpscr		@ flags
	vmov.f32	s1, #1.0		@ one
	it	mi				@ yes
	vaddmi.f32	s25, s25, s1		@ round up
	ldr	r0, [r4, #EY_N]			@ samples
	subs	r0, #1				@ last index
	vmov	s26, r0				@ as integer
	vcvt.f32.u32	s26, s26		@ last sample
15:	vmov.f32	s0, #0.5		@ half
	vadd.f32	s0, s25, s0		@ k + 1/2
	vmul.f32	s0, s0, s19		@ x T
	vadd.f32	s27, s0, s20		@ instant in samples
	vcmp.f32	s27, s26		@ past the record?
	vmrs	APSR_nzcv, fpscr		@ flags
	bgt	17f				@ done
	vcvt.u32.f32	s0, s27			@ sample before (negative instants give 0)
	vmov	r5, s0				@ index
	ldr	r0, [r4, #EY_N]			@ samples
	subs	r0, #2				@ last pair
	cmp	r5, r0				@ past it?
	it	hi				@ yes
	movhi	r5, r0				@ the last pair
	vmov	s0, r5				@ index
	vcvt.f32.u32	s0, s0			@ as float
	vsub.f32	s24, s27, s0		@ part of a sample (the fit's sums are done with)
	mov	r0, r5				@ sample before
	bl	eye_sample			@ its volts
	vmov.f32	s23, s0			@ keep
	adds	r0, r5, #1			@ sample after
	bl	eye_sample			@ its volts
	vsub.f32	s0, s0, s23		@ step
	vmla.f32	s23, s0, s24		@ interpolated value
	vldr	s1, [r4, #EY_THR]		@ threshold
	add	r0, r4, #EY_L0			@ level 0
	vcmp.f32	s23, s1			@ above?
	vmrs	APSR_nzcv, fpscr		@ flags
	it	gt				@ yes
	addgt	r0, r4, #EY_L1			@ level 1
	vmov.f32	s0, s23			@ the value
	bl	eye_welford			@ added
	vmov.f32	s0, #1.0		@ one
	vadd.f32	s25, s25, s0		@ next bit
	b	15b				@ next instant

17:	vldr	s0, [r4, #EY_SPACE]		@ ns per sample
	vmul.f32	s0, s0, s19		@ T in ns
	add	r0, r4, #EY_UIS			@ its statistics
	bl	eye_welford			@ added
	vmov.f32	s0, #8.0		@ samples per bit
	movs	r0, #0				@ enough
	vcmp.f32	s19, s0			@ fewer than 8?
	vmrs	APSR_nzcv, fpscr		@ flags
	it	mi				@ yes
	movmi	r0, #1				@ few samples per bit
	strb	r0, [r4, #EY_FEW]		@ store
	ldr	r0, [r4, #EY_CAPS]		@ captures
	adds	r0, #1				@ one more
	str	r0, [r4, #EY_CAPS]		@ store
	movs	r0, #ES_OK			@ added
	b	98f				@ leave
97:	movs	r0, #ES_EDGES			@ too few edges
98:	strb	r0, [r4, #EY_STATUS]		@ result of this capture
	ldrb	r0, [r4, #EY_SEQ]		@ captures seen
	adds	r0, #1				@ one more
	strb	r0, [r4, #EY_SEQ]		@ new data to draw
	vpop	{s16, s17, s18, s19, s20, s21, s22, s23, s24, s25, s26, s27}
	pop	{r4, r5, r6, r7, r8, r9, r10, pc}

	.ltorg

@ ----------------------------------------------------------------------------
@ eye_capture - osc task, on a complete acquisition: adds it to the published block. Nothing while the
@ block is held, being drawn or waiting to be cleared. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	eye_capture
	.thumb_func
	.type	eye_capture, %function
eye_capture:
	ldr	r0, =V4				@ the variables
	ldrb	r1, [r0, #V4_TR_ON]		@ tool page open?
	cmp	r1, #0				@ closed
	beq	9f				@ nothing
	ldrb	r1, [r0, #V5_KIND]		@ which tool
	cmp	r1, #TK_EYE			@ the eye?
	bne	9f				@ no
	ldr	r0, [r0, #V5_PTR]		@ the tools block
	cmp	r0, #0				@ none?
	beq	9f				@ nothing
	ldr	r0, [r0, #T_EPTR]		@ the eye block
	cmp	r0, #0				@ not yet taken?
	beq	9f				@ nothing
	ldrb	r1, [r0, #EY_READ]		@ being drawn?
	ldrb	r2, [r0, #EY_HELD]		@ held?
	ldrb	r3, [r0, #EY_CLR]		@ about to be cleared?
	orrs	r1, r2				@ either
	orrs	r1, r3				@ any
	bne	9f				@ this capture is skipped
	b.w	eye_accumulate			@ add it
9:	bx	lr				@ done

	.ltorg

@ ============================================================================
@ display task
@ ============================================================================

@ ----------------------------------------------------------------------------
@ eye_gc - display task (tool_display): frees the block once the eye page it belongs to is closed.
@ Changes r0..r3, r12 and the flags; keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	eye_gc
	.thumb_func
	.type	eye_gc, %function
eye_gc:
	ldr	r1, =V4				@ the variables
	ldr	r2, [r1, #V5_PTR]		@ the tools block
	cmp	r2, #0				@ none?
	beq	9f				@ nothing
	ldr	r0, [r2, #T_EPTR]		@ the eye block
	cmp	r0, #0				@ none?
	beq	9f				@ nothing
	ldrb	r3, [r1, #V4_TR_ON]		@ tool page open?
	cmp	r3, #0				@ closed
	beq	1f				@ free it
	ldrb	r3, [r1, #V4_TR_SESSION]	@ the session
	orr	r3, r3, #TK_EYE << 8		@ tag of a block of this visit
	ldrb	r1, [r1, #V5_KIND]		@ the kind open
	cmp	r1, #TK_EYE			@ the eye?
	bne	1f				@ another tool: free it
	ldr	r1, [r0, #EY_TAG]		@ the block's tag
	cmp	r1, r3				@ this visit?
	beq	9f				@ keep it
1:	mrs	r1, primask			@ unpublish first
	cpsid	i				@ hold the osc task off
	movs	r3, #0				@ no block
	str	r3, [r2, #T_EPTR]		@ gone for the osc task
	msr	primask, r1			@ interrupts as before
	b.w	free_units_of_32_bytes		@ back to the allocator
9:	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ eye_display - r0 = TR_CODE_SYNC (draw now) or 0 (frame timer), display task. Takes the block once
@ ("no memory" when that fails), draws on TR_CODE_SYNC and, for a new capture, every EYE_MS.
@ Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	eye_display
	.thumb_func
	.type	eye_display, %function
eye_display:
	push	{r4, r5, r6, r7, r8, lr}	@ six words
	mov	r8, r0				@ r8 = draw now
	ldr	r0, =UI_PAGE			@ the page byte
	ldrb	r0, [r0]			@ read it
	and	r0, r0, #0x7F			@ without the low battery bit
	cmp	r0, #8				@ the tool page?
	bne	9f				@ no
	ldr	r5, =V4				@ r5 = variables
	ldr	r4, [r5, #V5_PTR]		@ r4 = tools block
	cmp	r4, #0				@ none?
	beq	9f				@ nothing
	ldr	r6, [r4, #T_EPTR]		@ r6 = eye block
	cmp	r6, #0				@ taken?
	bne	3f				@ yes
	ldrb	r7, [r5, #V4_TR_SESSION]	@ r7 = session
	ldrb	r0, [r5, #V4_TR_NOMEM]		@ refused in
	cmp	r0, r7				@ this visit?
	beq	9f				@ said already
	movw	r0, #EY_SIZE			@ the block
	bl	alloc_units_of_32_bytes		@ from the allocator
	mov	r6, r0				@ r6 = block
	cmp	r0, #0				@ no memory?
	bne	1f				@ got it
	strb	r7, [r5, #V4_TR_NOMEM]		@ note the visit
	bl	trend_nomem			@ say so
	b	9f				@ done
1:	movw	r1, #EY_SIZE			@ all of it
	bl	trend_zero			@ cleared
	orr	r0, r7, #TK_EYE << 8		@ tag
	str	r0, [r6, #EY_TAG]		@ of this visit
	dmb					@ the contents before the pointer
	str	r6, [r4, #T_EPTR]		@ published
	mov	r8, #1				@ draw now
3:	ldr	r0, =TICKS			@ now
	ldr	r7, [r0]			@ r7 = tick
	cmp	r8, #0				@ asked to draw?
	bne	4f				@ yes
	ldrb	r0, [r6, #EY_SEQ]		@ captures seen
	ldrb	r1, [r6, #EY_DRAWN]		@ drawn
	cmp	r0, r1				@ anything new?
	beq	9f				@ no
	ldr	r0, [r6, #EY_TICK]		@ last drawing
	subs	r0, r7, r0			@ age
	cmp	r0, #EYE_MS			@ too soon?
	blo	9f				@ next frame
4:	str	r7, [r6, #EY_TICK]		@ drawn at
	movs	r0, #1				@ reading
	strb	r0, [r6, #EY_READ]		@ the osc task leaves the block alone
	dmb					@ before the first read
	ldrb	r0, [r6, #EY_CLR]		@ clear asked?
	cbz	r0, 5f				@ no
	push	{r4, r6}			@ keep the tools block
	mov	r4, r6				@ eye block
	bl	eye_reset			@ map and statistics empty
	pop	{r4, r6}			@ back
	movs	r0, #0				@ done
	strb	r0, [r6, #EY_CLR]		@ the osc task adds again
5:	ldrb	r0, [r6, #EY_SEQ]		@ this state
	strb	r0, [r6, #EY_DRAWN]		@ is drawn
	ldr	r0, [r4, #T_VIEW]		@ the view state: one set for the drawing
	str	r0, [r6, #EY_VIEW]		@ zooms and axis
	ldr	r0, [r4, #T_VIEW + 4]		@ position
	str	r0, [r6, #EY_VIEW + 4]		@ copy
	ldr	r0, [r4, #T_VIEW + 8]		@ centre
	str	r0, [r6, #EY_VIEW + 8]		@ copy
	mov	r0, r6				@ the block
	bl	eye_draw			@ the page
	dmb					@ after the last read
	movs	r0, #0				@ done
	strb	r0, [r6, #EY_READ]		@ the osc task may write again
9:	pop	{r4, r5, r6, r7, r8, pc}	@ done

	.ltorg

@ ----------------------------------------------------------------------------
@ eye_row_table - r4 = eye block: for every map row its first and last screen row in the view (255 in
@ the first byte: not visible). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	eye_row_table, %function
eye_row_table:
	push	{r5, r6, r7, r8, r9, lr}	@ six words
	movs	r5, #0				@ r5 = map row
1:	movs	r0, #MAP_ROWS			@ value of the row's upper edge
	subs	r0, r0, r5			@ 100 - row
	bl	eye_map_row			@ r0 = screen row, r1 = inside
	mov	r6, r0				@ first
	mov	r7, r1				@ inside
	movs	r0, #MAP_ROWS - 1		@ lower edge
	subs	r0, r0, r5			@ 99 - row
	bl	eye_map_row			@ screen row, inside
	mov	r8, r0				@ last
	orrs	r7, r1				@ either edge inside?
	bne	2f				@ yes
	cmp	r6, r8				@ both clamped to the same side?
	bne	2f				@ no: the row covers the screen
	movs	r6, #255			@ hidden
	movs	r8, #255			@ hidden
	b	3f				@ store
2:	cmp	r8, r6				@ more than one screen row?
	it	hi				@ yes
	subhi	r8, r8, #1			@ the next row starts there
3:	add	r0, r4, r5, lsl #1		@ entry of the row
	strb	r6, [r0, #EY_ROWS]		@ first
	strb	r8, [r0, #EY_ROWS + 1]		@ last
	adds	r5, #1				@ next row
	cmp	r5, #MAP_ROWS			@ all?
	blo	1b				@ more
	pop	{r5, r6, r7, r8, r9, pc}	@ done

@ eye_map_row - r0 = value 0..100 (row units from the bottom), r4 = block: view_row on PLOT_H rows.
	.thumb_func
	.type	eye_map_row, %function
eye_map_row:
	vmov	s0, r0				@ value
	vcvt.f32.u32	s0, s0			@ as float
	movs	r0, #0				@ zero
	vmov	s1, r0				@ lowest
	ldr	r0, =0x42C80000			@ 100
	vmov	s2, r0				@ highest
	add	r0, r4, #EY_VIEW		@ view state
	movs	r1, #PLOT_H			@ screen rows
	b.w	view_row			@ map it

	.ltorg

@ ----------------------------------------------------------------------------
@ eye_strip - r4 = eye block, r6 = buffer, r10 = first screen row, r11 = rows: the marks of the sampling
@ instant and the crossings, then the map. A screen column shows the largest count of its map columns.
@ Colours by count against the peak: up to 1/16 blue, 1/8 cyan, 1/4 green, 1/2 yellow, more red.
@ Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	eye_strip, %function
eye_strip:
	push	{r4, r5, r6, r7, r8, r9, r10, r11, lr}
	sub	sp, #12				@ [sp] first, [sp,#4] last map column; sp 8-byte aligned
	movs	r5, #0				@ mark index
1:	adr	r0, eye_marks			@ their map columns
	ldrb	r2, [r0, r5]			@ map column of the mark
	add	r0, r4, #EY_VIEW		@ view
	movs	r1, #MAP_COLS			@ items
	movw	r3, #PLOT_W			@ screen columns
	bl	view_column_of			@ its screen column
	movw	r1, #PLOT_W - 1			@ last column
	cmp	r0, r1				@ outside (also left)?
	bhi	4f				@ yes
	adds	r7, r0, #PLOT_X			@ screen x
	movw	r9, #C_GRID			@ grey
	movs	r8, #PLOT_Y			@ top
2:	sub	r0, r8, r10			@ row in the strip
	cmp	r0, r11				@ outside?
	bhs	3f				@ yes
	movw	r1, #320			@ width
	mla	r0, r0, r1, r7			@ pixel index
	strh	r9, [r6, r0, lsl #1]		@ the dot
3:	add	r8, r8, #4			@ dotted
	cmp	r8, #PLOT_Y + PLOT_H		@ to the bottom
	blo	2b				@ more
4:	adds	r5, #1				@ next mark
	cmp	r5, #3				@ all three
	blo	1b				@ more
	movs	r5, #0				@ r5 = screen column
10:	add	r0, r4, #EY_VIEW		@ view
	movs	r1, #MAP_COLS			@ items
	mov	r2, r5				@ column
	movw	r3, #PLOT_W			@ screen columns
	bl	view_columns			@ r0 = first map column, r1 = last
	str	r0, [sp, #0]			@ keep
	str	r1, [sp, #4]			@ keep
	movs	r7, #0				@ r7 = map row
11:	add	r0, r4, r7, lsl #1		@ entry of the row
	ldrb	r1, [r0, #EY_ROWS]		@ first screen row
	cmp	r1, #255			@ hidden?
	beq	19f				@ yes
	ldrb	r2, [r0, #EY_ROWS + 1]		@ last
	adds	r1, #PLOT_Y			@ on the screen
	adds	r2, #PLOT_Y			@ on the screen
	add	r3, r10, r11			@ end of the strip
	cmp	r1, r3				@ below it?
	bge	19f				@ yes
	cmp	r2, r10				@ above it?
	blt	19f				@ yes
	cmp	r1, r10				@ starts above?
	it	lt				@ yes
	movlt	r1, r10				@ clipped
	subs	r3, #1				@ last row of the strip
	cmp	r2, r3				@ ends below?
	it	gt				@ yes
	movgt	r2, r3				@ clipped
	mov	r8, r1				@ r8 = first row to paint
	mov	r9, r2				@ r9 = last
	ldr	r0, [sp, #0]			@ map column
	ldr	r1, [sp, #4]			@ last one
	movs	r2, #0				@ largest count
	movs	r3, #MAP_ROWS			@ rows of a column
	mla	r12, r0, r3, r7			@ column x 100 + row
	add	r12, r12, r4			@ in the block
12:	ldrb	r3, [r12, #EY_MAP]		@ count
	cmp	r3, r2				@ larger?
	it	hi				@ yes
	movhi	r2, r3				@ keep
	add	r12, r12, #MAP_ROWS		@ next column
	adds	r0, #1				@ count
	cmp	r0, r1				@ up to the last
	bls	12b				@ more
	cmp	r2, #0				@ nothing there?
	beq	19f				@ no pixel
	ldrb	r0, [r4, #EY_PEAK]		@ peak
	movs	r3, #0x1F			@ blue
	lsls	r1, r2, #4			@ count x 16
	cmp	r1, r0				@ up to 1/16?
	bls	13f				@ paint
	movw	r3, #0x07FF			@ cyan
	lsls	r1, r2, #3			@ x 8
	cmp	r1, r0				@ up to 1/8?
	bls	13f				@ paint
	movw	r3, #0x07E0			@ green
	lsls	r1, r2, #2			@ x 4
	cmp	r1, r0				@ up to 1/4?
	bls	13f				@ paint
	movw	r3, #0xFFE0			@ yellow
	lsls	r1, r2, #1			@ x 2
	cmp	r1, r0				@ up to 1/2?
	bls	13f				@ paint
	movw	r3, #0xF800			@ red
13:	adds	r1, r5, #PLOT_X			@ screen x
14:	sub	r0, r8, r10			@ row in the strip
	movw	r2, #320			@ width
	mla	r0, r0, r2, r1			@ pixel index
	strh	r3, [r6, r0, lsl #1]		@ the pixel
	add	r8, r8, #1			@ next row
	cmp	r8, r9				@ up to the last
	ble	14b				@ more
19:	adds	r7, #1				@ next map row
	cmp	r7, #MAP_ROWS			@ all?
	blo	11b				@ more
	adds	r5, #1				@ next screen column
	movw	r0, #PLOT_W			@ all of them
	cmp	r5, r0				@ done?
	blo	10b				@ more
	add	sp, #12				@ drop
	pop	{r4, r5, r6, r7, r8, r9, r10, r11, pc}
	.p2align 2
eye_marks:	.byte	37, 75, 112, 0		@ crossing, sampling instant, crossing

	.ltorg

@ ----------------------------------------------------------------------------
@ eye_text - r0 = x, r1 = y, r2 = width, r3 = text: white line. Keeps r4..r11.
@ eye_value - s0 = value, r1 = label, r2 = unit, r3 = y << 16 | x: "label value unit" with SI prefix.
@ Both keep r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	eye_text, %function
eye_text:
	movw	r12, #C_WHITE			@ colour
	b.w	trend_text			@ draw

	.thumb_func
	.type	eye_value, %function
eye_value:
	push	{r4, lr}			@ r4 = position
	mov	r4, r3				@ keep it
	vmov	r0, s0				@ bits of the value
	movs	r3, #1				@ with prefix
	bl	trend_value			@ r0 = text
	mov	r3, r0				@ text
	uxth	r0, r4				@ x
	lsrs	r1, r4, #16			@ y
	movs	r2, #102			@ width
	bl	eye_text			@ draw
	pop	{r4, pc}			@ done

@ eye_word - r0 = text, r3 = y << 16 | x: the text in white, 102 px. Keeps r4..r11.
	.thumb_func
	.type	eye_word, %function
eye_word:
	push	{r4, lr}			@ r4 = position
	mov	r4, r3				@ keep it
	mov	r3, r0				@ text
	uxth	r0, r4				@ x
	lsrs	r1, r4, #16			@ y
	movs	r2, #102			@ width
	bl	eye_text			@ draw
	pop	{r4, pc}			@ done

@ eye_sigma - r0 = statistics {n, mean, sum}: s1 = sigma (population). Leaf; changes r1 and s1, s2.
	.thumb_func
	.type	eye_sigma, %function
eye_sigma:
	vldr	s1, [r0, #8]			@ sum of squared distances
	ldr	r1, [r0, #0]			@ n
	vmov	s2, r1				@ as integer
	vcvt.f32.u32	s2, s2			@ as float
	vdiv.f32	s1, s1, s2		@ variance
	vsqrt.f32	s1, s1			@ sigma
	bx	lr				@ done

@ eye_line_begin - r0 = y of the line, r1 = height, r6 = buffer: a cleared region. Keeps r4..r11.
	.thumb_func
	.type	eye_line_begin, %function
eye_line_begin:
	mov	r3, r1				@ height
	mov	r1, r0				@ y
	movs	r0, #0				@ x
	mov	r2, #320			@ width
	b.w	trend_region			@ the region

@ ----------------------------------------------------------------------------
@ eye_bottom - r4 = eye block, r6 = buffer: the three number lines. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	eye_bottom, %function
eye_bottom:
	push	{r5, lr}			@ keep lr

@ --- line 1: UI, width, height
	movs	r0, #PLOT_END			@ y
	movs	r1, #20				@ height
	bl	eye_line_begin			@ region
	ldr	r0, [r4, #EY_UIS]		@ captures fitted
	cbnz	r0, 1f				@ some
	ldr	r0, =eye_t_ui_none		@ "UI --"
	movs	r3, #4				@ x
	movt	r3, #184			@ y
	bl	eye_word			@ draw
	b	2f				@ width
1:	vldr	s0, [r4, #EY_UIS + 4]		@ mean UI in ns
	ldr	r0, =0x3089705F			@ 1e-9
	vmov	s1, r0				@ factor
	vmul.f32	s0, s0, s1		@ seconds
	ldr	r1, =eye_t_ui			@ "UI"
	ldr	r2, =eye_t_s			@ "s"
	movs	r3, #4				@ x
	movt	r3, #184			@ y
	bl	eye_value			@ draw
2:	ldr	r0, [r4, #EY_JIT]		@ edges seen
	cmp	r0, #0				@ none yet?
	bne	3f				@ some
	ldr	r0, =eye_t_w_none		@ "W --"
	movs	r3, #112			@ x
	movt	r3, #184			@ y
	bl	eye_word			@ draw
	b	5f				@ height
3:	add	r0, r4, #EY_JIT			@ edge error statistics
	bl	eye_sigma			@ s1 = sigma in ns
	vmov.f32	s0, #6.0		@ six sigma
	vmul.f32	s1, s1, s0		@ ns
	vldr	s0, [r4, #EY_UIS + 4]		@ UI in ns
	vsub.f32	s0, s0, s1		@ UI - 6 sigma
	vcmp.f32	s0, #0.0		@ open?
	vmrs	APSR_nzcv, fpscr		@ flags
	bgt	4f				@ yes
	ldr	r0, =eye_t_w_closed		@ "W closed"
	movs	r3, #112			@ x
	movt	r3, #184			@ y
	bl	eye_word			@ draw
	b	5f				@ height
4:	ldr	r0, =0x3089705F			@ 1e-9
	vmov	s1, r0				@ factor
	vmul.f32	s0, s0, s1		@ seconds
	ldr	r1, =eye_t_w			@ "W"
	ldr	r2, =eye_t_s			@ "s"
	movs	r3, #112			@ x
	movt	r3, #184			@ y
	bl	eye_value			@ draw
5:	ldr	r0, [r4, #EY_L0]		@ level 0 values
	ldr	r1, [r4, #EY_L1]		@ level 1 values
	cmp	r0, #0				@ both levels seen?
	it	ne				@ level 0 yes
	cmpne	r1, #0				@ level 1
	bne	6f				@ yes
	ldr	r0, =eye_t_h_none		@ "H --"
	movs	r3, #216			@ x
	movt	r3, #184			@ y
	bl	eye_word			@ draw
	b	8f				@ flush
6:	add	r0, r4, #EY_L1			@ level 1
	bl	eye_sigma			@ sigma1
	vmov.f32	s0, #3.0		@ three sigma
	vmul.f32	s1, s1, s0		@ volts
	vldr	s0, [r4, #EY_L1 + 4]		@ mean1
	vsub.f32	s3, s0, s1		@ mean1 - 3 sigma1
	add	r0, r4, #EY_L0			@ level 0
	bl	eye_sigma			@ sigma0
	vmov.f32	s0, #3.0		@ three sigma
	vmul.f32	s1, s1, s0		@ volts
	vldr	s0, [r4, #EY_L0 + 4]		@ mean0
	vadd.f32	s0, s0, s1		@ mean0 + 3 sigma0
	vsub.f32	s0, s3, s0		@ height
	vcmp.f32	s0, #0.0		@ open?
	vmrs	APSR_nzcv, fpscr		@ flags
	bgt	7f				@ yes
	ldr	r0, =eye_t_h_closed		@ "H closed"
	movs	r3, #216			@ x
	movt	r3, #184			@ y
	bl	eye_word			@ draw
	b	8f				@ flush
7:	ldr	r1, =eye_t_h			@ "H"
	ldr	r2, =eye_t_v			@ "V"
	movs	r3, #216			@ x
	movt	r3, #184			@ y
	bl	eye_value			@ draw
8:	bl	trend_flush			@ to the screen

@ --- line 2: jitter rms, p-p, captures
	movs	r0, #PLOT_END + 20		@ y
	movs	r1, #20				@ height
	bl	eye_line_begin			@ region
	ldr	r0, [r4, #EY_JIT]		@ edges seen
	cmp	r0, #0				@ none?
	beq	9f				@ captures only
	add	r0, r4, #EY_JIT			@ statistics
	bl	eye_sigma			@ s1 = rms in ns
	ldr	r0, =0x3089705F			@ 1e-9
	vmov	s0, r0				@ factor
	vmul.f32	s0, s1, s0		@ seconds
	ldr	r1, =eye_t_jit			@ "JIT"
	ldr	r2, =eye_t_s			@ "s"
	movs	r3, #4				@ x
	movt	r3, #204			@ y
	bl	eye_value			@ draw
	vldr	s0, [r4, #EY_JMAX]		@ largest error
	vldr	s1, [r4, #EY_JMIN]		@ smallest error
	vsub.f32	s0, s0, s1		@ p-p in ns
	ldr	r0, =0x3089705F			@ 1e-9
	vmov	s1, r0				@ factor
	vmul.f32	s0, s0, s1		@ seconds
	ldr	r1, =eye_t_pp			@ "PP"
	ldr	r2, =eye_t_s			@ "s"
	movs	r3, #112			@ x
	movt	r3, #204			@ y
	bl	eye_value			@ draw
9:	ldr	r2, [r4, #EY_CAPS]		@ captures added
	ldr	r0, =TEXT_BUF			@ buffer
	ldr	r1, =eye_f_cap			@ "CAP %u"
	bl	format_to_buffer_080073b4	@ format
	ldr	r0, =TEXT_BUF			@ text
	movs	r3, #216			@ x
	movt	r3, #204			@ y
	bl	eye_word			@ draw
	bl	trend_flush			@ to the screen

@ --- line 3: high, low, why or a warning
	movs	r0, #PLOT_END + 40		@ y
	movs	r1, #18				@ height
	bl	eye_line_begin			@ region
	ldr	r0, [r4, #EY_L1]		@ level 1 values
	cbz	r0, 10f				@ none
	vldr	s0, [r4, #EY_L1 + 4]		@ mean1
	ldr	r1, =eye_t_hi			@ "HI"
	ldr	r2, =eye_t_v			@ "V"
	movs	r3, #4				@ x
	movt	r3, #222			@ y
	bl	eye_value			@ draw
10:	ldr	r0, [r4, #EY_L0]		@ level 0 values
	cbz	r0, 11f				@ none
	vldr	s0, [r4, #EY_L0 + 4]		@ mean0
	ldr	r1, =eye_t_lo			@ "LO"
	ldr	r2, =eye_t_v			@ "V"
	movs	r3, #112			@ x
	movt	r3, #222			@ y
	bl	eye_value			@ draw
11:	ldr	r0, [r4, #EY_CAPS]		@ captures added
	cmp	r0, #0				@ nothing added: the reason is in the middle
	beq	13f				@ done
	ldrb	r0, [r4, #EY_STATUS]		@ last capture
	cbnz	r0, 12f				@ refused: why
	ldrb	r0, [r4, #EY_FEW]		@ warning?
	cbz	r0, 13f				@ no
	ldr	r0, =eye_t_few			@ "few samples"
	movs	r3, #216			@ x
	movt	r3, #222			@ y
	bl	eye_word			@ draw
	b	13f				@ flush
12:	ldr	r1, =eye_why			@ reason texts
	subs	r0, #1				@ index
	ldr	r0, [r1, r0, lsl #2]		@ the text
	movs	r3, #216			@ x
	movt	r3, #222			@ y
	bl	eye_word			@ draw
13:	bl	trend_flush			@ to the screen
	pop	{r5, pc}			@ done

	.ltorg

@ ----------------------------------------------------------------------------
@ eye_draw - r0 = eye block (EY_VIEW set): the whole page. Top line y 0..17, the map in strips y 18..181,
@ three number lines y 182..239. Only "no memory" when the strip buffer cannot be taken. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	eye_draw, %function
eye_draw:
	push	{r4, r5, r6, r7, r8, r9, r10, r11, lr}
	sub	sp, #4				@ [sp] = message, 0 none; sp 8-byte aligned
	mov	r4, r0				@ r4 = block
	movs	r1, #MAP_COLS			@ items
	add	r0, r4, #EY_VIEW		@ view
	bl	view_clamp			@ position inside the map
	movw	r0, #STRIP_BYTES		@ the strip buffer
	bl	alloc_units_of_32_bytes		@ from the allocator
	mov	r6, r0				@ r6 = buffer
	cmp	r0, #0				@ no memory?
	bne	1f				@ got it
	bl	trend_nomem			@ say so
	b	99f				@ done
1:	movs	r0, #0				@ no message
	ldr	r1, [r4, #EY_CAPS]		@ captures added
	cbnz	r1, 3f				@ the map is shown
	ldr	r0, =eye_t_wait			@ "waiting for a capture"
	ldrb	r1, [r4, #EY_STATUS]		@ a capture refused?
	cbz	r1, 2f				@ none seen
	ldr	r0, =eye_why			@ reason texts
	subs	r1, #1				@ index
	ldr	r0, [r0, r1, lsl #2]		@ the reason
	b	3f				@ show it
2:	ldr	r1, =RAM_BASE			@ settings
	ldrb	r1, [r1, #0x2d]			@ time base
	cmp	r1, #20				@ roll: the rings are not read
	blo	3f				@ no
	ldr	r0, =eye_t_roll			@ "roll: no eye"
3:	str	r0, [sp]			@ keep the message
	bl	eye_row_table			@ screen rows of the map rows
	movs	r0, #0				@ top line y
	movs	r1, #18				@ height
	bl	eye_line_begin			@ region
	add	r0, r4, #EY_VIEW		@ view
	bl	zoom_tag			@ "ZOOM .."
	mov	r3, r0				@ text
	movs	r0, #4				@ x
	movs	r1, #1				@ y
	movs	r2, #100			@ width
	movw	r12, #C_CH1			@ colour
	bl	trend_text			@ draw
	movs	r0, #0				@ input | scale
	bl	eye_cfg_byte			@ the byte
	and	r0, r0, #3			@ input
	ldr	r1, =eye_v_input		@ its texts
	ldr	r3, [r1, r0, lsl #2]		@ the source
	movs	r0, #108			@ x
	movs	r1, #1				@ y
	movs	r2, #56				@ width
	movw	r12, #C_CH1			@ colour
	bl	trend_text			@ draw
	ldrb	r0, [r4, #EY_HELD]		@ held?
	cbz	r0, 4f				@ no
	ldr	r3, =eye_t_hold			@ "HOLD"
	movs	r0, #168			@ x
	movs	r1, #1				@ y
	movs	r2, #40				@ width
	movw	r12, #C_MARK			@ green
	bl	trend_text			@ draw
4:	ldr	r3, =eye_t_def			@ the definitions in use
	movs	r0, #212			@ x
	movs	r1, #1				@ y
	movs	r2, #108			@ width
	bl	eye_text			@ draw
	bl	trend_flush			@ to the screen
	mov.w	r10, #PLOT_TOP			@ r10 = first row of the strip
5:	rsb	r11, r10, #PLOT_END		@ rows left
	cmp	r11, #STRIP_ROWS		@ more than a strip?
	it	gt				@ yes
	movgt	r11, #STRIP_ROWS		@ one strip
	movs	r0, #0				@ x
	mov	r1, r10				@ y
	mov	r2, #320			@ width
	mov	r3, r11				@ height
	bl	trend_region			@ cleared strip
	bl	eye_strip			@ marks and map
	ldr	r3, [sp]			@ message
	cbz	r3, 6f				@ none
	movs	r0, #72				@ x
	movs	r1, #96				@ y
	movs	r2, #200			@ width
	movw	r12, #C_WHITE			@ colour
	bl	trend_text			@ the part in this strip
6:	bl	trend_flush			@ to the screen
	add	r10, r10, r11			@ next strip
	cmp	r10, #PLOT_END			@ all rows?
	blo	5b				@ more
	bl	eye_bottom			@ the numbers
	mov	r0, r6				@ the buffer
	bl	free_units_of_32_bytes		@ back
99:	add	sp, #4				@ drop the local
	pop	{r4, r5, r6, r7, r8, r9, r10, r11, pc}

	.ltorg

@ ============================================================================
@ tables and texts
@ ============================================================================
	.p2align 2
eye_rows:	@ {label, apply, mark, value}
	.word	eye_t_open, apply_eye_open, 0, 0
	.word	eye_t_input, apply_eye_input, 0, value_eye_input
	.word	eye_t_rate, apply_eye_rate, 0, value_eye_rate
	.word	eye_t_val, apply_eye_value, 0, value_eye_value
	.word	eye_t_scale, apply_eye_scale, 0, value_eye_scale
eye_why:	@ texts of ES_ROLL .. ES_RATE
	.word	eye_t_roll, eye_t_off, eye_t_both, eye_t_signal, eye_t_edges, eye_t_fast, eye_t_norate
eye_v_input:	.word	eye_t_ch1, eye_t_ch2, eye_t_diff
eye_v_scale:	.word	eye_t_x10, eye_t_x100, eye_t_x1k, eye_t_x10k, eye_t_x100k, eye_t_x1m
	.global	eye_t_eye
eye_t_eye:	.asciz	"Eye"
eye_t_open:	.asciz	"Open eye"
eye_t_input:	.asciz	"Input"
eye_t_rate:	.asciz	"Rate"
eye_t_val:	.asciz	"Value"
eye_t_scale:	.asciz	"Scale"
eye_t_auto:	.asciz	"auto"
eye_t_value:	.asciz	"value"
eye_t_ch1:	.asciz	"CH1"
eye_t_ch2:	.asciz	"CH2"
eye_t_diff:	.asciz	"CH1-CH2"
eye_t_x10:	.asciz	"x10"
eye_t_x100:	.asciz	"x100"
eye_t_x1k:	.asciz	"x1k"
eye_t_x10k:	.asciz	"x10k"
eye_t_x100k:	.asciz	"x100k"
eye_t_x1m:	.asciz	"x1M"
eye_t_none:	.asciz	""
eye_t_ui:	.asciz	"UI"
eye_t_w:	.asciz	"W"
eye_t_h:	.asciz	"H"
eye_t_jit:	.asciz	"JIT"
eye_t_pp:	.asciz	"PP"
eye_t_hi:	.asciz	"HI"
eye_t_lo:	.asciz	"LO"
eye_t_s:	.asciz	"s"
eye_t_v:	.asciz	"V"
eye_t_ui_none:	.asciz	"UI --"
eye_t_w_none:	.asciz	"W --"
eye_t_h_none:	.asciz	"H --"
eye_t_w_closed:	.asciz	"W closed"
eye_t_h_closed:	.asciz	"H closed"
eye_t_few:	.asciz	"few samples"
eye_t_hold:	.asciz	"HOLD"
eye_t_def:	.asciz	"H 3s W 6s"
eye_t_wait:	.asciz	"waiting for a capture"
eye_t_roll:	.asciz	"roll: no eye"
eye_t_off:	.asciz	"channel off"
eye_t_both:	.asciz	"needs CH1 and CH2"
eye_t_signal:	.asciz	"no signal"
eye_t_edges:	.asciz	"too few edges"
eye_t_fast:	.asciz	"too few samples/bit"
eye_t_norate:	.asciz	"rate does not fit"
eye_f_u:	.asciz	"%u"
eye_f_cap:	.asciz	"CAP %u"
	.p2align 2
