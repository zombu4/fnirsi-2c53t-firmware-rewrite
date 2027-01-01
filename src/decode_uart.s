@ decode_uart.s - the message layers above the character layer of src/decode.s (design r5.6, R12, R17):
@ UART and RS-485 rows, MIDI 1.0, DMX512 (ANSI E1.11), Modbus RTU and Modbus ASCII (Modbus over serial
@ line V1.02, application protocol V1.1b3), and the text of their records.
@ Part of the FNIRSI 2C53T firmware rewrite (hand-written Thumb-2 assembly).
@
@ Input (osc task): the characters of DB_CHARS (u8 value, u8 flags, u16 sample of the start bit), their
@ count in r10.  Output: 16-byte records through dc_emit into the result r8.

	.syntax unified
	.arch armv7e-m
	.fpu fpv4-sp-d16
	.thumb

	.include "src/parts/reserved_ram.inc"
	.include "src/parts/tools.inc"
	.include "src/parts/decode.inc"

	.section .text.decode_uart,"ax",%progbits
	.p2align 2

@ ----------------------------------------------------------------------------
@ dc_message - osc task: r4 = block, r6 = decoder 6..11, r7 = samples, r8 = result, r10 = characters.
@ Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	dc_message
	.thumb_func
	.type	dc_message, %function
dc_message:
	cmp	r6, #D_MIDI			@ MIDI?
	beq.w	du_midi
	cmp	r6, #D_DMX			@ DMX512?
	beq.w	du_dmx
	cmp	r6, #D_MBRTU			@ Modbus RTU?
	beq.w	du_rtu
	cmp	r6, #D_MBASC			@ Modbus ASCII?
	beq.w	du_ascii
	b.w	du_uart				@ UART, RS-485

@ ----------------------------------------------------------------------------
@ du_new - r0 = record (16 bytes, word aligned), r1 = kind: zeroed, kind set. Leaf; changes r2.
@ ----------------------------------------------------------------------------
	.thumb_func
du_new:
	movs	r2, #0				@ zero
	str	r2, [r0, #0]
	str	r2, [r0, #4]
	str	r2, [r0, #8]
	str	r2, [r0, #12]
	strb	r1, [r0, #T_KIND]		@ the kind
	bx	lr

@ ----------------------------------------------------------------------------
@ du_char - r0 = character number: r0 = value, r1 = flags, r2 = sample of its start bit. Leaf.
@ ----------------------------------------------------------------------------
	.thumb_func
du_char:
	add.w	r3, r4, r0, lsl #2		@ its entry
	ldrb.w	r0, [r3, #DB_CHARS]		@ value
	ldrb.w	r1, [r3, #DB_CHARS + 1]		@ flags
	ldrh.w	r2, [r3, #DB_CHARS + 2]		@ sample
	bx	lr

@ ============================================================================
@ UART and RS-485: rows of 8 characters, each break on its own row
@ Frame: [sp] the record, [sp,#16] value and flags of the character.
@ ============================================================================
	.thumb_func
du_uart:
	push	{r4, r5, r6, r7, r9, r10, r11, lr}
	sub	sp, #24				@ sp 8-byte aligned
	mov.w	r9, #0				@ r9 = character
	mov.w	r11, #0				@ r11 = characters in the row
1:	cmp	r9, r10
	bhs.w	8f
	mov	r0, r9
	bl	du_char				@ r0 value, r1 flags
	add.w	r9, r9, #1
	mov	r5, r0				@ r5 = value
	mov	r6, r1				@ r6 = flags
	tst	r6, #CF_BREAK
	beq	3f
	cmp.w	r11, #0				@ a break ends the row
	beq	2f
	mov	r0, sp
	bl	dc_emit
	mov.w	r11, #0
2:	mov	r0, sp
	movs	r1, #K_BREAK
	bl	du_new
	mov	r0, sp
	bl	dc_emit
	b	1b
3:	cmp.w	r11, #0				@ a new row?
	bne	4f
	mov	r0, sp
	movs	r1, #K_UART
	bl	du_new
4:	add.w	r0, sp, #T_D			@ the values
	strb.w	r5, [r0, r11]
	movs	r1, #1
	lsl.w	r1, r1, r11			@ bit of this character
	tst	r6, #F_PAR
	beq	5f
	ldrb.w	r0, [sp, #T_D + 8]		@ parity mask
	orrs	r0, r1
	strb.w	r0, [sp, #T_D + 8]
5:	tst	r6, #F_FRM
	beq	6f
	ldrb.w	r0, [sp, #T_D + 9]		@ framing mask
	orrs	r0, r1
	strb.w	r0, [sp, #T_D + 9]
6:	tst	r6, #CF_BIT8
	beq	7f
	ldrb.w	r0, [sp, #T_D + 10]		@ bit 8 mask
	orrs	r0, r1
	strb.w	r0, [sp, #T_D + 10]
7:	ldrb.w	r0, [sp, #T_FLAGS]
	and	r1, r6, #F_PAR | F_FRM
	orrs	r0, r1
	strb.w	r0, [sp, #T_FLAGS]
	add.w	r11, r11, #1
	strb.w	r11, [sp, #T_N]
	cmp.w	r11, #8				@ row full?
	blo.w	1b
	mov	r0, sp
	bl	dc_emit
	mov.w	r11, #0
	b.w	1b
8:	cmp.w	r11, #0				@ the last row
	beq	9f
	mov	r0, sp
	bl	dc_emit
9:	add	sp, #24
	pop	{r4, r5, r6, r7, r9, r10, r11, pc}

@ ============================================================================
@ MIDI 1.0: status bytes 80..FF, data bytes 00..7F, running status for channel messages, real time
@ F8..FF between any two bytes, system exclusive F0 .. F7 (or any other status byte).
@ r5 running status (0 none), r6 data bytes wanted, r9 character, r11 state: 0 none, 1 message open,
@ 2 system exclusive, 3 data bytes without a status.
@ Frame: [sp] the open record, [sp,#16] a record for real time and breaks, [sp,#32] the errors of the
@ byte in hand.
@ ============================================================================
	.thumb_func
du_midi:
	push	{r4, r5, r6, r7, r9, r10, r11, lr}
	sub	sp, #40				@ sp 8-byte aligned
	movs	r5, #0				@ no running status
	movs	r6, #0
	mov.w	r9, #0
	mov.w	r11, #0				@ nothing open
.Lmi_loop:
	cmp	r9, r10
	bhs.w	.Lmi_end
	mov	r0, r9
	bl	du_char				@ r0 value, r1 flags
	add.w	r9, r9, #1
	mov	r7, r0				@ r7 = value
	and	r0, r1, #F_PAR | F_FRM		@ errors of this byte
	str	r0, [sp, #32]			@ kept (r4 stays the block)
	tst	r1, #CF_BREAK
	beq	2f
	cmp.w	r11, #0				@ a break ends what is open
	beq	1f
	bl	du_midi_cut
1:	add	r0, sp, #16
	movs	r1, #K_BREAK
	bl	du_new
	add	r0, sp, #16
	bl	dc_emit
	movs	r5, #0
	mov.w	r11, #0
	b	10f
2:	cmp	r7, #0xF8			@ real time: on its own row, changes nothing
	blo	3f
	add	r0, sp, #16
	movs	r1, #K_MIDI
	bl	du_new
	strb.w	r7, [sp, #16 + T_D]		@ the status byte
	ldr	r0, [sp, #32]			@ its errors
	strb.w	r0, [sp, #16 + T_FLAGS]
	add	r0, sp, #16
	bl	dc_emit
	b	10f
3:	cmp	r7, #0x80			@ a status byte?
	blo.w	.Lmi_data
	cmp.w	r11, #0
	beq	6f
	cmp.w	r11, #1				@ an open message is cut by a status byte
	bne	4f
	bl	du_midi_cut
	b	6f
4:	mov	r0, sp				@ system exclusive, or data without status: ends
	bl	dc_emit
	cmp.w	r11, #2
	bne	6f
	cmp	r7, #0xF7			@ its own end byte
	bne	6f
	mov.w	r11, #0
	b	10f
6:	mov.w	r11, #0
	cmp	r7, #0xF0			@ system exclusive?
	bne	7f
	movs	r5, #0
	mov	r0, sp
	movs	r1, #K_SYSEX
	bl	du_new
	ldr	r0, [sp, #32]			@ errors of the F0
	strb.w	r0, [sp, #T_FLAGS]
	mov.w	r11, #2
	b	10f
7:	mov	r0, sp
	movs	r1, #K_MIDI
	bl	du_new
	strb.w	r7, [sp, #T_D]
	ldr	r0, [sp, #32]			@ errors of the status byte
	strb.w	r0, [sp, #T_FLAGS]
	cmp	r7, #0xF0
	bhs	8f
	mov	r5, r7				@ channel message: running status
	b	9f
8:	movs	r5, #0				@ system common ends running status
9:	mov	r0, r7
	bl	du_midi_wants			@ r0 = data bytes
	mov	r6, r0
	cmp	r6, #0
	beq	91f
	mov.w	r11, #1
	b	10f
91:	mov	r0, sp
	bl	dc_emit
10:	b.w	.Lmi_loop

.Lmi_data:
	cmp.w	r11, #2				@ system exclusive data
	bne	2f
	ldrh.w	r0, [sp, #T_LEN]		@ length low byte and stored count
	uxtb	r1, r0
	adds	r1, #1
	cmp	r1, #255
	it	hi
	movhi	r1, #255
	strb.w	r1, [sp, #T_LEN]
	ldrb.w	r1, [sp, #T_N]
	cmp	r1, #12
	bhs	1f
	add.w	r0, sp, #T_D
	strb	r7, [r0, r1]
	adds	r1, #1
	strb.w	r1, [sp, #T_N]
1:	ldrb.w	r0, [sp, #T_FLAGS]
	ldr	r1, [sp, #32]			@ errors of this byte
	orrs	r0, r1
	strb.w	r0, [sp, #T_FLAGS]
	b.w	.Lmi_loop
2:	cmp.w	r11, #3				@ data without a status
	beq	5f
	cmp.w	r11, #1
	beq	4f
	cmp	r5, #0				@ running status?
	beq	3f
	mov	r0, sp
	movs	r1, #K_MIDI
	bl	du_new
	strb.w	r5, [sp, #T_D]
	mov	r0, r5
	bl	du_midi_wants
	mov	r6, r0
	mov.w	r11, #1
	b	4f
3:	mov	r0, sp
	movs	r1, #K_MIDI			@ status 0: no status byte seen
	bl	du_new
	mov.w	r11, #3
	b	5f
4:	ldrb.w	r0, [sp, #T_N]			@ a data byte of the open message
	add.w	r1, sp, #T_D + 1
	strb	r7, [r1, r0]
	adds	r0, #1
	strb.w	r0, [sp, #T_N]
	ldrb.w	r1, [sp, #T_FLAGS]
	ldr	r2, [sp, #32]			@ errors of this byte
	orrs	r1, r2
	strb.w	r1, [sp, #T_FLAGS]
	cmp	r0, r6
	blo.w	.Lmi_loop
	mov	r0, sp
	bl	dc_emit
	mov.w	r11, #0
	b.w	.Lmi_loop
5:	ldrb.w	r0, [sp, #T_N]			@ another byte without status
	adds	r0, #1
	strb.w	r0, [sp, #T_N]
	cmp	r0, #8
	blo.w	.Lmi_loop
	mov	r0, sp
	bl	dc_emit
	mov.w	r11, #0
	b.w	.Lmi_loop

.Lmi_end:
	cmp.w	r11, #0
	beq	9f
	cmp.w	r11, #3				@ bytes without status are complete rows
	beq	1f
	ldrb.w	r0, [sp, #T_FLAGS]		@ a message or system exclusive without its end
	orr	r0, r0, #F_CUT
	strb.w	r0, [sp, #T_FLAGS]
1:	mov	r0, sp
	bl	dc_emit
9:	add	sp, #40				@ drop the frame
	pop	{r4, r5, r6, r7, r9, r10, r11, pc}

@ du_midi_cut - the open record of du_midi (its frame): marked cut and emitted. Changes r0..r3.
	.thumb_func
du_midi_cut:
	push	{r4, lr}
	ldrb.w	r0, [sp, #8 + T_FLAGS]		@ the caller's record, 8 bytes pushed
	orr	r0, r0, #F_CUT
	strb.w	r0, [sp, #8 + T_FLAGS]
	add	r0, sp, #8
	bl	dc_emit
	pop	{r4, pc}

@ du_midi_wants - r0 = status byte 80..F7: r0 = data bytes of the message. Leaf; changes r1.
	.thumb_func
du_midi_wants:
	cmp	r0, #0xF0
	bhs	2f
	and	r1, r0, #0xE0			@ C0..DF: program change, channel pressure
	movs	r0, #2
	cmp	r1, #0xC0
	it	eq
	moveq	r0, #1
	bx	lr
2:	subs	r0, #0xF1			@ system common
	cmp	r0, #2				@ F1..F3
	bhi	3f
	adr.w	r1, .Lmi_common
	ldrb	r0, [r1, r0]
	bx	lr
3:	movs	r0, #0
	bx	lr
.Lmi_common:					@ F1 time code, F2 song position, F3 song select
	.byte	1, 2, 1, 0
	.p2align 2

@ ============================================================================
@ DMX512: break, mark after break, start code (slot 0), slots 1.. in rows of 6
@ r5 slot of the next value (0 unknown), r6 state: 1 start code next, r9 character, r11 values in row.
@ Frame: [sp] the record.
@ ============================================================================
	.thumb_func
du_dmx:
	push	{r4, r5, r6, r7, r9, r10, r11, lr}
	sub	sp, #24				@ sp 8-byte aligned
	movs	r5, #0				@ no slot numbers yet
	movs	r6, #0
	mov.w	r11, #0
	mov.w	r9, #0				@ look for the first break
1:	cmp	r9, r10
	bhs	2f
	mov	r0, r9
	bl	du_char
	tst	r1, #CF_BREAK
	bne	3f
	add.w	r9, r9, #1
	b	1b
2:	ldrb.w	r0, [r8, #R_HFLAGS]		@ none: every value, without numbers
	orr	r0, r0, #H_NOBREAK
	strb.w	r0, [r8, #R_HFLAGS]
	mov.w	r9, #0
	b	.Lmx_loop
3:	cmp.w	r9, #0				@ values before the first break are skipped
	beq	.Lmx_loop
	ldrb.w	r0, [r8, #R_HFLAGS]
	orr	r0, r0, #H_HEAD
	strb.w	r0, [r8, #R_HFLAGS]
.Lmx_loop:
	cmp	r9, r10
	bhs.w	.Lmx_end
	mov	r0, r9
	bl	du_char				@ r0 value, r1 flags
	add.w	r9, r9, #1
	mov	r7, r0				@ r7 = value
	str	r1, [sp, #16]			@ flags (r4 stays the block)
	tst	r1, #CF_BREAK
	beq	3f
	cmp.w	r11, #0
	beq	1f
	mov	r0, sp
	bl	dc_emit
	mov.w	r11, #0
1:	mov	r0, sp
	movs	r1, #K_BREAK
	bl	du_new
	cmp	r7, #0				@ mark after break below 8 us?
	bne	2f
	movs	r0, #F_BAD
	strb.w	r0, [sp, #T_FLAGS]
	mov	r0, sp
	bl	dc_emit
	movs	r5, #0				@ no break accepted: no slot numbers
	movs	r6, #0				@ and no start code
	b	.Lmx_loop
2:	mov	r0, sp
	bl	dc_emit
	movs	r6, #1				@ the start code follows
	b	.Lmx_loop
3:	ldr	r0, [sp, #16]			@ flags
	and	r0, r0, #F_PAR | F_FRM		@ errors
	str	r0, [sp, #16]
	cmp	r6, #1
	bne	4f
	mov	r0, sp
	movs	r1, #K_DMXSC
	bl	du_new
	strb.w	r7, [sp, #T_D]
	ldr	r0, [sp, #16]			@ errors
	strb.w	r0, [sp, #T_FLAGS]
	mov	r0, sp
	bl	dc_emit
	movs	r6, #0
	movs	r5, #1				@ slot 1 next
	ldr	r0, [sp, #16]
	tst	r0, #F_FRM
	it	ne
	movne	r5, #0				@ position lost
	b	.Lmx_loop
4:	cmp.w	r11, #0
	bne	5f
	mov	r0, sp
	movs	r1, #K_DMXSL
	bl	du_new
	strh.w	r5, [sp, #T_D]			@ first slot of the row
5:	add.w	r0, sp, #T_D + 2
	strb.w	r7, [r0, r11]
	add.w	r11, r11, #1
	strb.w	r11, [sp, #T_N]
	ldrb.w	r0, [sp, #T_FLAGS]
	ldr	r1, [sp, #16]			@ errors
	orrs	r0, r1
	strb.w	r0, [sp, #T_FLAGS]
	cmp	r5, #0
	it	ne
	addne	r5, #1
	tst	r1, #F_FRM			@ a bad stop bit: the numbering is lost
	beq	6f
	movs	r5, #0
	b	7f
6:	cmp.w	r11, #6
	blo.w	.Lmx_loop
7:	mov	r0, sp
	bl	dc_emit
	mov.w	r11, #0
	b.w	.Lmx_loop
.Lmx_end:
	cmp.w	r11, #0
	beq	9f
	mov	r0, sp
	bl	dc_emit
9:	add	sp, #24
	pop	{r4, r5, r6, r7, r9, r10, r11, pc}

@ ============================================================================
@ Modbus RTU: a pause of 3.5 characters ends a frame, above 1.5 characters inside one is marked; above
@ 19200 bit/s the limits are 750 us and 1.750 ms.  Frame: address, function, data, CRC-16 (polynomial
@ 0xA001 reflected, start 0xFFFF, low byte first).
@ r5 first character of the frame, r6 flags of the frame, r9 next character, r11 sample spacing.
@ Frame: [sp] record, [sp,#16] one character in ns, [sp,#20] 1.5 limit, [sp,#24] 3.5 limit,
@ [sp,#28] bit 0 the start, bit 1 the end of the frame is seen, [sp,#32] samples of the capture.
@ ============================================================================
	.thumb_func
du_rtu:
	push	{r4, r5, r6, r7, r9, r10, r11, lr}
	sub	sp, #40				@ sp 8-byte aligned
	str	r7, [sp, #32]			@ samples (r7 is reused below)
	addw	r0, r4, #DB_CTX
	ldr	r11, [r0, #C_SPACING]		@ ns per sample
	ldr	r1, [r0, #C_FMT]		@ format
	and	r2, r1, #FMT_BITS
	adds	r2, #2				@ start, stop
	tst	r1, #FMT_PAR
	it	ne
	addne	r2, #1
	tst	r1, #FMT_STOP2
	it	ne
	addne	r2, #1				@ r2 = bits of a character
	ldrb.w	r3, [r8, #R_RATE]
	ldr	r1, =dc_bit_ns16
	ldr.w	r1, [r1, r3, lsl #2]		@ bit time x 16
	mul	r1, r1, r2
	lsrs	r1, r1, #4			@ one character in ns
	str	r1, [sp, #16]
	cmp	r3, #RATE_19200
	bhi	1f
	add.w	r0, r1, r1, lsr #1		@ 1.5 characters
	str	r0, [sp, #20]
	add.w	r0, r1, r1, lsl #1		@ 3 x
	add.w	r0, r0, r1, lsr #1		@ 3.5 characters
	str	r0, [sp, #24]
	b	2f
1:	ldr	r0, =750000			@ fixed above 19200
	str	r0, [sp, #20]
	ldr	r0, =1750000
	str	r0, [sp, #24]
2:	mov.w	r9, #0
.Lrt_frame:
	cmp	r9, r10
	bhs.w	.Lrt_end
	mov	r0, r9
	bl	du_char				@ r0 value, r1 flags, r2 sample
	tst	r1, #CF_BREAK
	beq	1f
	mov	r0, sp
	movs	r1, #K_BREAK
	bl	du_new
	mov	r0, sp
	bl	dc_emit
	add.w	r9, r9, #1
	b	.Lrt_frame
1:	mov	r5, r9				@ first character
	movs	r6, #0				@ flags
	movs	r0, #3				@ start and end seen
	str	r0, [sp, #28]
	cmp.w	r9, #0				@ the first of the capture: pause before it seen?
	bne	2f
	mul	r2, r2, r11			@ ns from the capture start
	ldr	r0, [sp, #24]
	cmp	r2, r0
	bhs	2f
	movs	r0, #2
	str	r0, [sp, #28]
2:	mov	r0, r9				@ collect the characters
	bl	du_char
	and	r0, r1, #F_PAR | F_FRM
	orrs	r6, r0
	mov	r7, r2				@ r7 = its sample
	add.w	r9, r9, #1
	cmp	r9, r10
	bhs	4f
	mov	r0, r9
	bl	du_char
	tst	r1, #CF_BREAK
	bne	5f
	subs	r2, r2, r7
	mul	r2, r2, r11			@ start to start in ns
	ldr	r0, [sp, #16]
	subs	r2, r2, r0			@ pause
	it	mi
	movmi	r2, #0
	ldr	r0, [sp, #24]
	cmp	r2, r0				@ 3.5 characters: the frame ended
	bhs	5f
	ldr	r0, [sp, #20]
	cmp	r2, r0
	it	hi
	orrhi	r6, r6, #F_GAP15
	b	2b
4:	ldr	r0, [sp, #32]			@ capture ends: pause after the last character seen?
	subs	r0, r0, r7			@ samples from its start
	mul	r0, r0, r11			@ in ns
	ldr	r1, [sp, #16]			@ less the character itself
	subs	r0, r0, r1
	ldr	r1, [sp, #24]			@ 3.5 characters
	cmp	r0, r1
	bge	5f				@ the end is seen
	ldr	r0, [sp, #28]
	bic	r0, r0, #2			@ not seen
	str	r0, [sp, #28]
5:	bl	du_rtu_emit			@ characters r5 .. r9 - 1
	b.w	.Lrt_frame
.Lrt_end:
	add	sp, #40				@ drop the frame
	pop	{r4, r5, r6, r7, r9, r10, r11, pc}
	.ltorg

@ du_rtu_emit - the frame of characters r5 .. r9 - 1 with flags r6, du_rtu's frame (8 bytes pushed
@ here). Changes r0..r3, r12; keeps r4, r5, r7, r9..r11.
	.thumb_func
du_rtu_emit:
	push	{r7, lr}
	add	r0, sp, #8			@ the record
	movs	r1, #K_MB
	bl	du_new
	sub.w	r7, r9, r5			@ r7 = characters
	mov	r0, r5
	bl	du_char
	strb.w	r0, [sp, #8 + T_D]		@ address
	cmp	r7, #2
	blo	1f
	add.w	r0, r5, #1
	bl	du_char
	strb.w	r0, [sp, #8 + T_D + 1]		@ function
1:	cmp	r7, #4				@ address, function, CRC at least
	bhs	2f
	ldr	r0, [sp, #8 + 28]
	cmp	r0, #3				@ both ends seen?
	ite	eq
	orreq	r6, r6, #F_BAD			@ too short
	orrne	r6, r6, #F_CUT
	strb.w	r6, [sp, #8 + T_FLAGS]
	add	r0, sp, #8
	bl	dc_emit
	pop	{r7, pc}
2:	sub.w	r0, r7, #4
	strb.w	r0, [sp, #8 + T_LEN]		@ data bytes
	movw	r12, #0xFFFF			@ CRC
	mov	r7, r5				@ r7 = character
3:	add.w	r0, r7, #2
	cmp	r0, r9
	bhs	5f
	mov	r0, r7
	bl	du_char
	eor	r12, r12, r0
	movs	r1, #8
4:	lsrs.w	r12, r12, #1
	it	cs
	eorcs	r12, r12, #0xA000
	it	cs
	eorcs	r12, r12, #0x0001
	subs	r1, #1
	bne	4b
	adds	r7, #1
	b	3b
5:	strh.w	r12, [sp, #8 + T_D + 4]		@ computed
	mov	r0, r7
	bl	du_char				@ low byte first
	mov	r3, r0
	add.w	r0, r7, #1
	push	{r3, r12}
	bl	du_char
	pop	{r3, r12}
	orr	r3, r3, r0, lsl #8
	strh.w	r3, [sp, #8 + T_D + 2]		@ received
	cmp	r3, r12
	beq	7f
	ldr	r0, [sp, #8 + 28]
	cmp	r0, #3				@ both ends seen?
	ite	eq
	orreq	r6, r6, #F_CHK			@ wrong CRC
	orrne	r6, r6, #F_CUT			@ cut by the capture
7:	strb.w	r6, [sp, #8 + T_FLAGS]
	add	r0, sp, #8
	bl	dc_emit
	ldrb.w	r0, [sp, #8 + T_D + 1]		@ function
	ldrb.w	r7, [sp, #8 + T_LEN]		@ data bytes
	cmp	r7, #0
	beq	9f
	tst	r0, #0x80			@ exception response?
	beq	8f
	add	r0, sp, #8
	movs	r1, #K_MBEXC
	bl	du_new
	add.w	r0, r5, #2
	bl	du_char
	strb.w	r0, [sp, #8 + T_D]
	add	r0, sp, #8
	bl	dc_emit
	b	9f
8:	add	r0, sp, #8
	movs	r1, #K_MBDATA
	bl	du_new
	strb.w	r7, [sp, #8 + T_LEN]
	cmp	r7, #10				@ the first 10 are kept
	it	hi
	movhi	r7, #10
	strb.w	r7, [sp, #8 + T_N]
	movs	r3, #0
81:	cmp	r3, r7
	bhs	82f
	add.w	r0, r5, r3
	adds	r0, #2
	push	{r3, r7}
	bl	du_char
	pop	{r3, r7}
	add.w	r1, sp, #8 + T_D
	strb	r0, [r1, r3]
	adds	r3, #1
	b	81b
82:	add	r0, sp, #8
	bl	dc_emit
9:	pop	{r7, pc}

@ ============================================================================
@ Modbus ASCII: ':' pairs of hexadecimal characters (0-9, A-F) CR LF; LRC = the two's complement of
@ the byte sum of address, function and data.
@ r5 bytes, r6 flags, r7 pending high digit (-1 none), r9 character, r10 characters, r11 sum.
@ Frame: [sp] record, [sp,#16] the first 12 bytes, [sp,#28] last byte, [sp,#32] 1 = inside a frame.
@ ============================================================================
	.thumb_func
du_ascii:
	push	{r4, r5, r6, r7, r9, r10, r11, lr}
	sub	sp, #40				@ sp 8-byte aligned
	movs	r0, #0
	str	r0, [sp, #32]			@ outside a frame
	mov.w	r9, #0
.Las_loop:
	cmp	r9, r10
	bhs.w	.Las_end
	mov	r0, r9
	bl	du_char				@ r0 value, r1 flags
	add.w	r9, r9, #1
	cmp	r0, #':'
	bne	2f
	ldr	r2, [sp, #32]
	cmp	r2, #0				@ a ':' inside a frame: the first one is incomplete
	beq	1f
	orr	r6, r6, #F_CUT
	bl	du_asc_emit
	sub.w	r0, r9, #1			@ read the ':' again
	bl	du_char				@ r1 = its flags
1:	movs	r5, #0
	and	r6, r1, #F_PAR | F_FRM
	mov.w	r7, #-1
	mov.w	r11, #0
	movs	r2, #1
	str	r2, [sp, #32]
	b	.Las_loop
2:	ldr	r2, [sp, #32]
	cmp	r2, #0				@ outside: waiting for ':'
	beq	.Las_loop
	and	r2, r1, #F_PAR | F_FRM
	orrs	r6, r2
	cmp	r0, #13				@ CR: LF must follow
	bne	4f
	cmp	r9, r10
	bhs	25f
	mov	r0, r9
	bl	du_char
	cmp	r0, #10
	bne	3f
	add.w	r9, r9, #1
	and	r2, r1, #F_PAR | F_FRM		@ errors of the LF
	orrs	r6, r2				@ belong to the frame
	b	31f
25:	orr	r6, r6, #F_CUT			@ the LF is not in the capture
	b	31f
3:	orr	r6, r6, #F_BAD
31:	bl	du_asc_emit
	movs	r0, #0
	str	r0, [sp, #32]
	b	.Las_loop
4:	sub.w	r2, r0, #'0'			@ a hexadecimal digit?
	cmp	r2, #9
	bls	5f
	sub.w	r2, r0, #'A'
	cmp	r2, #5
	bhi	7f
	adds	r2, #10
5:	cmp.w	r7, #-1				@ first digit of the byte?
	bne	6f
	mov	r7, r2
	b	.Las_loop
6:	orr	r2, r2, r7, lsl #4		@ the byte
	mov.w	r7, #-1
	cmp	r5, #12
	bhs	61f
	add	r0, sp, #16
	strb	r2, [r0, r5]
61:	add	r11, r11, r2
	str	r2, [sp, #28]			@ last byte
	cmp	r5, #255
	it	lo
	addlo	r5, #1
	b	.Las_loop
7:	orr	r6, r6, #F_BAD			@ not allowed in a frame
	b	.Las_loop
.Las_end:
	ldr	r0, [sp, #32]
	cmp	r0, #0
	beq	9f
	orr	r6, r6, #F_CUT
	bl	du_asc_emit
9:	add	sp, #40
	pop	{r4, r5, r6, r7, r9, r10, r11, pc}

@ du_asc_emit - the frame collected by du_ascii (its registers and stack, 8 bytes pushed here).
@ Changes r0..r3, r12; keeps r4..r11.
	.thumb_func
du_asc_emit:
	push	{r4, lr}
	add	r0, sp, #8			@ the record
	movs	r1, #K_MBA
	bl	du_new
	cmp.w	r7, #-1				@ a single digit left over
	beq	1f
	tst	r6, #F_CUT
	it	eq
	orreq	r6, r6, #F_BAD
1:	cmp	r5, #1
	blo	2f
	ldrb.w	r0, [sp, #8 + 16]
	strb.w	r0, [sp, #8 + T_D]		@ address
	cmp	r5, #2
	blo	2f
	ldrb.w	r0, [sp, #8 + 17]
	strb.w	r0, [sp, #8 + T_D + 1]		@ function
2:	movs	r4, #0				@ r4 = data bytes
	cmp	r5, #3				@ address, function, LRC at least
	bhs	3f
	tst	r6, #F_CUT
	it	eq
	orreq	r6, r6, #F_BAD
	b	5f
3:	sub.w	r4, r5, #3
	strb.w	r4, [sp, #8 + T_LEN]
	ldr	r0, [sp, #8 + 28]		@ last byte: the LRC sent
	strb.w	r0, [sp, #8 + T_D + 2]
	sub.w	r1, r0, r11			@ -(sum - LRC)
	uxtb	r1, r1
	strb.w	r1, [sp, #8 + T_D + 4]
	cmp	r0, r1
	beq	5f
	tst	r6, #F_CUT			@ a cut frame has no LRC of its own
	it	eq
	orreq	r6, r6, #F_CHK
5:	strb.w	r6, [sp, #8 + T_FLAGS]
	add	r0, sp, #8
	bl	dc_emit
	cmp	r4, #0
	beq	9f
	ldrb.w	r0, [sp, #8 + T_D + 1]
	tst	r0, #0x80			@ exception response?
	beq	6f
	add	r0, sp, #8
	movs	r1, #K_MBEXC
	bl	du_new
	ldrb.w	r0, [sp, #8 + 18]
	strb.w	r0, [sp, #8 + T_D]
	add	r0, sp, #8
	bl	dc_emit
	b	9f
6:	add	r0, sp, #8
	movs	r1, #K_MBDATA
	bl	du_new
	strb.w	r4, [sp, #8 + T_LEN]
	cmp	r4, #10
	it	hi
	movhi	r4, #10
	strb.w	r4, [sp, #8 + T_N]
	movs	r3, #0
7:	add.w	r0, sp, #8 + 18			@ data begins at the third byte
	ldrb	r1, [r0, r3]
	add.w	r0, sp, #8 + T_D
	strb	r1, [r0, r3]
	adds	r3, #1
	cmp	r3, r4
	blo	7b
	add	r0, sp, #8
	bl	dc_emit
9:	pop	{r4, pc}
	.ltorg

@ ============================================================================
@ display task
@ ============================================================================

@ ----------------------------------------------------------------------------
@ dl_record_uart - r4 = record of kind K_UART..K_MBEXC: its text appended (dl_*, decode.s: r6 = end of
@ the line, r7 = write position). Keeps r4, r5, r8..r11.
@ ----------------------------------------------------------------------------
	.global	dl_record_uart
	.thumb_func
	.type	dl_record_uart, %function
dl_record_uart:
	push	{r4, r5, r8, r9, r10, lr}
	ldrb	r0, [r4, #T_KIND]
	cmp	r0, #K_UART
	beq.w	.Ltx_uart
	cmp	r0, #K_BREAK
	beq.w	.Ltx_break
	cmp	r0, #K_MIDI
	beq.w	.Ltx_midi
	cmp	r0, #K_SYSEX
	beq.w	.Ltx_sysex
	cmp	r0, #K_DMXSC
	beq.w	.Ltx_dmxsc
	cmp	r0, #K_DMXSL
	beq.w	.Ltx_dmxsl
	cmp	r0, #K_MB
	beq.w	.Ltx_mb
	cmp	r0, #K_MBA
	beq.w	.Ltx_mb
	cmp	r0, #K_MBDATA
	beq.w	.Ltx_mbdata
	b.w	.Ltx_mbexc

.Ltx_out:
	pop	{r4, r5, r8, r9, r10, pc}

.Ltx_break:
	ldr.w	r0, =.Ltx_t_break
	bl	dl_str
	b	.Ltx_out

@ --- UART: "41 42 43*" or, as text, "ABC"
.Ltx_uart:
	movs	r0, #O_LINE
	bl	decode_opt
	ubfx	r8, r0, #2, #1			@ r8 = show as text
	ldrb	r9, [r4, #T_N]			@ r9 = values
	movs	r5, #0				@ r5 = value number
	ldrb.w	r10, [r4, #T_D + 8]		@ r10 = values with an error
	ldrb	r0, [r4, #T_D + 9]
	orr	r10, r10, r0
1:	cmp	r5, r9
	bhs	.Ltx_out
	add.w	r0, r4, r5
	ldrb	r0, [r0, #T_D]			@ value
	cmp.w	r8, #0				@ as text?
	beq	3f
	sub.w	r1, r0, #0x20			@ printable?
	cmp	r1, #0x7E - 0x20
	it	hi
	movhi	r0, #'.'
	bl	dl_char
	b	5f
3:	cmp	r5, #0
	beq	4f
	movs	r0, #' '
	bl	dl_char
4:	ldrb	r0, [r4, #T_D + 10]		@ bit 8
	lsrs	r0, r5
	tst	r0, #1
	beq	41f
	movs	r0, #'1'
	bl	dl_char
41:	add.w	r0, r4, r5
	ldrb	r0, [r0, #T_D]
	bl	dl_hex
5:	lsr.w	r0, r10, r5
	tst	r0, #1				@ bad character: marked
	beq	6f
	movs	r0, #'*'
	bl	dl_char
6:	adds	r5, #1
	b	1b

@ --- MIDI: "ch1 NoteOn C4 v100"
.Ltx_midi:
	ldrb	r5, [r4, #T_D]			@ r5 = status
	cmp	r5, #0
	bne	3f
	ldrb	r9, [r4, #T_N]			@ data bytes without a status: "--" each
	movs	r8, #0
1:	cmp	r8, r9
	bhs	.Ltx_out
	ldr.w	r0, =.Ltx_t_dash
	bl	dl_str
	add.w	r8, r8, #1
	b	1b
3:	cmp	r5, #0xF0
	bhs.w	.Ltx_system
	ldr.w	r0, =.Ltx_t_ch
	bl	dl_str
	and	r0, r5, #15
	adds	r0, #1				@ channel 1..16
	bl	dl_dec
	movs	r0, #' '
	bl	dl_char
	lsrs	r0, r5, #4
	subs	r0, #8				@ 8..E
	ldr.w	r1, =.Ltx_voice
	ldr.w	r0, [r1, r0, lsl #2]
	bl	dl_str
	movs	r0, #' '
	bl	dl_char
	lsrs	r0, r5, #4
	cmp	r0, #0xC			@ one data byte
	beq	7f
	cmp	r0, #0xD
	beq	7f
	ldrb	r1, [r4, #T_N]
	cmp	r1, #2
	blo.w	.Ltx_raw
	cmp	r0, #0xE
	beq	6f
	cmp	r0, #0xB
	beq	5f
	ldrb	r0, [r4, #T_D + 1]		@ note
	bl	du_note
	ldr.w	r0, =.Ltx_t_v
	bl	dl_str
	ldrb	r0, [r4, #T_D + 2]		@ velocity or pressure
	bl	dl_dec
	b.w	.Ltx_out
5:	ldrb	r0, [r4, #T_D + 1]		@ controller number and value
	bl	dl_dec
	ldr.w	r0, =.Ltx_t_eq
	bl	dl_str
	ldrb	r0, [r4, #T_D + 2]
	bl	dl_dec
	b.w	.Ltx_out
6:	ldrb	r0, [r4, #T_D + 1]		@ pitch bend: 14 bits around 8192
	ldrb	r1, [r4, #T_D + 2]
	orr	r5, r0, r1, lsl #7
	subs.w	r5, r5, #8192
	bpl	61f
	movs	r0, #'-'
	bl	dl_char
	rsbs	r5, r5, #0
61:	mov	r0, r5
	bl	dl_dec
	b.w	.Ltx_out
7:	ldrb	r1, [r4, #T_N]
	cmp	r1, #1
	blo.w	.Ltx_out
	ldrb	r0, [r4, #T_D + 1]		@ program, channel pressure
	bl	dl_dec
	b.w	.Ltx_out
.Ltx_raw:					@ a cut message: its data bytes
	ldrb	r0, [r4, #T_N]
	cmp	r0, #1
	blo.w	.Ltx_out
	ldrb	r0, [r4, #T_D + 1]
	bl	dl_hex
	b.w	.Ltx_out
.Ltx_system:
	sub.w	r0, r5, #0xF0
	ldr.w	r1, =.Ltx_systems
	ldr.w	r0, [r1, r0, lsl #2]
	cmp	r0, #0
	bne	1f
	ldr.w	r0, =.Ltx_t_status
	bl	dl_str
	mov	r0, r5
	bl	dl_hex
	b.w	.Ltx_out
1:	bl	dl_str
	ldrb	r1, [r4, #T_N]
	cmp	r1, #0
	beq.w	.Ltx_out
	movs	r0, #' '
	bl	dl_char
	ldrb	r0, [r4, #T_D + 1]
	cmp	r5, #0xF2			@ song position: 14 bits
	bne	2f
	ldrb	r1, [r4, #T_D + 2]
	orr	r0, r0, r1, lsl #7
2:	bl	dl_dec
	b.w	.Ltx_out

.Ltx_sysex:
	ldr.w	r0, =.Ltx_t_sysex
	bl	dl_str
	ldrb	r9, [r4, #T_N]
	cmp.w	r9, #8				@ 8 bytes shown
	it	hi
	movhi	r9, #8
	movs	r5, #0
1:	cmp	r5, r9
	bhs	2f
	add.w	r0, r4, r5
	ldrb	r0, [r0, #T_D]
	bl	dl_byte
	adds	r5, #1
	b	1b
2:	ldr.w	r0, =.Ltx_t_open
	bl	dl_str
	ldrb	r0, [r4, #T_LEN]		@ data bytes in all
	bl	dl_dec
	movs	r0, #')'
	bl	dl_char
	b.w	.Ltx_out

@ --- DMX512: "SC 00", "17: 255 0 12"
.Ltx_dmxsc:
	ldr.w	r0, =.Ltx_t_sc
	bl	dl_str
	ldrb	r0, [r4, #T_D]
	bl	dl_hex
	b.w	.Ltx_out
.Ltx_dmxsl:
	ldrh	r0, [r4, #T_D]			@ first slot, 0 unknown
	cmp	r0, #0
	beq	1f
	bl	dl_dec
	movs	r0, #':'
	bl	dl_char
1:	ldrb	r9, [r4, #T_N]
	movs	r5, #0
2:	cmp	r5, r9
	bhs.w	.Ltx_out
	movs	r0, #' '
	bl	dl_char
	add.w	r0, r4, r5
	ldrb	r0, [r0, #T_D + 2]
	bl	dl_dec
	adds	r5, #1
	b	2b

@ --- Modbus: "@17 Read Holding CRC 1234/1234" (received/computed)
.Ltx_mb:
	movs	r0, #'@'
	bl	dl_char
	ldrb	r0, [r4, #T_D]
	bl	dl_dec
	movs	r0, #' '
	bl	dl_char
	ldrb	r5, [r4, #T_D + 1]		@ function
	and	r2, r5, #0x7F
	ldr.w	r1, =.Ltx_functions
1:	ldr	r0, [r1, #0]
	cmp	r0, #255
	bhi	3f
	cmp	r0, r2
	beq	2f
	adds	r1, #8
	b	1b
2:	ldr	r0, [r1, #4]
	bl	dl_str
	b	4f
3:	ldr.w	r0, =.Ltx_t_fc
	bl	dl_str
	mov	r0, r5
	bl	dl_hex
4:	tst	r5, #0x80
	beq	5f
	ldr.w	r0, =.Ltx_t_exc
	bl	dl_str
5:	ldrb	r0, [r4, #T_KIND]
	cmp	r0, #K_MBA
	beq	6f
	ldr.w	r0, =.Ltx_t_crc
	bl	dl_str
	ldrb	r0, [r4, #T_D + 3]
	bl	dl_hex
	ldrb	r0, [r4, #T_D + 2]
	bl	dl_hex
	movs	r0, #'/'
	bl	dl_char
	ldrb	r0, [r4, #T_D + 5]
	bl	dl_hex
	ldrb	r0, [r4, #T_D + 4]
	bl	dl_hex
	b.w	.Ltx_out
6:	ldr.w	r0, =.Ltx_t_lrc
	bl	dl_str
	ldrb	r0, [r4, #T_D + 2]
	bl	dl_hex
	movs	r0, #'/'
	bl	dl_char
	ldrb	r0, [r4, #T_D + 4]
	bl	dl_hex
	b.w	.Ltx_out
.Ltx_mbdata:
	ldr.w	r0, =.Ltx_t_data
	bl	dl_str
	ldrb	r0, [r4, #T_LEN]
	bl	dl_dec
	movs	r0, #':'
	bl	dl_char
	ldrb	r9, [r4, #T_N]
	movs	r5, #0
1:	cmp	r5, r9
	bhs.w	.Ltx_out
	add.w	r0, r4, r5
	ldrb	r0, [r0, #T_D]
	bl	dl_byte
	adds	r5, #1
	b	1b
.Ltx_mbexc:
	ldr.w	r0, =.Ltx_t_exception
	bl	dl_str
	ldrb	r5, [r4, #T_D]
	mov	r0, r5
	bl	dl_hex
	ldr.w	r1, =.Ltx_exceptions
1:	ldr	r0, [r1, #0]
	cmp	r0, #255
	bhi.w	.Ltx_out
	cmp	r0, r5
	beq	2f
	adds	r1, #8
	b	1b
2:	movs	r0, #' '
	push	{r1, r2}
	bl	dl_char
	pop	{r1, r2}
	ldr	r0, [r1, #4]
	bl	dl_str
	b.w	.Ltx_out

@ du_note - r0 = note number 0..127: its name, C4 = 60. Changes r0..r3.
	.thumb_func
du_note:
	push	{r4, lr}
	movs	r1, #12
	udiv	r2, r0, r1			@ octave + 1
	mls	r4, r1, r2, r0			@ step
	ldr.w	r1, =.Ltx_notes
	add.w	r1, r1, r4, lsl #1
	ldrb	r0, [r1]
	mov	r4, r2				@ octave + 1
	push	{r1, r2}
	bl	dl_char
	pop	{r1, r2}
	ldrb	r0, [r1, #1]			@ '#' or 0
	cmp	r0, #0
	beq	1f
	bl	dl_char
1:	cmp	r4, #0
	bne	2f
	movs	r0, #'-'			@ octave -1
	bl	dl_char
	movs	r4, #2
2:	subs	r0, r4, #1
	bl	dl_dec
	pop	{r4, pc}
	.ltorg

@ ============================================================================
@ tables and texts
@ ============================================================================
	.p2align 2
.Ltx_voice:	.word	.Lv_off, .Lv_on, .Lv_poly, .Lv_cc, .Lv_prog, .Lv_chan, .Lv_bend
.Ltx_systems:	.word	0, .Ls_mtc, .Ls_pos, .Ls_sel, 0, 0, .Ls_tune, .Ls_eox
		.word	.Ls_clock, 0, .Ls_start, .Ls_cont, .Ls_stop, 0, .Ls_sense, .Ls_reset
.Ltx_functions:					@ function code, name (application protocol V1.1b3)
	.word	1, .Lf_rc, 2, .Lf_rdi, 3, .Lf_rhr, 4, .Lf_rir, 5, .Lf_wc, 6, .Lf_wr, 7, .Lf_res
	.word	8, .Lf_diag, 11, .Lf_evc, 12, .Lf_evl, 15, .Lf_wmc, 16, .Lf_wmr, 17, .Lf_id
	.word	20, .Lf_rfr, 21, .Lf_wfr, 22, .Lf_mask, 23, .Lf_rw, 24, .Lf_fifo, 43, .Lf_mei
	.word	0x100, 0
.Ltx_exceptions:				@ exception code, name
	.word	1, .Le_1, 2, .Le_2, 3, .Le_3, 4, .Le_4, 5, .Le_5, 6, .Le_6, 8, .Le_8, 10, .Le_10, 11, .Le_11
	.word	0x100, 0
.Ltx_notes:					@ two bytes per step: letter, '#' or 0
	.byte	'C', 0, 'C', '#', 'D', 0, 'D', '#', 'E', 0, 'F', 0
	.byte	'F', '#', 'G', 0, 'G', '#', 'A', 0, 'A', '#', 'B', 0
.Ltx_t_break:	.asciz	"break"
.Ltx_t_dash:	.asciz	"-- "
.Ltx_t_ch:	.asciz	"ch"
.Ltx_t_v:	.asciz	" v"
.Ltx_t_eq:	.asciz	" = "
.Ltx_t_status:	.asciz	"status "
.Ltx_t_sysex:	.asciz	"SysEx"
.Ltx_t_open:	.asciz	" ("
.Ltx_t_sc:	.asciz	"SC "
.Ltx_t_fc:	.asciz	"FC="
.Ltx_t_exc:	.asciz	" EXC"
.Ltx_t_crc:	.asciz	" CRC "
.Ltx_t_lrc:	.asciz	" LRC "
.Ltx_t_data:	.asciz	"data "
.Ltx_t_exception: .asciz "exception "
.Lv_off:	.asciz	"NoteOff"
.Lv_on:		.asciz	"NoteOn"
.Lv_poly:	.asciz	"PolyAT"
.Lv_cc:		.asciz	"CC"
.Lv_prog:	.asciz	"Prog"
.Lv_chan:	.asciz	"ChanAT"
.Lv_bend:	.asciz	"Bend"
.Ls_mtc:	.asciz	"MTC qf"
.Ls_pos:	.asciz	"SongPos"
.Ls_sel:	.asciz	"SongSel"
.Ls_tune:	.asciz	"TuneReq"
.Ls_eox:	.asciz	"EOX"
.Ls_clock:	.asciz	"Clock"
.Ls_start:	.asciz	"Start"
.Ls_cont:	.asciz	"Continue"
.Ls_stop:	.asciz	"Stop"
.Ls_sense:	.asciz	"Sensing"
.Ls_reset:	.asciz	"Reset"
.Lf_rc:		.asciz	"Read Coils"
.Lf_rdi:	.asciz	"Read Inputs"
.Lf_rhr:	.asciz	"Read Holding"
.Lf_rir:	.asciz	"Read Input Reg"
.Lf_wc:		.asciz	"Write Coil"
.Lf_wr:		.asciz	"Write Reg"
.Lf_res:	.asciz	"Read Exc Status"
.Lf_diag:	.asciz	"Diagnostic"
.Lf_evc:	.asciz	"Event Counter"
.Lf_evl:	.asciz	"Event Log"
.Lf_wmc:	.asciz	"Write Coils"
.Lf_wmr:	.asciz	"Write Regs"
.Lf_id:		.asciz	"Server ID"
.Lf_rfr:	.asciz	"Read File"
.Lf_wfr:	.asciz	"Write File"
.Lf_mask:	.asciz	"Mask Write"
.Lf_rw:		.asciz	"R/W Regs"
.Lf_fifo:	.asciz	"Read FIFO"
.Lf_mei:	.asciz	"Encapsulated"
.Le_1:		.asciz	"illegal function"
.Le_2:		.asciz	"illegal address"
.Le_3:		.asciz	"illegal value"
.Le_4:		.asciz	"device failure"
.Le_5:		.asciz	"acknowledge"
.Le_6:		.asciz	"device busy"
.Le_8:		.asciz	"parity error"
.Le_10:		.asciz	"no gateway path"
.Le_11:		.asciz	"target silent"
	.p2align 2
