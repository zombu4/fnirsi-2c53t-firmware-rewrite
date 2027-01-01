@ decode.s - serial bus decoders of the oscilloscope "Tools" menu (design r4.5 with the corrections
@ C33..C39, design r5.6 with R4, R12, R17, R18).  Part of the FNIRSI 2C53T firmware rewrite
@ (hand-written Thumb-2 assembly).  This file: selection, sample source, levels, bit rate, the character
@ layer, the FrSky S.Port, M-Bus (EN 13757) and PROFIBUS frames, and the drawing.  The message layers of
@ UART, RS-485, MIDI, DMX512 and Modbus are in src/decode_uart.s; 1-Wire, SWD and I3C in
@ src/decode_chip.s.
@
@ One decoder is on at a time: the byte V3_SERVO holds 0 none, 1 servo PWM (src/servo.s), 2 S.Port,
@ 3 M-Bus, 4 PROFIBUS CH1, 5 PROFIBUS CH1-CH2, 6 UART, 7 RS-485, 8 MIDI, 9 DMX512, 10 Modbus RTU,
@ 11 Modbus ASCII, 12 1-Wire, 13 SWD, 14 I3C.  The selection is not saved over power-off; the setup
@ bytes (parts/decode.inc O_*) are (TOOLS.BIN, src/tools.s).
@
@ Owners (C34, C38): the osc task (decode_capture) reads the raw rings of a complete acquisition and
@ stores binary records; the display task (decode_line) formats them.  The block comes from the
@ allocator when the osc task first decodes, and only the osc task frees it, after the decoder was
@ switched off and while the display task is not reading (V4_DC_BUSY).  A result is written into the
@ result area that is not published, then V4_DC_SEQ is counted up (bit 0 = published area).
@
@ Input: the 1024 ring bytes of a channel, or 2048 interleaved bytes (time base index 0..3 with one
@ channel, offsets 0x20000448 / 449, as fn_080242ec builds them).  CH1-CH2: each channel with its
@ offset removed and scaled to volts (units of 100 uV) before the difference.  Levels: threshold
@ (min + max) / 2 (RS-485 CH1-CH2: 0 V), high above it by (max - min) / 16, low below it by the same, at
@ least 12 counts of swing.  The levels go into a bitmap (1 = mark): S.Port inverted, M-Bus inverted
@ when the longest run is low (the idle level), UART and RS-485 as the setup says, the others as
@ sampled.
@
@ Bit rate: fixed (S.Port 57600, MIDI 31250, DMX512 250000, setup) or chosen from candidates (M-Bus,
@ PROFIBUS, UART, RS-485): every rate with at least 4 samples per bit is decoded and scored (framing
@ errors, parity errors, low runs that are not a whole number of bits, no single-bit run); the lowest
@ score is shown, with "rate?" when two rates have it.  Character: data bits 5..9, parity, 1 or 2 stop
@ bits, LSB or MSB first; the first one, and the first after a framing error, needs an idle of one
@ character before its start bit.  Where the decoder may join a stream (R12) and the capture holds no
@ such idle (and no break), decoding starts at the first start edge from which 4 characters (at the
@ capture end: 2) follow each other with good stop bits, and "pos?" is shown.
@
@ The sample spacing per time base index (.Ldc_spacing) is the firmware's own time mapping; the
@ FPGA's sample rate is not in the MCU code.

	.syntax unified
	.arch armv7e-m
	.fpu fpv4-sp-d16
	.thumb

	.include "src/parts/reserved_ram.inc"
	.include "src/parts/tools.inc"
	.include "src/parts/decode.inc"

	.equ	UI_PAGE,	0x20001060
	.equ	FONT_SMALL,	0x200010E4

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
	bl	qual_poll			@ trigger2.s: a re-arm the key queue refused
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
	bl	qual_blocked			@ trigger2.s: a rejected capture is not decoded
	cbnz	r0, 1f				@ rejected
	bl	uart_tool_capture		@ uartsend.s: the reply, while the UART send page is open
	cbnz	r0, 1f				@ its capture: no decoder and no views
	bl	zoom_capture			@ zoom.s: the zoom view's copy of the Single capture
	bl	eye_capture			@ eye.s: into the eye diagram
	bl	decode_capture
1:	pop	{r4, pc}

@ ----------------------------------------------------------------------------
@ decode_select - key task: r0 = decoder 1..14 (D_*). Switches it off when it is the one on, else on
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
@ Keeps r4..r11. In the body: r4 block, r5 V4, r6 decoder, r7 samples, r8 result, r9 time base.
@ Locals: 0 sequence, 4 tie flag.
@ ----------------------------------------------------------------------------
	.global	decode_capture
	.thumb_func
	.type	decode_capture, %function
decode_capture:
	push	{r4, r5, r6, r7, r8, r9, r10, r11, lr}
	sub	sp, #12
	ldr.w	r5, =V4
	ldr.w	r0, =V3 + V3_SERVO
	ldrb	r6, [r0]			@ r6 = decoder
	subs	r0, r6, #D_SPORT
	cmp	r0, #D_I3C - D_SPORT		@ a bus decoder?
	bhi.w	.Ldc_out			@ no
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
	str	r0, [sp, #0]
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
	addw	r0, r4, #DB_CTX			@ the parameters
	movs	r1, #C_SIZE			@ their size
	bl	.Ldc_zero			@ cleared
	cmp	r6, #D_OWIRE			@ 1-Wire, SWD, I3C?
	blo	3f				@ no: a character decoder
	bl	dc_chip				@ decode_chip.s: r0 = status
	cmp	r0, #ST_OK			@ records stored?
	bne.w	.Ldc_status			@ no: the status
	b.w	.Ldc_publish			@ yes

@ --- character decoders: parameters, channel, source, levels, rate, characters
3:	bl	.Ldc_params			@ format, rates, polarity of decoder r6
	addw	r1, r4, #DB_CTX			@ the parameters
	ldr	r0, [r1, #C_FMT]		@ format
	strb.w	r0, [r8, #R_FMT]		@ its low byte for the header line
	ldr.w	r2, =RAM_BASE			@ settings
	ldrb	r0, [r2, #0x14]			@ mode
	and	r10, r0, #3			@ r10 = channels on
	ldr	r0, [r1, #C_DIFF]		@ CH1 - CH2?
	cmp	r0, #0				@ no
	beq	4f				@ one channel
	movs	r0, #ST_BOTH			@ status when one is off
	cmp.w	r10, #3				@ both on?
	bne.w	.Ldc_status			@ no
	movs	r0, #2				@ source: CH1 - CH2
	b	5f				@ build it
4:	ldrb	r0, [r2, #0x16]			@ the selected channel
	cmp	r0, #1				@ CH1 or CH2?
	bhi.w	.Ldc_nochannel			@ no
	lsr.w	r1, r10, r0			@ its enable bit
	tst	r1, #1				@ on?
	beq.w	.Ldc_nochannel			@ no
5:	bl	dc_source			@ r7 = samples
	mov	r0, r4				@ bitmap A
	bl	dc_bitmap			@ r0 = status
	cmp	r0, #ST_OK			@ a signal?
	bne.w	.Ldc_status			@ no
	bl	.Ldc_polarity			@ invert when wanted
	bl	.Ldc_pick			@ r0 status, r1 rate or time base, r2 tie
	cmp	r0, #ST_SLOW			@ too few samples per bit?
	bne	6f				@ no
	strb.w	r1, [r8, #R_TB]			@ the slowest usable time base
	b.w	.Ldc_status			@ report it
6:	cmp	r0, #ST_OK			@ characters at some rate?
	bne.w	.Ldc_status			@ no
	strb.w	r1, [r8, #R_RATE]		@ the rate
	str	r2, [sp, #4]			@ H_TIE
	addw	r2, r4, #DB_CTX			@ the parameters
	mov	r0, r1				@ rate
	ldr	r1, [r2, #C_SPACING]		@ spacing
	bl	.Ldc_spb			@ samples per bit x 256
	bl	.Ldc_uart			@ the best rate again
	mov	r10, r0				@ r10 = characters
	addw	r1, r4, #DB_CTX			@ the parameters
	str	r0, [r1, #C_NCH]		@ for the message layers
	ldr	r0, [sp, #4]			@ H_TIE
	tst	r2, #1				@ something skipped at the start?
	it	ne
	orrne	r0, r0, #H_HEAD			@ mark it
	tst	r2, #2				@ cut by the end?
	it	ne
	orrne	r0, r0, #H_TAIL			@ mark it
	tst	r2, #8				@ stream joined without idle?
	it	ne
	orrne	r0, r0, #H_POS			@ position unknown
	strb.w	r0, [r8, #R_HFLAGS]		@ header marks
	cmp	r6, #D_SPORT			@ S.Port?
	bne	7f				@ no
	and	r0, r2, #4			@ idle at the end
	bl	.Ldc_sport			@ its records
	b	.Ldc_publish			@ done
7:	cmp	r6, #D_PBD			@ M-Bus, PROFIBUS?
	bhi	8f				@ no
	bl	.Ldc_frames			@ their telegrams
	b	.Ldc_publish			@ done
8:	bl	dc_message			@ decode_uart.s
	b	.Ldc_publish			@ done

.Ldc_nochannel:
	movs	r0, #ST_CHANNEL			@ the selected channel is off
.Ldc_status:
	strb.w	r0, [r8, #R_STATUS]		@ the status of the result
.Ldc_publish:
	ldr	r0, [sp, #0]			@ sequence
	adds	r0, #1				@ next: the other area
	dmb					@ the result is written first
	strb.w	r0, [r5, #V4_DC_SEQ]		@ published
.Ldc_out:
	add	sp, #12				@ drop the locals
	pop	{r4, r5, r6, r7, r8, r9, r10, r11, pc}
	.size	decode_capture, . - decode_capture
	.ltorg

@ ----------------------------------------------------------------------------
@ decode_stream - the character layer alone, for a tool that holds its own block (R4: the UART reply):
@ r0 = block of DB_SIZE bytes (word aligned), r1 = channel 0 / 1 (on), r2 = rate (0 auto, n = rate n - 1),
@ r3 = format (FMT_*). Reads the rings and the time base index; no read of the decoder selection, the UI
@ page or the decoder block. Output: r0 = ST_*, r1 = characters (at block + DB_CHARS), r2 = rate index
@ (ST_SLOW: time base index), r3 = H_* flags. Keeps r4..r11.
@ Locals: 0 tie flag, 4 rate.
@ ----------------------------------------------------------------------------
	.global	decode_stream
	.thumb_func
	.type	decode_stream, %function
decode_stream:
	push	{r4, r5, r6, r7, r8, r9, r10, r11, lr}
	sub	sp, #12				@ tie, rate; sp 8-byte aligned
	mov	r4, r0				@ r4 = block
	mov	r5, r1				@ r5 = channel
	mov	r10, r2				@ r10 = rate selector
	mov	r11, r3				@ r11 = format
	addw	r0, r4, #DB_CTX			@ the parameters
	movs	r1, #C_SIZE			@ their size
	bl	.Ldc_zero			@ cleared
	addw	r1, r4, #DB_CTX			@ the parameters
	str	r11, [r1, #C_FMT]		@ format
	ubfx	r0, r11, #9, #1			@ FMT_INV
	str	r0, [r1, #C_POL]		@ polarity
	movs	r0, #1				@ yes
	str	r0, [r1, #C_RESYNC]		@ a reply may follow without idle
	str	r0, [r1, #C_BRKNS]		@ a break is one character of low
	ldr	r0, =MASK_AUTO			@ every standard rate
	cmp.w	r10, #0				@ auto?
	beq	1f				@ yes
	sub.w	r2, r10, #1			@ rate index
	movs	r0, #1				@ one bit
	lsls	r0, r2				@ that rate alone
1:	str	r0, [r1, #C_MASK]		@ candidates
	ldr.w	r1, =RAM_BASE			@ settings
	ldrb.w	r9, [r1, #0x2d]			@ time base index
	movs	r6, #ST_SIGNAL			@ roll: no record to read
	movs	r1, #0				@ no rate yet
	str	r1, [sp, #4]			@ stored
	str	r1, [sp, #0]			@ no tie
	cmp.w	r9, #0x14			@ roll?
	bhs	8f				@ yes
	mov	r0, r5				@ channel
	bl	dc_source			@ r7 = samples
	mov	r0, r4				@ bitmap A
	bl	dc_bitmap			@ r0 = status
	mov	r6, r0				@ r6 = status
	cmp	r0, #ST_OK			@ a signal?
	bne	8f				@ no
	bl	.Ldc_polarity			@ invert when wanted
	bl	.Ldc_pick			@ r0 status, r1 rate or time base, r2 tie
	mov	r6, r0				@ status
	str	r1, [sp, #4]			@ rate
	str	r2, [sp, #0]			@ tie
	cmp	r0, #ST_OK			@ characters?
	bne	8f				@ no
	addw	r2, r4, #DB_CTX			@ the parameters
	mov	r0, r1				@ rate
	ldr	r1, [r2, #C_SPACING]		@ spacing
	bl	.Ldc_spb			@ samples per bit x 256
	bl	.Ldc_uart			@ the characters
	ldr	r3, [sp, #0]			@ H_TIE
	tst	r2, #1				@ head skipped?
	it	ne
	orrne	r3, r3, #H_HEAD
	tst	r2, #2				@ cut end?
	it	ne
	orrne	r3, r3, #H_TAIL
	tst	r2, #8				@ joined?
	it	ne
	orrne	r3, r3, #H_POS
	mov	r1, r0				@ characters
	b	9f				@ done
8:	movs	r1, #0				@ no characters
	movs	r3, #0				@ no flags
9:	mov	r0, r6				@ status
	ldr	r2, [sp, #4]			@ rate
	add	sp, #12				@ drop the locals
	pop	{r4, r5, r6, r7, r8, r9, r10, r11, pc}
	.size	decode_stream, . - decode_stream
	.ltorg

@ ----------------------------------------------------------------------------
@ decode_opt - r0 = setup field O_*: r0 = its value, (stored byte + default) modulo the count. Without a
@ tools block the default. Leaf; changes r1, r2, r3 and the flags.
@ ----------------------------------------------------------------------------
	.global	decode_opt
	.thumb_func
	.type	decode_opt, %function
decode_opt:
	ldr.w	r1, =V4 + V5_PTR		@ the tools block pointer
	ldr	r1, [r1]			@ the block
	movs	r2, #0				@ stored value without a block
	cmp	r1, #0				@ none?
	beq	1f				@ yes
	add	r1, r1, r0			@ field
	ldrb.w	r2, [r1, #T_DEC]		@ stored value
1:	adr.w	r1, .Ldc_opt_default		@ the defaults
	ldrb	r3, [r1, r0]			@ default of the field
	add	r2, r2, r3			@ stored + default
	adr.w	r1, .Ldc_opt_counts		@ the counts
	ldrb	r3, [r1, r0]			@ count of the field
	udiv	r1, r2, r3			@ quotient
	mls	r0, r3, r1, r2			@ remainder
	bx	lr				@ done
.Ldc_opt_default:				@ O_*: auto, 8N1, LSB hex, A-B, 19200, 8E1, 7E1, turnaround 1
	.byte	0, 0, 0, 0, RATE_19200 + 1, 2, 8, 0
	.global	decode_opt_count
decode_opt_count:				@ values of each field
.Ldc_opt_counts:
	.byte	NRATES + 1, NFRAMES, 8, 2, NRATES + 1, NFRAMES, NFRAMES, 8
	.p2align 2

@ ----------------------------------------------------------------------------
@ decode_format - r0 = frame 0..29 of the setup: r0 = its format (bits, parity, stop bits). Leaf;
@ changes r1, r2, r3.
@ ----------------------------------------------------------------------------
	.global	decode_format
	.thumb_func
	.type	decode_format, %function
decode_format:
	and	r3, r0, #1			@ two stop bits?
	lsrs	r0, r0, #1			@ bits and parity
	movs	r1, #3				@ parity kinds
	udiv	r2, r0, r1			@ index of the data bits
	mls	r1, r1, r2, r0			@ parity 0 N, 1 E, 2 O
	adr.w	r0, .Ldc_frame_bits		@ data bit table
	ldrb	r0, [r0, r2]			@ data bits
	orr	r0, r0, r1, lsl #4		@ parity
	orr	r0, r0, r3, lsl #6		@ stop bits
	bx	lr				@ done
.Ldc_frame_bits:
	.byte	8, 7, 9, 6, 5			@ data bits in setup order
	.p2align 2

@ ----------------------------------------------------------------------------
@ .Ldc_params - r4 = block, r6 = decoder 2..11: the parameters C_* from .Ldc_table and, for UART,
@ RS-485 and Modbus, from the setup. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
.Ldc_params:
	push	{r5, r10, lr}
	sub	sp, #4				@ sp 8-byte aligned
	addw	r5, r4, #DB_CTX			@ r5 = parameters
	sub.w	r0, r6, #D_SPORT		@ row
	add.w	r0, r0, r0, lsl #1		@ 3 x
	adr.w	r1, .Ldc_table			@ the table
	add.w	r1, r1, r0, lsl #3		@ rows of 24 bytes
	ldr	r0, [r1, #0]			@ format
	str	r0, [r5, #C_FMT]		@ set
	ldr	r0, [r1, #4]			@ rates
	str	r0, [r5, #C_MASK]		@ set
	ldr	r0, [r1, #8]			@ join a stream
	str	r0, [r5, #C_RESYNC]		@ set
	ldr	r0, [r1, #12]			@ break
	str	r0, [r5, #C_BRKNS]		@ set
	ldr	r0, [r1, #16]			@ mark after break
	str	r0, [r5, #C_MABNS]		@ set
	ldr	r0, [r1, #20]			@ polarity
	str	r0, [r5, #C_POL]		@ set
	movs	r0, #0				@ one channel
	cmp	r6, #D_PBD			@ PROFIBUS CH1 - CH2?
	it	eq
	moveq	r0, #1				@ difference
	str	r0, [r5, #C_DIFF]		@ set
	cmp	r6, #D_UART			@ UART
	beq	1f
	cmp	r6, #D_RS485			@ RS-485
	beq	1f
	cmp	r6, #D_MBRTU			@ Modbus RTU
	beq	4f
	cmp	r6, #D_MBASC			@ Modbus ASCII
	beq	5f
	b	9f				@ fixed parameters
1:	movs	r0, #O_FRAME			@ UART, RS-485
	bl	decode_opt			@ frame
	bl	decode_format			@ its format
	mov	r10, r0				@ r10 = format
	movs	r0, #O_LINE			@ line setting
	bl	decode_opt
	tst	r0, #1				@ MSB first?
	it	ne
	orrne	r10, r10, #FMT_MSB
	ubfx	r1, r0, #1, #1			@ inverted?
	str	r1, [r5, #C_POL]		@ polarity
	str	r10, [r5, #C_FMT]		@ format
	cmp	r6, #D_RS485			@ RS-485?
	bne	2f				@ no
	movs	r0, #O_INPUT			@ input
	bl	decode_opt
	cmp	r0, #0				@ CH1 - CH2?
	bne	2f				@ one channel
	movs	r0, #1				@ yes
	str	r0, [r5, #C_DIFF]		@ difference
	str	r0, [r5, #C_ZERO]		@ threshold 0 V
2:	movs	r0, #O_RATE			@ rate field
	b	6f
4:	movs	r0, #O_MFRAME			@ Modbus RTU frame
	b	41f
5:	movs	r0, #O_AFRAME			@ Modbus ASCII frame
41:	bl	decode_opt
	bl	decode_format
	str	r0, [r5, #C_FMT]		@ format
	movs	r0, #O_MRATE			@ rate field
6:	bl	decode_opt			@ 0 auto, n = rate n - 1
	cmp	r0, #0				@ auto?
	bne	7f				@ no
	ldr	r0, =MASK_AUTO			@ every standard rate
	b	8f
7:	subs	r1, r0, #1			@ rate index
	movs	r0, #1				@ one bit
	lsls	r0, r1				@ that rate alone
8:	str	r0, [r5, #C_MASK]		@ candidates
9:	add	sp, #4
	pop	{r5, r10, pc}
	.ltorg

	.p2align 2
.Ldc_table:	@ per decoder 2..11: format, rates, join, break, mark after break, polarity
	.word	FMT_8N1, 1 << RATE_57600, 0, 0, 0, 1		@ S.Port (inverted)
	.word	FMT_8E1, MASK_MBUS, 0, 0, 0, 2			@ M-Bus (idle level)
	.word	FMT_8E1, MASK_PB, 0, 0, 0, 0			@ PROFIBUS CH1
	.word	FMT_8E1, MASK_PB, 0, 0, 0, 0			@ PROFIBUS CH1 - CH2
	.word	FMT_8N1, MASK_AUTO, 1, 1, 0, 0			@ UART
	.word	FMT_8N1, MASK_AUTO, 1, 1, 0, 0			@ RS-485
	.word	FMT_8N1, 1 << RATE_31250, 1, 1, 0, 0		@ MIDI
	.word	FMT_8N2, 1 << RATE_250000, 1, 88000, 8000, 0	@ DMX512: ANSI E1.11 table 7
	.word	FMT_8E1, 1 << RATE_19200, 0, 0, 0, 0		@ Modbus RTU
	.word	FMT_7E1, 1 << RATE_19200, 1, 0, 0, 0		@ Modbus ASCII

@ ----------------------------------------------------------------------------
@ dc_source - r0 = 0 / 1 that channel, 2 CH1 - CH2; r4 = block, r9 = time base index: the source
@ descriptor at DB_SRC, C_SPACING, r7 = samples. Changes r0..r3, r10, r11, r12.
@ ----------------------------------------------------------------------------
	.global	dc_source
	.thumb_func
	.type	dc_source, %function
dc_source:
	push	{r5, r6, lr}
	sub	sp, #4				@ sp 8-byte aligned
	mov	r5, r0				@ r5 = kind
	ldr.w	r1, =RAM_BASE
	ldrb	r0, [r1, #0x14]
	and	r10, r0, #3			@ r10 = channels on
	addw	r0, r4, #DB_SRC			@ r0 = source
	mov.w	r7, #1024			@ r7 = samples
	add.w	r11, r1, #0x5b0			@ ring 1
	mov	r3, r11				@ the ring read: CH1
	cmp	r5, #1				@ CH2?
	it	eq
	addeq.w	r3, r11, #1024			@ its ring
	str	r3, [r0, #S_P1]
	movs	r3, #0
	str	r3, [r0, #S_TYPE]
	str	r3, [r0, #S_O1]
	str	r3, [r0, #S_O2]
	adr.w	r3, .Ldc_spacing
	ldr.w	r6, [r3, r9, lsl #2]		@ r6 = spacing
	cmp.w	r9, #3
	bhi	7f
	cmp.w	r10, #3
	bne	6f
	movs	r6, #8				@ both channels: 8 ns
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
7:	addw	r3, r4, #DB_CTX			@ the parameters
	str	r6, [r3, #C_SPACING]		@ ns per sample
	cmp	r5, #2				@ CH1 - CH2?
	bne.w	8f				@ no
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
8:	add	sp, #4				@ drop the alignment word
	pop	{r5, r6, pc}			@ done
	.ltorg

@ ----------------------------------------------------------------------------
@ dc_bitmap - r0 = bitmap to fill (2048 bits), r4 = block, r7 = samples: the source turned into levels
@ with hysteresis. Output: r0 = ST_OK or ST_SIGNAL (swing below 12 counts). Keeps r4..r11.
@ Locals: 0 threshold, 4 level.
@ ----------------------------------------------------------------------------
	.global	dc_bitmap
	.thumb_func
	.type	dc_bitmap, %function
dc_bitmap:
	push	{r5, r6, r8, r9, r10, r11, lr}
	sub	sp, #12				@ sp 8-byte aligned
	mov	r8, r0				@ r8 = bitmap
	mvn	r10, #0x80000000		@ r10 = minimum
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
	addw	r1, r4, #DB_SRC
	ldr	r2, [r1, #S_TYPE]		@ CH1 - CH2 is in volts
	cmp	r2, #2
	bne	10f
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
	b	.Ldc_bm_out

@ --- the bitmap
11:	asrs	r5, r1, #4			@ r5 = (max - min) / 16
	add.w	r0, r10, r11
	asrs	r0, r0, #1			@ threshold
	addw	r1, r4, #DB_CTX			@ the parameters
	ldr	r1, [r1, #C_ZERO]		@ differential?
	cmp	r1, #0
	it	ne
	movne	r0, #0				@ threshold 0 V
	add.w	r10, r0, r5			@ r10 = upper level
	sub.w	r11, r0, r5			@ r11 = lower level
	str	r0, [sp, #0]			@ threshold
	mov	r0, r8
	mov.w	r1, #256
	bl	.Ldc_zero
	movs	r0, #0
	bl	.Ldc_sample
	ldr	r1, [sp, #0]			@ threshold
	addw	r2, r4, #DB_CTX			@ the parameters
	ldr	r2, [r2, #C_ZERO]		@ differential?
	cmp	r2, #0
	beq	111f				@ no
	cmp	r0, r11				@ differential: not clearly low is mark
	mov.w	r0, #0				@ space
	it	ge
	movge	r0, #1				@ mark
	b	112f
111:	cmp	r0, r1				@ above the threshold?
	ite	gt
	movgt	r0, #1
	movle	r0, #0
112:	str	r0, [sp, #4]			@ level
	mov.w	r9, #0
12:	mov	r0, r9
	bl	.Ldc_sample
	ldr	r1, [sp, #4]			@ level
	cmp	r0, r10
	it	gt
	movgt	r1, #1
	cmp	r0, r11
	it	lt
	movlt	r1, #0
	str	r1, [sp, #4]
	cmp	r1, #0
	beq	13f
	lsr.w	r0, r9, #5
	ldr.w	r2, [r8, r0, lsl #2]
	and	r3, r9, #31
	lsl.w	r3, r1, r3
	orrs	r2, r3
	str.w	r2, [r8, r0, lsl #2]
13:	add.w	r9, r9, #1
	cmp	r9, r7
	blo	12b
	movs	r0, #ST_OK
.Ldc_bm_out:
	add	sp, #12				@ drop the locals
	pop	{r5, r6, r8, r9, r10, r11, pc}

@ ----------------------------------------------------------------------------
@ .Ldc_polarity - r4 = block, r7 = samples: bitmap A inverted when C_POL is 1, or 2 and the longest
@ run is low (the idle level). Changes r0..r3.
@ ----------------------------------------------------------------------------
.Ldc_polarity:
	push	{r4, lr}
	addw	r0, r4, #DB_CTX			@ the parameters
	ldr	r0, [r0, #C_POL]		@ polarity
	cmp	r0, #0				@ as sampled
	beq	9f
	cmp	r0, #2				@ by the idle level?
	bne	1f				@ no: invert
	bl	.Ldc_longest
	cmp	r1, r0				@ low runs longer: idle is low
	bls	9f
1:	movs	r0, #0				@ word index
2:	ldr.w	r1, [r4, r0, lsl #2]		@ word of the bitmap
	mvns	r1, r1				@ inverted
	str.w	r1, [r4, r0, lsl #2]		@ stored
	adds	r0, #1
	cmp	r0, #64				@ 2048 bits
	blo	2b
9:	pop	{r4, pc}

@ ----------------------------------------------------------------------------
@ .Ldc_pick - r4 = block, r7 = samples, r9 = time base index: chooses among C_MASK.
@ Output: r0 = ST_OK (r1 = rate, r2 = H_TIE or 0), ST_SLOW (r1 = slowest usable time base index) or
@ ST_DATA. Keeps r4..r11.
@ Locals: 0 usable rates (bit i = rate i), 4 best score, 8 best rate, 12 two alike, 16 sample spacing.
@ ----------------------------------------------------------------------------
.Ldc_pick:
	push	{r5, r6, r8, r9, r10, r11, lr}
	sub	sp, #28				@ sp 8-byte aligned
	addw	r0, r4, #DB_CTX			@ the parameters
	ldr	r1, [r0, #C_SPACING]		@ spacing
	str	r1, [sp, #16]
	ldr.w	r10, [r0, #C_MASK]		@ r10 = rates of the decoder
	mov	r5, r9				@ r5 = time base index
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
	cmp	r2, #NRATES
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
	cmp	r5, r0				@ the time base now
	bls	22f
21:	mov	r1, r0				@ slowest usable time base
	movs	r0, #ST_SLOW
	b	.Ldc_pick_out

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
	movs	r0, #H_TIE
	str	r0, [sp, #12]
	b	25f
24:	str.w	r10, [sp, #4]
	str.w	r9, [sp, #8]
	movs	r0, #0
	str	r0, [sp, #12]
25:	add.w	r9, r9, #1
	cmp.w	r9, #NRATES
	blo	23b
	ldr	r0, [sp, #4]
	mvn	r1, #0x80000000			@ still the start value: no character anywhere
	cmp	r0, r1
	bne	26f
	movs	r0, #ST_DATA
	b	.Ldc_pick_out
26:	movs	r0, #ST_OK			@ found
	ldr	r1, [sp, #8]			@ the best rate
	ldr	r2, [sp, #12]			@ H_TIE
.Ldc_pick_out:
	add	sp, #28				@ drop the locals
	pop	{r5, r6, r8, r9, r10, r11, pc}
	.ltorg

	.p2align 2
	.global	dc_spacing_ns			@ the same table for the zoom view (zoom.s)
dc_spacing_ns:
.Ldc_spacing:					@ ns per sample, time base index 0..19 (one channel at 0..3)
	.word	4, 4, 4, 4, 8, 20, 40, 80, 200, 400
	.word	800, 2000, 4000, 8000, 20000, 40000, 80000, 200000, 400000, 800000
	.global	dc_bit_ns16
dc_bit_ns16:
.Ldc_bit:					@ bit time x 16 in ns, rates 0..20
	.word	53333333, 26666667, 13333333, 6666667, 3333333, 1666667, 833333, 512000
	.word	416667, 352035, 277778, 170667, 138889, 85333, 69444, 64000
	.word	32000, 10667, 5333, 2667, 1333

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
@ .Ldc_spb - r0 = rate 0..20, r1 = sample spacing in ns: r0 = samples per bit x 256. Changes r12.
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
@ .Ldc_uart - r0 = samples per bit x 256, r4 = block (C_FMT, C_RESYNC, C_BRKNS, C_MABNS, C_SPACING),
@ r7 = samples: the characters of bitmap A into DB_CHARS (128 at most). A character starts at a 0 bit
@ after a 1 bit whose bit-time centre is still 0; the first one, and the first after a framing error,
@ needs one character of 1 before it. A low of the break length is stored as a break (CF_BREAK, value
@ 1 = the mark after it is long enough). A stream without idle is joined by .Ldc_chain (C_RESYNC).
@ Output: r0 = characters, r1 = 8 per framing error + 4 per parity error, r2 = bit 0 something was
@ skipped at the start, bit 1 a character or break is cut by the end, bit 2 an idle of one character
@ ends the capture, bit 3 the stream was joined. Changes r3, r12; keeps r4..r11.
@ r5 index, r6 ones before it, r8 samples per bit, r9 format, r10 characters, r11 flags.
@ Locals: 0 idle needed, 4 score, 8 one character in samples x 256, 12 break length x 256 (0 none),
@ 16 mark after break x 256, 20 joining.
@ ----------------------------------------------------------------------------
	.thumb_func
.Ldc_uart:
	push	{r4, r5, r6, r8, r9, r10, r11, lr}
	sub	sp, #24
	mov	r8, r0				@ r8 = samples per bit
	addw	r3, r4, #DB_CTX			@ the parameters
	ldr.w	r9, [r3, #C_FMT]		@ r9 = format
	movs	r0, #1
	str	r0, [sp, #0]			@ idle wanted
	movs	r0, #0
	str	r0, [sp, #4]			@ no errors
	str	r0, [sp, #20]			@ not joining
	and	r0, r9, #FMT_BITS		@ data bits
	adds	r0, #2				@ start and stop
	tst.w	r9, #FMT_PAR
	it	ne
	addne	r0, #1				@ parity
	tst.w	r9, #FMT_STOP2
	it	ne
	addne	r0, #1				@ second stop
	mul	r0, r8, r0
	str	r0, [sp, #8]			@ one character
	ldr	r1, [r3, #C_BRKNS]		@ break setting
	movs	r2, #0				@ no break
	cmp	r1, #0
	beq	1f
	mov	r2, r0				@ one character of low
	cmp	r1, #1
	beq	1f
	lsls	r2, r1, #8			@ ns x 256
	ldr	r1, [r3, #C_SPACING]
	udiv	r2, r2, r1			@ samples x 256
1:	str	r2, [sp, #12]			@ break length
	ldr	r1, [r3, #C_MABNS]		@ mark after break in ns
	lsls	r1, r1, #8
	ldr	r2, [r3, #C_SPACING]
	udiv	r1, r1, r2
	str	r1, [sp, #16]			@ samples x 256
	movs	r5, #0				@ index
	movs	r6, #0				@ 1 bits before it
	mov.w	r10, #0				@ characters
	mov.w	r11, #0				@ flags
	ldr	r0, [r3, #C_RESYNC]		@ may a stream be joined?
	cmp	r0, #0
	beq.w	.Ldu_loop
	bl	.Ldc_longest			@ r0 = longest 1 run, r1 = longest 0 run
	ldr	r2, [sp, #8]
	cmp.w	r2, r0, lsl #8			@ an idle of one character?
	bls.w	.Ldu_loop			@ yes: the normal rule
	ldr	r2, [sp, #12]
	cmp	r2, #0				@ breaks wanted?
	beq	2f
	cmp.w	r2, r1, lsl #8			@ a break in the capture?
	bls.w	.Ldu_loop			@ yes: it gives the position
2:	movs	r0, #0				@ from the start
	bl	.Ldc_chain			@ the first start edge of a chain
	cmp	r0, r7				@ found?
	bhs.w	.Ldu_loop			@ no: the normal rule finds nothing
	mov	r5, r0				@ the first character found
	movs	r6, #1				@ a 1 bit precedes it
	movs	r0, #0
	str	r0, [sp, #0]			@ no idle wanted
	movs	r0, #1
	str	r0, [sp, #20]			@ joining
	mov.w	r11, #8				@ the position is unknown
.Ldu_loop:
	cmp	r5, r7
	bhs.w	.Ldu_end
	BIT	r0, r5, r3
	cmp	r0, #0
	beq	1f
	adds	r6, #1
	b.w	.Ldu_step
1:	cmp	r6, #0				@ a falling edge, or low from the first sample?
	bne	11f
	cmp	r5, #0
	bne.w	.Ldu_step			@ inside a low run
11:	ldr	r0, [sp, #12]			@ breaks wanted?
	cmp	r0, #0
	beq	15f
	mov	r2, r5				@ r2 = first sample after the low
12:	adds	r2, #1
	cmp	r2, r7
	bhs	13f
	BIT	r0, r2, r3
	cmp	r0, #0
	beq	12b
13:	sub.w	r0, r2, r5			@ low samples
	ldr	r1, [sp, #12]
	cmp.w	r1, r0, lsl #8
	bhi	15f				@ too short for a break
	mov	r1, r2				@ r1 = index in the mark
	movs	r3, #0				@ r3 = mark samples
14:	cmp	r1, r7
	bhs	141f
	BIT	r0, r1, r12
	cmp	r0, #0
	beq	141f
	adds	r1, #1
	adds	r3, #1
	b	14b
141:	ldr	r0, [sp, #16]
	movs	r1, #0				@ mark too short
	cmp.w	r0, r3, lsl #8
	it	ls
	movls	r1, #1				@ mark after break long enough
	cmp.w	r10, #MAXCHARS
	bhs	142f
	add.w	r0, r4, r10, lsl #2
	strb.w	r1, [r0, #DB_CHARS]		@ value: mark good
	movs	r1, #CF_BREAK
	strb.w	r1, [r0, #DB_CHARS + 1]		@ a break
	strh.w	r5, [r0, #DB_CHARS + 2]		@ where it starts
	add.w	r10, r10, #1
142:	mov	r5, r2				@ on after the low
	movs	r6, #0
	movs	r0, #0
	str	r0, [sp, #0]			@ a character may follow at once
	cmp	r5, r7
	blo.w	.Ldu_loop
	orr	r11, r11, #2			@ the break is cut by the end
	b.w	.Ldu_end
15:	cmp	r6, #0
	bne	2f
	orr	r11, r11, #1			@ low from the first sample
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
	tst.w	r9, #FMT_MSB
	beq	41f
	orr	r0, r12, r0, lsl #1		@ MSB first
	b	42f
41:	lsl.w	r12, r12, r1
	orr	r0, r0, r12			@ LSB first
42:	adds	r1, #1
	and	r12, r9, #FMT_BITS		@ data bits
	cmp	r1, r12
	blo	4b
	mov.w	lr, #0				@ lr = character flags
	tst.w	r9, #FMT_PAR
	beq	5f
	add	r2, r2, r8
	lsrs	r3, r2, #8
	cmp	r3, r7
	bhs.w	.Ldu_cut
	BIT	r1, r3, r12
	eor	r3, r0, r0, lsr #8
	eor	r3, r3, r3, lsr #4
	eor	r3, r3, r3, lsr #2
	eor	r3, r3, r3, lsr #1
	and	r3, r3, #1			@ 1 = odd number of ones
	tst.w	r9, #0x20			@ odd parity?
	it	ne
	eorne	r3, r3, #1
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
	beq	51f				@ the stop bit is 0
	tst.w	r9, #FMT_STOP2
	beq	6f
	add	r2, r2, r8			@ the second stop bit
	lsrs	r3, r2, #8
	cmp	r3, r7
	bhs.w	.Ldu_cut
	BIT	r1, r3, r12
	cmp	r1, #0
	bne	6f
51:	orr	lr, lr, #F_FRM
	ldr	r1, [sp, #4]
	adds	r1, #8
	str	r1, [sp, #4]
6:	ldr	r1, [sp, #8]
	cmp.w	r1, r6, lsl #8
	it	ls
	orrls	lr, lr, #CF_GAP
	cmp.w	r0, #0x100			@ data bit 8?
	it	hs
	orrhs	lr, lr, #CF_BIT8
	cmp.w	r10, #MAXCHARS
	bhs	7f
	add.w	r1, r4, r10, lsl #2
	strb.w	r0, [r1, #DB_CHARS]
	strb.w	lr, [r1, #DB_CHARS + 1]
	strh.w	r5, [r1, #DB_CHARS + 2]
	add.w	r10, r10, #1
7:	ubfx	r0, lr, #2, #1			@ idle needed after a framing error
	str	r0, [sp, #0]
	mov	r5, r3				@ on from the centre of the last stop bit
	movs	r6, #0
	cmp	r0, #0				@ framing error?
	beq.w	.Ldu_loop
	ldr	r0, [sp, #20]			@ in a joined stream: join again
	cmp	r0, #0
	beq.w	.Ldu_loop
	mov	r0, r5
	bl	.Ldc_chain
	cmp	r0, r7
	bhs.w	.Ldu_loop
	mov	r5, r0				@ the next chain
	movs	r6, #1
	movs	r0, #0
	str	r0, [sp, #0]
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
	add	sp, #24
	pop	{r4, r5, r6, r8, r9, r10, r11, pc}
	.ltorg

@ ----------------------------------------------------------------------------
@ .Ldc_chain - r0 = first index to look at, r4 = block, r7 = samples, r8 = samples per bit x 256,
@ r9 = format: the first start edge (1 then 0) from which 4 characters with good start and stop bits
@ follow each other without a pause (at the capture end: 2). Output: r0 = its index, r7 when there is
@ none. Keeps r4..r11.
@ r5 candidate, r6 character start x 256, r10 characters, r11 one character x 256.
@ Locals: 0 bits from the start bit to the first stop bit.
@ ----------------------------------------------------------------------------
	.thumb_func
.Ldc_chain:
	push	{r5, r6, r10, r11, lr}
	sub	sp, #12				@ sp 8-byte aligned
	mov	r5, r0				@ candidate
	cmp	r5, #0
	it	eq
	moveq	r5, #1				@ an edge needs a sample before it
	and	r0, r9, #FMT_BITS		@ data bits
	adds	r0, #1				@ after the start bit
	tst.w	r9, #FMT_PAR
	it	ne
	addne	r0, #1				@ parity
	str	r0, [sp, #0]			@ offset of the first stop bit
	adds	r0, #1				@ the stop bit
	tst.w	r9, #FMT_STOP2
	it	ne
	addne	r0, #1				@ second stop
	mul	r11, r8, r0			@ one character
.Ldk_next:
	cmp	r5, r7
	bhs.w	.Ldk_none
	sub.w	r1, r5, #1
	BIT	r0, r1, r3			@ the sample before
	cmp	r0, #0
	beq.w	.Ldk_fail
	BIT	r0, r5, r3			@ the sample
	cmp	r0, #0
	bne.w	.Ldk_fail
	lsls	r6, r5, #8			@ character start
	mov.w	r10, #0				@ none yet
.Ldk_char:
	add.w	r2, r6, r8, lsr #1		@ centre of the start bit
	lsrs	r1, r2, #8
	cmp	r1, r7
	bhs.w	.Ldk_end
	BIT	r0, r1, r3
	cmp	r0, #0
	bne.w	.Ldk_fail			@ no start bit
	ldr	r0, [sp, #0]
	mla	r2, r8, r0, r2			@ first stop bit
	lsrs	r1, r2, #8
	cmp	r1, r7
	bhs.w	.Ldk_end
	BIT	r0, r1, r3
	cmp	r0, #0
	beq.w	.Ldk_fail
	tst.w	r9, #FMT_STOP2
	beq	1f
	add	r2, r2, r8			@ second stop bit
	lsrs	r1, r2, #8
	cmp	r1, r7
	bhs.w	.Ldk_end
	BIT	r0, r1, r3
	cmp	r0, #0
	beq.w	.Ldk_fail
1:	add.w	r10, r10, #1			@ a good character
	cmp.w	r10, #4
	bhs.w	.Ldk_found
	add	r6, r6, r11			@ where the next one starts
	sub.w	r2, r6, r8, lsr #1
	lsrs	r2, r2, #8			@ half a bit before
	cmp	r2, r7
	bhs	.Ldk_end
	add.w	r12, r6, r8, lsr #1
	lsr.w	r12, r12, #8			@ half a bit after
2:	cmp	r2, r7
	bhs	.Ldk_end
	sub.w	r1, r2, #1
	BIT	r0, r1, r3
	cmp	r0, #0
	beq	3f
	BIT	r0, r2, r3
	cmp	r0, #0
	bne	3f
	lsls	r6, r2, #8			@ the next start edge
	b	.Ldk_char
3:	adds	r2, #1
	cmp	r2, r12
	bls	2b
	b	.Ldk_fail			@ a pause: not this chain
.Ldk_end:
	cmp.w	r10, #2				@ the capture ends: two are enough
	bhs	.Ldk_found
.Ldk_fail:
	adds	r5, #1
	b.w	.Ldk_next
.Ldk_found:
	mov	r0, r5
	b	.Ldk_out
.Ldk_none:
	mov	r0, r7
.Ldk_out:
	add	sp, #12
	pop	{r5, r6, r10, r11, pc}

@ ----------------------------------------------------------------------------
@ .Ldc_emit - r0 = record (16 bytes, word aligned), r8 = result: counted, and stored while fewer
@ than 9 are. Changes r1..r3.
@ ----------------------------------------------------------------------------
	.global	dc_emit
	.thumb_func
	.type	dc_emit, %function
dc_emit:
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
@ V/div (a Single capture's result stays). With the meter box shown (meterbox.s) the header starts
@ at row 3 and 6 telegram rows follow. Keeps r4..r11.
@ Frame: 0..15 draw arguments, 16..63 the line, 64 telegram rows. r5 = V4, r6 = end of the line, r7 = write position,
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
	bl	meterbox_shown			@ meterbox.s: the meter box takes the first three rows
	cmp	r0, #0
	ite	ne
	movne.w	r9, #3				@ first row under the box
	moveq.w	r9, #0				@ first row
	ite	ne
	movne	r0, #MAXREC - 3			@ telegram rows under the box
	moveq	r0, #MAXREC			@ telegram rows
	str	r0, [sp, #64]			@ kept for the "+n more" row
	ldr.w	r5, =V4
	movs	r0, #1
	strb.w	r0, [r5, #V4_DC_BUSY]		@ before the pointer is read: no free while drawing
	bl	.Ldl_start
	sub.w	r0, r11, #D_SPORT
	cmp	r0, #D_I3C - D_SPORT		@ a bus decoder?
	bhi.w	.Ldl_out			@ no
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
	bne	71f
	ldr.w	r0, =.Ldl_t_channel		@ the selected channel is off
	b.w	.Ldl_message
71:	cmp	r0, #ST_BOTH
	bne	72f
	ldr.w	r0, =.Ldl_t_both		@ both channels are needed
	b.w	.Ldl_message
72:	cmp	r0, #ST_NORESET
	bne	8f
	ldr.w	r0, =.Ldl_t_noreset		@ 1-Wire without a reset pulse
	b.w	.Ldl_message
8:	cmp	r0, #ST_SLOW
	bne	10f
	ldr.w	r0, =.Ldl_t_slow
	bl	.Ldl_str
	ldrb.w	r0, [r8, #R_TB]
	ldr.w	r1, =d_0804c988			@ time base texts
	ldr.w	r0, [r1, r0, lsl #2]
	b.w	.Ldl_message

10:	cmp.w	r11, #D_OWIRE			@ 1-Wire, SWD, I3C have no rate
	bhs	102f
	movs	r0, #' '
	bl	.Ldl_char
	ldrb.w	r0, [r8, #R_RATE]
	ldr.w	r1, =dc_rate_names
	ldr.w	r0, [r1, r0, lsl #2]
	bl	.Ldl_str
	cmp.w	r11, #D_UART			@ UART, RS-485 show their frame
	beq	101f
	cmp.w	r11, #D_RS485
	beq	101f
	cmp.w	r11, #D_MBRTU			@ and Modbus
	beq	101f
	cmp.w	r11, #D_MBASC
	bne	102f
101:	movs	r0, #' '
	bl	.Ldl_char
	ldrb.w	r0, [r8, #R_FMT]
	bl	.Ldl_frame
102:	ldrb.w	r4, [r8, #R_HFLAGS]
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
	ldr.w	r0, =.Ldl_t_pos			@ joined a stream: position unknown
	tst	r4, #H_POS
	it	ne
	blne	.Ldl_str
	ldr.w	r0, =.Ldl_t_clk			@ clock levels of one sample
	tst	r4, #H_CLK
	it	ne
	blne	.Ldl_str
	ldr.w	r0, =.Ldl_t_nobreak		@ DMX512 without a break
	tst	r4, #H_NOBREAK
	it	ne
	blne	.Ldl_str
	ldr.w	r0, =.Ldl_t_ground		@ M-Bus is not at earth: the probe ground joins it
	cmp.w	r11, #3
	it	eq
	bleq	.Ldl_str
	cmp.w	r11, #D_OWIRE			@ 1-Wire: what the time base can miss (R18)
	bne	112f
	ldrb.w	r1, [r8, #R_KEY]		@ time base index of the result
	ldr.w	r0, =.Ldl_t_ow2			@ 2 us per sample
	cmp	r1, #11
	it	eq
	bleq	.Ldl_str
	ldrb.w	r1, [r8, #R_KEY]
	ldr.w	r0, =.Ldl_t_ow4			@ 4 us per sample
	cmp	r1, #12
	it	eq
	bleq	.Ldl_str
112:	bl	.Ldl_draw

	mov.w	r10, #0
11:	ldrb.w	r0, [r8, #R_NREC]
	cmp	r10, r0
	bhs.w	.Ldl_out
	ldrb.w	r0, [r8, #R_NALL]
	ldr	r1, [sp, #64]			@ telegram rows on the screen
	cmp	r0, r1
	bls	12f
	subs	r1, #1				@ all but the last row
	cmp	r10, r1
	blo	12f
	sub.w	r4, r0, r1			@ "+n more" in the last row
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

@ ----------------------------------------------------------------------------
@ dl_frame - r0 = low byte of a format: "8N1" appended (data bits, parity, stop bits). Appends at r7.
@ Changes r0..r3.
@ ----------------------------------------------------------------------------
	.global	dl_frame
	.thumb_func
	.type	dl_frame, %function
dl_frame:
.Ldl_frame:
	push	{r4, lr}
	mov	r4, r0				@ r4 = format
	and	r0, r4, #FMT_BITS		@ data bits
	adds	r0, #'0'			@ as a digit
	bl	.Ldl_char
	movs	r0, #'N'			@ no parity
	tst	r4, #0x10
	it	ne
	movne	r0, #'E'			@ even
	tst	r4, #0x20
	it	ne
	movne	r0, #'O'			@ odd
	bl	.Ldl_char
	movs	r0, #'1'			@ one stop bit
	tst	r4, #FMT_STOP2
	it	ne
	movne	r0, #'2'			@ two
	bl	.Ldl_char
	pop	{r4, pc}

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
	.global	dl_char
	.thumb_func
	.type	dl_char, %function
dl_char:
.Ldl_char:
	cmp	r7, r6
	it	lo
	strblo.w	r0, [r7], #1
	bx	lr

@ .Ldl_str - r0 = text. Changes r0, r2.
	.global	dl_str
	.thumb_func
	.type	dl_str, %function
dl_str:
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
	.global	dl_hex
	.thumb_func
	.type	dl_hex, %function
dl_hex:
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
	.global	dl_byte
	.thumb_func
	.type	dl_byte, %function
dl_byte:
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
	.global	dl_dec
	.thumb_func
	.type	dl_dec, %function
dl_dec:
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
.Ldl_record:
	push	{r4, r5, r8, lr}
	mov	r4, r0
	ldrb	r0, [r4, #T_KIND]
	cmp	r0, #K_UART			@ a record of decode_uart.s or decode_chip.s?
	blo	11f
	cmp	r0, #K_OWRESET			@ the chip buses
	bhs	12f
	bl	dl_record_uart			@ UART, MIDI, DMX512, Modbus
	b.w	.Ldr_flags
12:	bl	dl_record_chip			@ 1-Wire, SWD, I3C
	b.w	.Ldr_flags
11:	cmp	r0, #K_SPORT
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
	ldr.w	r0, =.Ldl_t_lrc
	cmp	r1, #K_MBA			@ Modbus ASCII
	beq	2f
	ldr.w	r0, =.Ldl_t_crc
	cmp	r1, #K_SPORT
	beq	2f
	cmp	r1, #K_UART			@ Modbus RTU, 1-Wire ROM
	bhs	2f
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
	ldr.w	r0, =.Ldl_t_gap			@ Modbus RTU: a pause above 1.5 characters
	tst	r5, #F_GAP15
	it	ne
	blne	.Ldl_str
	pop	{r4, r5, r8, pc}
	.ltorg

@ ============================================================================
@ tables and texts
@ ============================================================================
	.p2align 2
.Ldl_names:	.word	.Ldl_n_sport, .Ldl_n_mbus, .Ldl_n_pb1, .Ldl_n_pbd, .Ldl_n_uart, .Ldl_n_485
		.word	.Ldl_n_midi, .Ldl_n_dmx, .Ldl_n_rtu, .Ldl_n_asc, .Ldl_n_owire, .Ldl_n_swd
		.word	.Ldl_n_i3c
	.global	dc_rate_names
dc_rate_names:	@ the rates of the table .Ldc_bit, also for the Tools menu (tools.s)
		.word	.Lr0, .Lr1, .Lr2, .Lr3, .Lr4, .Lr5, .Lr6, .Lr31
		.word	.Lr38, .Lr7, .Lr8, .Lr9, .Lr115, .Lr10, .Lr230, .Lr250
		.word	.Lr11, .Lr12, .Lr13, .Lr14, .Lr15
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
.Lr31:		.asciz	"31250"
.Lr38:		.asciz	"38400"
.Lr115:		.asciz	"115200"
.Lr230:		.asciz	"230400"
.Lr250:		.asciz	"250000"
.Ldl_n_uart:	.asciz	"UART"
.Ldl_n_485:	.asciz	"RS485"
.Ldl_n_midi:	.asciz	"MIDI"
.Ldl_n_dmx:	.asciz	"DMX"
.Ldl_n_rtu:	.asciz	"MB RTU"
.Ldl_n_asc:	.asciz	"MB ASC"
.Ldl_n_owire:	.asciz	"1-Wire"
.Ldl_n_swd:	.asciz	"SWD"
.Ldl_n_i3c:	.asciz	"I3C"
.Ldl_t_noreset:	.asciz	" no reset"
.Ldl_t_ow2:	.asciz	" low pulses under 2 us can be missed"
.Ldl_t_ow4:	.asciz	" low pulses under 4 us can be missed"
.Ldl_t_pos:	.asciz	" pos?"
.Ldl_t_clk:	.asciz	" clk?"
.Ldl_t_nobreak:	.asciz	" no break"
.Ldl_t_lrc:	.asciz	" LRC!"
.Ldl_t_gap:	.asciz	" gap!"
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
