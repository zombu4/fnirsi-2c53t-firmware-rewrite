@ decode.s - serial bus decoders of the oscilloscope "Decode" menu (design r4.5 with the corrections
@ C33..C39): FrSky S.Port, M-Bus (EN 13757) and PROFIBUS (CH1, or CH1 minus CH2).
@ Part of the FNIRSI 2C53T firmware rewrite (hand-written Thumb-2 assembly).
@
@ One decoder is on at a time: the byte V3_SERVO holds 0 none, 1 servo PWM (src/servo.s), 2 S.Port,
@ 3 M-Bus, 4 PROFIBUS CH1, 5 PROFIBUS CH1-CH2.  Nothing is saved over power-off.
@
@ Owners (C34, C38): the osc task (decode_capture) reads the raw rings of a complete acquisition and
@ stores binary telegrams; the display task (decode_line) formats them.  The block comes from the
@ allocator when the osc task first decodes, and only the osc task frees it, after the decoder was
@ switched off and while the display task is not reading (V4_DC_BUSY).  A result is written into the
@ result area that is not published, then V4_DC_SEQ is counted up (bit 0 = published area).
@
@ Input: the 1024 ring bytes of a channel, or 2048 interleaved bytes (time base index 0..3 with one
@ channel, offsets 0x20000448 / 449, as fn_080242ec builds them).  CH1-CH2: each channel with its
@ offset removed and scaled to volts (units of 100 uV) before the difference.  Levels: threshold
@ (min + max) / 2, high above it by (max - min) / 16, low below it by the same, at least 12 counts of
@ swing.  The levels go into a bitmap (1 = mark): S.Port inverted, M-Bus inverted when the longest
@ run is low (the idle level), PROFIBUS as sampled.
@
@ Bit rate: S.Port 57600; M-Bus 300..9600 and PROFIBUS 9.6 k..12 M: every rate with at least 4
@ samples per bit is decoded and scored (framing errors, parity errors, low runs that are not a
@ whole number of bits, no single-bit run); the lowest score is shown, with "rate?" when two rates
@ have it.  UART: 8N1 (S.Port) or 8E1; the first character, and the first after a framing error,
@ needs an idle of one character before its start bit.
@
@ The sample spacing per time base index (.Ldc_spacing) is the firmware's own time mapping; the
@ FPGA's sample rate is not in the MCU code.

	.syntax unified
	.arch armv7e-m
	.fpu fpv4-sp-d16
	.thumb

	.include "src/parts/reserved_ram.inc"

	.equ	RAM_BASE,	0x200000F8
	.equ	UI_PAGE,	0x20001060
	.equ	FONT_SMALL,	0x200010E4

	.equ	DB_BITS,	0x000		@ 2048 bits, bit i = sample i
	.equ	DB_CHARS,	0x100		@ 64 x {u8 value, u8 flags, u16 sample of the start bit}
	.equ	DB_R0,		0x200		@ result area 0
	.equ	RSZ,		156		@ bytes of a result
	.equ	DB_DISP,	0x200 + 2 * RSZ	@ the display task's copy
	.equ	DB_SRC,		0x200 + 3 * RSZ	@ the sample source (below)
	.equ	DB_SIZE,	1024
	.equ	MAXCHARS,	64

	.equ	S_TYPE,		0		@ 0 one ring, 1 interleaved, 2 CH1 - CH2
	.equ	S_P1,		4
	.equ	S_P2,		8
	.equ	S_O1,		12		@ subtracted from P1 (interleaved: even samples)
	.equ	S_O2,		16		@ subtracted from P2 (interleaved: odd samples)
	.equ	S_K1,		20		@ CH1-CH2: 100 uV per count
	.equ	S_K2,		24

	.equ	R_EPOCH,	0		@ V4_DC_EPOCH of the decode
	.equ	R_STATUS,	1		@ ST_*
	.equ	R_RATE,		2		@ index into the rate table
	.equ	R_HFLAGS,	3		@ H_*
	.equ	R_KEY,		4		@ word: decode_key
	.equ	R_NREC,		8		@ records stored, 0..9
	.equ	R_NALL,		9		@ telegrams found, up to 255
	.equ	R_TB,		10		@ ST_SLOW: slowest usable time base index
	.equ	R_REC,		12		@ 9 records of 16 bytes
	.equ	MAXREC,		9		@ and rows under the header line

	.equ	ST_OK,		0
	.equ	ST_SIGNAL,	1		@ swing below 12 counts
	.equ	ST_SLOW,	2		@ under 4 samples per bit
	.equ	ST_DATA,	3		@ no character at any rate
	.equ	ST_CHANNEL,	4		@ a channel needed is off

	.equ	H_TIE,		1		@ two rates score alike
	.equ	H_HEAD,		2		@ the capture starts inside a transmission
	.equ	H_TAIL,		4		@ a character is cut by the capture end

	.equ	T_KIND,		0		@ record: 1 S.Port; 2 ACK, 3 short, 4 control / long
	.equ	T_FLAGS,	1		@ (M-Bus); 5 SD1, 6 SD2, 7 SD3, 8 SD4, 9 SC; 10 unknown
	.equ	T_LEN,		2		@ S.Port: reply bytes 0..8; else body length
	.equ	T_N,		3		@ bytes stored in T_D
	.equ	T_D,		4		@ 12 bytes

	.equ	F_CHK,		1		@ CRC / checksum / FCS wrong
	.equ	F_PAR,		2		@ parity error (also a character flag)
	.equ	F_FRM,		4		@ framing error (also a character flag)
	.equ	F_CUT,		8		@ cut by an idle or the capture end
	.equ	F_BAD,		16		@ start, length or end byte wrong
	.equ	CF_GAP,		0x80		@ character: an idle of one character or more precedes it

	.equ	BUF_LEN,	48		@ one text line with its NUL

@ bit \idx of the bitmap at r4 into \dst (\tmp is changed; \dst may be \idx)
.macro	BIT dst, idx, tmp
	lsr.w	\tmp, \idx, #5
	ldr.w	\tmp, [r4, \tmp, lsl #2]
	and.w	\dst, \idx, #31
	lsr.w	\dst, \tmp, \dst
	and.w	\dst, \dst, #1
.endm

	.section .text.decode,"ax",%progbits
	.p2align 2

@ ============================================================================
@ entries from other code
@ ============================================================================

@ ----------------------------------------------------------------------------
@ decode_page_scope - the osc task's page gate (fn_08020e98): frees the block of a decoder that was
@ switched off, then returns trend_page_scope's r0. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	decode_page_scope
	.thumb_func
	.type	decode_page_scope, %function
decode_page_scope:
	push	{r4, lr}
	bl	decode_gc
	pop	{r4, lr}
	b.w	trend_page_scope

@ ----------------------------------------------------------------------------
@ decode_gc - osc task: frees the block when no bus decoder is on and the display task is not
@ reading it. Changes r0..r3, r12 and the flags.
@ ----------------------------------------------------------------------------
	.global	decode_gc
	.thumb_func
	.type	decode_gc, %function
decode_gc:
	ldr.w	r1, =V4
	ldr.w	r0, [r1, #V4_DC_PTR]
	cmp	r0, #0
	beq	9f
	ldr.w	r2, =V3 + V3_SERVO
	ldrb	r2, [r2]
	cmp	r2, #2
	bhs	9f
	ldrb.w	r2, [r1, #V4_DC_BUSY]
	cmp	r2, #0
	bne	9f
	movs	r2, #0
	str.w	r2, [r1, #V4_DC_PTR]
	b.w	free_units_of_32_bytes
9:	bx	lr

@ ----------------------------------------------------------------------------
@ decode_single - osc task, Single trigger path (scope_acq_43.s): fn_080242ec, then the bus
@ decoder on the captured rings (trigger mode 2 allowed). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	decode_single
	.thumb_func
	.type	decode_single, %function
decode_single:
	push	{r4, lr}
	bl	fn_080242ec
	bl	decode_capture
	pop	{r4, pc}

@ ----------------------------------------------------------------------------
@ decode_select - key task: r0 = decoder 1..5. Switches it off when it is the one on, else on
@ (the other one off). Switching servo PWM on clears its result and widths. Every call voids the
@ stored bus result (V4_DC_EPOCH) and allows a new allocation. Changes r0..r2 and the flags.
@ ----------------------------------------------------------------------------
	.global	decode_select
	.thumb_func
	.type	decode_select, %function
decode_select:
	ldr.w	r2, =V3
	ldrb.w	r1, [r2, #V3_SERVO]
	cmp	r1, r0
	it	eq
	moveq	r0, #0
	cmp	r0, #1
	bne	1f
	movs	r1, #0
	strb.w	r1, [r2, #V3_S_OK]
	strh.w	r1, [r2, #V3_S_MIN]
	strh.w	r1, [r2, #V3_S_MAX]
1:	strb.w	r0, [r2, #V3_SERVO]
	ldr.w	r2, =V4
	ldrb.w	r1, [r2, #V4_DC_EPOCH]
	adds	r1, #1
	strb.w	r1, [r2, #V4_DC_EPOCH]
	movs	r1, #0
	strb.w	r1, [r2, #V4_DC_NOMEM]
	bx	lr

@ ----------------------------------------------------------------------------
@ decode_key - r0 = what a result belongs to: time base | (channel | mode << 4) << 8 |
@ (V/div CH1 | V/div CH2 << 4) << 16 | decoder << 24. Leaf; changes r1..r3.
@ ----------------------------------------------------------------------------
	.global	decode_key
	.thumb_func
	.type	decode_key, %function
decode_key:
	ldr.w	r1, =RAM_BASE
	ldrb.w	r0, [r1, #0x2d]			@ time base index
	ldrb	r2, [r1, #0x16]			@ channel
	ldrb	r3, [r1, #0x14]			@ mode
	orr	r2, r2, r3, lsl #4
	uxtb	r2, r2
	orr	r0, r0, r2, lsl #8
	ldrb	r2, [r1, #2]			@ V/div steps
	ldrb	r3, [r1, #3]
	orr	r2, r2, r3, lsl #4
	uxtb	r2, r2
	orr	r0, r0, r2, lsl #16
	ldr.w	r1, =V3 + V3_SERVO
	ldrb	r1, [r1]
	orr	r0, r0, r1, lsl #24
	bx	lr
	.ltorg

@ ============================================================================
@ osc task
@ ============================================================================

@ ----------------------------------------------------------------------------
@ decode_capture - osc task, on a complete acquisition (acq_decoders while running, decode_single
@ after a Single capture): decodes the rings with the decoder that is on and publishes the result.
@ Nothing without a bus decoder, on the trend page, with XY on or in roll (time base index 20 on).
@ Keeps r4..r11.
@ Locals: 0 usable rates (bit i = rate i), 4 best score, 8 best rate, 12 two alike, 16 sample
@ spacing in ns, 20 level while the bitmap is built, 24 sequence.
@ ----------------------------------------------------------------------------
	.global	decode_capture
	.thumb_func
	.type	decode_capture, %function
decode_capture:
	push	{r4, r5, r6, r7, r8, r9, r10, r11, lr}
	sub	sp, #28
	ldr.w	r5, =V4
	ldr.w	r0, =V3 + V3_SERVO
	ldrb	r6, [r0]			@ r6 = decoder
	subs	r0, r6, #2
	cmp	r0, #3
	bhi.w	.Ldc_out
	ldr.w	r0, =UI_PAGE
	ldrb	r0, [r0]
	cmp	r0, #8
	beq.w	.Ldc_out
	ldr.w	r1, =RAM_BASE
	ldrb.w	r0, [r1, #0x34]			@ XY
	cmp	r0, #0
	bne.w	.Ldc_out
	ldrb.w	r9, [r1, #0x2d]			@ r9 = time base index
	cmp.w	r9, #0x14
	bhs.w	.Ldc_out
	ldr.w	r4, [r5, #V4_DC_PTR]		@ r4 = block
	cmp	r4, #0
	bne	2f
	ldrb.w	r0, [r5, #V4_DC_NOMEM]
	cmp	r0, #0
	bne.w	.Ldc_out
	mov.w	r0, #DB_SIZE
	bl	alloc_units_of_32_bytes
	mov	r4, r0
	cmp	r0, #0
	bne	1f
	movs	r0, #1
	strb.w	r0, [r5, #V4_DC_NOMEM]
	b.w	.Ldc_out
1:	mov.w	r1, #DB_SIZE
	bl	.Ldc_zero
	str.w	r4, [r5, #V4_DC_PTR]
2:	ldrb.w	r0, [r5, #V4_DC_SEQ]
	str	r0, [sp, #24]
	adds	r0, #1
	and	r0, r0, #1
	movs	r1, #RSZ
	mul	r0, r1, r0
	add	r8, r4, r0
	add.w	r8, r8, #DB_R0			@ r8 = the area not published
	mov	r0, r8
	movs	r1, #RSZ
	bl	.Ldc_zero
	ldrb.w	r0, [r5, #V4_DC_EPOCH]
	strb.w	r0, [r8, #R_EPOCH]
	bl	decode_key
	str.w	r0, [r8, #R_KEY]

@ --- channels and source
	ldr.w	r1, =RAM_BASE
	ldrb	r0, [r1, #0x14]
	and	r10, r0, #3			@ r10 = channels on
	movs	r2, #0				@ r2 = channel of a one-channel decoder
	cmp	r6, #3
	bhi	3f
	ldrb	r2, [r1, #0x16]
	cmp	r2, #1
	bhi.w	.Ldc_nochannel
3:	cmp	r6, #5
	bne	4f
	cmp.w	r10, #3
	bne.w	.Ldc_nochannel
	b	5f
4:	lsr.w	r0, r10, r2
	tst	r0, #1
	beq.w	.Ldc_nochannel
5:	addw	r0, r4, #DB_SRC			@ r0 = source
	mov.w	r7, #1024			@ r7 = samples
	add.w	r11, r1, #0x5b0			@ ring 1
	add.w	r3, r11, r2, lsl #10
	str	r3, [r0, #S_P1]
	movs	r3, #0
	str	r3, [r0, #S_TYPE]
	str	r3, [r0, #S_O1]
	str	r3, [r0, #S_O2]
	adr.w	r3, .Ldc_spacing
	ldr.w	r3, [r3, r9, lsl #2]
	str	r3, [sp, #16]
	cmp.w	r9, #3
	bhi	7f
	cmp.w	r10, #3
	bne	6f
	movs	r3, #8				@ both channels: 8 ns
	str	r3, [sp, #16]
	b	7f
6:	movs	r3, #1				@ one channel: both rings interleaved
	str	r3, [r0, #S_TYPE]
	str.w	r11, [r0, #S_P1]
	add.w	r3, r11, #1024
	str	r3, [r0, #S_P2]
	cmp.w	r10, #1
	bne	61f
	ldrsb.w	r3, [r1, #0x350]		@ 0x20000448: odd samples
	str	r3, [r0, #S_O2]
	b	62f
61:	ldrsb.w	r3, [r1, #0x351]		@ 0x20000449: even samples
	str	r3, [r0, #S_O1]
62:	mov.w	r7, #2048
7:	cmp	r6, #5
	bne	8f
	movs	r3, #2
	str	r3, [r0, #S_TYPE]
	str.w	r11, [r0, #S_P1]
	add.w	r3, r11, #1024
	str	r3, [r0, #S_P2]
	ldrsb.w	r3, [r1, #4]			@ vertical offsets
	adds	r3, #128
	str	r3, [r0, #S_O1]
	ldrsb.w	r3, [r1, #5]
	adds	r3, #128
	str	r3, [r0, #S_O2]
	movs	r0, #0
	bl	.Ldc_scale
	addw	r1, r4, #DB_SRC
	str	r0, [r1, #S_K1]
	movs	r0, #1
	bl	.Ldc_scale
	addw	r1, r4, #DB_SRC
	str	r0, [r1, #S_K2]

@ --- range
8:	mvn	r10, #0x80000000		@ r10 = minimum
	mov.w	r11, #0x80000000		@ r11 = maximum
	mov.w	r9, #0
9:	mov	r0, r9
	bl	.Ldc_sample
	cmp	r0, r10
	it	lt
	movlt	r10, r0
	cmp	r0, r11
	it	gt
	movgt	r11, r0
	add.w	r9, r9, #1
	cmp	r9, r7
	blo	9b
	movs	r0, #12				@ smallest swing: 12 counts
	cmp	r6, #5
	bne	10f
	addw	r1, r4, #DB_SRC
	ldr	r2, [r1, #S_K1]
	ldr	r3, [r1, #S_K2]
	cmp	r2, r3
	it	lo
	movlo	r2, r3
	muls	r0, r2, r0
10:	sub.w	r1, r11, r10
	cmp	r1, r0
	bge	11f
	movs	r0, #ST_SIGNAL
	b.w	.Ldc_status

@ --- the bitmap
11:	asrs	r1, r1, #4			@ (max - min) / 16
	add.w	r0, r10, r11
	asrs	r0, r0, #1			@ threshold
	add.w	r10, r0, r1			@ r10 = upper level
	sub.w	r11, r0, r1			@ r11 = lower level
	str	r0, [sp, #20]
	mov	r0, r4
	mov.w	r1, #256
	bl	.Ldc_zero
	movs	r0, #0
	bl	.Ldc_sample
	ldr	r1, [sp, #20]
	cmp	r0, r1
	ite	gt
	movgt	r0, #1
	movle	r0, #0
	str	r0, [sp, #20]			@ level
	mov.w	r9, #0
12:	mov	r0, r9
	bl	.Ldc_sample
	ldr	r1, [sp, #20]
	cmp	r0, r10
	it	gt
	movgt	r1, #1
	cmp	r0, r11
	it	lt
	movlt	r1, #0
	str	r1, [sp, #20]
	cmp	r1, #0
	beq	13f
	lsr.w	r0, r9, #5
	ldr.w	r2, [r4, r0, lsl #2]
	and	r3, r9, #31
	lsl.w	r3, r1, r3
	orrs	r2, r3
	str.w	r2, [r4, r0, lsl #2]
13:	add.w	r9, r9, #1
	cmp	r9, r7
	blo	12b

@ --- polarity
	cmp	r6, #2
	beq	15f				@ S.Port: inverted
	cmp	r6, #3
	bne	16f
	bl	.Ldc_longest
	cmp	r1, r0				@ low runs longer: idle is low
	bls	16f
15:	movs	r0, #0
14:	ldr.w	r1, [r4, r0, lsl #2]
	mvns	r1, r1
	str.w	r1, [r4, r0, lsl #2]
	adds	r0, #1
	cmp	r0, #64
	blo	14b

@ --- candidate rates
16:	subs	r0, r6, #2
	adr.w	r1, .Ldc_masks
	ldrh.w	r10, [r1, r0, lsl #1]		@ r10 = rates of the protocol
	movs	r3, #0				@ r3 = usable ones
	movs	r2, #0				@ rate
17:	lsr.w	r0, r10, r2
	tst	r0, #1
	beq	18f
	mov	r0, r2
	ldr	r1, [sp, #16]
	bl	.Ldc_spb
	cmp.w	r0, #1024			@ 4 samples per bit
	blo	18f
	movs	r0, #1
	lsls	r0, r2
	orrs	r3, r0
18:	adds	r2, #1
	cmp	r2, #16
	blo	17b
	str	r3, [sp, #0]
	bl	.Ldc_runs			@ r0 = low runs under 4 samples, r1 = the others
	movs	r2, #0				@ r2 = 1 when the short ones prevail
	cmp	r0, #4
	blo	19f
	cmp	r0, r1
	it	hi
	movhi	r2, #1
19:	ldr	r0, [sp, #0]
	cmp	r0, #0
	bne	20f
	rbit	r0, r10				@ no usable rate: the time base of the slowest
	clz	r0, r0
	bl	.Ldc_slowest
	b	21f
20:	cmp	r2, #0
	beq	22f
	clz	r0, r10				@ mostly short runs: the time base of the fastest
	rsb.w	r0, r0, #31
	bl	.Ldc_slowest
	ldr.w	r1, =RAM_BASE
	ldrb.w	r1, [r1, #0x2d]
	cmp	r1, r0
	bls	22f
21:	strb.w	r0, [r8, #R_TB]
	movs	r0, #ST_SLOW
	b.w	.Ldc_status

@ --- score every usable rate
22:	mvn	r0, #0x80000000
	str	r0, [sp, #4]
	movs	r0, #0
	str	r0, [sp, #8]
	str	r0, [sp, #12]
	mov.w	r9, #0				@ rate
23:	ldr	r0, [sp, #0]
	lsr.w	r0, r0, r9
	tst	r0, #1
	beq	25f
	mov	r0, r9
	ldr	r1, [sp, #16]
	bl	.Ldc_spb
	mov	r11, r0				@ r11 = samples per bit x 256
	subs	r1, r6, #2
	it	ne
	movne	r1, #1				@ S.Port has no parity
	bl	.Ldc_uart
	cmp	r0, #0
	beq	25f
	mov	r10, r1				@ framing and parity score
	mov	r0, r11
	bl	.Ldc_score
	add	r10, r10, r0
	ldr	r0, [sp, #4]
	cmp	r10, r0
	bgt	25f
	bne	24f
	movs	r0, #1
	str	r0, [sp, #12]
	b	25f
24:	str.w	r10, [sp, #4]
	str.w	r9, [sp, #8]
	movs	r0, #0
	str	r0, [sp, #12]
25:	add.w	r9, r9, #1
	cmp.w	r9, #16
	blo	23b
	ldr	r0, [sp, #4]
	mvn	r1, #0x80000000			@ still the start value: no character anywhere
	cmp	r0, r1
	bne	26f
	movs	r0, #ST_DATA
	b.w	.Ldc_status

@ --- the best rate again, then the telegrams
26:	ldr	r0, [sp, #8]
	strb.w	r0, [r8, #R_RATE]
	ldr	r1, [sp, #16]
	bl	.Ldc_spb
	subs	r1, r6, #2
	it	ne
	movne	r1, #1
	bl	.Ldc_uart
	mov	r10, r0				@ r10 = characters
	ldr	r0, [sp, #12]			@ H_TIE
	tst	r2, #1
	it	ne
	orrne	r0, r0, #H_HEAD
	tst	r2, #2
	it	ne
	orrne	r0, r0, #H_TAIL
	strb.w	r0, [r8, #R_HFLAGS]
	cmp	r6, #2
	bne	27f
	and	r0, r2, #4			@ idle at the end
	bl	.Ldc_sport
	b	.Ldc_publish
27:	bl	.Ldc_frames
	b	.Ldc_publish

.Ldc_nochannel:
	movs	r0, #ST_CHANNEL
.Ldc_status:
	strb.w	r0, [r8, #R_STATUS]
.Ldc_publish:
	ldr	r0, [sp, #24]
	adds	r0, #1
	dmb
	strb.w	r0, [r5, #V4_DC_SEQ]
.Ldc_out:
	add	sp, #28
	pop	{r4, r5, r6, r7, r8, r9, r10, r11, pc}
	.size	decode_capture, . - decode_capture
	.ltorg

	.p2align 2
.Ldc_spacing:					@ ns per sample, time base index 0..19 (one channel at 0..3)
	.word	4, 4, 4, 4, 8, 20, 40, 80, 200, 400
	.word	800, 2000, 4000, 8000, 20000, 40000, 80000, 200000, 400000, 800000
.Ldc_bit:					@ bit time x 16 in ns, rates 0..15
	.word	53333333, 26666667, 13333333, 6666667, 3333333, 1666667, 833333, 352035
	.word	277778, 170667, 85333, 32000, 10667, 5333, 2667, 1333
.Ldc_masks:					@ rates of decoder 2..5
	.short	0x0100, 0x003F, 0xFEE0, 0xFEE0

@ ----------------------------------------------------------------------------
@ .Ldc_zero - r0 = word-aligned address, r1 = bytes (a multiple of 4, not 0). Changes r1, r2.
@ ----------------------------------------------------------------------------
	.thumb_func
.Ldc_zero:
	movs	r2, #0
1:	subs	r1, #4
	str	r2, [r0, r1]
	bne	1b
	bx	lr

@ ----------------------------------------------------------------------------
@ .Ldc_scale - r0 = channel: r0 = 100 uV per count = (4, 8, 20)[step mod 3] x
@ 10^(step / 3 + probe). Changes r1..r3.
@ ----------------------------------------------------------------------------
	.thumb_func
.Ldc_scale:
	ldr.w	r1, =RAM_BASE
	add	r1, r1, r0
	ldrb	r2, [r1, #2]			@ V/div step
	ldrb	r1, [r1, #6]			@ probe
	movs	r3, #3
	udiv	r3, r2, r3
	add	r1, r1, r3			@ r1 = powers of ten
	add	r3, r3, r3, lsl #1
	subs	r2, r2, r3			@ step mod 3
	movs	r0, #4
	cmp	r2, #1
	it	eq
	moveq	r0, #8
	it	hi
	movhi	r0, #20
	movs	r2, #10
1:	cmp	r1, #0
	beq	2f
	muls	r0, r2, r0
	subs	r1, #1
	b	1b
2:	bx	lr
	.ltorg

@ ----------------------------------------------------------------------------
@ .Ldc_sample - r0 = sample index, r4 = block: r0 = the sample of the source. Changes r1..r3.
@ ----------------------------------------------------------------------------
	.thumb_func
.Ldc_sample:
	addw	r1, r4, #DB_SRC
	ldr	r2, [r1, #S_TYPE]
	cmp	r2, #1
	beq	1f
	bhi	3f
	ldr	r2, [r1, #S_P1]
	ldrb	r0, [r2, r0]
	bx	lr
1:	lsrs	r2, r0, #1
	tst	r0, #1
	bne	2f
	ldr	r3, [r1, #S_P1]
	ldrb	r0, [r3, r2]
	ldr	r3, [r1, #S_O1]
	subs	r0, r0, r3
	bx	lr
2:	ldr	r3, [r1, #S_P2]
	ldrb	r0, [r3, r2]
	ldr	r3, [r1, #S_O2]
	subs	r0, r0, r3
	bx	lr
3:	ldr	r2, [r1, #S_P1]
	ldrb	r2, [r2, r0]
	ldr	r3, [r1, #S_O1]
	subs	r2, r2, r3
	ldr	r3, [r1, #S_K1]
	muls	r2, r3, r2			@ CH1 in 100 uV
	ldr	r3, [r1, #S_P2]
	ldrb	r0, [r3, r0]
	ldr	r3, [r1, #S_O2]
	subs	r0, r0, r3
	ldr	r3, [r1, #S_K2]
	muls	r0, r3, r0
	subs	r0, r2, r0
	bx	lr

@ ----------------------------------------------------------------------------
@ .Ldc_spb - r0 = rate 0..15, r1 = sample spacing in ns: r0 = samples per bit x 256. Changes r12.
@ ----------------------------------------------------------------------------
	.thumb_func
.Ldc_spb:
	adr.w	r12, .Ldc_bit
	ldr.w	r0, [r12, r0, lsl #2]
	lsls	r0, r0, #4
	udiv	r0, r0, r1
	bx	lr

@ ----------------------------------------------------------------------------
@ .Ldc_slowest - r0 = rate: r0 = the largest time base index with at least 4 samples per bit.
@ Changes r1, r2, r12.
@ ----------------------------------------------------------------------------
	.thumb_func
.Ldc_slowest:
	push	{r4, lr}
	mov	r4, r0
	movs	r2, #19
1:	adr.w	r1, .Ldc_spacing
	ldr.w	r1, [r1, r2, lsl #2]
	mov	r0, r4
	bl	.Ldc_spb
	cmp.w	r0, #1024
	bhs	2f
	subs	r2, #1
	bne	1b
2:	mov	r0, r2
	pop	{r4, pc}

@ ----------------------------------------------------------------------------
@ .Ldc_longest - r4 = block, r7 = samples: r0 = longest run of 1 bits, r1 = of 0 bits.
@ Changes r2, r3.
@ ----------------------------------------------------------------------------
	.thumb_func
.Ldc_longest:
	push	{r5, r6, r8, lr}
	movs	r0, #0
	movs	r1, #0
	movs	r5, #0				@ index
	movs	r6, #0				@ run length
	mov.w	r8, #2				@ run level: none
1:	BIT	r2, r5, r3
	cmp	r2, r8
	beq	2f
	mov	r8, r2
	movs	r6, #0
2:	adds	r6, #1
	cmp	r2, #0
	beq	3f
	cmp	r6, r0
	it	hi
	movhi	r0, r6
	b	4f
3:	cmp	r6, r1
	it	hi
	movhi	r1, r6
4:	adds	r5, #1
	cmp	r5, r7
	blo	1b
	pop	{r5, r6, r8, pc}

@ ----------------------------------------------------------------------------
@ .Ldc_runs - r4 = block, r7 = samples: the runs of 0 bits that begin after sample 0 and end before
@ the capture end: r0 = those under 4 samples, r1 = the others. Changes r2, r3.
@ ----------------------------------------------------------------------------
	.thumb_func
.Ldc_runs:
	push	{r5, r6, lr}
	movs	r0, #0
	movs	r1, #0
	movs	r5, #0				@ index
	movs	r6, #0				@ run length
1:	BIT	r2, r5, r3
	cmp	r2, #0
	bne	2f
	adds	r6, #1
	b	4f
2:	cmp	r6, #0
	beq	4f
	cmp	r5, r6				@ began at sample 0
	beq	3f
	cmp	r6, #4
	ite	lo
	addlo	r0, #1
	addhs	r1, #1
3:	movs	r6, #0
4:	adds	r5, #1
	cmp	r5, r7
	blo	1b
	pop	{r5, r6, pc}

@ ----------------------------------------------------------------------------
@ .Ldc_score - r0 = samples per bit x 256 (spb), r4 = block, r7 = samples: r0 = 2 for every low run
@ (4 samples or more, inside the capture) that is not 1..11 bits within spb / 4 + 128, plus 6 when
@ no run is one bit. Changes r1..r3.
@ ----------------------------------------------------------------------------
	.thumb_func
.Ldc_score:
	push	{r5, r6, r8, r9, r10, lr}
	mov	r8, r0				@ r8 = samples per bit
	movs	r5, #0				@ index
	movs	r6, #0				@ run length
	mov.w	r9, #0				@ score
	mov.w	r10, #6				@ no single bit yet
1:	BIT	r2, r5, r3
	cmp	r2, #0
	bne	2f
	adds	r6, #1
	b	6f
2:	cmp	r6, #4
	blo	5f
	cmp	r5, r6
	beq	5f
	lsls	r0, r6, #8
	add.w	r1, r0, r8, lsr #1
	udiv	r1, r1, r8			@ bits
	cmp	r1, #0
	beq	4f
	cmp	r1, #11
	bhi	4f
	mls	r0, r8, r1, r0			@ length - bits x spb
	cmp	r0, #0
	it	lt
	rsblt	r0, r0, #0
	mov.w	r2, #128
	add.w	r2, r2, r8, lsr #2
	cmp	r0, r2
	bgt	4f
	cmp	r1, #1
	it	eq
	moveq.w	r10, #0
	b	5f
4:	add.w	r9, r9, #2
5:	movs	r6, #0
6:	adds	r5, #1
	cmp	r5, r7
	blo	1b
	add.w	r0, r9, r10
	pop	{r5, r6, r8, r9, r10, pc}

@ ----------------------------------------------------------------------------
@ .Ldc_uart - r0 = samples per bit x 256, r1 = 1 for even parity, r4 = block, r7 = samples: the
@ characters of the bitmap into DB_CHARS (64 at most). A character starts at a 0 bit after a 1 bit
@ whose bit-time centre is still 0; the first one, and the first after a framing error, needs 10 (11
@ with parity) bit times of 1 before it.
@ Output: r0 = characters, r1 = 8 per framing error + 4 per parity error, r2 = bit 0 something was
@ skipped at the start, bit 1 a character is cut by the end, bit 2 an idle of one character ends the
@ capture. Changes r3, r12; keeps r4..r11.
@ Locals: 0 idle needed, 4 score, 8 one character in samples x 256.
@ ----------------------------------------------------------------------------
	.thumb_func
.Ldc_uart:
	push	{r4, r5, r6, r8, r9, r10, r11, lr}
	sub	sp, #16
	mov	r8, r0				@ r8 = samples per bit
	mov	r9, r1				@ r9 = parity
	movs	r0, #1
	str	r0, [sp, #0]
	movs	r0, #0
	str	r0, [sp, #4]
	add.w	r0, r9, #10
	mul	r0, r8, r0
	str	r0, [sp, #8]
	movs	r5, #0				@ index
	movs	r6, #0				@ 1 bits before it
	mov.w	r10, #0				@ characters
	mov.w	r11, #0				@ flags
.Ldu_loop:
	cmp	r5, r7
	bhs.w	.Ldu_end
	BIT	r0, r5, r3
	cmp	r0, #0
	beq	1f
	adds	r6, #1
	b.w	.Ldu_step
1:	cmp	r6, #0
	bne	2f
	cmp	r5, #0				@ low from the first sample
	it	eq
	orreq	r11, r11, #1
	b.w	.Ldu_step
2:	lsls	r2, r5, #8
	add.w	r2, r2, r8, lsr #1		@ r2 = sample position x 256: centre of the start bit
	lsrs	r3, r2, #8
	cmp	r3, r7
	bhs.w	.Ldu_cut
	BIT	r0, r3, r1
	cmp	r0, #0
	bne.w	.Ldu_step			@ a glitch: the idle count stays
	ldr	r0, [sp, #0]
	cmp	r0, #0
	beq	3f
	ldr	r0, [sp, #8]
	cmp.w	r0, r6, lsl #8
	bls	3f
	cmp.w	r10, #0
	it	eq
	orreq	r11, r11, #1
	movs	r6, #0
	b.w	.Ldu_step
3:	movs	r0, #0				@ data
	movs	r1, #0				@ bit number
4:	add	r2, r2, r8
	lsrs	r3, r2, #8
	cmp	r3, r7
	bhs.w	.Ldu_cut
	BIT	r12, r3, lr
	lsl.w	r12, r12, r1
	orr	r0, r0, r12
	adds	r1, #1
	cmp	r1, #8
	blo	4b
	mov.w	lr, #0				@ lr = character flags
	cmp.w	r9, #0
	beq	5f
	add	r2, r2, r8
	lsrs	r3, r2, #8
	cmp	r3, r7
	bhs.w	.Ldu_cut
	BIT	r1, r3, r12
	eor	r3, r0, r0, lsr #4
	eor	r3, r3, r3, lsr #2
	eor	r3, r3, r3, lsr #1
	and	r3, r3, #1
	cmp	r1, r3
	beq	5f
	orr	lr, lr, #F_PAR
	ldr	r1, [sp, #4]
	adds	r1, #4
	str	r1, [sp, #4]
5:	add	r2, r2, r8
	lsrs	r3, r2, #8
	cmp	r3, r7
	bhs.w	.Ldu_cut
	BIT	r1, r3, r12
	cmp	r1, #0
	bne	6f
	orr	lr, lr, #F_FRM
	ldr	r1, [sp, #4]
	adds	r1, #8
	str	r1, [sp, #4]
6:	ldr	r1, [sp, #8]
	cmp.w	r1, r6, lsl #8
	it	ls
	orrls	lr, lr, #CF_GAP
	cmp.w	r10, #MAXCHARS
	bhs	7f
	add.w	r1, r4, r10, lsl #2
	strb.w	r0, [r1, #DB_CHARS]
	strb.w	lr, [r1, #DB_CHARS + 1]
	strh.w	r5, [r1, #DB_CHARS + 2]
	add.w	r10, r10, #1
7:	ubfx	r0, lr, #2, #1			@ idle needed after a framing error
	str	r0, [sp, #0]
	mov	r5, r3				@ on from the centre of the stop bit
	movs	r6, #0
	b.w	.Ldu_loop
.Ldu_step:
	adds	r5, #1
	b.w	.Ldu_loop
.Ldu_cut:
	orr	r11, r11, #2
.Ldu_end:
	mov	r0, r10
	ldr	r1, [sp, #4]
	mov	r2, r11
	ldr	r3, [sp, #8]
	cmp.w	r3, r6, lsl #8
	it	ls
	orrls	r2, r2, #4
	add	sp, #16
	pop	{r4, r5, r6, r8, r9, r10, r11, pc}
	.ltorg

@ ----------------------------------------------------------------------------
@ .Ldc_emit - r0 = record (16 bytes, word aligned), r8 = result: counted, and stored while fewer
@ than 9 are. Changes r1..r3.
@ ----------------------------------------------------------------------------
	.thumb_func
.Ldc_emit:
	ldrb.w	r1, [r8, #R_NALL]
	cmp	r1, #255
	it	ne
	addne	r1, #1
	strb.w	r1, [r8, #R_NALL]
	ldrb.w	r1, [r8, #R_NREC]
	cmp	r1, #MAXREC
	bhs	2f
	add.w	r2, r8, r1, lsl #4
	adds	r2, #R_REC
	adds	r1, #1
	strb.w	r1, [r8, #R_NREC]
	movs	r1, #0
1:	ldr	r3, [r0, r1]
	str	r3, [r2, r1]
	adds	r1, #4
	cmp	r1, #16
	blo	1b
2:	bx	lr

@ ----------------------------------------------------------------------------
@ .Ldc_sport - r0 non-zero: an idle of one character ends the capture; r10 = characters, r4 = block,
@ r8 = result. A record from each 0x7E: the physical ID, then up to 8 reply bytes with 0x7D xx
@ read as xx ^ 0x20 (no reply byte: a poll). CRC: prim..CRC summed with end-around carry is 0xFF.
@ Keeps r4..r11.
@ Locals: 0 the record, 16 idle at the end.
@ ----------------------------------------------------------------------------
	.thumb_func
.Ldc_sport:
	push	{r4, r5, r6, r7, r9, r10, r11, lr}
	sub	sp, #24
	str	r0, [sp, #16]
	movs	r5, #0				@ 0 no 0x7E yet, 1 ID next, 2 reply
	movs	r6, #0				@ 1 = 0x7D was the last byte
	mov.w	r9, #0				@ character
1:	cmp	r9, r10
	bhs.w	8f
	add.w	r0, r4, r9, lsl #2
	ldrb.w	r7, [r0, #DB_CHARS]		@ value
	ldrb.w	r11, [r0, #DB_CHARS + 1]	@ flags
	add.w	r9, r9, #1
	and	r11, r11, #F_PAR | F_FRM
	cmp	r7, #0x7E
	bne	3f
	cmp	r5, #0
	beq	2f
	mov	r0, sp
	bl	.Ldc_sp_close
2:	movs	r0, #0
	str	r0, [sp, #0]
	str	r0, [sp, #4]
	str	r0, [sp, #8]
	str	r0, [sp, #12]
	movs	r0, #1
	strb.w	r0, [sp, #T_KIND]
	strb.w	r11, [sp, #T_FLAGS]
	movs	r5, #1
	movs	r6, #0
	b	1b
3:	cmp	r5, #0
	bne	4f
	ldrb.w	r0, [r8, #R_HFLAGS]
	orr	r0, r0, #H_HEAD
	strb.w	r0, [r8, #R_HFLAGS]
	b	1b
4:	ldrb.w	r1, [sp, #T_LEN]
	cmp	r1, #8
	beq	1b
	ldrb.w	r0, [sp, #T_FLAGS]
	orr	r0, r0, r11
	strb.w	r0, [sp, #T_FLAGS]
	cmp	r5, #1
	bne	5f
	strb.w	r7, [sp, #T_D]
	movs	r0, #1
	strb.w	r0, [sp, #T_N]
	movs	r5, #2
	b	1b
5:	cmp	r7, #0x7D
	bne	6f
	movs	r6, #1
	b	1b
6:	cmp	r6, #0
	it	ne
	eorne	r7, r7, #0x20
	movs	r6, #0
	add.w	r0, sp, #T_D + 1
	strb	r7, [r0, r1]
	adds	r1, #1
	strb.w	r1, [sp, #T_LEN]
	adds	r1, #1
	strb.w	r1, [sp, #T_N]
	b	1b
8:	cmp	r5, #0
	beq	9f
	ldrb.w	r0, [sp, #T_LEN]
	ldr	r1, [sp, #16]
	orrs	r0, r1
	bne	81f
	ldrb.w	r0, [sp, #T_FLAGS]		@ a poll right at the end: its reply is not seen
	orr	r0, r0, #F_CUT
	strb.w	r0, [sp, #T_FLAGS]
81:	mov	r0, sp
	bl	.Ldc_sp_close
9:	add	sp, #24
	pop	{r4, r5, r6, r7, r9, r10, r11, pc}

@ ----------------------------------------------------------------------------
@ .Ldc_sp_close - r0 = S.Port record: CRC of a full reply, "cut" for a partial one or a missing
@ ID, then .Ldc_emit. Changes r1..r3, r12.
@ ----------------------------------------------------------------------------
	.thumb_func
.Ldc_sp_close:
	ldrb	r1, [r0, #T_LEN]
	ldrb	r2, [r0, #T_FLAGS]
	cmp	r1, #8
	bne	3f
	movs	r1, #0				@ sum
	movs	r3, #T_D + 1
1:	ldrb.w	r12, [r0, r3]
	add	r1, r1, r12
	add.w	r1, r1, r1, lsr #8
	uxtb	r1, r1
	adds	r3, #1
	cmp	r3, #T_D + 9
	blo	1b
	cmp	r1, #255
	it	ne
	orrne	r2, r2, #F_CHK
	b	4f
3:	cmp	r1, #0
	bne	31f
	ldrb	r1, [r0, #T_N]
	cmp	r1, #0
	bne	4f
31:	orr	r2, r2, #F_CUT
4:	strb	r2, [r0, #T_FLAGS]
	b.w	.Ldc_emit

@ ----------------------------------------------------------------------------
@ .Ldc_frames - M-Bus and PROFIBUS telegrams of the r10 characters: r4 = block, r6 = decoder,
@ r8 = result. A start byte of the protocol's table begins a telegram; a variable one has L, L,
@ 0x68; the body is summed, then checksum and 0x16 where the table says so. An idle inside a
@ telegram ends it ("cut"); another byte after an idle is listed as unknown. Keeps r4..r11.
@ Locals: 0 the record, 16 L, 17 1 = checksum and 0x16 follow the body.
@ ----------------------------------------------------------------------------
	.thumb_func
.Ldc_frames:
	push	{r4, r5, r6, r7, r9, r10, r11, lr}
	sub	sp, #24
	movs	r5, #0				@ 0 idle, 1 L, 2 L again, 3 0x68, 4 body, 5 sum, 6 end
	movs	r7, #0				@ body bytes left
	mov.w	r11, #0				@ sum
	mov.w	r9, #0				@ character
.Ldf_loop:
	cmp	r9, r10
	bhs.w	.Ldf_end
	add.w	r0, r4, r9, lsl #2
	ldrb.w	r1, [r0, #DB_CHARS]		@ r1 = value
	ldrb.w	r2, [r0, #DB_CHARS + 1]		@ r2 = flags
	add.w	r9, r9, #1
	cmp	r5, #0
	beq	1f
	tst	r2, #CF_GAP
	beq.w	.Ldf_in
	sub.w	r9, r9, #1			@ the same character again, as a start
	movs	r0, #F_CUT
	b.w	.Ldf_close

1:	ldr.w	r3, =.Ldc_mbus
	cmp	r6, #3
	beq	2f
	ldr.w	r3, =.Ldc_profibus
2:	ldrb	r0, [r3, #0]
	cmp	r0, #0
	beq	4f
	cmp	r0, r1
	beq	3f
	adds	r3, #4
	b	2b
3:	movs	r0, #0
	str	r0, [sp, #0]
	str	r0, [sp, #4]
	str	r0, [sp, #8]
	str	r0, [sp, #12]
	and	r2, r2, #F_PAR | F_FRM
	strb.w	r2, [sp, #T_FLAGS]
	ldrb	r0, [r3, #1]
	strb.w	r0, [sp, #T_KIND]
	ldrb	r0, [r3, #3]
	strb.w	r0, [sp, #17]
	mov.w	r11, #0
	ldrb	r7, [r3, #2]
	cmp	r7, #255
	bne	31f
	movs	r5, #1
	b	.Ldf_loop
31:	strb.w	r7, [sp, #T_LEN]
	movs	r5, #4
	cmp	r7, #0
	bne	.Ldf_loop
	movs	r0, #0
	b.w	.Ldf_close
4:	tst	r2, #CF_GAP
	beq.w	.Ldf_loop
	movs	r0, #0
	str	r0, [sp, #0]
	str	r0, [sp, #4]
	str	r0, [sp, #8]
	str	r0, [sp, #12]
	strb.w	r1, [sp, #T_D]
	movs	r0, #1
	strb.w	r0, [sp, #T_N]
	movs	r0, #10
	strb.w	r0, [sp, #T_KIND]
	and	r2, r2, #F_PAR | F_FRM
	strb.w	r2, [sp, #T_FLAGS]
	movs	r0, #F_BAD
	b.w	.Ldf_close

.Ldf_in:
	and	r2, r2, #F_PAR | F_FRM
	ldrb.w	r0, [sp, #T_FLAGS]
	orrs	r0, r2
	strb.w	r0, [sp, #T_FLAGS]
	cmp	r5, #1
	bne	1f
	strb.w	r1, [sp, #16]
	strb.w	r1, [sp, #T_LEN]
	mov	r7, r1
	movs	r5, #2
	b.w	.Ldf_loop
1:	cmp	r5, #2
	bne	2f
	ldrb.w	r0, [sp, #16]
	cmp	r1, r0
	bne.w	.Ldf_bad
	movs	r5, #3
	b.w	.Ldf_loop
2:	cmp	r5, #3
	bne	3f
	cmp	r1, #0x68
	bne.w	.Ldf_bad
	movs	r0, #4				@ smallest L: PROFIBUS 4, M-Bus 3
	cmp	r6, #3
	it	eq
	moveq	r0, #3
	cmp	r7, r0
	blo	.Ldf_bad
	movs	r5, #4
	b.w	.Ldf_loop
3:	cmp	r5, #4
	bne	5f
	add	r11, r11, r1
	ldrb.w	r0, [sp, #T_N]
	cmp	r0, #12
	bhs	4f
	add	r2, sp, #T_D
	strb	r1, [r2, r0]
	adds	r0, #1
	strb.w	r0, [sp, #T_N]
4:	subs	r7, #1
	bne.w	.Ldf_loop
	movs	r5, #5
	ldrb.w	r0, [sp, #17]
	cmp	r0, #0
	bne.w	.Ldf_loop
	movs	r0, #0
	b	.Ldf_close
5:	cmp	r5, #5
	bne	6f
	uxtb.w	r0, r11
	cmp	r1, r0
	beq	51f
	ldrb.w	r0, [sp, #T_FLAGS]
	orr	r0, r0, #F_CHK
	strb.w	r0, [sp, #T_FLAGS]
51:	movs	r5, #6
	b.w	.Ldf_loop
6:	movs	r0, #0
	cmp	r1, #0x16
	beq	.Ldf_close
.Ldf_bad:
	movs	r0, #F_BAD
.Ldf_close:					@ r0 = flags to add
	ldrb.w	r1, [sp, #T_FLAGS]
	orrs	r1, r0
	strb.w	r1, [sp, #T_FLAGS]
	mov	r0, sp
	bl	.Ldc_emit
	movs	r5, #0
	b.w	.Ldf_loop
.Ldf_end:
	cmp	r5, #0
	beq	9f
	ldrb.w	r0, [sp, #T_FLAGS]
	orr	r0, r0, #F_CUT
	strb.w	r0, [sp, #T_FLAGS]
	mov	r0, sp
	bl	.Ldc_emit
9:	add	sp, #24
	pop	{r4, r5, r6, r7, r9, r10, r11, pc}
	.ltorg

	.p2align 2
.Ldc_mbus:					@ start byte, record kind, body length (255 = L), sum + 0x16
	.byte	0xE5, 2, 0, 0
	.byte	0x10, 3, 2, 1
	.byte	0x68, 4, 255, 1
	.byte	0, 0, 0, 0
.Ldc_profibus:
	.byte	0xE5, 9, 0, 0
	.byte	0x10, 5, 3, 1
	.byte	0x68, 6, 255, 1
	.byte	0xA2, 7, 11, 1
	.byte	0xDC, 8, 2, 0
	.byte	0, 0, 0, 0

@ ============================================================================
@ display task
@ ============================================================================

@ ----------------------------------------------------------------------------
@ decode_line - display task, called by draw_waveform_display (draw_waveform_display_p6.inc):
@ with servo PWM or nothing on, servo_line; with a bus decoder, a header line and one line per
@ telegram in rows of 16 px from (10, 0x1a), 300 px wide: 9 telegrams, or 8 and "+n more". The
@ header ends in "--" while there is no result for the current decoder, channels, time base and
@ V/div (a Single capture's result stays). Keeps r4..r11.
@ Frame: 0..15 draw arguments, 16..63 the line. r5 = V4, r6 = end of the line, r7 = write position,
@ r8 = result copy, r9 = row, r10 = record index, r11 = decoder.
@ ----------------------------------------------------------------------------
	.p2align 2
	.global	decode_line
	.thumb_func
	.type	decode_line, %function
decode_line:
	ldr.w	r0, =V3 + V3_SERVO
	ldrb	r0, [r0]
	cmp	r0, #2
	bhs	1f
	b.w	servo_line
1:	push	{r4, r5, r6, r7, r8, r9, r10, r11, lr}
	sub	sp, #68
	mov	r11, r0
	ldr.w	r5, =V4
	movs	r0, #1
	strb.w	r0, [r5, #V4_DC_BUSY]		@ before the pointer is read: no free while drawing
	mov.w	r9, #0				@ row
	bl	.Ldl_start
	sub.w	r0, r11, #2
	cmp	r0, #3
	bhi.w	.Ldl_out
	ldr.w	r1, =.Ldl_names
	ldr.w	r0, [r1, r0, lsl #2]
	bl	.Ldl_str
	ldr.w	r4, [r5, #V4_DC_PTR]
	cmp	r4, #0
	bne	2f
	ldr.w	r0, =.Ldl_t_nomem
	ldrb.w	r1, [r5, #V4_DC_NOMEM]
	cmp	r1, #0
	beq.w	.Ldl_dashes
	b.w	.Ldl_message
2:	ldr.w	r1, =RAM_BASE
	ldrb.w	r0, [r1, #0x34]			@ XY
	cmp	r0, #0
	bne.w	.Ldl_dashes
	ldrb.w	r0, [r1, #0x2d]
	cmp	r0, #0x14
	bhs.w	.Ldl_dashes
	add.w	r8, r4, #DB_DISP
	movs	r3, #4				@ tries
3:	ldrb.w	r2, [r5, #V4_DC_SEQ]
	dmb
	and	r0, r2, #1
	movs	r1, #RSZ
	mul	r0, r1, r0
	add	r0, r0, r4
	add.w	r0, r0, #DB_R0
	movs	r1, #0
4:	ldr.w	r12, [r0, r1]
	str.w	r12, [r8, r1]
	adds	r1, #4
	cmp	r1, #RSZ
	blo	4b
	dmb
	ldrb.w	r0, [r5, #V4_DC_SEQ]
	cmp	r0, r2
	beq	5f
	subs	r3, #1
	bne	3b
	b.w	.Ldl_dashes
5:	ldrb.w	r0, [r8, #R_EPOCH]
	ldrb.w	r1, [r5, #V4_DC_EPOCH]
	cmp	r0, r1
	bne.w	.Ldl_dashes
	bl	decode_key
	ldr.w	r1, [r8, #R_KEY]
	cmp	r0, r1
	bne.w	.Ldl_dashes

	ldrb.w	r0, [r8, #R_STATUS]
	cmp	r0, #ST_SIGNAL
	bne	6f
	ldr.w	r0, =.Ldl_t_signal
	b.w	.Ldl_message
6:	cmp	r0, #ST_DATA
	bne	7f
	ldr.w	r0, =.Ldl_t_data
	b.w	.Ldl_message
7:	cmp	r0, #ST_CHANNEL
	bne	8f
	ldr.w	r0, =.Ldl_t_channel
	cmp.w	r11, #5
	bne.w	.Ldl_message
	ldr.w	r0, =.Ldl_t_both
	b.w	.Ldl_message
8:	cmp	r0, #ST_SLOW
	bne	10f
	ldr.w	r0, =.Ldl_t_slow
	bl	.Ldl_str
	ldrb.w	r0, [r8, #R_TB]
	ldr.w	r1, =d_0804c988			@ time base texts
	ldr.w	r0, [r1, r0, lsl #2]
	b.w	.Ldl_message

10:	movs	r0, #' '
	bl	.Ldl_char
	ldrb.w	r0, [r8, #R_RATE]
	ldr.w	r1, =.Ldl_rates
	ldr.w	r0, [r1, r0, lsl #2]
	bl	.Ldl_str
	ldrb.w	r4, [r8, #R_HFLAGS]
	ldr.w	r0, =.Ldl_t_tie
	tst	r4, #H_TIE
	it	ne
	blne	.Ldl_str
	ldr.w	r0, =.Ldl_t_head
	tst	r4, #H_HEAD
	it	ne
	blne	.Ldl_str
	ldr.w	r0, =.Ldl_t_tail
	tst	r4, #H_TAIL
	it	ne
	blne	.Ldl_str
	ldr.w	r0, =.Ldl_t_ground		@ M-Bus is not at earth: the probe ground joins it
	cmp.w	r11, #3
	it	eq
	bleq	.Ldl_str
	bl	.Ldl_draw

	mov.w	r10, #0
11:	ldrb.w	r0, [r8, #R_NREC]
	cmp	r10, r0
	bhs.w	.Ldl_out
	ldrb.w	r0, [r8, #R_NALL]
	cmp	r0, #MAXREC
	bls	12f
	cmp.w	r10, #MAXREC - 1
	blo	12f
	sub.w	r4, r0, #MAXREC - 1		@ "+n more" in the last row
	bl	.Ldl_start
	movs	r0, #'+'
	bl	.Ldl_char
	mov	r0, r4
	bl	.Ldl_dec
	ldr.w	r0, =.Ldl_t_more
	b	.Ldl_message
12:	bl	.Ldl_start
	add.w	r0, r8, r10, lsl #4
	adds	r0, #R_REC
	bl	.Ldl_record
	bl	.Ldl_draw
	add.w	r10, r10, #1
	b	11b

.Ldl_dashes:
	ldr.w	r0, =.Ldl_t_dashes
.Ldl_message:					@ r0 = the end of the line
	bl	.Ldl_str
	bl	.Ldl_draw
.Ldl_out:
	movs	r0, #0
	strb.w	r0, [r5, #V4_DC_BUSY]
	add	sp, #68
	pop	{r4, r5, r6, r7, r8, r9, r10, r11, pc}
	.size	decode_line, . - decode_line

@ .Ldl_start - an empty line. Called from decode_line only (its sp): sets r7, r6.
	.thumb_func
.Ldl_start:
	add	r7, sp, #16
	add.w	r6, r7, #BUF_LEN - 1
	bx	lr

@ .Ldl_draw - NUL, then the line at (10, 0x1a + 16 x r9), 300 x 16, white, small font; r9 + 1.
@ Called from decode_line only (its frame). Changes r0..r3, r12.
	.thumb_func
.Ldl_draw:
	push	{r4, lr}
	movs	r0, #0
	strb	r0, [r7]
	add	r0, sp, #24			@ the line: 16 above the caller's sp, 8 pushed
	str	r0, [sp, #-16]!
	ldr.w	r1, =FONT_SMALL
	str	r1, [sp, #4]
	movw	r2, #0xffff
	str	r2, [sp, #8]
	movs	r3, #0
	str	r3, [sp, #12]
	movs	r0, #10
	lsl.w	r1, r9, #4
	adds	r1, #0x1a
	mov.w	r2, #300
	movs	r3, #16
	bl	draw_wrapped_text_in_box
	add	sp, #16
	add.w	r9, r9, #1
	pop	{r4, pc}

@ .Ldl_char - r0 = character, appended while it fits. Leaf; changes the flags.
	.thumb_func
.Ldl_char:
	cmp	r7, r6
	it	lo
	strblo.w	r0, [r7], #1
	bx	lr

@ .Ldl_str - r0 = text. Changes r0, r2.
	.thumb_func
.Ldl_str:
	ldrb	r2, [r0], #1
	cmp	r2, #0
	beq	9f
	cmp	r7, r6
	bhs	9f
	strb	r2, [r7], #1
	b	.Ldl_str
9:	bx	lr

@ .Ldl_hex - r0 = byte as two hexadecimal digits. Changes r0.
	.thumb_func
.Ldl_hex:
	push	{r4, lr}
	uxtb	r4, r0
	lsrs	r0, r4, #4
	bl	.Ldl_nibble
	and	r0, r4, #15
	bl	.Ldl_nibble
	pop	{r4, pc}
	.thumb_func
.Ldl_nibble:
	cmp	r0, #10
	ite	lo
	addlo	r0, #'0'
	addhs	r0, #'A' - 10
	b	.Ldl_char

@ .Ldl_byte - " XX" of r0. Changes r0.
	.thumb_func
.Ldl_byte:
	push	{r4, lr}
	mov	r4, r0
	movs	r0, #' '
	bl	.Ldl_char
	mov	r0, r4
	bl	.Ldl_hex
	pop	{r4, pc}

@ .Ldl_sdec - r0 = signed number. .Ldl_dec - r0 = unsigned number. Change r0..r3.
	.thumb_func
.Ldl_sdec:
	cmp	r0, #0
	bge	.Ldl_dec
	push	{r4, lr}
	rsbs	r4, r0, #0
	movs	r0, #'-'
	bl	.Ldl_char
	mov	r0, r4
	bl	.Ldl_dec
	pop	{r4, pc}
	.thumb_func
.Ldl_dec:
	push	{r4, lr}
	sub	sp, #16
	movs	r4, #0				@ digits
	movs	r1, #10
1:	udiv	r2, r0, r1
	mls	r3, r1, r2, r0
	adds	r3, #'0'
	strb.w	r3, [sp, r4]
	adds	r4, #1
	movs	r0, r2
	bne	1b
2:	subs	r4, #1
	ldrb.w	r0, [sp, r4]
	bl	.Ldl_char
	cmp	r4, #0
	bne	2b
	add	sp, #16
	pop	{r4, pc}

@ .Ldl_fixed - r0 = number, r1 = 10, 100 or 1000: with that many places. Changes r0..r3.
	.thumb_func
.Ldl_fixed:
	push	{r4, r5, r8, lr}
	mov	r5, r1				@ scale
	udiv	r4, r0, r1
	mls	r8, r5, r4, r0			@ remainder
	mov	r0, r4
	bl	.Ldl_dec
	movs	r0, #'.'
	bl	.Ldl_char
1:	movs	r1, #10
	udiv	r5, r5, r1
	udiv	r0, r8, r5
	mls	r8, r5, r0, r8
	adds	r0, #'0'
	bl	.Ldl_char
	cmp	r5, #1
	bhi	1b
	pop	{r4, r5, r8, pc}

@ .Ldl_address - r0 = PROFIBUS address byte: the address, "*" when the SAP bit is set. Changes
@ r0..r3.
	.thumb_func
.Ldl_address:
	push	{r4, lr}
	mov	r4, r0
	and	r0, r4, #0x7F
	bl	.Ldl_dec
	movs	r0, #'*'
	tst	r4, #0x80
	it	ne
	blne	.Ldl_char
	pop	{r4, pc}

@ .Ldl_raw - " XX" for T_D[r1] .. T_D[r2 - 1] of the record r4, as far as stored. Changes r0.
	.thumb_func
.Ldl_raw:
	push	{r5, r8, lr}
	mov	r5, r1
	mov	r8, r2
	ldrb	r0, [r4, #T_N]
	cmp	r8, r0
	it	hi
	movhi	r8, r0
1:	cmp	r5, r8
	bhs	9f
	add.w	r0, r4, r5
	ldrb	r0, [r0, #T_D]
	bl	.Ldl_byte
	adds	r5, #1
	b	1b
9:	pop	{r5, r8, pc}

@ ----------------------------------------------------------------------------
@ .Ldl_record - r0 = record: its text appended. Keeps r4, r5, r8..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
.Ldl_record:
	push	{r4, r5, r8, lr}
	mov	r4, r0
	ldrb	r0, [r4, #T_KIND]
	cmp	r0, #1
	bne.w	.Ldr_mbus

@ --- S.Port: "22 FAS VFAS 12.34V"
	ldrb	r0, [r4, #T_N]
	cmp	r0, #0
	bne	1f
	ldr.w	r0, =.Ldl_t_7e
	bl	.Ldl_str
	b.w	.Ldr_flags
1:	ldrb	r0, [r4, #T_D]
	bl	.Ldl_hex
	ldrb	r0, [r4, #T_D]
	ldr.w	r1, =.Ldl_ids
2:	ldr	r2, [r1, #0]
	cmp	r2, #255
	bhi	4f				@ end of the table
	cmp	r2, r0
	beq	3f
	adds	r1, #8
	b	2b
3:	movs	r0, #' '
	bl	.Ldl_char
	ldr	r0, [r1, #4]
	bl	.Ldl_str
4:	ldrb	r0, [r4, #T_LEN]
	cmp	r0, #0
	bne	5f
	ldr.w	r0, =.Ldl_t_poll
	bl	.Ldl_str
	b.w	.Ldr_flags
5:	cmp	r0, #7				@ prim, data ID, value
	blo	6f
	ldrb	r0, [r4, #T_D + 1]
	cmp	r0, #0x10
	beq	7f
6:	movs	r1, #1
	movs	r2, #9
	bl	.Ldl_raw
	b.w	.Ldr_flags
7:	ldrb	r5, [r4, #T_D + 2]
	ldrb	r0, [r4, #T_D + 3]
	orr	r5, r5, r0, lsl #8		@ r5 = data ID
	ldr.w	r8, [r4, #T_D + 4]		@ r8 = value
	ldr.w	r1, =.Ldl_data
	mov	r2, r5
	movw	r0, #0xF000
	cmp	r5, r0
	it	lo
	biclo	r2, r2, #15			@ below 0xF000: 16 instances of each sensor
8:	ldr	r0, [r1, #0]
	cmp	r0, #0
	beq.w	10f
	cmp	r0, r2
	beq	9f
	adds	r1, #12
	b	8b
9:	ldr	r5, [r1, #4]			@ r5 = type
	movs	r0, #' '
	bl	.Ldl_char
	ldr	r0, [r1, #8]
	bl	.Ldl_str
	movs	r0, #' '
	bl	.Ldl_char
	cmp	r5, #1
	beq	91f
	cmp	r5, #2
	beq	92f
	cmp	r5, #3
	beq	93f
	cmp	r5, #4
	beq	94f
	cmp	r5, #5
	beq	95f
	mov	r0, r8
	bl	.Ldl_dec
	b.w	.Ldr_flags
91:	mov	r0, r8
	bl	.Ldl_sdec
	b.w	.Ldr_flags
92:	mov	r0, r8				@ current, 0.1 A
	movs	r1, #10
	bl	.Ldl_fixed
	movs	r0, #'A'
	bl	.Ldl_char
	b.w	.Ldr_flags
93:	mov	r0, r8				@ VFAS, 0.01 V
	movs	r1, #100
	bl	.Ldl_fixed
	movs	r0, #'V'
	bl	.Ldl_char
	b.w	.Ldr_flags
94:	and	r0, r8, #15			@ cells: first index / count, two of 1/500 V
	bl	.Ldl_dec
	movs	r0, #'/'
	bl	.Ldl_char
	ubfx	r0, r8, #4, #4
	bl	.Ldl_dec
	movs	r0, #' '
	bl	.Ldl_char
	ubfx	r0, r8, #8, #12
	lsls	r0, r0, #1
	mov.w	r1, #1000
	bl	.Ldl_fixed
	movs	r0, #' '
	bl	.Ldl_char
	lsr.w	r0, r8, #20
	lsls	r0, r0, #1
	mov.w	r1, #1000
	bl	.Ldl_fixed
	movs	r0, #'V'
	bl	.Ldl_char
	b.w	.Ldr_flags
95:	lsr.w	r0, r8, #24			@ position, date, ESC: hexadecimal
	bl	.Ldl_hex
	lsr.w	r0, r8, #16
	bl	.Ldl_hex
	lsr.w	r0, r8, #8
	bl	.Ldl_hex
	mov	r0, r8
	bl	.Ldl_hex
	b.w	.Ldr_flags
10:	ldr.w	r0, =.Ldl_t_id			@ an ID without a name
	bl	.Ldl_str
	lsrs	r0, r5, #8
	bl	.Ldl_hex
	mov	r0, r5
	bl	.Ldl_hex
	movs	r1, #4
	movs	r2, #8
	bl	.Ldl_raw
	b.w	.Ldr_flags

@ --- M-Bus: "RSP_UD A=5 CI=72 L=7 01 02 03 04"
.Ldr_mbus:
	cmp	r0, #2
	bne	1f
	ldr.w	r0, =.Ldl_t_ack
	bl	.Ldl_str
	b.w	.Ldr_flags
1:	cmp	r0, #4
	bhi.w	.Ldr_pb
	ldrb	r0, [r4, #T_N]
	cmp	r0, #2
	bhs	3f
	ldr.w	r0, =.Ldl_t_frame
	bl	.Ldl_str
	movs	r1, #0
	movs	r2, #12
	bl	.Ldl_raw
	b.w	.Ldr_flags
3:	ldrb	r5, [r4, #T_D]			@ C
	ldr.w	r1, =.Ldl_cnames
4:	ldr	r0, [r1, #0]
	cmp	r0, #255
	bhi	6f
	cmp	r0, r5
	beq	5f
	adds	r1, #8
	b	4b
5:	ldr	r0, [r1, #4]
	bl	.Ldl_str
	b	7f
6:	ldr.w	r0, =.Ldl_t_c
	bl	.Ldl_str
	mov	r0, r5
	bl	.Ldl_hex
7:	ldr.w	r0, =.Ldl_t_a
	bl	.Ldl_str
	ldrb	r5, [r4, #T_D + 1]		@ A
	mov	r0, r5
	bl	.Ldl_dec
	ldr.w	r0, =.Ldl_t_sec
	cmp	r5, #0xFD
	beq	8f
	ldr.w	r0, =.Ldl_t_test
	cmp	r5, #0xFE
	beq	8f
	ldr.w	r0, =.Ldl_t_all
	cmp	r5, #0xFF
	bne	9f
8:	bl	.Ldl_str
9:	ldrb	r0, [r4, #T_KIND]
	cmp	r0, #4
	bne.w	.Ldr_flags
	ldrb	r0, [r4, #T_N]
	cmp	r0, #3
	blo.w	.Ldr_flags
	ldr.w	r0, =.Ldl_t_ci
	bl	.Ldl_str
	ldrb	r0, [r4, #T_D + 2]
	bl	.Ldl_hex
	ldr.w	r0, =.Ldl_t_l
	bl	.Ldl_str
	ldrb	r0, [r4, #T_LEN]
	bl	.Ldl_dec
	movs	r1, #3
	movs	r2, #7
	bl	.Ldl_raw
	b.w	.Ldr_flags

@ --- PROFIBUS: "SD2 2>8 SRD L=5 01 02", "token 2>3", "SC E5"
.Ldr_pb:
	cmp	r0, #9
	bne	1f
	ldr.w	r0, =.Ldl_t_sc
	bl	.Ldl_str
	b.w	.Ldr_flags
1:	cmp	r0, #10
	bne	2f
	ldr.w	r0, =.Ldl_t_unknown
	bl	.Ldl_str
	movs	r1, #0
	movs	r2, #1
	bl	.Ldl_raw
	b.w	.Ldr_flags
2:	subs	r0, #5				@ SD1, SD2, SD3, SD4
	ldr.w	r1, =.Ldl_sd
	ldr.w	r0, [r1, r0, lsl #2]
	bl	.Ldl_str
	ldrb	r0, [r4, #T_N]
	cmp	r0, #2
	blo.w	8f
	movs	r0, #' '
	bl	.Ldl_char
	ldrb	r0, [r4, #T_D + 1]		@ SA
	bl	.Ldl_address
	movs	r0, #'>'
	bl	.Ldl_char
	ldrb	r0, [r4, #T_D]			@ DA
	bl	.Ldl_address
	ldrb	r0, [r4, #T_KIND]
	cmp	r0, #8
	beq.w	.Ldr_flags
	ldrb	r0, [r4, #T_N]
	cmp	r0, #3
	blo.w	.Ldr_flags
	ldrb	r5, [r4, #T_D + 2]		@ FC: bit 6 = request
	movs	r0, #' '
	bl	.Ldl_char
	ldr.w	r1, =.Ldl_requests
	tst	r5, #0x40
	bne	3f
	ldr.w	r1, =.Ldl_responses
3:	and	r2, r5, #15
4:	ldr	r0, [r1, #0]
	cmp	r0, #255
	bhi	6f
	cmp	r0, r2
	beq	5f
	adds	r1, #8
	b	4b
5:	ldr	r0, [r1, #4]
	bl	.Ldl_str
	b	7f
6:	ldr.w	r0, =.Ldl_t_fc
	bl	.Ldl_str
	mov	r0, r5
	bl	.Ldl_hex
7:	ldrb	r0, [r4, #T_KIND]
	cmp	r0, #5
	beq.w	.Ldr_flags
	cmp	r0, #6
	bne	71f
	ldr.w	r0, =.Ldl_t_l
	bl	.Ldl_str
	ldrb	r0, [r4, #T_LEN]
	bl	.Ldl_dec
71:	movs	r1, #3
	movs	r2, #7
	bl	.Ldl_raw
	b	.Ldr_flags
8:	movs	r1, #0
	movs	r2, #2
	bl	.Ldl_raw

@ --- the marks
.Ldr_flags:
	ldrb	r5, [r4, #T_FLAGS]
	tst	r5, #F_CHK
	beq	3f
	ldrb	r1, [r4, #T_KIND]
	ldr.w	r0, =.Ldl_t_crc
	cmp	r1, #1
	beq	2f
	ldr.w	r0, =.Ldl_t_cs
	cmp	r1, #4
	bls	2f
	ldr.w	r0, =.Ldl_t_fcs
2:	bl	.Ldl_str
3:	ldr.w	r0, =.Ldl_t_par
	tst	r5, #F_PAR
	it	ne
	blne	.Ldl_str
	ldr.w	r0, =.Ldl_t_frm
	tst	r5, #F_FRM
	it	ne
	blne	.Ldl_str
	ldr.w	r0, =.Ldl_t_bad
	tst	r5, #F_BAD
	it	ne
	blne	.Ldl_str
	ldr.w	r0, =.Ldl_t_cut
	tst	r5, #F_CUT
	it	ne
	blne	.Ldl_str
	pop	{r4, r5, r8, pc}
	.ltorg

@ ============================================================================
@ tables and texts
@ ============================================================================
	.p2align 2
.Ldl_names:	.word	.Ldl_n_sport, .Ldl_n_mbus, .Ldl_n_pb1, .Ldl_n_pbd
.Ldl_rates:	.word	.Lr0, .Lr1, .Lr2, .Lr3, .Lr4, .Lr5, .Lr6, .Lr7
		.word	.Lr8, .Lr9, .Lr10, .Lr11, .Lr12, .Lr13, .Lr14, .Lr15
.Ldl_sd:	.word	.Ldl_n_sd1, .Ldl_n_sd2, .Ldl_n_sd3, .Ldl_n_token
.Ldl_ids:					@ S.Port physical ID byte, name
	.word	0x00, .Li_vario, 0xA1, .Li_flvss, 0x22, .Li_fas, 0x83, .Li_gps, 0xE4, .Li_rpm
	.word	0x45, .Li_uart, 0xC6, .Li_uart, 0x1B, .Li_down
	.word	0x100, 0
.Ldl_data:					@ data ID, type, name. Type 0 unsigned, 1 signed,
	.word	0x0100, 1, .Lv_alt		@ 2 0.1 A, 3 0.01 V, 4 cells, 5 hexadecimal
	.word	0x0110, 1, .Lv_vspd
	.word	0x0200, 2, .Lv_curr
	.word	0x0210, 3, .Lv_vfas
	.word	0x0300, 4, .Lv_cells
	.word	0x0400, 1, .Lv_t1
	.word	0x0410, 1, .Lv_t2
	.word	0x0500, 0, .Li_rpm
	.word	0x0600, 0, .Lv_fuel
	.word	0x0700, 1, .Lv_accx
	.word	0x0710, 1, .Lv_accy
	.word	0x0720, 1, .Lv_accz
	.word	0x0800, 5, .Li_gps
	.word	0x0820, 1, .Lv_galt
	.word	0x0830, 0, .Lv_gspd
	.word	0x0840, 0, .Lv_crs
	.word	0x0850, 5, .Lv_date
	.word	0x0900, 0, .Lv_a3
	.word	0x0910, 0, .Lv_a4
	.word	0x0A00, 0, .Lv_aspd
	.word	0x0B50, 5, .Lv_escp
	.word	0x0B60, 5, .Lv_escr
	.word	0x0B70, 0, .Lv_esct
	.word	0xF101, 0, .Lv_rssi
	.word	0xF102, 0, .Lv_adc1
	.word	0xF103, 0, .Lv_adc2
	.word	0xF104, 0, .Lv_rxbt
	.word	0xF105, 0, .Lv_swr
	.word	0, 0, 0
.Ldl_cnames:					@ M-Bus C field, name
	.word	0x40, .Lc_nke, 0x53, .Lc_snd, 0x73, .Lc_snd, 0x5B, .Lc_ud2, 0x7B, .Lc_ud2
	.word	0x5A, .Lc_ud1, 0x7A, .Lc_ud1, 0x08, .Lc_rsp, 0x18, .Lc_rsp, 0x28, .Lc_rsp, 0x38, .Lc_rsp
	.word	0x100, 0
.Ldl_requests:					@ PROFIBUS FC function code, name
	.word	3, .Lf_sda, 4, .Lf_sdn, 5, .Lf_sda, 6, .Lf_sdn, 9, .Lf_status, 12, .Lf_srd, 13, .Lf_srd
	.word	0x100, 0
.Ldl_responses:
	.word	0, .Lf_ok, 8, .Lf_dl, 10, .Lf_dh
	.word	0x100, 0

.Ldl_n_sport:	.asciz	"S.Port"
.Ldl_n_mbus:	.asciz	"M-Bus"
.Ldl_n_pb1:	.asciz	"PB CH1"
.Ldl_n_pbd:	.asciz	"PB CH1-CH2"
.Lr0:		.asciz	"300"
.Lr1:		.asciz	"600"
.Lr2:		.asciz	"1200"
.Lr3:		.asciz	"2400"
.Lr4:		.asciz	"4800"
.Lr5:		.asciz	"9600"
.Lr6:		.asciz	"19200"
.Lr7:		.asciz	"45.45k"
.Lr8:		.asciz	"57600"
.Lr9:		.asciz	"93.75k"
.Lr10:		.asciz	"187.5k"
.Lr11:		.asciz	"500k"
.Lr12:		.asciz	"1.5M"
.Lr13:		.asciz	"3M"
.Lr14:		.asciz	"6M"
.Lr15:		.asciz	"12M"
.Ldl_t_nomem:	.asciz	" no memory"
.Ldl_t_dashes:	.asciz	" --"
.Ldl_t_signal:	.asciz	" no signal"
.Ldl_t_data:	.asciz	" no data"
.Ldl_t_channel:	.asciz	" channel off"
.Ldl_t_both:	.asciz	" needs CH1 and CH2"
.Ldl_t_slow:	.asciz	" time base too slow: "
.Ldl_t_tie:	.asciz	" rate?"
.Ldl_t_head:	.asciz	" cut head"
.Ldl_t_tail:	.asciz	" cut end"
.Ldl_t_ground:	.asciz	" gnd=bus"
.Ldl_t_more:	.asciz	" more"
.Ldl_t_7e:	.asciz	"7E"
.Ldl_t_poll:	.asciz	" poll"
.Ldl_t_id:	.asciz	" ID "
.Ldl_t_ack:	.asciz	"ACK E5"
.Ldl_t_frame:	.asciz	"frame"
.Ldl_t_c:	.asciz	"C="
.Ldl_t_a:	.asciz	" A="
.Ldl_t_sec:	.asciz	"(sec)"
.Ldl_t_test:	.asciz	"(test)"
.Ldl_t_all:	.asciz	"(all)"
.Ldl_t_ci:	.asciz	" CI="
.Ldl_t_l:	.asciz	" L="
.Ldl_t_sc:	.asciz	"SC E5"
.Ldl_t_unknown:	.asciz	"??"
.Ldl_t_fc:	.asciz	"FC="
.Ldl_t_crc:	.asciz	" CRC!"
.Ldl_t_cs:	.asciz	" CS!"
.Ldl_t_fcs:	.asciz	" FCS!"
.Ldl_t_par:	.asciz	" PAR!"
.Ldl_t_frm:	.asciz	" FRM!"
.Ldl_t_bad:	.asciz	" bad"
.Ldl_t_cut:	.asciz	" cut"
.Ldl_n_sd1:	.asciz	"SD1"
.Ldl_n_sd2:	.asciz	"SD2"
.Ldl_n_sd3:	.asciz	"SD3"
.Ldl_n_token:	.asciz	"token"
.Li_vario:	.asciz	"Vario"
.Li_flvss:	.asciz	"FLVSS"
.Li_fas:	.asciz	"FAS"
.Li_gps:	.asciz	"GPS"
.Li_rpm:	.asciz	"RPM"
.Li_uart:	.asciz	"SP2UART"
.Li_down:	.asciz	"Downlink"
.Lv_alt:	.asciz	"ALT"
.Lv_vspd:	.asciz	"VSPD"
.Lv_curr:	.asciz	"CURR"
.Lv_vfas:	.asciz	"VFAS"
.Lv_cells:	.asciz	"CELLS"
.Lv_t1:		.asciz	"TEMP1"
.Lv_t2:		.asciz	"TEMP2"
.Lv_fuel:	.asciz	"FUEL"
.Lv_accx:	.asciz	"ACCX"
.Lv_accy:	.asciz	"ACCY"
.Lv_accz:	.asciz	"ACCZ"
.Lv_galt:	.asciz	"GALT"
.Lv_gspd:	.asciz	"GSPD"
.Lv_crs:	.asciz	"CRS"
.Lv_date:	.asciz	"DATE"
.Lv_a3:		.asciz	"A3"
.Lv_a4:		.asciz	"A4"
.Lv_aspd:	.asciz	"ASPD"
.Lv_escp:	.asciz	"ESCPWR"
.Lv_escr:	.asciz	"ESCRPM"
.Lv_esct:	.asciz	"ESCTEMP"
.Lv_rssi:	.asciz	"RSSI"
.Lv_adc1:	.asciz	"ADC1"
.Lv_adc2:	.asciz	"ADC2"
.Lv_rxbt:	.asciz	"RXBT"
.Lv_swr:	.asciz	"SWR"
.Lc_nke:	.asciz	"SND_NKE"
.Lc_snd:	.asciz	"SND_UD"
.Lc_ud2:	.asciz	"REQ_UD2"
.Lc_ud1:	.asciz	"REQ_UD1"
.Lc_rsp:	.asciz	"RSP_UD"
.Lf_sda:	.asciz	"SDA"
.Lf_sdn:	.asciz	"SDN"
.Lf_status:	.asciz	"FDL status"
.Lf_srd:	.asciz	"SRD"
.Lf_ok:		.asciz	"OK"
.Lf_dl:		.asciz	"DL"
.Lf_dh:		.asciz	"DH"
	.p2align 2
