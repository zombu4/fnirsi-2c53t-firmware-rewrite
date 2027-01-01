@ meterbox.s - scope and meter on one screen (design r5.1 L1 with the corrections R1, R2): the meter link
@ kept on while the box is on, and the box over the scope screen.  Part of the FNIRSI 2C53T firmware rewrite
@ (hand-written Thumb-2 assembly).  The settings page 0x08006000 is neither written nor read here.
@
@ The link: port C output bit 11 (0x4001100C) is on while the link is on.  meter_link_sync wants it on the
@ meter page, on the scope page and its menu while the box is on, and on the tool page of the trend view.
@ The usb task (meter_track, every tick, meterbox_track) posts LINK_CODE to the key task when the box is on
@ and the link does not fit the page; the key task switches it (meterbox_job).  The meter-off block of
@ fn_0800e3e4 is skipped while the box is on (ui_keys_68.s).
@
@ Box (x 200..309, y 22..69): function, reading with unit ("--" without a frame for 1 s), and AUTO, HOLD and
@ "!" from 30 V up.  Drawn by the display task over the traces (scope_overlays, draw_waveform_display_p6.inc)
@ on page 2 only; the decoder lines then start below it (meterbox_shown).

	.syntax unified
	.arch armv7e-m
	.fpu fpv4-sp-d16
	.thumb

	.include "src/parts/reserved_ram.inc"
	.include "src/parts/tools.inc"
	.include "common/layout.inc"
	.include "src/parts/usb_ctl.inc"

	.equ	VALUE_F,	0x20001028	@ reading (f32), then places, status, step, unit, hold bytes
	.equ	INDEX_B,	0x20001025	@ meter function index, 0 = automatic
	.equ	HOLD_B,		0x20001034	@ meter hold
	.equ	TEXT_BUF,	0x20008360	@ the shared format buffer (display task)
	.equ	LCD_RECT,	0x20008350	@ region record of the screen part being drawn
	.equ	FONT_SMALL,	0x200010E4
	.equ	GPIOC_ODR,	0x4001100C	@ bit 11: the meter link
	.equ	BOX_X,		200		@ box left
	.equ	BOX_END_X,	310		@ one past the right edge
	.equ	BOX_Y,		22		@ box top
	.equ	BOX_END_Y,	70		@ one past the bottom edge
	.equ	STALE_MS,	1000		@ a reading older than this is not shown
	.equ	PEND_TICKS,	500		@ a posted LINK_CODE counts as dropped after this many ticks
	.equ	C_BORDER,	0x7BEF		@ grey frame

	.section .text.meterbox,"ax",%progbits
	.p2align 2

@ ============================================================================
@ link (key task, usb task, meter task)
@ ============================================================================

@ ----------------------------------------------------------------------------
@ meterbox_linked - returns r0 = 1 while the meter link is on. Leaf; changes r0.
@ ----------------------------------------------------------------------------
	.global	meterbox_linked
	.thumb_func
	.type	meterbox_linked, %function
meterbox_linked:
	ldr	r0, =GPIOC_ODR			@ port C outputs
	ldr	r0, [r0]			@ read
	ubfx	r0, r0, #11, #1			@ bit 11
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ meterbox_page - r0 = page byte. Output: r0 = 1 when a meter key handler may run for this page: the meter
@ page, or the scope page / its menu while the box is on. Leaf; changes r0, r1.
@ ----------------------------------------------------------------------------
	.global	meterbox_page
	.thumb_func
	.type	meterbox_page, %function
meterbox_page:
	cmp	r0, #1				@ meter page?
	beq	8f				@ yes
	ldr	r1, =V4 + V5_PTR		@ the block
	ldr	r1, [r1]			@ read it
	cbz	r1, 9f				@ no box
	ldrb	r1, [r1, #T_BOX]		@ box on?
	cbz	r1, 9f				@ no
	cmp	r0, #2				@ scope page?
	beq	8f				@ yes
	cmp	r0, #9				@ scope menu?
	beq	8f				@ yes
9:	movs	r0, #0				@ not a meter page
	bx	lr				@ done
8:	movs	r0, #1				@ a meter page
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ meter_link_sync - r0 = the page the meter shows now or is about to (key task): switches the link on or off
@ as that page needs it. On: the tick is noted, the restore of the saved meter function is set up (posted by
@ meter_track after a first frame and METER_LINK_MS). Output: r0 = 1 switched on, 2 switched off, 0 left.
@ Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	meter_link_sync
	.thumb_func
	.type	meter_link_sync, %function
meter_link_sync:
	push	{r4, r5, r6, lr}		@ work registers
	mov	r4, r0				@ r4 = page
	movs	r5, #1				@ r5 = wanted
	bl	meterbox_page			@ meter page, or scope with the box
	cbnz	r0, 2f				@ wanted
	cmp	r4, #8				@ tool page?
	bne	1f				@ no
	ldr	r0, =V4				@ variables
	ldrb	r0, [r0, #V5_KIND]		@ kind
	cmp	r0, #TK_TREND			@ the trend records the meter
	beq	2f				@ wanted
1:	movs	r5, #0				@ not wanted
2:	bl	meterbox_linked			@ state now
	cmp	r0, r5				@ as wanted?
	beq	7f				@ nothing to do
	cbz	r5, 6f				@ switch it off
	bl	trend_meter_on			@ the meter-on block (trend.s)
	ldr	r0, =V4				@ variables
	movs	r1, #0				@ zero
	strb	r1, [r0, #V4_TR_SEEN]		@ no frame seen yet
	ldr	r2, [r0, #V5_PTR]		@ block
	cbz	r2, 3f				@ none
	ldr	r3, =TICKS			@ now
	ldr	r3, [r3]			@ tick
	str	r3, [r2, #T_LTICK]		@ link switched on at
	strb	r1, [r2, #T_FSEEN]		@ no frame yet
	movs	r3, #1				@ wait
	strb	r3, [r2, #T_WAIT]		@ before the restore
3:	ldr	r1, =V2				@ saved function
	ldrb	r0, [r1, #V2_FSAVE]		@ function + 1
	subs	r0, #1				@ 0..12
	cmp	r0, #12				@ saved?
	bhi	4f				@ no
	movs	r0, #1				@ restore pending
	strb	r0, [r1, #V2_RST]		@ meter_track posts it
	movs	r0, #0				@ tries
	strb	r0, [r1, #V2_TRIES]		@ none yet
4:	movs	r0, #1				@ switched on
	pop	{r4, r5, r6, pc}		@ done
6:	bl	trend_meter_off			@ the meter-off block (trend.s)
	movs	r0, #2				@ switched off
	pop	{r4, r5, r6, pc}		@ done
7:	movs	r0, #0				@ unchanged
	pop	{r4, r5, r6, pc}		@ done

@ ----------------------------------------------------------------------------
@ meterbox_job - key task, code LINK_CODE (posted by meterbox_track): the link follows the page shown now.
@ Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	meterbox_job
	.thumb_func
	.type	meterbox_job, %function
meterbox_job:
	push	{r4, lr}			@ keep lr
	ldr	r0, =V4 + V5_PTR		@ the block
	ldr	r0, [r0]			@ read it
	cbz	r0, 1f				@ none
	movs	r1, #0				@ taken
	strh	r1, [r0, #T_PEND]		@ nothing pending
1:	ldr	r0, =UI_PAGE			@ the page shown
	ldrb	r0, [r0]			@ read it
	and	r0, r0, #0x7F			@ without the low battery bit
	bl	meter_link_sync			@ switch as needed
	pop	{r4, pc}			@ done

@ ----------------------------------------------------------------------------
@ meterbox_track - usb task, from meter_track, r0 = UI page & 0x7F. Posts LINK_CODE when the box is on and
@ the link does not fit the page (not on the tool page). Output: r3 = 0 meter_track goes on as usual, 1 the
@ page byte is borrowed (nothing this tick), 2 scope page or menu with the box on (the restore state is
@ kept). Keeps r0, r1, r4; changes r2.
@ ----------------------------------------------------------------------------
	.global	meterbox_track
	.thumb_func
	.type	meterbox_track, %function
meterbox_track:
	push	{r0, r1, r4, r5, r6, lr}	@ six words
	sub	sp, #8				@ queue item
	mov	r6, r0				@ r6 = page
	movs	r5, #0				@ r5 = action
	ldr	r4, =V4 + V5_PTR		@ the block
	ldr	r4, [r4]			@ r4 = block
	cmp	r4, #0				@ none?
	beq	9f				@ usual path
	ldrb	r0, [r4, #T_BORROW]		@ borrowed?
	cbz	r0, 1f				@ no
	movs	r5, #1				@ skip this tick
	b	9f				@ done
1:	cmp	r6, #8				@ tool page?
	beq	9f				@ the tool looks after the link
	ldrb	r0, [r4, #T_BOX]		@ box on?
	cmp	r0, #0				@ off
	beq	8f				@ nothing posted
	cmp	r6, #2				@ scope page?
	beq	2f				@ yes
	cmp	r6, #9				@ scope menu?
	bne	3f				@ no
2:	movs	r5, #2				@ keep the restore state
3:	movs	r2, #0				@ r2 = wanted
	cmp	r5, #2				@ scope with the box
	beq	4f				@ wanted
	cmp	r6, #1				@ meter page
	bne	5f				@ any other page: off
4:	movs	r2, #1				@ wanted on
5:	bl	meterbox_linked			@ state now
	cmp	r0, r2				@ as wanted?
	beq	8f				@ nothing pending
	ldrh	r0, [r4, #T_PEND]		@ already posted?
	cbz	r0, 6f				@ no
	adds	r0, #1				@ one more tick
	cmp	r0, #PEND_TICKS			@ dropped by the key task?
	it	hs				@ yes
	movhs	r0, #0				@ post again next tick
	strh	r0, [r4, #T_PEND]		@ store
	b	9f				@ done
6:	ldr	r0, =KEY_QUEUE			@ the key queue
	ldr	r0, [r0]			@ handle
	movs	r1, #LINK_CODE			@ the code
	str	r1, [sp]			@ item
	mov	r1, sp				@ its address
	movs	r2, #0				@ no wait
	bl	queue_send_timeout		@ post
	cmp	r0, #1				@ taken?
	ite	eq				@ pending only then
	moveq	r0, #1				@ posted
	movne	r0, #0				@ try again next tick
	strh	r0, [r4, #T_PEND]		@ store
	b	9f				@ done
8:	movs	r0, #0				@ nothing pending
	strh	r0, [r4, #T_PEND]		@ store
9:	mov	r3, r5				@ the action
	add	sp, #8				@ drop the item
	pop	{r0, r1, r4, r5, r6, pc}	@ done

@ ----------------------------------------------------------------------------
@ meterbox_settled - returns r0 = 0 while a link just switched on has no frame yet or is younger than
@ METER_LINK_MS (the restore waits), else 1. Leaf; changes r0..r3.
@ ----------------------------------------------------------------------------
	.global	meterbox_settled
	.thumb_func
	.type	meterbox_settled, %function
meterbox_settled:
	ldr	r0, =V4 + V5_PTR		@ the block
	ldr	r1, [r0]			@ r1 = block
	cbz	r1, 8f				@ none
	ldrb	r0, [r1, #T_WAIT]		@ waiting?
	cbz	r0, 8f				@ no
	ldrb	r0, [r1, #T_FSEEN]		@ a frame since the link went on?
	cmp	r0, #0				@ none
	beq	9f				@ keep waiting (r0 = 0)
	ldr	r0, =TICKS			@ now
	ldr	r0, [r0]			@ tick
	ldr	r2, [r1, #T_LTICK]		@ switched on at
	subs	r0, r0, r2			@ age
	movw	r3, #METER_LINK_MS		@ limit
	cmp	r0, r3				@ old enough?
	bhs	7f				@ yes
	movs	r0, #0				@ keep waiting
	bx	lr				@ done
7:	movs	r0, #0				@ waited
	strb	r0, [r1, #T_WAIT]		@ no more waiting
8:	movs	r0, #1				@ may restore
9:	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ meterbox_frame - meter task, every frame (trend_meter): notes that frames arrive and when. Leaf; changes
@ r0, r1.
@ ----------------------------------------------------------------------------
	.global	meterbox_frame
	.thumb_func
	.type	meterbox_frame, %function
meterbox_frame:
	ldr	r0, =V4 + V5_PTR		@ the block
	ldr	r0, [r0]			@ r0 = block
	cbz	r0, 9f				@ none
	ldr	r1, =TICKS			@ now
	ldr	r1, [r1]			@ tick
	str	r1, [r0, #T_FTICK]		@ last frame
	movs	r1, #1				@ seen
	strb	r1, [r0, #T_FSEEN]		@ since the link went on
9:	bx	lr				@ done

	.ltorg

@ ============================================================================
@ setup rows and on / off (Tools menu)
@ ============================================================================

@ ----------------------------------------------------------------------------
@ meterbox_toggle - key task: the box on / off; saved in TOOLS.BIN when the menu closes; the link follows.
@ Nothing without the tools block. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	meterbox_toggle
	.thumb_func
	.type	meterbox_toggle, %function
meterbox_toggle:
	push	{r4, lr}			@ keep lr
	ldr	r0, =V4 + V5_PTR		@ the block
	ldr	r0, [r0]			@ read it
	cbz	r0, 9f				@ none
	ldrb	r1, [r0, #T_BOX]		@ box
	eor	r1, r1, #1			@ other state
	strb	r1, [r0, #T_BOX]		@ store
	movs	r1, #1				@ to be saved
	strb	r1, [r0, #T_DIRTY]		@ mark
	movs	r1, #0xFF			@ body byte 0 is the user's
	strb	r1, [r0, #T_EDIT]		@ marked for the merge
	ldr	r0, =UI_PAGE			@ the page shown
	ldrb	r0, [r0]			@ read it
	and	r0, r0, #0x7F			@ without the low battery bit
	bl	meter_link_sync			@ link as needed
9:	pop	{r4, pc}			@ done

@ ----------------------------------------------------------------------------
@ meterbox_fn_now - returns r0 = the meter function 0..12: the meter's own while the link is on, else the
@ saved one (0 when none). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	meterbox_fn_now, %function
meterbox_fn_now:
	push	{r4, lr}			@ keep lr
	bl	meterbox_linked			@ link on?
	cbz	r0, 1f				@ no
	bl	dmm_function_code		@ what the meter shows
	pop	{r4, pc}			@ done
1:	ldr	r0, =V2				@ saved values
	ldrb	r0, [r0, #V2_FSAVE]		@ function + 1
	subs	r0, #1				@ 0..12
	cmp	r0, #12				@ saved?
	it	hi				@ none
	movhi	r0, #0				@ automatic
	pop	{r4, pc}			@ done

@ ----------------------------------------------------------------------------
@ meterbox_function - r0 = +1 / -1 (key task, setup row "Func"): the next meter function, set on the meter
@ while the link is on (page byte borrowed, dmm_function_set) and remembered as the user's choice.
@ Output: r0 = 1 (repaint). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	meterbox_function
	.thumb_func
	.type	meterbox_function, %function
meterbox_function:
	push	{r4, r5, r6, lr}		@ work registers
	mov	r4, r0				@ r4 = direction
	bl	meterbox_fn_now			@ current function
	adds	r4, r0, r4			@ the next one
	cmp	r4, #0				@ below auto?
	it	lt				@ yes
	movlt	r4, #12				@ the last
	cmp	r4, #12				@ above the last?
	it	gt				@ yes
	movgt	r4, #0				@ auto
	bl	meterbox_linked			@ link on?
	cbz	r0, 1f				@ no: remembered only
	bl	trend_page_borrow		@ page byte 1 for the handlers
	mov	r5, r0				@ r5 = what it replaced
	mov	r0, r4				@ function
	bl	dmm_function_set		@ press the meter keys
	mov	r6, r0				@ r6 = status
	mov	r0, r5				@ replaced byte
	bl	trend_page_return		@ page back
	cmp	r6, #0				@ shown by the meter?
	bne	9f				@ no: nothing recorded
1:	ldr	r1, =V2				@ saved values
	adds	r0, r4, #1			@ function + 1
	strb	r0, [r1, #V2_FSAVE]		@ the user's choice
	movs	r0, #0				@ no restore pending
	strb	r0, [r1, #V2_RST]		@ it would undo the choice
9:	movs	r0, #1				@ repaint
	pop	{r4, r5, r6, pc}		@ done

@ ----------------------------------------------------------------------------
@ meterbox_function_name - returns r0 = the short name of the function (display task). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	meterbox_function_name
	.thumb_func
	.type	meterbox_function_name, %function
meterbox_function_name:
	push	{r4, lr}			@ keep lr
	bl	meterbox_fn_now			@ function
	bl	meterbox_name			@ its name
	pop	{r4, pc}			@ done

@ ----------------------------------------------------------------------------
@ meterbox_name - r0 = function 0..12. Output: r0 = short name. Leaf; changes r1.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	meterbox_name, %function
meterbox_name:
	cmp	r0, #12				@ known?
	it	hi				@ no
	movhi	r0, #0				@ automatic
	ldr	r1, =mb_names			@ the names
	ldr	r0, [r1, r0, lsl #2]		@ this one
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ meterbox_hold - key task, setup row "Hold": toggles the meter's hold (key 15 through job_dmm_hold, page
@ byte borrowed) while the link is on. Output: r0 = 1 (repaint). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	meterbox_hold
	.thumb_func
	.type	meterbox_hold, %function
meterbox_hold:
	push	{r4, r5, r6, lr}		@ work registers
	sub	sp, #8				@ [sp] = job payload
	bl	meterbox_linked			@ link on?
	cbz	r0, 9f				@ no meter running
	ldr	r0, =HOLD_B			@ hold now
	ldrb	r0, [r0]			@ read it
	cmp	r0, #0				@ off?
	ite	eq				@ the other state
	moveq	r0, #1				@ on
	movne	r0, #0				@ off
	strb	r0, [sp]			@ payload
	bl	trend_page_borrow		@ page byte 1 for the handler
	mov	r4, r0				@ r4 = what it replaced
	mov	r0, sp				@ payload
	bl	job_dmm_hold			@ as DMM_HOLD
	mov	r0, r4				@ replaced byte
	bl	trend_page_return		@ page back
9:	movs	r0, #1				@ repaint
	add	sp, #8				@ drop the payload
	pop	{r4, r5, r6, pc}		@ done

@ ----------------------------------------------------------------------------
@ meterbox_hold_text - returns r0 = "on", "off", or "--" while the link is off (display task). Keeps
@ r4..r11.
@ ----------------------------------------------------------------------------
	.global	meterbox_hold_text
	.thumb_func
	.type	meterbox_hold_text, %function
meterbox_hold_text:
	push	{r4, lr}			@ keep lr
	bl	meterbox_linked			@ link on?
	cmp	r0, #0				@ off
	beq	2f				@ no reading to hold
	ldr	r0, =HOLD_B			@ hold
	ldrb	r0, [r0]			@ read it
	cmp	r0, #0				@ off?
	beq	1f				@ off
	ldr	r0, =mb_t_on			@ "on"
	pop	{r4, pc}			@ done
1:	ldr	r0, =mb_t_off			@ "off"
	pop	{r4, pc}			@ done
2:	ldr	r0, =mb_t_none			@ "--"
	pop	{r4, pc}			@ done

	.ltorg

@ ============================================================================
@ display task
@ ============================================================================

@ ----------------------------------------------------------------------------
@ meterbox_shown - returns r0 = 1 while the box belongs on the screen: box on and page 2. Leaf; changes r0,
@ r1 and the flags.
@ ----------------------------------------------------------------------------
	.global	meterbox_shown
	.thumb_func
	.type	meterbox_shown, %function
meterbox_shown:
	ldr	r0, =V4 + V5_PTR		@ the block
	ldr	r0, [r0]			@ read it
	cbz	r0, 9f				@ none: r0 = 0
	ldrb	r0, [r0, #T_BOX]		@ box on?
	cbz	r0, 9f				@ off: r0 = 0
	ldr	r1, =UI_PAGE			@ page byte
	ldrb	r1, [r1]			@ read it
	and	r1, r1, #0x7F			@ without the low battery bit
	cmp	r1, #2				@ the scope page?
	ite	eq				@ yes
	moveq	r0, #1				@ shown
	movne	r0, #0				@ not on the menu or elsewhere
9:	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ scope_overlays - draw_waveform_display: the decoder's lines (decode_line), then the meter box over the
@ traces. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	scope_overlays
	.thumb_func
	.type	scope_overlays, %function
scope_overlays:
	push	{r4, lr}			@ keep lr
	bl	decode_line			@ decoder lines
	bl	qual_overlay			@ software trigger: level 2 and tag (trigger2.s)
	pop	{r4, lr}			@ lr back
	b.w	meterbox_draw			@ then the box

@ ----------------------------------------------------------------------------
@ mb_text - r0 = y, r1 = text, r2 = colour: one 16 px line inside the box, small font. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	mb_text, %function
mb_text:
	push	{r4, lr}			@ keep lr
	sub	sp, #16				@ stack arguments
	str	r1, [sp, #0]			@ text
	ldr	r4, =FONT_SMALL			@ small font
	str	r4, [sp, #4]			@ font
	str	r2, [sp, #8]			@ colour
	movs	r4, #0				@ left aligned
	str	r4, [sp, #12]			@ flags
	mov	r1, r0				@ y
	movs	r0, #BOX_X + 4			@ x inside the frame
	movs	r2, #102			@ width
	movs	r3, #16				@ height
	bl	draw_wrapped_text_in_box	@ draw
	add	sp, #16				@ drop arguments
	pop	{r4, pc}			@ done

@ ----------------------------------------------------------------------------
@ mb_append - r0 = write position, r1 = text: copies the text with its NUL. Output: r0 = the NUL. Leaf;
@ changes r1, r2.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	mb_append, %function
mb_append:
1:	ldrb	r2, [r1], #1			@ character
	strb	r2, [r0]			@ copy, the NUL too
	cbz	r2, 9f				@ end
	adds	r0, #1				@ next
	b	1b				@ more
9:	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ meterbox_draw - the box into the region being drawn (clipped to it). Nothing unless meterbox_shown.
@ Keeps r4..r11.
@ Frame: [sp] the %s argument of the number format, [sp+8..23] copy of 0x20001028..0x20001037 taken with
@ interrupts off.
@ ----------------------------------------------------------------------------
	.global	meterbox_draw
	.thumb_func
	.type	meterbox_draw, %function
meterbox_draw:
	push	{r4, r5, r6, r7, r8, r9, r10, lr}	@ eight words
	sub	sp, #24				@ argument and copy
	bl	meterbox_shown			@ on the screen?
	cmp	r0, #0				@ no
	beq	99f				@ nothing
	ldr	r0, =VALUE_F			@ the reading and its bytes
	mrs	r5, primask			@ one consistent set
	cpsid	i				@ hold the meter task off
	ldr	r1, [r0, #0]			@ value
	ldr	r2, [r0, #4]			@ places, status, step
	ldr	r3, [r0, #8]			@ unit
	ldr	r12, [r0, #12]			@ hold
	msr	primask, r5			@ interrupts as before
	str	r1, [sp, #8]			@ value
	str	r2, [sp, #12]			@ places at 12, status at 13
	str	r3, [sp, #16]			@ unit at 16
	str	r12, [sp, #20]			@ hold at 20
	ldr	r0, =LCD_RECT			@ region being drawn
	ldrh	r5, [r0, #0]			@ r5 = region x
	ldrh	r6, [r0, #2]			@ r6 = region y
	ldrh	r7, [r0, #4]			@ r7 = region width
	ldrh	r8, [r0, #6]			@ r8 = region height
	ldr	r4, [r0, #8]			@ r4 = region buffer
	movs	r1, #BOX_Y			@ r1 = screen row
1:	subs	r2, r1, r6			@ row in the region
	cmp	r2, r8				@ outside (also above)?
	bhs	4f				@ next row
	movs	r3, #BOX_X			@ r3 = screen column
2:	subs	r0, r3, r5			@ column in the region
	cmp	r0, r7				@ outside (also left)?
	bhs	3f				@ next column
	mla	r0, r2, r7, r0			@ pixel index
	mov	r9, #0				@ black inside
	cmp	r1, #BOX_Y			@ top edge
	beq	21f				@ frame
	cmp	r1, #BOX_END_Y - 1		@ bottom edge
	beq	21f				@ frame
	cmp	r3, #BOX_X			@ left edge
	beq	21f				@ frame
	subw	r10, r3, #BOX_END_X - 1		@ right edge
	cmp	r10, #0				@ there?
	bne	22f				@ inside
21:	movw	r9, #C_BORDER			@ frame colour
22:	strh	r9, [r4, r0, lsl #1]		@ the pixel
3:	adds	r3, #1				@ next column
	cmp	r3, #BOX_END_X			@ past the box?
	blo	2b				@ more
4:	adds	r1, #1				@ next row
	cmp	r1, #BOX_END_Y			@ past the box?
	blo	1b				@ more
	bl	dmm_function_code		@ function shown by the meter
	bl	meterbox_name			@ its name
	mov	r1, r0				@ text
	movs	r0, #BOX_Y			@ line 1
	movw	r2, #0xFFFF			@ white
	bl	mb_text				@ draw
	movs	r5, #0				@ r5 = 1 for a fresh reading
	ldr	r0, =V4 + V5_PTR		@ the block
	ldr	r0, [r0]			@ read it
	ldrb	r1, [r0, #T_FSEEN]		@ a frame at all?
	cbz	r1, 5f				@ no
	ldr	r1, =TICKS			@ now
	ldr	r1, [r1]			@ tick
	ldr	r2, [r0, #T_FTICK]		@ last frame
	subs	r1, r1, r2			@ age
	cmp	r1, #STALE_MS			@ stale?
	bhs	5f				@ yes
	movs	r5, #1				@ fresh
5:	ldr	r6, =mb_t_none			@ r6 = line 2, "--"
	cmp	r5, #0				@ stale?
	beq	7f				@ "--"
	ldrb	r0, [sp, #13]			@ status
	cbz	r0, 6f				@ a number
	cmp	r0, #9				@ known text?
	bhi	7f				@ "--"
	ldr	r1, =mb_status			@ status texts
	ldr	r6, [r1, r0, lsl #2]		@ AUTO, OL ...
	b	7f				@ draw
6:	ldrb	r0, [sp, #12]			@ places
	cmp	r0, #4				@ at most 4
	it	hi				@ more
	movhi	r0, #4				@ limit
	ldr	r1, =d_0804c3f0			@ number formats "%.Nf%s", by places 0..4
	ldr	r7, [r1, r0, lsl #2]		@ r7 = format
	ldr	r0, =mb_t_empty			@ the %s: nothing, the unit is appended below
	str	r0, [sp, #0]			@ stack argument
	ldr	r0, [sp, #8]			@ value bits
	bl	float_to_double			@ for the formatter
	mov	r2, r0				@ low word
	mov	r3, r1				@ high word
	ldr	r0, =TEXT_BUF			@ buffer
	mov	r1, r7				@ format
	bl	format_to_buffer_080073b4	@ the number
	ldr	r6, =TEXT_BUF			@ line 2 is the buffer
	ldrb	r0, [sp, #16]			@ unit text index
	cmp	r0, #13				@ known?
	bhi	7f				@ number only
	ldr	r1, =d_0804c404			@ unit texts
	ldr	r7, [r1, r0, lsl #2]		@ r7 = unit
	mov	r0, r6				@ find the end
51:	ldrb	r1, [r0]			@ character
	cbz	r1, 52f				@ end found
	adds	r0, #1				@ next
	b	51b				@ more
52:	movs	r1, #' '			@ separator
	strb	r1, [r0], #1			@ append
	mov	r1, r7				@ unit text
	bl	mb_append			@ append
7:	movs	r0, #BOX_Y + 16			@ line 2
	mov	r1, r6				@ text
	movw	r2, #0xFFE0			@ yellow
	bl	mb_text				@ draw
	ldr	r0, =TEXT_BUF			@ line 3 is built here
	movs	r1, #0				@ empty
	strb	r1, [r0]			@ terminate
	ldr	r1, =INDEX_B			@ meter function index
	ldrb	r1, [r1]			@ read it
	cbnz	r1, 8f				@ not automatic
	ldr	r1, =mb_t_auto			@ "AUTO "
	bl	mb_append			@ add
8:	ldrb	r1, [sp, #20]			@ hold
	cbz	r1, 9f				@ not held
	ldr	r1, =mb_t_hold			@ "HOLD "
	bl	mb_append			@ add
9:	cmp	r5, #0				@ fresh number?
	beq	11f				@ no warning
	ldrb	r1, [sp, #13]			@ status
	cmp	r1, #0				@ a number?
	bne	11f				@ no
	ldrb	r1, [sp, #16]			@ unit: 0 mV, 1 V
	cmp	r1, #1				@ a voltage?
	bhi	11f				@ no
	movs	r2, #0				@ limit 30.0 V
	movt	r2, #0x41F0			@ 30.0
	cmp	r1, #1				@ volts?
	beq	10f				@ yes
	movw	r2, #0x6000			@ millivolts: 30000.0
	movt	r2, #0x46EA			@ 30000.0
10:	vldr	s0, [sp, #8]			@ value
	vabs.f32	s0, s0			@ magnitude
	vmov	s1, r2				@ limit
	vcmp.f32	s0, s1			@ compare
	vmrs	APSR_nzcv, fpscr		@ flags
	blt	11f				@ below
	ldr	r1, =mb_t_high			@ "!"
	bl	mb_append			@ add
11:	movs	r0, #BOX_Y + 32			@ line 3
	ldr	r1, =TEXT_BUF			@ text
	movw	r2, #0xF800			@ red
	bl	mb_text				@ draw
99:	add	sp, #24				@ drop the frame
	pop	{r4, r5, r6, r7, r8, r9, r10, pc}	@ done

	.ltorg

	.p2align 2
mb_names:	@ short names of the meter functions 0..12 (PROTOCOL.md DMM_FUNCTION)
	.word	mb_n0, mb_n1, mb_n2, mb_n3, mb_n4, mb_n5, mb_n6, mb_n7, mb_n8, mb_n9, mb_n10, mb_n11, mb_n12
mb_status:	@ texts of the meter status 0x2000102D = 0..9
	.word	mb_t_none, mb_t_auto_s, mb_t_ol, mb_t_none, mb_t_cal, mb_t_pas, mb_t_er1, mb_t_er2, mb_t_er3, mb_t_erc
mb_n0:		.asciz	"Auto"
mb_n1:		.asciz	"DC V"
mb_n2:		.asciz	"AC V"
mb_n3:		.asciz	"Cont"
mb_n4:		.asciz	"Diode"
mb_n5:		.asciz	"Ohm"
mb_n6:		.asciz	"Cap"
mb_n7:		.asciz	"Temp C"
mb_n8:		.asciz	"Temp F"
mb_n9:		.asciz	"DC mA"
mb_n10:		.asciz	"AC mA"
mb_n11:		.asciz	"DC A"
mb_n12:		.asciz	"AC A"
mb_t_none:	.asciz	"--"
mb_t_auto_s:	.asciz	"AUTO"
mb_t_ol:	.asciz	"OL"
mb_t_cal:	.asciz	"CAL"
mb_t_pas:	.asciz	"PAS"
mb_t_er1:	.asciz	"Er1"
mb_t_er2:	.asciz	"Er2"
mb_t_er3:	.asciz	"Er3"
mb_t_erc:	.asciz	"ErC"
mb_t_auto:	.asciz	"AUTO "
mb_t_hold:	.asciz	"HOLD "
mb_t_high:	.asciz	"!"
mb_t_on:	.asciz	"on"
mb_t_off:	.asciz	"off"
mb_t_empty:	.asciz	""
	.p2align 2
