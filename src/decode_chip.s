@ decode_chip.s - the chip buses of the oscilloscope "Tools" menu (design r5.6, R12): 1-Wire (standard
@ speed), ARM Serial Wire Debug (ADIv5.2) and MIPI I3C SDR, and the text of their records.
@ Part of the FNIRSI 2C53T firmware rewrite (hand-written Thumb-2 assembly).
@
@ Wiring: 1-Wire on the selected channel; SWD with SWCLK on CH1 and SWDIO on CH2; I3C with SCL on CH1
@ and SDA on CH2.  Bitmap A (block + DB_BITS) and bitmap B (block + DB_BITSB) hold the levels.
@ Limits: 1-Wire overdrive is not decoded; SWD JTAG-to-SWD and dormant sequences are not decoded; after
@ an I3C ENTHDR code nothing of the capture is decoded.

	.syntax unified
	.arch armv7e-m
	.fpu fpv4-sp-d16
	.thumb

	.include "src/parts/reserved_ram.inc"
	.include "src/parts/tools.inc"
	.include "src/parts/decode.inc"

	.equ	OW_NONE,	0		@ no reset yet
	.equ	OW_CMD,		1		@ the ROM command byte follows
	.equ	OW_ROM,		2		@ eight ROM code bytes
	.equ	OW_DATA,	3		@ further bytes
	.equ	OW_SEARCH,	4		@ search time slots, counted

	.equ	IF_FRAME,	1		@ I3C state: between START and STOP
	.equ	IF_ADDR,	2		@ the address byte is next
	.equ	IF_READ,	4		@ the segment is a read
	.equ	IF_CCC,		8		@ the segment is 7E write: its first byte is a command code
	.equ	IF_ARMED,	16		@ ENTDAA sent, until STOP
	.equ	IF_RAW,		32		@ collecting the 64 bits of PID, BCR, DCR
	.equ	IF_ASSIGN,	64		@ the assigned address is next
	.equ	IF_OPEN,	128		@ a segment record is open
	.equ	IF_SR,		256		@ the segment began with a repeated START

	.section .text.decode_chip,"ax",%progbits
	.p2align 2

@ ----------------------------------------------------------------------------
@ dc_chip - osc task: r4 = block, r6 = decoder 12..14, r8 = result, r9 = time base index. Output:
@ r0 = ST_* (ST_SLOW: R_TB written). Keeps r4..r11.
@ Frame: [sp] the record (16 bytes), [sp,#16..28] per bus, [sp,#32] eight bytes of I3C address data.
@ ----------------------------------------------------------------------------
	.global	dc_chip
	.thumb_func
	.type	dc_chip, %function
dc_chip:
	push	{r4, r5, r6, r7, r8, r9, r10, r11, lr}
	sub	sp, #44				@ sp 8-byte aligned
	ldr.w	r1, =RAM_BASE			@ settings
	ldrb	r0, [r1, #0x14]			@ mode
	and	r5, r0, #3			@ r5 = channels on
	cmp	r6, #D_OWIRE			@ 1-Wire?
	beq.w	.Low_start			@ yes

@ --- SWD, I3C: both channels as bitmaps
	movs	r0, #ST_BOTH			@ status when one is off
	cmp	r5, #3				@ both on?
	bne.w	.Lch_out			@ no
	mov	r5, r6				@ r5 = decoder
	movs	r0, #0				@ CH1
	bl	dc_source			@ r7 = samples
	mov	r0, r4				@ bitmap A
	bl	dc_bitmap			@ levels
	cmp	r0, #ST_OK			@ a signal?
	bne.w	.Lch_out			@ no
	movs	r0, #1				@ CH2
	bl	dc_source
	add.w	r0, r4, #DB_BITSB		@ bitmap B
	bl	dc_bitmap
	cmp	r0, #ST_OK
	bne.w	.Lch_out
	add.w	r6, r4, #DB_BITSB		@ r6 = bitmap B
	cmp	r5, #D_SWD			@ SWD?
	bne.w	.Li3_start			@ no: I3C

@ ============================================================================
@ SWD: one bit per rising edge of SWCLK, SWDIO taken at the sample before it.
@ r5 bits, r10 index, r11 the bit bytes. [sp,#16] turnaround, [sp,#20] overrun data phase length.
@ ============================================================================
	movs	r0, #O_SWD			@ setup
	bl	decode_opt
	and	r1, r0, #3			@ turnaround - 1
	adds	r1, #1
	str	r1, [sp, #16]			@ turnaround
	movs	r1, #0				@ no data phase after WAIT / FAULT
	tst	r0, #4				@ overrun detection on?
	it	ne
	movne	r1, #33				@ 32 bits and parity
	str	r1, [sp, #20]
	add.w	r11, r4, #DB_CHARS		@ the bit bytes
	movs	r5, #0				@ bits
	movs	r10, #1				@ sample
	movs	r9, #0				@ last clock edge, 0 none
	movs	r0, #0
	BITAT	r4, r12, r0, r1			@ r12 = clock before
.Lsw_scan:
	cmp	r10, r7
	bhs	3f
	BITAT	r4, r0, r10, r1			@ clock now
	cmp	r0, r12
	beq	2f				@ no edge
	cmp.w	r9, #0				@ a level of one sample?
	beq	1f
	sub.w	r1, r10, r9
	cmp	r1, #1
	bne	1f
	movs	r0, #H_CLK
	bl	ch_hflag
	eor	r0, r12, #1			@ the new level again
1:	mov	r9, r10				@ the edge
	mov	r12, r0
	cmp	r0, #1				@ rising?
	bne	2f
	sub.w	r1, r10, #1
	BITAT	r6, r0, r1, r2			@ data before the edge
	cmp.w	r5, #512			@ room?
	bhs	4f
	strb.w	r0, [r11, r5]
	adds	r5, #1
2:	add.w	r10, r10, #1
	b	.Lsw_scan
4:	movs	r0, #H_TAIL			@ more bits than are kept
	bl	ch_hflag
3:	mov.w	r10, #0				@ bit index
.Lsw_next:
	cmp	r10, r5
	bhs.w	.Lch_records
	ldrb.w	r0, [r11, r10]
	cmp	r0, #0				@ idle
	beq.w	.Lsw_step
	movs	r2, #0				@ ones in a row
1:	add.w	r1, r10, r2
	cmp	r1, r5
	bhs	2f
	ldrb.w	r0, [r11, r1]
	cmp	r0, #0
	beq	2f
	adds	r2, #1
	b	1b
2:	cmp	r2, #50				@ a line reset?
	blo.w	.Lsw_header
	mov	r9, r2				@ its ones
	mov	r0, sp
	movs	r1, #K_SWDLR
	bl	ch_new
	movw	r0, #65535
	cmp	r9, r0
	it	ls
	movls	r0, r9
	strh.w	r0, [sp, #T_D]
	add	r10, r10, r9			@ past the ones
	add.w	r1, r10, #2			@ two idle cycles must follow
	cmp	r1, r5
	bhi	5f
	ldrb.w	r0, [r11, r10]
	add.w	r1, r10, #1
	ldrb.w	r1, [r11, r1]
	orrs	r0, r1
	beq	4f
	movs	r0, #F_BAD			@ not two zeros
	strb.w	r0, [sp, #T_FLAGS]
	b	6f
4:	add.w	r10, r10, #2
	b	6f
5:	movs	r0, #F_CUT			@ the capture ends in it
	strb.w	r0, [sp, #T_FLAGS]
	mov	r10, r5
6:	mov	r0, sp
	bl	dc_emit
	b.w	.Lsw_next

.Lsw_header:
	add.w	r1, r10, #8
	cmp	r1, r5
	bhi.w	.Lsw_short
	movs	r2, #0				@ r2 = request byte, LSB first
	movs	r3, #0
1:	add.w	r1, r10, r3
	ldrb.w	r0, [r11, r1]
	lsls	r0, r3
	orrs	r2, r0
	adds	r3, #1
	cmp	r3, #8
	blo	1b
	and	r0, r2, #0xC1			@ start 1, stop 0, park 1
	cmp	r0, #0x81
	bne.w	.Lsw_step
	ubfx	r0, r2, #1, #4			@ APnDP, RnW, A2, A3
	eor	r0, r0, r0, lsr #2
	eor	r0, r0, r0, lsr #1
	and	r0, r0, #1
	ubfx	r1, r2, #5, #1			@ parity bit
	cmp	r0, r1
	bne.w	.Lsw_step
	mov	r9, r2				@ r9 = request
	ldr	r1, [sp, #16]			@ turnaround
	add.w	r3, r10, #8
	add	r3, r3, r1			@ r3 = first ACK bit
	adds	r0, r3, #3
	cmp	r0, r5
	bhi.w	.Lsw_short
	ldrb.w	r0, [r11, r3]
	adds	r3, #1
	ldrb.w	r1, [r11, r3]
	orr	r0, r0, r1, lsl #1
	adds	r3, #1
	ldrb.w	r1, [r11, r3]
	orr	r0, r0, r1, lsl #2		@ r0 = ACK
	adds	r3, #1				@ after it
	mov	r12, r3
	str	r0, [sp, #24]			@ ACK
	mov	r0, sp
	movs	r1, #K_SWD
	bl	ch_new
	strb.w	r9, [sp, #T_D]
	ldr	r0, [sp, #24]
	strb.w	r0, [sp, #T_D + 1]
	mov	r3, r12				@ after the ACK
	ldr	r1, [sp, #16]			@ turnaround
	cmp	r0, #1				@ OK
	beq	3f
	cmp	r0, #2				@ WAIT
	beq	2f
	cmp	r0, #4				@ FAULT
	beq	2f
	cmp	r0, #7				@ nobody answered
	bne.w	.Lsw_step
	mov	r10, r3
	b	7f
2:	add	r3, r3, r1			@ turnaround back to the host
	ldr	r0, [sp, #20]			@ overrun data phase
	add	r3, r3, r0
	mov	r10, r3
	b	7f
3:	tst.w	r9, #4				@ a read?
	bne	4f
	add	r3, r3, r1			@ write: turnaround first
4:	add.w	r0, r3, #33
	cmp	r0, r5
	bls	5f
	movs	r0, #F_CUT			@ the data is not all there
	strb.w	r0, [sp, #T_FLAGS]
	mov	r10, r5
	b	7f
5:	movs	r2, #0				@ data, LSB first
	movs	r0, #0				@ bit number
	movs	r1, #0				@ parity
6:	add.w	r12, r3, r0
	ldrb.w	r12, [r11, r12]
	eor	r1, r1, r12
	lsl.w	r12, r12, r0
	orr	r2, r2, r12
	adds	r0, #1
	cmp	r0, #32
	blo	6b
	add.w	r12, r3, #32
	ldrb.w	r12, [r11, r12]			@ parity bit
	cmp	r12, r1
	beq	61f
	movs	r0, #F_PAR
	strb.w	r0, [sp, #T_FLAGS]
61:	strh.w	r2, [sp, #T_D + 2]		@ data low half
	lsrs	r2, r2, #16
	strh.w	r2, [sp, #T_D + 4]		@ data high half
	movs	r0, #1
	strb.w	r0, [sp, #T_D + 6]		@ data present
	adds	r3, #33				@ past data and parity
	ldr	r1, [sp, #16]			@ turnaround
	tst.w	r9, #4				@ a read is followed by one
	it	ne
	addne	r3, r3, r1
	mov	r10, r3
7:	mov	r0, sp
	bl	dc_emit
	b.w	.Lsw_next
.Lsw_step:
	add.w	r10, r10, #1
	b.w	.Lsw_next
.Lsw_short:
	movs	r0, #H_TAIL			@ a transfer is cut by the capture end
	bl	ch_hflag
	b.w	.Lch_records

@ --- common end: records stored, or nothing
.Lch_records:
	ldrb.w	r0, [r8, #R_NREC]
	cmp	r0, #0
	ite	eq
	moveq	r0, #ST_DATA
	movne	r0, #ST_OK
.Lch_out:
	add	sp, #44				@ drop the frame
	pop	{r4, r5, r6, r7, r8, r9, r10, r11, pc}
	.ltorg

@ ============================================================================
@ I3C SDR: SCL = bitmap A, SDA = bitmap B. A bit is taken at an SCL rise and counted at the fall; SDA
@ falling while SCL is high is START (repeated inside a frame), rising is STOP.
@ r5 state IF_*, r6 bitmap B, r9 bits of the 64, r10 sample, r11 shift register.
@ [sp,#16] bits in it, [sp,#20] previous levels (SCL | SDA << 1), [sp,#24] pending bit (2 | value),
@ [sp,#28] last SCL edge, [sp,#32] the 64 bits.
@ ============================================================================
.Li3_start:
	movs	r5, #0
	mov.w	r9, #0
	mov.w	r11, #0
	movs	r0, #0
	str	r0, [sp, #16]
	str	r0, [sp, #24]
	str	r0, [sp, #28]
	BITAT	r4, r1, r0, r2
	BITAT	r6, r3, r0, r2
	orr	r1, r1, r3, lsl #1
	str	r1, [sp, #20]
	movs	r10, #1
.Li3_scan:
	cmp	r10, r7
	bhs.w	.Li3_end
	BITAT	r4, r0, r10, r2			@ SCL
	BITAT	r6, r1, r10, r2			@ SDA
	orr	r12, r0, r1, lsl #1		@ levels now
	ldr	r3, [sp, #20]			@ levels before
	str.w	r12, [sp, #20]
	eor	r2, r3, r12
	tst	r2, #1				@ an SCL edge?
	beq	2f
	ldr	r2, [sp, #28]
	str.w	r10, [sp, #28]
	cmp	r2, #0
	beq	2f
	sub.w	r2, r10, r2
	cmp	r2, #1				@ a level of one sample
	bne	2f
	ldrb.w	r2, [r8, #R_HFLAGS]
	orr	r2, r2, #H_CLK
	strb.w	r2, [r8, #R_HFLAGS]
2:	cmp	r3, #3				@ SCL high, SDA high before
	bne	3f
	cmp.w	r12, #1				@ SCL high, SDA low now
	bne	3f
	bl	i3_start
	b	9f
3:	cmp	r3, #1				@ SCL high, SDA low before
	bne	4f
	cmp.w	r12, #3				@ SDA rose
	bne	4f
	bl	i3_stop
	b	9f
4:	tst	r3, #1				@ SCL rise?
	bne	5f
	tst.w	r12, #1
	beq.w	9f
	orr	r1, r1, #2			@ bit pending
	str	r1, [sp, #24]
	tst	r5, #IF_FRAME
	bne.w	9f
	movs	r0, #H_HEAD			@ clocks outside a frame
	bl	ch_hflag
	b.w	9f
5:	tst.w	r12, #1				@ SCL fall?
	bne.w	9f
	ldr	r0, [sp, #24]
	tst	r0, #2				@ a bit pending?
	beq.w	9f
	movs	r1, #0
	str	r1, [sp, #24]
	tst	r5, #IF_FRAME
	beq.w	9f
	and	r0, r0, #1			@ the bit
	tst	r5, #IF_RAW			@ part of the 64?
	beq	7f
	lsr.w	r1, r9, #3			@ its byte
	add.w	r2, sp, #32
	ldrb	r3, [r2, r1]
	orr	r3, r0, r3, lsl #1		@ MSB first
	strb	r3, [r2, r1]
	add.w	r9, r9, #1
	cmp.w	r9, #64
	blo.w	9f
	bic	r5, r5, #IF_RAW
	orr	r5, r5, #IF_ASSIGN
	b.w	9f
7:	orr	r11, r0, r11, lsl #1
	ldr	r1, [sp, #16]
	adds	r1, #1
	str	r1, [sp, #16]
	cmp	r1, #9				@ a byte and its ninth bit
	blo	9f
	bl	i3_group			@ r0 = 1: HDR, stop decoding
	movs	r1, #0
	str	r1, [sp, #16]
	mov.w	r11, #0
	cmp	r0, #0				@ an HDR mode was entered?
	beq	9f
	movs	r0, #0				@ yes: the command's segment as it is
	bl	i3_flush
	mov	r0, sp
	movs	r1, #K_HDR
	bl	ch_new
	mov	r0, sp
	bl	dc_emit
	b.w	.Lch_records
9:	add.w	r10, r10, #1
	b.w	.Li3_scan
.Li3_end:
	tst	r5, #IF_FRAME			@ no STOP before the end?
	beq	1f
	ldrb.w	r0, [r8, #R_HFLAGS]
	orr	r0, r0, #H_TAIL
	strb.w	r0, [r8, #R_HFLAGS]
	movs	r0, #F_CUT
	bl	i3_flush
1:	b.w	.Lch_records

@ i3_flush - r0 = flags added: the open segment, or the ENTDAA round in progress, is emitted. Uses the
@ frame of dc_chip (no push before its offsets are taken) and r5, r9. Changes r0..r3, r12.
	.thumb_func
i3_flush:
	push	{r7, lr}			@ 8 bytes: dc_chip's frame is at sp + 8
	mov	r7, r0				@ flags to add
	tst	r5, #IF_OPEN
	bne	2f
	tst	r5, #IF_ASSIGN			@ 64 bits without the address
	bne	1f
	tst	r5, #IF_RAW
	beq	3f
	cmp.w	r9, #0				@ nothing of them yet
	beq	3f
1:	add	r0, sp, #8
	movs	r1, #K_DAA
	bl	ch_new
	movs	r7, #F_CUT
2:	ldrb.w	r0, [sp, #8 + T_FLAGS]
	orrs	r0, r7
	strb.w	r0, [sp, #8 + T_FLAGS]
	add	r0, sp, #8
	bl	dc_emit
3:	bic	r5, r5, #IF_OPEN
	bic	r5, r5, #IF_RAW
	bic	r5, r5, #IF_ASSIGN
	pop	{r7, pc}

@ i3_start - START or repeated START. Changes r0..r3, r12.
	.thumb_func
i3_start:					@ nothing pushed: dc_chip's frame is at sp
	str.w	lr, [sp, #40]			@ return address in the frame's spare word
	movs	r0, #0
	bl	i3_flush
	bic	r5, r5, #IF_SR
	tst	r5, #IF_FRAME
	it	ne
	orrne	r5, r5, #IF_SR
	orr	r5, r5, #IF_FRAME
	orr	r5, r5, #IF_ADDR
	movs	r0, #0
	str	r0, [sp, #16]			@ no bits
	str	r0, [sp, #24]			@ none pending
	mov.w	r11, #0
	ldr.w	pc, [sp, #40]			@ return

@ i3_stop - STOP: closes the segment and ends ENTDAA. Changes r0..r3, r12.
	.thumb_func
i3_stop:					@ nothing pushed: dc_chip's frame is at sp
	str.w	lr, [sp, #40]			@ return address
	tst	r5, #IF_OPEN
	beq	1f
	ldrb.w	r0, [sp, #T_D + 1]
	orr	r0, r0, #I3_STOP
	strb.w	r0, [sp, #T_D + 1]
1:	movs	r0, #0
	bl	i3_flush
	bic	r5, r5, #IF_FRAME
	bic	r5, r5, #IF_ADDR
	bic	r5, r5, #IF_ARMED
	movs	r0, #0
	str	r0, [sp, #24]
	ldr.w	pc, [sp, #40]			@ return

@ i3_group - nine bits in r11: address or data byte with its ninth bit, or the assigned address.
@ Output: r0 = 1 when an HDR mode is entered. Changes r1..r3, r12.
	.thumb_func
i3_group:
	push	{r7, lr}			@ dc_chip's frame at sp + 8
	lsr.w	r7, r11, #1			@ r7 = byte
	and	r7, r7, #0xFF
	eor	r3, r7, r7, lsr #4		@ parity of the byte
	eor	r3, r3, r3, lsr #2
	eor	r3, r3, r3, lsr #1
	and	r3, r3, #1			@ 1 = odd number of ones
	tst	r5, #IF_ASSIGN
	beq	2f
	add	r0, sp, #8			@ ENTDAA: the round's record
	movs	r1, #K_DAA
	bl	ch_new
	ldr	r0, [sp, #8 + 32]		@ PID, BCR, DCR
	str	r0, [sp, #8 + T_D]
	ldr	r0, [sp, #8 + 36]
	str	r0, [sp, #8 + T_D + 4]
	lsrs	r0, r7, #1			@ 7-bit address
	strb.w	r0, [sp, #8 + T_D + 8]
	movs	r0, #0
	tst	r11, #1				@ ACK bit high: refused
	it	ne
	movne	r0, #I3_NACK
	eor	r1, r7, r7, lsr #4		@ all 8 bits: odd parity overall
	eor	r1, r1, r1, lsr #2
	eor	r1, r1, r1, lsr #1
	tst	r1, #1
	it	eq
	orreq	r0, r0, #I3_PARITY
	strb.w	r0, [sp, #8 + T_D + 9]
	add	r0, sp, #8
	bl	dc_emit
	bic	r5, r5, #IF_ASSIGN
	b	8f
2:	tst	r5, #IF_ADDR
	beq	4f
	bic	r5, r5, #IF_ADDR
	bic	r5, r5, #IF_READ
	bic	r5, r5, #IF_CCC
	tst	r7, #1
	it	ne
	orrne	r5, r5, #IF_READ
	cmp	r7, #0xFC			@ 7E write
	it	eq
	orreq	r5, r5, #IF_CCC
	cmp	r7, #0xFD			@ 7E read
	bne	3f
	tst	r11, #1				@ acknowledged
	bne	3f
	tst	r5, #IF_ARMED
	beq	3f
	orr	r5, r5, #IF_RAW			@ 64 bits follow
	mov.w	r9, #0
	movs	r0, #0
	str	r0, [sp, #8 + 32]
	str	r0, [sp, #8 + 36]
	b	8f
3:	add	r0, sp, #8
	movs	r1, #K_I3C
	bl	ch_new
	strb.w	r7, [sp, #8 + T_D]
	movs	r0, #0
	tst	r5, #IF_SR
	it	ne
	movne	r0, #I3_SR
	tst	r11, #1
	it	ne
	orrne	r0, r0, #I3_NACK
	strb.w	r0, [sp, #8 + T_D + 1]
	orr	r5, r5, #IF_OPEN
	b	8f
4:	tst	r5, #IF_OPEN			@ a data byte
	beq.w	8f
	ldrb.w	r2, [sp, #8 + T_N]		@ bytes kept
	tst	r5, #IF_READ			@ T of a read marks the end, no parity
	bne	5f
	and	r0, r11, #1
	cmp	r0, r3				@ odd parity: T differs from the parity of the ones
	bne	5f
	ldrb.w	r0, [sp, #8 + T_FLAGS]
	orr	r0, r0, #F_PAR
	strb.w	r0, [sp, #8 + T_FLAGS]
	cmp	r2, #8
	bhs	5f
	movs	r0, #1
	lsls	r0, r2
	ldrb.w	r1, [sp, #8 + T_D + 10]
	orrs	r0, r1
	strb.w	r0, [sp, #8 + T_D + 10]
5:	cmp	r2, #8
	bhs	6f
	add.w	r0, sp, #8 + T_D + 2
	strb	r7, [r0, r2]
	adds	r2, #1
	strb.w	r2, [sp, #8 + T_N]
6:	ldrb.w	r0, [sp, #8 + T_LEN]
	adds	r0, #1
	cmp	r0, #255
	it	hi
	movhi	r0, #255
	strb.w	r0, [sp, #8 + T_LEN]
	tst	r5, #IF_CCC			@ the command code?
	beq	8f
	cmp	r0, #1
	bne	8f
	cmp	r7, #7				@ ENTDAA
	it	eq
	orreq	r5, r5, #IF_ARMED
	sub.w	r0, r7, #0x20			@ ENTHDR0..7
	cmp	r0, #7
	bhi	8f
	movs	r0, #1				@ the caller closes the segment and stops
	pop	{r7, pc}
8:	movs	r0, #0
	pop	{r7, pc}

@ ============================================================================
@ 1-Wire: a reset is a low of 480 us or more, the presence pulse 60..240 us starting 15..60 us after
@ it; a slot's bit is 1 when its low lasts 15 us or less. Times are given one sample of tolerance.
@ r5 state OW_*, r9 sample spacing in ns, r10 sample, r11 bits of the byte in hand.
@ [sp,#16] number of them, [sp,#20] time slots of a search.
@ ============================================================================
.Low_start:
	ldr.w	r1, =RAM_BASE
	ldrb	r0, [r1, #0x16]			@ the selected channel
	mov	r2, r0
	movs	r0, #ST_CHANNEL
	cmp	r2, #1
	bhi.w	.Lch_out
	lsr.w	r1, r5, r2			@ its enable bit
	tst	r1, #1
	beq.w	.Lch_out
	mov	r0, r2
	bl	dc_source			@ r7 = samples
	addw	r0, r4, #DB_CTX
	ldr	r9, [r0, #C_SPACING]		@ r9 = ns per sample
	movw	r0, #5000
	cmp	r9, r0				@ 3 samples in a 15 us low
	bls	1f
	movs	r0, #12				@ slowest usable time base index
	strb.w	r0, [r8, #R_TB]
	movs	r0, #ST_SLOW
	b.w	.Lch_out
1:	mov	r0, r4
	bl	dc_bitmap
	cmp	r0, #ST_OK
	bne.w	.Lch_out
	movs	r5, #OW_NONE
	mov.w	r10, #0
	mov.w	r11, #0
	movs	r0, #0
	str	r0, [sp, #16]
	str	r0, [sp, #20]
	str	r0, [sp, #24]			@ no slot before
	bl	ow_row				@ an empty byte row
.Low_next:
	mov	r0, r10
	bl	ow_low				@ r0 start, r1 end of the next low
	cmp	r0, r7
	bhs.w	.Low_end
	mov	r10, r1				@ on after it
	sub.w	r2, r1, r0
	mul	r2, r2, r9			@ r2 = its length in ns
	ldr	r3, =480000
	sub.w	r3, r3, r9
	cmp	r2, r3				@ a reset?
	blo.w	.Low_slot
	mov	r6, r1				@ r6 = release
	bl	ow_flush			@ what was in hand
	movs	r0, #0
	str	r0, [sp, #24]			@ no slot before
	mov	r0, sp
	movs	r1, #K_OWRESET
	bl	ch_new
	mov	r0, r6
	bl	ow_low				@ the next low
	cmp	r0, r7
	bhs	3f
	sub.w	r2, r0, r6
	mul	r2, r2, r9			@ ns after the release
	movw	r3, #15000
	sub.w	r3, r3, r9
	cmp	r2, r3
	blt	3f
	movw	r3, #60000
	add	r3, r3, r9
	cmp	r2, r3
	bgt	3f
	sub.w	r2, r1, r0
	mul	r2, r2, r9			@ presence length
	movw	r3, #60000
	sub.w	r3, r3, r9
	cmp	r2, r3
	blo	3f
	ldr	r3, =240000
	add	r3, r3, r9
	cmp	r2, r3
	bhi	3f
	movs	r0, #1
	strb.w	r0, [sp, #T_D]			@ presence
	mov	r10, r1				@ it is not a slot
3:	mov	r0, sp
	bl	dc_emit
	movs	r5, #OW_CMD
	bl	ow_row
	b	.Low_next

.Low_slot:
	cmp	r5, #OW_NONE			@ before the first reset
	beq	1f
	cmp	r0, #0				@ low from the capture start
	beq	1f
	cmp	r1, r7				@ low to the capture end
	bhs	2f
	movw	r3, #0xD4C0			@ 120000 = 0x1D4C0
	movt	r3, #1
	add	r3, r3, r9
	cmp	r2, r3				@ longer than a slot
	bhi	3f
	ldr	r3, [sp, #24]			@ start of the slot before, 0 none
	cbz	r3, 4f
	subs	r3, r0, r3			@ samples from start to start
	mul	r3, r3, r9			@ ns
	add	r3, r3, r9			@ one sample of tolerance
	movw	r12, #60000			@ a slot takes 60 us or more
	cmp	r3, r12
	blo	3f				@ sooner: no slot of its own
4:	str	r0, [sp, #24]			@ this start
	movw	r3, #15000
	cmp	r2, r3
	ite	ls
	movls	r0, #1
	movhi	r0, #0
	bl	ow_bit
	b	.Low_next
1:	ldrb.w	r0, [r8, #R_HFLAGS]
	orr	r0, r0, #H_HEAD
	strb.w	r0, [r8, #R_HFLAGS]
	b	.Low_next
2:	movs	r0, #H_TAIL			@ the capture ends inside a low
	bl	ch_hflag
	b	.Low_end
3:	ldrb.w	r0, [sp, #T_FLAGS]		@ a slot too long: the record in hand is marked
	orr	r0, r0, #F_BAD
	strb.w	r0, [sp, #T_FLAGS]
	b	.Low_next
.Low_end:
	bl	ow_flush
	cmp	r5, #OW_NONE
	bne.w	.Lch_records
	movs	r0, #ST_NORESET
	b.w	.Lch_out
	.ltorg

@ ow_low - r0 = from: r0 = first low sample from there (r7 none), r1 = first high sample after it (r7
@ none). r4 = block, r7 = samples. Leaf; changes r2, r3.
	.thumb_func
ow_low:
1:	cmp	r0, r7
	bhs	3f
	BITAT	r4, r2, r0, r3
	cmp	r2, #0
	beq	2f
	adds	r0, #1
	b	1b
2:	mov	r1, r0
4:	adds	r1, #1
	cmp	r1, r7
	bhs	5f
	BITAT	r4, r2, r1, r3
	cmp	r2, #0
	beq	4b
5:	bx	lr
3:	mov	r1, r7
	mov	r0, r7
	bx	lr

@ ow_row - the record of dc_chip (at its sp; 8 bytes pushed here) made an empty byte row.
@ Changes r0..r2.
	.thumb_func
ow_row:
	push	{r3, lr}
	add	r0, sp, #8
	movs	r1, #K_OWBYTES
	bl	ch_new
	pop	{r3, pc}

@ ow_bit - r0 = bit of a slot: added to the byte in hand (LSB first); a full byte goes where the state
@ OW_* says. Uses dc_chip's registers and frame. Changes r0..r3.
	.thumb_func
ow_bit:
	push	{r6, lr}			@ dc_chip's frame at sp + 8
	cmp	r5, #OW_SEARCH			@ search slots are counted
	bne	1f
	ldr	r0, [sp, #8 + 20]
	adds	r0, #1
	str	r0, [sp, #8 + 20]
	pop	{r6, pc}
1:	ldr	r1, [sp, #8 + 16]		@ bits in hand
	lsls	r0, r1
	orr	r11, r11, r0
	adds	r1, #1
	str	r1, [sp, #8 + 16]
	cmp	r1, #8
	blo	9f
	mov	r6, r11				@ r6 = the byte
	movs	r0, #0
	str	r0, [sp, #8 + 16]
	mov.w	r11, #0
	cmp	r5, #OW_CMD
	bne	3f
	ldrb.w	r0, [sp, #8 + T_FLAGS]		@ a bad slot seen in the command
	push	{r0, r1}
	add	r0, sp, #16
	movs	r1, #K_OWCMD
	bl	ch_new
	pop	{r0, r1}
	strb.w	r0, [sp, #8 + T_FLAGS]
	strb.w	r6, [sp, #8 + T_D]
	add	r0, sp, #8
	bl	dc_emit
	movs	r5, #OW_DATA
	cmp	r6, #0x33			@ Read ROM
	beq	2f
	cmp	r6, #0x55			@ Match ROM
	beq	2f
	cmp	r6, #0xF0			@ Search ROM
	beq	21f
	cmp	r6, #0xEC			@ Alarm Search
	beq	21f
	b	22f
2:	movs	r5, #OW_ROM
	add	r0, sp, #8
	movs	r1, #K_OWROM
	bl	ch_new
	pop	{r6, pc}
21:	movs	r5, #OW_SEARCH
	add	r0, sp, #8
	movs	r1, #K_OWSEARCH
	bl	ch_new
	movs	r0, #0
	str	r0, [sp, #8 + 20]
	pop	{r6, pc}
22:	add	r0, sp, #8
	movs	r1, #K_OWBYTES
	bl	ch_new
	pop	{r6, pc}
3:	ldrb.w	r0, [sp, #8 + T_N]
	add.w	r1, sp, #8 + T_D
	strb	r6, [r1, r0]
	adds	r0, #1
	strb.w	r0, [sp, #8 + T_N]
	cmp	r0, #8
	blo	9f
	cmp	r5, #OW_ROM
	bne	5f
	movs	r2, #0				@ CRC-8 of the 8 bytes: 0 when right
	movs	r3, #0
4:	add.w	r1, sp, #8 + T_D
	ldrb	r0, [r1, r3]
	eors	r2, r0
	movs	r0, #8
41:	lsrs	r2, r2, #1			@ x^8 + x^5 + x^4 + 1, reflected 0x8C
	it	cs
	eorcs	r2, r2, #0x8C
	subs	r0, #1
	bne	41b
	adds	r3, #1
	cmp	r3, #8
	blo	4b
	cmp	r2, #0
	beq	5f
	ldrb.w	r0, [sp, #8 + T_FLAGS]
	orr	r0, r0, #F_CHK
	strb.w	r0, [sp, #8 + T_FLAGS]
5:	add	r0, sp, #8
	bl	dc_emit
	movs	r5, #OW_DATA
	add	r0, sp, #8
	movs	r1, #K_OWBYTES
	bl	ch_new
9:	pop	{r6, pc}

@ ow_flush - at a reset or the capture end: the row, ROM code or search count in hand is emitted, marked
@ cut when a byte is incomplete. Uses dc_chip's registers and frame. Changes r0..r3.
	.thumb_func
ow_flush:
	push	{r6, lr}			@ dc_chip's frame at sp + 8
	cmp	r5, #OW_NONE
	beq	9f
	cmp	r5, #OW_SEARCH
	bne	1f
	ldr	r0, [sp, #8 + 20]
	strh.w	r0, [sp, #8 + T_D]
	b	3f
1:	ldr	r0, [sp, #8 + 16]		@ bits of an incomplete byte
	cmp	r0, #0
	bne	2f
	cmp	r5, #OW_CMD			@ nothing after the reset
	beq	9f
	ldrb.w	r0, [sp, #8 + T_N]
	cmp	r5, #OW_ROM
	beq	11f
	cmp	r0, #0
	beq	9f
	b	3f
11:	cmp	r0, #8				@ a ROM code cut between bytes
	bhs	3f
2:	ldrb.w	r0, [sp, #8 + T_FLAGS]
	orr	r0, r0, #F_CUT
	strb.w	r0, [sp, #8 + T_FLAGS]
3:	add	r0, sp, #8
	bl	dc_emit
9:	movs	r0, #0
	str	r0, [sp, #8 + 16]
	mov.w	r11, #0
	pop	{r6, pc}

@ ch_new - r0 = record (word aligned), r1 = kind: zeroed, kind set. Leaf; changes r2.
	.thumb_func
ch_new:
	movs	r2, #0
	str	r2, [r0, #0]
	str	r2, [r0, #4]
	str	r2, [r0, #8]
	str	r2, [r0, #12]
	strb	r1, [r0, #T_KIND]
	bx	lr

@ ch_hflag - r0 = H_* bits added to the result r8. Leaf; changes r0.
	.thumb_func
ch_hflag:
	push	{r1, lr}
	ldrb.w	r1, [r8, #R_HFLAGS]
	orrs	r1, r0
	strb.w	r1, [r8, #R_HFLAGS]
	pop	{r1, pc}

@ ============================================================================
@ display task
@ ============================================================================

@ ----------------------------------------------------------------------------
@ dl_record_chip - r4 = record of kind K_OWRESET..K_HDR: its text appended (dl_*, decode.s: r6 = end of
@ the line, r7 = write position). Keeps r4, r5, r8..r11.
@ ----------------------------------------------------------------------------
	.global	dl_record_chip
	.thumb_func
	.type	dl_record_chip, %function
dl_record_chip:
	push	{r4, r5, r8, r9, r10, lr}
	ldrb	r0, [r4, #T_KIND]
	cmp	r0, #K_OWRESET
	beq.w	.Lct_reset
	cmp	r0, #K_OWCMD
	beq.w	.Lct_cmd
	cmp	r0, #K_OWROM
	beq.w	.Lct_rom
	cmp	r0, #K_OWBYTES
	beq.w	.Lct_bytes
	cmp	r0, #K_OWSEARCH
	beq.w	.Lct_search
	cmp	r0, #K_SWD
	beq.w	.Lct_swd
	cmp	r0, #K_SWDLR
	beq.w	.Lct_linereset
	cmp	r0, #K_I3C
	beq.w	.Lct_i3c
	cmp	r0, #K_DAA
	beq.w	.Lct_daa
	ldr.w	r0, =.Lct_t_hdr
	bl	dl_str
.Lct_out:
	pop	{r4, r5, r8, r9, r10, pc}

.Lct_reset:
	ldr.w	r0, =.Lct_t_presence
	ldrb	r1, [r4, #T_D]
	cmp	r1, #0
	it	eq
	ldreq	r0, =.Lct_t_nopresence
	bl	dl_str
	b	.Lct_out
.Lct_cmd:
	ldr.w	r0, =.Lct_t_cmd
	bl	dl_str
	ldrb	r5, [r4, #T_D]
	mov	r0, r5
	bl	dl_hex
	ldr.w	r1, =.Lct_roms
1:	ldr	r0, [r1, #0]
	cmp	r0, #255
	bhi	.Lct_out
	cmp	r0, r5
	beq	2f
	adds	r1, #8
	b	1b
2:	ldr	r0, [r1, #4]
	bl	dl_str
	b	.Lct_out
.Lct_rom:
	ldr.w	r0, =.Lct_t_rom
	bl	dl_str
.Lct_bytes:
	ldrb	r9, [r4, #T_N]
	movs	r5, #0
1:	cmp	r5, r9
	bhs.w	.Lct_out
	add.w	r0, r4, r5
	ldrb	r0, [r0, #T_D]
	bl	dl_byte
	adds	r5, #1
	b	1b
.Lct_search:
	ldr.w	r0, =.Lct_t_search
	bl	dl_str
	ldrh	r0, [r4, #T_D]
	bl	dl_dec
	ldr.w	r0, =.Lct_t_slots
	bl	dl_str
	b.w	.Lct_out

@ --- SWD: "AP R 0C OK 12345678"
.Lct_swd:
	ldrb	r5, [r4, #T_D]			@ request
	ldr.w	r0, =.Lct_t_dp
	tst	r5, #2				@ APnDP
	it	ne
	ldrne	r0, =.Lct_t_ap
	bl	dl_str
	movs	r0, #'W'
	tst	r5, #4				@ RnW
	it	ne
	movne	r0, #'R'
	bl	dl_char
	ubfx	r0, r5, #3, #2			@ A[3:2]
	lsls	r0, r0, #2
	bl	dl_byte
	movs	r0, #' '
	bl	dl_char
	ldr.w	r0, =.Lct_t_ok
	ldrb	r1, [r4, #T_D + 1]		@ ACK
	cmp	r1, #2
	it	eq
	ldreq	r0, =.Lct_t_wait
	cmp	r1, #4
	it	eq
	ldreq	r0, =.Lct_t_fault
	cmp	r1, #7
	it	eq
	ldreq	r0, =.Lct_t_noack
	bl	dl_str
	ldrb	r0, [r4, #T_D + 6]		@ data present?
	cmp	r0, #0
	beq.w	.Lct_out
	movs	r0, #' '
	bl	dl_char
	ldrb	r0, [r4, #T_D + 5]
	bl	dl_hex
	ldrb	r0, [r4, #T_D + 4]
	bl	dl_hex
	ldrb	r0, [r4, #T_D + 3]
	bl	dl_hex
	ldrb	r0, [r4, #T_D + 2]
	bl	dl_hex
	b.w	.Lct_out
.Lct_linereset:
	ldr.w	r0, =.Lct_t_linereset
	bl	dl_str
	ldrh	r0, [r4, #T_D]
	bl	dl_dec
	b.w	.Lct_out

@ --- I3C: "S 7E W ENEC 01 P", "Sr 08 R 12 34"
.Lct_i3c:
	ldrb	r5, [r4, #T_D + 1]		@ I3_*
	ldr.w	r0, =.Lct_t_s
	tst	r5, #I3_SR
	it	ne
	ldrne	r0, =.Lct_t_sr
	bl	dl_str
	ldrb	r0, [r4, #T_D]
	lsrs	r0, r0, #1			@ address
	bl	dl_hex
	ldr.w	r0, =.Lct_t_w
	ldrb	r1, [r4, #T_D]
	tst	r1, #1
	it	ne
	ldrne	r0, =.Lct_t_r
	bl	dl_str
	tst	r5, #I3_NACK
	beq	1f
	ldr.w	r0, =.Lct_t_nack
	bl	dl_str
1:	ldrb	r9, [r4, #T_N]			@ bytes kept
	mov.w	r10, #0
	ldrb	r0, [r4, #T_D]
	cmp	r0, #0xFC			@ 7E write: the first byte is a command
	bne	3f
	cmp.w	r9, #0
	beq	3f
	ldrb	r8, [r4, #T_D + 2]		@ command code
	movs	r0, #' '
	bl	dl_char
	ldr.w	r1, =.Lct_cccs
11:	ldr	r0, [r1, #0]
	cmp	r0, #255
	bhi	12f
	cmp	r0, r8
	beq	13f
	adds	r1, #8
	b	11b
12:	mov	r0, r8
	bl	dl_hex
	b	14f
13:	ldr	r0, [r1, #4]
	bl	dl_str
14:	mov.w	r10, #1
3:	cmp	r10, r9
	bhs	4f
	add.w	r0, r4, r10
	ldrb	r0, [r0, #T_D + 2]
	bl	dl_byte
	ldrb	r0, [r4, #T_D + 10]		@ parity marks
	lsr.w	r0, r0, r10
	tst	r0, #1
	beq	31f
	movs	r0, #'*'
	bl	dl_char
31:	add.w	r10, r10, #1
	b	3b
4:	ldrb	r0, [r4, #T_LEN]
	cmp	r0, #8				@ more than are shown
	bls	5f
	ldr.w	r0, =.Lct_t_open
	bl	dl_str
	ldrb	r0, [r4, #T_LEN]
	bl	dl_dec
	movs	r0, #')'
	bl	dl_char
5:	tst	r5, #I3_STOP
	beq.w	.Lct_out
	ldr.w	r0, =.Lct_t_p
	bl	dl_str
	b.w	.Lct_out
.Lct_daa:
	ldr.w	r0, =.Lct_t_daa
	bl	dl_str
	movs	r5, #0				@ PID, BCR, DCR
1:	add.w	r0, r4, r5
	ldrb	r0, [r0, #T_D]
	cmp	r5, #6
	bhs	2f
	bl	dl_hex
	b	3f
2:	bl	dl_byte
3:	adds	r5, #1
	cmp	r5, #8
	blo	1b
	ldr.w	r0, =.Lct_t_to
	bl	dl_str
	ldrb	r0, [r4, #T_D + 8]
	bl	dl_hex
	ldrb	r5, [r4, #T_D + 9]
	tst	r5, #I3_NACK
	beq	4f
	ldr.w	r0, =.Lct_t_nack
	bl	dl_str
4:	tst	r5, #I3_PARITY
	beq.w	.Lct_out
	ldr.w	r0, =.Lct_t_par
	bl	dl_str
	b.w	.Lct_out
	.ltorg

@ ============================================================================
@ tables and texts
@ ============================================================================
	.p2align 2
.Lct_roms:					@ 1-Wire ROM commands
	.word	0x33, .Lo_read, 0x55, .Lo_match, 0xCC, .Lo_skip, 0xF0, .Lo_search, 0xEC, .Lo_alarm
	.word	0x100, 0
.Lct_cccs:					@ I3C common command codes
	.word	0x00, .Lc_enec, 0x01, .Lc_disec, 0x02, .Lc_as0, 0x03, .Lc_as1, 0x04, .Lc_as2
	.word	0x05, .Lc_as3, 0x06, .Lc_rstdaa, 0x07, .Lc_entdaa, 0x08, .Lc_defslvs, 0x09, .Lc_setmwl
	.word	0x0A, .Lc_setmrl, 0x0B, .Lc_enttm, 0x28, .Lc_setxtime, 0x29, .Lc_setaasa
	.word	0x80, .Lc_enec, 0x81, .Lc_disec, 0x82, .Lc_as0, 0x83, .Lc_as1, 0x84, .Lc_as2
	.word	0x85, .Lc_as3, 0x86, .Lc_rstdaa, 0x87, .Lc_setdasa, 0x88, .Lc_setnewda
	.word	0x89, .Lc_setmwl, 0x8A, .Lc_setmrl, 0x8B, .Lc_getmwl, 0x8C, .Lc_getmrl
	.word	0x8D, .Lc_getpid, 0x8E, .Lc_getbcr, 0x8F, .Lc_getdcr, 0x90, .Lc_getstatus
	.word	0x91, .Lc_getaccmst, 0x93, .Lc_setbrgtgt, 0x94, .Lc_getmxds, 0x95, .Lc_gethdrcap
	.word	0x98, .Lc_setxtime, 0x99, .Lc_getxtime
	.word	0x100, 0
.Lct_t_presence:	.asciz	"reset, presence"
.Lct_t_nopresence:	.asciz	"reset, no presence"
.Lct_t_cmd:	.asciz	"cmd "
.Lct_t_rom:	.asciz	"ROM"
.Lct_t_search:	.asciz	"search: "
.Lct_t_slots:	.asciz	" slots"
.Lct_t_dp:	.asciz	"DP "
.Lct_t_ap:	.asciz	"AP "
.Lct_t_ok:	.asciz	"OK"
.Lct_t_wait:	.asciz	"WAIT"
.Lct_t_fault:	.asciz	"FAULT"
.Lct_t_noack:	.asciz	"no ACK"
.Lct_t_linereset: .asciz "line reset "
.Lct_t_s:	.asciz	"S "
.Lct_t_sr:	.asciz	"Sr "
.Lct_t_w:	.asciz	" W"
.Lct_t_r:	.asciz	" R"
.Lct_t_nack:	.asciz	" NACK"
.Lct_t_open:	.asciz	" ("
.Lct_t_p:	.asciz	" P"
.Lct_t_daa:	.asciz	"DAA "
.Lct_t_to:	.asciz	" >"
.Lct_t_par:	.asciz	" PAR!"
.Lct_t_hdr:	.asciz	"HDR not decoded"
.Lo_read:	.asciz	" Read ROM"
.Lo_match:	.asciz	" Match ROM"
.Lo_skip:	.asciz	" Skip ROM"
.Lo_search:	.asciz	" Search ROM"
.Lo_alarm:	.asciz	" Alarm Search"
.Lc_enec:	.asciz	"ENEC"
.Lc_disec:	.asciz	"DISEC"
.Lc_as0:	.asciz	"ENTAS0"
.Lc_as1:	.asciz	"ENTAS1"
.Lc_as2:	.asciz	"ENTAS2"
.Lc_as3:	.asciz	"ENTAS3"
.Lc_rstdaa:	.asciz	"RSTDAA"
.Lc_entdaa:	.asciz	"ENTDAA"
.Lc_defslvs:	.asciz	"DEFSLVS"
.Lc_setmwl:	.asciz	"SETMWL"
.Lc_setmrl:	.asciz	"SETMRL"
.Lc_enttm:	.asciz	"ENTTM"
.Lc_setxtime:	.asciz	"SETXTIME"
.Lc_setaasa:	.asciz	"SETAASA"
.Lc_setdasa:	.asciz	"SETDASA"
.Lc_setnewda:	.asciz	"SETNEWDA"
.Lc_getmwl:	.asciz	"GETMWL"
.Lc_getmrl:	.asciz	"GETMRL"
.Lc_getpid:	.asciz	"GETPID"
.Lc_getbcr:	.asciz	"GETBCR"
.Lc_getdcr:	.asciz	"GETDCR"
.Lc_getstatus:	.asciz	"GETSTATUS"
.Lc_getaccmst:	.asciz	"GETACCMST"
.Lc_setbrgtgt:	.asciz	"SETBRGTGT"
.Lc_getmxds:	.asciz	"GETMXDS"
.Lc_gethdrcap:	.asciz	"GETHDRCAP"
.Lc_getxtime:	.asciz	"GETXTIME"
	.p2align 2
