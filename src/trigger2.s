@ trigger2.s - software triggers: runt, pulse width, rise / fall time and video line / field (design r5.7
@ with the corrections R10, R11, R20).  Part of the FNIRSI 2C53T firmware rewrite (hand-written Thumb-2
@ assembly).  The settings page 0x08006000 and the calibration words are neither written nor read here.
@
@ qual_find takes the place of the level crossing search in fn_080242ec (scope_acq_47.s).  Off, it calls the
@ search.  On, it walks the sample record the search would walk (1024 samples of the source ring, or 2048
@ interleaved ones at time base index 0..3 with one channel), finds the first event that qualifies and whose
@ trigger position lies in the range of the search, and stores position | 0x8000 in 0x20000eb4.  Nothing
@ found: the search's miss position without bit 15, and the verdict "rejected": with trigger mode Normal or
@ Single the display arrays keep the old trace and the decoders are not fed; with Auto the capture is shown
@ and marked "unqualified".  A rejected Single shot arms the scope again (REARM_CODE to the key task).
@ Only captured samples are seen: between two captures the scope is blind.
@
@ Levels: level 1 is the trigger level of the scope; level 2 is a setting.  A sample counts as above a level L
@ from L + 2, as below from L - 2; the codes L - 1, L, L + 1 keep the state (hysteresis of 3 codes).  An edge
@ is the first sample of the new state; the trigger position is the sample before the triggering edge.
@   runt    positive: rises over the lower level and falls back without passing the higher one; negative:
@           the mirror image.  Width = time between the two edges, trigger at the return.
@   pulse   positive: time above level 1; negative: time below.  Trigger at the trailing edge.
@   rise    rising: from the lower to the higher level; falling: the other way.  Trigger at the second one.
@   video   sync pulses below level 1, by width: 12 us or more = broad (field sync), 3.5 .. 8 us = line sync,
@           below 3.5 us = equalising.  Trigger on the leading (falling) edge: any line; the first broad pulse
@           of a field sync block (a non-broad pulse precedes it); the same for field 1 / field 2 (phase of
@           that edge against the last line sync before it: on the line grid = field 1, half a line off =
@           field 2, ITU-R BT.470-6 figure 2 notes and SMPTE 170M-2004 13.3); line n = the n-th line sync
@           after the block, inside the same capture.
@ Inverted polarity and video are handled by complementing the samples and levels, so one edge detector
@ serves both directions.

	.syntax unified
	.arch armv7e-m
	.fpu fpv4-sp-d16
	.thumb

	.include "src/parts/reserved_ram.inc"
	.include "src/parts/tools.inc"
	.include "src/parts/usb_ctl.inc"

	.equ	RAM_BASE,	0x200000F8	@ settings block of the scope
	.equ	RING1,		0x200006A8	@ CH1 samples, CH2 follows at + 1024
	.equ	LCD_REGION,	0x20008350	@ region being drawn: x, y, w, h (halfwords), buffer (word)
	.equ	SMALL_FONT,	0x200010E4	@ font record pointer of the small font
	.equ	C_SWTRIG,	0x07E2		@ colour of the trigger marker, used for tag and level 2
	.equ	BROAD_NS,	12000		@ video: low pulse of a field sync
	.equ	LINE_MIN_NS,	3500		@ video: shortest line sync
	.equ	LINE_MAX_NS,	8000		@ video: longest line sync
	.equ	H_PAL_NS,	64000		@ 625-line period
	.equ	H_NTSC_NS,	63556		@ 525-line period (SMPTE 170M table 2)
	.equ	EDGE_SAMPLES,	335		@ samples of a record outside the trigger position range

@ locals of qual_find (also read by its two leaf helpers, which do not move sp)
	.equ	L_SP,		0		@ ns per sample
	.equ	L_N,		4		@ samples of the record
	.equ	L_MASK,		8		@ 1 with interleaved rings, else 0 (ring select and shift)
	.equ	L_P,		12		@ two words: sample pointers
	.equ	L_O,		20		@ two words: offsets subtracted
	.equ	L_START,	28		@ first sample the triggering edge may be
	.equ	L_END,		32		@ one past the last
	.equ	L_HI,		36		@ samples walked
	.equ	L_INV,		40		@ 0xFF: samples complemented
	.equ	L_TYPE,		44		@ QT_*
	.equ	L_COND,		48		@ width / time condition
	.equ	L_T1,		52		@ time 1 in ns
	.equ	L_T2,		56		@ time 2 in ns
	.equ	L_PREV,		60		@ video: class of the previous low pulse, 0 none
	.equ	L_LAST,		64		@ video: leading edge of the last line sync, -1 none
	.equ	L_VSYNC,	68		@ video: 1 after a field sync block
	.equ	L_COUNT,	72		@ video: line syncs since it
	.equ	L_VMODE,	76		@ video: trigger on (0..4)
	.equ	L_LINE,		80		@ video: line number wanted
	.equ	L_H,		84		@ video: line period in ns
	.equ	L_TRIG,		88		@ video: leading edge of the pulse being classified
	.equ	SET_CURSOR,	0x20001063	@ menu cursor byte
	.equ	L_SIZE,		92		@ frame bytes (with 9 pushed words sp stays 8-byte aligned)

	.section .text.trigger2,"ax",%progbits
	.p2align 2

@ ============================================================================
@ small queries
@ ============================================================================

@ ----------------------------------------------------------------------------
@ qual_status - r0 = 0 no software trigger (or no tools block), 1 it qualifies, 2 off: X-Y, 3 off: roll time
@ base, 4 off: video needs 800 ns per sample or faster (line and field; at 2 us only "vertical sync").
@ Leaf; changes r0..r3 and the flags.
@ ----------------------------------------------------------------------------
	.global	qual_status
	.thumb_func
	.type	qual_status, %function
qual_status:
	ldr	r0, =V4 + V5_PTR		@ the pointer word
	ldr	r1, [r0]			@ r1 = tools block
	movs	r0, #0				@ off
	cbz	r1, 9f				@ no block
	ldrb	r2, [r1, #Q_TYPE]		@ type
	cbz	r2, 9f				@ off
	ldr	r3, =RAM_BASE			@ settings
	movs	r0, #2				@ X-Y
	ldrb.w	r12, [r3, #0x34]		@ XY flag
	cmp.w	r12, #0				@ on?
	bne	9f				@ yes: off
	movs	r0, #3				@ roll
	ldrb.w	r12, [r3, #0x2d]		@ time base index
	cmp.w	r12, #20			@ roll from 20 on
	bhs	9f				@ yes: off
	movs	r0, #1				@ runs
	cmp	r2, #QT_VIDEO			@ video?
	bne	9f				@ no
	cmp.w	r12, #10			@ 800 ns per sample or faster
	bls	9f				@ yes: every mode
	ldrb	r2, [r1, #Q_CFG + QF_VMODE]	@ stored video mode
	cmp.w	r12, #11			@ 2 us
	it	eq				@ there
	cmpeq	r2, #QV_VSYNC			@ vertical sync still works
	it	ne				@ every other case
	movne	r0, #4				@ too slow
9:	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ qual_spacing - r0 = ns per sample and r1 = 2 for interleaved rings (2048 samples), else 1, as the search
@ takes them: index 0..3 with one channel mode is interleaved at 4 ns, both channels there 8 ns per ring.
@ Leaf; changes r0..r3 and the flags.
@ ----------------------------------------------------------------------------
	.global	qual_spacing
	.thumb_func
	.type	qual_spacing, %function
qual_spacing:
	ldr	r3, =RAM_BASE			@ settings
	ldrb.w	r2, [r3, #0x2d]			@ time base index
	movs	r1, #1				@ one ring per channel
	cmp	r2, #19				@ a sampled time base?
	it	hi				@ roll
	movhi	r2, #19				@ slowest entry (roll is refused elsewhere)
	ldr	r0, =dc_spacing_ns		@ decode.s: ns per sample
	ldr.w	r0, [r0, r2, lsl #2]		@ of this index
	cmp	r2, #3				@ index 4 and up
	bhi	9f				@ one ring
	ldrb	r2, [r3, #0x14]			@ channel mode
	cmp	r2, #3				@ mode 3?
	beq	8f				@ both rings used separately
	movs	r1, #2				@ interleaved
	bx	lr				@ done at 4 ns
8:	movs	r0, #8				@ 8 ns
9:	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ qual_blocked - r0 = 1 when the last capture was rejected and the trigger mode is not Auto: it is neither
@ shown nor decoded. Leaf; changes r0, r1 and the flags.
@ ----------------------------------------------------------------------------
	.global	qual_blocked
	.thumb_func
	.type	qual_blocked, %function
qual_blocked:
	ldr	r0, =V4 + V5_PTR		@ the pointer word
	ldr	r0, [r0]			@ the block
	cbz	r0, 9f				@ none: r0 = 0
	ldrb	r0, [r0, #Q_VERDICT]		@ 1 = rejected
	ldr	r1, =RAM_BASE			@ settings
	ldrb	r1, [r1, #0x17]			@ trigger mode
	cmp	r1, #1				@ Auto?
	it	eq				@ yes
	moveq	r0, #0				@ shown all the same
9:	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ qual_opt - r0 = setting QF_*: r0 = its value (stored + default) modulo the count. Without a block the
@ default. Leaf; changes r0..r3 and the flags.
@ ----------------------------------------------------------------------------
	.global	qual_opt
	.thumb_func
	.type	qual_opt, %function
qual_opt:
	ldr	r1, =V4 + V5_PTR		@ the pointer word
	ldr	r1, [r1]			@ the block
	movs	r2, #0				@ stored value without a block
	cbz	r1, 1f				@ none
	add	r1, r1, r0			@ the byte
	ldrb	r2, [r1, #Q_CFG]		@ stored
1:	ldr	r1, =qual_default		@ defaults
	ldrb	r3, [r1, r0]			@ of this setting
	add	r2, r2, r3			@ value before the wrap
	ldr	r1, =qual_count			@ counts
	ldrb	r3, [r1, r0]			@ of this setting
	udiv	r0, r2, r3			@ quotient
	mls	r0, r0, r3, r2			@ remainder
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ qual_time_ns - r0 = time list index 0..24: r0 = ns. Leaf; changes r1.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	qual_time_ns, %function
qual_time_ns:
	ldr	r1, =qual_times			@ the list
	ldr.w	r0, [r1, r0, lsl #2]		@ its value
	bx	lr				@ done

	.ltorg

@ ============================================================================
@ the qualifier (osc task)
@ ============================================================================

@ ----------------------------------------------------------------------------
@ qual_find - in place of find_level_crossing (fn_080242ec). Output: r0 = 1 the display arrays are to keep
@ the old trace (rejected, trigger mode Normal or Single), else 0. Writes Q_VERDICT. Keeps r4..r11.
@ Loop: r4 block, r5 sample number, r6 state of the first level, r7 of the second (0 below, 1 above, 2 not
@ known), r8 sample of the edge that opened the event (-1 none), r9 1 = runt passed the second level,
@ r10 first level, r11 second level.
@ ----------------------------------------------------------------------------
	.global	qual_find
	.thumb_func
	.type	qual_find, %function
qual_find:
	push	{r4, r5, r6, r7, r8, r9, r10, r11, lr}
	sub	sp, #L_SIZE			@ the parameters
	bl	qual_status			@ does a software trigger run?
	cmp	r0, #1				@ yes?
	bne	.Lq_vendor			@ no: the level search

	ldr	r0, =V4 + V5_PTR		@ the pointer word
	ldr	r4, [r0]			@ r4 = tools block (status 1: not 0)
	ldrb	r0, [r4, #Q_TYPE]		@ type
	str	r0, [sp, #L_TYPE]		@ kept
	bl	qual_spacing			@ r0 = ns, r1 = 1 or 2
	str	r0, [sp, #L_SP]			@ spacing
	lsls	r2, r1, #10			@ 1024 or 2048
	str	r2, [sp, #L_N]			@ samples
	subs	r3, r1, #1			@ 0 or 1
	str	r3, [sp, #L_MASK]		@ ring select / shift
	ldr	r6, =RAM_BASE			@ settings
	ldr	r0, =RING1			@ CH1 ring
	movs	r2, #0				@ offset 0
	str	r2, [sp, #L_O]			@ even samples
	str	r2, [sp, #L_O + 4]		@ odd samples
	cmp	r1, #2				@ interleaved?
	beq	1f				@ yes
	ldrb	r2, [r6, #0x16]			@ trigger source 0 / 1
	add	r0, r0, r2, lsl #10		@ its ring
	str	r0, [sp, #L_P]			@ both pointers
	str	r0, [sp, #L_P + 4]		@ the same
	b	3f				@ range
1:	str	r0, [sp, #L_P]			@ even: ring 1
	add	r0, r0, #1024			@ ring 2
	str	r0, [sp, #L_P + 4]		@ odd
	ldrb	r2, [r6, #0x14]			@ channel mode
	cmp	r2, #1				@ mode 1?
	beq	2f				@ yes
	ldrb.w	r2, [r6, #0x351]		@ 0x20000449 on even samples
	str	r2, [sp, #L_O]			@ offset
	b	3f				@ range
2:	ldrb.w	r2, [r6, #0x350]		@ 0x20000448 on odd samples
	str	r2, [sp, #L_O + 4]		@ offset

@ --- the positions the level search would take (measure_37.s)
3:	ldrh	r0, [r6, #0x1a]			@ h = 0x20000112
	movs	r2, #0				@ Single extra
	ldrb	r3, [r6, #0x17]			@ trigger mode
	cmp	r3, #2				@ Single?
	bne	4f				@ no
	ldrh.w	r2, [r6, #0x46]			@ 0x2000013e
	muls	r2, r1, r2			@ times the step
4:	add	r3, r0, r2			@ h + extra
	add	r1, r3, #0x9e			@ + 0x9e
	uxth	r1, r1				@ 16 bits
	adds	r1, #10				@ first candidate edge
	str	r1, [sp, #L_START]		@ start
	ldr	r5, [sp, #L_N]			@ N
	add	r3, r3, r5			@ + N
	subs	r3, #0xa7			@ - 0xa7
	uxth	r3, r3				@ 16 bits
	str	r3, [sp, #L_END]		@ end
	cmp	r3, r5				@ beyond the record?
	it	lo				@ no
	movlo	r3, r5				@ walk the whole record
	lsls	r5, r5, #1			@ at most twice the record
	cmp	r3, r5				@ more?
	it	hi				@ yes
	movhi	r3, r5				@ limit
	str	r3, [sp, #L_HI]			@ samples walked

@ --- levels: r10 = level 1, r11 = level 2, complemented for negative polarity and video
	ldrb	r0, [r6, #0x2e]			@ running?
	cmp	r0, #0				@ stopped
	ite	ne				@ as the search picks the level
	ldrshne.w	r10, [r6, #0x1c]	@ 0x20000114
	ldrsheq.w	r10, [r6, #0xdc6]	@ 0x20000ebe
	add	r10, r10, #128			@ as a sample code
	movs	r0, #QF_LVL2			@ level 2 setting
	bl	qual_opt			@ 0..40
	add	r0, r0, r0, lsl #2		@ steps of 5
	add	r11, r0, #28			@ -100 is code 28
	movs	r0, #QF_POL			@ polarity
	bl	qual_opt			@ 0 positive, 1 negative
	ldr	r1, [sp, #L_TYPE]		@ type
	cmp	r1, #QT_VIDEO			@ video syncs are low
	it	eq				@ so
	moveq	r0, #1				@ complemented
	movs	r2, #0				@ as sampled
	cbz	r0, 5f				@ positive
	movs	r2, #255			@ complement mask
	rsb	r10, r10, #255			@ level 1 mirrored
	rsb	r11, r11, #255			@ level 2 mirrored
5:	str	r2, [sp, #L_INV]		@ kept
	cmp	r1, #QT_RUNT			@ two levels?
	beq	6f				@ runt
	cmp	r1, #QT_RISE			@ rise
	beq	6f				@ yes
	mov	r11, r10			@ one level
	b	7f				@ conditions
6:	cmp	r10, r11			@ first = the lower one
	beq	61f				@ equal: nothing can qualify
	blt	7f				@ in order
	mov	r0, r10				@ swap
	mov	r10, r11			@ lower
	mov	r11, r0				@ higher
	b	7f				@ conditions
61:	ldr	r0, [sp, #L_END]		@ empty range
	str	r0, [sp, #L_START]		@ no edge is inside

@ --- the condition and its times; a time the record cannot hold rejects every capture (R20)
7:	movs	r0, #QF_COND			@ condition
	bl	qual_opt			@ 0 any, 1 less, 2 greater, 3 inside, 4 outside
	str	r0, [sp, #L_COND]		@ kept
	movs	r0, #QF_T1			@ time 1
	bl	qual_opt			@ index
	bl	qual_time_ns			@ ns
	str	r0, [sp, #L_T1]			@ kept
	movs	r0, #QF_T2			@ time 2
	bl	qual_opt			@ index
	bl	qual_time_ns			@ ns
	str	r0, [sp, #L_T2]			@ kept
	ldr	r1, [sp, #L_N]			@ N
	subw	r1, r1, #EDGE_SAMPLES		@ positions the range holds
	ldr	r2, [sp, #L_SP]			@ spacing
	muls	r1, r2, r1			@ longest time in ns
	ldr	r2, [sp, #L_COND]		@ condition
	cbz	r2, 8f				@ any: no time used
	ldr	r3, [sp, #L_TYPE]		@ type
	cmp	r3, #QT_VIDEO			@ video uses no times
	beq	8f				@ skip
	ldr	r3, [sp, #L_T1]			@ time 1
	cmp	r3, r1				@ too long?
	bhi	71f				@ yes
	cmp	r2, #3				@ inside / outside also use time 2
	blo	8f				@ no
	cmp	r0, r1				@ time 2 too long?
	bls	8f				@ no
71:	ldr	r0, [sp, #L_END]		@ empty range
	str	r0, [sp, #L_START]		@ rejected

@ --- video settings
8:	movs	r0, #QF_VMODE			@ trigger on
	bl	qual_opt			@ 0..4
	str	r0, [sp, #L_VMODE]		@ kept
	movs	r0, #QF_LINE			@ line number
	bl	qual_opt			@ 0..11
	adds	r0, #1				@ 1..12
	str	r0, [sp, #L_LINE]		@ kept
	movs	r0, #QF_STD			@ standard
	bl	qual_opt			@ 0 PAL, 1 NTSC
	cmp	r0, #0				@ PAL?
	ite	eq				@ yes
	movweq	r0, #H_PAL_NS			@ 64 us
	movwne	r0, #H_NTSC_NS			@ 63.556 us
	str	r0, [sp, #L_H]			@ line period
	movs	r0, #0				@ no pulse yet
	str	r0, [sp, #L_PREV]		@ class
	str	r0, [sp, #L_VSYNC]		@ no field sync yet
	str	r0, [sp, #L_COUNT]		@ no line counted
	movs	r5, #0				@ first sample
	movs	r9, #0				@ not passed
	movs	r6, #2				@ first level not known
	movs	r7, #2				@ second level not known
	mov	r8, #-1				@ no event open
	str	r8, [sp, #L_LAST]		@ no line sync yet

@ --- the walk
.Lq_loop:
	mov	r0, r5				@ sample number
	ldr	r1, [sp, #L_N]			@ N
	cmp	r0, r1				@ past the record?
	it	hs				@ wrap (Single extra)
	subhs	r0, r0, r1			@ from the start
	ldr	r2, [sp, #L_MASK]		@ 0 or 1
	and	r1, r0, r2			@ which ring
	lsr.w	r0, r0, r2			@ index inside it
	add	r2, sp, #L_P			@ pointers
	ldr.w	r2, [r2, r1, lsl #2]		@ of that ring
	ldrb	r0, [r2, r0]			@ the sample
	add	r2, sp, #L_O			@ offsets
	ldr.w	r2, [r2, r1, lsl #2]		@ of that ring
	subs	r0, r0, r2			@ corrected
	uxtb	r0, r0				@ as the search takes it
	ldr	r2, [sp, #L_INV]		@ complement mask
	eors	r0, r2				@ polarity
	mov	r12, r6				@ state before
	add	r1, r10, #1			@ level 1 + 1
	cmp	r0, r1				@ above it?
	it	gt				@ yes
	movgt	r6, #1				@ high
	adds	r1, r0, #1			@ sample + 1
	cmp	r1, r10				@ below level 1 - 1?
	it	lt				@ yes
	movlt	r6, #0				@ low
	add	r1, r11, #1			@ level 2 + 1
	cmp	r0, r1				@ above it?
	it	gt				@ yes
	movgt	r7, #1				@ high
	adds	r1, r0, #1			@ sample + 1
	cmp	r1, r11				@ below level 2 - 1?
	it	lt				@ yes
	movlt	r7, #0				@ low
	@ r3 = 1 rising edge of level 1, 2 falling edge, 0 none
	movs	r3, #0				@ none
	cmp	r12, #0				@ was low
	it	eq				@ yes
	cmpeq	r6, #1				@ and is high
	it	eq				@ rising
	moveq	r3, #1				@ edge
	cmp	r12, #1				@ was high
	it	eq				@ yes
	cmpeq	r6, #0				@ and is low
	it	eq				@ falling
	moveq	r3, #2				@ edge
	cmp	r3, #1				@ rising?
	bne	1f				@ no
	mov	r8, r5				@ an event opens
	movs	r9, #0				@ second level not passed
1:	ldr	r0, [sp, #L_TYPE]		@ type
	cmp	r8, #0				@ event open?
	blt	.Lq_next			@ no
	cmp	r0, #QT_RISE			@ rise / fall time?
	beq	.Lq_rise			@ yes
	cmp	r0, #QT_RUNT			@ runt?
	bne	2f				@ pulse or video
	cmp	r7, #1				@ second level passed?
	it	eq				@ yes
	moveq	r9, #1				@ then it is no runt
2:	cmp	r3, #2				@ does the event close?
	bne	.Lq_next			@ not yet
	mov	r0, r8				@ opening edge
	mov	r1, r5				@ closing edge
	mov	r8, #-1				@ closed
	ldr	r2, [sp, #L_TYPE]		@ type
	cmp	r2, #QT_VIDEO			@ a sync pulse?
	beq	3f				@ yes
	cmp	r9, #0				@ runt: passed the second level?
	bne	.Lq_next			@ yes: no runt
	bl	qual_event			@ in range and time as wanted?
	cmp	r0, #0				@ yes
	beq	.Lq_next			@ no
	b	.Lq_found			@ trigger at r5
3:	str	r0, [sp, #L_TRIG]		@ the leading edge
	bl	qual_video			@ classify
	cbz	r0, .Lq_next			@ not wanted
	ldr	r5, [sp, #L_TRIG]		@ trigger at the leading edge
	b	.Lq_found			@ done
.Lq_rise:
	cmp	r3, #2				@ fell back below the first level?
	bne	4f				@ no
	mov	r8, #-1				@ the event is void
	b	.Lq_next			@ next sample
4:	cmp	r7, #1				@ second level reached?
	bne	.Lq_next			@ not yet
	mov	r0, r8				@ first crossing
	mov	r1, r5				@ second crossing
	mov	r8, #-1				@ closed
	bl	qual_event			@ in range and time as wanted?
	cmp	r0, #0				@ yes
	bne	.Lq_found			@ trigger at r5
.Lq_next:
	adds	r5, #1				@ next sample
	ldr	r0, [sp, #L_HI]			@ samples walked
	cmp	r5, r0				@ done?
	blo	.Lq_loop			@ more

@ --- nothing qualified: the miss position of the search, bit 15 clear
	movs	r0, #1				@ rejected
	strb	r0, [r4, #Q_VERDICT]		@ verdict
	ldr	r6, =RAM_BASE			@ settings
	ldrh	r0, [r6, #0x1a]			@ h
	adds	r0, #0xa8			@ miss position
	bfc	r0, #15, #17			@ 15 bits
	strh.w	r0, [r6, #0xdbc]		@ 0x20000eb4
	bl	qual_blocked			@ r0 = 1 unless the mode is Auto
	b	.Lq_out				@ done
.Lq_found:
	movs	r0, #0				@ qualified
	strb	r0, [r4, #Q_VERDICT]		@ verdict
	subs	r1, r5, #1			@ the sample before the edge
	bfc	r1, #15, #17			@ 15 bits
	orr	r1, r1, #0x8000			@ found
	ldr	r6, =RAM_BASE			@ settings
	strh.w	r1, [r6, #0xdbc]		@ 0x20000eb4
	b	.Lq_out				@ r0 = 0
.Lq_vendor:
	ldr	r0, =V4 + V5_PTR		@ the block
	ldr	r0, [r0]			@ read it
	cbz	r0, 1f				@ none
	movs	r1, #0				@ no verdict without the qualifier
	strb	r1, [r0, #Q_VERDICT]		@ cleared
1:	bl	find_level_crossing		@ the level search
	movs	r0, #0				@ nothing to hold back
.Lq_out:
	add	sp, #L_SIZE			@ drop the parameters
	pop	{r4, r5, r6, r7, r8, r9, r10, r11, pc}
	.ltorg

@ ----------------------------------------------------------------------------
@ qual_event - leaf of qual_find (reads its locals): r0 = opening sample, r1 = triggering sample. Output:
@ r0 = 1 the triggering edge is in the range and the time between the two meets the condition, else 0.
@ Changes r1..r3 and the flags.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	qual_event, %function
qual_event:
	ldr	r2, [sp, #L_START]		@ first position
	cmp	r1, r2				@ before it?
	blo	9f				@ no event
	ldr	r2, [sp, #L_END]		@ one past the last
	cmp	r1, r2				@ behind it?
	bhs	9f				@ no event
	subs	r0, r1, r0			@ samples between the edges
	ldr	r2, [sp, #L_SP]			@ spacing
	muls	r0, r2, r0			@ time in ns
	ldr	r2, [sp, #L_COND]		@ condition
	cmp	r2, #0				@ any?
	beq	8f				@ yes
	ldr	r1, [sp, #L_T1]			@ time 1
	cmp	r2, #1				@ less than?
	bne	1f				@ no
	cmp	r0, r1				@ below?
	blo	8f				@ yes
	b	9f				@ no
1:	cmp	r2, #2				@ greater than?
	bne	2f				@ no
	cmp	r0, r1				@ above?
	bhi	8f				@ yes
	b	9f				@ no
2:	ldr	r3, [sp, #L_T2]			@ time 2
	cmp	r1, r3				@ in order?
	bls	3f				@ yes
	eors	r1, r3				@ swap
	eors	r3, r1				@ the two
	eors	r1, r3				@ times
3:	cmp	r0, r1				@ below the shorter one?
	blo	4f				@ outside
	cmp	r0, r3				@ above the longer one?
	bhi	4f				@ outside
	cmp	r2, #3				@ inside wanted?
	beq	8f				@ yes
	b	9f				@ no
4:	cmp	r2, #4				@ outside wanted?
	bne	9f				@ no
8:	movs	r0, #1				@ qualifies
	bx	lr				@ done
9:	movs	r0, #0				@ does not
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ qual_video - leaf of qual_find (reads and writes its locals): r0 = leading edge, r1 = trailing edge of a
@ sync pulse. Output: r0 = 1 this pulse triggers. Changes r1..r3, r12 and the flags.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	qual_video, %function
qual_video:
	subs	r1, r1, r0			@ width in samples
	ldr	r2, [sp, #L_SP]			@ spacing
	muls	r1, r2, r1			@ width in ns
	movs	r2, #4				@ other
	movw	r3, #BROAD_NS			@ field sync
	cmp	r1, r3				@ that long?
	blo	1f				@ no
	movs	r2, #3				@ broad
	b	3f				@ classified
1:	movw	r3, #LINE_MIN_NS		@ shortest line sync
	cmp	r1, r3				@ shorter?
	bhs	2f				@ no
	movs	r2, #2				@ equalising
	b	3f				@ classified
2:	movw	r3, #LINE_MAX_NS		@ longest line sync
	cmp	r1, r3				@ inside?
	it	ls				@ yes
	movls	r2, #1				@ line
3:	ldr	r3, [sp, #L_PREV]		@ r3 = class of the pulse before
	str	r2, [sp, #L_PREV]		@ this one from now on
	movs	r12, #0				@ 1 = leading edge inside the range
	ldr	r1, [sp, #L_START]		@ first position
	cmp	r0, r1				@ before it?
	blo	4f				@ yes
	ldr	r1, [sp, #L_END]		@ one past the last
	cmp	r0, r1				@ behind it?
	it	lo				@ inside
	movlo	r12, #1				@ yes
4:	ldr	r1, [sp, #L_VMODE]		@ trigger on
	cmp	r2, #1				@ a line sync?
	bne	6f				@ no
	str	r0, [sp, #L_LAST]		@ the line grid
	cmp	r1, #QV_LINE			@ any line?
	beq	8f				@ if in range
	cmp	r1, #QV_NTH			@ line n?
	bne	9f				@ no other mode takes a line sync
	ldr	r2, [sp, #L_VSYNC]		@ field sync seen?
	cmp	r2, #0				@ not yet
	beq	9f				@ nothing to count from
	ldr	r2, [sp, #L_COUNT]		@ lines
	adds	r2, #1				@ one more
	str	r2, [sp, #L_COUNT]		@ kept
	ldr	r3, [sp, #L_LINE]		@ wanted
	cmp	r2, r3				@ this one?
	beq	8f				@ if in range
	b	9f				@ no
6:	cmp	r2, #3				@ a broad pulse?
	bne	9f				@ no
	cmp	r3, #0				@ the first pulse of the capture: its block start is unknown
	beq	9f				@ no
	cmp	r3, #3				@ a further broad pulse of the block?
	beq	9f				@ yes
	movs	r2, #1				@ field sync block found
	str	r2, [sp, #L_VSYNC]		@ count lines from here
	movs	r2, #0				@ none yet
	str	r2, [sp, #L_COUNT]		@ count
	cmp	r1, #QV_VSYNC			@ vertical sync?
	beq	8f				@ if in range
	cmp	r1, #QV_FIELD1			@ field 1?
	beq	7f				@ phase test
	cmp	r1, #QV_FIELD2			@ field 2?
	bne	9f				@ no
7:	ldr	r2, [sp, #L_LAST]		@ last line sync before the block
	cmp	r2, #0				@ none?
	blt	9f				@ no reference
	subs	r2, r0, r2			@ samples since it
	ldr	r3, [sp, #L_SP]			@ spacing
	muls	r2, r3, r2			@ ns
	ldr	r3, [sp, #L_H]			@ line period
	udiv	r1, r2, r3			@ whole lines
	mls	r2, r1, r3, r2			@ r2 = phase inside a line
	lsrs	r1, r3, #2			@ a quarter line
	cmp	r2, r1				@ just after the grid?
	blo	71f				@ field 1
	subs	r3, r3, r1			@ three quarters
	cmp	r2, r3				@ just before the next line?
	bhi	71f				@ field 1
	ldr	r1, [sp, #L_VMODE]		@ wanted
	cmp	r1, #QV_FIELD2			@ field 2: half a line off
	beq	8f				@ yes
	b	9f				@ no
71:	ldr	r1, [sp, #L_VMODE]		@ wanted
	cmp	r1, #QV_FIELD1			@ field 1
	bne	9f				@ no
8:	mov	r0, r12				@ in range?
	bx	lr				@ done
9:	movs	r0, #0				@ not this one
	bx	lr				@ done

	.ltorg

@ ============================================================================
@ Single shots: arming again
@ ============================================================================

@ ----------------------------------------------------------------------------
@ qual_single_rejected - osc task, after a Single capture: clears the run flag and gives r0 = 1 when the
@ capture was rejected while still running; then the re-arm is marked pending (Q_REARM) in the same step.
@ Interrupts are off from the run flag's read to the mark, so a STOP by the key task comes either before (no
@ re-arm) or after (it ends the pending re-arm). Leaf; changes r0..r2, r12 and the flags.
@ ----------------------------------------------------------------------------
	.global	qual_single_rejected
	.thumb_func
	.type	qual_single_rejected, %function
qual_single_rejected:
	mrs	r12, primask			@ as it is
	cpsid	i				@ one step for the key task
	ldr	r0, =V4 + V5_PTR		@ the pointer word
	ldr	r1, [r0]			@ r1 = block
	movs	r0, #0				@ stands
	cbz	r1, 1f				@ no block
	ldrb	r0, [r1, #Q_VERDICT]		@ rejected?
	ldr	r2, =RAM_BASE			@ settings
	ldrb	r2, [r2, #0x2e]			@ run flag
	cmp	r2, #0				@ stopped by the user meanwhile
	it	eq				@ yes
	moveq	r0, #0				@ no new shot
	cbz	r0, 1f				@ nothing to arm
	movs	r2, #1				@ pending
	strb	r2, [r1, #Q_REARM]		@ mark
1:	ldr	r1, =RAM_BASE			@ settings
	movs	r2, #0				@ stopped
	strb	r2, [r1, #0x2e]			@ run flag (A) cleared
	msr	primask, r12			@ as before
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ qual_rearm_post - osc task: posts REARM_CODE to the key task without waiting while the re-arm marked by
@ qual_single_rejected still stands; a full queue is retried by qual_poll. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	qual_rearm_post
	.thumb_func
	.type	qual_rearm_post, %function
qual_rearm_post:
	push	{r4, lr}
	sub	sp, #8				@ queue item
	ldr	r0, =V4 + V5_PTR		@ the pointer word
	ldr	r4, [r0]			@ r4 = block
	cbz	r4, 9f				@ none
	ldrb	r0, [r4, #Q_REARM]		@ still pending?
	cbz	r0, 9f				@ ended since the shot
	movs	r0, #REARM_CODE			@ the code
	str	r0, [sp]			@ item
	ldr	r0, =KEY_QUEUE			@ the key queue
	ldr	r0, [r0]			@ handle
	mov	r1, sp				@ item address
	movs	r2, #0				@ no wait
	bl	queue_send_timeout		@ post
	cmp	r0, #1				@ taken?
	beq	9f				@ yes
	mrs	r0, primask			@ as it is
	cpsid	i				@ against a STOP between read and write
	ldrb	r1, [r4, #Q_REARM]		@ still pending?
	cmp	r1, #0				@ ended
	itt	ne				@ no
	movne	r1, #2				@ to be posted again
	strbne	r1, [r4, #Q_REARM]		@ mark
	msr	primask, r0			@ as before
9:	add	sp, #8				@ drop the item
	pop	{r4, pc}			@ done

@ ----------------------------------------------------------------------------
@ qual_poll - osc task, once per pass: posts a re-arm the queue refused. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	qual_poll
	.thumb_func
	.type	qual_poll, %function
qual_poll:
	ldr	r0, =V4 + V5_PTR		@ the pointer word
	ldr	r0, [r0]			@ the block
	cbz	r0, 9f				@ none
	mrs	r12, primask			@ as it is
	cpsid	i				@ against a STOP between read and write
	ldrb	r1, [r0, #Q_REARM]		@ state
	cmp	r1, #2				@ waiting to be posted?
	itt	eq				@ yes
	moveq	r1, #1				@ pending
	strbeq	r1, [r0, #Q_REARM]		@ mark
	msr	primask, r12			@ as before (the flags stay)
	beq	qual_rearm_post			@ post it
9:	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ qual_disarm - drops a pending re-arm (USB SCOPE_RUN, trigger type change). Leaf; changes r0, r1.
@ ----------------------------------------------------------------------------
	.global	qual_disarm
	.thumb_func
	.type	qual_disarm, %function
qual_disarm:
	ldr	r0, =V4 + V5_PTR		@ the pointer word
	ldr	r0, [r0]			@ the block
	cbz	r0, 9f				@ none
	movs	r1, #0				@ no re-arm
	strb	r1, [r0, #Q_REARM]		@ dropped
9:	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ qual_key - r0 = key (key task, before every other handler): a pending re-arm ends with a STOP (key 15 on
@ the scope page; the scope already stands, so the key is taken) and with a key that leaves the page (1, 17,
@ 18, 19, 22); every other key leaves it pending. Output: r0 = 1 consumed, 0 the key goes on. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	qual_key
	.thumb_func
	.type	qual_key, %function
qual_key:
	ldr	r1, =V4 + V5_PTR		@ the pointer word
	ldr	r1, [r1]			@ the block
	cmp	r1, #0				@ none?
	beq	8f				@ nothing pending
	ldrb	r2, [r1, #Q_REARM]		@ pending?
	cmp	r2, #0				@ no
	beq	8f				@ goes on
	cmp	r0, #15				@ run / stop?
	beq	1f				@ yes
	cmp	r0, #1				@ power
	beq	2f				@ leaves
	cmp	r0, #22				@ main menu
	beq	2f				@ leaves
	sub	r2, r0, #17			@ page keys 17..19
	cmp	r2, #2				@ one of them?
	bhi	8f				@ another key: still pending
	cmp	r0, #18				@ the scope page's key
	bne	2f				@ another page
	ldr	r2, =UI_PAGE			@ page byte
	ldrb	r2, [r2]			@ read it
	and	r2, r2, #0x7F			@ without the low battery bit
	cmp	r2, #2				@ shown already: nothing is left
	beq	8f				@ still pending
2:	movs	r2, #0				@ ended by this key
	strb	r2, [r1, #Q_REARM]		@ cleared
	b	8f				@ it goes on
1:	ldr	r2, =UI_PAGE			@ page byte
	ldrb	r2, [r2]			@ read it
	and	r2, r2, #0x7F			@ without the low battery bit
	cmp	r2, #2				@ scope page?
	bne	8f				@ no STOP there: still pending
	movs	r2, #0				@ ended by the STOP
	strb	r2, [r1, #Q_REARM]		@ cleared
	ldr	r1, =RAM_BASE			@ settings
	ldrb	r1, [r1, #0x2e]			@ run flag
	cmp	r1, #0				@ already running again?
	bne	8f				@ yes: the key stops it
	movs	r0, #1				@ consumed: it stays stopped
	bx	lr				@ done
8:	movs	r0, #0				@ goes on
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ qual_rearm_job - key task, code REARM_CODE: when the re-arm still stands (scope page, Single mode, software
@ trigger qualifying, stopped) it runs key 15's path. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	qual_rearm_job
	.thumb_func
	.type	qual_rearm_job, %function
qual_rearm_job:
	push	{r4, lr}
	ldr	r0, =V4 + V5_PTR		@ the pointer word
	ldr	r4, [r0]			@ r4 = block
	cbz	r4, 9f				@ none
	ldrb	r0, [r4, #Q_REARM]		@ still pending?
	cbz	r0, 9f				@ cancelled
	movs	r0, #0				@ taken
	strb	r0, [r4, #Q_REARM]		@ cleared
	ldr	r0, =UI_PAGE			@ page byte
	ldrb	r0, [r0]			@ read it
	and	r0, r0, #0x7F			@ without the low battery bit
	cmp	r0, #2				@ scope page?
	bne	9f				@ no
	ldr	r0, =RAM_BASE			@ settings
	ldrb	r1, [r0, #0x17]			@ trigger mode
	cmp	r1, #2				@ still Single?
	bne	9f				@ no
	ldrb	r1, [r0, #0x2e]			@ run flag
	cmp	r1, #0				@ stopped?
	bne	9f				@ running already
	bl	qual_status			@ qualifier still on?
	cmp	r0, #1				@ yes
	bne	9f				@ no
	bl	trend_run_toggle		@ key 15: run
9:	pop	{r4, pc}			@ done

	.ltorg

@ ============================================================================
@ screen (display task)
@ ============================================================================

@ ----------------------------------------------------------------------------
@ qual_overlay - scope_overlays: on the scope page with a software trigger chosen, level 2 as a dashed line
@ (runt, rise time) and the tag "SW <type>" at the lower left with " wait" (rejected, nothing new shown),
@ " unqualified" (Auto shows a rejected capture) or why it is off. Keeps r4..r11.
@ Frame: [sp..15] draw arguments, [sp,#16] 40 bytes of text.
@ ----------------------------------------------------------------------------
	.global	qual_overlay
	.thumb_func
	.type	qual_overlay, %function
qual_overlay:
	push	{r4, r5, r6, r7, r8, lr}	@ six words
	sub	sp, #56				@ arguments and text
	ldr	r0, =UI_PAGE			@ page byte
	ldrb	r0, [r0]			@ read it
	and	r0, r0, #0x7F			@ without the low battery bit
	cmp	r0, #2				@ scope page?
	bne	99f				@ no
	bl	qual_status			@ chosen?
	cmp	r0, #0				@ off
	beq	99f				@ nothing
	mov	r5, r0				@ r5 = status
	ldr	r0, =V4 + V5_PTR		@ the block
	ldr	r4, [r0]			@ r4 = block (status not 0)
	ldrb	r6, [r4, #Q_TYPE]		@ r6 = type
	cmp	r5, #1				@ qualifying?
	bne	3f				@ no line
	cmp	r6, #QT_RUNT			@ two levels?
	beq	1f				@ yes
	cmp	r6, #QT_RISE			@ rise
	bne	3f				@ one level
1:	movs	r0, #QF_LVL2			@ level 2
	bl	qual_opt			@ 0..40
	add	r0, r0, r0, lsl #2		@ times 5
	rsb	r1, r0, #220			@ row: 120 - (value - 100)
	ldr	r0, =LCD_REGION			@ the region
	ldrh	r2, [r0, #2]			@ region y
	subs	r1, r1, r2			@ row inside it
	ldrh	r2, [r0, #6]			@ height
	cmp	r1, r2				@ outside (also above)?
	bhs	3f				@ nothing here
	ldrh	r2, [r0, #0]			@ region x
	ldrh	r3, [r0, #4]			@ width
	ldr	r0, [r0, #8]			@ buffer
	mul	r1, r1, r3			@ first pixel of the row
	add	r0, r0, r1, lsl #1		@ its address
	movs	r1, #9				@ trace area from x 9
	movw	r7, #C_SWTRIG			@ colour
2:	tst	r1, #4				@ dash: 4 on, 4 off
	bne	21f				@ gap
	subs	r12, r1, r2			@ column in the region
	cmp	r12, r3				@ outside (also left)?
	it	lo				@ inside
	strhlo.w	r7, [r0, r12, lsl #1]	@ the pixel
21:	adds	r1, #1				@ next column
	cmp	r1, #310			@ to x 309
	blo	2b				@ more
@ --- the tag
3:	add	r7, sp, #16			@ r7 = text
	ldr	r0, =qual_tags			@ "SW <type>"
	ldr.w	r1, [r0, r6, lsl #2]		@ of the type
	mov	r0, r7				@ into the buffer
	bl	qual_append			@ copy
	ldr	r1, =qual_t_xy			@ off: X-Y
	cmp	r5, #2				@ that?
	beq	5f				@ yes
	ldr	r1, =qual_t_roll		@ off: roll
	cmp	r5, #3				@ that?
	beq	5f				@ yes
	ldr	r1, =qual_t_slow		@ video: time base too slow
	cmp	r5, #4				@ that?
	beq	5f				@ yes
	ldrb	r1, [r4, #Q_VERDICT]		@ rejected?
	cbz	r1, 6f				@ no
	ldr	r2, =RAM_BASE			@ settings
	ldr	r1, =qual_t_unq			@ Auto: unqualified
	ldrb	r3, [r2, #0x17]			@ trigger mode
	cmp	r3, #1				@ Auto?
	beq	5f				@ yes
	ldr	r1, =qual_t_wait		@ waiting
	ldrb	r3, [r2, #0x2e]			@ running?
	cmp	r3, #0				@ yes
	bne	5f				@ show it
	ldrb	r3, [r4, #Q_REARM]		@ a Single about to run again?
	cbz	r3, 6f				@ no: stopped
5:	bl	qual_append			@ the suffix
6:	add	r0, sp, #16			@ the text
	str	r0, [sp, #0]			@ argument: text
	ldr	r0, =SMALL_FONT			@ small font
	str	r0, [sp, #4]			@ argument
	movw	r0, #C_SWTRIG			@ colour
	str	r0, [sp, #8]			@ argument
	movs	r0, #0				@ left aligned
	str	r0, [sp, #12]			@ argument
	movs	r0, #12				@ x
	movs	r1, #200			@ y
	movs	r2, #240			@ width
	movs	r3, #16				@ height
	bl	draw_wrapped_text_in_box	@ draw (clips to the region)
99:	add	sp, #56				@ drop the frame
	pop	{r4, r5, r6, r7, r8, pc}	@ done

@ qual_append - r0 = write position, r1 = text: copies it with its NUL. Output: r0 = the NUL. Leaf;
@ changes r1, r2.
	.thumb_func
	.type	qual_append, %function
qual_append:
1:	ldrb	r2, [r1], #1			@ character
	strb	r2, [r0]			@ copy
	cbz	r2, 9f				@ end
	adds	r0, #1				@ next
	b	1b				@ more
9:	bx	lr				@ done

	.ltorg

@ ============================================================================
@ Tools menu (category "SW trigger" and its setup panel, src/tools.s)
@ ============================================================================

@ ----------------------------------------------------------------------------
@ qual_rows - tools_rows for CAT_TRIG: r0 = rows, r1 = entries of the type chosen. Leaf; changes r0, r1.
@ ----------------------------------------------------------------------------
	.global	qual_rows
	.thumb_func
	.type	qual_rows, %function
qual_rows:
	ldr	r0, =V4 + V5_PTR		@ the block
	ldr	r0, [r0]			@ read it
	cbz	r0, 1f				@ none: as pulse width
	ldrb	r0, [r0, #Q_TYPE]		@ type
1:	ldr	r1, =qual_rowsets		@ {rows, entries} per type
	add	r1, r1, r0, lsl #3		@ its pair
	ldr	r0, [r1, #0]			@ rows
	ldr	r1, [r1, #4]			@ entries
	bx	lr				@ done

@ qual_choose - r0 = type QT_*: switches the software trigger. Output: r0 = 1 (repaint).
	.thumb_func
	.type	qual_choose, %function
qual_choose:
	push	{r4, lr}
	mov	r4, r0				@ r4 = type
	bl	qual_disarm			@ no shot left pending
	ldr	r0, =V4 + V5_PTR		@ the block
	ldr	r0, [r0]			@ read it
	cbz	r0, 9f				@ none
	strb	r4, [r0, #Q_TYPE]		@ the type
	movs	r1, #0				@ no verdict yet
	strb	r1, [r0, #Q_VERDICT]		@ cleared
9:	movs	r0, #1				@ repaint
	pop	{r4, pc}			@ done

	.macro	SWTYPE name, value
	.thumb_func
	.type	qual_a_\name, %function
qual_a_\name:
	movs	r0, #\value			@ the type
	b	qual_choose			@ switch to it
	.thumb_func
	.type	qual_m_\name, %function
qual_m_\name:
	ldr	r0, =V4 + V5_PTR		@ the block
	ldr	r0, [r0]			@ read it
	cbz	r0, 1f				@ none
	ldrb	r0, [r0, #Q_TYPE]		@ type on
1:	subs	r0, #\value			@ zero when it is this one
	clz	r0, r0				@ 32 when zero
	lsrs	r0, r0, #5			@ 1 / 0
	bx	lr				@ done
	.endm

	SWTYPE	off, 0
	SWTYPE	runt, QT_RUNT
	SWTYPE	pulse, QT_PULSE
	SWTYPE	rise, QT_RISE
	SWTYPE	video, QT_VIDEO

@ qual_a_setup - "Trigger setup": opens the setup panel of the type that is on. Output: r0 = 1 (repaint).
	.thumb_func
	.type	qual_a_setup, %function
qual_a_setup:
	ldr	r0, =V4 + V5_PTR		@ the block
	ldr	r0, [r0]			@ read it
	cbz	r0, 9f				@ none
	ldrb	r0, [r0, #Q_TYPE]		@ type
	cbz	r0, 9f				@ off: nothing to set
	ldr	r1, =V4				@ variables
	movs	r0, #CAT_TRIG			@ the setup panel
	strb	r0, [r1, #V5_MENU_CAT]		@ shown
	ldr	r1, =SET_CURSOR			@ cursor
	movs	r0, #0				@ first row
	strb	r0, [r1]			@ store
9:	movs	r0, #1				@ repaint
	bx	lr				@ done

	.ltorg

@ ----------------------------------------------------------------------------
@ qual_step - r0 = +1 / -1, r1 = setting QF_*: steps it with wrap and marks TOOLS.BIN. A time longer than
@ the record of the present time base can hold is skipped (R20). Output: r0 = 1 (repaint). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	qual_step, %function
qual_step:
	push	{r4, r5, r6, r7, r8, lr}	@ six words
	mov	r4, r0				@ r4 = direction
	mov	r5, r1				@ r5 = setting
	ldr	r0, =V4 + V5_PTR		@ the block
	ldr	r6, [r0]			@ r6 = block
	cmp	r6, #0				@ none?
	beq	9f				@ nothing to keep it in
	ldr	r0, =qual_count			@ counts
	ldrb	r7, [r0, r5]			@ r7 = values
	mov	r8, r7				@ r8 = tries left
1:	add	r3, r6, r5			@ the byte
	ldrb	r0, [r3, #Q_CFG]		@ stored
	add	r0, r0, r4			@ step
	add	r0, r0, r7			@ not below zero
	udiv	r1, r0, r7			@ quotient
	mls	r0, r1, r7, r0			@ remainder
	strb	r0, [r3, #Q_CFG]		@ store
	cmp	r5, #QF_T1			@ a time?
	beq	2f				@ yes
	cmp	r5, #QF_T2			@ a time?
	bne	3f				@ no
2:	mov	r0, r5				@ the setting
	bl	qual_too_long			@ 1 = the record cannot hold it
	cbz	r0, 3f				@ it can
	subs.w	r8, r8, #1			@ try the next one
	bne	1b				@ at most once around
3:	movs	r0, #1				@ changed
	strb	r0, [r6, #T_DIRTY]		@ to be written
	add	r1, r6, r5			@ the setting's byte
	movs	r0, #0xFF			@ all of it
	strb	r0, [r1, #T_EDIT + 12]		@ marked for the merge
	movs	r0, #0				@ the old verdict is void
	strb	r0, [r6, #Q_VERDICT]		@ cleared
9:	movs	r0, #1				@ repaint
	pop	{r4, r5, r6, r7, r8, pc}	@ done

@ qual_too_long - r0 = QF_T1 / QF_T2: r0 = 1 when its time is longer than (N - 335) samples of the present
@ time base. Keeps r4..r11.
	.thumb_func
	.type	qual_too_long, %function
qual_too_long:
	push	{r4, lr}
	bl	qual_opt			@ the index
	bl	qual_time_ns			@ ns
	mov	r4, r0				@ r4 = time
	bl	qual_spacing			@ r0 = ns per sample, r1 = 1 or 2
	lsls	r1, r1, #10			@ samples of a record
	subw	r1, r1, #EDGE_SAMPLES		@ usable
	muls	r0, r1, r0			@ longest time
	cmp	r4, r0				@ longer?
	ite	hi				@ yes
	movhi	r0, #1				@ too long
	movls	r0, #0				@ fits
	pop	{r4, pc}			@ done

	.macro	SWSTEP name, field
	.thumb_func
	.type	qual_s_\name, %function
qual_s_\name:
	movs	r1, #\field			@ the setting
	b	qual_step			@ step it
	.endm

	SWSTEP	pol, QF_POL
	SWSTEP	cond, QF_COND
	SWSTEP	t1, QF_T1
	SWSTEP	t2, QF_T2
	SWSTEP	lvl2, QF_LVL2
	SWSTEP	std, QF_STD
	SWSTEP	vmode, QF_VMODE
	SWSTEP	line, QF_LINE

@ qual_v_* - value texts of the setup rows (display task): r0 = text.
	.macro	SWWORD name, field, table
	.thumb_func
	.type	qual_v_\name, %function
qual_v_\name:
	push	{r4, lr}
	movs	r0, #\field			@ the setting
	bl	qual_opt			@ its value
	ldr	r1, =\table			@ texts
	ldr.w	r0, [r1, r0, lsl #2]		@ of the value
	pop	{r4, pc}
	.endm

	SWWORD	pol, QF_POL, qual_w_pol
	SWWORD	cond, QF_COND, qual_w_cond
	SWWORD	std, QF_STD, qual_w_std
	SWWORD	vmode, QF_VMODE, qual_w_vmode

@ qual_v_t1 / t2 - the time, followed by " out" when the present time base cannot hold it.
	.thumb_func
	.type	qual_v_t1, %function
qual_v_t1:
	movs	r0, #QF_T1			@ time 1
	b	1f
	.thumb_func
	.type	qual_v_t2, %function
qual_v_t2:
	movs	r0, #QF_T2			@ time 2
1:	push	{r4, r5, r6, lr}
	mov	r4, r0				@ r4 = setting
	bl	qual_opt			@ index
	ldr	r1, =qual_time_texts		@ texts
	ldr.w	r5, [r1, r0, lsl #2]		@ r5 = text
	mov	r0, r4				@ setting
	bl	qual_too_long			@ fits?
	cbz	r0, 2f				@ yes
	ldr	r0, =V4 + V5_PTR		@ the block
	ldr	r6, [r0]			@ r6 = block
	cbz	r6, 2f				@ none
	add	r0, r6, #T_TEXT			@ text buffer
	mov	r1, r5				@ the time
	bl	qual_append			@ copy
	ldr	r1, =qual_t_out			@ " out"
	bl	qual_append			@ append
	add	r0, r6, #T_TEXT			@ the text
	pop	{r4, r5, r6, pc}
2:	mov	r0, r5				@ the time
	pop	{r4, r5, r6, pc}

@ qual_v_lvl2 / qual_v_line - numbers in the text buffer: level 2 in scope level units, the line number.
	.thumb_func
	.type	qual_v_lvl2, %function
qual_v_lvl2:
	push	{r4, lr}
	movs	r0, #QF_LVL2			@ level 2
	bl	qual_opt			@ 0..40
	add	r0, r0, r0, lsl #2		@ times 5
	subs	r0, #100			@ -100..100
	bl	qual_number			@ as text
	pop	{r4, pc}
	.thumb_func
	.type	qual_v_line, %function
qual_v_line:
	push	{r4, lr}
	movs	r0, #QF_LINE			@ line
	bl	qual_opt			@ 0..11
	adds	r0, #1				@ 1..12
	bl	qual_number			@ as text
	pop	{r4, pc}

@ qual_number - r0 = -999..999: r0 = its text in the tools block. Leaf; changes r0..r3, r12.
	.thumb_func
	.type	qual_number, %function
qual_number:
	ldr	r1, =V4 + V5_PTR		@ the block
	ldr	r1, [r1]			@ read it
	cbnz	r1, 1f				@ there
	ldr	r0, =qual_t_none		@ empty text
	bx	lr				@ done
1:	add	r1, r1, #T_TEXT			@ r1 = buffer
	mov	r12, r1				@ its start
	cmp	r0, #0				@ negative?
	bge	2f				@ no
	movs	r2, #'-'			@ sign
	strb	r2, [r1], #1			@ store
	rsbs	r0, r0, #0			@ magnitude
2:	movs	r2, #100			@ hundreds
	cmp	r0, r2				@ three digits?
	blo	3f				@ no
	udiv	r3, r0, r2			@ hundreds digit
	mls	r0, r3, r2, r0			@ rest
	adds	r3, #'0'			@ character
	strb	r3, [r1], #1			@ store
	movs	r2, #10				@ tens follow
	b	4f				@ even when zero
3:	movs	r2, #10				@ tens
	cmp	r0, r2				@ two digits?
	blo	5f				@ no
4:	udiv	r3, r0, r2			@ tens digit
	mls	r0, r3, r2, r0			@ rest
	adds	r3, #'0'			@ character
	strb	r3, [r1], #1			@ store
5:	adds	r0, #'0'			@ units
	strb	r0, [r1], #1			@ store
	movs	r0, #0				@ NUL
	strb	r0, [r1]			@ terminate
	mov	r0, r12				@ the text
	bx	lr				@ done

	.ltorg

@ ============================================================================
@ tables
@ ============================================================================
	.p2align 2
	.global	qual_e_types
qual_e_types:	@ {label, apply, mark, value}: the category "SW trigger"
	.word	qual_n_off, qual_a_off, qual_m_off, 0
	.word	qual_n_runt, qual_a_runt, qual_m_runt, 0
	.word	qual_n_pulse, qual_a_pulse, qual_m_pulse, 0
	.word	qual_n_rise, qual_a_rise, qual_m_rise, 0
	.word	qual_n_video, qual_a_video, qual_m_video, 0
	.word	qual_n_setup, qual_a_setup, 0, 0
qual_e_runt:
	.word	qual_n_pol, qual_s_pol, 0, qual_v_pol
	.word	qual_n_width, qual_s_cond, 0, qual_v_cond
	.word	qual_n_t1, qual_s_t1, 0, qual_v_t1
	.word	qual_n_t2, qual_s_t2, 0, qual_v_t2
	.word	qual_n_lvl2, qual_s_lvl2, 0, qual_v_lvl2
qual_e_pulse:
	.word	qual_n_pol, qual_s_pol, 0, qual_v_pol
	.word	qual_n_width, qual_s_cond, 0, qual_v_cond
	.word	qual_n_t1, qual_s_t1, 0, qual_v_t1
	.word	qual_n_t2, qual_s_t2, 0, qual_v_t2
qual_e_rise:
	.word	qual_n_slope, qual_s_pol, 0, qual_v_pol
	.word	qual_n_time, qual_s_cond, 0, qual_v_cond
	.word	qual_n_t1, qual_s_t1, 0, qual_v_t1
	.word	qual_n_t2, qual_s_t2, 0, qual_v_t2
	.word	qual_n_lvl2, qual_s_lvl2, 0, qual_v_lvl2
qual_e_video:
	.word	qual_n_std, qual_s_std, 0, qual_v_std
	.word	qual_n_on, qual_s_vmode, 0, qual_v_vmode
	.word	qual_n_line, qual_s_line, 0, qual_v_line
qual_rowsets:	@ {rows, entries} per type; type 0 has no panel and reads as pulse width
	.word	4, qual_e_pulse
	.word	5, qual_e_runt
	.word	4, qual_e_pulse
	.word	5, qual_e_rise
	.word	3, qual_e_video
qual_times:	@ the 1-2-5 list, 10 ns .. 1 s
	.word	10, 20, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000, 50000, 100000
	.word	200000, 500000, 1000000, 2000000, 5000000, 10000000, 20000000, 50000000
	.word	100000000, 200000000, 500000000, 1000000000
qual_time_texts:
	.word	qt_10n, qt_20n, qt_50n, qt_100n, qt_200n, qt_500n, qt_1u, qt_2u, qt_5u, qt_10u, qt_20u
	.word	qt_50u, qt_100u, qt_200u, qt_500u, qt_1m, qt_2m, qt_5m, qt_10m, qt_20m, qt_50m
	.word	qt_100m, qt_200m, qt_500m, qt_1s
qual_tags:	.word	qual_t_none, qual_g_runt, qual_g_pulse, qual_g_rise, qual_g_video
qual_w_pol:	.word	qual_w_pos, qual_w_neg
qual_w_cond:	.word	qual_w_any, qual_w_less, qual_w_more, qual_w_in, qual_w_out
qual_w_std:	.word	qual_w_palt, qual_w_ntsc
qual_w_vmode:	.word	qual_w_anyline, qual_w_vsync, qual_w_f1, qual_w_f2, qual_w_linen
	.global	qual_count
qual_count:	.byte	2, 5, 25, 25, 41, 2, 5, 12	@ values of each setting QF_*
qual_default:	.byte	0, 0, 6, 9, 25, 0, 0, 0		@ positive, any, 1 us, 10 us, +25, PAL, any line, 1
qual_n_off:	.asciz	"Off"
qual_n_runt:	.asciz	"Runt"
qual_n_pulse:	.asciz	"Pulse width"
qual_n_rise:	.asciz	"Rise time"
qual_n_video:	.asciz	"Video"
qual_n_setup:	.asciz	"Trigger setup"
qual_n_pol:	.asciz	"Polarity"
qual_n_slope:	.asciz	"Slope"
qual_n_width:	.asciz	"Width"
qual_n_time:	.asciz	"Time"
qual_n_t1:	.asciz	"Time 1"
qual_n_t2:	.asciz	"Time 2"
qual_n_lvl2:	.asciz	"Level 2"
qual_n_std:	.asciz	"System"
qual_n_on:	.asciz	"On"
qual_n_line:	.asciz	"Line"
qual_w_pos:	.asciz	"pos"
qual_w_neg:	.asciz	"neg"
qual_w_any:	.asciz	"any"
qual_w_less:	.asciz	"less"
qual_w_more:	.asciz	"more"
qual_w_in:	.asciz	"inside"
qual_w_out:	.asciz	"outside"
qual_w_palt:	.asciz	"PAL"
qual_w_ntsc:	.asciz	"NTSC"
qual_w_anyline:	.asciz	"any line"
qual_w_vsync:	.asciz	"vsync"
qual_w_f1:	.asciz	"field 1"
qual_w_f2:	.asciz	"field 2"
qual_w_linen:	.asciz	"line n"
qual_g_runt:	.asciz	"SW runt"
qual_g_pulse:	.asciz	"SW pulse"
qual_g_rise:	.asciz	"SW rise"
qual_g_video:	.asciz	"SW video"
qual_t_wait:	.asciz	" wait"
qual_t_unq:	.asciz	" unqualified"
qual_t_xy:	.asciz	": off in X-Y"
qual_t_roll:	.asciz	": off in roll"
qual_t_slow:	.asciz	": off, use 800ns/pt"
qual_t_out:	.asciz	" out"
qual_t_none:	.asciz	""
qt_10n:		.asciz	"10ns"
qt_20n:		.asciz	"20ns"
qt_50n:		.asciz	"50ns"
qt_100n:	.asciz	"100ns"
qt_200n:	.asciz	"200ns"
qt_500n:	.asciz	"500ns"
qt_1u:		.asciz	"1us"
qt_2u:		.asciz	"2us"
qt_5u:		.asciz	"5us"
qt_10u:		.asciz	"10us"
qt_20u:		.asciz	"20us"
qt_50u:		.asciz	"50us"
qt_100u:	.asciz	"100us"
qt_200u:	.asciz	"200us"
qt_500u:	.asciz	"500us"
qt_1m:		.asciz	"1ms"
qt_2m:		.asciz	"2ms"
qt_5m:		.asciz	"5ms"
qt_10m:		.asciz	"10ms"
qt_20m:		.asciz	"20ms"
qt_50m:		.asciz	"50ms"
qt_100m:	.asciz	"100ms"
qt_200m:	.asciz	"200ms"
qt_500m:	.asciz	"500ms"
qt_1s:		.asciz	"1s"
	.p2align 2
