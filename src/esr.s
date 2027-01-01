@ esr.s - capacitor ESR (UI page 8, tool kind TK_ESR; design r5.2 with R3, R8, R22): the generator feeds
@ the capacitor through a series resistor R, CH1 reads the generator side of R, CH2 the capacitor.  With
@ H = CH2 / CH1 (divided by the through reference), Z = R H / (1 - H) less the short reference; ESR is the
@ real part of Z, C follows from the imaginary part.  Taken at 1 kHz, 10 kHz and 50 kHz.  Before a run with
@ the capacitor, channel 2 is DC coupled until its mean stops moving (the capacitor charges to the
@ generator's mean).  The core (generator, scope, sums, states) is src/sweep.s.  The settings page
@ 0x08006000 is neither written nor read here.
@ Part of the FNIRSI 2C53T firmware rewrite (hand-written Thumb-2 assembly).
@
@ Keys: 15 measure / stop (needs through), 2 through (both probes at the generator side of R), 5 short (a wire
@ in place of the capacitor, needs through), 13 / 14 series resistor, 10 / 22 back.  Resistors below ESR_R_MIN load the
@ generator more than the board has been checked for and are refused.

	.syntax unified
	.arch armv7e-m
	.fpu fpv4-sp-d16
	.thumb

	.include "src/parts/reserved_ram.inc"
	.include "src/parts/tools.inc"
	.include "src/parts/sweep.inc"
	.include "src/parts/usb_ctl.inc"

	.equ	RAM_BASE,	0x200000F8
	.equ	ESR_R_MIN,	1000		@ lowest resistor accepted, ohm
	.equ	NRES,		6		@ resistors in the list
	.equ	NESRF,		3		@ frequencies
	.equ	ESR_WANT,	16		@ captures of one mean
	.equ	AGREE_MAX,	4		@ means tried per frequency
	.equ	CHARGE_MS,	30000		@ longest charge wait
	.equ	CHARGE_STEP,	500		@ ms between two charge readings
	@ the flags of a short reading that reach the results (a short is always weak and under two counts)
	.equ	SHORT_DOUBT,	PF_CLIP | PF_FREQ | PF_UNSTABLE
	.equ	C_WHITE,	0xFFFF
	.equ	C_MARK,		0x07E0
	.equ	C_WARN,		0xFFE0
	.equ	C_HINT,		0x07FF
	.equ	DRAW_MS,	200		@ shortest time between two drawings

	.section .text.esr,"ax",%progbits
	.p2align 2

@ ============================================================================
@ key task
@ ============================================================================

@ ----------------------------------------------------------------------------
@ esr_open_hook - (tool_open, page 8 already set): qualifier held, scope running.  Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	esr_open_hook
	.thumb_func
	.type	esr_open_hook, %function
esr_open_hook:
	b.w	sw_open				@ sweep.s

@ ----------------------------------------------------------------------------
@ esr_rindex - Output: r0 = resistor index 0..5 (stored value + 4 modulo 6, so the default is 1000 ohm),
@ r1 = the resistor in ohm.  Leaf; changes r2, r3.
@ ----------------------------------------------------------------------------
	.global	esr_rindex
	.thumb_func
	.type	esr_rindex, %function
esr_rindex:
	ldr	r1, =V4 + V5_PTR		@ the tools block
	ldr	r1, [r1]			@ read it
	movs	r0, #0				@ stored without a block
	cbz	r1, 1f				@ none
	ldr	r0, [r1, #T_TCFG]		@ setup word
	ubfx	r0, r0, #16, #3			@ resistor field
1:	adds	r0, #4				@ default 1000 ohm
	movs	r1, #NRES			@ entries
	udiv	r2, r0, r1			@ quotient
	mls	r0, r1, r2, r0			@ remainder
	ldr	r1, =er_res			@ the list
	ldr	r1, [r1, r0, lsl #2]		@ ohm
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ esr_key - r0 = key (key task, tool_key). Output: r0 = 1 consumed, 0 the key goes on. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	esr_key
	.thumb_func
	.type	esr_key, %function
esr_key:
	push	{r4, r5, r6, r7, r8, lr}	@ six words
	mov	r4, r0				@ r4 = key
	bl	sw_key_common			@ leaving keys
	cmp	r0, #0				@ ours?
	beq	1f				@ yes
	cmp	r0, #1				@ taken?
	beq	80f				@ consumed
	movs	r0, #0				@ the key goes on
	pop	{r4, r5, r6, r7, r8, pc}	@ done
1:	ldr	r0, =V4 + V5_PTR		@ the tools block
	ldr	r6, [r0]			@ r6 = tools block
	ldr	r5, [r6, #T_MPTR]		@ r5 = block
	cmp	r5, #0				@ not there yet?
	beq	80f				@ taken
	ldrb	r7, [r5, #MB_STATE]		@ r7 = state, 0 idle
	cmp	r4, #15				@ run / stop?
	bne	2f				@ no
	movs	r0, #CMD_MEAS			@ run
	cmp	r7, #SW_IDLE			@ running?
	it	ne				@ yes
	movne	r0, #CMD_STOP			@ stop
	b	6f				@ hand over
2:	cmp	r7, #SW_IDLE			@ the other keys need rest
	bne	80f				@ taken
	movs	r0, #CMD_THRU			@ through
	cmp	r4, #2				@ asked?
	beq	6f				@ yes
	movs	r0, #CMD_SHORT			@ short
	cmp	r4, #5				@ asked?
	beq	6f				@ yes
	cmp	r4, #13				@ resistor up?
	it	ne				@ else
	cmpne	r4, #14				@ down?
	bne	80f				@ other key: taken
	bl	esr_rindex			@ r0 = index
	cmp	r4, #13				@ up?
	ite	eq				@ yes
	addeq	r0, r0, #1			@ next
	addne	r0, r0, #NRES - 1		@ before
	subs	r0, #4				@ stored = index - 4
	it	mi				@ negative?
	addmi	r0, r0, #NRES			@ wrapped
	movs	r1, #NRES			@ entries
	udiv	r2, r0, r1			@ quotient
	mls	r0, r1, r2, r0			@ 0..5
	ldr	r1, [r6, #T_TCFG]		@ setup word
	bfi	r1, r0, #16, #3			@ resistor field
	str	r1, [r6, #T_TCFG]		@ store
	ldr	r1, [r6, #T_EDIT]		@ user's bits of body bytes 0..3
	orr	r1, r1, #0x7000000		@ the resistor field (T_TCFG bits 16..18, behind the box byte)
	str	r1, [r6, #T_EDIT]		@ marked for the merge
	movs	r0, #1				@ changed
	strb	r0, [r6, #T_DIRTY]		@ to be written
	movs	r0, #0				@ references and results no longer fit
	strb	r0, [r5, #MB_NTHRU]		@ no through
	strb	r0, [r5, #MB_SHORT]		@ no short
	strb	r0, [r5, #MB_MSG]		@ no message
	str	r0, [r5, #MB_ESR + ER_VALID]	@ no 1 kHz result
	str	r0, [r5, #MB_ESR + ER_SIZE + ER_VALID]	@ no 10 kHz result
	str	r0, [r5, #MB_ESR + 2 * ER_SIZE + ER_VALID]	@ no 50 kHz result
	b	70f				@ draw
6:	strb	r0, [r5, #MB_CMD]		@ to the display task
70:	movs	r0, #1				@ draw
	strb	r0, [r5, #MB_DIRTY]		@ again
	bl	trend_post			@ TR_CODE_SYNC
80:	movs	r0, #1				@ consumed
	pop	{r4, r5, r6, r7, r8, pc}	@ done

	.ltorg

@ ============================================================================
@ display task
@ ============================================================================

@ ----------------------------------------------------------------------------
@ er_point - r0 = block: starts frequency MB_POINT (AC coupling, 16 captures, no mean yet). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	er_point, %function
er_point:
	movs	r1, #0				@ no mean yet
	strb	r1, [r0, #MB_AGREE]		@ for this frequency
	strb	r1, [r0, #MB_SETTLE]		@ not the charge wait
	strb	r1, [r0, #MB_WDC]		@ AC on both
	movs	r1, #ESR_WANT			@ captures
	strb	r1, [r0, #MB_WANT]		@ of one mean
	ldrb	r1, [r0, #MB_POINT]		@ frequency index
	ldr	r2, =er_freqs			@ the list
	ldr	r1, [r2, r1, lsl #2]		@ Hz
	b.w	sw_begin			@ sweep.s

@ ----------------------------------------------------------------------------
@ er_ranges - r0 = block, r1 = base V/div step (without probe): both channels' first step = base - 3 x
@ probe.  Leaf; changes r1..r3, r12.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	er_ranges, %function
er_ranges:
	ldr	r2, =RAM_BASE + 6		@ probes
	ldrb	r12, [r2, #0]			@ channel 1
	sub	r3, r1, r12			@ base - probe
	sub	r3, r3, r12, lsl #1		@ base - 3 probe
	strb	r3, [r0, #MB_WVD1]		@ first step
	ldrb	r3, [r2, #1]			@ channel 2
	sub	r1, r1, r3			@ base - probe
	sub	r1, r1, r3, lsl #1		@ base - 3 probe
	strb	r1, [r0, #MB_WVD2]		@ first step
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ esr_start - r0 = block, r1 = CMD_MEAS, CMD_THRU or CMD_SHORT. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	esr_start, %function
esr_start:
	push	{r4, r5, r6, lr}		@ work registers
	mov	r4, r0				@ r4 = block
	mov	r5, r1				@ r5 = what
	bl	esr_rindex			@ r1 = ohm
	cmp	r1, #ESR_R_MIN			@ checked resistor?
	bhs	1f				@ yes
	mov	r0, r4				@ block
	movs	r1, #MSG_LOCKED			@ "needs drive check"
	bl	sw_stop				@ nothing runs
	b	9f				@ done
1:	cmp	r5, #CMD_THRU			@ the through run itself?
	beq	2f				@ yes
	ldrb	r0, [r4, #MB_NTHRU]		@ measure and short: through there?
	cmp	r0, #NESRF			@ all frequencies
	beq	2f				@ yes
	mov	r0, r4				@ block
	movs	r1, #MSG_NOTHRU			@ "do through first"
	bl	sw_stop				@ nothing runs
	b	9f				@ done
2:	strb	r5, [r4, #MB_RUN]		@ what runs
	movs	r0, #0				@ first frequency
	strb	r0, [r4, #MB_POINT]		@ point
	movs	r0, #MSG_RUNNING		@ "measuring"
	strb	r0, [r4, #MB_MSG]		@ message
	mrs	r12, primask			@ the key task must not close and open another page meanwhile
	cpsid	i				@ held off
	bl	tool_owner			@ tools.s: the block of the open visit
	cmp	r0, r4				@ this one?
	bne	11f				@ no: the flag is another page's
	ldr	r0, =V4 + V5_PTR		@ the tools block
	ldr	r0, [r0]			@ read it
	movs	r1, #1				@ no auto shutdown
	strb	r1, [r0, #T_NOSLEEP]		@ while it runs
11:	msr	primask, r12			@ interrupts as before
	cmp	r5, #CMD_THRU			@ through?
	bne	3f				@ no
	movs	r0, #0				@ the old reference goes
	strb	r0, [r4, #MB_NTHRU]		@ none
	strb	r0, [r4, #MB_SHORT]		@ and what depended on it: the short,
	str	r0, [r4, #MB_ESR + ER_VALID]	@ 1 kHz
	str	r0, [r4, #MB_ESR + ER_SIZE + ER_VALID]	@ 10 kHz
	str	r0, [r4, #MB_ESR + 2 * ER_SIZE + ER_VALID]	@ 50 kHz
3:	cmp	r5, #CMD_SHORT			@ short?
	bne	4f				@ no
	movs	r0, #0				@ the old one goes
	strb	r0, [r4, #MB_SHORT]		@ none
4:	mov	r0, r4				@ block
	movs	r1, #5				@ step 5 with x1 probes
	bl	er_ranges			@ first steps
	cmp	r5, #CMD_MEAS			@ capacitor in place?
	beq	5f				@ wait for its charge
	mov	r0, r4				@ block
	bl	er_point			@ first frequency
	b	9f				@ done
5:	movs	r0, #0				@ no result yet
	str	r0, [r4, #MB_ESR + ER_VALID]	@ 1 kHz
	str	r0, [r4, #MB_ESR + ER_SIZE + ER_VALID]	@ 10 kHz
	str	r0, [r4, #MB_ESR + 2 * ER_SIZE + ER_VALID]	@ 50 kHz
	strb	r0, [r4, #MB_AGREE]		@ no earlier reading
	movs	r0, #1				@ charge wait
	strb	r0, [r4, #MB_SETTLE]		@ phase
	strb	r0, [r4, #MB_WANT]		@ one capture a reading
	movs	r0, #2				@ channel 2 DC
	strb	r0, [r4, #MB_WDC]		@ coupling bits
	mov	r0, r4				@ block
	movs	r1, #7				@ a coarse step
	bl	er_ranges			@ both channels
	ldr	r0, =TICKS			@ now
	ldr	r0, [r0]			@ tick
	str	r0, [r4, #MB_T0]		@ start of the wait
	mov	r0, r4				@ block
	movw	r1, #1000			@ 1 kHz
	bl	sw_begin			@ sweep.s
9:	pop	{r4, r5, r6, pc}		@ done

@ ----------------------------------------------------------------------------
@ er_z - s0 = H real, s1 = H imaginary, s2 = R. Output: s0 = Re, s1 = Im of Z = R H / (1 - H), which is
@ R (re - |H|^2 + j im) / |1 - H|^2.  Leaf; changes r0, s3..s5.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	er_z, %function
er_z:
	vmul.f32	s3, s0, s0		@ re^2
	vmla.f32	s3, s1, s1		@ |H|^2
	vmov.f32	s4, #1.0		@ one
	vsub.f32	s4, s4, s0		@ 1 - re
	vmul.f32	s4, s4, s4		@ squared
	vmla.f32	s4, s1, s1		@ |1 - H|^2
	ldr	r0, =0x3089705F			@ 1e-9: an open circuit divides by this
	vmov	s5, r0				@ floor
	vcmp.f32	s4, s5			@ below it?
	vmrs	APSR_nzcv, fpscr		@ flags
	it	mi				@ yes
	vmovmi.f32	s4, s5			@ the floor
	vsub.f32	s0, s0, s3		@ re - |H|^2
	vmul.f32	s0, s0, s2		@ x R
	vmul.f32	s1, s1, s2		@ im x R
	vdiv.f32	s0, s0, s4		@ real part
	vdiv.f32	s1, s1, s4		@ imaginary part
	bx	lr				@ done
	.ltorg

@ ----------------------------------------------------------------------------
@ er_charge - r0 = block (a charge reading is in): charged when the mean of channel 2 moved at most one
@ code since the reading before and did not clip; else read again in 500 ms, at most 30 s. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	er_charge, %function
er_charge:
	push	{r4, lr}			@ r4 = block
	mov	r4, r0				@ keep it
	vldr	s0, [r4, #MB_MEAN2]		@ mean of channel 2 now
	ldr	r0, [r4, #MB_FLAGS]		@ capture flags
	tst	r0, #0x200			@ channel 2 clipped?
	bne	2f				@ not a reading
	ldrb	r0, [r4, #MB_AGREE]		@ an earlier reading?
	cmp	r0, #0				@ none
	beq	1f				@ keep this one
	vldr	s1, [r4, #MB_PMEAN]		@ the one before
	vsub.f32	s1, s0, s1		@ moved by
	vabs.f32	s1, s1			@ codes
	vmov.f32	s2, #1.0		@ one code
	vcmp.f32	s1, s2			@ at most that?
	vmrs	APSR_nzcv, fpscr		@ flags
	bgt	1f				@ still moving
	movs	r0, #MSG_RUNNING		@ "measuring"
	strb	r0, [r4, #MB_MSG]		@ message
	movs	r0, #1				@ draw
	strb	r0, [r4, #MB_DIRTY]		@ again
	mov	r0, r4				@ block
	movs	r1, #5				@ step 5 with x1 probes
	bl	er_ranges			@ steps of the run
	mov	r0, r4				@ block
	bl	er_point			@ first frequency
	pop	{r4, pc}			@ done
1:	vstr	s0, [r4, #MB_PMEAN]		@ the reading to compare with
	movs	r0, #1				@ there is one
	strb	r0, [r4, #MB_AGREE]		@ mark
2:	ldr	r0, =TICKS			@ now
	ldr	r0, [r0]			@ tick
	ldr	r1, [r4, #MB_T0]		@ start of the wait
	subs	r1, r0, r1			@ waited
	movw	r2, #CHARGE_MS			@ limit
	cmp	r1, r2				@ over it?
	blo	3f				@ no
	mov	r0, r4				@ block
	movs	r1, #MSG_STILL			@ "capacitor still charging"
	bl	sw_stop				@ give up
	pop	{r4, pc}			@ done
3:	addw	r0, r0, #CHARGE_STEP		@ next reading
	str	r0, [r4, #MB_DEAD]		@ at
	movs	r0, #SW_SETTLE			@ waiting
	strb	r0, [r4, #MB_STATE]		@ state
	movs	r0, #MSG_CHARGE			@ "capacitor charging"
	strb	r0, [r4, #MB_MSG]		@ message
	movs	r0, #1				@ draw
	strb	r0, [r4, #MB_DIRTY]		@ again
	pop	{r4, pc}			@ done

@ ----------------------------------------------------------------------------
@ esr_result - r0 = block (sw_step): captures are in. Charge wait: er_charge. Else the mean of this
@ frequency, repeated until two successive means agree (2 parts in a hundred plus 0.002), then stored as
@ through, short or result. Keeps r4..r11.
@ In the body: r4 block, r5 frequency index, r6 PF_* flags; s16 / s17 = H, s18 = amplitude of CH1 in volts,
@ s19 = amplitude of CH2 in counts.
@ ----------------------------------------------------------------------------
	.global	esr_result
	.thumb_func
	.type	esr_result, %function
esr_result:
	push	{r4, r5, r6, r7, r8, lr}	@ six words
	vpush	{d8, d9, d10, d11}		@ s16..s23
	mov	r4, r0				@ r4 = block
	ldrb	r0, [r4, #MB_SETTLE]		@ charge wait?
	cmp	r0, #0				@ no
	beq	1f				@ a run
	mov	r0, r4				@ block
	bl	er_charge			@ charged?
	b	99f				@ done
1:	mov	r0, r4				@ block
	bl	sw_eval				@ range change or mean
	cmp	r0, #0				@ repeated?
	beq	99f				@ yes
	mov	r6, r1				@ r6 = flags
	vmov.f32	s16, s0			@ H real
	vmov.f32	s17, s1			@ H imaginary
	vmov.f32	s18, s2			@ CH1 volts
	vmov.f32	s19, s3			@ CH2 counts
	@ two successive means must agree
	ldrb	r0, [r4, #MB_AGREE]		@ means so far
	cmp	r0, #0				@ the first?
	beq	3f				@ keep it
	vldr	s0, [r4, #MB_PREV]		@ the one before
	vldr	s1, [r4, #MB_PREV + 4]		@ imaginary
	vsub.f32	s0, s16, s0		@ difference
	vsub.f32	s1, s17, s1		@ imaginary
	vmul.f32	s0, s0, s0		@ squared
	vmla.f32	s0, s1, s1		@ |d|^2
	vsqrt.f32	s0, s0			@ |d|
	vmul.f32	s1, s16, s16		@ |H|^2
	vmla.f32	s1, s17, s17		@ both parts
	vsqrt.f32	s1, s1			@ |H|
	ldr	r0, =0x3CA3D70A			@ 0.02
	vmov	s2, r0				@ relative part
	vmul.f32	s1, s1, s2		@ of |H|
	ldr	r0, =0x3B03126F			@ 0.002
	vmov	s2, r0				@ absolute part
	vadd.f32	s1, s1, s2		@ the limit
	vcmp.f32	s0, s1			@ within it?
	vmrs	APSR_nzcv, fpscr		@ flags
	ble	4f				@ agreed
	ldrb	r0, [r4, #MB_AGREE]		@ means so far
	cmp	r0, #AGREE_MAX - 1		@ was this the last allowed?
	blo	3f				@ no
	orr	r6, r6, #PF_UNSTABLE		@ flag
	b	4f				@ take it
3:	vstr	s16, [r4, #MB_PREV]		@ keep the mean
	vstr	s17, [r4, #MB_PREV + 4]		@ imaginary
	ldrb	r0, [r4, #MB_AGREE]		@ count
	adds	r0, #1				@ one more
	strb	r0, [r4, #MB_AGREE]		@ store
	ldr	r0, =TICKS			@ now
	ldr	r0, [r0]			@ tick
	str	r0, [r4, #MB_DEAD]		@ no wait
	movs	r0, #SW_SETTLE			@ accumulate again
	strb	r0, [r4, #MB_STATE]		@ state
	b	99f				@ done
4:	ldrb	r5, [r4, #MB_POINT]		@ r5 = frequency index
	movs	r0, #P_SIZE			@ bytes of a reference point
	mla	r7, r5, r0, r4			@ offset
	addw	r7, r7, #MB_THRU		@ r7 = through point
	ldrb	r0, [r4, #MB_RUN]		@ what runs
	cmp	r0, #CMD_THRU			@ through?
	bne	5f				@ no
	tst	r6, #PF_NOCYC | PF_CLIP | PF_WEAK | PF_UNSTABLE	@ no signal, or a doubtful one?
	bne	13f				@ no reference
	vmov.f32	s0, #24.0		@ half the smallest swing, in codes
	vcmp.f32	s19, s0			@ channel 2 amplitude below it?
	vmrs	APSR_nzcv, fpscr		@ flags
	bmi	13f				@ no reference
	movs	r0, #0				@ channel 1
	bl	sw_vpc				@ volts per count
	vmov.f32	s1, #24.0		@ the same codes
	vmul.f32	s0, s0, s1		@ in volts
	vcmp.f32	s18, s0			@ channel 1 amplitude below it?
	vmrs	APSR_nzcv, fpscr		@ flags
	bmi	13f				@ no reference
	vmul.f32	s0, s16, s16		@ |H0|^2
	vmla.f32	s0, s17, s17		@ both parts
	vcmp.f32	s0, #0.0		@ nothing on channel 2?
	vmrs	APSR_nzcv, fpscr		@ flags
	ble	13f				@ no reference
	vstr	s16, [r7, #P_RE]		@ H0 real
	vstr	s17, [r7, #P_IM]		@ H0 imaginary
	vstr	s18, [r7, #P_AMP]		@ CH1 unloaded
	str	r6, [r7, #P_FLAGS]		@ flags
	adds	r0, r5, #1			@ frequencies done
	cmp	r0, #NESRF			@ all?
	it	eq				@ yes
	strbeq	r0, [r4, #MB_NTHRU]		@ reference complete
	b	20f				@ next frequency
13:	mov	r0, r4				@ block
	movs	r1, #MSG_NOTHRU			@ "do through first": it stays incomplete
	bl	sw_stop				@ end
	b	99f				@ done
5:	ldrb	r0, [r4, #MB_NTHRU]		@ a through reference?
	cmp	r0, #NESRF			@ complete
	bne	6f				@ none: H as it is
	ldr	r0, [r7, #P_FLAGS]		@ a doubtful reference (frequency off)
	orrs	r6, r6, r0			@ makes a doubtful result
	vldr	s4, [r7, #P_RE]			@ H0 real
	vldr	s5, [r7, #P_IM]			@ H0 imaginary
	vmul.f32	s6, s4, s4		@ |H0|^2
	vmla.f32	s6, s5, s5		@ both parts
	vcmp.f32	s6, #0.0		@ nothing there?
	vmrs	APSR_nzcv, fpscr		@ flags
	beq	6f				@ H as it is
	vmul.f32	s7, s16, s4		@ re x re0
	vmla.f32	s7, s17, s5		@ + im x im0
	vmul.f32	s8, s17, s4		@ im x re0
	vmls.f32	s8, s16, s5		@ - re x im0
	vdiv.f32	s16, s7, s6		@ corrected real
	vdiv.f32	s17, s8, s6		@ corrected imaginary
	vldr	s0, [r7, #P_AMP]		@ CH1 of the through run
	ldr	r0, =0x3F666666			@ 0.9
	vmov	s1, r0				@ factor
	vmul.f32	s0, s0, s1		@ the lowest accepted
	vcmp.f32	s18, s0			@ below it?
	vmrs	APSR_nzcv, fpscr		@ flags
	it	mi				@ yes
	orrmi	r6, r6, #PF_LOAD		@ the generator is loaded
6:	movs	r0, #0				@ channel 1
	bl	sw_vpc				@ volts per count
	vmov.f32	s23, s0			@ s23 = the coarser of the two
	movs	r0, #1				@ channel 2
	bl	sw_vpc				@ volts per count
	vcmp.f32	s0, s23			@ coarser?
	vmrs	APSR_nzcv, fpscr		@ flags
	it	gt				@ yes
	vmovgt.f32	s23, s0			@ take it
	vadd.f32	s23, s23, s23		@ two counts in volts
	vmov.f32	s0, #1.0		@ one
	vsub.f32	s0, s0, s16		@ 1 - re
	vmul.f32	s0, s0, s0		@ squared
	vmla.f32	s0, s17, s17		@ |1 - H|^2
	vsqrt.f32	s0, s0			@ |1 - H|
	vmul.f32	s0, s0, s18		@ x CH1: volts across R
	vcmp.f32	s0, s23			@ under two counts?
	vmrs	APSR_nzcv, fpscr		@ flags
	it	mi				@ yes
	orrmi	r6, r6, #PF_OPEN		@ no current: open circuit
	bl	esr_rindex			@ r1 = ohm
	vmov	s20, r1				@ R
	vcvt.f32.u32	s20, s20		@ as float
	vmov.f32	s0, s16			@ H
	vmov.f32	s1, s17			@ imaginary
	vmov.f32	s2, s20			@ R
	bl	er_z				@ Z
	vmov.f32	s21, s0			@ s21 = Re Z
	vmov.f32	s22, s1			@ s22 = Im Z
	add	r7, r4, r5, lsl #3		@ per frequency
	adds	r7, #MB_ZS			@ r7 = short reference
	vmov.f32	s0, #2.0		@ two counts
	vcmp.f32	s19, s0			@ channel 2 below them?
	vmrs	APSR_nzcv, fpscr		@ flags
	it	mi				@ yes
	orrmi	r6, r6, #PF_LIMIT		@ only a bound is known
	ldrb	r0, [r4, #MB_RUN]		@ short?
	cmp	r0, #CMD_SHORT			@ yes
	bne	8f				@ a result
	tst	r6, #PF_OPEN			@ no wire in place?
	beq	14f				@ there is
	mov	r0, r4				@ block
	movs	r1, #MSG_OPEN			@ "open: no short"
	bl	sw_stop				@ no short reference
	b	99f				@ done
14:	tst	r6, #PF_LIMIT | PF_NOCYC	@ below resolution?
	beq	7f				@ no
	movs	r0, #0				@ zero
	vmov	s21, r0				@ no short impedance
	vmov	s22, r0				@ to take off
7:	vstr	s21, [r7, #0]			@ real
	vstr	s22, [r7, #4]			@ imaginary
	and	r0, r6, #SHORT_DOUBT		@ what puts the short in doubt
	add	r1, r4, r5			@ per frequency
	strb	r0, [r1, #MB_ZF]		@ kept with its impedance
	adds	r0, r5, #1			@ frequencies done
	cmp	r0, #NESRF			@ all?
	bne	20f				@ no
	movs	r0, #1				@ short reference
	strb	r0, [r4, #MB_SHORT]		@ complete
	b	20f				@ end
8:	ldrb	r0, [r4, #MB_SHORT]		@ a short reference?
	cmp	r0, #0				@ none
	beq	9f				@ as it is
	vldr	s0, [r7, #0]			@ real
	vldr	s1, [r7, #4]			@ imaginary
	vsub.f32	s21, s21, s0		@ less the leads
	vsub.f32	s22, s22, s1		@ imaginary
	add	r0, r4, r5			@ per frequency
	ldrb	r0, [r0, #MB_ZF]		@ the short reference's doubts
	orrs	r6, r6, r0			@ are the result's
9:	movs	r0, #ER_SIZE			@ bytes of a result
	mla	r8, r5, r0, r4			@ offset
	add	r8, r8, #MB_ESR			@ r8 = result
	vstr	s21, [r8, #ER_ESR]		@ ESR
	movs	r0, #0				@ zero
	str	r0, [r8, #ER_C]			@ no capacitance yet
	str	r0, [r8, #ER_LIM]		@ no bound
	vcmp.f32	s22, #0.0		@ capacitive?
	vmrs	APSR_nzcv, fpscr		@ flags
	bmi	10f				@ yes
	orr	r6, r6, #PF_NOTCAP		@ not a capacitor at this frequency
	b	11f				@ on
10:	vldr	s0, [r4, #MB_F]			@ frequency
	ldr	r0, =0x40C90FDB			@ 2 pi
	vmov	s1, r0				@ factor
	vmul.f32	s0, s0, s1		@ w
	vmul.f32	s0, s0, s22		@ w x Im Z, negative
	vmov.f32	s1, #-1.0		@ minus one
	vdiv.f32	s0, s1, s0		@ C in farad
	vstr	s0, [r8, #ER_C]			@ store
11:	vmul.f32	s0, s21, s21		@ |Z|^2
	vmla.f32	s0, s22, s22		@ both parts
	vsqrt.f32	s0, s0			@ |Z|
	vstr	s0, [r8, #ER_Z]			@ store
	vmov.f32	s0, s22			@ y
	vmov.f32	s1, s21			@ x
	bl	tm_atan2deg			@ degrees
	vstr	s0, [r8, #ER_PHASE]		@ store
	tst	r6, #PF_LIMIT			@ a bound only?
	beq	12f				@ no
	movs	r0, #1				@ channel 2
	bl	sw_vpc				@ volts per count
	vmul.f32	s0, s0, s20		@ x R
	vadd.f32	s0, s0, s0		@ x 2 counts
	vcmp.f32	s18, #0.0		@ any signal on CH1?
	vmrs	APSR_nzcv, fpscr		@ flags
	it	ne				@ yes
	vdivne.f32	s0, s0, s18		@ / CH1 amplitude: ohm
	vstr	s0, [r8, #ER_LIM]		@ the bound
12:	str	r6, [r8, #ER_FLAGS]		@ flags
	movs	r0, #1				@ valid
	str	r0, [r8, #ER_VALID]		@ shown
20:	movs	r0, #1				@ draw
	strb	r0, [r4, #MB_DIRTY]		@ again
	adds	r5, #1				@ next frequency
	cmp	r5, #NESRF			@ all done?
	bhs	21f				@ yes
	strb	r5, [r4, #MB_POINT]		@ point
	mov	r0, r4				@ block
	movs	r1, #5				@ step 5 with x1 probes
	bl	er_ranges			@ first steps
	mov	r0, r4				@ block
	bl	er_point			@ next
	b	99f				@ done
21:	mov	r0, r4				@ block
	movs	r1, #MSG_NONE			@ nothing to say
	bl	sw_stop				@ end
99:	vpop	{d8, d9, d10, d11}		@ registers back
	pop	{r4, r5, r6, r7, r8, pc}	@ done

	.ltorg

@ ----------------------------------------------------------------------------
@ esr_display - r0 = TR_CODE_SYNC (draw now) or 0 (frame timer), display task. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	esr_display
	.thumb_func
	.type	esr_display, %function
esr_display:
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
	movs	r0, #1				@ draw
	strb	r0, [r4, #MB_DIRTY]		@ it
1:	ldrb	r1, [r4, #MB_CMD]		@ a command?
	cmp	r1, #0				@ none
	beq	3f				@ go on
	movs	r0, #0				@ taken
	strb	r0, [r4, #MB_CMD]		@ cleared
	mov	r0, r4				@ block
	cmp	r1, #CMD_STOP			@ stop?
	bne	2f				@ no
	movs	r1, #MSG_NONE			@ nothing to say
	bl	sw_stop				@ end
	b	3f				@ go on
2:	bl	esr_start			@ begin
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
	bl	er_draw				@ the page
9:	pop	{r4, r5, r6, pc}		@ done

	.ltorg

@ ----------------------------------------------------------------------------
@ er_value - r0 = text end, r1 = label, s0 = value, r2 = unit: "label value unit" appended. Output: r0 =
@ the new end. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	er_value, %function
er_value:
	push	{r4, r5, r6, lr}		@ work registers
	mov	r4, r2				@ r4 = unit
	vmov	r5, s0				@ r5 = the value's bits
	bl	tm_cat				@ label
	vmov	s0, r5				@ value
	bl	tm_catg				@ number
	mov	r1, r4				@ unit
	bl	tm_cat				@ append
	pop	{r4, r5, r6, pc}		@ done

@ ----------------------------------------------------------------------------
@ er_result_lines - r10 = block, r5 = frequency index, r6 = line buffer, r8 = first screen line: the two
@ lines of one frequency. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	er_result_lines, %function
er_result_lines:
	push	{r4, r7, r9, lr}		@ work registers
	movs	r0, #ER_SIZE			@ bytes of a result
	mla	r4, r5, r0, r10			@ offset
	adds	r4, #MB_ESR			@ r4 = result
	add	r7, r10, #MB_LINE		@ r7 = text
	movs	r0, #0				@ empty
	strb	r0, [r7]			@ NUL
	mov	r0, r7				@ end
	ldr	r1, =er_fnames			@ the names
	ldr	r1, [r1, r5, lsl #2]		@ "1kHz " ...
	bl	tm_cat				@ start
	mov	r9, r0				@ r9 = end
	ldr	r1, [r4, #ER_VALID]		@ a result?
	cmp	r1, #0				@ none
	beq	6f				@ show dashes
	ldr	r0, [r4, #ER_FLAGS]		@ flags
	tst	r0, #PF_NOCYC			@ no signal?
	itt	ne				@ yes
	ldrne	r1, =er_t_nosig			@ "no signal"
	bne	5f				@ only that
	tst	r0, #PF_LOAD			@ generator loaded?
	itt	ne				@ yes
	ldrne	r1, =er_t_load			@ "generator loaded"
	bne	5f				@ no ESR
	tst	r0, #PF_OPEN			@ no current?
	itt	ne				@ yes
	ldrne	r1, =er_t_open			@ "open"
	bne	5f				@ no ESR
	tst	r0, #PF_LIMIT			@ a bound?
	beq	1f				@ no
	mov	r0, r9				@ end
	ldr	r1, =er_t_lt			@ "ESR < "
	vldr	s0, [r4, #ER_LIM]		@ bound
	ldr	r2, =er_t_ohm			@ " ohm"
	bl	er_value			@ append
	b	8f				@ first line done
1:	mov	r0, r9				@ end
	ldr	r1, =er_t_esr			@ "ESR "
	vldr	s0, [r4, #ER_ESR]		@ value
	ldr	r2, =er_t_ohm			@ " ohm"
	bl	er_value			@ append
	mov	r9, r0				@ end
	ldr	r1, [r4, #ER_FLAGS]		@ flags
	tst	r1, #PF_NOTCAP			@ no capacitance?
	beq	2f				@ there is one
	ldr	r1, =er_t_notcap		@ "  not capacitive"
	b	5f				@ append
2:	vldr	s0, [r4, #ER_C]			@ farad
	ldr	r1, =0x49742400			@ 1e6
	vmov	s1, r1				@ factor
	vmul.f32	s0, s0, s1		@ microfarad
	ldr	r1, =er_t_c			@ "  C "
	ldr	r2, =er_t_uf			@ " uF"
	bl	er_value			@ append
	b	8f				@ first line done
6:	ldr	r1, =er_t_none			@ "--"
5:	mov	r0, r9				@ end
	bl	tm_cat				@ append
8:	mov	r0, r8				@ line
	mov	r1, r7				@ text
	movw	r2, #C_WHITE			@ colour
	bl	tm_line				@ draw
	movs	r0, #0				@ empty
	strb	r0, [r7]			@ NUL
	ldr	r1, [r4, #ER_VALID]		@ a result?
	cmp	r1, #0				@ none
	beq	9f				@ empty second line
	ldr	r1, [r4, #ER_FLAGS]		@ flags
	tst	r1, #PF_OPEN			@ open: no impedance
	bne	9f				@ empty second line
	mov	r0, r7				@ end
	ldr	r1, =er_t_z			@ "  |Z| "
	vldr	s0, [r4, #ER_Z]			@ value
	ldr	r2, =er_t_ohm			@ " ohm"
	bl	er_value			@ append
	ldr	r1, =er_t_ph			@ "  "
	vldr	s0, [r4, #ER_PHASE]		@ degrees
	ldr	r2, =er_t_deg			@ " deg"
	bl	er_value			@ append
	ldr	r1, [r4, #ER_FLAGS]		@ flags
	tst	r1, #PF_UNSTABLE | PF_CLIP | PF_WEAK | PF_FREQ	@ doubtful?
	beq	9f				@ no
	ldr	r1, =er_t_bang			@ " !"
	bl	tm_cat				@ mark
9:	add	r0, r8, #1			@ second line
	mov	r1, r7				@ text
	movw	r2, #C_WHITE			@ colour
	bl	tm_line				@ draw
	pop	{r4, r7, r9, pc}		@ done

@ ----------------------------------------------------------------------------
@ er_draw - r0 = block: the text page. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	er_draw, %function
er_draw:
	push	{r4, r5, r6, r7, r8, r9, r10, lr}	@ eight words
	mov	r10, r0				@ r10 = block
	mov	r0, #LINE_BYTES			@ the drawing buffer
	bl	alloc_units_of_32_bytes		@ from the allocator
	mov	r6, r0				@ r6 = buffer
	cmp	r0, #0				@ no memory?
	bne	1f				@ got it
	bl	trend_nomem			@ say so
	b	99f				@ done
1:	movs	r5, #0				@ r5 = fixed line
2:	mov	r0, r5				@ line
	ldr	r1, =er_head			@ the wiring text
	ldr	r1, [r1, r5, lsl #2]		@ this line
	movw	r2, #C_HINT			@ colour
	bl	tm_line				@ draw
	adds	r5, #1				@ next
	cmp	r5, #4				@ four lines
	blo	2b				@ more
	add	r7, r10, #MB_LINE		@ r7 = text
	bl	esr_rindex			@ r1 = ohm
	mov	r4, r1				@ r4 = ohm
	movs	r0, #0				@ empty
	strb	r0, [r7]			@ NUL
	mov	r0, r7				@ end
	ldr	r1, =er_t_r			@ "R = "
	bl	tm_cat				@ label
	mov	r1, r4				@ ohm
	bl	tm_catu				@ number
	ldr	r1, =er_t_rk			@ " ohm  (13/14)"
	bl	tm_cat				@ unit
	movs	r0, #4				@ line
	mov	r1, r7				@ text
	movw	r2, #C_MARK			@ colour
	cmp	r4, #ESR_R_MIN			@ locked?
	itt	lo				@ yes
	ldrlo	r1, =er_t_locked		@ say why
	movwlo	r2, #C_WARN			@ yellow
	bl	tm_line				@ draw
	movs	r0, #5				@ line
	ldr	r1, =er_t_thru0			@ "through: none (2)"
	ldrb	r2, [r10, #MB_NTHRU]		@ there?
	cmp	r2, #NESRF			@ complete
	it	eq				@ yes
	ldreq	r1, =er_t_thru1			@ "through: done"
	movw	r2, #C_WHITE			@ colour
	bl	tm_line				@ draw
	movs	r0, #6				@ line
	ldr	r1, =er_t_short0		@ "short: none (5)"
	ldrb	r2, [r10, #MB_SHORT]		@ there?
	cmp	r2, #0				@ no
	it	ne				@ yes
	ldrne	r1, =er_t_short1		@ "short: done"
	movw	r2, #C_WHITE			@ colour
	bl	tm_line				@ draw
	ldrb	r0, [r10, #MB_MSG]		@ message
	bl	sw_msg				@ its text
	mov	r1, r0				@ text
	movs	r0, #7				@ line
	movw	r2, #C_WARN			@ colour
	bl	tm_line				@ draw
	movs	r5, #0				@ frequency
	mov	r8, #8				@ first result line
3:	bl	er_result_lines			@ two lines
	add	r8, r8, #2			@ next pair
	adds	r5, #1				@ next frequency
	cmp	r5, #NESRF			@ all
	blo	3b				@ more
	movs	r0, #14				@ line 14
	ldr	r1, =er_t_keys			@ the keys
	movw	r2, #C_HINT			@ colour
	bl	tm_line				@ draw
	mov	r0, r6				@ buffer
	bl	free_units_of_32_bytes		@ back
99:	pop	{r4, r5, r6, r7, r8, r9, r10, pc}	@ done

	.ltorg
	.p2align 2
er_res:		.word	10, 47, 100, 470, 1000, 5100
er_freqs:	.word	1000, 10000, 50000
er_head:	.word	er_h0, er_h1, er_h2, er_h3
er_fnames:	.word	er_n0, er_n1, er_n2
er_h0:		.asciz	"Capacitor ESR: GEN - R - cap+, cap- GND"
er_h1:		.asciz	"CH1 at the GEN side of R"
er_h2:		.asciz	"CH2 across the capacitor"
er_h3:		.asciz	"Discharge the capacitor first"
er_n0:		.asciz	"1kHz  "
er_n1:		.asciz	"10kHz "
er_n2:		.asciz	"50kHz "
er_t_r:		.asciz	"R = "
er_t_rk:	.asciz	" ohm  (13/14)"
er_t_locked:	.asciz	"this R needs drive check (13/14)"
er_t_thru0:	.asciz	"through: none (2)"
er_t_thru1:	.asciz	"through: done"
er_t_short0:	.asciz	"short: none (5)"
er_t_short1:	.asciz	"short: done"
er_t_keys:	.asciz	"15 measure  2 through  5 short  10 back"
er_t_none:	.asciz	"--"
er_t_nosig:	.asciz	"no signal"
er_t_load:	.asciz	"generator loaded: no ESR"
er_t_open:	.asciz	"open: no ESR"
er_t_notcap:	.asciz	"  not capacitive"
er_t_lt:	.asciz	"ESR < "
er_t_esr:	.asciz	"ESR "
er_t_c:		.asciz	"  C "
er_t_uf:	.asciz	" uF"
er_t_z:		.asciz	"  |Z| "
er_t_ph:	.asciz	"  "
er_t_deg:	.asciz	" deg"
er_t_ohm:	.asciz	" ohm"
er_t_bang:	.asciz	" !"
	.p2align 2
