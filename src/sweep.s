@ sweep.s - the core shared by the Bode plot (src/bode.s) and the capacitor ESR (src/esr.s), design r5.2 / r5.3
@ with the corrections R3, R5, R6, R8, R22: the generator driven by the tool, the scope set by the key task,
@ one single-bin Fourier sum per capture in the osc task, and the state machine of the display task.  The
@ settings page 0x08006000 and the calibration words are neither written nor read here.
@ Part of the FNIRSI 2C53T firmware rewrite (hand-written Thumb-2 assembly).
@
@ Owners: the key task sets MB_CMD and does the scope changes (tool_job); the display task alone takes, fills
@ and frees the block and runs the states; the osc task (sw_capture) adds to the sums only while MB_ARMED and
@ does not block.  The generator bytes 0x20000F50..59 are not written: closing reloads the table and timer
@ from them (sw_close_hook).
@
@ Signal path: CH1 and CH2 rings of 1024 samples each (both channels on), H = (CH2 / CH1) in volts.  The
@ frequency of the sum is taken from the rising crossings of CH1, so no sample-spacing table enters H; the
@ table only serves to flag a period that differs from the set one by more than a sample.

	.syntax unified
	.arch armv7e-m
	.fpu fpv4-sp-d16
	.thumb

	.include "src/parts/reserved_ram.inc"
	.include "src/parts/tools.inc"
	.include "src/parts/sweep.inc"
	.include "src/parts/usb_ctl.inc"

	.equ	RAM_BASE,	0x200000F8
	.equ	RING1,		0x200006A8	@ channel 2's ring follows at + 1024
	.equ	IF_CLIP1,	0x100		@ internal bits of MB_FLAGS: channel 1 clipped
	.equ	IF_CLIP2,	0x200		@ channel 2 clipped
	.equ	VDIV_MAX,	9		@ highest V/div step
	.equ	RANGE_TRIES,	12		@ range changes of one point
	.equ	SWING_MIN,	48		@ codes: below it the range goes down
	.equ	TICKS_2400K,	2400000		@ 240 MHz / 100 table points: ticks per second of one point

	.section .text.sweep,"ax",%progbits
	.p2align 2

@ ============================================================================
@ key task: open, close, keys, the scope changes
@ ============================================================================

@ ----------------------------------------------------------------------------
@ sw_qhold - keeps the software trigger type in T_QSAVE and switches it off (a rejected capture would reach
@ no tool).  Leaf; changes r0, r1.
@ ----------------------------------------------------------------------------
	.global	sw_qhold
	.thumb_func
	.type	sw_qhold, %function
sw_qhold:
	ldr	r0, =V4 + V5_PTR		@ the tools block
	ldr	r0, [r0]			@ read it
	cbz	r0, 9f				@ none
	ldrb	r1, [r0, #Q_TYPE]		@ trigger type
	strb	r1, [r0, #T_QSAVE]		@ kept
	movs	r1, #0				@ off
	strb	r1, [r0, #Q_TYPE]		@ no qualifier
	strb	r1, [r0, #Q_VERDICT]		@ nothing rejected
9:	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ sw_qback - the software trigger type back.  Leaf; changes r0, r1.
@ ----------------------------------------------------------------------------
	.global	sw_qback
	.thumb_func
	.type	sw_qback, %function
sw_qback:
	ldr	r0, =V4 + V5_PTR		@ the tools block
	ldr	r0, [r0]			@ read it
	cbz	r0, 9f				@ none
	ldrb	r1, [r0, #T_QSAVE]		@ the kept type
	strb	r1, [r0, #Q_TYPE]		@ back
9:	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ sw_open - the part of the open hooks of Bode and ESR (key task): qualifier held, the scope running with
@ Auto trigger.  Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	sw_open
	.thumb_func
	.type	sw_open, %function
sw_open:
	push	{r4, lr}			@ keep lr
	bl	sw_qhold			@ no qualifier while the tool runs
	ldr	r0, =V4 + V5_PTR		@ the tools block
	ldr	r0, [r0]			@ read it (tool_open checked it)
	movs	r1, #1				@ the scope is set running once the tool's
	strb	r1, [r0, #T_ACT]		@ block is there (tool_job)
	pop	{r4, pc}			@ done

@ ----------------------------------------------------------------------------
@ sw_cfg_post - asks the display task to write TOOLS.BIN when a saved value changed.  Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	sw_cfg_post
	.thumb_func
	.type	sw_cfg_post, %function
sw_cfg_post:
	ldr	r0, =V4 + V5_PTR		@ the tools block
	ldr	r0, [r0]			@ read it
	cbz	r0, 9f				@ none
	ldrb	r0, [r0, #T_DIRTY]		@ changed?
	cbz	r0, 9f				@ no
	movs	r0, #CFG_CODE			@ write the file
	b.w	tools_post			@ tools.s: display queue
9:	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ sw_close_hook - close hook of Bode and ESR (key task, V4_TR_ON is 0 already): the user's generator table,
@ frequency and output from the untouched bytes 0x20000F50..59, the qualifier back, TOOLS.BIN if changed.
@ The scope is put back by tool_restore_hw afterwards.  Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	sw_close_hook
	.thumb_func
	.type	sw_close_hook, %function
sw_close_hook:
	push	{r4, lr}			@ keep lr
	bl	fill_output_waveform_table	@ the user's table
	bl	fn_08029d40			@ the user's frequency, output on or off
	bl	sw_qback			@ software trigger back
	bl	sw_cfg_post			@ setup to the drive
	pop	{r4, pc}			@ done

@ ----------------------------------------------------------------------------
@ sw_key_common - r0 = key (key task): the keys every measuring tool takes alike.  Output: r0 = 0 the
@ tool's own key, 1 taken, 2 the tool is closed and the key goes on.  Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	sw_key_common
	.thumb_func
	.type	sw_key_common, %function
sw_key_common:
	push	{r4, lr}			@ r4 = key
	mov	r4, r0				@ keep it
	ldr	r0, =UI_PAGE			@ the page byte
	ldrb	r0, [r0]			@ read it
	and	r0, r0, #0x7F			@ without the low battery bit
	cmp	r0, #8				@ still the tool page?
	beq	1f				@ yes
	bl	tool_abandon			@ changed elsewhere: close
	b	5f				@ the key goes on
1:	cmp	r4, #10				@ back
	beq	2f				@ close
	cmp	r4, #22				@ main menu key
	beq	2f				@ close
	cmp	r4, #1				@ power
	beq	4f				@ leave, then act
	cmp	r4, #17				@ page keys 17..19
	blo	6f				@ below
	cmp	r4, #19				@ up to 19
	bls	4f				@ a page key
6:	movs	r0, #0				@ the tool's own
	pop	{r4, pc}			@ done
2:	bl	tool_close			@ back to the page it was opened from
	movs	r0, #1				@ taken
	pop	{r4, pc}			@ done
4:	bl	tool_close			@ leave
5:	movs	r0, #2				@ the key goes on
	pop	{r4, pc}			@ done

@ ----------------------------------------------------------------------------
@ tool_job - key task (queue code TOOLJOB_CODE): the scope change a tool asked for.  First the change the
@ open owes (T_ACT, set by the open hooks, posted once the kind's block exists): Bode / ESR: the scope runs
@ with Auto; UART send: the generator output goes to the idle level; eye: a stopped scope is started
@ (T_EFORCED).  Then the sweep or send request.  UART send has its own
@ (uartsend.s).  Bode / ESR: both channels with MB_WVD1 / MB_WVD2, offset 0, coupling MB_WDC, and time base
@ MB_WTB, through the SCOPE_CHANNEL / SCOPE_TIMEBASE jobs with the page byte borrowed as 2; MB_REQ = 2
@ done, 3 failed.  Before any request, the change the open owes (T_ACT, set by the open hooks and posted
@ once the kind's block exists): Bode / ESR: the scope runs with Auto; UART send: the generator output goes
@ to the idle level; eye: a stopped scope is started (T_EFORCED).  Nothing without the block of the open
@ visit (tool_owner): a code left over from an earlier one changes nothing.  Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	tool_job
	.thumb_func
	.type	tool_job, %function
tool_job:
	push	{r4, r5, r6, r7, r8, lr}	@ six words
	sub	sp, #8				@ [sp] = job payload
	ldr	r0, =V4				@ the variables
	ldrb	r1, [r0, #V4_TR_ON]		@ tool open?
	cmp	r1, #0				@ closed
	beq.w	9f				@ nothing
	ldr	r2, [r0, #V5_PTR]		@ the tools block
	cmp	r2, #0				@ none?
	beq.w	9f				@ nothing
	bl	tool_owner			@ tools.s: the block of this visit
	cmp	r0, #0				@ none?
	beq.w	9f				@ nothing
	ldr	r0, =V4				@ the variables
	ldr	r2, [r0, #V5_PTR]		@ the tools block
	ldrb	r1, [r2, #T_ACT]		@ the open's change owed?
	cmp	r1, #2				@ posted: its block is there
	bne	12f				@ no: its request
	movs	r1, #0				@ once
	strb	r1, [r2, #T_ACT]		@ taken
	ldrb	r1, [r0, #V5_KIND]		@ which tool
	cmp	r1, #TK_UART			@ UART send?
	bne	10f				@ no
	bl	ua_level			@ level
	bl	ua_high				@ its code
	bl	ua_idle				@ the line idles high
	b	12f				@ on to its request
10:	cmp	r1, #TK_EYE			@ eye diagram?
	bne	11f				@ Bode, ESR
	ldr	r0, =RAM_BASE			@ settings
	ldrb	r0, [r0, #0x2e]			@ run flag
	cmp	r0, #0				@ running?
	bne.w	9f				@ yes: nothing to change
	movs	r0, #1				@ started by the eye
	strb	r0, [r2, #T_EFORCED]		@ note it for the close
11:	bl	trend_scope_force		@ run with Auto, remembering mode and run
12:	ldr	r0, =V4				@ the variables
	ldrb	r1, [r0, #V5_KIND]		@ which tool
	cmp	r1, #TK_UART			@ UART send?
	bne	1f				@ no
	bl	ua_job				@ uartsend.s: scope set and armed
	b	9f				@ done
1:	cmp	r1, #TK_BODE			@ Bode
	beq	2f				@ yes
	cmp	r1, #TK_ESR			@ ESR
	bne	9f				@ another tool: nothing
2:	ldr	r0, [r0, #V5_PTR]		@ the tools block
	cmp	r0, #0				@ none?
	beq	9f				@ nothing
	ldr	r4, [r0, #T_MPTR]		@ r4 = measuring block
	cmp	r4, #0				@ none?
	beq	9f				@ nothing
	ldrb	r0, [r4, #MB_REQ]		@ asked?
	cmp	r0, #1				@ yes
	bne	9f				@ no
	movs	r0, #2				@ the scope page for the jobs
	bl	page_borrow			@ trend.s: borrowed
	mov	r6, r0				@ r6 = as it was
	movs	r7, #0				@ r7 = channel
	movs	r8, #0				@ r8 = status
3:	strb	r7, [sp, #0]			@ payload: channel
	movs	r0, #1				@ enabled
	strb	r0, [sp, #1]			@ payload
	add	r0, r4, r7			@ per channel
	ldrb	r0, [r0, #MB_WVD1]		@ V/div step
	strb	r0, [sp, #2]			@ payload
	movs	r0, #0				@ offset: centre
	strb	r0, [sp, #3]			@ payload
	ldrb	r0, [r4, #MB_WDC]		@ coupling bits
	lsrs	r0, r7				@ this channel's
	and	r0, r0, #1			@ 0 AC, 1 DC
	strb	r0, [sp, #4]			@ payload
	ldr	r0, =RAM_BASE + 6		@ probes
	ldrb	r0, [r0, r7]			@ kept as it is
	strb	r0, [sp, #5]			@ payload
	movs	r0, #0				@ FFT off
	strb	r0, [sp, #6]			@ payload
	mov	r0, sp				@ the payload
	bl	job_scope_channel		@ keys, as SCOPE_CHANNEL
	orr	r8, r8, r0			@ any failure
	adds	r7, #1				@ next channel
	cmp	r7, #2				@ both
	blo	3b				@ the other
	ldrb	r0, [r4, #MB_WTB]		@ time base
	strb	r0, [sp, #0]			@ payload
	mov	r0, sp				@ the payload
	bl	job_scope_timebase		@ keys, as SCOPE_TIMEBASE
	orr	r8, r8, r0			@ any failure
	mov	r0, r6				@ the byte as it was
	bl	page_return			@ trend.s: back, a warning set meanwhile kept
	movs	r0, #2				@ done
	cmp	r8, #0				@ a failure?
	it	ne				@ yes
	movne	r0, #3				@ failed
	strb	r0, [r4, #MB_REQ]		@ told to the display task
9:	add	sp, #8				@ drop the payload
	pop	{r4, r5, r6, r7, r8, pc}	@ done

	.ltorg

@ ============================================================================
@ display task: blocks
@ ============================================================================

@ ----------------------------------------------------------------------------
@ sw_gc_one - r0 = T_MPTR or T_UPTR: frees that block when the tool page is closed or its tag is not
@ (kind << 8 | session) of the open tool.  Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	sw_gc_one, %function
sw_gc_one:
	ldr	r1, =V4				@ the variables
	ldr	r2, [r1, #V5_PTR]		@ the tools block
	cbz	r2, 9f				@ none
	add	r2, r2, r0			@ the pointer word
	ldr	r0, [r2]			@ the block
	cbz	r0, 9f				@ none
	ldrb	r3, [r1, #V4_TR_ON]		@ tool open?
	cbz	r3, 1f				@ no: free
	ldrb	r3, [r1, #V5_KIND]		@ kind
	ldrb	r1, [r1, #V4_TR_SESSION]	@ session
	orr	r3, r1, r3, lsl #8		@ the tag of this visit
	ldr	r1, [r0, #MB_TAG]		@ the block's tag
	cmp	r1, r3				@ same?
	beq	9f				@ keep it
1:	mrs	r1, primask			@ unpublish first
	cpsid	i				@ hold the other tasks off
	movs	r3, #0				@ no block
	str	r3, [r2]			@ gone
	msr	primask, r1			@ interrupts as before
	b.w	free_units_of_32_bytes		@ back to the allocator
9:	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ sw_gc - display task (tool_display): stale Bode / ESR / UART blocks go.  Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	sw_gc
	.thumb_func
	.type	sw_gc, %function
sw_gc:
	push	{r4, lr}			@ keep lr
	movs	r0, #T_MPTR			@ Bode / ESR
	bl	sw_gc_one			@ free when stale
	movs	r0, #T_UPTR			@ UART send
	bl	sw_gc_one			@ free when stale
	pop	{r4, pc}			@ done

@ ----------------------------------------------------------------------------
@ sw_take - r0 = T_MPTR or T_UPTR, r1 = bytes (a multiple of 32): the tool's block, taken, zeroed, tagged
@ and published once per visit.  When that fails: "no memory" once, and CLOSE_CODE to the key task, which
@ closes the page and gives back what it reserved (a full queue: tried again next frame).  Output: r0 = block
@ or 0, r1 = 1 when it is new.  Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	sw_take
	.thumb_func
	.type	sw_take, %function
sw_take:
	push	{r4, r5, r6, r7, r8, lr}	@ six words
	mov	r7, r1				@ r7 = bytes
	ldr	r5, =V4				@ r5 = variables
	ldr	r4, [r5, #V5_PTR]		@ the tools block
	cmp	r4, #0				@ none?
	beq	8f				@ no tool
	add	r4, r4, r0			@ r4 = pointer word
	ldr	r0, [r4]			@ the block
	movs	r1, #0				@ not new
	cmp	r0, #0				@ there?
	bne	9f				@ yes
	ldrb	r6, [r5, #V4_TR_SESSION]	@ r6 = session
	ldrb	r0, [r5, #V4_TR_NOMEM]		@ refused in
	cmp	r0, r6				@ this visit?
	beq	8f				@ said already
	mov	r0, r7				@ bytes
	bl	alloc_units_of_32_bytes		@ from the allocator
	mov	r8, r0				@ r8 = block
	cmp	r0, #0				@ no memory?
	bne	1f				@ got it
	bl	trend_nomem			@ trend.s: say so
	strb	r6, [r5, #V4_TR_NOMEM]		@ note the visit, before the key task looks
	movs	r0, #CLOSE_CODE			@ close the page
	push	{r0, r1}			@ the queue item
	ldr	r0, =KEY_QUEUE			@ key queue
	ldr	r0, [r0]			@ handle
	mov	r1, sp				@ the code
	movs	r2, #0				@ do not wait
	bl	queue_send_timeout		@ post
	add	sp, #8				@ drop
	cmp	r0, #1				@ sent?
	beq	8f				@ yes
	movs	r0, #0				@ full
	strb	r0, [r5, #V4_TR_NOMEM]		@ next frame again
	b	8f				@ none
1:	mov	r1, r7				@ bytes
	bl	trend_zero			@ cleared
	ldrb	r0, [r5, #V5_KIND]		@ the kind
	orr	r0, r6, r0, lsl #8		@ tag
	str	r0, [r8, #MB_TAG]		@ of this visit
	dmb					@ the contents before the pointer
	str	r8, [r4]			@ published
	mov	r0, r8				@ the block
	movs	r1, #1				@ new
	b	9f				@ done
8:	movs	r0, #0				@ none
	movs	r1, #0				@ not new
9:	pop	{r4, r5, r6, r7, r8, pc}	@ done

	.ltorg

@ ============================================================================
@ display task: generator and scope of one point
@ ============================================================================

@ ----------------------------------------------------------------------------
@ sw_freq - r0 = block, r1 = wanted frequency in Hz (1..50000): the prescaler and period of the generator
@ timer with the least error (clock 240 MHz, 100 table points a cycle) into MB_PSC / MB_ARR, the realised
@ frequency into MB_F.  Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	sw_freq
	.thumb_func
	.type	sw_freq, %function
sw_freq:
	push	{r4, r5, r6, r7, r8, r9, r10, lr}	@ eight words
	mov	r4, r0				@ r4 = block
	mov	r5, r1				@ r5 = frequency
	ldr	r6, =TICKS_2400K		@ r6 = point ticks a second
	udiv	r0, r6, r5			@ ticks of a point
	movw	r1, #0xFFFF			@ one below 65536
	add	r0, r0, r1			@ round up
	lsrs	r7, r0, #16			@ r7 = smallest divider
	cmp	r7, #0				@ at least one
	it	eq				@ zero
	moveq	r7, #1				@ one
	add	r8, r7, #64			@ r8 = dividers tried
	mov	r9, #-1				@ r9 = best error
1:	mul	r0, r7, r5			@ divider x frequency
	add	r1, r6, r0, lsr #1		@ rounded
	udiv	r1, r1, r0			@ r1 = period
	cmp	r1, #0				@ at least one
	it	eq				@ zero
	moveq	r1, #1				@ one
	cmp	r1, #0x10000			@ fits 16 bits?
	bhi	3f				@ no
	mls	r2, r0, r1, r6			@ error
	cmp	r2, #0				@ negative?
	it	lt				@ yes
	rsblt	r2, r2, #0			@ its size
	cmp	r2, r9				@ better?
	bhs	3f				@ no
	mov	r9, r2				@ best error
	mov	r10, r1				@ best period
	subs	r0, r7, #1			@ register value
	strh	r0, [r4, #MB_PSC]		@ prescaler
	subs	r0, r1, #1			@ register value
	strh	r0, [r4, #MB_ARR]		@ period
	cmp	r2, #0				@ exact?
	beq	4f				@ done
3:	adds	r7, #1				@ next divider
	cmp	r7, r8				@ all tried?
	blo	1b				@ more
4:	ldrh	r0, [r4, #MB_PSC]		@ prescaler
	adds	r0, #1				@ divider
	ldrh	r1, [r4, #MB_ARR]		@ period
	adds	r1, #1				@ counts
	muls	r0, r1, r0			@ ticks of a point
	vmov	s0, r0				@ as integer
	vcvt.f32.u32	s0, s0			@ as float
	vmov	s1, r6				@ point ticks a second
	vcvt.f32.u32	s1, s1			@ as float
	vdiv.f32	s0, s1, s0		@ realised frequency
	vstr	s0, [r4, #MB_F]			@ kept
	pop	{r4, r5, r6, r7, r8, r9, r10, pc}	@ done

@ ----------------------------------------------------------------------------
@ sw_gen - r0 = block, r1 = amplitude 1..30: the tool's sine table (once a visit) and the timer of MB_PSC /
@ MB_ARR, running.  The DMA stays circular.  Nothing unless the block is that of the open visit (tool_owner).
@ Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	sw_gen
	.thumb_func
	.type	sw_gen, %function
sw_gen:
	push	{r4, r5, r6, lr}		@ work registers
	mov	r4, r0				@ r4 = block
	mov	r5, r1				@ r5 = amplitude
	mrs	r12, primask			@ the key task must not close meanwhile
	cpsid	i				@ hold it off
	bl	tool_owner			@ tools.s: the block of the open visit
	cmp	r0, r4				@ this one?
	bne	9f				@ no: the generator is not ours
	ldrb	r0, [r4, #MB_TABLE]		@ table written?
	cmp	r0, #0				@ no
	bne	2f				@ yes
	ldr	r1, =d_0804d848			@ the built-in sine
	ldr	r2, =GEN_TABLE			@ the DMA table
	movs	r3, #0				@ r3 = index
1:	ldrh	r0, [r1, r3, lsl #1]		@ sine value
	muls	r0, r5, r0			@ x amplitude
	movs	r6, #33				@ full scale amplitude
	udiv	r0, r0, r6			@ scaled
	adds	r0, #20				@ the output floor
	strh	r0, [r2, r3, lsl #1]		@ table entry
	adds	r3, #1				@ next
	cmp	r3, #100			@ all points
	blo	1b				@ more
	movs	r0, #1				@ written
	strb	r0, [r4, #MB_TABLE]		@ mark
2:	ldr	r1, =GEN_TMR			@ the generator timer
	ldrh	r0, [r4, #MB_PSC]		@ prescaler
	str	r0, [r1, #0x28]			@ set
	ldrh	r0, [r4, #MB_ARR]		@ period
	str	r0, [r1, #0x2c]			@ set
	ldr	r0, [r1, #0x14]			@ event register
	orr	r0, r0, #1			@ load them now
	str	r0, [r1, #0x14]			@ update event
	ldr	r0, [r1]			@ control
	orr	r0, r0, #1			@ counter on
	str	r0, [r1]			@ running
9:	msr	primask, r12			@ interrupts as before
	pop	{r4, r5, r6, pc}		@ done

@ ----------------------------------------------------------------------------
@ sw_tb - s0 = frequency. Output: r0 = the finest time base 4..19 whose 1024 samples hold five and a half
@ cycles (room for five rising crossings), 19 when none does.  Leaf; changes r1, r2, s1, s2.
@ ----------------------------------------------------------------------------
	.global	sw_tb
	.thumb_func
	.type	sw_tb, %function
sw_tb:
	movs	r0, #4				@ first index tried
	ldr	r1, =dc_spacing_ns		@ ns per sample
1:	ldr	r2, [r1, r0, lsl #2]		@ of this index
	vmov	s1, r2				@ as integer
	vcvt.f32.u32	s1, s1			@ as float
	vmul.f32	s1, s1, s0		@ ns x Hz
	ldr	r2, =0x4AA3E9AC			@ 5.5 cycles, 5.5e9 / 1024: five rising crossings
	vmov	s2, r2				@ the bound
	vcmp.f32	s1, s2			@ enough cycles?
	vmrs	APSR_nzcv, fpscr		@ flags
	bge	2f				@ yes
	adds	r0, #1				@ coarser
	cmp	r0, #19				@ the last one
	blo	1b				@ try it
2:	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ sw_begin - r0 = block, r1 = frequency in Hz: the next point: timer values, time base, no range change yet.
@ Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	sw_begin
	.thumb_func
	.type	sw_begin, %function
sw_begin:
	push	{r4, lr}			@ r4 = block
	mov	r4, r0				@ keep it
	bl	sw_freq				@ MB_PSC, MB_ARR, MB_F
	vldr	s0, [r4, #MB_F]			@ realised frequency
	bl	sw_tb				@ time base
	strb	r0, [r4, #MB_WTB]		@ wanted
	movs	r0, #0				@ no range change yet
	strb	r0, [r4, #MB_TRIES]		@ tries
	strb	r0, [r4, #MB_ARMED]		@ not accumulating
	movs	r0, #SW_CFG			@ set the scope
	strb	r0, [r4, #MB_STATE]		@ state
	pop	{r4, pc}			@ done

@ ----------------------------------------------------------------------------
@ sw_scope_ok - r0 = block. Output: r0 = 1 when the scope already reads as wanted.  Leaf; changes r1..r3.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	sw_scope_ok, %function
sw_scope_ok:
	ldr	r1, =RAM_BASE			@ settings
	ldrb	r2, [r1, #0x14]			@ channels on
	cmp	r2, #3				@ both?
	bne	8f				@ no
	ldrh	r2, [r1, #2]			@ both V/div steps
	ldrh	r3, [r0, #MB_WVD1]		@ both wanted
	cmp	r2, r3				@ same?
	bne	8f				@ no
	ldrh	r2, [r1, #4]			@ both offsets
	cmp	r2, #0				@ centre?
	bne	8f				@ no
	ldrh	r2, [r1, #0x0a]			@ both FFT flags
	cmp	r2, #0				@ off?
	bne	8f				@ no
	ldrb	r3, [r0, #MB_WDC]		@ wanted coupling bits
	ldrb	r2, [r1, #0]			@ channel 1: 0 AC
	cmp	r2, #0				@ DC?
	it	ne				@ yes
	movne	r2, #1				@ 1
	eors	r2, r3				@ against the wanted bit
	lsls	r2, r2, #31			@ bit 0
	bne	8f				@ differs
	ldrb	r2, [r1, #1]			@ channel 2
	cmp	r2, #0				@ DC?
	it	ne				@ yes
	movne	r2, #1				@ 1
	eor	r2, r2, r3, lsr #1		@ against bit 1
	lsls	r2, r2, #31			@ bit 0
	bne	8f				@ differs
	ldrb	r2, [r1, #0x2d]			@ time base
	ldrb	r3, [r0, #MB_WTB]		@ wanted
	cmp	r2, r3				@ same?
	bne	8f				@ no
	movs	r0, #1				@ as wanted
	bx	lr				@ done
8:	movs	r0, #0				@ to be set
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ sw_wait - r0 = block: the signal is given 2 cycles, at least 100 ms.  Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	sw_wait
	.thumb_func
	.type	sw_wait, %function
sw_wait:
	ldr	r1, =0x44FA0000			@ 2000.0: ms of two cycles at 1 Hz
	vmov	s0, r1				@ numerator
	vldr	s1, [r0, #MB_F]			@ frequency
	vdiv.f32	s0, s0, s1		@ ms
	vcvt.u32.f32	s0, s0			@ as integer
	vmov	r1, s0				@ r1 = ms
	cmp	r1, #100			@ at least 100
	it	lo				@ shorter
	movlo	r1, #100			@ 100
	ldr	r2, =TICKS			@ tick count
	ldr	r2, [r2]			@ now
	add	r1, r1, r2			@ the end of the wait
	str	r1, [r0, #MB_DEAD]		@ kept
	movs	r1, #SW_SETTLE			@ waiting
	strb	r1, [r0, #MB_STATE]		@ state
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ sw_stop - r0 = block, r1 = MSG_*: the sweep ends or is ended.  Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	sw_stop
	.thumb_func
	.type	sw_stop, %function
sw_stop:
	movs	r2, #0				@ idle
	strb	r2, [r0, #MB_ARMED]		@ the osc task adds nothing more
	strb	r2, [r0, #MB_STATE]		@ state
	strb	r2, [r0, #MB_REQ]		@ nothing asked
	strb	r2, [r0, #MB_SETTLE]		@ no charge wait
	strb	r1, [r0, #MB_MSG]		@ what to say
	movs	r3, #1				@ draw
	strb	r3, [r0, #MB_DIRTY]		@ again
	push	{r4, lr}
	mov	r4, r0				@ r4 = block
	mrs	r12, primask			@ the key task must not close meanwhile
	cpsid	i				@ held off
	bl	tool_owner			@ tools.s: the block of the open visit
	cmp	r0, r4				@ this one?
	bne	9f				@ no: the flag is another's
	ldr	r1, =V4 + V5_PTR		@ the tools block
	ldr	r1, [r1]			@ read it
	movs	r2, #0				@ auto shutdown
	strb	r2, [r1, #T_NOSLEEP]		@ as set
9:	msr	primask, r12			@ interrupts as before
	pop	{r4, pc}			@ done

@ ----------------------------------------------------------------------------
@ sw_amp - r0 = block. Output: r0 = generator amplitude of the open tool (1..30): 30 for ESR, the Bode
@ setup else.  Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	sw_amp, %function
sw_amp:
	ldr	r0, =V4				@ the variables
	ldrb	r0, [r0, #V5_KIND]		@ kind
	cmp	r0, #TK_BODE			@ Bode?
	beq.w	bode_amp			@ bode.s
	movs	r0, #30				@ ESR: 3 V
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ sw_step - r0 = block (display task, every call): the state machine of the running sweep.  Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	sw_step
	.thumb_func
	.type	sw_step, %function
sw_step:
	push	{r4, r5, r6, lr}		@ work registers
	sub	sp, #8				@ [sp] = queue item
	mov	r4, r0				@ r4 = block
	ldr	r0, =TICKS			@ tick count
	ldr	r5, [r0]			@ r5 = now
	ldrb	r0, [r4, #MB_STATE]		@ state
	cmp	r0, #SW_CFG			@ set the scope?
	beq	1f				@ yes
	cmp	r0, #SW_KEYWAIT			@ waiting for the key task?
	beq	3f				@ yes
	cmp	r0, #SW_SETTLE			@ waiting for the signal?
	beq	5f				@ yes
	cmp	r0, #SW_CAP			@ accumulating?
	beq	6f				@ yes
	b	9f				@ idle
1:	mov	r0, r4				@ block
	bl	sw_scope_ok			@ as wanted already?
	cmp	r0, #0				@ no
	bne	4f				@ yes: on to the signal
	movs	r0, #1				@ asked
	strb	r0, [r4, #MB_REQ]		@ the request
	movs	r0, #TOOLJOB_CODE		@ queue code
	str	r0, [sp]			@ on the stack
	ldr	r0, =KEY_QUEUE			@ key queue
	ldr	r0, [r0]			@ handle
	mov	r1, sp				@ the code
	movs	r2, #0				@ do not wait
	bl	queue_send_timeout		@ post
	cmp	r0, #1				@ sent?
	bne	9f				@ full: next frame again
	ldrb	r0, [r4, #MB_REQ]		@ the key task may have run already
	movs	r1, #SW_KEYWAIT			@ wait for its answer
	strb	r1, [r4, #MB_STATE]		@ state
	cmp	r0, #1				@ still asked?
	beq	9f				@ next frame
3:	ldrb	r0, [r4, #MB_REQ]		@ the answer
	cmp	r0, #1				@ none yet?
	beq	9f				@ wait
	cmp	r0, #3				@ failed?
	bne	4f				@ done
	mov	r0, r4				@ block
	movs	r1, #MSG_BUSY			@ "scope busy"
	bl	sw_stop				@ give up
	b	9f				@ done
4:	movs	r0, #0				@ nothing asked
	strb	r0, [r4, #MB_REQ]		@ clear
	mov	r0, r4				@ block
	bl	sw_amp				@ amplitude
	mov	r1, r0				@ r1 = amplitude
	mov	r0, r4				@ block
	bl	sw_gen				@ the signal
	mov	r0, r4				@ block
	bl	sw_wait				@ let it settle
	b	9f				@ done
5:	ldr	r0, [r4, #MB_DEAD]		@ end of the wait
	subs	r0, r5, r0			@ past it?
	bmi	9f				@ no
	movs	r0, #0				@ zero
	str	r0, [r4, #MB_HRE]		@ sums cleared
	str	r0, [r4, #MB_HIM]		@ imaginary
	str	r0, [r4, #MB_A1]		@ CH1 amplitude
	str	r0, [r4, #MB_A2C]		@ CH2 counts
	str	r0, [r4, #MB_FLAGS]		@ flags
	str	r0, [r4, #MB_PP1]		@ both swings
	strb	r0, [r4, #MB_COUNT]		@ captures
	strb	r0, [r4, #MB_NGOOD]		@ good ones
	movs	r0, #1				@ drop one
	strb	r0, [r4, #MB_SKIP]		@ the first capture
	ldrb	r0, [r4, #MB_WANT]		@ captures wanted
	movw	r1, #1000			@ ms allowed for each
	mul	r0, r0, r1			@ for all
	addw	r0, r0, #3000			@ and a margin
	add	r0, r0, r5			@ from now
	str	r0, [r4, #MB_DEAD]		@ the latest end
	movs	r0, #SW_CAP			@ accumulating
	strb	r0, [r4, #MB_STATE]		@ state
	dmb					@ the sums before the flag
	movs	r0, #1				@ armed
	strb	r0, [r4, #MB_ARMED]		@ the osc task adds from here
	b	9f				@ done
6:	ldrb	r0, [r4, #MB_COUNT]		@ captures taken
	ldrb	r1, [r4, #MB_WANT]		@ wanted
	cmp	r0, r1				@ enough?
	bhs	7f				@ yes
	ldr	r0, [r4, #MB_DEAD]		@ the latest end
	subs	r0, r5, r0			@ past it?
	bmi	9f				@ no
	mov	r0, r4				@ block
	movs	r1, #MSG_BUSY			@ no captures: "scope busy"
	bl	sw_stop				@ give up
	b	9f				@ done
7:	movs	r0, #0				@ not armed
	strb	r0, [r4, #MB_ARMED]		@ the sums are final
	dmb					@ before they are read
	ldr	r0, =V4				@ the variables
	ldrb	r1, [r0, #V5_KIND]		@ kind
	mov	r0, r4				@ block
	cmp	r1, #TK_BODE			@ Bode?
	bne	8f				@ ESR
	bl	bode_result			@ bode.s: the point
	b	9f				@ done
8:	bl	esr_result			@ esr.s: the frequency
9:	add	sp, #8				@ drop the item
	pop	{r4, r5, r6, pc}		@ done

	.ltorg

@ ----------------------------------------------------------------------------
@ sw_eval - r0 = block, the captures of a point are in: a range change, or the mean.  Output: r0 = 0 the
@ point is repeated with another V/div (state set); r0 = 1 with s0 / s1 = mean H (0 without a good capture),
@ r1 = PF_*, s2 = mean CH1 amplitude in volts, s3 = mean CH2 amplitude in counts.  Through: channel 2 keeps
@ channel 1's V/div.  Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	sw_eval
	.thumb_func
	.type	sw_eval, %function
sw_eval:
	push	{r4, r5, r6, r7, r8, lr}	@ six words
	mov	r4, r0				@ r4 = block
	ldr	r5, [r4, #MB_FLAGS]		@ r5 = flags
	ldrb	r6, [r4, #MB_WVD1]		@ r6 = new step of channel 1
	ldrb	r7, [r4, #MB_WVD2]		@ r7 = of channel 2
	ldrb	r8, [r4, #MB_RUN]		@ r8 = what runs
	tst	r5, #IF_CLIP1			@ channel 1 clipped?
	bne	2f				@ less sensitive
	cmp	r8, #CMD_THRU			@ through?
	bne	3f				@ no
	tst	r5, #IF_CLIP2			@ channel 2?
	beq	3f				@ no
2:	cmp	r6, #VDIV_MAX			@ at the top?
	it	lo				@ no
	addlo	r6, r6, #1			@ a step up
	b	4f				@ channel 2
3:	ldrh	r0, [r4, #MB_PP1]		@ swing of channel 1
	cmp	r0, #SWING_MIN			@ small?
	bhs	4f				@ no
	cmp	r6, #0				@ at the bottom?
	it	ne				@ no
	subne	r6, r6, #1			@ a step down
4:	cmp	r8, #CMD_THRU			@ through?
	bne	5f				@ no
	mov	r7, r6				@ the same V/div
	b	7f				@ compare
5:	tst	r5, #IF_CLIP2			@ channel 2 clipped?
	beq	6f				@ no
	cmp	r7, #VDIV_MAX			@ at the top?
	it	lo				@ no
	addlo	r7, r7, #1			@ a step up
	b	7f				@ compare
6:	ldrh	r0, [r4, #MB_PP2]		@ swing of channel 2
	cmp	r0, #SWING_MIN			@ small?
	bhs	7f				@ no
	cmp	r7, #0				@ at the bottom?
	it	ne				@ no
	subne	r7, r7, #1			@ a step down
7:	ldrb	r0, [r4, #MB_WVD1]		@ steps used
	ldrb	r1, [r4, #MB_WVD2]		@ of channel 2
	cmp	r0, r6				@ a change?
	it	eq				@ none on channel 1
	cmpeq	r1, r7				@ nor on channel 2
	beq	8f				@ keep the point
	ldrb	r0, [r4, #MB_TRIES]		@ changes so far
	cmp	r0, #RANGE_TRIES		@ too many?
	bhs	8f				@ keep the point, flagged below
	adds	r0, #1				@ one more
	strb	r0, [r4, #MB_TRIES]		@ store
	strb	r6, [r4, #MB_WVD1]		@ new steps
	strb	r7, [r4, #MB_WVD2]		@ of both
	movs	r0, #SW_CFG			@ set the scope again
	strb	r0, [r4, #MB_STATE]		@ state
	movs	r0, #0				@ repeated
	pop	{r4, r5, r6, r7, r8, pc}	@ done
8:	uxtb	r1, r5				@ the public flags
	tst	r5, #IF_CLIP1 | IF_CLIP2	@ clipped?
	it	ne				@ yes
	orrne	r1, r1, #PF_CLIP		@ flag
	ldrh	r0, [r4, #MB_PP1]		@ swing of channel 1
	cmp	r0, #SWING_MIN			@ weak?
	it	lo				@ yes
	orrlo	r1, r1, #PF_WEAK		@ flag
	ldrh	r0, [r4, #MB_PP2]		@ swing of channel 2
	cmp	r0, #SWING_MIN			@ weak?
	it	lo				@ yes
	orrlo	r1, r1, #PF_WEAK		@ flag
	ldrb	r0, [r4, #MB_NGOOD]		@ good captures
	cmp	r0, #0				@ none?
	bne	9f				@ some
	orr	r1, r1, #PF_NOCYC		@ flag
	vmov	s0, r0				@ zero
	vmov	s1, r0				@ zero
	vmov	s2, r0				@ zero
	vmov	s3, r0				@ zero
	movs	r0, #1				@ done
	pop	{r4, r5, r6, r7, r8, pc}	@ done
9:	vmov	s4, r0				@ count
	vcvt.f32.u32	s4, s4			@ as float
	vldr	s0, [r4, #MB_HRE]		@ sums
	vldr	s1, [r4, #MB_HIM]		@ imaginary
	vldr	s2, [r4, #MB_A1]		@ CH1 amplitude
	vldr	s3, [r4, #MB_A2C]		@ CH2 counts
	vdiv.f32	s0, s0, s4		@ means
	vdiv.f32	s1, s1, s4		@ imaginary
	vdiv.f32	s2, s2, s4		@ CH1
	vdiv.f32	s3, s3, s4		@ CH2
	movs	r0, #1				@ done
	pop	{r4, r5, r6, r7, r8, pc}	@ done

@ ----------------------------------------------------------------------------
@ sw_msg - r0 = MSG_*. Output: r0 = its text.  Leaf.
@ ----------------------------------------------------------------------------
	.global	sw_msg
	.thumb_func
	.type	sw_msg, %function
sw_msg:
	ldr	r1, =sw_msgs			@ the table
	ldr	r0, [r1, r0, lsl #2]		@ the text
	bx	lr				@ done
	.ltorg
	.p2align 2
sw_msgs:	.word	sw_t0, sw_t1, sw_t2, sw_t3, sw_t4, sw_t5, sw_t6, sw_t7, sw_t8, sw_t9, sw_t10
sw_t0:	.asciz	""
sw_t1:	.asciz	"do through first"
sw_t2:	.asciz	"scope busy"
sw_t3:	.asciz	"drive in use"
sw_t4:	.asciz	"file error"
sw_t5:	.asciz	"saved"
sw_t6:	.asciz	"capacitor charging"
sw_t7:	.asciz	"capacitor still charging"
sw_t8:	.asciz	"needs drive check"
sw_t9:	.asciz	"measuring"
sw_t10:	.asciz	"open: no short"
	.p2align 2

@ ============================================================================
@ osc task
@ ============================================================================

@ ----------------------------------------------------------------------------
@ sw_vpc - r0 = channel. Output: s0 = volts per count from the live V/div step and probe (25 counts a
@ division, as trend_volts).  Leaf; changes r0..r3, s1.
@ ----------------------------------------------------------------------------
	.global	sw_vpc
	.thumb_func
	.type	sw_vpc, %function
sw_vpc:
	ldr	r1, =RAM_BASE			@ settings
	add	r1, r1, r0			@ per channel
	ldrb	r0, [r1, #2]			@ V/div step
	ldrb	r2, [r1, #6]			@ probe
	movs	r3, #3				@ steps per decade
	udiv	r3, r0, r3			@ decade
	add	r2, r2, r3			@ powers of ten
	add	r3, r3, r3, lsl #1		@ 3 x decade
	subs	r0, r0, r3			@ step in the decade
	adr	r3, sw_uv			@ uV per count
	ldrh	r0, [r3, r0, lsl #1]		@ of the first decade
	movs	r3, #10				@ ten
1:	cmp	r2, #0				@ done?
	beq	2f				@ yes
	muls	r0, r3, r0			@ next decade
	subs	r2, #1				@ count
	b	1b				@ more
2:	vmov	s0, r0				@ uV
	vcvt.f32.u32	s0, s0			@ as float
	ldr	r0, =0x358637BD			@ 1e-6
	vmov	s1, r0				@ factor
	vmul.f32	s0, s0, s1		@ volts
	bx	lr				@ done
	.p2align 2
sw_uv:	.short	400, 800, 2000, 0
	.ltorg

@ sw_stats - r0 = ring of 1024 bytes. Output: r0 = smallest, r1 = largest, r2 = sum.  Leaf; changes r3, r12.
	.thumb_func
	.type	sw_stats, %function
sw_stats:
	push	{r4, r5}			@ work registers
	mov	r5, r0				@ r5 = ring
	movs	r0, #255			@ smallest
	movs	r1, #0				@ largest
	movs	r2, #0				@ sum
	movs	r3, #0				@ index
1:	ldrb	r4, [r5, r3]			@ one sample
	cmp	r4, r0				@ smaller?
	it	lo				@ yes
	movlo	r0, r4				@ smallest
	cmp	r4, r1				@ larger?
	it	hi				@ yes
	movhi	r1, r4				@ largest
	add	r2, r2, r4			@ sum
	adds	r3, #1				@ next
	cmp	r3, #1024			@ all
	blo	1b				@ more
	pop	{r4, r5}			@ restore
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ sw_capture - osc task, on a complete acquisition (acq_decoders): adds H = CH2 / CH1 of this capture to the
@ sums while MB_ARMED.  Hann window, means removed, the frequency from the rising crossings of CH1
@ (hysteresis 3 codes, interpolated); the sum starts behind the largest step of CH1 that the sine does not
@ allow (a break in the ring order).  Keeps r4..r11.
@ In the body: r4 block, r5 ring of channel 1, r6 first sample, r7 flags, r8 mean of channel 1 (integer);
@ s16..s19 the sums, s20 / s21 the means, s24 expected and s25 found cycles per sample.
@ ----------------------------------------------------------------------------
	.global	sw_capture
	.thumb_func
	.type	sw_capture, %function
sw_capture:
	push	{r4, r5, r6, r7, r8, r9, r10, r11, lr}	@ nine words
	sub	sp, #4				@ sp 8-byte aligned
	vpush	{d8, d9, d10, d11, d12}		@ s16..s25
	ldr	r0, =V4				@ the variables
	ldrb	r1, [r0, #V4_TR_ON]		@ tool open?
	cmp	r1, #0				@ closed
	beq	99f				@ nothing
	ldrb	r1, [r0, #V5_KIND]		@ which tool
	cmp	r1, #TK_BODE			@ Bode
	it	ne				@ else
	cmpne	r1, #TK_ESR			@ ESR
	bne	99f				@ neither
	ldr	r0, [r0, #V5_PTR]		@ the tools block
	cmp	r0, #0				@ none?
	beq	99f				@ nothing
	ldr	r4, [r0, #T_MPTR]		@ r4 = block
	cmp	r4, #0				@ none?
	beq	99f				@ nothing
	ldrb	r0, [r4, #MB_ARMED]		@ accumulating?
	cmp	r0, #0				@ no
	beq	99f				@ nothing
	ldrb	r0, [r4, #MB_SKIP]		@ captures to drop
	cmp	r0, #0				@ none
	beq	1f				@ take this one
	subs	r0, #1				@ dropped
	strb	r0, [r4, #MB_SKIP]		@ store
	b	99f				@ done
1:	ldrb	r0, [r4, #MB_COUNT]		@ taken
	ldrb	r1, [r4, #MB_WANT]		@ wanted
	cmp	r0, r1				@ enough?
	bhs	99f				@ yes
	movs	r7, #0				@ r7 = flags
	ldr	r5, =RING1			@ r5 = channel 1
	mov	r0, r5				@ its ring
	bl	sw_stats			@ smallest, largest, sum
	cmp	r0, #0				@ at the lowest code?
	beq	11f				@ clipped
	cmp	r1, #255			@ at the highest?
	bne	12f				@ no
11:	orr	r7, r7, #IF_CLIP1		@ clipped
12:	subs	r9, r1, r0			@ r9 = swing of channel 1
	ldrh	r0, [r4, #MB_PP1]		@ largest so far
	cmp	r9, r0				@ larger?
	it	hi				@ yes
	strhhi	r9, [r4, #MB_PP1]		@ store
	add	r8, r2, #512			@ rounded
	lsr	r8, r8, #10			@ r8 = mean code of channel 1
	vmov	s0, r2				@ sum
	vcvt.f32.u32	s0, s0			@ as float
	ldr	r0, =0x3A800000			@ 1 / 1024
	vmov	s1, r0				@ factor
	vmul.f32	s20, s0, s1		@ s20 = mean of channel 1
	addw	r0, r5, #1024			@ channel 2
	bl	sw_stats			@ smallest, largest, sum
	cmp	r0, #0				@ at the lowest code?
	beq	13f				@ clipped
	cmp	r1, #255			@ at the highest?
	bne	14f				@ no
13:	orr	r7, r7, #IF_CLIP2		@ clipped
14:	subs	r1, r1, r0			@ swing of channel 2
	ldrh	r0, [r4, #MB_PP2]		@ largest so far
	cmp	r1, r0				@ larger?
	it	hi				@ yes
	strhhi	r1, [r4, #MB_PP2]		@ store
	vmov	s0, r2				@ sum
	vcvt.f32.u32	s0, s0			@ as float
	ldr	r0, =0x3A800000			@ 1 / 1024
	vmov	s1, r0				@ factor
	vmul.f32	s21, s0, s1		@ s21 = mean of channel 2
	vstr	s21, [r4, #MB_MEAN2]		@ also for the charge wait
	@ expected cycles per sample: frequency x spacing
	ldr	r0, =RAM_BASE			@ settings
	ldrb	r0, [r0, #0x2d]			@ time base
	ldr	r1, =dc_spacing_ns		@ ns per sample
	ldr	r0, [r1, r0, lsl #2]		@ of this index
	vmov	s0, r0				@ as integer
	vcvt.f32.u32	s0, s0			@ as float
	vldr	s1, [r4, #MB_F]			@ set frequency
	vmul.f32	s0, s0, s1		@ cycles per 1e9 samples
	ldr	r0, =0x3089705F			@ 1e-9
	vmov	s1, r0				@ factor
	vmul.f32	s24, s0, s1		@ s24 = expected cycles per sample
	@ the largest step the sine allows: swing x pi x cycles x 1.5 + 6
	vmov	s0, r9				@ swing
	vcvt.f32.u32	s0, s0			@ as float
	vmul.f32	s0, s0, s24		@ x cycles per sample
	ldr	r0, =0x4096CBE4			@ 1.5 pi
	vmov	s1, r0				@ factor
	vmul.f32	s0, s0, s1		@ with margin
	vcvt.u32.f32	s0, s0			@ as integer
	vmov	r10, s0				@ r10 = largest allowed step
	add	r10, r10, #6			@ plus noise
	movs	r6, #0				@ r6 = first sample
	movs	r0, #0				@ index
2:	ldrb	r1, [r5, r0]			@ sample
	adds	r0, #1				@ next index
	ldrb	r2, [r5, r0]			@ its successor
	subs	r1, r2, r1			@ step
	it	mi				@ downwards
	rsbmi	r1, r1, #0			@ its size
	cmp	r1, r10				@ larger than allowed and than any before?
	itt	gt				@ yes
	movgt	r10, r1				@ the largest
	movgt	r6, r0				@ the sum starts behind it
	movw	r1, #1023			@ last index
	cmp	r0, r1				@ all pairs?
	blo	2b				@ more
	@ rising crossings of the mean, interpolated
	movs	r9, #0				@ r9 = crossings
	movs	r10, #0				@ r10 = armed
	mov	r11, #0				@ r11 = sample number
3:	add	r0, r6, r11			@ ring position
	ubfx	r0, r0, #0, #10			@ inside the ring
	ldrb	r1, [r5, r0]			@ r1 = sample
	sub	r0, r8, #3			@ arming level
	cmp	r1, r0				@ at or below it?
	it	le				@ yes
	movle	r10, #1				@ armed
	cmp	r1, r8				@ at or above the mean?
	blt	5f				@ no
	cmp	r10, #0				@ armed?
	beq	5f				@ no
	movs	r10, #0				@ crossing taken
	subs	r2, r1, r3			@ rise from the sample before (r3)
	subs	r0, r8, r3			@ distance of the mean from it
	vmov	s0, r0				@ numerator
	vcvt.f32.s32	s0, s0			@ as float
	vmov	s1, r2				@ rise
	vcvt.f32.s32	s1, s1			@ as float
	vdiv.f32	s0, s0, s1		@ part of the sample
	sub	r0, r11, #1			@ the sample before
	vmov	s1, r0				@ as integer
	vcvt.f32.s32	s1, s1			@ as float
	vadd.f32	s0, s0, s1		@ crossing time
	cmp	r9, #0				@ the first?
	it	eq				@ yes
	vmoveq.f32	s22, s0			@ s22 = first crossing
	vmov.f32	s23, s0			@ s23 = last crossing
	add	r9, r9, #1			@ counted
5:	mov	r3, r1				@ the sample before, for the next one
	add	r11, r11, #1			@ next
	cmp	r11, #1024			@ the whole ring
	blo	3b				@ more
	cmp	r9, #5				@ five rising crossings, four periods (sw_tb leaves room)
	bhs	6f				@ yes
	orr	r7, r7, #PF_NOCYC		@ flag
	b	90f				@ not added
6:	sub	r0, r9, #1			@ periods
	vmov	s0, r0				@ as integer
	vcvt.f32.u32	s0, s0			@ as float
	vsub.f32	s1, s23, s22		@ samples they take
	vdiv.f32	s25, s0, s1		@ s25 = cycles per sample
	vsub.f32	s1, s25, s24		@ difference
	vabs.f32	s1, s1			@ its size
	ldr	r0, =0x44800000			@ 1024.0
	vmov	s2, r0				@ samples of the record
	vmul.f32	s1, s1, s2		@ difference x samples / set cycles per sample =
	vcmp.f32	s1, s24			@ the drift in samples: more than one?
	vmrs	APSR_nzcv, fpscr		@ flags
	it	gt				@ yes
	orrgt	r7, r7, #PF_FREQ		@ flag
	@ rotations: s8 / s9 signal, s10 / s11 its step, s12 / s13 window, s14 / s15 its step
	ldr	r0, =0x40C90FDB			@ 2 pi
	vmov	s0, r0				@ turn
	vmul.f32	s0, s0, s25		@ signal step
	bl	tm_sincos			@ sine, cosine
	vmov.f32	s11, s0			@ sine of the step
	vmov.f32	s10, s1			@ cosine
	ldr	r0, =0x3BC9422B			@ 2 pi / 1023
	vmov	s0, r0				@ window step
	bl	tm_sincos			@ sine, cosine
	vmov.f32	s15, s0			@ sine
	vmov.f32	s14, s1			@ cosine
	vmov.f32	s8, #1.0		@ signal starts at angle 0
	vmov.f32	s12, #1.0		@ window too
	movs	r0, #0				@ zero
	vmov	s9, r0				@ sine of the signal
	vmov	s13, r0				@ sine of the window
	vmov	s16, r0				@ real of channel 1
	vmov	s17, r0				@ imaginary
	vmov	s18, r0				@ real of channel 2
	vmov	s19, r0				@ imaginary
	vmov.f32	s6, #0.5		@ half
	addw	r3, r5, #1024			@ r3 = channel 2
	movs	r2, #0				@ sample number
7:	add	r0, r6, r2			@ ring position
	ubfx	r0, r0, #0, #10			@ inside the ring
	ldrb	r1, [r5, r0]			@ channel 1
	vmov	s0, r1				@ as integer
	vcvt.f32.u32	s0, s0			@ as float
	vsub.f32	s0, s0, s20		@ without the mean
	ldrb	r1, [r3, r0]			@ channel 2
	vmov	s1, r1				@ as integer
	vcvt.f32.u32	s1, s1			@ as float
	vsub.f32	s1, s1, s21		@ without the mean
	vmov.f32	s2, s6			@ 0.5
	vmls.f32	s2, s12, s6		@ Hann weight 0.5 - 0.5 cos
	vmul.f32	s0, s0, s2		@ weighted 1
	vmul.f32	s1, s1, s2		@ weighted 2
	vmla.f32	s16, s0, s8		@ real 1
	vmls.f32	s17, s0, s9		@ imaginary 1
	vmla.f32	s18, s1, s8		@ real 2
	vmls.f32	s19, s1, s9		@ imaginary 2
	vmul.f32	s3, s8, s10		@ signal: c cd
	vmls.f32	s3, s9, s11		@ - s sd
	vmul.f32	s4, s9, s10		@ s cd
	vmla.f32	s4, s8, s11		@ + c sd
	vmov.f32	s8, s3			@ new cosine
	vmov.f32	s9, s4			@ new sine
	vmul.f32	s3, s12, s14		@ window: the same
	vmls.f32	s3, s13, s15		@ cosine
	vmul.f32	s4, s13, s14		@ sine part
	vmla.f32	s4, s12, s15		@ sine
	vmov.f32	s12, s3			@ new cosine
	vmov.f32	s13, s4			@ new sine
	adds	r2, #1				@ next sample
	cmp	r2, #1024			@ the whole ring
	blo	7b				@ more
	vmul.f32	s0, s16, s16		@ |V1|^2
	vmla.f32	s0, s17, s17		@ both parts
	vcmp.f32	s0, #0.0		@ nothing on channel 1?
	vmrs	APSR_nzcv, fpscr		@ flags
	bne	8f				@ something
	orr	r7, r7, #PF_NOCYC		@ flag
	b	90f				@ not added
8:	vmul.f32	s1, s18, s16		@ re2 re1
	vmla.f32	s1, s19, s17		@ + im2 im1
	vmul.f32	s2, s19, s16		@ im2 re1
	vmls.f32	s2, s18, s17		@ - re2 im1
	vdiv.f32	s20, s1, s0		@ s20 = H real, in counts
	vdiv.f32	s21, s2, s0		@ s21 = H imaginary
	vsqrt.f32	s22, s0			@ |V1|
	vmul.f32	s0, s18, s18		@ |V2|^2
	vmla.f32	s0, s19, s19		@ both parts
	vsqrt.f32	s23, s0			@ |V2|
	ldr	r0, =0x437FC000			@ 255.75: half the window's sum
	vmov	s0, r0				@ divider
	vdiv.f32	s22, s22, s0		@ amplitude of channel 1 in counts
	vdiv.f32	s23, s23, s0		@ of channel 2
	movs	r0, #0				@ channel 1
	bl	sw_vpc				@ volts per count
	vmov.f32	s16, s0			@ s16 = of channel 1
	movs	r0, #1				@ channel 2
	bl	sw_vpc				@ volts per count
	vdiv.f32	s0, s0, s16		@ ratio of the ranges
	vmul.f32	s20, s20, s0		@ H in volts, real
	vmul.f32	s21, s21, s0		@ imaginary
	vmul.f32	s22, s22, s16		@ CH1 amplitude in volts
	vldr	s0, [r4, #MB_HRE]		@ sums
	vadd.f32	s0, s0, s20		@ real
	vstr	s0, [r4, #MB_HRE]		@ store
	vldr	s0, [r4, #MB_HIM]		@ imaginary
	vadd.f32	s0, s0, s21		@ add
	vstr	s0, [r4, #MB_HIM]		@ store
	vldr	s0, [r4, #MB_A1]		@ CH1 amplitude
	vadd.f32	s0, s0, s22		@ add
	vstr	s0, [r4, #MB_A1]		@ store
	vldr	s0, [r4, #MB_A2C]		@ CH2 counts
	vadd.f32	s0, s0, s23		@ add
	vstr	s0, [r4, #MB_A2C]		@ store
	ldrb	r0, [r4, #MB_NGOOD]		@ good captures
	adds	r0, #1				@ one more
	strb	r0, [r4, #MB_NGOOD]		@ store
90:	ldr	r0, [r4, #MB_FLAGS]		@ flags so far
	orrs	r0, r0, r7			@ with this capture's
	str	r0, [r4, #MB_FLAGS]		@ store
	dmb					@ the sums before the count
	ldrb	r0, [r4, #MB_COUNT]		@ captures
	adds	r0, #1				@ one more
	strb	r0, [r4, #MB_COUNT]		@ store
99:	vpop	{d8, d9, d10, d11, d12}		@ FPU registers back
	add	sp, #4				@ drop the alignment word
	pop	{r4, r5, r6, r7, r8, r9, r10, r11, pc}	@ done

	.ltorg
