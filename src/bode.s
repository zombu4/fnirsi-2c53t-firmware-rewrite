@ bode.s - the Bode plot (UI page 8, tool kind TK_BODE; design r5.3 with R3, R5, R22): generator and CH1 at
@ the input of a circuit, CH2 at its output.  A sweep with CH2 on the CH1 point first (the through
@ reference, key 2), then sweeps of the circuit (key 15); gain and phase are CH2 / CH1 divided by the
@ reference.  The core (generator, scope, sums, states) is src/sweep.s.  The page is opened and closed by
@ the tool framework (src/tools.s).  The settings page 0x08006000 is neither written nor read here.
@ Part of the FNIRSI 2C53T firmware rewrite (hand-written Thumb-2 assembly).
@
@ Keys: 15 sweep / stop, 2 through sweep, 9 CSV file, 4 gain / phase / table, 10 / 22 back.  Setup shown
@ (before the first sweep, or after key 7 on an unzoomed view): 11 / 12 field, 13 / 14 value, 7 back to the
@ plot.  Plot: 11 / 12 marker (or level), 13 / 14 zoom, 5 axis, 7 reset.

	.syntax unified
	.arch armv7e-m
	.fpu fpv4-sp-d16
	.thumb

	.include "src/parts/reserved_ram.inc"
	.include "src/parts/tools.inc"
	.include "src/parts/sweep.inc"
	.include "src/parts/usb_ctl.inc"

	.equ	RAM_BASE,	0x200000F8
	.equ	VW_XZ,		0		@ view state (view.s)
	.equ	VW_AXIS,	2
	.equ	VW_XP,		4
	.equ	NFREQ,		13		@ entries of the start / stop list
	.equ	PLOT_X,		10		@ first column of the plot
	.equ	PLOT_W,		300		@ columns
	.equ	PLOT_Y,		20		@ first row
	.equ	PLOT_H,		201		@ rows
	.equ	STRIP_TOP,	18		@ strips from here
	.equ	STRIP_END,	222		@ to here
	.equ	STRIP_ROWS,	42
	.equ	C_WHITE,	0xFFFF
	.equ	C_TRACE,	0xFFE0
	.equ	C_MARK,		0x07E0
	.equ	C_GRID,		0x39E7
	.equ	C_3DB,		0x07FF
	.equ	DRAW_MS,	200		@ shortest time between two drawings

	.section .text.bode,"ax",%progbits
	.p2align 2

@ ============================================================================
@ key task
@ ============================================================================

@ ----------------------------------------------------------------------------
@ bode_open_hook - (tool_open, page 8 already set): whole view, qualifier held, scope running.  Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	bode_open_hook
	.thumb_func
	.type	bode_open_hook, %function
bode_open_hook:
	push	{r4, lr}			@ keep lr
	ldr	r0, =V4 + V5_PTR		@ the tools block (tool_open checked it)
	ldr	r0, [r0]			@ read it
	adds	r0, #T_VIEW			@ the view state
	bl	view_reset			@ whole record, whole range
	bl	sw_open				@ sweep.s
	pop	{r4, pc}			@ done

@ ----------------------------------------------------------------------------
@ bode_opt - r0 = setting: 0 start index, 1 stop index, 2 density 0..2, 3 amplitude 1..30. Output: r0 =
@ its value (stored + default modulo the count). Without a block the default. Leaf; changes r1..r3.
@ ----------------------------------------------------------------------------
	.global	bode_opt
	.thumb_func
	.type	bode_opt, %function
bode_opt:
	ldr	r1, =V4 + V5_PTR		@ the tools block
	ldr	r1, [r1]			@ read it
	movs	r2, #0				@ stored without a block
	cbz	r1, 1f				@ none
	ldr	r2, [r1, #T_TCFG]		@ the setup word
1:	cmp	r0, #1				@ stop?
	beq	2f				@ yes
	cmp	r0, #2				@ density?
	beq	3f				@ yes
	cmp	r0, #3				@ amplitude?
	beq	4f				@ yes
	and	r0, r2, #15			@ start: default 0 = 7 Hz
	movs	r1, #NFREQ			@ entries
	b	5f				@ reduce
2:	ubfx	r0, r2, #4, #4			@ stored stop
	adds	r0, #12				@ default 50 kHz
	movs	r1, #NFREQ			@ entries
	b	5f				@ reduce
3:	ubfx	r0, r2, #8, #2			@ stored density
	adds	r0, #1				@ default 10 per decade
	movs	r1, #3				@ values
	b	5f				@ reduce
4:	ubfx	r0, r2, #10, #5			@ stored amplitude
	adds	r0, #9				@ default 1.0 V
	movs	r1, #30				@ values
	udiv	r3, r0, r1			@ quotient
	mls	r0, r1, r3, r0			@ remainder
	adds	r0, #1				@ 1..30
	bx	lr				@ done
5:	udiv	r3, r0, r1			@ quotient
	mls	r0, r1, r3, r0			@ remainder
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ bode_amp - r0 = generator amplitude 1..30.  Changes r1..r3.
@ ----------------------------------------------------------------------------
	.global	bode_amp
	.thumb_func
	.type	bode_amp, %function
bode_amp:
	movs	r0, #3				@ amplitude
	b	bode_opt			@ its value

@ ----------------------------------------------------------------------------
@ bode_ends - Output: r0 = start frequency, r1 = stop frequency in Hz, r2 = points per decade (5, 10, 20).
@ Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	bode_ends, %function
bode_ends:
	push	{r4, r5, r6, lr}		@ work registers
	movs	r0, #0				@ start index
	bl	bode_opt			@ value
	ldr	r4, =bd_freqs			@ the list
	ldr	r4, [r4, r0, lsl #2]		@ r4 = start
	movs	r0, #1				@ stop index
	bl	bode_opt			@ value
	ldr	r5, =bd_freqs			@ the list
	ldr	r5, [r5, r0, lsl #2]		@ r5 = stop
	movs	r0, #2				@ density
	bl	bode_opt			@ 0..2
	movs	r2, #5				@ 5 per decade
	lsls	r2, r0				@ 5, 10, 20
	mov	r0, r4				@ start
	mov	r1, r5				@ stop
	pop	{r4, r5, r6, pc}		@ done

@ ----------------------------------------------------------------------------
@ bode_npts - Output: r0 = points of a sweep (1..81): steps of 10^(1/density) from start, the stop
@ frequency last. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	bode_npts
	.thumb_func
	.type	bode_npts, %function
bode_npts:
	push	{r4, r5, r6, lr}		@ work registers
	vpush	{d8}				@ s16, s17
	bl	bode_ends			@ start, stop, density
	mov	r4, r1				@ r4 = stop
	mov	r5, r2				@ r5 = density
	cmp	r0, r4				@ start at or above stop?
	blo	1f				@ no
	movs	r0, #1				@ one point
	b	9f				@ done
1:	vmov	s0, r0				@ start
	vcvt.f32.u32	s0, s0			@ as float
	bl	tm_log10			@ its logarithm
	vmov.f32	s16, s0			@ s16 = of the start
	vmov	s0, r4				@ stop
	vcvt.f32.u32	s0, s0			@ as float
	bl	tm_log10			@ its logarithm
	vsub.f32	s0, s0, s16		@ decades
	vmov	s1, r5				@ density
	vcvt.f32.u32	s1, s1			@ as float
	vmul.f32	s0, s0, s1		@ steps
	ldr	r0, =0x3C23D70A			@ 0.01 of a step
	vmov	s1, r0				@ tolerance
	vsub.f32	s0, s0, s1		@ a full step is not rounded up
	vcvt.u32.f32	s0, s0			@ whole steps below
	vmov	r0, s0				@ as integer
	adds	r0, #2				@ the part step and the first point
	cmp	r0, #NPOINTS			@ too many?
	it	hi				@ yes
	movhi	r0, #NPOINTS			@ the table's size
9:	vpop	{d8}				@ registers back
	pop	{r4, r5, r6, pc}		@ done

@ ----------------------------------------------------------------------------
@ bode_freq - r0 = point. Output: r0 = its frequency in Hz. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	bode_freq
	.thumb_func
	.type	bode_freq, %function
bode_freq:
	push	{r4, r5, r6, r7, r8, lr}	@ six words
	mov	r4, r0				@ r4 = point
	bl	bode_npts			@ points
	subs	r5, r0, #1			@ r5 = the last one
	bl	bode_ends			@ start, stop, density
	cmp	r4, #0				@ the first point?
	beq	9f				@ the start
	cmp	r4, r5				@ the last?
	it	hs				@ yes
	movhs	r0, r1				@ the stop
	bhs	9f				@ done
	udiv	r6, r4, r2			@ r6 = decades
	mls	r7, r2, r6, r4			@ r7 = steps inside the decade
	movs	r3, #20				@ table steps per decade
	udiv	r3, r3, r2			@ per step of this density
	muls	r7, r3, r7			@ table index
	ldr	r3, =bd_steps			@ 10^(n/20)
	add	r3, r3, r7, lsl #2		@ entry
	vldr	s1, [r3]			@ factor
	vmov	s0, r0				@ start
	vcvt.f32.u32	s0, s0			@ as float
	vmul.f32	s0, s0, s1		@ inside the decade
	vmov.f32	s1, #10.0		@ ten
1:	cmp	r6, #0				@ decades left?
	beq	2f				@ none
	vmul.f32	s0, s0, s1		@ one decade up
	subs	r6, #1				@ count
	b	1b				@ more
2:	vcvtr.u32.f32	s0, s0			@ rounded
	vmov	r0, s0				@ Hz
9:	pop	{r4, r5, r6, r7, r8, pc}	@ done

@ ----------------------------------------------------------------------------
@ bode_key - r0 = key (key task, tool_key). Output: r0 = 1 consumed, 0 the key goes on. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	bode_key
	.thumb_func
	.type	bode_key, %function
bode_key:
	push	{r4, r5, r6, r7, r8, lr}	@ six words
	mov	r4, r0				@ r4 = key
	bl	sw_key_common			@ leaving keys
	cmp	r0, #0				@ ours?
	beq	1f				@ yes
	cmp	r0, #1				@ taken?
	beq	80f				@ consumed
	b	90f				@ goes on
1:	ldr	r0, =V4 + V5_PTR		@ the tools block
	ldr	r6, [r0]			@ r6 = tools block
	ldr	r5, [r6, #T_MPTR]		@ r5 = block
	cmp	r5, #0				@ not there yet?
	beq	80f				@ taken
	ldrb	r7, [r5, #MB_STATE]		@ r7 = state, 0 idle
	cmp	r4, #15				@ sweep / stop?
	bne	2f				@ no
	movs	r0, #CMD_MEAS			@ sweep
	cmp	r7, #SW_IDLE			@ running?
	it	ne				@ yes
	movne	r0, #CMD_STOP			@ stop
	b	6f				@ hand over
2:	cmp	r4, #4				@ view?
	bne	3f				@ no
	ldrb	r0, [r5, #MB_SHOW]		@ shown
	adds	r0, #1				@ next
	cmp	r0, #3				@ past the table?
	it	hs				@ yes
	movhs	r0, #0				@ gain
	strb	r0, [r5, #MB_SHOW]		@ store
	b	70f				@ draw
3:	cmp	r7, #SW_IDLE			@ the other keys need a sweep at rest
	bne	80f				@ taken
	cmp	r4, #2				@ through?
	bne	4f				@ no
	movs	r0, #CMD_THRU			@ reference sweep
	b	6f				@ hand over
4:	cmp	r4, #9				@ file?
	bne	7f				@ no
	movs	r0, #CMD_SAVE			@ write it
6:	strb	r0, [r5, #MB_CMD]		@ to the display task
	b	70f				@ wake it
7:	ldrb	r0, [r5, #MB_SETUP]		@ setup shown?
	cmp	r0, #0				@ no
	bne	40f				@ yes
	@ plot keys
	ldrb	r8, [r5, #MB_NDONE]		@ r8 = points shown
	cmp	r4, #7				@ reset?
	beq	8f				@ yes
	cmp	r4, #5				@ axis?
	beq	9f				@ view engine
	cmp	r4, #11				@ view keys 11..14
	blo	80f				@ others: taken
	cmp	r4, #14				@ up to 14
	bhi	80f				@ taken
	cmp	r4, #13				@ zoom?
	bhs	9f				@ view engine
	ldrb	r0, [r6, #T_VIEW + VW_AXIS]	@ which axis
	cmp	r0, #0				@ frequency?
	bne	9f				@ level: view engine
	ldrb	r0, [r5, #MB_MARK]		@ marker
	cmp	r4, #11				@ towards higher frequency?
	bne	10f				@ no
	adds	r0, #1				@ right
	cmp	r0, r8				@ past the last?
	bhs	80f				@ stays
	b	11f				@ store
10:	cmp	r0, #0				@ at the first?
	beq	80f				@ stays
	subs	r0, #1				@ left
11:	strb	r0, [r5, #MB_MARK]		@ store
	b	12f				@ keep it in sight
8:	add	r0, r6, #T_VIEW			@ view
	movs	r1, #7				@ reset key
	mov	r2, r8				@ items
	bl	view_key			@ reset
	cmp	r0, #2				@ already reset?
	bne	70f				@ draw
	movs	r0, #1				@ setup
	strb	r0, [r5, #MB_SETUP]		@ shown
	b	70f				@ draw
9:	add	r0, r6, #T_VIEW			@ view
	mov	r1, r4				@ key
	mov	r2, r8				@ items
	cmp	r2, #0				@ none yet?
	it	eq				@ one
	moveq	r2, #1				@ item
	bl	view_key			@ zoom, axis, level
	cmp	r4, #13				@ a zoom key?
	blo	70f				@ no
	ldrb	r0, [r6, #T_VIEW + VW_AXIS]	@ frequency axis?
	cmp	r0, #0				@ yes
	bne	70f				@ level: nothing to follow
12:	add	r0, r6, #T_VIEW			@ view
	ldrb	r1, [r5, #MB_NDONE]		@ items
	cmp	r1, #0				@ none?
	beq	70f				@ draw
	bl	view_visible			@ r0 = visible
	ldrb	r1, [r5, #MB_NDONE]		@ items
	subs	r1, r1, r0			@ largest first item
	ldrb	r2, [r5, #MB_MARK]		@ marker
	sub	r2, r2, r0, lsr #1		@ in the middle
	cmp	r2, #0				@ before the record?
	it	lt				@ yes
	movlt	r2, #0				@ start
	cmp	r2, r1				@ past the end?
	it	gt				@ yes
	movgt	r2, r1				@ end
	lsls	r2, r2, #8			@ in 1/256
	str	r2, [r6, #T_VIEW + VW_XP]	@ store
	b	70f				@ draw
	@ setup keys
40:	cmp	r4, #7				@ back to the plot?
	bne	41f				@ no
	ldrb	r0, [r5, #MB_NDONE]		@ a result?
	cmp	r0, #0				@ none
	beq	80f				@ stays
	movs	r0, #0				@ plot
	strb	r0, [r5, #MB_SETUP]		@ shown
	b	70f				@ draw
41:	ldrb	r0, [r5, #MB_FIELD]		@ field
	cmp	r4, #11				@ next field?
	bne	42f				@ no
	adds	r0, #1				@ next
	and	r0, r0, #3			@ four fields
	b	43f				@ store
42:	cmp	r4, #12				@ field before?
	bne	44f				@ no
	subs	r0, #1				@ before
	and	r0, r0, #3			@ four fields
43:	strb	r0, [r5, #MB_FIELD]		@ store
	b	70f				@ draw
44:	cmp	r4, #13				@ value up?
	it	ne				@ else
	cmpne	r4, #14				@ down?
	bne	80f				@ other key: taken
	bl	bode_opt			@ r0 = value of the field
	ldrb	r1, [r5, #MB_FIELD]		@ field
	ldr	r2, =bd_counts			@ values per field
	ldrb	r2, [r2, r1]			@ of this one
	cmp	r1, #3				@ amplitude is 1..30
	it	eq				@ as index
	subeq	r0, r0, #1			@ 0..29
	cmp	r4, #13				@ up?
	ite	eq				@ yes
	addeq	r0, r0, #1			@ next
	subne	r0, r0, #1			@ before
	add	r0, r0, r2			@ not negative
	udiv	r3, r0, r2			@ quotient
	mls	r0, r2, r3, r0			@ the new value
	@ stored = (value - default) modulo the count
	ldr	r3, =bd_defs			@ defaults per field
	ldrb	r3, [r3, r1]			@ of this one
	subs	r0, r0, r3			@ from the default
	it	mi				@ negative?
	addmi	r0, r0, r2			@ wrapped
	ldr	r3, =bd_shifts			@ bit positions
	ldrb	r3, [r3, r1]			@ of this field
	ldr	r2, =bd_masks			@ field masks
	ldr	r2, [r2, r1, lsl #2]		@ of this one
	ldr	r1, [r6, #T_TCFG]		@ setup word
	bics	r1, r2				@ field cleared
	lsls	r0, r3				@ in place
	orrs	r1, r0				@ inserted
	str	r1, [r6, #T_TCFG]		@ store
	ldr	r1, [r6, #T_EDIT]		@ user's bits of body bytes 0..3
	orr	r1, r1, r2, lsl #8		@ this field (T_TCFG sits behind the box byte)
	str	r1, [r6, #T_EDIT]		@ marked for the merge
	movs	r0, #1				@ changed
	strb	r0, [r6, #T_DIRTY]		@ to be written
	movs	r0, #0				@ the reference and result no longer fit
	strb	r0, [r5, #MB_NTHRU]		@ no reference
	strb	r0, [r5, #MB_NDONE]		@ no result
	strb	r0, [r5, #MB_MARK]		@ marker
	strb	r0, [r5, #MB_TABLE]		@ sw_gen writes the table again (amplitude)
70:	movs	r0, #1				@ draw
	strb	r0, [r5, #MB_DIRTY]		@ again
	bl	trend_post			@ TR_CODE_SYNC
80:	movs	r0, #1				@ consumed
	pop	{r4, r5, r6, r7, r8, pc}	@ done
90:	movs	r0, #0				@ the key goes on
	pop	{r4, r5, r6, r7, r8, pc}	@ done

	.ltorg
bd_counts:	.byte	NFREQ, NFREQ, 3, 30
bd_defs:	.byte	0, 12, 1, 9
bd_shifts:	.byte	0, 4, 8, 10
	.p2align 2
bd_masks:	.word	0x000F, 0x00F0, 0x0300, 0x7C00
bd_freqs:	.word	7, 10, 20, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000, 50000
bd_steps:	@ 10^(n/20), n = 0..19
	.float	1.0, 1.1220185, 1.2589254, 1.4125375, 1.5848932, 1.7782794, 1.9952623, 2.2387211
	.float	2.5118864, 2.8183829, 3.1622777, 3.5481339, 3.9810717, 4.4668359, 5.0118723, 5.6234133
	.float	6.3095734, 7.0794578, 7.9432823, 8.9125094

@ ============================================================================
@ display task
@ ============================================================================

@ ----------------------------------------------------------------------------
@ bode_start - r0 = block, r1 = CMD_MEAS or CMD_THRU: a sweep begins. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	bode_start, %function
bode_start:
	push	{r4, r5, r6, lr}		@ work registers
	mov	r4, r0				@ r4 = block
	mov	r5, r1				@ r5 = what
	bl	bode_npts			@ points of the setup
	mov	r6, r0				@ r6 = points
	cmp	r5, #CMD_MEAS			@ a sweep of the circuit?
	bne	1f				@ no
	ldrb	r0, [r4, #MB_NTHRU]		@ reference points
	cmp	r0, r6				@ of this setup?
	beq	1f				@ yes
	mov	r0, r4				@ block
	movs	r1, #MSG_NOTHRU			@ "do through first"
	bl	sw_stop				@ nothing runs
	b	9f				@ done
1:	strb	r5, [r4, #MB_RUN]		@ what runs
	strb	r6, [r4, #MB_NPTS]		@ points
	movs	r0, #0				@ first one
	strb	r0, [r4, #MB_POINT]		@ point
	strb	r0, [r4, #MB_NDONE]		@ no result yet
	strb	r0, [r4, #MB_SETUP]		@ the plot is shown
	strb	r0, [r4, #MB_MARK]		@ marker
	strb	r0, [r4, #MB_WDC]		@ AC on both
	cmp	r5, #CMD_THRU			@ reference sweep?
	it	eq				@ yes
	strbeq	r0, [r4, #MB_NTHRU]		@ the old reference goes
	movs	r0, #2				@ two captures a point
	strb	r0, [r4, #MB_WANT]		@ wanted
	ldr	r1, =RAM_BASE + 6		@ probes
	ldrb	r2, [r1, #0]			@ channel 1
	ldrb	r3, [r1, #1]			@ channel 2
	movs	r0, #3				@ steps per probe factor
	mls	r2, r0, r2, r0			@ 3 - 3 x probe
	adds	r2, #2				@ step 5, or 2 with x10
	mls	r3, r0, r3, r0			@ channel 2
	adds	r3, #2				@ the same
	cmp	r5, #CMD_THRU			@ through: channel 2 as channel 1
	it	eq				@ yes
	moveq	r3, r2				@ same step
	strb	r2, [r4, #MB_WVD1]		@ first V/div
	strb	r3, [r4, #MB_WVD2]		@ of channel 2
	movs	r0, #MSG_RUNNING		@ "measuring"
	strb	r0, [r4, #MB_MSG]		@ message
	ldr	r0, =V4 + V5_PTR		@ the tools block
	ldr	r5, [r0]			@ r5 = tools block
	mrs	r12, primask			@ the key task must not close and open another page meanwhile
	cpsid	i				@ held off
	bl	tool_owner			@ tools.s: the block of the open visit
	cmp	r0, r4				@ this one?
	bne	2f				@ no: flag and view are another page's
	movs	r0, #1				@ no auto shutdown
	strb	r0, [r5, #T_NOSLEEP]		@ while it runs
	add	r0, r5, #T_VIEW			@ view
	bl	view_reset			@ whole sweep (changes r1 only)
2:	msr	primask, r12			@ interrupts as before
	movs	r0, #0				@ point 0
	bl	bode_freq			@ its frequency
	mov	r1, r0				@ Hz
	mov	r0, r4				@ block
	bl	sw_begin			@ set up the point
9:	pop	{r4, r5, r6, pc}		@ done

@ ----------------------------------------------------------------------------
@ bode_result - r0 = block (sw_step): the captures of a point are in. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	bode_result
	.thumb_func
	.type	bode_result, %function
bode_result:
	push	{r4, r5, r6, lr}		@ work registers
	mov	r4, r0				@ r4 = block
	bl	sw_eval				@ range change or mean
	cmp	r0, #0				@ repeated?
	beq	9f				@ yes
	ldrb	r5, [r4, #MB_POINT]		@ r5 = point
	movs	r0, #P_SIZE			@ bytes of a point
	mul	r6, r5, r0			@ offset
	add	r6, r6, r4			@ inside the block
	ldrb	r0, [r4, #MB_RUN]		@ reference or circuit?
	cmp	r0, #CMD_THRU			@ reference
	bne	1f				@ circuit
	addw	r6, r6, #MB_THRU		@ its point
	b	3f				@ store
1:	addw	r0, r6, #MB_THRU		@ the reference point
	vldr	s4, [r0, #P_RE]			@ H0 real
	vldr	s5, [r0, #P_IM]			@ H0 imaginary
	ldr	r2, [r0, #P_FLAGS]		@ a doubtful reference
	orr	r1, r1, r2			@ makes a doubtful result
	vmul.f32	s6, s4, s4		@ |H0|^2
	vmla.f32	s6, s5, s5		@ both parts
	vcmp.f32	s6, #0.0		@ no reference value?
	vmrs	APSR_nzcv, fpscr		@ flags
	itttt	eq				@ then nothing to divide by
	vmoveq.f32	s0, s6			@ zero
	vmoveq.f32	s1, s6			@ zero
	orreq	r1, r1, #PF_NOCYC		@ flag
	vmoveq.f32	s6, #1.0		@ divide by one
	vmul.f32	s7, s0, s4		@ re x re0
	vmla.f32	s7, s1, s5		@ + im x im0
	vmul.f32	s8, s1, s4		@ im x re0
	vmls.f32	s8, s0, s5		@ - re x im0
	vdiv.f32	s0, s7, s6		@ H / H0 real
	vdiv.f32	s1, s8, s6		@ imaginary
	addw	r6, r6, #MB_SWEEP		@ its point
3:	vldr	s4, [r4, #MB_F]			@ frequency
	vstr	s4, [r6, #P_F]			@ stored
	vstr	s0, [r6, #P_RE]			@ H real
	vstr	s1, [r6, #P_IM]			@ H imaginary
	str	r1, [r6, #P_FLAGS]		@ flags
	vstr	s2, [r6, #P_AMP]		@ CH1 amplitude
	ldrb	r0, [r4, #MB_RUN]		@ circuit sweep?
	cmp	r0, #CMD_MEAS			@ yes
	bne	4f				@ no
	adds	r0, r5, #1			@ points done
	strb	r0, [r4, #MB_NDONE]		@ shown
4:	movs	r0, #1				@ draw
	strb	r0, [r4, #MB_DIRTY]		@ again
	adds	r5, #1				@ next point
	ldrb	r0, [r4, #MB_NPTS]		@ all
	cmp	r5, r0				@ done?
	bhs	5f				@ yes
	strb	r5, [r4, #MB_POINT]		@ point
	mov	r0, r5				@ point
	bl	bode_freq			@ its frequency
	mov	r1, r0				@ Hz
	mov	r0, r4				@ block
	bl	sw_begin			@ set up the point
	b	9f				@ done
5:	ldrb	r0, [r4, #MB_RUN]		@ reference sweep?
	cmp	r0, #CMD_THRU			@ yes
	it	eq				@ then
	strbeq	r5, [r4, #MB_NTHRU]		@ it is complete
	mov	r0, r4				@ block
	movs	r1, #MSG_NONE			@ nothing to say
	bl	sw_stop				@ end
9:	pop	{r4, r5, r6, pc}		@ done

@ ----------------------------------------------------------------------------
@ bode_display - r0 = TR_CODE_SYNC (draw now) or 0 (frame timer), display task. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	bode_display
	.thumb_func
	.type	bode_display, %function
bode_display:
	push	{r4, r5, r6, lr}		@ work registers
	mov	r5, r0				@ r5 = draw now
	ldr	r0, =UI_PAGE			@ the page byte
	ldrb	r0, [r0]			@ read it
	and	r0, r0, #0x7F			@ without the low battery bit
	cmp	r0, #8				@ the tool page?
	bne	9f				@ no
	movs	r0, #T_MPTR			@ the pointer
	mov	r1, #MB_SIZE			@ bytes
	bl	sw_take				@ block, new or old
	mov	r4, r0				@ r4 = block
	cmp	r0, #0				@ none?
	beq	9f				@ nothing
	cmp	r1, #0				@ new?
	beq	1f				@ no
	movs	r0, #1				@ setup shown, draw
	strb	r0, [r4, #MB_SETUP]		@ setup
	strb	r0, [r4, #MB_DIRTY]		@ draw
1:	ldrb	r1, [r4, #MB_CMD]		@ a command?
	cmp	r1, #0				@ none
	beq	3f				@ go on
	movs	r0, #0				@ taken
	strb	r0, [r4, #MB_CMD]		@ cleared
	cmp	r1, #CMD_STOP			@ stop?
	bne	2f				@ no
	mov	r0, r4				@ block
	movs	r1, #MSG_NONE			@ nothing to say
	bl	sw_stop				@ end
	b	3f				@ go on
2:	cmp	r1, #CMD_SAVE			@ file?
	bne	21f				@ a sweep
	mov	r0, r4				@ block
	bl	bode_save			@ write it
	b	3f				@ go on
21:	mov	r0, r4				@ block
	bl	bode_start			@ begin
3:	mov	r0, r4				@ block
	bl	sw_step				@ states
	cmp	r5, #0				@ asked to draw?
	bne	4f				@ yes
	ldrb	r0, [r4, #MB_DIRTY]		@ anything new?
	cmp	r0, #0				@ no
	beq	9f				@ done
	ldr	r0, =TICKS			@ now
	ldr	r0, [r0]			@ tick
	ldr	r1, [r4, #MB_DRAWN]		@ last drawing
	subs	r0, r0, r1			@ age
	cmp	r0, #DRAW_MS			@ too soon?
	blo	9f				@ next frame
4:	movs	r0, #0				@ drawn
	strb	r0, [r4, #MB_DIRTY]		@ clear first
	ldr	r0, =TICKS			@ now
	ldr	r0, [r0]			@ tick
	str	r0, [r4, #MB_DRAWN]		@ at
	mov	r0, r4				@ block
	bl	bode_draw			@ the page
9:	pop	{r4, r5, r6, pc}		@ done

	.ltorg

@ ----------------------------------------------------------------------------
@ bd_db - r0 = point address. Output: s0 = gain in dB. Changes r0, r1, s0..s5.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	bd_db, %function
bd_db:
	push	{r4, lr}			@ keep lr
	vldr	s0, [r0, #P_RE]			@ real
	vldr	s1, [r0, #P_IM]			@ imaginary
	vmul.f32	s0, s0, s0		@ |H|^2
	vmla.f32	s0, s1, s1		@ both parts
	bl	tm_log10			@ logarithm
	vmov.f32	s1, #10.0		@ 10 log10 of the power
	vmul.f32	s0, s0, s1		@ dB
	pop	{r4, pc}			@ done

@ bd_deg - r0 = point address. Output: s0 = phase in degrees. Changes r0..r3, r12, s0..s7.
	.thumb_func
	.type	bd_deg, %function
bd_deg:
	vldr	s0, [r0, #P_IM]			@ y
	vldr	s1, [r0, #P_RE]			@ x
	b.w	tm_atan2deg			@ degrees

@ bd_value - r0 = point address, r1 = 0 gain, 1 phase. Output: s0. Keeps r4..r11.
	.thumb_func
	.type	bd_value, %function
bd_value:
	cmp	r1, #0				@ gain?
	beq	bd_db				@ dB
	b	bd_deg				@ degrees

@ bd_point - r0 = block, r1 = point. Output: r0 = its address among the sweep's points. Leaf; changes r1, r2.
	.thumb_func
	.type	bd_point, %function
bd_point:
	movs	r2, #P_SIZE			@ bytes of a point
	mla	r0, r1, r2, r0			@ offset
	addw	r0, r0, #MB_SWEEP		@ the sweep table
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ bd_x - r0 = point. Output: r0 = its screen column (may lie outside the plot). r10 = block (BD_ frame:
@ the view state is in the tools block). Changes r1..r3.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	bd_x, %function
bd_x:
	push	{r4, r5, r6, lr}		@ work registers
	mov	r4, r0				@ r4 = point
	ldr	r0, =V4 + V5_PTR		@ the tools block
	ldr	r5, [r0]			@ r5 = tools block
	add	r0, r5, #T_VIEW			@ view
	ldrb	r1, [r10, #MB_NDONE]		@ items
	bl	view_visible			@ visible
	subs	r0, #1				@ intervals shown
	cmp	r0, #1				@ at least one
	it	lt				@ one point
	movlt	r0, #1				@ one
	lsls	r6, r0, #8			@ span in 1/256
	lsls	r1, r4, #8			@ the point in 1/256
	ldr	r2, [r5, #T_VIEW + VW_XP]	@ first visible
	subs	r1, r1, r2			@ from the left
	movw	r2, #PLOT_W - 1			@ columns
	muls	r1, r2, r1			@ scaled
	sdiv	r0, r1, r6			@ column
	adds	r0, #PLOT_X			@ screen
	pop	{r4, r5, r6, pc}		@ done

@ ----------------------------------------------------------------------------
@ bd_y - s0 = value, r0 = 0 gain (-60 .. 20 dB), 1 phase (-180 .. 180). Output: r0 = screen row, r1 = 1
@ inside the visible range. Changes r2, s0..s5.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	bd_y, %function
bd_y:
	push	{r4, lr}			@ keep lr
	ldr	r1, =0xC2700000			@ -60 dB
	ldr	r2, =0x41A00000			@ 20 dB
	cmp	r0, #0				@ gain?
	beq	1f				@ yes
	ldr	r1, =0xC3340000			@ -180 degrees
	ldr	r2, =0x43340000			@ 180 degrees
1:	vmov	s1, r1				@ lowest
	vmov	s2, r2				@ highest
	ldr	r0, =V4 + V5_PTR		@ the tools block
	ldr	r0, [r0]			@ read it
	adds	r0, #T_VIEW			@ view
	movs	r1, #PLOT_H			@ rows
	bl	view_row			@ r0 = row, r1 = inside
	adds	r0, #PLOT_Y			@ screen
	pop	{r4, pc}			@ done

@ ----------------------------------------------------------------------------
@ bd_px - r0 = x, r1 = y, r6 = strip buffer, r9 = colour, r11 = rows, r7 = first row of the strip: one
@ pixel inside the plot columns and the strip. Leaf; changes r2, r3.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	bd_px, %function
bd_px:
	sub	r2, r0, #PLOT_X			@ column in the plot
	cmp	r2, #PLOT_W			@ outside (also left)?
	bhs	9f				@ yes
	sub	r2, r1, r7			@ row in the strip
	cmp	r2, r11				@ outside (also above)?
	bhs	9f				@ yes
	movw	r3, #320			@ width
	mla	r2, r2, r3, r0			@ pixel index
	strh	r9, [r6, r2, lsl #1]		@ the pixel
9:	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ bd_line - r0 = x0, r1 = y0, r2 = x1, r3 = y1: a straight line of pixels (bd_px). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	bd_line, %function
bd_line:
	push	{r4, r5, r6, r7, r8, r10, lr}	@ seven words
	sub	sp, #4				@ sp 8-byte aligned
	mov	r4, r0				@ r4 = x0
	mov	r5, r1				@ r5 = y0
	subs	r8, r2, r0			@ r8 = dx
	subs	r10, r3, r1			@ r10 = dy
	mov	r0, r8				@ |dx|
	cmp	r0, #0				@ negative?
	it	lt				@ yes
	rsblt	r0, r0, #0			@ its size
	mov	r1, r10				@ |dy|
	cmp	r1, #0				@ negative?
	it	lt				@ yes
	rsblt	r1, r1, #0			@ its size
	cmp	r1, r0				@ the larger
	it	gt				@ dy
	movgt	r0, r1				@ larger
	cmp	r0, #2000			@ far outside the screen?
	it	gt				@ yes
	movgt	r0, #2000			@ bounded work
	cmp	r0, #0				@ a point?
	it	eq				@ yes
	moveq	r0, #1				@ one step
	str	r0, [sp]			@ steps
	movs	r12, #0				@ r12 = step
1:	ldr	r2, [sp]			@ steps
	mul	r0, r8, r12			@ dx x step
	sdiv	r0, r0, r2			@ part
	add	r0, r0, r4			@ x
	mul	r1, r10, r12			@ dy x step
	sdiv	r1, r1, r2			@ part
	add	r1, r1, r5			@ y
	bl	bd_px				@ the pixel (r6, r7, r9, r11 as the caller set them)
	add	r12, r12, #1			@ next
	ldr	r0, [sp]			@ steps
	cmp	r12, r0				@ up to the end
	ble	1b				@ more
	add	sp, #4				@ drop
	pop	{r4, r5, r6, r7, r8, r10, pc}	@ done

	.ltorg

@ ----------------------------------------------------------------------------
@ bd_strip - r4 = shown (0 gain, 1 phase), r6 buffer, r7 first row, r11 rows, r10 block: grid, trace and
@ marker of one strip. Keeps r4, r6, r7, r10, r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	bd_strip, %function
bd_strip:
	push	{r4, r5, r8, lr}		@ work registers
	movw	r9, #C_GRID			@ grid colour
	movs	r5, #0				@ r5 = grid row 0..200
1:	add	r1, r5, #PLOT_Y			@ screen row
	movs	r0, #PLOT_X			@ left
	movs	r8, #PLOT_X			@ r8 = column
2:	mov	r0, r8				@ column
	add	r1, r5, #PLOT_Y			@ row
	bl	bd_px				@ a dot
	add	r8, r8, #5			@ dotted
	cmp	r8, #PLOT_X + PLOT_W		@ to the right edge
	blo	2b				@ more
	adds	r5, #25				@ 10 dB or 45 degrees
	cmp	r5, #PLOT_H			@ down to the bottom
	blo	1b				@ more
	ldrb	r0, [r10, #MB_NDONE]		@ points
	cmp	r0, #0				@ none?
	beq	9f				@ grid only
	movs	r5, #0				@ decade lines: every density-th point
3:	mov	r0, r5				@ point
	bl	bd_x				@ its column
	mov	r8, r0				@ column
	movs	r2, #PLOT_Y			@ top
4:	mov	r0, r8				@ x
	mov	r1, r2				@ y
	push	{r2, r3}			@ kept over the pixel
	bl	bd_px				@ dot
	pop	{r2, r3}			@ back
	adds	r2, #5				@ dotted
	cmp	r2, #PLOT_Y + PLOT_H		@ to the bottom
	blo	4b				@ more
	movs	r0, #2				@ density
	bl	bode_opt			@ 0..2
	movs	r1, #5				@ per decade
	lsls	r1, r0				@ 5, 10, 20
	add	r5, r5, r1			@ next decade
	ldrb	r0, [r10, #MB_NDONE]		@ points
	cmp	r5, r0				@ inside
	blo	3b				@ more
	@ marker
	movw	r9, #C_MARK			@ green
	ldrb	r0, [r10, #MB_MARK]		@ marker point
	bl	bd_x				@ column
	mov	r8, r0				@ x
	movs	r5, #PLOT_Y			@ top
5:	mov	r0, r8				@ x
	mov	r1, r5				@ y
	bl	bd_px				@ dot
	adds	r5, #3				@ dense dots
	cmp	r5, #PLOT_Y + PLOT_H		@ bottom
	blo	5b				@ more
	@ the trace: a line between neighbours
	movw	r9, #C_TRACE			@ yellow
	movs	r5, #0				@ point
6:	ldrb	r0, [r10, #MB_NDONE]		@ points
	subs	r0, #1				@ last
	cmp	r5, r0				@ a pair left?
	bge	7f				@ no
	sub	sp, #16				@ x0, y0, x1, y1
	mov	r0, r5				@ first point
	bl	bd_x				@ column
	str	r0, [sp, #0]			@ x0
	add	r0, r5, #1			@ second
	bl	bd_x				@ column
	str	r0, [sp, #8]			@ x1
	mov	r0, r10				@ block
	mov	r1, r5				@ first
	bl	bd_point			@ address
	mov	r1, r4				@ gain or phase
	bl	bd_value			@ value
	mov	r0, r4				@ range
	bl	bd_y				@ row
	str	r0, [sp, #4]			@ y0
	mov	r0, r10				@ block
	add	r1, r5, #1			@ second
	bl	bd_point			@ address
	mov	r1, r4				@ gain or phase
	bl	bd_value			@ value
	mov	r0, r4				@ range
	bl	bd_y				@ row
	mov	r3, r0				@ y1
	ldr	r0, [sp, #0]			@ x0
	ldr	r1, [sp, #4]			@ y0
	ldr	r2, [sp, #8]			@ x1
	add	sp, #16				@ drop
	bl	bd_line				@ the segment
	adds	r5, #1				@ next pair
	b	6b				@ more
7:	ldrb	r0, [r10, #MB_NDONE]		@ one point alone?
	cmp	r0, #1				@ yes
	bne	9f				@ no
	mov	r0, r10				@ block
	movs	r1, #0				@ point 0
	bl	bd_point			@ address
	mov	r1, r4				@ gain or phase
	bl	bd_value			@ value
	mov	r0, r4				@ range
	bl	bd_y				@ row
	mov	r1, r0				@ y
	movs	r0, #PLOT_X			@ x
	bl	bd_px				@ the point
9:	pop	{r4, r5, r8, pc}		@ done

@ ----------------------------------------------------------------------------
@ bd_exp10 - s0 = y. Output: s0 = 10^y: 2^(y log2 10), whole part into the exponent, the rest by series.
@ Changes r0, s0..s4.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	bd_exp10, %function
bd_exp10:
	ldr	r0, =0x40549A78			@ log2 10
	vmov	s1, r0				@ factor
	vmul.f32	s0, s0, s1		@ x = exponent of 2
	vcvtr.s32.f32	s1, s0			@ nearest whole
	vmov	r0, s1				@ r0 = whole part
	vcvt.f32.s32	s1, s1			@ as float
	vsub.f32	s0, s0, s1		@ rest in -0.5 .. 0.5
	ldr	r1, =0x3F317218			@ ln 2
	vmov	s1, r1				@ factor
	vmul.f32	s0, s0, s1		@ t
	ldr	r1, =0x3C088889			@ 1 / 120
	vmov	s2, r1				@ highest term
	ldr	r1, =0x3D2AAAAB			@ 1 / 24
	vmov	s3, r1				@ next
	vmla.f32	s3, s2, s0		@ 1/24 + t/120
	ldr	r1, =0x3E2AAAAB			@ 1 / 6
	vmov	s2, r1				@ next
	vmla.f32	s2, s3, s0		@ 1/6 + t (...)
	vmov.f32	s3, #0.5		@ next
	vmla.f32	s3, s2, s0		@ 1/2 + t (...)
	vmov.f32	s2, #1.0		@ next
	vmla.f32	s2, s3, s0		@ 1 + t (...)
	vmov.f32	s4, #1.0		@ first
	vmla.f32	s4, s2, s0		@ e^t
	lsls	r0, r0, #23			@ whole part as exponent step
	vmov	r1, s4				@ bits
	add	r1, r1, r0			@ times 2^whole
	vmov	s0, r1				@ result
	bx	lr				@ done
	.ltorg

@ ----------------------------------------------------------------------------
@ bd_corners - r10 = block: the -3 dB points below the largest gain, interpolated in log f, as text
@ "-3dB: f1 Hz f2 Hz" into MB_LINE (at most two). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	bd_corners, %function
bd_corners:
	push	{r4, r5, r6, r7, r8, lr}	@ six words
	vpush	{d8, d9, d10}			@ s16..s21
	add	r7, r10, #MB_LINE		@ r7 = text
	movs	r0, #0				@ empty
	strb	r0, [r7]			@ NUL
	ldrb	r8, [r10, #MB_NDONE]		@ r8 = points
	cmp	r8, #2				@ a curve?
	blo	9f				@ no
	ldr	r0, =0xC3960000			@ -300 dB
	vmov	s16, r0				@ s16 = largest gain
	movs	r5, #0				@ point
1:	mov	r0, r10				@ block
	mov	r1, r5				@ point
	bl	bd_point			@ address
	ldr	r1, [r0, #P_FLAGS]		@ its flags
	tst	r1, #PF_NOCYC			@ no value (no signal or no reference)?
	bne	11f				@ it makes no peak
	bl	bd_db				@ gain
	vcmp.f32	s0, s16			@ larger?
	vmrs	APSR_nzcv, fpscr		@ flags
	it	gt				@ yes
	vmovgt.f32	s16, s0			@ largest
11:	adds	r5, #1				@ next
	cmp	r5, r8				@ all
	blo	1b				@ more
	vmov.f32	s1, #3.0		@ three dB
	vsub.f32	s16, s16, s1		@ the level
	mov	r0, r7				@ text
	ldr	r1, =bd_t_3db			@ "-3dB:"
	bl	tm_cat				@ start it
	mov	r7, r0				@ end
	movs	r6, #0				@ r6 = found
	movs	r5, #0				@ r5 = point
2:	mov	r0, r10				@ block
	mov	r1, r5				@ point
	bl	bd_point			@ address
	mov	r4, r0				@ r4 = its address
	ldr	r1, [r4, #P_FLAGS]		@ flags of this point
	ldr	r2, [r4, #P_SIZE + P_FLAGS]	@ and of the next
	orrs	r1, r1, r2			@ either
	tst	r1, #PF_NOCYC			@ without a value?
	bne	3f				@ a crossing needs two points with one
	bl	bd_db				@ gain
	vsub.f32	s17, s0, s16		@ s17 = above the level
	add	r0, r4, #P_SIZE			@ the next point
	bl	bd_db				@ gain
	vsub.f32	s18, s0, s16		@ s18 = above the level
	vmul.f32	s0, s17, s18		@ sign change?
	vcmp.f32	s0, #0.0		@ negative
	vmrs	APSR_nzcv, fpscr		@ flags
	bpl	3f				@ no crossing
	vsub.f32	s1, s17, s18		@ drop over the interval
	vdiv.f32	s19, s17, s1		@ s19 = part of the interval
	vldr	s0, [r4, #P_F]			@ f of this point
	bl	tm_log10			@ log
	vmov.f32	s20, s0			@ s20 = log f1
	vldr	s0, [r4, #P_SIZE + P_F]		@ f of the next
	bl	tm_log10			@ log
	vsub.f32	s0, s0, s20		@ difference
	vmla.f32	s20, s0, s19		@ interpolated
	vmov.f32	s0, s20			@ log of the corner
	bl	bd_exp10			@ frequency
	vmov.f32	s21, s0			@ kept
	mov	r0, r7				@ text end
	ldr	r1, =bd_t_sp			@ " "
	bl	tm_cat				@ separator
	vmov.f32	s0, s21			@ frequency
	bl	tm_catg				@ number
	ldr	r1, =bd_t_hz			@ "Hz"
	bl	tm_cat				@ unit
	mov	r7, r0				@ end
	adds	r6, #1				@ found
	cmp	r6, #2				@ two listed
	bhs	9f				@ enough
3:	adds	r5, #1				@ next interval
	sub	r0, r8, #1			@ intervals
	cmp	r5, r0				@ left?
	blo	2b				@ more
9:	vpop	{d8, d9, d10}			@ registers back
	pop	{r4, r5, r6, r7, r8, pc}	@ done

@ ----------------------------------------------------------------------------
@ bd_row_text - r0 = block, r1 = point: "f Hz  g dB  p deg" (with "!" when flagged) in MB_LINE. Output:
@ r0 = the text. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	bd_row_text, %function
bd_row_text:
	push	{r4, r5, r6, lr}		@ work registers
	mov	r4, r0				@ r4 = block
	bl	bd_point			@ address
	mov	r5, r0				@ r5 = point
	add	r0, r4, #MB_LINE		@ text
	vldr	s0, [r5, #P_F]			@ frequency
	bl	tm_catg				@ number
	ldr	r1, =bd_t_hzs			@ "Hz  "
	bl	tm_cat				@ unit
	mov	r6, r0				@ end
	mov	r0, r5				@ point
	bl	bd_db				@ gain
	mov	r0, r6				@ end
	bl	tm_catg				@ number
	ldr	r1, =bd_t_dbs			@ "dB  "
	bl	tm_cat				@ unit
	mov	r6, r0				@ end
	mov	r0, r5				@ point
	bl	bd_deg				@ phase
	mov	r0, r6				@ end
	bl	tm_catg				@ number
	ldr	r1, =bd_t_deg			@ "deg"
	bl	tm_cat				@ unit
	ldr	r1, [r5, #P_FLAGS]		@ flags
	cmp	r1, #0				@ any?
	beq	1f				@ no
	ldr	r1, =bd_t_bang			@ " !"
	bl	tm_cat				@ mark
1:	add	r0, r4, #MB_LINE		@ the text
	pop	{r4, r5, r6, pc}		@ done

@ ----------------------------------------------------------------------------
@ bd_top - r10 = block, r6 = line buffer: the top line: setup fields, else the message, else the marker.
@ Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	bd_top, %function
bd_top:
	push	{r4, r5, r7, lr}		@ work registers
	add	r4, r10, #MB_LINE		@ r4 = text
	ldrb	r0, [r10, #MB_SETUP]		@ setup shown?
	cmp	r0, #0				@ no
	beq	5f				@ plot
	mov	r0, r4				@ text end
	movs	r5, #0				@ r5 = field
1:	ldrb	r1, [r10, #MB_FIELD]		@ selected
	cmp	r1, r5				@ this one?
	bne	2f				@ no
	ldr	r1, =bd_t_sel			@ ">"
	bl	tm_cat				@ mark
2:	ldr	r1, =bd_t_fields		@ labels
	ldr	r1, [r1, r5, lsl #2]		@ of this field
	bl	tm_cat				@ label
	mov	r7, r0				@ end
	mov	r0, r5				@ field
	bl	bode_opt			@ value
	cmp	r5, #2				@ density?
	bne	3f				@ no
	movs	r1, #5				@ per decade
	lsls	r1, r0				@ 5, 10, 20
	b	4f				@ print
3:	mov	r1, r0				@ amplitude in 0.1 V
	cmp	r5, #3				@ amplitude?
	beq	4f				@ as it is
	ldr	r1, =bd_freqs			@ the list
	ldr	r1, [r1, r0, lsl #2]		@ Hz
4:	mov	r0, r7				@ end
	bl	tm_catu				@ number
	ldr	r1, =bd_t_sp			@ " "
	bl	tm_cat				@ space
	adds	r5, #1				@ next field
	cmp	r5, #4				@ all
	blo	1b				@ more
	b	8f				@ draw
5:	ldrb	r0, [r10, #MB_MSG]		@ a message?
	cmp	r0, #0				@ none
	beq	6f				@ marker
	bl	sw_msg				@ its text
	mov	r1, r0				@ text
	mov	r0, r4				@ buffer
	bl	tm_cat				@ copy
	ldrb	r1, [r10, #MB_MSG]		@ running?
	cmp	r1, #MSG_RUNNING		@ yes
	bne	8f				@ no
	ldr	r1, =bd_t_sp			@ " "
	bl	tm_cat				@ space
	ldrb	r1, [r10, #MB_POINT]		@ point
	adds	r1, #1				@ from 1
	bl	tm_catu				@ number
	ldr	r1, =bd_t_slash			@ "/"
	bl	tm_cat				@ of
	ldrb	r1, [r10, #MB_NPTS]		@ points
	bl	tm_catu				@ number
	b	8f				@ draw
6:	movs	r0, #0				@ empty
	strb	r0, [r4]			@ NUL
	ldrb	r0, [r10, #MB_NDONE]		@ points
	cmp	r0, #0				@ none
	beq	8f				@ empty line
	mov	r0, r10				@ block
	ldrb	r1, [r10, #MB_MARK]		@ marker
	bl	bd_row_text			@ its numbers
8:	movs	r0, #0				@ line 0
	mov	r1, r4				@ text
	movw	r2, #C_WHITE			@ colour
	bl	tm_line				@ draw
	pop	{r4, r5, r7, pc}		@ done

@ ----------------------------------------------------------------------------
@ bode_draw - r0 = block: the whole page: top line, the plot (or the table), bottom line. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	bode_draw, %function
bode_draw:
	push	{r4, r5, r6, r7, r8, r9, r10, r11, lr}	@ nine words
	sub	sp, #4				@ sp 8-byte aligned
	mov	r10, r0				@ r10 = block
	mov	r0, #STRIP_BYTES		@ the drawing buffer
	bl	alloc_units_of_32_bytes		@ from the allocator
	mov	r6, r0				@ r6 = buffer
	cmp	r0, #0				@ no memory?
	bne	1f				@ got it
	bl	trend_nomem			@ say so
	b	99f				@ done
1:	bl	bd_top				@ line 0
	ldrb	r4, [r10, #MB_SHOW]		@ r4 = what is shown
	cmp	r4, #2				@ table?
	bne	3f				@ plot
	@ table: 13 rows around the marker
	movs	r5, #1				@ r5 = line
	ldrb	r8, [r10, #MB_MARK]		@ r8 = first row's point
	subs	r8, r8, #6			@ marker in the middle
	it	mi				@ before the start
	movmi	r8, #0				@ from the start
2:	ldr	r7, =bd_t_none			@ empty row
	ldrb	r0, [r10, #MB_NDONE]		@ points
	cmp	r8, r0				@ inside?
	bhs	21f				@ no
	mov	r0, r10				@ block
	mov	r1, r8				@ point
	bl	bd_row_text			@ text
	mov	r7, r0				@ it
21:	movw	r2, #C_WHITE			@ colour
	ldrb	r0, [r10, #MB_MARK]		@ marker
	cmp	r8, r0				@ this row?
	it	eq				@ yes
	movweq	r2, #C_MARK			@ green
	mov	r0, r5				@ line
	mov	r1, r7				@ text
	bl	tm_line				@ draw
	add	r8, r8, #1			@ next point
	adds	r5, #1				@ next line
	cmp	r5, #14				@ lines 1..13
	blo	2b				@ more
	b	6f				@ bottom
3:	movs	r0, #0				@ x
	movs	r1, #16				@ the two rows under the top line
	mov	r2, #320			@ width
	movs	r3, #STRIP_TOP - 16		@ height
	bl	trend_region			@ cleared
	bl	trend_flush			@ to the screen
	movs	r0, #0				@ x
	movs	r1, #STRIP_END			@ the two rows above the bottom line
	mov	r2, #320			@ width
	movs	r3, #224 - STRIP_END		@ height
	bl	trend_region			@ cleared
	bl	trend_flush			@ to the screen
	movs	r7, #STRIP_TOP			@ r7 = first row of the strip
4:	rsb	r11, r7, #STRIP_END		@ rows left
	cmp	r11, #STRIP_ROWS		@ more than a strip?
	it	gt				@ yes
	movgt	r11, #STRIP_ROWS		@ one strip
	movs	r0, #0				@ x
	mov	r1, r7				@ y
	mov	r2, #320			@ width
	mov	r3, r11				@ height
	bl	trend_region			@ cleared strip
	bl	bd_strip			@ grid, marker, trace
	bl	trend_flush			@ to the screen
	add	r7, r7, r11			@ next strip
	cmp	r7, #STRIP_END			@ all rows?
	blo	4b				@ more
6:	add	r7, r10, #MB_LINE		@ bottom line text
	bl	bd_corners			@ "-3dB: ..."
	ldrb	r0, [r7]			@ anything?
	cmp	r0, #0				@ no
	bne	7f				@ yes
	ldr	r7, =bd_t_keys			@ the keys
7:	movs	r0, #14				@ line 14: y 224
	mov	r1, r7				@ text
	movw	r2, #C_3DB			@ colour
	bl	tm_line				@ draw
	mov	r0, r6				@ buffer
	bl	free_units_of_32_bytes		@ back
99:	add	sp, #4				@ drop
	pop	{r4, r5, r6, r7, r8, r9, r10, r11, pc}	@ done

	.ltorg

@ ----------------------------------------------------------------------------
@ bode_save - r0 = block (display task): the sweep as 2:/Bode/BODEnnn.CSV, the first free number.  The
@ storage lock is held over the whole operation; nothing is written while the drive is shared.  Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	bode_save, %function
bode_save:
	push	{r4, r5, r6, r7, r8, r9, r10, lr}	@ eight words
	sub	sp, #8				@ [sp] = bytes written
	mov	r4, r0				@ r4 = block
	movs	r0, #1				@ draw
	strb	r0, [r4, #MB_DIRTY]		@ the message
	ldrb	r0, [r4, #MB_NDONE]		@ a result?
	cmp	r0, #0				@ none
	beq	99f				@ nothing to save
	bl	storage_lock			@ held to 98
	movs	r5, #MSG_DRIVE			@ r5 = message
	ldr	r0, =V				@ USB variables
	ldrb	r0, [r0, #V_HOSTDRV]		@ drive shared?
	cmp	r0, #0				@ no
	bne	98f				@ nothing written
	movs	r5, #MSG_FILE			@ failure until done
	movw	r0, #0x102c			@ a file object
	bl	alloc_units_of_32_bytes		@ from the allocator
	mov	r6, r0				@ r6 = file object
	cmp	r0, #0				@ no memory?
	beq	98f				@ fail
	ldr	r0, =bd_dir			@ the folder
	bl	dir_create			@ nothing when it exists
	movs	r7, #1				@ r7 = number
1:	add	r0, r4, #MB_LINE		@ path buffer
	ldr	r1, =bd_path			@ "2:/Bode/BODE"
	bl	tm_cat				@ prefix
	movs	r1, #100			@ hundreds
	udiv	r2, r7, r1			@ digit
	adds	r3, r2, #48			@ character
	strb	r3, [r0], #1			@ append
	mls	r2, r1, r2, r7			@ rest
	movs	r1, #10				@ tens
	udiv	r3, r2, r1			@ digit
	mls	r2, r1, r3, r2			@ ones
	adds	r3, #48				@ character
	strb	r3, [r0], #1			@ append
	adds	r2, #48				@ character
	strb	r2, [r0], #1			@ append
	ldr	r1, =bd_ext			@ ".CSV"
	bl	tm_cat				@ extension
	mov	r0, r6				@ file
	add	r1, r4, #MB_LINE		@ path
	movs	r2, #6				@ write, only a new file
	bl	file_open			@ open
	cmp	r0, #0				@ opened?
	beq	2f				@ yes
	cmp	r0, #8				@ the name is taken?
	bne	97f				@ another error
	adds	r7, #1				@ next number
	cmp	r7, #1000			@ three digits
	blo	1b				@ try it
	b	97f				@ full
2:	add	r0, r4, #MB_LINE		@ header line
	ldr	r1, =bd_t_head			@ text
	bl	tm_cat				@ copy
	movs	r8, #0				@ r8 = point
	movs	r9, #0				@ r9 = write failed
3:	add	r0, r4, #MB_LINE		@ the line
	bl	tm_end				@ its end
	add	r2, r4, #MB_LINE		@ start
	subs	r2, r0, r2			@ length
	mov	r0, r6				@ file
	add	r1, r4, #MB_LINE		@ bytes
	str	r2, [sp, #4]			@ expected
	movs	r3, #0				@ count preset
	str	r3, [sp]			@ nothing yet
	mov	r3, sp				@ count
	bl	file_write			@ write
	ldr	r1, [sp]			@ written
	ldr	r2, [sp, #4]			@ expected
	cmp	r1, r2				@ all?
	it	ne				@ short
	movne	r0, #1				@ failed
	orr	r9, r9, r0			@ any failure
	ldrb	r0, [r4, #MB_NDONE]		@ points
	cmp	r8, r0				@ all written?
	bhs	4f				@ close
	mov	r0, r4				@ block
	mov	r1, r8				@ point
	bl	bd_point			@ address
	mov	r10, r0				@ r10 = point
	add	r0, r4, #MB_LINE		@ line
	vldr	s0, [r10, #P_F]			@ frequency
	bl	tm_catg				@ number
	ldr	r1, =bd_t_comma			@ ","
	bl	tm_cat				@ separator
	mov	r7, r0				@ end
	mov	r0, r10				@ point
	bl	bd_db				@ gain
	mov	r0, r7				@ end
	bl	tm_catg				@ number
	ldr	r1, =bd_t_comma			@ ","
	bl	tm_cat				@ separator
	mov	r7, r0				@ end
	mov	r0, r10				@ point
	bl	bd_deg				@ phase
	mov	r0, r7				@ end
	bl	tm_catg				@ number
	ldr	r1, =bd_t_comma			@ ","
	bl	tm_cat				@ separator
	ldr	r1, [r10, #P_FLAGS]		@ flags
	bl	tm_catu				@ number
	ldr	r1, =bd_t_crlf			@ line end
	bl	tm_cat				@ append
	add	r8, r8, #1			@ next point
	b	3b				@ write it
4:	mov	r0, r6				@ file
	bl	file_close			@ close
	orr	r9, r9, r0			@ close error
	cmp	r9, #0				@ all well?
	it	eq				@ yes
	moveq	r5, #MSG_SAVED			@ "saved"
97:	mov	r0, r6				@ file object
	bl	free_units_of_32_bytes		@ back
98:	strb	r5, [r4, #MB_MSG]		@ what happened
	bl	storage_unlock			@ release
99:	add	sp, #8				@ drop
	pop	{r4, r5, r6, r7, r8, r9, r10, pc}	@ done

	.ltorg

bd_t_3db:	.asciz	"-3dB:"
bd_t_sp:	.asciz	" "
bd_t_hz:	.asciz	"Hz"
bd_t_hzs:	.asciz	"Hz  "
bd_t_dbs:	.asciz	"dB  "
bd_t_deg:	.asciz	"deg"
bd_t_bang:	.asciz	" !"
bd_t_sel:	.asciz	">"
bd_t_slash:	.asciz	"/"
bd_t_none:	.asciz	""
bd_t_keys:	.asciz	"2 through  15 sweep  4 view  9 save"
bd_t_f0:	.asciz	"from "
bd_t_f1:	.asciz	"to "
bd_t_f2:	.asciz	"/dec "
bd_t_f3:	.asciz	"amp0.1V "
bd_dir:		.asciz	"2:/Bode"
bd_path:	.asciz	"2:/Bode/BODE"
bd_ext:		.asciz	".CSV"
bd_t_head:	.asciz	"frequency_hz,gain_db,phase_deg,flags\r\n"
bd_t_comma:	.asciz	","
bd_t_crlf:	.asciz	"\r\n"
	.p2align 2
bd_t_fields:	.word	bd_t_f0, bd_t_f1, bd_t_f2, bd_t_f3
