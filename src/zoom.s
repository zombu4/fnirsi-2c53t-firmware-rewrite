@ zoom.s - the zoom view (UI page 8, tool kind TK_ZOOM; design r5.8 L3 with the correction R9): what the
@ oscilloscope shows now - Y-T, the spectrum while FFT is on, X-Y while XY is on - from a copy of the
@ capture, zoomed and panned with the view engine (src/view.s).  The page is opened and closed by the tool
@ framework (src/tools.s).  The settings page 0x08006000 is neither written nor read here.
@ Part of the FNIRSI 2C53T firmware rewrite (hand-written Thumb-2 assembly).
@
@ Opening, drawing and closing change nothing of the scope: no setting, run state, ring or display array is
@ written, so the measurements and a held or Single capture stay as they are.  Only key 15 runs or stops the
@ scope (design R9), through its own key path; leaving puts the run state of the open back when that key
@ changed it and nothing has changed it since.
@ The settings snapshot of the framework is dropped at open (T_SNAPOK = 0): putting the run byte back from
@ it would undo a Single capture that completed under the page.
@
@ Data: the osc task copies each complete capture (zoom_capture, through zoom_acquired while running and
@ from decode_single after a Single) unless the copy is held or being drawn.  With the scope stopped (and in roll,
@ which has no rings) the display task fills the copy once when it takes the block, with the settings saved
@ at the capture (0x20000EB8.., fn_0803b078, which key 15 runs at STOP, ui_keys_66.s).  The record is one
@ capture in ring order: 2048 interleaved samples (one channel at time base 0..3, built as fn_080242ec
@ builds it) or 1024 per channel.  The spectrum bytes are the scope's own: the running hook comes after
@ compute_spectrum_bytes, so a running copy holds those of its own capture.
@
@ Block (Z_SIZE bytes from the allocator, published in the tools block at T_ZPTR): the display task alone
@ takes it, fills it while it is not yet published, and frees it (zoom_gc).  The osc task writes into a
@ published block only and does not block between reading the pointer and its last write.
@
@ Keys: 13 zoom out, 14 zoom in, 11 / 12 move, 5 other axis (not for the spectrum), 7 reset, 15 run / hold,
@ 10 / 22 back, 1 / 17..19 leave and then act from the page it was opened from.

	.syntax unified
	.arch armv7e-m
	.fpu fpv4-sp-d16
	.thumb

	.include "src/parts/reserved_ram.inc"
	.include "src/parts/tools.inc"

	.equ	RAM_BASE,	0x200000F8
	.equ	UI_PAGE,	0x20001060
	.equ	TEXT_BUF,	0x20008360	@ the shared format buffer (display task)
	.equ	TICKS,		0x200062D4	@ kernel tick count, 1 ms

	.equ	ZB_TAG,		0x00		@ word: (TK_ZOOM << 8) | session
	.equ	ZB_READ,	0x04		@ 1 while the display task draws from the copy
	.equ	ZB_STATE,	0x05		@ 1 = the block holds a capture
	.equ	ZB_HELD,	0x06		@ 1 = held with key 15
	.equ	ZB_SEQ,		0x07		@ counts the copies
	.equ	ZB_DRAWN,	0x08		@ ZB_SEQ of the drawing on the screen
	.equ	ZB_MODE,	0x09		@ ZM_*
	.equ	ZB_MASK,	0x0A		@ bit ch: channel ch is in the copy
	.equ	ZB_IL,		0x0B		@ 1 = interleaved record
	.equ	ZB_TB,		0x0C		@ time base index of the capture
	.equ	ZB_STOP,	0x0D		@ 1 = copied from a stopped scope
	.equ	ZB_VD,		0x0E		@ 2 bytes: V/div step per channel
	.equ	ZB_PROBE,	0x10		@ 2 bytes: probe per channel
	.equ	ZB_POS,		0x12		@ halfword: trigger index in the record
	.equ	ZB_CHMODE,	0x14		@ channel mode byte of the capture
	.equ	ZB_N,		0x16		@ halfword: samples per channel
	.equ	ZB_TICK,	0x18		@ word: tick of the last drawing
	.equ	ZB_VIEW,	0x1C		@ 12 bytes: the view state of this drawing
	.equ	ZB_DATA,	0x28		@ 2048 bytes: the samples (channel 2 from 1024 on)
	.equ	ZB_SPEC,	0x828		@ 2 x 128 bytes: spectrum per channel
	.equ	ZB_COLS,	0x928		@ 3072 bytes: 2 x 301 {top, bottom} rows, or 1024 X-Y points
	.equ	ZB_COLS2,	0xB82		@ rows of channel 2 (ZB_COLS + 602)
	.equ	Z_SIZE,		0x1528		@ bytes of the block

	.equ	ZM_YT,		0		@ traces over time
	.equ	ZM_SPEC,	1		@ spectrum
	.equ	ZM_XY,		2		@ channel 2 over channel 1
	.equ	ZM_ROLL,	3		@ roll time base: nothing to zoom

	.equ	STRIP_BYTES,	26880		@ 320 x 42 x 2
	.equ	STRIP_ROWS,	42		@ rows of a drawing strip
	.equ	TRACE_TOP,	18		@ first row of the strips
	.equ	TRACE_END,	222		@ one past the last
	.equ	ZOOM_MS,	200		@ shortest time between two drawings of new captures
	.equ	W_YT,		301		@ columns of Y-T and spectrum, from x = 9
	.equ	W_XY,		201		@ columns of X-Y, from x = 59
	.equ	H_ROWS,		201		@ rows, from y = 20
	.equ	C_WHITE,	0xFFFF
	.equ	C_CH1,		0xFFE0
	.equ	C_CH2,		0x07FF
	.equ	C_MARK,		0x07E0
	.equ	C_GRID,		0x39E7

	.section .text.zoom,"ax",%progbits
	.p2align 2

@ ============================================================================
@ key task: open, close, keys
@ ============================================================================

@ ----------------------------------------------------------------------------
@ zoom_open_hook - (tool_open, page 8 already set): whole record, and no settings snapshot is kept.
@ Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	zoom_open_hook
	.thumb_func
	.type	zoom_open_hook, %function
zoom_open_hook:
	ldr	r0, =V4 + V5_PTR		@ the tools block
	ldr	r0, [r0]			@ read it (tool_open checked it)
	movs	r1, #0				@ no snapshot:
	strb	r1, [r0, #T_SNAPOK]		@ nothing is put back at close or before a save
	ldr	r1, =RAM_BASE			@ settings
	ldrb	r1, [r1, #0x2e]			@ run flag
	strb	r1, [r0, #T_ZENTRY]		@ the run state to go back to
	movs	r1, #0xFF			@ key 15 not used yet
	strb	r1, [r0, #T_ZLEFT]		@ mark
	adds	r0, #T_VIEW			@ the view state
	b.w	view_reset			@ whole record, whole range

@ ----------------------------------------------------------------------------
@ zoom_close_hook - the run state from before the page comes back when key 15 changed it and nothing changed
@ it since (a Single that completed under the page leaves the scope stopped); zoom_gc frees the block.
@ Output: r0 = 0 done or nothing to do, 1 the run state did not come back (every press was ignored): the
@ state wanted is then kept in T_ZPEND (tools.s says it, saves take it, the next tool open tries again, and
@ the user's own run / stop ends it). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	zoom_close_hook
	.thumb_func
	.type	zoom_close_hook, %function
zoom_close_hook:
	ldr	r0, =V4 + V5_PTR		@ the tools block
	ldr	r0, [r0]			@ read it
	cbz	r0, 9f				@ none
	ldr	r2, =RAM_BASE			@ settings
	ldrb	r2, [r2, #0x2e]			@ run flag
	ldrb	r1, [r0, #T_ZLEFT]		@ as key 15 left it
	cmp	r1, r2				@ still so? (never for 0xFF)
	bne	9f				@ no: leave it
	ldrb	r1, [r0, #T_ZENTRY]		@ at the open
	cmp	r1, r2				@ the same?
	beq	9f				@ nothing to do
	push	{r4, lr}			@ r4 = the run state at the open
	mov	r4, r1				@ kept over the call
	mov	r0, r1				@ wanted
	bl	trend_run_set			@ trend.s: key 15 back, pressed again when missed
	cbz	r0, 1f				@ it is back
	ldr	r1, =V4 + V5_PTR		@ the tools block
	ldr	r1, [r1]			@ read it (checked above)
	adds	r4, #1				@ wanted + 1: 0 means none
	strb	r4, [r1, #T_ZPEND]		@ kept until it is back
1:	pop	{r4, pc}			@ r0 = the result
9:	movs	r0, #0				@ nothing to do
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ zoom_before_save - the settings are about to be written while the zoom view is open (tool_before_save):
@ the run flag reads as zoom_close_hook would leave it. Changes r0..r3 and the flags.
@ ----------------------------------------------------------------------------
	.global	zoom_before_save
	.thumb_func
	.type	zoom_before_save, %function
zoom_before_save:
	ldr	r0, =V4 + V5_PTR		@ the tools block
	ldr	r0, [r0]			@ read it
	cbz	r0, 9f				@ none
	ldr	r2, =RAM_BASE			@ settings
	ldrb	r3, [r2, #0x2e]			@ run flag
	ldrb	r1, [r0, #T_ZLEFT]		@ as key 15 left it
	cmp	r1, r3				@ still so?
	bne	9f				@ no: as it is
	ldrb	r1, [r0, #T_ZENTRY]		@ at the open
	strb	r1, [r2, #0x2e]			@ what is saved
9:	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ zoom_key - r0 = key (key task, tool_key). Output: r0 = 1 consumed, 0 the key goes on. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	zoom_key
	.thumb_func
	.type	zoom_key, %function
zoom_key:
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
	ldr	r5, [r6, #T_ZPTR]		@ r5 = zoom block, 0 before the first drawing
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
	cmp	r4, #15				@ run / hold?
	bne	6f				@ no
	bl	trend_run_toggle		@ as key 15 on the scope page
	ldr	r0, =RAM_BASE			@ settings
	ldrb	r0, [r0, #0x2e]			@ run flag now
	strb	r0, [r6, #T_ZLEFT]		@ as left by this key
	eor	r0, r0, #1			@ stopped: the copy is held
	strb	r0, [r5, #ZB_HELD]		@ store
	b	70f				@ draw
6:	ldrb	r0, [r5, #ZB_MODE]		@ what is shown
	cmp	r0, #ZM_ROLL			@ roll?
	beq	80f				@ no zoom there
	cmp	r0, #ZM_SPEC			@ the spectrum has one axis
	bne	7f				@ not the spectrum
	movs	r0, #0				@ horizontal
	strb	r0, [r6, #T_VIEW + 2]		@ the axis the keys act on
	cmp	r4, #5				@ axis key?
	beq	80f				@ taken, nothing changes
7:	mov	r0, r5				@ the block
	bl	zoom_n				@ items of the record
	mov	r2, r0				@ N
	add	r0, r6, #T_VIEW			@ the view state
	mov	r1, r4				@ key
	bl	view_key			@ zoom, move, axis, reset
	cmp	r0, #1				@ changed?
	bne	80f				@ nothing to draw
70:	bl	trend_post			@ TR_CODE_SYNC: draw now
80:	movs	r0, #1				@ consumed
	pop	{r4, r5, r6, pc}		@ done
90:	movs	r0, #0				@ the key goes on
	pop	{r4, r5, r6, pc}		@ done

@ ----------------------------------------------------------------------------
@ zoom_n - r0 = zoom block. Output: r0 = items of the horizontal axis: samples (Y-T), 128 bins, 201 values
@ (X-Y), 0 in roll. Leaf; changes r1.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	zoom_n, %function
zoom_n:
	ldrb	r1, [r0, #ZB_MODE]		@ what is shown
	cmp	r1, #ZM_YT			@ traces?
	bne	1f				@ no
	ldrh	r0, [r0, #ZB_N]			@ samples of the record
	bx	lr				@ done
1:	cmp	r1, #ZM_SPEC			@ spectrum?
	bne	2f				@ no
	movs	r0, #128			@ bins
	bx	lr				@ done
2:	cmp	r1, #ZM_XY			@ X-Y?
	ite	eq				@ yes
	moveq	r0, #W_XY			@ the values 28..228 across
	movne	r0, #0				@ roll
	bx	lr				@ done

	.ltorg

@ ============================================================================
@ the copy (osc task; display task before the block is published)
@ ============================================================================

@ ----------------------------------------------------------------------------
@ zoom_acquired - osc task, running acquisition (fn_08020e98), after the spectrum of the capture is
@ computed: zoom_capture, unless the software trigger rejected the capture (trigger2.s). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	zoom_acquired
	.thumb_func
	.type	zoom_acquired, %function
zoom_acquired:
	push	{r4, lr}			@ keep lr
	bl	qual_blocked			@ rejected in Normal or Single?
	cbnz	r0, 1f				@ yes: the views keep the old one
	bl	zoom_capture			@ copy
1:	pop	{r4, pc}			@ done

@ ----------------------------------------------------------------------------
@ zoom_capture - osc task, on a complete acquisition: copies it into the published block. Nothing while the
@ copy is held or being drawn, while fn_080242ec took nothing from the rings (byte 0x20000124 set while
@ running), or in Normal mode without a found trigger (the scope keeps the old trace). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	zoom_capture
	.thumb_func
	.type	zoom_capture, %function
zoom_capture:
	ldr	r0, =V4				@ the variables
	ldrb	r1, [r0, #V4_TR_ON]		@ tool page open?
	cmp	r1, #0				@ closed
	beq	9f				@ nothing
	ldrb	r1, [r0, #V5_KIND]		@ which tool
	cmp	r1, #TK_ZOOM			@ the zoom view?
	bne	9f				@ no
	ldr	r0, [r0, #V5_PTR]		@ the tools block
	cmp	r0, #0				@ none?
	beq	9f				@ nothing
	ldr	r0, [r0, #T_ZPTR]		@ the zoom block
	cmp	r0, #0				@ not yet taken?
	beq	9f				@ nothing
	ldrb	r1, [r0, #ZB_READ]		@ being drawn?
	ldrb	r2, [r0, #ZB_HELD]		@ held?
	orrs	r1, r2				@ either
	bne	9f				@ this capture is skipped
	ldr	r1, =RAM_BASE			@ the settings block
	ldrb	r2, [r1, #0x2c]			@ byte 0x20000124
	ldrb	r3, [r1, #0x2e]			@ run flag
	cmp	r2, #0				@ clear: the rings are shown
	beq	1f				@ go on
	cmp	r3, #0				@ set while running: they are not
	bne	9f				@ nothing new on the screen
1:	ldrb	r2, [r1, #0x17]			@ trigger mode
	cmp	r2, #0				@ Normal?
	bne	2f				@ Auto or Single
	ldrsh	r2, [r1, #0xdbc]		@ halfword 0x20000eb4: bit 15 = found
	cmp	r2, #0				@ not found?
	bge	9f				@ the old trace stays
2:	b.w	zoom_copy			@ copy it
9:	bx	lr				@ done

	.ltorg

@ ----------------------------------------------------------------------------
@ zoom_copy - r0 = zoom block: the capture the scope holds now into the block. A stopped scope gives the
@ settings saved at the capture, a running one the live settings. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	zoom_copy, %function
zoom_copy:
	push	{r4, r5, r6, r7, r8, r9, r10, lr}	@ eight words
	mov	r4, r0				@ r4 = block
	ldr	r5, =RAM_BASE			@ r5 = settings block
	ldrb	r0, [r5, #0x2e]			@ run flag
	cmp	r0, #0				@ stopped?
	ite	eq				@ yes
	moveq	r6, #1				@ r6 = 1: stopped
	movne	r6, #0				@ running
	strb	r6, [r4, #ZB_STOP]		@ note it
	cmp	r6, #0				@ running?
	beq	1f				@ yes: the live settings
	ldrb	r7, [r5, #0xdc0]		@ r7 = time base at the capture
	ldrb	r8, [r5, #0xdbe]		@ r8 = channel mode at the capture
	ldrb	r0, [r5, #0xdc1]		@ V/div step of channel 1 then
	ldrb	r1, [r5, #0xdc2]		@ of channel 2
	b	2f				@ store
1:	ldrb	r7, [r5, #0x2d]			@ time base now
	ldrb	r8, [r5, #0x14]			@ channel mode now
	ldrb	r0, [r5, #2]			@ V/div step of channel 1
	ldrb	r1, [r5, #3]			@ of channel 2
2:	strb	r0, [r4, #ZB_VD]		@ channel 1
	strb	r1, [r4, #ZB_VD + 1]		@ channel 2
	ldrb	r0, [r5, #6]			@ probe of channel 1
	strb	r0, [r4, #ZB_PROBE]		@ store
	ldrb	r0, [r5, #7]			@ probe of channel 2
	strb	r0, [r4, #ZB_PROBE + 1]		@ store
	strb	r7, [r4, #ZB_TB]		@ time base
	strb	r8, [r4, #ZB_CHMODE]		@ channel mode
	ldrh	r0, [r5, #0xdbc]		@ halfword 0x20000eb4
	bfc	r0, #15, #17			@ the position without the found bit
	strh	r0, [r4, #ZB_POS]		@ trigger index
	and	r8, r8, #3			@ channels on
	strb	r8, [r4, #ZB_MASK]		@ in the copy
	mov	r9, #ZM_ROLL			@ r9 = what is shown
	cmp	r7, #20				@ roll time base?
	bhs	8f				@ no rings
	mov	r9, #ZM_XY			@ XY on?
	ldrb	r0, [r5, #0x34]			@ byte 0x2000012c
	cmp	r0, #0				@ on
	bne	3f				@ X-Y
	mov	r9, #ZM_SPEC			@ FFT on for a channel?
	ldrb	r0, [r5, #0x0a]			@ channel 1
	ldrb	r1, [r5, #0x0b]			@ channel 2
	orrs	r0, r1				@ either
	bne	3f				@ spectrum
	mov	r9, #ZM_YT			@ the traces
3:	movs	r0, #0				@ one ring per channel
	cmp	r7, #3				@ time base 0..3
	bhi	4f				@ no
	cmp	r8, #3				@ and not both channels
	beq	4f				@ both
	movs	r0, #1				@ interleaved
4:	strb	r0, [r4, #ZB_IL]		@ note it
	addw	r6, r4, #ZB_DATA		@ r6 = destination
	addw	r1, r5, #0x5b0			@ r1 = ring 1 (0x200006a8), ring 2 follows it
	cmp	r0, #0				@ interleaved?
	beq	6f				@ no
	movs	r2, #0				@ r2 = subtracted from even samples
	movs	r3, #0				@ r3 = subtracted from odd samples
	cmp	r8, #1				@ channel 1 alone?
	ite	eq				@ as fn_080242ec
	ldrbeq	r3, [r5, #0x350]		@ byte 0x20000448
	ldrbne	r2, [r5, #0x351]		@ byte 0x20000449
	addw	r7, r1, #0x400			@ r7 = ring 2
	movs	r0, #0				@ r0 = index in the ring
5:	ldrb	r10, [r1, r0]			@ from ring 1
	sub	r10, r10, r2			@ offset
	strb	r10, [r6], #1			@ even sample
	ldrb	r10, [r7, r0]			@ from ring 2
	sub	r10, r10, r3			@ offset
	strb	r10, [r6], #1			@ odd sample
	adds	r0, #1				@ next
	cmp	r0, #1024			@ the whole ring
	blo	5b				@ more
	mov	r0, #2048			@ samples
	b	7f				@ store
6:	movs	r0, #0				@ offset: both rings as they are
61:	ldr	r2, [r1, r0]			@ one word
	str	r2, [r6, r0]			@ copy
	adds	r0, #4				@ next
	cmp	r0, #2048			@ both rings
	blo	61b				@ more
	mov	r0, #1024			@ samples per channel
7:	strh	r0, [r4, #ZB_N]			@ record length
	cmp	r9, #ZM_SPEC			@ spectrum?
	bne	8f				@ no
	movs	r6, #0				@ r6 = channels with a spectrum
	movs	r7, #0				@ r7 = channel
71:	mrs	r8, primask			@ the slot is not freed while it is read
	cpsid	i				@ hold the other tasks off
	add	r0, r5, r7			@ per channel
	ldrb	r0, [r0, #0x0a]			@ FFT on?
	cmp	r0, #0				@ off
	beq	74f				@ none
	add	r0, r5, r7, lsl #2		@ per channel
	ldr	r1, [r0, #0x0c]			@ its spectrum slot 0x20000104
	cmp	r1, #0				@ not computed?
	beq	74f				@ none
	addw	r2, r4, #ZB_SPEC		@ destination
	add	r2, r2, r7, lsl #7		@ 128 bytes per channel
	movs	r0, #0				@ offset
72:	ldr	r3, [r1, r0]			@ one word
	str	r3, [r2, r0]			@ copy
	adds	r0, #4				@ next
	cmp	r0, #128			@ all bins
	blo	72b				@ more
	movs	r0, #1				@ bit of the channel
	lsls	r0, r7				@ its place
	orrs	r6, r0				@ present
74:	msr	primask, r8			@ interrupts as before
	adds	r7, #1				@ next channel
	cmp	r7, #2				@ both
	blo	71b				@ the other one
	strb	r6, [r4, #ZB_MASK]		@ the spectra in the copy
8:	strb	r9, [r4, #ZB_MODE]		@ what is shown
	movs	r0, #1				@ a capture is there
	strb	r0, [r4, #ZB_STATE]		@ mark
	ldrb	r0, [r4, #ZB_SEQ]		@ copies so far
	adds	r0, #1				@ one more
	strb	r0, [r4, #ZB_SEQ]		@ new data to draw
	pop	{r4, r5, r6, r7, r8, r9, r10, pc}	@ done

	.ltorg

@ ============================================================================
@ display task
@ ============================================================================

@ ----------------------------------------------------------------------------
@ zoom_gc - display task (tool_display): frees the block once the zoom view it belongs to is closed.
@ Changes r0..r3, r12 and the flags; keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	zoom_gc
	.thumb_func
	.type	zoom_gc, %function
zoom_gc:
	ldr	r1, =V4				@ the variables
	ldr	r2, [r1, #V5_PTR]		@ the tools block
	cmp	r2, #0				@ none?
	beq	9f				@ nothing
	ldr	r0, [r2, #T_ZPTR]		@ the zoom block
	cmp	r0, #0				@ none?
	beq	9f				@ nothing
	ldrb	r3, [r1, #V4_TR_ON]		@ tool page open?
	cmp	r3, #0				@ closed
	beq	1f				@ free it
	ldrb	r3, [r1, #V4_TR_SESSION]	@ the session
	orr	r3, r3, #TK_ZOOM << 8		@ tag of a block of this visit
	ldrb	r1, [r1, #V5_KIND]		@ the kind open
	cmp	r1, #TK_ZOOM			@ the zoom view?
	bne	1f				@ no: free it
	ldr	r1, [r0, #ZB_TAG]		@ the block's tag
	cmp	r1, r3				@ this visit?
	beq	9f				@ keep it
1:	mrs	r1, primask			@ unpublish first
	cpsid	i				@ hold the osc task off
	movs	r3, #0				@ no block
	str	r3, [r2, #T_ZPTR]		@ gone for the osc task
	msr	primask, r1			@ interrupts as before
	b.w	free_units_of_32_bytes		@ back to the allocator
9:	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ zoom_display - r0 = TR_CODE_SYNC (draw now) or 0 (frame timer), display task. Takes the block once
@ ("no memory" when that fails), draws on TR_CODE_SYNC and, for a new capture, every ZOOM_MS.
@ Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	zoom_display
	.thumb_func
	.type	zoom_display, %function
zoom_display:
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
	ldr	r6, [r4, #T_ZPTR]		@ r6 = zoom block
	cmp	r6, #0				@ taken?
	bne	3f				@ yes
	ldrb	r7, [r5, #V4_TR_SESSION]	@ r7 = session
	ldrb	r0, [r5, #V4_TR_NOMEM]		@ refused in
	cmp	r0, r7				@ this visit?
	beq	9f				@ said already
	movw	r0, #Z_SIZE			@ the block
	bl	alloc_units_of_32_bytes		@ from the allocator
	mov	r6, r0				@ r6 = block
	cmp	r0, #0				@ no memory?
	bne	1f				@ got it
	strb	r7, [r5, #V4_TR_NOMEM]		@ note the visit
	bl	trend_nomem			@ say so
	b	9f				@ done
1:	movw	r1, #Z_SIZE			@ all of it
	bl	trend_zero			@ cleared
	orr	r0, r7, #TK_ZOOM << 8		@ tag
	str	r0, [r6, #ZB_TAG]		@ of this visit
	ldr	r0, =RAM_BASE			@ the settings block
	ldrb	r1, [r0, #0x2e]			@ run flag
	cmp	r1, #0				@ stopped?
	beq	2f				@ yes: take the held capture
	ldrb	r1, [r0, #0x2d]			@ time base
	cmp	r1, #20				@ roll?
	blo	21f				@ no: the osc task brings the captures
2:	mov	r0, r6				@ not published yet: nobody else writes it
	bl	zoom_copy			@ fill
21:	dmb					@ the contents before the pointer
	str	r6, [r4, #T_ZPTR]		@ published
	mov	r8, #1				@ draw now
3:	ldr	r0, =TICKS			@ now
	ldr	r7, [r0]			@ r7 = tick
	cmp	r8, #0				@ asked to draw?
	bne	4f				@ yes
	ldrb	r0, [r6, #ZB_SEQ]		@ copies
	ldrb	r1, [r6, #ZB_DRAWN]		@ drawn
	cmp	r0, r1				@ anything new?
	beq	9f				@ no
	ldr	r0, [r6, #ZB_TICK]		@ last drawing
	subs	r0, r7, r0			@ age
	cmp	r0, #ZOOM_MS			@ too soon?
	blo	9f				@ next frame
4:	str	r7, [r6, #ZB_TICK]		@ drawn at
	movs	r0, #1				@ reading
	strb	r0, [r6, #ZB_READ]		@ the osc task leaves the copy alone
	dmb					@ before the first read
	ldrb	r0, [r6, #ZB_SEQ]		@ this copy
	strb	r0, [r6, #ZB_DRAWN]		@ is drawn
	ldr	r0, [r4, #T_VIEW]		@ the view state: zooms and axis
	str	r0, [r6, #ZB_VIEW]		@ one set for the whole drawing
	ldr	r0, [r4, #T_VIEW + 4]		@ position
	str	r0, [r6, #ZB_VIEW + 4]		@ copy
	ldr	r0, [r4, #T_VIEW + 8]		@ centre
	str	r0, [r6, #ZB_VIEW + 8]		@ copy
	mov	r0, r6				@ the block
	bl	zoom_draw			@ the page
	dmb					@ after the last read
	movs	r0, #0				@ done
	strb	r0, [r6, #ZB_READ]		@ the copy may change again
9:	pop	{r4, r5, r6, r7, r8, pc}	@ done

	.ltorg

@ ----------------------------------------------------------------------------
@ zoom_row - r0 = value, r1 = lowest, r2 = highest of the full range, r3 = view state: view_row on 201
@ rows. Output: r0 = row, r1 = inside. Changes r2, s0..s5 and the flags.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	zoom_row, %function
zoom_row:
	vmov	s0, r0				@ value
	vcvt.f32.s32	s0, s0			@ as float
	vmov	s1, r1				@ lowest
	vcvt.f32.s32	s1, s1			@ as float
	vmov	s2, r2				@ highest
	vcvt.f32.s32	s2, s2			@ as float
	mov	r0, r3				@ view state
	movs	r1, #H_ROWS			@ rows
	b.w	view_row			@ map it

@ ----------------------------------------------------------------------------
@ zoom_cols - r0 = samples of one channel (bytes), r1 = output (301 {top, bottom} rows), r2 = 0 traces
@ (values 28..228, columns joined), 1 spectrum (0..50, bars from the bottom), r3 = zoom block. Every
@ column takes the smallest and largest of its items, so a single spike stays. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	zoom_cols, %function
zoom_cols:
	push	{r4, r5, r6, r7, r8, r9, r10, r11, lr}	@ nine words
	sub	sp, #4				@ [sp] = smallest of the column, sp 8-byte aligned
	mov	r8, r0				@ r8 = samples
	mov	r9, r1				@ r9 = output
	mov	r10, r2				@ r10 = spectrum flag
	add	r7, r3, #ZB_VIEW		@ r7 = view state
	mov	r0, r3				@ block
	bl	zoom_n				@ items
	mov	r5, r0				@ r5 = N
	movw	r11, #0xFFFF			@ r11 = column before, none
	movs	r6, #0				@ r6 = column
1:	mov	r0, r7				@ view
	mov	r1, r5				@ N
	mov	r2, r6				@ column
	movw	r3, #W_YT			@ columns
	bl	view_columns			@ r0 = first item, r1 = last
	ldrb	r3, [r8, r0]			@ smallest
	mov	r12, r3				@ largest
2:	ldrb	r2, [r8, r0]			@ one item
	cmp	r2, r3				@ smaller?
	it	lo				@ yes
	movlo	r3, r2				@ smallest
	cmp	r2, r12				@ larger?
	it	hi				@ yes
	movhi	r12, r2				@ largest
	adds	r0, #1				@ next item
	cmp	r0, r1				@ up to the last
	bls	2b				@ more
	str	r3, [sp]			@ keep the smallest
	mov	r0, r12				@ largest value: the top
	movs	r1, #28				@ lowest of the screen
	movs	r2, #228			@ highest
	cmp	r10, #0				@ spectrum?
	itt	ne				@ yes
	movne	r1, #0				@ bins are 0..50
	movne	r2, #50				@ full
	mov	r3, r7				@ view
	bl	zoom_row			@ top row
	mov	r4, r0				@ r4 = top
	cmp	r10, #0				@ spectrum?
	beq	3f				@ no
	movs	r0, #H_ROWS - 1			@ bars stand on the bottom row
	b	5f				@ store
3:	ldr	r0, [sp]			@ smallest value: the bottom
	movs	r1, #28				@ lowest
	movs	r2, #228			@ highest
	mov	r3, r7				@ view
	bl	zoom_row			@ bottom row
	mov	r1, r11				@ column before
	orr	r11, r4, r0, lsl #8		@ this one, as it is
	movw	r2, #0xFFFF			@ none?
	cmp	r1, r2				@ first column
	beq	5f				@ nothing to join
	lsrs	r2, r1, #8			@ bottom before
	uxtb	r1, r1				@ top before
	cmp	r2, r4				@ all of it above this one?
	bhs	4f				@ no
	mov	r4, r2				@ reach up to it
	b	5f				@ store
4:	cmp	r1, r0				@ all of it below?
	it	hi				@ yes
	movhi	r0, r1				@ reach down to it
5:	strb	r4, [r9], #1			@ top
	strb	r0, [r9], #1			@ bottom
	adds	r6, #1				@ next column
	movw	r0, #W_YT			@ all columns
	cmp	r6, r0				@ done?
	blo	1b				@ more
	add	sp, #4				@ drop the local
	pop	{r4, r5, r6, r7, r8, r9, r10, r11, pc}	@ done

@ ----------------------------------------------------------------------------
@ zoom_points - r0 = zoom block: the X-Y sample pairs as {column 0..200, row 0..200, inside} into
@ ZB_COLS. Channel 1 across (28..228 = the frame unzoomed), channel 2 up. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	zoom_points, %function
zoom_points:
	push	{r4, r5, r6, r7, r8, lr}	@ six words
	mov	r4, r0				@ r4 = block
	add	r7, r0, #ZB_VIEW		@ r7 = view state
	addw	r8, r0, #ZB_COLS		@ r8 = output
	movs	r5, #0				@ r5 = pair
1:	add	r0, r4, r5			@ per pair
	ldrb	r2, [r0, #ZB_DATA]		@ channel 1
	cmp	r2, #28				@ left of the frame?
	it	lo				@ yes
	movlo	r2, #28				@ the edge, as the scope
	cmp	r2, #228			@ right of it?
	it	hi				@ yes
	movhi	r2, #228			@ the edge
	subs	r2, #28				@ item 0..200
	mov	r0, r7				@ view
	movs	r1, #W_XY			@ items
	movs	r3, #W_XY			@ columns
	bl	view_column_of			@ column of the value, may be outside
	movs	r6, #1				@ r6 = inside
	cmp	r0, #0				@ left?
	itt	lt				@ yes
	movlt	r0, #0				@ clamp
	movlt	r6, #0				@ outside
	cmp	r0, #W_XY - 1			@ right?
	itt	gt				@ yes
	movgt	r0, #W_XY - 1			@ clamp
	movgt	r6, #0				@ outside
	strb	r0, [r8, #0]			@ column
	addw	r0, r4, #ZB_DATA + 1024		@ channel 2
	ldrb	r0, [r0, r5]			@ its sample
	movs	r1, #28				@ lowest
	movs	r2, #228			@ highest
	mov	r3, r7				@ view
	bl	zoom_row			@ row, inside
	strb	r0, [r8, #1]			@ row
	ands	r6, r1				@ inside on both axes
	strb	r6, [r8, #2]			@ flag
	add	r8, r8, #3			@ next point
	adds	r5, #1				@ next pair
	cmp	r5, #1024			@ the whole capture
	blo	1b				@ more
	pop	{r4, r5, r6, r7, r8, pc}	@ done

@ ----------------------------------------------------------------------------
@ drawing into the strip: r6 = buffer, r9 = colour, r10 = first screen row, r11 = rows.
@ zoom_pixel - r0 = x, r1 = y (screen); nothing outside the strip. Leaf; changes r2, r3 and the flags.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	zoom_pixel, %function
zoom_pixel:
	sub	r2, r1, r10			@ row in the strip
	cmp	r2, r11				@ outside (also above)?
	bhs	9f				@ yes
	movw	r3, #320			@ width
	mla	r2, r2, r3, r0			@ pixel index
	strh	r9, [r6, r2, lsl #1]		@ the pixel
9:	bx	lr				@ done

@ zoom_vline - r0 = x, r1 = first row, r2 = last row (screen). Keeps r4..r11.
	.thumb_func
	.type	zoom_vline, %function
zoom_vline:
	push	{r4, lr}			@ r4 = last row
	mov	r4, r2				@ keep it
1:	bl	zoom_pixel			@ one pixel
	adds	r1, #1				@ next row
	cmp	r1, r4				@ up to the last
	ble	1b				@ more
	pop	{r4, pc}			@ done

@ zoom_line - r0 = x0, r1 = y0, r2 = x1, r3 = y1 (screen): a straight line (error accumulation).
@ Keeps r4..r11.
	.thumb_func
	.type	zoom_line, %function
zoom_line:
	push	{r4, r5, r7, r8, lr}		@ work registers (zoom_pixel uses r6, r9..r11)
	sub	sp, #12				@ [sp] dx, [sp,#4] dy (zero or less)
	mov	r4, r2				@ r4 = x1
	mov	r5, r3				@ r5 = y1
	mov.w	r7, #1				@ r7 = x step
	subs	r2, r4, r0			@ x1 - x0
	itt	mi				@ leftwards
	rsbmi	r2, r2, #0			@ distance
	movmi	r7, #-1				@ step
	mov.w	r8, #1				@ r8 = y step
	subs	r3, r5, r1			@ y1 - y0
	ite	mi				@ upwards
	movmi	r8, #-1				@ step; r3 is minus the distance already
	rsbpl	r3, r3, #0			@ r3 = minus the distance
	str	r2, [sp, #0]			@ dx
	str	r3, [sp, #4]			@ dy
	add	r12, r2, r3			@ error
1:	bl	zoom_pixel			@ the point
	cmp	r0, r4				@ at the end?
	bne	2f				@ no
	cmp	r1, r5				@ both
	beq	9f				@ yes
2:	lsl	r2, r12, #1			@ twice the error
	ldr	r3, [sp, #4]			@ dy
	cmp	r2, r3				@ step across?
	blt	3f				@ no
	add	r12, r12, r3			@ error
	add	r0, r0, r7			@ x
3:	ldr	r3, [sp, #0]			@ dx
	cmp	r2, r3				@ step down?
	bgt	1b				@ no
	add	r12, r12, r3			@ error
	add	r1, r1, r8			@ y
	b	1b				@ next point
9:	add	sp, #12				@ drop dx, dy
	pop	{r4, r5, r7, r8, pc}		@ done

@ ----------------------------------------------------------------------------
@ zoom_grid - r0 = left column, r1 = right column of the frame: dotted lines every 25 px in the strip.
@ Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	zoom_grid, %function
zoom_grid:
	push	{r4, r5, r7, r8, r9, lr}	@ six words
	mov	r4, r0				@ r4 = left
	mov	r5, r1				@ r5 = right
	movw	r9, #C_GRID			@ grid colour
	mov	r7, r10				@ r7 = screen row
	add	r8, r10, r11			@ r8 = end of the strip
1:	subs	r0, r7, #20			@ row of the frame
	cmp	r0, #H_ROWS - 1			@ outside 0..200 (also above)?
	bhi	5f				@ yes
	movs	r1, #25				@ division
	udiv	r2, r0, r1			@ whole divisions
	mls	r2, r1, r2, r0			@ rest
	movs	r1, #5				@ dots along a division line
	cmp	r2, #0				@ a division line?
	beq	2f				@ yes
	udiv	r3, r0, r1			@ fives
	mls	r3, r1, r3, r0			@ rest
	cmp	r3, #0				@ a dotted row?
	bne	5f				@ no
	movs	r1, #25				@ a dot on each vertical line
2:	mov	r12, r1				@ step
	mov	r0, r4				@ x
3:	mov	r1, r7				@ y
	bl	zoom_pixel			@ dot
	add	r0, r0, r12			@ next
	cmp	r0, r5				@ inside the frame
	ble	3b				@ more
5:	adds	r7, #1				@ next row
	cmp	r7, r8				@ in the strip
	blo	1b				@ more
	pop	{r4, r5, r7, r8, r9, pc}	@ done

@ ----------------------------------------------------------------------------
@ zoom_strip - r4 = zoom block, r5 = what to draw (ZM_*, ZM_ROLL = the grid only), r6, r10, r11 = strip:
@ grid, trigger mark and traces. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	zoom_strip, %function
zoom_strip:
	push	{r4, r5, r6, r7, r8, r9, lr}	@ seven words
	sub	sp, #4				@ sp 8-byte aligned
	movs	r0, #9				@ frame of the traces
	movw	r1, #309			@ 9..309
	cmp	r5, #ZM_XY			@ X-Y?
	itt	eq				@ yes
	moveq	r0, #59				@ its frame
	movweq	r1, #259			@ 59..259
	bl	zoom_grid			@ grid
	cmp	r5, #ZM_ROLL			@ nothing to draw?
	beq	9f				@ done
	cmp	r5, #ZM_XY			@ X-Y?
	beq	6f				@ lines between the points
	cmp	r5, #ZM_YT			@ traces: the trigger mark
	bne	2f				@ not on the spectrum
	add	r0, r4, #ZB_VIEW		@ view
	ldrh	r1, [r4, #ZB_N]			@ items
	ldrh	r2, [r4, #ZB_POS]		@ trigger index
	movw	r3, #W_YT			@ columns
	bl	view_column_of			@ its column
	movw	r1, #W_YT - 1			@ last column
	cmp	r0, r1				@ outside (also left)?
	bhi	2f				@ yes
	adds	r0, #9				@ screen x
	movw	r9, #C_MARK			@ green
	movs	r1, #20				@ top
1:	bl	zoom_pixel			@ dot
	adds	r1, #4				@ dotted
	cmp	r1, #220			@ to the bottom
	ble	1b				@ more
2:	movs	r7, #0				@ r7 = channel
3:	ldrb	r0, [r4, #ZB_MASK]		@ channels in the copy
	lsrs	r0, r7				@ this one
	lsls	r0, r0, #31			@ bit 0
	beq	5f				@ off
	movw	r9, #C_CH1			@ colour
	addw	r8, r4, #ZB_COLS		@ rows of channel 1
	cmp	r7, #0				@ channel 2?
	itt	ne				@ yes
	movwne	r9, #C_CH2			@ its colour
	addwne	r8, r4, #ZB_COLS2		@ its rows
	movs	r5, #9				@ r5 = screen x
4:	ldrb	r1, [r8], #1			@ top
	ldrb	r2, [r8], #1			@ bottom
	adds	r1, #20				@ screen row
	adds	r2, #20				@ screen row
	mov	r0, r5				@ x
	bl	zoom_vline			@ the column
	adds	r5, #1				@ next
	cmp	r5, #9 + W_YT			@ all columns
	blo	4b				@ more
5:	adds	r7, #1				@ next channel
	cmp	r7, #2				@ both
	blo	3b				@ the other
	b	9f				@ done
6:	movw	r9, #C_CH1			@ X-Y colour
	addw	r8, r4, #ZB_COLS		@ points
	movs	r7, #0				@ r7 = segment
	movw	r5, #1023			@ segments
7:	ldrb	r0, [r8, #2]			@ first end inside
	ldrb	r1, [r8, #5]			@ second end
	orrs	r0, r1				@ either
	beq	8f				@ both outside
	ldrb	r0, [r8, #0]			@ x0
	ldrb	r1, [r8, #1]			@ y0
	ldrb	r2, [r8, #3]			@ x1
	ldrb	r3, [r8, #4]			@ y1
	adds	r0, #59				@ screen
	adds	r1, #20				@ screen
	adds	r2, #59				@ screen
	adds	r3, #20				@ screen
	bl	zoom_line			@ the segment
8:	add	r8, r8, #3			@ next point
	adds	r7, #1				@ next segment
	cmp	r7, r5				@ all
	blo	7b				@ more
9:	add	sp, #4				@ drop
	pop	{r4, r5, r6, r7, r8, r9, pc}	@ done

	.ltorg

@ ----------------------------------------------------------------------------
@ zoom_spacing - r0 = zoom block (not roll). Output: r0 = ns per sample of the record, as the decoders
@ take it (decode.s). Leaf; changes r1, r2.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	zoom_spacing, %function
zoom_spacing:
	ldrb	r1, [r0, #ZB_TB]		@ time base
	ldrb	r2, [r0, #ZB_CHMODE]		@ channel mode
	cmp	r1, #3				@ 0..3
	bhi	1f				@ table
	and	r2, r2, #3			@ channels
	cmp	r2, #3				@ both?
	bne	1f				@ table
	movs	r0, #8				@ 8 ns with both
	bx	lr				@ done
1:	ldr	r2, =dc_spacing_ns		@ ns per sample
	ldr	r0, [r2, r1, lsl #2]		@ this time base
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ zoom_count_volts - r0 = zoom block, r1 = channel. Output: s0 = volts per count of the channel at the
@ capture (25 counts a division, as trend_volts). Changes r0..r3, r12 and s1.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	zoom_count_volts, %function
zoom_count_volts:
	add	r0, r0, r1			@ per channel
	ldrb	r1, [r0, #ZB_VD]		@ V/div step
	ldrb	r2, [r0, #ZB_PROBE]		@ probe
	movs	r3, #3				@ steps per decade
	udiv	r3, r1, r3			@ decade
	add	r2, r2, r3			@ powers of ten
	add	r3, r3, r3, lsl #1		@ 3 x decade
	subs	r1, r1, r3			@ step in the decade
	adr	r3, zm_uv			@ uV per count
	ldrh	r1, [r3, r1, lsl #1]		@ of the first decade
	movs	r3, #10				@ ten
1:	cbz	r2, 2f				@ done
	muls	r1, r3, r1			@ next decade
	subs	r2, #1				@ count
	b	1b				@ more
2:	vmov	s0, r1				@ uV
	vcvt.f32.u32	s0, s0			@ as float
	ldr	r1, =0x358637BD			@ 1e-6
	vmov	s1, r1				@ factor
	vmul.f32	s0, s0, s1		@ volts
	bx	lr				@ done
	.p2align 2
zm_uv:	.short	400, 800, 2000, 0
	.ltorg

@ ----------------------------------------------------------------------------
@ zoom_tag - r0 = view state. Output: r0 = TEXT_BUF, "ZOOM 4x V1x H": horizontal and vertical factor and
@ the axis the arrow keys act on (display task; also used by the trend view). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	zoom_tag
	.thumb_func
	.type	zoom_tag, %function
zoom_tag:
	push	{r4, lr}			@ keep lr
	sub	sp, #8				@ [sp] = third argument
	mov	r4, r0				@ state
	adr	r0, zm_t_h			@ "H"
	ldrb	r1, [r4, #2]			@ axis
	cmp	r1, #0				@ vertical?
	it	ne				@ yes
	addne	r0, r0, #4			@ "V"
	str	r0, [sp]			@ argument
	ldrb	r1, [r4, #0]			@ horizontal zoom
	movs	r2, #1				@ factor
	lsls	r2, r1				@ 2 to the zoom
	ldrb	r1, [r4, #1]			@ vertical zoom
	movs	r3, #1				@ factor
	lsls	r3, r1				@ 2 to the zoom
	ldr	r0, =TEXT_BUF			@ buffer
	ldr	r1, =zm_f_tag			@ format
	bl	format_to_buffer_080073b4	@ the text
	ldr	r0, =TEXT_BUF			@ result
	add	sp, #8				@ drop the argument
	pop	{r4, pc}			@ done
	.p2align 2
zm_t_h:	.asciz	"H"
	.p2align 2
zm_t_v:	.asciz	"V"
	.p2align 2

@ ----------------------------------------------------------------------------
@ zoom_show - r0 = f32 bits, r1 = label, r2 = unit, r3 = y << 16 | x: "label value unit" with SI prefix
@ in white, 104 px wide. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	zoom_show, %function
zoom_show:
	push	{r4, lr}			@ keep lr
	mov	r4, r3				@ position
	movs	r3, #1				@ with prefix
	bl	trend_value			@ r0 = text
	mov	r3, r0				@ text
	uxth	r0, r4				@ x
	lsrs	r1, r4, #16			@ y
	movs	r2, #104			@ width
	movw	r12, #C_WHITE			@ colour
	bl	trend_text			@ draw
	pop	{r4, pc}			@ done

@ ----------------------------------------------------------------------------
@ zoom_top - r4 = zoom block, r5 = what is drawn: factors, time or frequency per division, state.
@ Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	zoom_top, %function
zoom_top:
	push	{r4, r5, r6, lr}		@ work registers
	add	r0, r4, #ZB_VIEW		@ view
	bl	zoom_tag			@ "ZOOM ..."
	mov	r3, r0				@ text
	movs	r0, #4				@ x
	movs	r1, #1				@ y
	movs	r2, #100			@ width
	movw	r12, #C_CH1			@ colour
	bl	trend_text			@ draw
	cmp	r5, #ZM_SPEC			@ time or frequency axis?
	bhi	5f				@ X-Y or nothing: none
	mov	r0, r4				@ block
	bl	zoom_n				@ items
	mov	r1, r0				@ N
	add	r0, r4, #ZB_VIEW		@ view
	bl	view_visible			@ r0 = visible
	mov	r6, r0				@ r6 = visible
	mov	r0, r4				@ block
	bl	zoom_spacing			@ ns per sample
	cmp	r5, #ZM_SPEC			@ spectrum?
	beq	1f				@ yes
	muls	r0, r6, r0			@ ns shown
	movs	r1, #12				@ divisions
	udiv	r0, r0, r1			@ ns per division
	vmov	s0, r0				@ as integer
	vcvt.f32.u32	s0, s0			@ as float
	ldr	r0, =0x3089705F			@ 1e-9
	vmov	s1, r0				@ factor
	vmul.f32	s0, s0, s1		@ s
	ldr	r2, =zm_t_sd			@ "s/d"
	b	2f				@ show
1:	vmov	s1, r0				@ spacing
	vcvt.f32.u32	s1, s1			@ as float
	ldr	r0, =0x45400000			@ 3072 = 256 samples x 12 divisions
	vmov	s2, r0				@ factor
	vmul.f32	s1, s1, s2		@ ns x 3072
	vmov	s0, r6				@ bins shown
	vcvt.f32.u32	s0, s0			@ as float
	ldr	r0, =0x4E6E6B28			@ 1e9
	vmov	s2, r0				@ factor
	vmul.f32	s0, s0, s2		@ numerator
	vdiv.f32	s0, s0, s1		@ Hz per division
	ldr	r2, =zm_t_hzd			@ "Hz/d"
2:	vmov	r0, s0				@ bits
	ldr	r1, =zm_t_none			@ no label
	movs	r3, #108			@ x
	movt	r3, #1				@ y
	bl	zoom_show			@ draw
5:	ldr	r3, =zm_t_cap			@ "rings as captured"
	ldrb	r0, [r4, #ZB_STOP]		@ stopped?
	cmp	r0, #0				@ running
	bne	6f				@ stopped
	ldr	r3, =zm_t_hold			@ "HOLD"
	ldrb	r0, [r4, #ZB_HELD]		@ held?
	cmp	r0, #0				@ no
	beq	9f				@ nothing to say
6:	movs	r0, #214			@ x
	movs	r1, #1				@ y
	movs	r2, #106			@ width
	movw	r12, #C_MARK			@ green
	bl	trend_text			@ draw
9:	pop	{r4, r5, r6, pc}		@ done

@ ----------------------------------------------------------------------------
@ zoom_bottom - r4 = zoom block, r5 = what is drawn: Y-T volts per division and the time of the middle
@ against the trigger; spectrum the frequency of the left edge; X-Y volts per division of both axes.
@ Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	zoom_bottom, %function
zoom_bottom:
	push	{r4, r5, r6, r7, r8, lr}	@ six words
	cmp	r5, #ZM_ROLL			@ nothing drawn?
	beq	9f				@ nothing to label
	mov	r0, r4				@ block
	bl	zoom_n				@ items
	mov	r6, r0				@ r6 = N
	mov	r1, r0				@ N
	add	r0, r4, #ZB_VIEW		@ view
	bl	view_visible			@ visible
	mov	r7, r0				@ r7 = visible
	cmp	r5, #ZM_SPEC			@ spectrum?
	bne	2f				@ no
	mov	r0, r4				@ block
	bl	zoom_spacing			@ ns per sample
	vmov	s1, r0				@ spacing
	vcvt.f32.u32	s1, s1			@ as float
	ldr	r0, =0x43800000			@ 256
	vmov	s2, r0				@ samples of the transform
	vmul.f32	s1, s1, s2		@ ns x 256
	ldr	r0, [r4, #ZB_VIEW + 4]		@ first bin in 1/256
	lsrs	r0, r0, #8			@ bin
	vmov	s0, r0				@ as integer
	vcvt.f32.u32	s0, s0			@ as float
	ldr	r0, =0x4E6E6B28			@ 1e9
	vmov	s2, r0				@ factor
	vmul.f32	s0, s0, s2		@ numerator
	vdiv.f32	s0, s0, s1		@ Hz
	vmov	r0, s0				@ bits
	ldr	r1, =zm_t_from			@ "from"
	ldr	r2, =zm_t_hz			@ "Hz"
	movs	r3, #4				@ x
	movt	r3, #223			@ y
	bl	zoom_show			@ draw
	b	9f				@ done
2:	mov.w	r8, #0				@ r8 = channel
3:	ldrb	r0, [r4, #ZB_MASK]		@ channels in the copy
	lsr	r0, r0, r8			@ this one
	lsls	r0, r0, #31			@ bit 0
	beq	6f				@ off
	mov	r0, r4				@ block
	mov	r1, r8				@ channel
	bl	zoom_count_volts		@ s0 = volts per count
	movs	r0, #25				@ counts per division
	vmov	s1, r0				@ as integer
	vcvt.f32.u32	s1, s1			@ as float
	vmul.f32	s0, s0, s1		@ volts per division unzoomed
	cmp	r5, #ZM_XY			@ X-Y channel 1 runs across?
	bne	4f				@ no
	cmp	r8, #0				@ channel 1
	bne	4f				@ no
	vmov	s1, r7				@ values shown
	vcvt.f32.u32	s1, s1			@ as float
	vmul.f32	s0, s0, s1		@ scaled by the part shown
	movs	r0, #W_XY			@ of all values
	vmov	s1, r0				@ as integer
	vcvt.f32.u32	s1, s1			@ as float
	vdiv.f32	s0, s0, s1		@ volts per division across
	b	5f				@ show
4:	ldrb	r1, [r4, #ZB_VIEW + 1]		@ vertical zoom
	movs	r0, #1				@ factor
	lsls	r0, r1				@ 2 to the zoom
	vmov	s1, r0				@ as integer
	vcvt.f32.u32	s1, s1			@ as float
	vdiv.f32	s0, s0, s1		@ volts per division
5:	ldr	r1, =zm_t_ch1			@ label
	movs	r3, #4				@ x
	cmp	r8, #0				@ channel 2?
	itt	ne				@ yes
	ldrne	r1, =zm_t_ch2			@ label
	movne	r3, #110			@ x
	movt	r3, #223			@ y
	vmov	r0, s0				@ bits
	ldr	r2, =zm_t_vd			@ "V/d"
	bl	zoom_show			@ draw
6:	add	r8, r8, #1			@ next channel
	cmp	r8, #2				@ both
	blo	3b				@ the other
	cmp	r5, #ZM_YT			@ a time axis?
	bne	9f				@ no
	mov	r0, r4				@ block
	bl	zoom_spacing			@ ns per sample
	ldr	r1, [r4, #ZB_VIEW + 4]		@ first item in 1/256
	lsrs	r1, r1, #8			@ item
	add	r1, r1, r7, lsr #1		@ the middle
	ldrh	r2, [r4, #ZB_POS]		@ trigger index
	subs	r1, r1, r2			@ samples after the trigger
	muls	r0, r1, r0			@ ns
	vmov	s0, r0				@ as integer
	vcvt.f32.s32	s0, s0			@ as float
	ldr	r0, =0x3089705F			@ 1e-9
	vmov	s1, r0				@ factor
	vmul.f32	s0, s0, s1		@ s
	vmov	r0, s0				@ bits
	ldr	r1, =zm_t_t			@ "T"
	ldr	r2, =zm_t_s			@ "s"
	movs	r3, #216			@ x
	movt	r3, #223			@ y
	bl	zoom_show			@ draw
9:	pop	{r4, r5, r6, r7, r8, pc}	@ done

	.ltorg

@ ----------------------------------------------------------------------------
@ zoom_draw - r0 = zoom block (ZB_VIEW set): the whole page. Top line y 0..17, the frame in strips
@ y 18..221, bottom line y 222..239. Nothing but "no memory" when the strip buffer cannot be taken.
@ Keeps r4..r11.
@ Frame: [sp] text of the middle of the screen, 0 none.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	zoom_draw, %function
zoom_draw:
	push	{r4, r5, r6, r7, r8, r9, r10, r11, lr}	@ nine words
	sub	sp, #4				@ [sp] = message, sp 8-byte aligned
	mov	r4, r0				@ r4 = block
	bl	zoom_n				@ items of the record
	mov	r1, r0				@ N
	add	r0, r4, #ZB_VIEW		@ view
	bl	view_clamp			@ a shorter record: position inside it
	movw	r0, #STRIP_BYTES		@ the strip buffer
	bl	alloc_units_of_32_bytes		@ from the allocator
	mov	r6, r0				@ r6 = buffer
	cmp	r0, #0				@ no memory?
	bne	1f				@ got it
	bl	trend_nomem			@ say so
	b	99f				@ done
1:	mov.w	r5, #ZM_ROLL			@ r5 = what is drawn: the grid only
	ldr	r0, =zm_t_wait			@ "waiting for a capture"
	ldrb	r1, [r4, #ZB_STATE]		@ a capture?
	cmp	r1, #0				@ none
	beq	3f				@ message
	ldrb	r1, [r4, #ZB_MODE]		@ what is shown
	ldr	r0, =zm_t_roll			@ "roll: no zoom"
	cmp	r1, #ZM_ROLL			@ roll?
	beq	3f				@ message
	ldrb	r2, [r4, #ZB_MASK]		@ channels in the copy
	ldr	r0, =zm_t_nospec		@ "no spectrum"
	cmp	r1, #ZM_SPEC			@ spectrum?
	bne	11f				@ no
	cmp	r2, #0				@ none computed?
	beq	3f				@ message
	b	2f				@ draw it
11:	cmp	r1, #ZM_XY			@ X-Y?
	bne	12f				@ no
	ldr	r0, =zm_t_xy			@ "X-Y needs CH1 and CH2"
	cmp	r2, #3				@ both?
	bne	3f				@ message
	b	2f				@ draw it
12:	ldr	r0, =zm_t_noch			@ "no channel on"
	cmp	r2, #0				@ none?
	beq	3f				@ message
2:	mov	r5, r1				@ draw this
	movs	r0, #0				@ no message
3:	str	r0, [sp]			@ keep it
	cmp	r5, #ZM_ROLL			@ anything to prepare?
	beq	6f				@ no
	cmp	r5, #ZM_XY			@ X-Y?
	bne	4f				@ columns
	mov	r0, r4				@ block
	bl	zoom_points			@ the points
	b	6f				@ draw
4:	movs	r7, #0				@ r7 = channel
5:	ldrb	r0, [r4, #ZB_MASK]		@ channels
	lsrs	r0, r7				@ this one
	lsls	r0, r0, #31			@ bit 0
	beq	53f				@ off
	addw	r0, r4, #ZB_DATA		@ samples
	ldrb	r1, [r4, #ZB_IL]		@ interleaved: one record for the channel on
	cmp	r1, #0				@ not
	bne	51f				@ yes
	cmp	r7, #0				@ channel 2?
	it	ne				@ yes
	addne	r0, r0, #1024			@ its ring
51:	cmp	r5, #ZM_SPEC			@ spectrum?
	bne	52f				@ no
	addw	r0, r4, #ZB_SPEC		@ its bins
	add	r0, r0, r7, lsl #7		@ per channel
52:	addw	r1, r4, #ZB_COLS		@ rows of channel 1
	cmp	r7, #0				@ channel 2?
	it	ne				@ yes
	addwne	r1, r4, #ZB_COLS2		@ its rows
	movs	r2, #0				@ traces
	cmp	r5, #ZM_SPEC			@ spectrum?
	it	eq				@ yes
	moveq	r2, #1				@ bars
	mov	r3, r4				@ block
	bl	zoom_cols			@ the columns
53:	adds	r7, #1				@ next channel
	cmp	r7, #2				@ both
	blo	5b				@ the other
6:	movs	r0, #0				@ x
	movs	r1, #0				@ y
	mov	r2, #320			@ width
	movs	r3, #TRACE_TOP			@ height
	bl	trend_region			@ top line
	ldrb	r0, [r4, #ZB_STATE]		@ a capture?
	cmp	r0, #0				@ none
	beq	61f				@ no labels
	bl	zoom_top			@ factors, per division, state
61:	bl	trend_flush			@ to the screen
	mov.w	r10, #TRACE_TOP			@ r10 = first row of the strip
7:	rsb	r11, r10, #TRACE_END		@ rows left
	cmp	r11, #STRIP_ROWS		@ more than a strip?
	it	gt				@ yes
	movgt	r11, #STRIP_ROWS		@ one strip
	movs	r0, #0				@ x
	mov	r1, r10				@ y
	mov	r2, #320			@ width
	mov	r3, r11				@ height
	bl	trend_region			@ cleared strip
	bl	zoom_strip			@ grid and traces
	ldr	r3, [sp]			@ message
	cmp	r3, #0				@ none?
	beq	8f				@ none
	movs	r0, #72				@ x
	movs	r1, #112			@ y
	movs	r2, #200			@ width
	movw	r12, #C_WHITE			@ colour
	bl	trend_text			@ the part in this strip
8:	bl	trend_flush			@ to the screen
	add	r10, r10, r11			@ next strip
	cmp	r10, #TRACE_END			@ all rows?
	blo	7b				@ more
	movs	r0, #0				@ x
	movs	r1, #TRACE_END			@ y
	mov	r2, #320			@ width
	movs	r3, #240 - TRACE_END		@ height
	bl	trend_region			@ bottom line
	ldrb	r0, [r4, #ZB_STATE]		@ a capture?
	cmp	r0, #0				@ none
	beq	9f				@ no labels
	bl	zoom_bottom			@ volts, position
9:	bl	trend_flush			@ to the screen
	mov	r0, r6				@ the buffer
	bl	free_units_of_32_bytes		@ back
99:	add	sp, #4				@ drop the local
	pop	{r4, r5, r6, r7, r8, r9, r10, r11, pc}	@ done

	.ltorg

zm_f_tag:	.asciz	"ZOOM %ux V%ux %s"
zm_t_sd:	.asciz	"s/d"
zm_t_hzd:	.asciz	"Hz/d"
zm_t_hz:	.asciz	"Hz"
zm_t_from:	.asciz	"from"
zm_t_vd:	.asciz	"V/d"
zm_t_ch1:	.asciz	"CH1"
zm_t_ch2:	.asciz	"CH2"
zm_t_t:		.asciz	"T"
zm_t_s:		.asciz	"s"
zm_t_none:	.asciz	""
zm_t_hold:	.asciz	"HOLD"
zm_t_cap:	.asciz	"rings as captured"
zm_t_wait:	.asciz	"waiting for a capture"
zm_t_roll:	.asciz	"roll: no zoom"
zm_t_nospec:	.asciz	"no spectrum"
zm_t_xy:	.asciz	"X-Y needs CH1 and CH2"
zm_t_noch:	.asciz	"no channel on"
	.p2align 2
