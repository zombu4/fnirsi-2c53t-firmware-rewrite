@ uartsend.s - UART request / reply (UI page 8, tool kind TK_UART; design r5 L4 with R12..R21): the
@ generator sends one message as serial bits and the scope shows the decoded reply.  The messages come from
@ the drive file 2:/Serial/SEND.TXT or from the USB command UART_SEND; UART_REPLY reads the answer.
@ Part of the FNIRSI 2C53T firmware rewrite (hand-written Thumb-2 assembly).
@
@ Wiring: GEN = transmit line, CH1 = the line to read (the device's transmit line, or the shared line of a
@ one-wire bus).  The generator DAC gets one table entry per bit: its timer runs at the baud rate and its
@ DMA stream runs once through the table (circular mode off), then the level stays at idle (high).  Closing
@ puts the stream back to the generator's 100 entry circular table.  The settings page 0x08006000 is
@ neither written nor read here.
@
@ SEND.TXT (at most 2047 bytes): the first line "baud format", e.g. "115200 8N1" (baud 1200, 2400, 4800,
@ 9600, 19200, 31250, 38400, 57600 or 115200; data bits 5..8; parity N, E or O; stop bits 1 or 2), then up
@ to 16 lines "name = 01 03 FF" (hex bytes) or "name = "text"" (escapes \r \n \\ \"), 1..64 bytes each.
@ Empty lines and lines starting with # are skipped.
@
@ Keys: 11 / 12 message, 15 send, 5 hex / text, 7 clear and read the file again, 13 / 14 level, 10 / 22 back.

	.syntax unified
	.arch armv7e-m
	.fpu fpv4-sp-d16
	.thumb

	.include "src/parts/reserved_ram.inc"
	.include "src/parts/tools.inc"
	.include "src/parts/sweep.inc"
	.include "src/parts/usb_ctl.inc"

	.equ	RAM_BASE,	0x200000F8
	.equ	DAC,		0x40007400	@ control, +4 software trigger, +0x14 channel 2 data
	.equ	DMA2,		0x40020400	@ status, +4 clear, +0x44 channel 4 control, +0x48 count, +0x50 memory

	@ the block (T_UPTR); word 0 is its tag, as for the measuring block
	.equ	U_STATE,	0x04		@ US_*
	.equ	U_CMD,		0x05		@ UC_*
	.equ	U_SEL,		0x06		@ selected message
	.equ	U_HEX,		0x07		@ 1 = text view, 0 = hex
	.equ	U_NMSG,		0x08		@ messages read from the file
	.equ	U_MSG,		0x09		@ UM_*
	.equ	U_DIRTY,	0x0A		@ draw again
	.equ	U_GOT,		0x0B		@ a decoded capture is in U_RX
	.equ	U_READING,	0x0C		@ the osc task is decoding
	.equ	U_REQ,		0x0D		@ 1 scope change asked, 2 done, 3 failed
	.equ	U_FMT,		0x0E		@ decode format
	.equ	U_RATEIDX,	0x0F		@ decoder rate index
	.equ	U_BAUD,		0x10		@ baud rate
	.equ	U_DEAD,		0x14		@ tick at which the state gives up
	.equ	U_RXFLAGS,	0x19		@ H_* of the capture
	.equ	U_RXCNT,	0x1A		@ bytes in U_RX
	.equ	U_NPTS,		0x20		@ entries of the DAC table
	.equ	U_REPLY,	0x22		@ for UART_REPLY: 0 none, 1 pending, 2 done, 3 no reply
	.equ	U_ERRLINE,	0x24		@ line of the file error
	.equ	U_ECHO,		0x27		@ bytes of the reply that are the sent message
	.equ	U_DRAWN,	0x28		@ tick of the last drawing
	.equ	U_SENT,		0x40		@ the 64 bytes being sent
	.equ	U_SENTLEN,	0x80		@ their number
	.equ	U_RX,		0x90		@ 128 received bytes
	.equ	U_RXF,		0x110		@ their flags
	.equ	U_LINE,		0x190		@ text line, 96 bytes
	.equ	U_MSGS,		0x200		@ 16 messages of MSG_SIZE bytes: name, length, data
	.equ	MSG_SIZE,	82
	.equ	M_LEN,		16
	.equ	M_DATA,		17
	.equ	NMSGS,		16
	.equ	NAME_MAX,	15
	.equ	DATA_MAX,	64
	.equ	U_TABLE,	0x720		@ 800 DAC entries
	.equ	U_DEC,		0xE00		@ decode_stream's block, also the file buffer
	.equ	U_SIZE,		0x1600
	.equ	FILE_MAX,	2048		@ bytes read; a file this long is refused
	.equ	RX_MAX,		128
	.equ	ANSWER_BYTES,	528		@ the buffer ANSWER (parts/usb_ctl.inc)

	.equ	US_IDLE,	0
	.equ	US_ARM,		1		@ waiting for the key task
	.equ	US_WAIT,	2		@ the scope gets 50 ms
	.equ	US_SEND,	3		@ the DMA stream runs
	.equ	US_REPLY,	4		@ waiting for the capture
	.equ	UC_SEND,	1
	.equ	UC_CLEAR,	2
	.equ	UC_USB,		3
	.equ	UM_NONE,	0
	.equ	UM_WAIT,	1
	.equ	UM_NOREPLY,	2
	.equ	UM_REPLY,	3
	.equ	UM_CUT,		4
	.equ	UM_BUSY,	5
	.equ	UM_DRIVE,	6
	.equ	UM_NOFILE,	7
	.equ	UM_LINE,	8
	.equ	UM_LONG,	9
	.equ	H_TAIL,		4		@ decode_stream: cut at the end of the record
	.equ	C_WHITE,	0xFFFF
	.equ	C_MARK,		0x07E0
	.equ	C_WARN,		0xFFE0
	.equ	C_HINT,		0x07FF
	.equ	DRAW_MS,	200

	.section .text.uartsend,"ax",%progbits
	.p2align 2

@ ============================================================================
@ the generator as a serial line
@ ============================================================================

@ ----------------------------------------------------------------------------
@ ua_level - Output: r0 = signal level in 0.1 V (1..30, default 30: stored value + 29 modulo 30, + 1).
@ Leaf; changes r1, r2.
@ ----------------------------------------------------------------------------
	.global	ua_level
	.thumb_func
	.type	ua_level, %function
ua_level:
	ldr	r1, =V4 + V5_PTR		@ the tools block
	ldr	r1, [r1]			@ read it
	movs	r0, #0				@ stored without a block
	cbz	r1, 1f				@ none
	ldr	r0, [r1, #T_TCFG]		@ setup word
	ubfx	r0, r0, #19, #5			@ level field
1:	adds	r0, #29				@ default 3.0 V
	movs	r1, #30				@ values
	udiv	r2, r0, r1			@ quotient
	mls	r0, r1, r2, r0			@ remainder
	adds	r0, #1				@ 1..30
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ ua_high - r0 = level 1..30. Output: r0 = DAC code of the high (idle) level, as the generator's table
@ scales its full scale value. Leaf; changes r1.
@ ----------------------------------------------------------------------------
	.global	ua_high				@ also tool_job (sweep.s)
	.thumb_func
	.type	ua_high, %function
ua_high:
	movw	r1, #4095			@ full scale
	muls	r0, r1, r0			@ x level
	movs	r1, #33				@ full scale level
	udiv	r0, r0, r1			@ scaled
	adds	r0, #20				@ the output floor
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ ua_idle - r0 = DAC code: the output at that level, nothing running: timer and stream off, the value loaded
@ by a software trigger, the trigger source back on the timer.  Interrupts off meanwhile.  Leaf; changes
@ r0..r3, r12.
@ ----------------------------------------------------------------------------
	.global	ua_idle
	.thumb_func
	.type	ua_idle, %function
ua_idle:
	mrs	r12, primask			@ interrupts as they are
	cpsid	i				@ held off
	ldr	r1, =GEN_TMR			@ generator timer
	ldr	r2, [r1]			@ control
	bic	r2, r2, #1			@ stop
	str	r2, [r1]			@ stopped
	ldr	r1, =DMA2			@ the stream
	ldr	r2, [r1, #0x44]			@ control
	bic	r2, r2, #1			@ off
	str	r2, [r1, #0x44]			@ disabled
	ldr	r1, =DAC			@ converter
	ldr	r2, [r1]			@ control
	bic	r2, r2, #0x10000000		@ no DMA requests
	orr	r2, r2, #0x00380000		@ software trigger
	str	r2, [r1]			@ set
	str	r0, [r1, #0x14]			@ channel 2 value
	movs	r3, #2				@ trigger channel 2
	str	r3, [r1, #4]			@ load the output
	orr	r2, r2, #0x00010000		@ channel on
	str	r2, [r1]			@ set
	bic	r2, r2, #0x00380000		@ trigger field
	orr	r2, r2, #0x00100000		@ the timer again
	str	r2, [r1]			@ set
	msr	primask, r12			@ as before
	bx	lr				@ done
	.ltorg

@ ----------------------------------------------------------------------------
@ ua_build - r0 = block: the DAC table of U_SENT: 16 idle entries, per byte a start bit, the data bits
@ lowest first, the parity bit and the stop bits, 16 idle entries.  Output: r0 = entries, also in U_NPTS.
@ Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	ua_build
	.thumb_func
	.type	ua_build, %function
ua_build:
	push	{r4, r5, r6, r7, r8, r9, r10, lr}	@ eight words
	mov	r4, r0				@ r4 = block
	bl	ua_level			@ level
	bl	ua_high				@ its code
	mov	r5, r0				@ r5 = high
	movs	r6, #20				@ r6 = low
	addw	r7, r4, #U_TABLE		@ r7 = next entry
	ldrb	r8, [r4, #U_FMT]		@ r8 = format
	and	r9, r8, #15			@ r9 = data bits
	movs	r0, #16				@ leading idle
1:	strh	r5, [r7], #2			@ high
	subs	r0, #1				@ count
	bne	1b				@ more
	movs	r10, #0				@ r10 = byte number
2:	ldrb	r0, [r4, #U_SENTLEN]		@ bytes to send
	cmp	r10, r0				@ all?
	bhs	7f				@ yes
	add	r0, r4, r10			@ its place
	ldrb	r2, [r0, #U_SENT]		@ r2 = byte
	strh	r6, [r7], #2			@ start bit
	movs	r3, #0				@ r3 = bit number
	movs	r1, #0				@ r1 = parity of the bits sent
3:	lsr	r0, r2, r3			@ the bit
	ands	r0, r0, #1			@ alone
	eors	r1, r0				@ parity
	cmp	r0, #0				@ zero?
	ite	eq				@ yes
	strheq	r6, [r7], #2			@ low
	strhne	r5, [r7], #2			@ high
	adds	r3, #1				@ next bit
	cmp	r3, r9				@ all data bits?
	blo	3b				@ more
	tst	r8, #0x30			@ parity bit?
	beq	5f				@ none
	tst	r8, #0x20			@ odd?
	it	ne				@ yes
	eorne	r1, r1, #1			@ the other value
	cmp	r1, #0				@ zero?
	ite	eq				@ yes
	strheq	r6, [r7], #2			@ low
	strhne	r5, [r7], #2			@ high
5:	strh	r5, [r7], #2			@ stop bit
	tst	r8, #0x40			@ two of them?
	it	ne				@ yes
	strhne	r5, [r7], #2			@ second
	add	r10, r10, #1			@ next byte
	b	2b				@ more
7:	movs	r0, #16				@ trailing idle
8:	strh	r5, [r7], #2			@ high
	subs	r0, #1				@ count
	bne	8b				@ more
	addw	r0, r4, #U_TABLE		@ table start
	subs	r0, r7, r0			@ bytes
	lsrs	r0, r0, #1			@ entries
	strh	r0, [r4, #U_NPTS]		@ kept
	pop	{r4, r5, r6, r7, r8, r9, r10, pc}	@ done

@ ----------------------------------------------------------------------------
@ ua_start - r0 = block: builds the table and starts it: timer and stream off, circular mode off, count and
@ memory address of the table, flags cleared, stream on, timer at the baud rate, DMA requests on, counter
@ on.  Nothing once the tool is closed.  Output: r0 = 1 when started.  Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	ua_start
	.thumb_func
	.type	ua_start, %function
ua_start:
	push	{r4, r5, r6, r7, r8, lr}	@ six words
	mov	r4, r0				@ r4 = block
	bl	ua_build			@ the table
	mov	r5, r0				@ r5 = entries
	ldr	r1, [r4, #U_BAUD]		@ baud
	ldr	r0, =240000000			@ timer clock
	add	r0, r0, r1, lsr #1		@ rounded
	udiv	r6, r0, r1			@ r6 = ticks of a bit
	movw	r0, #0xFFFF			@ one below 65536
	add	r0, r0, r6			@ round up
	lsrs	r7, r0, #16			@ r7 = divider
	add	r0, r6, r7, lsr #1		@ rounded
	udiv	r8, r0, r7			@ r8 = period
	bl	ua_level			@ level
	bl	ua_high				@ idle code
	mov	r6, r0				@ r6 = idle code
	movs	r0, #0				@ not started
	mrs	r12, primask			@ the key task must not close meanwhile
	cpsid	i				@ held off
	ldr	r1, =V4				@ the variables
	ldrb	r2, [r1, #V4_TR_ON]		@ still open?
	cmp	r2, #0				@ closed
	beq	9f				@ nothing
	ldrb	r2, [r1, #V5_KIND]		@ the UART page still?
	cmp	r2, #TK_UART			@ another kind
	bne	9f				@ nothing
	ldrb	r3, [r1, #V4_TR_SESSION]	@ this visit
	orr	r3, r3, #TK_UART << 8		@ its tag
	ldr	r2, [r4, #MB_TAG]		@ the block's
	cmp	r2, r3				@ of an earlier visit?
	bne	9f				@ nothing
	ldr	r2, [r1, #V5_PTR]		@ the tools block
	ldr	r2, [r2, #T_UPTR]		@ the block of this page
	cmp	r2, r4				@ still this one?
	bne	9f				@ nothing
	ldr	r1, =GEN_TMR			@ generator timer
	ldr	r2, [r1]			@ control
	bic	r2, r2, #1			@ stop
	str	r2, [r1]			@ stopped
	ldr	r3, =DAC			@ converter
	ldr	r2, [r3]			@ control
	bic	r2, r2, #0x10000000		@ no DMA requests
	str	r2, [r3]			@ off
	ldr	r0, =DMA2			@ the stream
	ldr	r2, [r0, #0x44]			@ control
	bic	r2, r2, #1			@ off
	str	r2, [r0, #0x44]			@ disabled
	bic	r2, r2, #0x20			@ circular mode off
	str	r2, [r0, #0x44]			@ set
	str	r5, [r0, #0x48]			@ count
	addw	r2, r4, #U_TABLE		@ the table
	str	r2, [r0, #0x50]			@ memory address
	mov	r2, #0xF000			@ channel 4 flags
	str	r2, [r0, #4]			@ cleared
	ldr	r2, [r0, #0x44]			@ control
	orr	r2, r2, #1			@ on
	str	r2, [r0, #0x44]			@ enabled
	str	r6, [r3, #0x14]			@ idle in the holding register
	subs	r2, r7, #1			@ divider register
	str	r2, [r1, #0x28]			@ set
	sub	r2, r8, #1			@ period register
	str	r2, [r1, #0x2c]			@ set
	ldr	r2, [r1, #0x14]			@ event register
	orr	r2, r2, #1			@ load them
	str	r2, [r1, #0x14]			@ update event
	ldr	r2, [r3]			@ converter control
	orr	r2, r2, #0x10000000		@ DMA requests on
	str	r2, [r3]			@ set
	ldr	r2, [r1]			@ timer control
	orr	r2, r2, #1			@ run
	str	r2, [r1]			@ sending
	movs	r0, #1				@ started
9:	msr	primask, r12			@ as before
	pop	{r4, r5, r6, r7, r8, pc}	@ done
	.ltorg

@ ============================================================================
@ key task
@ ============================================================================

@ ----------------------------------------------------------------------------
@ ua_open_hook - (tool_open, page 8 already set): qualifier held, the generator output at idle level.
@ ----------------------------------------------------------------------------
	.global	ua_open_hook
	.thumb_func
	.type	ua_open_hook, %function
ua_open_hook:
	push	{r4, lr}			@ keep lr
	bl	sw_qhold			@ no qualifier while the tool runs
	ldr	r0, =V4 + V5_PTR		@ the tools block
	ldr	r0, [r0]			@ read it (tool_open checked it)
	movs	r1, #1				@ the line goes to idle once the block is there
	strb	r1, [r0, #T_ACT]		@ (tool_job)
	pop	{r4, pc}			@ done

@ ----------------------------------------------------------------------------
@ ua_close_hook - (key task, V4_TR_ON is 0 already): the DMA stream back to the generator's circular table
@ of 100 entries, then the user's table, frequency and output from the untouched bytes 0x20000F50..59,
@ the qualifier back, TOOLS.BIN if changed.  Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	ua_close_hook
	.thumb_func
	.type	ua_close_hook, %function
ua_close_hook:
	push	{r4, lr}			@ keep lr
	ldr	r1, =GEN_TMR			@ generator timer
	ldr	r2, [r1]			@ control
	bic	r2, r2, #1			@ stop
	str	r2, [r1]			@ stopped
	ldr	r3, =DAC			@ converter
	ldr	r2, [r3]			@ control
	bic	r2, r2, #0x10000000		@ no DMA requests
	str	r2, [r3]			@ off
	ldr	r0, =DMA2			@ the stream
	ldr	r2, [r0, #0x44]			@ control
	bic	r2, r2, #1			@ off
	str	r2, [r0, #0x44]			@ disabled
	orr	r2, r2, #0x20			@ circular again
	str	r2, [r0, #0x44]			@ set
	movs	r4, #100			@ entries of a cycle
	str	r4, [r0, #0x48]			@ count
	ldr	r4, =GEN_TABLE			@ the generator's table
	str	r4, [r0, #0x50]			@ memory address
	mov	r4, #0xF000			@ channel 4 flags
	str	r4, [r0, #4]			@ cleared
	ldr	r2, [r3]			@ converter control
	orr	r2, r2, #0x10000000		@ DMA requests on
	bic	r2, r2, #0x00380000		@ trigger field
	orr	r2, r2, #0x00100000		@ the generator timer
	str	r2, [r3]			@ set
	ldr	r2, [r0, #0x44]			@ stream control
	orr	r2, r2, #1			@ on
	str	r2, [r0, #0x44]			@ enabled
	bl	fill_output_waveform_table	@ the user's table
	bl	fn_08029d40			@ the user's frequency, output on or off
	bl	sw_qback			@ software trigger back
	bl	sw_cfg_post			@ setup to the drive
	pop	{r4, pc}			@ done
	.ltorg

@ ----------------------------------------------------------------------------
@ ua_key - r0 = key (key task, tool_key). Output: r0 = 1 consumed, 0 the key goes on. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	ua_key
	.thumb_func
	.type	ua_key, %function
ua_key:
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
	ldr	r5, [r6, #T_UPTR]		@ r5 = block
	cmp	r5, #0				@ not there yet?
	beq	80f				@ taken
	ldrb	r7, [r5, #U_STATE]		@ r7 = state, 0 idle
	cmp	r4, #15				@ send?
	bne	2f				@ no
	movs	r0, #UC_SEND			@ send the selected message
	b	6f				@ hand over
2:	cmp	r4, #5				@ hex / text?
	bne	3f				@ no
	ldrb	r0, [r5, #U_HEX]		@ view
	eor	r0, r0, #1			@ the other
	strb	r0, [r5, #U_HEX]		@ store
	b	70f				@ draw
3:	cmp	r4, #7				@ clear?
	bne	4f				@ no
	movs	r0, #UC_CLEAR			@ clear and read again
	b	6f				@ hand over
4:	cmp	r4, #11				@ message before?
	bne	41f				@ no
	ldrb	r0, [r5, #U_SEL]		@ selected
	cmp	r0, #0				@ the first?
	beq	80f				@ stays
	subs	r0, #1				@ before
	strb	r0, [r5, #U_SEL]		@ store
	b	70f				@ draw
41:	cmp	r4, #12				@ next message?
	bne	5f				@ no
	ldrb	r0, [r5, #U_SEL]		@ selected
	adds	r0, #1				@ next
	ldrb	r1, [r5, #U_NMSG]		@ messages
	cmp	r0, r1				@ past the last?
	bhs	80f				@ stays
	strb	r0, [r5, #U_SEL]		@ store
	b	70f				@ draw
5:	cmp	r4, #13				@ level up?
	it	ne				@ else
	cmpne	r4, #14				@ down?
	bne	80f				@ other key: taken
	cmp	r7, #US_IDLE			@ not while sending
	bne	80f				@ taken
	bl	ua_level			@ 1..30
	cmp	r4, #13				@ up?
	bne	51f				@ no
	cmp	r0, #30				@ at the top?
	bhs	80f				@ stays
	adds	r0, #1				@ up
	b	52f				@ store
51:	cmp	r0, #1				@ at the bottom?
	bls	80f				@ stays
	subs	r0, #1				@ down
52:	cmp	r0, #30				@ the default is stored as 0
	it	eq				@ 3.0 V
	moveq	r0, #0				@ 0
	ldr	r1, [r6, #T_TCFG]		@ setup word
	bfi	r1, r0, #19, #5			@ level field
	str	r1, [r6, #T_TCFG]		@ store
	ldr	r1, [r6, #T_EDIT]		@ user's bits of body bytes 0..3
	orr	r1, r1, #0xF8000000		@ the level field (T_TCFG bits 19..23, behind the box byte)
	str	r1, [r6, #T_EDIT]		@ marked for the merge
	movs	r0, #1				@ changed
	strb	r0, [r6, #T_DIRTY]		@ to be written
	bl	ua_level			@ the new level
	bl	ua_high				@ its code
	bl	ua_idle				@ on the line
	b	70f				@ draw
6:	ldrb	r1, [r5, #U_CMD]		@ a command waiting (UC_USB with its data)?
	cmp	r1, #0				@ the key task runs above the usb task
	bne	70f				@ it stands: the key is dropped
	strb	r0, [r5, #U_CMD]		@ to the display task
70:	movs	r0, #1				@ draw
	strb	r0, [r5, #U_DIRTY]		@ again
	bl	trend_post			@ TR_CODE_SYNC
80:	movs	r0, #1				@ consumed
	pop	{r4, r5, r6, r7, r8, pc}	@ done
	.ltorg

@ ----------------------------------------------------------------------------
@ ua_job - key task (from tool_job): the scope for the reply: CH1 DC, 1 V per division (with the probe),
@ offset -50; CH2 on as it is; the coarsest time base with at least four samples a bit; trigger CH1
@ falling, Single, half way between the levels; running.  U_REQ = 2 done, 3 failed.  Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	ua_job
	.thumb_func
	.type	ua_job, %function
ua_job:
	push	{r4, r5, r6, r7, r8, lr}	@ six words
	sub	sp, #8				@ [sp] = job payload
	ldr	r0, =V4 + V5_PTR		@ the tools block
	ldr	r0, [r0]			@ read it
	cmp	r0, #0				@ none?
	beq	9f				@ nothing
	ldr	r4, [r0, #T_UPTR]		@ r4 = block
	cmp	r4, #0				@ none?
	beq	9f				@ nothing
	ldrb	r0, [r4, #U_REQ]		@ asked?
	cmp	r0, #1				@ yes
	bne	9f				@ no
	movs	r0, #2				@ the scope page for the jobs
	bl	page_borrow			@ trend.s: borrowed
	mov	r6, r0				@ r6 = as it was
	ldr	r7, =RAM_BASE			@ r7 = settings
	movs	r0, #0				@ channel 1
	strb	r0, [sp, #0]			@ payload
	movs	r0, #1				@ enabled
	strb	r0, [sp, #1]			@ payload
	ldrb	r1, [r7, #6]			@ probe
	rsb	r0, r1, r1, lsl #2		@ 3 x probe
	rsb	r0, r0, #6			@ step 6 - 3 x probe
	strb	r0, [sp, #2]			@ payload
	movs	r0, #0xCE			@ offset -50
	strb	r0, [sp, #3]			@ payload
	movs	r0, #1				@ DC
	strb	r0, [sp, #4]			@ payload
	strb	r1, [sp, #5]			@ probe kept
	movs	r0, #0				@ FFT off
	strb	r0, [sp, #6]			@ payload
	mov	r0, sp				@ payload
	bl	job_scope_channel		@ channel 1
	mov	r8, r0				@ r8 = status
	movs	r0, #1				@ channel 2
	strb	r0, [sp, #0]			@ payload
	strb	r0, [sp, #1]			@ enabled
	ldrb	r0, [r7, #3]			@ V/div as it is
	strb	r0, [sp, #2]			@ payload
	ldrb	r0, [r7, #5]			@ offset as it is
	strb	r0, [sp, #3]			@ payload
	ldrb	r0, [r7, #1]			@ coupling, 0 AC
	cmp	r0, #0				@ DC?
	it	ne				@ yes
	movne	r0, #1				@ 1
	strb	r0, [sp, #4]			@ payload
	ldrb	r0, [r7, #7]			@ probe as it is
	strb	r0, [sp, #5]			@ payload
	movs	r0, #0				@ FFT off
	strb	r0, [sp, #6]			@ payload
	mov	r0, sp				@ payload
	bl	job_scope_channel		@ channel 2
	orr	r8, r8, r0			@ any failure
	@ time base: ns of a bit / 4 samples
	ldr	r0, =250000000			@ 1e9 / 4
	ldr	r1, [r4, #U_BAUD]		@ baud
	udiv	r0, r0, r1			@ longest sample spacing
	ldr	r1, =dc_spacing_ns		@ ns per sample
	movs	r2, #19				@ coarsest
1:	ldr	r3, [r1, r2, lsl #2]		@ its spacing
	cmp	r3, r0				@ fine enough?
	bls	2f				@ yes
	subs	r2, #1				@ finer
	cmp	r2, #4				@ the finest used
	bhi	1b				@ try it
2:	strb	r2, [sp, #0]			@ payload
	mov	r0, sp				@ payload
	bl	job_scope_timebase		@ time base
	orr	r8, r8, r0			@ any failure
	@ trigger: CH1, falling, Single, level -50 + 5/4 x level
	movs	r0, #0				@ source CH1
	strb	r0, [sp, #0]			@ payload
	movs	r0, #1				@ falling
	strb	r0, [sp, #1]			@ payload
	bl	ua_level			@ 1..30
	add	r0, r0, r0, lsl #2		@ x 5
	lsrs	r0, r0, #2			@ / 4
	subs	r0, #50				@ from the offset
	strh	r0, [sp, #2]			@ level
	movs	r0, #2				@ Single
	strb	r0, [sp, #4]			@ mode
	mov	r0, sp				@ payload
	bl	job_scope_trigger		@ trigger
	orr	r8, r8, r0			@ any failure
	ldrb	r0, [r7, #0x2e]			@ running?
	cmp	r0, #0				@ stopped
	bne	3f				@ running
	movs	r0, #1				@ wanted: running
	bl	trend_run_set			@ trend.s: run, checked
	orr	r8, r8, r0			@ not running: a failure, nothing is sent
	b	4f				@ done
3:	movs	r0, #2				@ Single
	bl	trend_rearm			@ trend.s: armed again
4:	mov	r0, r6				@ the byte as it was
	bl	page_return			@ trend.s: back, a warning set meanwhile kept
	movs	r0, #2				@ done
	cmp	r8, #0				@ a failure?
	it	ne				@ yes
	movne	r0, #3				@ failed
	strb	r0, [r4, #U_REQ]		@ told to the display task
9:	add	sp, #8				@ drop the payload
	pop	{r4, r5, r6, r7, r8, pc}	@ done
	.ltorg

@ ============================================================================
@ osc task
@ ============================================================================

@ ----------------------------------------------------------------------------
@ uart_tool_capture - decode_single: the Single capture while the UART send page is open.  While a message
@ is going out or its reply is awaited, CH1 is decoded into U_RX.  Output: r0 = 1 when the page is open
@ (the bus decoder then leaves the capture alone), else 0.  Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	uart_tool_capture
	.thumb_func
	.type	uart_tool_capture, %function
uart_tool_capture:
	push	{r4, lr}			@ r4 = block
	ldr	r0, =V4				@ the variables
	ldrb	r1, [r0, #V4_TR_ON]		@ tool open?
	cmp	r1, #0				@ closed
	beq	8f				@ no
	ldrb	r1, [r0, #V5_KIND]		@ which tool
	cmp	r1, #TK_UART			@ UART send?
	bne	8f				@ no
	ldr	r0, [r0, #V5_PTR]		@ the tools block
	cmp	r0, #0				@ none?
	beq	8f				@ no
	ldr	r4, [r0, #T_UPTR]		@ block
	cmp	r4, #0				@ not there yet?
	beq	7f				@ the page's capture, nothing to keep
	ldrb	r0, [r4, #U_STATE]		@ state
	cmp	r0, #US_SEND			@ sending
	it	ne				@ or
	cmpne	r0, #US_REPLY			@ waiting for the reply?
	bne	7f				@ neither
	ldrb	r0, [r4, #U_GOT]		@ one already?
	cmp	r0, #0				@ none
	bne	7f				@ the first counts
	movs	r0, #1				@ the block is in use
	strb	r0, [r4, #U_READING]		@ mark
	addw	r0, r4, #U_DEC			@ decoder block
	movs	r1, #0				@ CH1
	ldrb	r2, [r4, #U_RATEIDX]		@ rate
	adds	r2, #1				@ as selection n
	ldrb	r3, [r4, #U_FMT]		@ format
	bl	decode_stream			@ decode.s: r0 status, r1 count, r3 H_*
	strb	r3, [r4, #U_RXFLAGS]		@ flags
	cmp	r0, #0				@ decoded?
	it	ne				@ no
	movne	r1, #0				@ no bytes
	cmp	r1, #RX_MAX			@ more than fit?
	it	hi				@ yes
	movhi	r1, #RX_MAX			@ the first ones
	strh	r1, [r4, #U_RXCNT]		@ count
	add	r2, r4, #U_DEC + 0x200		@ the characters, 4 bytes each
	movs	r3, #0				@ index
1:	cmp	r3, r1				@ all?
	bhs	2f				@ yes
	add	r0, r4, r3			@ its place
	ldrb	r12, [r2, r3, lsl #2]		@ value
	strb	r12, [r0, #U_RX]		@ kept
	add	r12, r2, r3, lsl #2		@ the entry
	ldrb	r12, [r12, #1]			@ its flags
	strb	r12, [r0, #U_RXF]		@ kept
	adds	r3, #1				@ next
	b	1b				@ more
2:	dmb					@ the bytes before the mark
	movs	r0, #1				@ there
	strb	r0, [r4, #U_GOT]		@ mark
	movs	r0, #0				@ free again
	strb	r0, [r4, #U_READING]		@ mark
7:	movs	r0, #1				@ the page is open
	pop	{r4, pc}			@ done
8:	movs	r0, #0				@ not ours
	pop	{r4, pc}			@ done
	.ltorg

@ ----------------------------------------------------------------------------
@ tool_single_post - r0 = queue, r1 = item, r2 = ticks (osc task, the Single completion that asks the
@ display to redraw the waveform): nothing is posted while a tool page is shown.  Changes r3.
@ ----------------------------------------------------------------------------
	.global	tool_single_post
	.thumb_func
	.type	tool_single_post, %function
tool_single_post:
	ldr	r3, =UI_PAGE			@ the page byte
	ldrb	r3, [r3]			@ read it
	and	r3, r3, #0x7F			@ without the low battery bit
	cmp	r3, #8				@ a tool page?
	bne.w	queue_send_timeout		@ no: post
	movs	r0, #1				@ as sent
	bx	lr				@ done
	.ltorg

@ ============================================================================
@ USB task
@ ============================================================================

@ ----------------------------------------------------------------------------
@ ua_usb_block - Output: r1 = 1 while the UART send page is open, r0 = the block of this visit (tool_owner),
@ 0 until the display task has published it or when the page is not open.  Called with interrupts off.
@ Changes r1..r3.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	ua_usb_block, %function
ua_usb_block:
	ldr	r1, =V4				@ the variables
	ldrb	r0, [r1, #V4_TR_ON]		@ tool open?
	cmp	r0, #0				@ no
	beq	8f				@ not open
	ldrb	r0, [r1, #V5_KIND]		@ which
	cmp	r0, #TK_UART			@ UART send?
	bne	8f				@ no
	push	{r4, lr}
	bl	tool_owner			@ tools.s: the block of this visit
	movs	r1, #1				@ the page is open
	pop	{r4, pc}			@ done
8:	movs	r0, #0				@ no block
	movs	r1, #0				@ not open
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ ua_tuple - r0 = block: the finished reply as its readers may copy it.  Output: r1 = bytes behind the echo,
@ r2 = echo bytes, r3 = 1; all three 0 unless echo <= count <= RX_MAX (the answer then holds it: checked
@ below).  Leaf; keeps r0 and r12.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	ua_tuple, %function
ua_tuple:
	ldrh	r1, [r0, #U_RXCNT]		@ received
	ldrb	r2, [r0, #U_ECHO]		@ of them the echo
	cmp	r1, #RX_MAX			@ more than U_RX holds?
	bhi	8f				@ not a reply
	subs	r1, r1, r2			@ the reply
	blo	8f				@ more echo than bytes
	movs	r3, #1				@ they fit
	bx	lr				@ done
8:	movs	r1, #0				@ no bytes
	movs	r2, #0				@ no echo
	movs	r3, #0				@ they do not fit
	bx	lr				@ done

	.if	RX_MAX + 4 > ANSWER_BYTES	@ status, state, flags, count and the bytes
	.error	"a reply does not fit the answer buffer"
	.endif

@ ----------------------------------------------------------------------------
@ cmd_uart_send - UART_SEND (0x41): payload = 1..64 bytes, sent with the baud rate and format of the page.
@ Status 2 = length, 3 = the UART send page is not open, 4 = a message is on its way.
@ ----------------------------------------------------------------------------
	.global	cmd_uart_send
	.thumb_func
	.type	cmd_uart_send, %function
cmd_uart_send:
	push	{r4, lr}			@ keep lr
	movs	r4, #2				@ r4 = status
	subs	r0, r6, #1			@ length - 1
	cmp	r0, #DATA_MAX			@ 1..64?
	bhs	9f				@ no
	cpsid	i				@ the display task stays out
	bl	ua_usb_block			@ page open?
	movs	r4, #3				@ not open
	cmp	r1, #0				@ no page
	beq	8f				@ status 3
	movs	r4, #4				@ busy
	cmp	r0, #0				@ this visit's block not there yet
	beq	8f				@ status 4
	ldrb	r1, [r0, #U_STATE]		@ state
	ldrb	r2, [r0, #U_CMD]		@ a command waiting?
	orrs	r1, r2				@ either
	bne	8f				@ status 4
	strb	r6, [r0, #U_SENTLEN]		@ length
	movs	r1, #0				@ index
1:	ldrb	r2, [r5, r1]			@ one byte
	add	r3, r0, r1			@ its place
	strb	r2, [r3, #U_SENT]		@ stored
	adds	r1, #1				@ next
	cmp	r1, r6				@ all
	blo	1b				@ more
	movs	r1, #1				@ pending
	strb	r1, [r0, #U_REPLY]		@ for UART_REPLY
	movs	r1, #UC_USB			@ send it
	strb	r1, [r0, #U_CMD]		@ to the display task
	movs	r4, #0				@ accepted
8:	cpsie	i				@ interrupts on
9:	mov	r0, r4				@ status
	movs	r1, #1				@ no data
	bl	answer				@ usb_ctl.s
	pop	{r4, pc}			@ done

@ ----------------------------------------------------------------------------
@ cmd_uart_reply - UART_REPLY (0x42): data = state (0 none, 1 pending, 2 done, 3 no reply), flags of the
@ capture (2 cut at the start, 4 cut at the end, 8 position in the stream unknown), count, the bytes (without
@ the echo of a shared line).  Status 3 = the UART send page is not open, 4 = it is not ready yet.
@ ----------------------------------------------------------------------------
	.global	cmd_uart_reply
	.thumb_func
	.type	cmd_uart_reply, %function
cmd_uart_reply:
	push	{r4, r5, r6, lr}		@ work registers
	movs	r4, #3				@ r4 = status
	movs	r5, #1				@ r5 = answer length
	ldr	r6, =ANSWER + 1			@ r6 = data
	cpsid	i				@ the display task stays out
	bl	ua_usb_block			@ page open?
	cmp	r1, #0				@ no page
	beq	8f				@ status 3
	movs	r4, #4				@ busy
	cmp	r0, #0				@ this visit's block not there yet
	beq	8f				@ status 4
	movs	r4, #0				@ ok
	ldrb	r1, [r0, #U_REPLY]		@ state
	strb	r1, [r6, #0]			@ answer
	ldrb	r1, [r0, #U_RXFLAGS]		@ flags
	strb	r1, [r6, #1]			@ answer
	movs	r1, #0				@ count while not done
	ldrb	r2, [r0, #U_REPLY]		@ state
	cmp	r2, #2				@ done?
	bne	1f				@ no bytes
	bl	ua_tuple			@ r1 = the reply, r2 = the echo, r3 = 1 when they fit
	cmp	r3, #0				@ count, echo and buffer agree?
	bne	3f				@ yes
	movs	r4, #4				@ no: not ready, nothing is copied (r5 is still 1)
	b	8f				@ answer
3:	add	r0, r0, r2			@ behind the echo
1:	strb	r1, [r6, #2]			@ count
	addw	r5, r1, #4			@ status, three bytes, the data
	movs	r2, #0				@ index
2:	cmp	r2, r1				@ all?
	bhs	8f				@ yes
	add	r3, r0, r2			@ source place
	ldrb	r12, [r3, #U_RX]		@ one byte
	add	r3, r6, r2			@ destination
	strb	r12, [r3, #3]			@ copied
	adds	r2, #1				@ next
	b	2b				@ more
8:	cpsie	i				@ interrupts on
	mov	r0, r4				@ status
	mov	r1, r5				@ length
	bl	answer				@ usb_ctl.s
	pop	{r4, r5, r6, pc}		@ done
	.ltorg

@ ============================================================================
@ display task: SEND.TXT
@ ============================================================================

@ ----------------------------------------------------------------------------
@ ua_blank - r0 = character. Output: Z set when it ends a line (NUL, CR or LF).  Leaf; flags only.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	ua_blank, %function
ua_blank:
	cmp	r0, #0				@ end of the file
	it	ne				@ or
	cmpne	r0, #13				@ carriage return
	it	ne				@ or
	cmpne	r0, #10				@ line feed
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ ua_spaces - r5 = position: over spaces and tabs; r0 = the character there.  Leaf; changes r5.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	ua_spaces, %function
ua_spaces:
	ldrb	r0, [r5]			@ character
	cmp	r0, #32				@ space
	it	ne				@ or
	cmpne	r0, #9				@ tab
	bne	9f				@ something else
	adds	r5, #1				@ over it
	b	ua_spaces			@ next
9:	bx	lr				@ done

@ ua_hexdigit - r0 = character. Output: r0 = 0..15, or -1.  Leaf.
	.thumb_func
	.type	ua_hexdigit, %function
ua_hexdigit:
	sub	r1, r0, #48			@ from '0'
	cmp	r1, #10				@ a digit?
	blo	1f				@ yes
	orr	r1, r0, #32			@ lower case
	subs	r1, #97				@ from 'a'
	cmp	r1, #6				@ a..f?
	bhs	8f				@ no
	adds	r1, #10				@ 10..15
1:	mov	r0, r1				@ value
	bx	lr				@ done
8:	mov	r0, #-1				@ not hex
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ ua_parse - r0 = block whose U_DEC holds the file text, NUL terminated.  Fills U_BAUD, U_RATEIDX, U_FMT,
@ U_MSGS and U_NMSG.  Output: r0 = 0, or the number of the line in error (the last line when the header or
@ every message is missing); then U_NMSG is 0 and baud and format are unchanged.  Keeps r4..r11.
@ In the body: r4 block, r5 position, r6 line number, r7 header seen, r8 messages, r9 message entry,
@ r10 length, r11 baud.
@ ----------------------------------------------------------------------------
	.global	ua_parse
	.thumb_func
	.type	ua_parse, %function
ua_parse:
	push	{r4, r5, r6, r7, r8, r9, r10, r11, lr}	@ nine words
	sub	sp, #12				@ [sp] rate index, [sp, #4] format
	mov	r4, r0				@ r4 = block
	addw	r5, r4, #U_DEC			@ r5 = text
	movs	r6, #0				@ line
	movs	r7, #0				@ no header yet
	mov	r8, #0				@ no message yet
	movs	r0, #0				@ none until all lines are good
	strb	r0, [r4, #U_NMSG]		@ none
1:	ldrb	r0, [r5]			@ anything left?
	cmp	r0, #0				@ end
	beq	80f				@ finished
	adds	r6, #1				@ line number
	bl	ua_spaces			@ leading blanks
	cmp	r0, #35				@ '#': comment
	beq	60f				@ skip the line
	bl	ua_blank			@ empty?
	beq	60f				@ skip
	cmp	r7, #0				@ header seen?
	bne	20f				@ a message
	@ header: baud, data bits, parity, stop bits
	movs	r11, #0				@ value
	movs	r2, #0				@ digits
2:	ldrb	r0, [r5]			@ character
	subs	r0, #48				@ digit?
	cmp	r0, #10				@ 0..9
	bhs	3f				@ no
	movs	r1, #10				@ ten
	mul	r11, r11, r1			@ shift
	add	r11, r11, r0			@ add
	adds	r5, #1				@ over it
	adds	r2, #1				@ count
	cmp	r2, #7				@ too long?
	blo	2b				@ more
	b	90f				@ error
3:	ldr	r1, =ua_bauds			@ the rates
	movs	r2, #0				@ entry
4:	ldr	r0, [r1, r2, lsl #2]		@ rate
	cmp	r0, r11				@ same?
	beq	5f				@ found
	adds	r2, #1				@ next
	cmp	r2, #9				@ all
	blo	4b				@ more
	b	90f				@ not a rate
5:	ldr	r1, =ua_ridx			@ decoder indices
	ldrb	r0, [r1, r2]			@ of this rate
	str	r0, [sp, #0]			@ kept
	bl	ua_spaces			@ blanks
	subs	r1, r0, #53			@ data bits from '5'
	cmp	r1, #4				@ 5..8
	bhs	90f				@ error
	subs	r0, #48				@ the number
	str	r0, [sp, #4]			@ format, low nibble
	adds	r5, #1				@ over it
	ldrb	r0, [r5]			@ parity
	and	r0, r0, #0xDF			@ upper case
	movs	r1, #0				@ none
	cmp	r0, #78				@ 'N'
	beq	6f				@ none
	movs	r1, #0x10			@ even
	cmp	r0, #69				@ 'E'
	beq	6f				@ even
	movs	r1, #0x20			@ odd
	cmp	r0, #79				@ 'O'
	bne	90f				@ error
6:	adds	r5, #1				@ over it
	ldrb	r0, [r5]			@ stop bits
	cmp	r0, #49				@ '1'
	beq	7f				@ one
	cmp	r0, #50				@ '2'
	bne	90f				@ error
	orr	r1, r1, #0x40			@ two
7:	adds	r5, #1				@ over it
	ldr	r0, [sp, #4]			@ format
	orrs	r0, r1				@ with parity and stop
	str	r0, [sp, #4]			@ kept
	bl	ua_spaces			@ blanks
	bl	ua_blank			@ end of the line?
	bne	90f				@ junk
	movs	r7, #1				@ header seen
	b	60f				@ next line
	@ message: name = data
20:	cmp	r8, #NMSGS			@ room?
	bhs	90f				@ too many
	movs	r0, #MSG_SIZE			@ bytes of an entry
	mul	r9, r8, r0			@ offset
	add	r9, r9, r4			@ in the block
	add	r9, r9, #U_MSGS			@ r9 = entry
	movs	r10, #0				@ name length
21:	ldrb	r0, [r5]			@ character
	cmp	r0, #61				@ '='
	beq	23f				@ end of the name
	bl	ua_blank			@ line over?
	beq	90f				@ no '='
	adds	r5, #1				@ over it
	cmp	r10, #NAME_MAX			@ longer than kept?
	bhs	21b				@ dropped
	strb	r0, [r9, r10]			@ stored
	add	r10, r10, #1			@ length
	b	21b				@ more
23:	adds	r5, #1				@ over '='
24:	cmp	r10, #0				@ trailing blanks of the name
	beq	90f				@ no name
	sub	r1, r10, #1			@ last
	ldrb	r0, [r9, r1]			@ character
	cmp	r0, #32				@ space
	it	ne				@ or
	cmpne	r0, #9				@ tab
	bne	25f				@ done
	mov	r10, r1				@ shorter
	b	24b				@ again
25:	movs	r0, #0				@ end of the name
	strb	r0, [r9, r10]			@ NUL
	mov	r10, #0				@ r10 = data length
	bl	ua_spaces			@ blanks
	cmp	r0, #34				@ '"'
	bne	40f				@ hex
	adds	r5, #1				@ over it
30:	ldrb	r0, [r5]			@ character
	bl	ua_blank			@ line over?
	beq	90f				@ no closing quote
	adds	r5, #1				@ over it
	cmp	r0, #34				@ closing quote
	beq	34f				@ text done
	cmp	r0, #92				@ backslash
	bne	33f				@ a plain character
	ldrb	r0, [r5]			@ the escape
	adds	r5, #1				@ over it
	cmp	r0, #114			@ 'r'
	it	eq				@ yes
	moveq	r0, #13				@ carriage return
	beq	33f				@ store
	cmp	r0, #110			@ 'n'
	it	eq				@ yes
	moveq	r0, #10				@ line feed
	beq	33f				@ store
	cmp	r0, #92				@ backslash
	it	ne				@ or
	cmpne	r0, #34				@ quote
	bne	90f				@ unknown escape
33:	cmp	r10, #DATA_MAX			@ full?
	bhs	90f				@ too long
	add	r1, r9, r10			@ place
	strb	r0, [r1, #M_DATA]		@ stored
	add	r10, r10, #1			@ length
	b	30b				@ more
34:	bl	ua_spaces			@ blanks
	bl	ua_blank			@ end of the line?
	bne	90f				@ junk
	b	50f				@ message done
40:	ldrb	r0, [r5]			@ character
	bl	ua_blank			@ line over?
	beq	50f				@ message done
	cmp	r0, #32				@ space
	it	ne				@ or
	cmpne	r0, #9				@ tab
	it	ne				@ or
	cmpne	r0, #44				@ comma
	bne	41f				@ a digit
	adds	r5, #1				@ separator
	b	40b				@ more
41:	bl	ua_hexdigit			@ high digit
	adds	r1, r0, #1			@ not hex?
	beq	90f				@ error
	lsls	r11, r0, #4			@ high part
	adds	r5, #1				@ over it
	ldrb	r0, [r5]			@ low digit
	bl	ua_hexdigit			@ value
	adds	r1, r0, #1			@ not hex?
	beq	90f				@ error
	orr	r0, r0, r11			@ the byte
	adds	r5, #1				@ over it
	cmp	r10, #DATA_MAX			@ full?
	bhs	90f				@ too long
	add	r1, r9, r10			@ place
	strb	r0, [r1, #M_DATA]		@ stored
	add	r10, r10, #1			@ length
	b	40b				@ more
50:	cmp	r10, #0				@ any byte?
	beq	90f				@ empty message
	strb	r10, [r9, #M_LEN]		@ length
	add	r8, r8, #1			@ one more message
60:	ldrb	r0, [r5]			@ to the next line
	cmp	r0, #0				@ end of the file
	beq	80f				@ finished
	adds	r5, #1				@ over it
	cmp	r0, #10				@ line feed?
	bne	60b				@ not yet
	b	1b				@ next line
80:	cmp	r7, #0				@ header?
	beq	90f				@ missing
	cmp	r8, #0				@ a message?
	beq	90f				@ none
	strb	r8, [r4, #U_NMSG]		@ messages
	ldr	r0, [sp, #0]			@ rate index
	strb	r0, [r4, #U_RATEIDX]		@ set
	ldr	r0, [sp, #4]			@ format
	strb	r0, [r4, #U_FMT]		@ set
	ldr	r1, =ua_ridx			@ indices
	ldr	r2, [sp, #0]			@ ours
	movs	r3, #0				@ entry
81:	ldrb	r0, [r1, r3]			@ index of this rate
	cmp	r0, r2				@ same?
	beq	82f				@ found
	adds	r3, #1				@ next
	cmp	r3, #8				@ the last entry needs no look
	blo	81b				@ more
82:	ldr	r1, =ua_bauds			@ rates
	ldr	r0, [r1, r3, lsl #2]		@ baud
	str	r0, [r4, #U_BAUD]		@ set
	movs	r0, #0				@ good
	b	99f				@ done
90:	movs	r0, #1				@ at least line 1
	cmp	r6, #0				@ a line read?
	it	ne				@ yes
	movne	r0, r6				@ its number
99:	add	sp, #12				@ drop
	pop	{r4, r5, r6, r7, r8, r9, r10, r11, pc}	@ done
	.ltorg
	.p2align 2
ua_bauds:	.word	1200, 2400, 4800, 9600, 19200, 31250, 38400, 57600, 115200
ua_ridx:	.byte	2, 3, 4, 5, 6, 7, 8, 10, 12
	.p2align 2

@ ----------------------------------------------------------------------------
@ ua_load - r0 = block: reads 2:/Serial/SEND.TXT (storage lock held; not while the drive is shared) and
@ parses it.  U_MSG says what went wrong.  Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	ua_load, %function
ua_load:
	push	{r4, r5, r6, r7, r8, lr}	@ six words
	sub	sp, #8				@ [sp] = bytes read
	mov	r4, r0				@ r4 = block
	movs	r0, #0				@ no message yet
	strb	r0, [r4, #U_NMSG]		@ none
	strb	r0, [r4, #U_SEL]		@ the first
	bl	storage_lock			@ held to 8
	movs	r5, #UM_DRIVE			@ r5 = message
	ldr	r0, =V				@ USB variables
	ldrb	r0, [r0, #V_HOSTDRV]		@ drive shared?
	cmp	r0, #0				@ no
	bne	8f				@ not read
	movs	r5, #UM_NOFILE			@ until it opens
	movw	r0, #0x102c			@ a file object
	bl	alloc_units_of_32_bytes		@ from the allocator
	mov	r6, r0				@ r6 = file object
	cmp	r0, #0				@ no memory?
	beq	8f				@ fail
	ldr	r1, =ua_path			@ the file
	movs	r2, #1				@ read
	bl	file_open			@ open
	cmp	r0, #0				@ there?
	bne	6f				@ no
	movs	r0, #0				@ count preset
	str	r0, [sp]			@ nothing yet
	mov	r0, r6				@ file
	addw	r1, r4, #U_DEC			@ buffer
	mov	r2, #FILE_MAX			@ its size
	mov	r3, sp				@ count
	bl	file_read			@ read
	mov	r7, r0				@ r7 = result
	mov	r0, r6				@ file
	bl	file_close			@ close
	cmp	r7, #0				@ read error?
	bne	6f				@ no file
	ldr	r0, [sp]			@ bytes
	movs	r5, #UM_LONG			@ too long
	cmp	r0, #FILE_MAX			@ the buffer full?
	bhs	6f				@ refused
	addw	r1, r4, #U_DEC			@ buffer
	movs	r2, #0				@ NUL
	strb	r2, [r1, r0]			@ ends the text
	mov	r0, r4				@ block
	bl	ua_parse			@ 0 or the line
	strh	r0, [r4, #U_ERRLINE]		@ kept
	movs	r5, #UM_NONE			@ good
	cmp	r0, #0				@ an error?
	it	ne				@ yes
	movne	r5, #UM_LINE			@ "SEND.TXT line N"
6:	mov	r0, r6				@ file object
	bl	free_units_of_32_bytes		@ back
8:	strb	r5, [r4, #U_MSG]		@ what happened
	bl	storage_unlock			@ release
	add	sp, #8				@ drop
	pop	{r4, r5, r6, r7, r8, pc}	@ done
	.ltorg

@ ============================================================================
@ display task: sending and the reply
@ ============================================================================

@ ----------------------------------------------------------------------------
@ ua_end - r0 = block, r1 = UM_*, r2 = U_REPLY value: the exchange is over, the generator timer stopped.
@ Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	ua_end, %function
ua_end:
	strb	r1, [r0, #U_MSG]		@ message
	strb	r2, [r0, #U_REPLY]		@ for UART_REPLY
	movs	r1, #1				@ draw
	strb	r1, [r0, #U_DIRTY]		@ again
	movs	r1, #0				@ idle
	strb	r1, [r0, #U_REQ]		@ nothing asked
	dmb					@ the result before the state
	strb	r1, [r0, #U_STATE]		@ idle
	push	{r4, lr}
	mov	r4, r0				@ r4 = block
	mrs	r12, primask			@ the key task may be closing
	cpsid	i				@ held off
	bl	tool_owner			@ tools.s: the block of the open visit
	cmp	r0, r4				@ this one?
	bne	9f				@ no: the timer and the flag are not ours
	ldr	r1, =GEN_TMR			@ generator timer
	ldr	r2, [r1]			@ control
	bic	r2, r2, #1			@ stop
	str	r2, [r1]			@ stopped
	ldr	r1, =V4 + V5_PTR		@ the tools block
	ldr	r1, [r1]			@ read it
	movs	r2, #0				@ auto shutdown
	strb	r2, [r1, #T_NOSLEEP]		@ as set
9:	msr	primask, r12			@ as before
	pop	{r4, pc}			@ done

@ ----------------------------------------------------------------------------
@ ua_begin - r0 = block, U_SENT filled: the scope is asked for, then the message goes out. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	ua_begin, %function
ua_begin:
	push	{r4, lr}			@ r4 = block
	sub	sp, #8				@ [sp] = queue item
	mov	r4, r0				@ keep it
	movs	r0, #0				@ zero
	strb	r0, [r4, #U_GOT]		@ no capture yet
	mrs	r12, primask			@ no reader between the members of the reply
	cpsid	i				@ held off
	strb	r0, [r4, #U_REPLY]		@ the published reply is withdrawn first
	strh	r0, [r4, #U_RXCNT]		@ no reply yet
	strb	r0, [r4, #U_ECHO]		@ no echo
	strb	r0, [r4, #U_RXFLAGS]		@ no flags
	movs	r0, #1				@ pending
	strb	r0, [r4, #U_REPLY]		@ published for UART_REPLY
	msr	primask, r12			@ interrupts as before
	strb	r0, [r4, #U_REQ]		@ scope asked
	strb	r0, [r4, #U_DIRTY]		@ draw
	movs	r0, #UM_WAIT			@ "waiting"
	strb	r0, [r4, #U_MSG]		@ message
	movs	r0, #US_ARM			@ waiting for the key task
	strb	r0, [r4, #U_STATE]		@ state
	ldr	r0, =TICKS			@ now
	ldr	r0, [r0]			@ tick
	addw	r0, r0, #2000			@ two seconds
	str	r0, [r4, #U_DEAD]		@ at most
	mrs	r12, primask			@ the key task must not close meanwhile
	cpsid	i				@ held off
	bl	tool_owner			@ tools.s: the block of the open visit
	cmp	r0, r4				@ this one?
	bne	8f				@ no: nothing is reserved
	ldr	r0, =V4 + V5_PTR		@ the tools block
	ldr	r0, [r0]			@ read it
	movs	r1, #1				@ no auto shutdown
	strb	r1, [r0, #T_NOSLEEP]		@ while it runs
8:	msr	primask, r12			@ interrupts as before
	movs	r0, #TOOLJOB_CODE		@ queue code
	str	r0, [sp]			@ on the stack
	ldr	r0, =KEY_QUEUE			@ key queue
	ldr	r0, [r0]			@ handle
	mov	r1, sp				@ the code
	movs	r2, #10				@ a short wait
	bl	queue_send_timeout		@ post
	cmp	r0, #1				@ sent?
	beq	9f				@ yes
	mov	r0, r4				@ block
	movs	r1, #UM_BUSY			@ "scope busy"
	movs	r2, #3				@ no reply
	bl	ua_end				@ over
9:	add	sp, #8				@ drop
	pop	{r4, pc}			@ done

@ ----------------------------------------------------------------------------
@ ua_result - r0 = block, a capture is decoded: the echo of a shared line (the whole message, or nothing
@ but its beginning) is set apart, then done. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	ua_result, %function
ua_result:
	push	{r4, lr}			@ r4 = block
	mov	r4, r0				@ keep it
	ldrh	r0, [r4, #U_RXCNT]		@ received
	ldrb	r1, [r4, #U_SENTLEN]		@ sent
	movs	r2, #0				@ equal leading bytes
1:	cmp	r2, r0				@ all received?
	bhs	2f				@ yes
	cmp	r2, r1				@ all sent?
	bhs	2f				@ yes
	add	r3, r4, r2			@ place
	ldrb	r12, [r3, #U_RX]		@ received
	ldrb	r3, [r3, #U_SENT]		@ sent
	cmp	r12, r3				@ same?
	bne	2f				@ no
	adds	r2, #1				@ next
	b	1b				@ more
2:	cmp	r2, r1				@ the whole message?
	beq	3f				@ its echo
	cmp	r2, r0				@ nothing but its beginning?
	beq	3f				@ its echo
	movs	r2, #0				@ not an echo
3:	strb	r2, [r4, #U_ECHO]		@ bytes set apart
	mov	r0, r4				@ block
	movs	r1, #UM_REPLY			@ "reply"
	ldrb	r2, [r4, #U_RXFLAGS]		@ flags
	tst	r2, #H_TAIL			@ cut at the end?
	it	ne				@ yes
	movne	r1, #UM_CUT			@ "reply (cut)"
	movs	r2, #2				@ done
	bl	ua_end				@ over
	pop	{r4, pc}			@ done

@ ----------------------------------------------------------------------------
@ ua_step - r0 = block (every call): the state machine of one exchange. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	ua_step
	.thumb_func
	.type	ua_step, %function
ua_step:
	push	{r4, r5, r6, lr}		@ work registers
	mov	r4, r0				@ r4 = block
	ldr	r0, =TICKS			@ tick count
	ldr	r5, [r0]			@ r5 = now
	ldr	r6, [r4, #U_DEAD]		@ the end of this state
	subs	r6, r5, r6			@ past it when not negative
	ldrb	r0, [r4, #U_STATE]		@ state
	cmp	r0, #US_ARM			@ scope asked?
	beq	1f				@ yes
	cmp	r0, #US_WAIT			@ settling?
	beq	3f				@ yes
	cmp	r0, #US_SEND			@ sending?
	beq	4f				@ yes
	cmp	r0, #US_REPLY			@ waiting?
	beq	6f				@ yes
	b	9f				@ idle
1:	ldrb	r0, [r4, #U_REQ]		@ answer
	cmp	r0, #2				@ set?
	bne	2f				@ no
	add	r0, r5, #50			@ 50 ms
	str	r0, [r4, #U_DEAD]		@ from now
	movs	r0, #US_WAIT			@ settling
	strb	r0, [r4, #U_STATE]		@ state
	b	9f				@ done
2:	cmp	r0, #3				@ failed?
	beq	8f				@ busy
	cmp	r6, #0				@ too long?
	blt	9f				@ wait
	b	8f				@ busy
3:	cmp	r6, #0				@ settled?
	blt	9f				@ wait
	movs	r0, #US_SEND			@ sending: the capture may come from now on
	strb	r0, [r4, #U_STATE]		@ state
	mov	r0, r4				@ block
	bl	ua_start			@ the DMA stream
	cmp	r0, #0				@ started?
	beq	9f				@ closed meanwhile
	ldrh	r0, [r4, #U_NPTS]		@ bits
	movw	r1, #1000			@ ms
	muls	r0, r1, r0			@ bits x ms
	ldr	r1, [r4, #U_BAUD]		@ baud
	udiv	r0, r0, r1			@ duration
	add	r0, r0, r5			@ from now
	addw	r0, r0, #500			@ margin
	str	r0, [r4, #U_DEAD]		@ latest end
	b	9f				@ done
4:	ldr	r0, =DMA2			@ status
	ldr	r0, [r0]			@ read
	tst	r0, #0x2000			@ channel 4 complete?
	beq	5f				@ no
	addw	r0, r5, #1000			@ one second for the reply
	str	r0, [r4, #U_DEAD]		@ at most
	movs	r0, #US_REPLY			@ waiting
	strb	r0, [r4, #U_STATE]		@ state
	b	9f				@ done
5:	cmp	r6, #0				@ too long?
	blt	9f				@ wait
	b	8f				@ give up
6:	ldrb	r0, [r4, #U_GOT]		@ a capture?
	cmp	r0, #0				@ none
	beq	7f				@ time
	mov	r0, r4				@ block
	bl	ua_result			@ the reply
	b	9f				@ done
7:	cmp	r6, #0				@ a second gone?
	blt	9f				@ wait
	mov	r0, r4				@ block
	movs	r1, #UM_NOREPLY			@ "no reply"
	movs	r2, #3				@ for UART_REPLY
	bl	ua_end				@ over
	b	9f				@ done
8:	mov	r0, r4				@ block
	movs	r1, #UM_BUSY			@ "scope busy"
	movs	r2, #3				@ no reply
	bl	ua_end				@ over
9:	pop	{r4, r5, r6, pc}		@ done
	.ltorg

@ ----------------------------------------------------------------------------
@ ua_command - r0 = block: the command of the key or USB task. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	ua_command, %function
ua_command:
	push	{r4, r5, r6, lr}		@ work registers
	mov	r4, r0				@ r4 = block
	ldrb	r5, [r4, #U_CMD]		@ r5 = command
	cmp	r5, #0				@ none?
	beq	9f				@ nothing
	ldrb	r0, [r4, #U_STATE]		@ state
	cmp	r0, #US_IDLE			@ busy?
	bne	8f				@ dropped
	ldrb	r0, [r4, #U_READING]		@ the decoder still at work?
	cmp	r0, #0				@ no
	bne	9f				@ next time
	cmp	r5, #UC_CLEAR			@ clear?
	bne	1f				@ no
	movs	r0, #0				@ nothing received
	mrs	r12, primask			@ no reader between the members of the reply
	cpsid	i				@ held off
	strb	r0, [r4, #U_REPLY]		@ none: withdrawn before its members change
	strh	r0, [r4, #U_RXCNT]		@ count
	strb	r0, [r4, #U_ECHO]		@ echo
	strb	r0, [r4, #U_RXFLAGS]		@ flags
	strb	r0, [r4, #U_SENTLEN]		@ nothing sent
	msr	primask, r12			@ interrupts as before
	mov	r0, r4				@ block
	bl	ua_load				@ the file again
	b	8f				@ done
1:	cmp	r5, #UC_USB			@ bytes from USB are in U_SENT
	beq	3f				@ send them
	ldrb	r0, [r4, #U_NMSG]		@ messages
	cmp	r0, #0				@ none
	beq	8f				@ nothing to send
	ldrb	r0, [r4, #U_SEL]		@ selected
	movs	r1, #MSG_SIZE			@ entry size
	mla	r6, r0, r1, r4			@ offset
	add	r6, r6, #U_MSGS			@ r6 = message
	ldrb	r0, [r6, #M_LEN]		@ bytes
	strb	r0, [r4, #U_SENTLEN]		@ to send
	movs	r1, #0				@ index
2:	add	r2, r6, r1			@ source
	ldrb	r2, [r2, #M_DATA]		@ byte
	add	r3, r4, r1			@ destination
	strb	r2, [r3, #U_SENT]		@ copied
	adds	r1, #1				@ next
	cmp	r1, r0				@ all
	blo	2b				@ more
3:	mov	r0, r4				@ block
	bl	ua_begin			@ sets the state before the command goes
8:	movs	r0, #0				@ taken
	strb	r0, [r4, #U_CMD]		@ cleared
	movs	r0, #1				@ draw
	strb	r0, [r4, #U_DIRTY]		@ again
9:	pop	{r4, r5, r6, pc}		@ done

@ ----------------------------------------------------------------------------
@ ua_display - r0 = TR_CODE_SYNC (draw now) or 0 (frame timer), display task. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	ua_display
	.thumb_func
	.type	ua_display, %function
ua_display:
	push	{r4, r5, r6, lr}		@ work registers
	mov	r5, r0				@ r5 = draw now
	ldr	r0, =UI_PAGE			@ the page byte
	ldrb	r0, [r0]			@ read it
	and	r0, r0, #0x7F			@ without the low battery bit
	cmp	r0, #8				@ the tool page?
	bne	9f				@ no
	movs	r0, #T_UPTR			@ the pointer
	mov	r1, #U_SIZE			@ bytes
	bl	sw_take				@ block, new or old
	mov	r4, r0				@ r4 = block
	cmp	r0, #0				@ none?
	beq	9f				@ nothing
	cmp	r1, #0				@ new?
	beq	1f				@ no
	ldr	r0, =115200			@ default rate
	str	r0, [r4, #U_BAUD]		@ until the file says else
	movs	r0, #12				@ its decoder index
	strb	r0, [r4, #U_RATEIDX]		@ set
	movs	r0, #8				@ 8N1
	strb	r0, [r4, #U_FMT]		@ set
	movs	r0, #1				@ draw
	strb	r0, [r4, #U_DIRTY]		@ it
	mov	r0, r4				@ block
	bl	ua_load				@ SEND.TXT
1:	mov	r0, r4				@ block
	bl	ua_command			@ key or USB
	mov	r0, r4				@ block
	bl	ua_step				@ states
	cmp	r5, #0				@ asked to draw?
	bne	4f				@ yes
	ldrb	r0, [r4, #U_DIRTY]		@ anything new?
	cmp	r0, #0				@ no
	beq	9f				@ done
	ldr	r0, =TICKS			@ now
	ldr	r0, [r0]			@ tick
	ldr	r1, [r4, #U_DRAWN]		@ last drawing
	subs	r0, r0, r1			@ age
	cmp	r0, #DRAW_MS			@ too soon?
	blo	9f				@ next frame
4:	movs	r0, #0				@ drawn
	strb	r0, [r4, #U_DIRTY]		@ clear first
	ldr	r0, =TICKS			@ now
	ldr	r0, [r0]			@ tick
	str	r0, [r4, #U_DRAWN]		@ at
	mov	r0, r4				@ block
	bl	ua_draw				@ the page
9:	pop	{r4, r5, r6, pc}		@ done
	.ltorg

@ ============================================================================
@ display task: the page
@ ============================================================================

@ ----------------------------------------------------------------------------
@ ua_rows - r0 = bytes, r1 = count, r2 = first line, r3 = lines; r6 = line buffer, r10 = block: the bytes
@ as rows of 12 in hex or 32 as text (other than printable ASCII shown as a dot). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	ua_rows, %function
ua_rows:
	push	{r4, r5, r7, r8, r9, r11, lr}	@ seven words
	sub	sp, #4				@ sp 8-byte aligned
	mov	r4, r0				@ r4 = bytes
	mov	r5, r1				@ r5 = count left
	mov	r8, r2				@ r8 = line
	mov	r9, r3				@ r9 = lines left
1:	add	r7, r10, #U_LINE		@ r7 = next character
	ldrb	r0, [r10, #U_HEX]		@ view
	cmp	r0, #0				@ hex?
	ite	eq				@ yes
	moveq	r11, #12			@ bytes of a hex row
	movne	r11, #32			@ of a text row
2:	cmp	r5, #0				@ bytes left?
	beq	5f				@ no
	cmp	r11, #0				@ room in the row?
	beq	5f				@ no
	ldrb	r0, [r4], #1			@ one byte
	subs	r5, #1				@ left
	sub	r11, r11, #1			@ room
	ldrb	r1, [r10, #U_HEX]		@ view
	cmp	r1, #0				@ hex?
	bne	4f				@ text
	ldr	r1, =ua_digits			@ "0123456789ABCDEF"
	lsrs	r2, r0, #4			@ high digit
	ldrb	r2, [r1, r2]			@ its character
	strb	r2, [r7], #1			@ stored
	and	r0, r0, #15			@ low digit
	ldrb	r0, [r1, r0]			@ its character
	strb	r0, [r7], #1			@ stored
	movs	r0, #32				@ space
	strb	r0, [r7], #1			@ stored
	b	2b				@ more
4:	sub	r1, r0, #32			@ printable 32..126?
	cmp	r1, #95				@ count of them
	it	hs				@ no
	movhs	r0, #46				@ a dot
	strb	r0, [r7], #1			@ stored
	b	2b				@ more
5:	movs	r0, #0				@ end of the row
	strb	r0, [r7]			@ NUL
	mov	r0, r8				@ line
	add	r1, r10, #U_LINE		@ text
	movw	r2, #C_WHITE			@ colour
	bl	tm_line				@ draw
	add	r8, r8, #1			@ next line
	subs	r9, r9, #1			@ lines left
	bne	1b				@ more
	add	sp, #4				@ drop
	pop	{r4, r5, r7, r8, r9, r11, pc}	@ done

@ ----------------------------------------------------------------------------
@ ua_draw - r0 = block: the text page. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	ua_draw, %function
ua_draw:
	push	{r4, r5, r6, r7, r8, r9, r10, lr}	@ eight words
	mov	r10, r0				@ r10 = block
	mov	r0, #LINE_BYTES			@ the drawing buffer
	bl	alloc_units_of_32_bytes		@ from the allocator
	mov	r6, r0				@ r6 = buffer
	cmp	r0, #0				@ no memory?
	bne	1f				@ got it
	bl	trend_nomem			@ say so
	b	99f				@ done
1:	add	r7, r10, #U_LINE		@ r7 = text
	@ line 0: rate, format, level
	movs	r0, #0				@ empty
	strb	r0, [r7]			@ NUL
	mov	r0, r7				@ end
	ldr	r1, =ua_t_title			@ "UART send  "
	bl	tm_cat				@ title
	ldr	r1, [r10, #U_BAUD]		@ baud
	bl	tm_catu				@ number
	movs	r1, #32				@ space
	strb	r1, [r0], #1			@ append
	ldrb	r2, [r10, #U_FMT]		@ format
	and	r1, r2, #15			@ data bits
	adds	r1, #48				@ digit
	strb	r1, [r0], #1			@ append
	movs	r1, #78				@ 'N'
	tst	r2, #0x10			@ even?
	it	ne				@ yes
	movne	r1, #69				@ 'E'
	tst	r2, #0x20			@ odd?
	it	ne				@ yes
	movne	r1, #79				@ 'O'
	strb	r1, [r0], #1			@ append
	movs	r1, #49				@ '1'
	tst	r2, #0x40			@ two stop bits?
	it	ne				@ yes
	movne	r1, #50				@ '2'
	strb	r1, [r0], #1			@ append
	movs	r1, #0				@ end
	strb	r1, [r0]			@ NUL
	ldr	r1, =ua_t_level			@ "  level "
	bl	tm_cat				@ label
	mov	r4, r0				@ r4 = end
	bl	ua_level			@ 0.1 V
	movs	r1, #10				@ ten
	udiv	r2, r0, r1			@ volts
	mls	r1, r1, r2, r0			@ tenths
	adds	r2, #48				@ digit
	strb	r2, [r4], #1			@ append
	movs	r2, #46				@ point
	strb	r2, [r4], #1			@ append
	adds	r1, #48				@ digit
	strb	r1, [r4], #1			@ append
	movs	r1, #86				@ 'V'
	strb	r1, [r4], #1			@ append
	movs	r1, #0				@ end
	strb	r1, [r4]			@ NUL
	movs	r0, #0				@ line 0
	mov	r1, r7				@ text
	movw	r2, #C_MARK			@ colour
	bl	tm_line				@ draw
	movs	r0, #1				@ line 1
	ldr	r1, =ua_t_hint			@ wiring
	movw	r2, #C_HINT			@ colour
	bl	tm_line				@ draw
	@ lines 2..7: the messages around the selected one
	ldrb	r4, [r10, #U_SEL]		@ selected
	subs	r4, #3				@ in the middle
	it	mi				@ before the first
	movmi	r4, #0				@ from the first
	movs	r5, #2				@ r5 = line
2:	movs	r0, #0				@ empty
	strb	r0, [r7]			@ NUL
	movw	r8, #C_WHITE			@ r8 = colour
	ldrb	r0, [r10, #U_NMSG]		@ messages
	cmp	r4, r0				@ inside?
	bhs	3f				@ no
	mov	r0, r7				@ end
	ldr	r1, =ua_t_pad			@ "  "
	ldrb	r2, [r10, #U_SEL]		@ selected
	cmp	r4, r2				@ this one?
	itt	eq				@ yes
	ldreq	r1, =ua_t_sel			@ "> "
	movweq	r8, #C_MARK			@ green
	bl	tm_cat				@ mark
	movs	r1, #MSG_SIZE			@ entry size
	mla	r1, r4, r1, r10			@ offset
	add	r1, r1, #U_MSGS			@ its name
	bl	tm_cat				@ name
3:	mov	r0, r5				@ line
	mov	r1, r7				@ text
	mov	r2, r8				@ colour
	bl	tm_line				@ draw
	adds	r4, #1				@ next message
	adds	r5, #1				@ next line
	cmp	r5, #8				@ lines 2..7
	blo	2b				@ more
	@ line 8: what was sent; lines 9..12: the reply
	addw	r0, r10, #U_SENT		@ sent bytes
	ldrb	r1, [r10, #U_SENTLEN]		@ count
	movs	r2, #8				@ line
	movs	r3, #1				@ one row
	bl	ua_rows				@ draw
	mov	r0, r10				@ block
	bl	ua_tuple			@ r1 = the reply, r2 = the echo (none unless they fit)
	add	r0, r10, #U_RX			@ bytes
	add	r0, r0, r2			@ behind the echo
	movs	r2, #9				@ first line
	movs	r3, #4				@ rows
	bl	ua_rows				@ draw
	@ line 13: status
	movs	r0, #0				@ empty
	strb	r0, [r7]			@ NUL
	ldr	r1, =ua_msgs			@ texts
	ldrb	r0, [r10, #U_MSG]		@ message
	ldr	r1, [r1, r0, lsl #2]		@ its text
	mov	r0, r7				@ end
	bl	tm_cat				@ copy
	ldrb	r1, [r10, #U_MSG]		@ which
	cmp	r1, #UM_LINE			@ a file error?
	bne	4f				@ no
	ldrh	r1, [r10, #U_ERRLINE]		@ line
	bl	tm_catu				@ number
	b	5f				@ draw
4:	cmp	r1, #UM_REPLY			@ a reply?
	it	ne				@ or
	cmpne	r1, #UM_CUT			@ a cut one?
	bne	5f				@ no
	ldr	r1, =ua_t_sp			@ " "
	bl	tm_cat				@ space
	mov	r4, r0				@ text end kept
	mov	r0, r10				@ block
	bl	ua_tuple			@ r1 = the reply, r2 = the echo (none unless they fit)
	mov	r5, r2				@ r5 = echo bytes
	mov	r0, r4				@ text end
	bl	tm_catu				@ number
	ldr	r1, =ua_t_bytes			@ " bytes"
	bl	tm_cat				@ unit
	cmp	r5, #0				@ an echo?
	beq	5f				@ no
	ldr	r1, =ua_t_echo			@ ", echo removed"
	bl	tm_cat				@ say so
5:	movs	r0, #13				@ line 13
	mov	r1, r7				@ text
	movw	r2, #C_WARN			@ colour
	bl	tm_line				@ draw
	movs	r0, #14				@ line 14
	ldr	r1, =ua_t_keys			@ the keys
	movw	r2, #C_HINT			@ colour
	bl	tm_line				@ draw
	mov	r0, r6				@ buffer
	bl	free_units_of_32_bytes		@ back
99:	pop	{r4, r5, r6, r7, r8, r9, r10, pc}	@ done
	.ltorg
	.p2align 2
ua_msgs:	.word	ua_m0, ua_m1, ua_m2, ua_m3, ua_m4, ua_m5, ua_m6, ua_m7, ua_m8, ua_m9
ua_m0:		.asciz	""
ua_m1:		.asciz	"waiting for the reply"
ua_m2:		.asciz	"no reply"
ua_m3:		.asciz	"reply"
ua_m4:		.asciz	"reply (cut)"
ua_m5:		.asciz	"scope busy"
ua_m6:		.asciz	"drive in use"
ua_m7:		.asciz	"no file 2:/Serial/SEND.TXT"
ua_m8:		.asciz	"SEND.TXT line "
ua_m9:		.asciz	"SEND.TXT too long"
ua_path:	.asciz	"2:/Serial/SEND.TXT"
ua_digits:	.ascii	"0123456789ABCDEF"
ua_t_title:	.asciz	"UART send  "
ua_t_level:	.asciz	"  level "
ua_t_hint:	.asciz	"GEN = TX, CH1 = reply: set the level first"
ua_t_pad:	.asciz	"  "
ua_t_sel:	.asciz	"> "
ua_t_sp:	.asciz	" "
ua_t_bytes:	.asciz	" bytes"
ua_t_echo:	.asciz	", echo removed"
ua_t_keys:	.asciz	"15 send 5 hex/text 7 reload 13/14 level"
	.p2align 2
