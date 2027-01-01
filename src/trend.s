@ trend.s - the trend page (UI page 8, design r4.1 with the corrections C15..C25): the meter reading
@ and CH1 / CH2 recorded together, each column with minimum, maximum, mean and count, over a time
@ that compresses (300 columns, 1 s each at the start; when all are used, pairs merge and the column
@ time doubles).  Not saved over power-off.  The settings page 0x08006000 is neither written nor
@ read here.
@ Part of the FNIRSI 2C53T firmware rewrite (hand-written Thumb-2 assembly).
@
@ Owners (C15): the meter task (trend_meter), the osc task (trend_capture) and the acquisition task
@ (trend_roll) only add to one accumulator per source, with interrupts off.  The display task
@ (trend_display) alone allocates the block, folds the accumulators into the columns, merges, draws
@ and frees.  The key task (trend_key, the hooks below) changes only the V4_TR_* bytes
@ (src/parts/reserved_ram.inc), the scope and meter state, and the page byte.  The page itself is opened and
@ closed by the tool framework (src/tools.s, kind TK_TREND).
@
@ Block (B_SIZE bytes from the allocator): the header below, then 3 sources x 300 columns x
@ {f32 minimum, f32 maximum, f32 mean, u32 count} (an empty column has count 0 and is a gap).
@ Source 0 meter (base units: V, ohm, F, degrees, A), 1 CH1 (V), 2 CH2 (V).

	.syntax unified
	.arch armv7e-m
	.fpu fpv4-sp-d16
	.thumb

	.include "src/parts/reserved_ram.inc"
	.include "src/parts/tools.inc"

	.equ	RAM_BASE,	0x200000F8
	.equ	UI_PAGE,	0x20001060
	.equ	SET_SUB,	0x20001061	@ halfword with SET_ITEM: not aligned, used by byte
	.equ	SET_ITEM,	0x20001062
	.equ	SET_VALUE,	0x20001063
	.equ	HOLD_B,		0x20001034
	.equ	STATUS_B,	0x2000102D
	.equ	UNIT_B,		0x20001030
	.equ	VALUE_F,	0x20001028
	.equ	KEY_REPEAT,	0x20002D50
	.equ	DISPLAY_Q,	0x20002D6C
	.equ	FPGA_Q,		0x20002D78
	.equ	LCD_SEM,	0x20002D84
	.equ	LCD_RECT,	0x20008350
	.equ	TEXT_BUF,	0x20008360	@ the shared format buffer (display task)
	.equ	FONT_SMALL,	0x200010E4
	.equ	TICKS,		0x200062D4	@ kernel tick count, 1 ms

	.equ	B_SESSION,	0x00		@ word: V4_TR_SESSION the block belongs to
	.equ	B_COL,		0x04		@ open column 0..299
	.equ	B_COLMS,	0x08		@ column time in ms
	.equ	B_START,	0x0C		@ tick at which the open column began
	.equ	B_PAUSE,	0x10		@ tick at which the recording was frozen
	.equ	B_PAUSED,	0x14		@ 1 while frozen
	.equ	B_DRAWN,	0x18		@ tick of the last drawing
	.equ	B_QTY,		0x1C		@ quantity of the meter columns, 0xFF none
	.equ	B_ENTRY,	0x20		@ tick at which the page was opened
	.equ	B_LAST,		0x24		@ 3 f32: the last value of each source
	.equ	B_AQTY,		0x30		@ quantity of the meter accumulator, 0xFF none
	.equ	B_ACC,		0x34		@ 3 x {f32 min, f32 max, f32 sum, u32 count}
	.equ	B_RESTART,	0x64		@ 1 = the meter quantity changed: clear its columns
	.equ	B_STORE,	0x80
	.equ	COLUMNS,	300
	.equ	SRC_BYTES,	4800		@ 300 columns x 16
	.equ	B_SIZE,		0x80 + 3 * 4800
	.equ	DRAW_BYTES,	26880		@ 320 x 42 x 2, the largest region
	.equ	DRAW_MS,	500		@ time between two drawings
	.equ	NO_METER_MS,	3000
	.equ	C_WHITE,	0xFFFF
	.equ	C_METER,	0x07E0
	.equ	C_CH1,		0xFFE0
	.equ	C_CH2,		0x07FF

	.section .text.trend,"ax",%progbits
	.p2align 2

@ ============================================================================
@ key task
@ ============================================================================

@ ----------------------------------------------------------------------------
@ trend_key - r0 = key code (key task, from key_task_dispatch). While the trend page is open:
@ 15 freeze / run, 7 reset the view, on an unzoomed view clear and start again; 13 / 14 zoom out / in,
@ 11 / 12 move, 5 other axis (view.s, over the 300 columns and the graphs' height); 10 / 22 back to the page it was opened from; 1 (power),
@ 17, 18 and 19 leave it and then act from that page; every other key is ignored. When the page was
@ changed some other way the trend state is put back first and the key passes.
@ Output: r0 = 1 consumed, 0 the key goes on to its usual handler. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	trend_key
	.thumb_func
	.type	trend_key, %function
trend_key:
	push	{r4, r5, r6, lr}
	mov	r4, r0				@ r4 = key
	ldr	r5, =V4
	ldrb	r0, [r5, #V4_TR_ON]
	cmp	r0, #0
	beq	9f
	ldr	r0, =UI_PAGE
	ldrb	r0, [r0]
	and	r0, r0, #0x7F
	cmp	r0, #8
	beq	1f
	bl	tool_abandon			@ tools.s: restore, the key passes
	b	9f
1:	mov	r0, r4
	bl	trend_view_key			@ zoom / pan keys of the view engine
	cmp	r0, #0
	bne	8f				@ taken
	cmp	r4, #15
	bne	2f
	ldrb	r0, [r5, #V4_TR_FROZEN]
	eor	r0, r0, #1
	strb	r0, [r5, #V4_TR_FROZEN]
	b	7f
2:	cmp	r4, #7
	bne	3f
	movs	r0, #1
	strb	r0, [r5, #V4_TR_CMD]
7:	bl	trend_post
	b	8f
3:	cmp	r4, #10
	beq	4f
	cmp	r4, #22
	bne	5f
4:	bl	trend_leave
	b	8f
5:	cmp	r4, #1				@ power: the scope state is back before settings are saved
	beq	6f
	cmp	r4, #17
	blo	8f
	cmp	r4, #19
	bhi	8f
6:	bl	trend_leave
	b	9f
8:	movs	r0, #1
	pop	{r4, r5, r6, pc}
9:	movs	r0, #0
	pop	{r4, r5, r6, pc}

@ ----------------------------------------------------------------------------
@ trend_view_key - r0 = key: the view engine on the trend's 300 columns (T_VIEW of the tools block).
@ Output: r0 = 1 the key was a view key and is done; 0 not one, or key 7 on an unzoomed view (which then
@ clears the recording). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	trend_view_key, %function
trend_view_key:
	push	{r4, lr}
	mov	r4, r0				@ r4 = key
	cmp	r4, #5				@ axis
	beq	1f				@ a view key
	cmp	r4, #7				@ reset
	beq	1f				@ a view key
	cmp	r4, #11				@ 11..14: move and zoom
	blo	9f				@ not one
	cmp	r4, #14				@ up to 14
	bhi	9f				@ not one
1:	ldr	r0, =V4 + V5_PTR		@ the tools block
	ldr	r0, [r0]			@ read it
	cmp	r0, #0				@ none?
	beq	9f				@ no view
	adds	r0, #T_VIEW			@ the view state
	mov	r1, r4				@ key
	mov	r2, #COLUMNS			@ items
	bl	view_key			@ apply it
	cmp	r0, #1				@ changed or taken?
	bne	9f				@ key 7 at the reset state
	bl	trend_post			@ draw now
	movs	r0, #1				@ done
	pop	{r4, pc}
9:	movs	r0, #0				@ not ours
	pop	{r4, pc}

@ ----------------------------------------------------------------------------
@ trend_post - sends TR_CODE_SYNC to the display queue (waits). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	trend_post
	.thumb_func
	.type	trend_post, %function
trend_post:
	movs	r0, #TR_CODE_SYNC
	push	{r0, lr}
	mov	r1, sp
	ldr	r0, =DISPLAY_Q
	ldr	r0, [r0]
	mov	r2, #0xFFFFFFFF
	bl	queue_send_timeout
	pop	{r0, pc}

@ ----------------------------------------------------------------------------
@ trend_enter - opens the trend page (key task) from the meter page (1), the scope page or its
@ menu (2 / 9) or the generator page (3); nothing from another page or when a tool is open. The
@ framework (tool_open) does the page; the trend's own part is trend_open_hook. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	trend_enter
	.thumb_func
	.type	trend_enter, %function
trend_enter:
	movs	r0, #TK_TREND			@ the trend view
	b.w	tool_open			@ open it

@ ----------------------------------------------------------------------------
@ trend_leave - closes the trend page (key task): tool_close. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	trend_leave
	.thumb_func
	.type	trend_leave, %function
trend_leave:
	b.w	tool_close			@ close and restore

@ ----------------------------------------------------------------------------
@ trend_open_hook - r0 = page the trend is opened from (tool_open, page 8 already set): the scope runs
@ with Auto trigger; the meter link goes on when that page did not have it (meter_link_sync, which also
@ sets up the restore of the saved meter function; V4_TR_LINK then remembers that the trend did it).
@ Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	trend_open_hook
	.thumb_func
	.type	trend_open_hook, %function
trend_open_hook:
	push	{r4, lr}			@ keep lr
	mov	r4, r0				@ r4 = page opened from
	ldr	r0, =V4 + V5_PTR		@ the tools block (tool_open checked it)
	ldr	r0, [r0]			@ read it
	adds	r0, #T_VIEW			@ the view state
	bl	view_reset			@ whole record, whole range
	bl	trend_scope_force		@ run with Auto
	cmp	r4, #1				@ from the meter page?
	beq	9f				@ the link is on already
	movs	r0, #8				@ the tool page
	bl	meter_link_sync			@ on, unless it is
	cmp	r0, #1				@ switched on here?
	bne	9f				@ no
	ldr	r1, =V4				@ variables
	strb	r0, [r1, #V4_TR_LINK]		@ the trend's link
9:	pop	{r4, pc}			@ done

@ ----------------------------------------------------------------------------
@ trend_close_hook - the scope's trigger mode and run state back (tool_end). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	trend_close_hook
	.thumb_func
	.type	trend_close_hook, %function
trend_close_hook:
	b.w	trend_scope_restore		@ put back

@ ----------------------------------------------------------------------------
@ job_trend_close - key task job (drive_close_trend, before the drive is shared): closes the open
@ tool; with the meter box on, the meter link goes off as it does on the drive page. Returns 0.
@ ----------------------------------------------------------------------------
	.global	job_trend_close
	.thumb_func
	.type	job_trend_close, %function
job_trend_close:
	push	{r4, lr}
	ldr	r0, =V4
	ldrb	r0, [r0, #V4_TR_ON]
	cmp	r0, #0				@ a tool open?
	beq	1f				@ no
	bl	tool_close			@ close it
1:	bl	tools_box			@ meter box on?
	cbz	r0, 2f				@ no: the link is left as it is
	movs	r0, #7				@ the drive page
	bl	meter_link_sync			@ link off
2:	movs	r0, #0
	pop	{r4, pc}

	.ltorg

@ ----------------------------------------------------------------------------
@ trend_scope_force - saves the run flag 0x20000126 and the trigger mode 0x2000010f, then sets the
@ scope running with Auto trigger (key 15's handler when stopped, else the menu's mode change).
@ Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	trend_scope_force, %function
	.global	trend_scope_force		@ also eye.s and sweep.s
trend_scope_force:
	push	{r4, lr}
	ldr	r4, =RAM_BASE
	ldr	r2, =V4
	ldrb	r0, [r4, #0x2e]
	strb	r0, [r2, #V4_TR_SAVED_A]
	ldrb	r1, [r4, #0x17]
	strb	r1, [r2, #V4_TR_SAVED_M]
	cbnz	r0, 1f
	movs	r0, #1				@ mode 1 = Auto (d_0804c7e4: Normal, Auto, Single)
	strb	r0, [r4, #0x17]			@ store it
	bl	trend_run_set			@ run (r0 = 1), pressed again when missed
	pop	{r4, pc}
1:	cmp	r1, #1				@ Auto already?
	beq	9f				@ nothing to change
	movs	r0, #1				@ Auto
	strb	r0, [r4, #0x17]			@ store it
	bl	trend_rearm			@ as the menu's mode change
9:	pop	{r4, pc}

@ ----------------------------------------------------------------------------
@ trend_scope_restore - puts back what trend_scope_force saved (also used by tool_restore_hw with the
@ run flag and trigger mode of the snapshot). Output: r0 = 0, or 1 when the run flag did not get back.
@ Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	trend_scope_restore
	.thumb_func
	.type	trend_scope_restore, %function
trend_scope_restore:
	push	{r4, r5, r6, lr}
	ldr	r4, =RAM_BASE
	ldr	r5, =V4
	ldrb	r6, [r5, #V4_TR_SAVED_M]
	ldrb	r0, [r5, #V4_TR_SAVED_A]
	cbnz	r0, 2f
	bl	trend_run_set			@ was stopped (r0 = 0): stop, checked; r0 = the result
	strb	r6, [r4, #0x17]			@ the mode back
	pop	{r4, r5, r6, pc}
2:	strb	r6, [r4, #0x17]			@ was running
	ldrb	r0, [r4, #0x2e]
	cbnz	r0, 3f
	movs	r0, #1				@ wanted running
	bl	trend_run_set			@ run, checked; r0 = the result
	pop	{r4, r5, r6, pc}
3:	cmp	r6, #1				@ the user's mode is Auto, as forced: armed already
	beq	9f
	mov	r0, r6
	bl	trend_rearm
9:	movs	r0, #0				@ running as it was
	pop	{r4, r5, r6, pc}

@ ----------------------------------------------------------------------------
@ trend_run_set - r0 = run state wanted (0 stopped, else running): presses key 15 (trend_run_toggle) while
@ the run flag 0x20000126 differs, three presses at most. The handler does nothing when the low battery
@ warning lands on the borrowed page byte just before it reads it; the next press borrows anew.
@ Output: r0 = 0 the flag is as wanted, 1 it is not. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	trend_run_set		@ also tools.s, uartsend.s, zoom.s
	.thumb_func
	.type	trend_run_set, %function
trend_run_set:
	push	{r4, r5, r6, lr}		@ r6: alignment
	subs	r4, r0, #0			@ wanted
	it	ne				@ running
	movne	r4, #1				@ as 1
	movs	r5, #3				@ presses left
1:	ldr	r0, =RAM_BASE			@ settings
	ldrb	r0, [r0, #0x2e]			@ run flag now
	cmp	r0, #0				@ running?
	it	ne				@ yes
	movne	r0, #1				@ as 1
	cmp	r0, r4				@ as wanted?
	beq	8f				@ done
	cbz	r5, 9f				@ no press left
	subs	r5, #1				@ one less
	bl	trend_run_toggle		@ key 15 under a page borrow
	b	1b				@ read it back
8:	movs	r0, #0				@ reached
	pop	{r4, r5, r6, pc}
9:	movs	r0, #1				@ not reached
	pop	{r4, r5, r6, pc}

@ ----------------------------------------------------------------------------
@ trend_run_toggle - runs fn_0800bd60 (key 15) as on the scope page: run / stop. The page byte
@ reads 2 for the call and is put back. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	trend_run_toggle	@ also the software trigger's re-arm (trigger2.s)
	.thumb_func
	.type	trend_run_toggle, %function
trend_run_toggle:
	push	{r4, r5, r6, lr}
	movs	r0, #2				@ the scope page for the key handler
	bl	page_borrow			@ r0 = the byte as it was
	mov	r5, r0				@ kept over the call
	bl	fn_0800bd60
	mov	r0, r5				@ the byte as it was
	bl	page_return			@ back, a warning set meanwhile kept
	pop	{r4, r5, r6, pc}

@ ----------------------------------------------------------------------------
@ page_borrow - r0 = temporary page byte: reads the page byte and stores the temporary one in one masked
@ step, so a low battery warning set by the timer is in the returned byte or lands on the temporary one.
@ Output: r0 = the byte as it was, for page_return. Leaf; changes r1, r2, r12.
@ ----------------------------------------------------------------------------
	.global	page_borrow		@ also tools.s, sweep.s, uartsend.s, usb_remote.s
	.thumb_func
	.type	page_borrow, %function
page_borrow:
	mrs	r12, primask			@ the timer stays out
	cpsid	i				@ held off
	ldr	r1, =UI_PAGE			@ the page byte
	ldrb	r2, [r1]			@ as it is
	strb	r0, [r1]			@ the temporary page
	mov	r0, r2				@ the byte as it was
	msr	primask, r12			@ interrupts as before
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ page_return - r0 = the page byte as page_borrow returned it: written back with the low battery bit 7
@ of it or of the byte now (set by the timer while borrowed), interrupts off. Leaf; changes r0..r3.
@ ----------------------------------------------------------------------------
	.global	page_return		@ also tools.s, sweep.s, uartsend.s, usb_remote.s
	.thumb_func
	.type	page_return, %function
page_return:
	mrs	r2, primask			@ the timer stays out
	cpsid	i				@ held off
	ldr	r1, =UI_PAGE			@ the page byte
	ldrb	r3, [r1]			@ as it is now
	and	r3, r3, #0x80			@ its low battery bit
	orrs	r0, r3				@ with the saved byte
	strb	r0, [r1]			@ put back
	msr	primask, r2			@ interrupts as before
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ trend_rearm - r0 = trigger mode just stored, scope running: what the menu's trigger mode change
@ does after it (ui_keys_66.s .L0800caaa): PC4 cleared; Single: word 0x20000eac = 0x12d and, below
@ the roll time bases, PC4 set and command 8; Auto / Normal: word 0x20000eac, state 0x20000ea8 held
@ at 2 at most, and command 1. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	trend_rearm, %function
	.global	trend_rearm		@ also uartsend.s
trend_rearm:
	push	{r4, lr}
	sub	sp, #8
	mov	r4, r0
	movs	r0, #0x10
	ldr	r1, =0x40011014
	str	r0, [r1]
	ldr	r1, =RAM_BASE
	ldrb	r2, [r1, #0x2d]			@ r2 = time base index
	cmp	r4, #2
	bne	1f
	movw	r0, #0x12d
	str.w	r0, [r1, #0xdb4]
	cmp	r2, #0x13
	bhi	9f
	movs	r0, #0x10
	ldr	r1, =0x40011010
	str	r0, [r1]
	movs	r0, #8
	b	2f
1:	movw	r0, #0x12d
	cmp	r2, #0x13
	itt	ls
	movls	r0, #0
	movtls	r0, #0x12d
	str.w	r0, [r1, #0xdb4]
	ldrb.w	r0, [r1, #0xdb0]
	cmp	r0, #3
	itt	hs
	movhs	r0, #2
	strbhs.w	r0, [r1, #0xdb0]
	movs	r0, #1
2:	strb	r0, [sp]
	ldr	r0, =FPGA_Q
	ldr	r0, [r0]
	mov	r1, sp
	mov	r2, #0xFFFFFFFF
	bl	queue_send_timeout
9:	add	sp, #8
	pop	{r4, pc}

@ ----------------------------------------------------------------------------
@ trend_meter_on - the meter-on block of fn_0800e2f4, except that byte 0x20001024 is left 0 (keys
@ are not blocked while no frame comes). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	trend_meter_on
	.thumb_func
	.type	trend_meter_on, %function
trend_meter_on:
	push	{r4, lr}
	ldr	r0, =0x4000440C
	ldr	r1, [r0]
	orr	r1, r1, #0x2000
	str	r1, [r0]
	ldr	r0, =0x20002DA0
	ldr	r0, [r0]
	bl	fn_08041610
	ldr	r0, =0x20002DA4
	ldr	r0, [r0]
	bl	fn_08041610
	ldr	r0, =0x40011010
	mov	r1, #0x800
	str	r1, [r0]
	ldr	r4, =RAM_BASE
	movs	r0, #0
	movt	r0, #0x7FC0
	str.w	r0, [r4, #0xf48]
	str.w	r0, [r4, #0xf4c]
	str.w	r0, [r4, #0xf50]
	movw	r0, #0x101
	strh.w	r0, [r4, #0xf35]
	movs	r0, #0
	strb.w	r0, [r4, #0xf5d]
	strb.w	r0, [r4, #0xf2f]
	strh.w	r0, [r4, #0xf3c]
	strh.w	r0, [r4, #0xf2c]
	movs	r0, #0xFF
	strb.w	r0, [r4, #0xf38]
	pop	{r4, pc}

@ ----------------------------------------------------------------------------
@ trend_meter_off - the meter-off block of fn_0800e3e4. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	trend_meter_off
	.thumb_func
	.type	trend_meter_off, %function
trend_meter_off:
	push	{r4, lr}
	ldr	r0, =0x4000440C
	ldr	r1, [r0]
	bic	r1, r1, #0x2000
	str	r1, [r0]
	ldr	r0, =0x20002DA0
	ldr	r0, [r0]
	bl	fn_0804178c
	ldr	r0, =0x20002DA4
	ldr	r0, [r0]
	bl	fn_0804178c
	ldr	r0, =0x40011014
	mov	r1, #0x800
	str	r1, [r0]
	ldr	r0, =0x20002D7C
	ldr	r0, [r0]
	movs	r1, #0
	bl	semaphore_take_timeout
	ldr	r0, =0x20002D74
	ldr	r0, [r0]
	movs	r1, #0
	bl	queue_reset
	ldr	r4, =RAM_BASE
	movs	r0, #1
	strb.w	r0, [r4, #0xf36]
	movs	r0, #0
	movt	r0, #0x7FC0
	str.w	r0, [r4, #0xf48]
	str.w	r0, [r4, #0xf4c]
	str.w	r0, [r4, #0xf50]
	movs	r0, #0
	strh.w	r0, [r4, #0xf3c]
	strh.w	r0, [r4, #0xf2d]
	str.w	r0, [r4, #0xf30]
	pop	{r4, pc}

@ ----------------------------------------------------------------------------
@ trend_page_borrow - key task: on the tool page, and on the scope page or its menu while the meter box
@ is on, the meter key handlers need the page byte 1. Output: r0 = the byte it replaced (T_BORROW is set
@ meanwhile), or 0 when nothing was replaced. Changes r1, r2, r12.
@ trend_page_return - r0 = what trend_page_borrow returned: puts that page back while the byte still
@ reads 1 (the low battery bit 7 of either is kept), compare and store in one masked step. Leaf; changes
@ r1, r2, r12.
@ ----------------------------------------------------------------------------
	.global	trend_page_borrow
	.thumb_func
	.type	trend_page_borrow, %function
trend_page_borrow:
	push	{r4, lr}			@ r4 = page byte address
	ldr	r4, =UI_PAGE			@ the page byte
	ldrb	r2, [r4]			@ r2 = as it is
	and	r0, r2, #0x7F			@ without the low battery bit
	cmp	r0, #1				@ the meter page?
	beq	8f				@ nothing to borrow
	cmp	r0, #8				@ the tool page?
	beq	1f				@ borrow
	bl	meterbox_page			@ scope page or menu with the box (keeps r2)
	cbz	r0, 8f				@ no
1:	movs	r0, #1				@ the meter page
	bl	page_borrow			@ borrowed; r0 = the replaced byte
	ldr	r1, =V4 + V5_PTR		@ the tools block
	ldr	r1, [r1]			@ read it
	cbz	r1, 2f				@ none
	movs	r2, #1				@ borrowed
	strb	r2, [r1, #T_BORROW]		@ seen by meterbox_track and the display task
2:	pop	{r4, pc}			@ done, r0 = the replaced byte
8:	movs	r0, #0				@ nothing replaced
	pop	{r4, pc}			@ done

	.global	trend_page_return
	.thumb_func
	.type	trend_page_return, %function
trend_page_return:
	cbz	r0, 9f				@ nothing was replaced
	mrs	r12, primask			@ the timer stays out
	cpsid	i				@ held off
	ldr	r1, =UI_PAGE			@ the page byte
	ldrb	r2, [r1]			@ as it is now
	and	r2, r2, #0x7F			@ without bit 7
	cmp	r2, #1				@ still the borrowed page?
	bne	1f				@ no: it is left alone
	ldrb	r2, [r1]			@ as it is now
	and	r2, r2, #0x80			@ bit 7 set meanwhile
	orrs	r0, r2				@ with the replaced byte
	strb	r0, [r1]			@ put back
1:	msr	primask, r12			@ interrupts as before
	ldr	r1, =V4 + V5_PTR		@ the tools block
	ldr	r1, [r1]			@ read it
	cbz	r1, 9f				@ none
	movs	r2, #0				@ no longer borrowed
	strb	r2, [r1, #T_BORROW]		@ clear
9:	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ trend_page_scope - the page gates of the display task (fn_0803da50) and the osc task
@ (fn_08020e98): r0 = 2 on the scope page and on the trend page, else the page byte. Under the low
@ battery warning (0x82) it is 2 while autoset (0x20000127), auto-correction (0x20000128) or the zero
@ measurement (0x2000012B) runs: all advance only behind these gates and hold the keys until they finish.
@ Leaf; changes r0..r2.
@ ----------------------------------------------------------------------------
	.global	trend_page_scope
	.thumb_func
	.type	trend_page_scope, %function
trend_page_scope:
	ldr	r0, =UI_PAGE
	ldrb	r0, [r0]
	cmp	r0, #8
	it	eq
	moveq	r0, #2
	cmp	r0, #0x82			@ the scope page with the low battery warning?
	bne	9f				@ no
	ldr	r1, =0x20000127			@ autoset's byte, auto-correction's behind it
	ldrb	r2, [r1, #0]			@ autoset running
	ldrb	r0, [r1, #1]			@ auto-correction running
	orrs	r2, r2, r0			@ either
	movs	r0, #0x82			@ the page byte again (r0 was used)
	ldrb	r1, [r1, #4]			@ zero measurement running
	orrs	r1, r1, r2			@ any of the three?
	it	ne				@ yes
	movne	r0, #2				@ it finishes on the warned scope page
9:	bx	lr

	.ltorg

@ ============================================================================
@ sources: meter, osc and acquisition tasks
@ ============================================================================

@ ----------------------------------------------------------------------------
@ trend_add - r0 = source 0..2, s0 = minimum, s1 = maximum, s2 = value: into the accumulator of the
@ source and its last value (interrupts off; nothing without a block). Leaf; changes r1..r3, r12,
@ s3 and the flags.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	trend_add, %function
trend_add:
	mrs	r3, primask
	cpsid	i
	ldr	r1, =V4
	ldr	r1, [r1, #V4_TR_PTR]
	cmp	r1, #0
	beq	9f
	add	r2, r1, r0, lsl #4
	adds	r2, #B_ACC
	ldr	r12, [r2, #12]
	cmp	r12, #0
	bne	1f
	vstr	s0, [r2, #0]
	vstr	s1, [r2, #4]
	vstr	s2, [r2, #8]
	b	2f
1:	vldr	s3, [r2, #0]
	vcmp.f32	s0, s3
	vmrs	APSR_nzcv, fpscr
	it	mi
	vstrmi	s0, [r2, #0]
	vldr	s3, [r2, #4]
	vcmp.f32	s1, s3
	vmrs	APSR_nzcv, fpscr
	it	gt
	vstrgt	s1, [r2, #4]
	vldr	s3, [r2, #8]
	vadd.f32	s3, s3, s2
	vstr	s3, [r2, #8]
2:	add	r12, r12, #1
	str	r12, [r2, #12]
	add	r2, r1, r0, lsl #2
	vstr	s2, [r2, #B_LAST]
9:	msr	primask, r3
	bx	lr

@ ----------------------------------------------------------------------------
@ trend_meter - meter task, every frame after fn_080098e0_meter. While the trend is open: notes
@ that frames arrive; a frame that stored a new number (V4_TR_FRESH, usercal_mark_fresh) with
@ status 0 goes into the meter accumulator in the base unit of its unit text 0x20001030. A change
@ of quantity empties the accumulator and asks for the meter columns to be cleared.
@ No arguments, no result. Changes r0..r3, r12, s0..s3 and the flags; keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	trend_meter
	.thumb_func
	.type	trend_meter, %function
trend_meter:
	push	{r4, lr}
	bl	meterbox_frame			@ meterbox.s: frames arrive, and when
	ldr	r4, =V4
	ldrb	r0, [r4, #V4_TR_ON]
	cmp	r0, #0
	beq	9f
	ldrb	r0, [r4, #V5_KIND]		@ another tool?
	cmp	r0, #TK_TREND			@ the trend view records
	bne	9f				@ no
	movs	r0, #1
	strb	r0, [r4, #V4_TR_SEEN]
	ldrb	r0, [r4, #V4_TR_FRESH]
	cmp	r0, #0
	beq	9f
	movs	r0, #0
	strb	r0, [r4, #V4_TR_FRESH]
	ldrb	r0, [r4, #V4_TR_FROZEN]
	cmp	r0, #0
	bne	9f
	ldr	r0, =STATUS_B
	ldrb	r0, [r0]
	cmp	r0, #0
	bne	9f
	ldr	r0, =UNIT_B
	ldrb	r0, [r0]
	cmp	r0, #13
	bhi	9f
	adr	r1, tr_unit_qty
	ldrb	r2, [r1, r0]			@ r2 = quantity
	adr	r1, tr_unit_mult
	ldr	r1, [r1, r0, lsl #2]
	vmov	s1, r1
	ldr	r0, =VALUE_F
	ldr	r0, [r0]
	vmov	s0, r0
	vmul.f32	s2, s0, s1		@ s2 = value in the base unit
	mrs	r3, primask
	cpsid	i
	ldr	r1, [r4, #V4_TR_PTR]
	cmp	r1, #0
	beq	2f
	ldr	r0, [r1, #B_AQTY]
	cmp	r0, r2
	beq	2f
	str	r2, [r1, #B_AQTY]
	movs	r0, #0
	str	r0, [r1, #B_ACC + 12]
	movs	r0, #1
	str	r0, [r1, #B_RESTART]
2:	msr	primask, r3
	vmov.f32	s0, s2
	vmov.f32	s1, s2
	movs	r0, #0
	bl	trend_add
9:	pop	{r4, pc}

	.p2align 2
tr_unit_mult:	@ units 0..13: mV V ohm kohm Mohm nF uF mF F degC uA mA A degF
	.word	0x3A83126F, 0x3F800000, 0x3F800000, 0x447A0000, 0x49742400	@ 1e-3 1 1 1e3 1e6
	.word	0x3089705F, 0x358637BD, 0x3A83126F, 0x3F800000, 0x3F800000	@ 1e-9 1e-6 1e-3 1 1
	.word	0x358637BD, 0x3A83126F, 0x3F800000, 0x3F800000			@ 1e-6 1e-3 1 1
tr_unit_qty:	@ quantity: 0 voltage, 1 resistance, 2 capacitance, 3 degC, 4 current, 5 degF
	.byte	0, 0, 1, 1, 1, 2, 2, 2, 2, 3, 4, 4, 4, 5
	.p2align 2
	.ltorg

@ ----------------------------------------------------------------------------
@ the trend's channels, then the bus decoder (decode.s). A capture the software trigger rejected in
@ Normal or Single (trigger2.s) reaches only the trend, which records amplitudes. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	acq_decoders
	.thumb_func
	.type	acq_decoders, %function
acq_decoders:
	push	{r4, lr}
	bl	qual_blocked		@ rejected capture?
	cbnz	r0, 1f			@ yes: no decoder sees it
	bl	servo_decode
	bl	trend_capture
	bl	eye_capture		@ eye.s: into the eye diagram
	bl	sw_capture		@ sweep.s: into the Bode / ESR sums
	bl	decode_capture
	pop	{r4, pc}
1:	bl	trend_capture		@ the amplitude record goes on
	pop	{r4, pc}

@ ----------------------------------------------------------------------------
@ trend_capture - the raw rings of a complete acquisition into the channel accumulators: minimum,
@ maximum and mean in volts per capture. Time base index 0..3 with one channel: the 2048
@ interleaved samples of both rings with the offsets 0x20000448 / 449, as fn_080242ec builds them.
@ Else the 1024 samples of each enabled channel (mode 0x2000010c bit ch). Nothing while the trend
@ is closed or frozen. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	trend_capture
	.thumb_func
	.type	trend_capture, %function
trend_capture:
	push	{r4, r5, r6, r7, r8, r9, r10, r11, lr}
	sub	sp, #4
	ldr	r0, =V4
	ldrb	r1, [r0, #V4_TR_ON]
	cmp	r1, #0
	beq	9f
	ldrb	r1, [r0, #V5_KIND]		@ another tool?
	cmp	r1, #TK_TREND			@ the trend view records
	bne	9f				@ no
	ldrb	r1, [r0, #V4_TR_FROZEN]
	cmp	r1, #0
	bne	9f
	ldr	r4, =RAM_BASE
	ldrb	r0, [r4, #0x14]			@ mode: bit ch = channel on
	ldrb	r1, [r4, #0x2d]			@ time base index
	cmp	r1, #3
	bhi	4f
	cmp	r0, #3
	beq	4f
	tst	r0, #3
	beq	9f
	movs	r5, #0				@ r5 = taken from even samples
	movs	r6, #0				@ r6 = taken from odd samples
	movs	r1, #0				@ r1 = channel
	cmp	r0, #1
	bne	1f
	ldrb.w	r6, [r4, #0x350]		@ 0x20000448
	b	2f
1:	ldrb.w	r5, [r4, #0x351]		@ 0x20000449
	movs	r1, #1
2:	add	r7, r4, #0x5b0			@ ring 1
	add	r12, r4, #0x9b0			@ ring 2
	mov	r8, #255
	mov	r9, #0
	mov	r10, #0
	movs	r2, #0
3:	ldrb	r3, [r7, r2]
	subs	r3, r3, r5
	uxtb	r3, r3
	cmp	r3, r8
	it	lo
	movlo	r8, r3
	cmp	r3, r9
	it	hi
	movhi	r9, r3
	add	r10, r10, r3
	ldrb.w	r3, [r12, r2]
	subs	r3, r3, r6
	uxtb	r3, r3
	cmp	r3, r8
	it	lo
	movlo	r8, r3
	cmp	r3, r9
	it	hi
	movhi	r9, r3
	add	r10, r10, r3
	adds	r2, #1
	cmp.w	r2, #1024
	blo	3b
	mov	r11, #2048
	mov	r0, r1
	bl	trend_volts
	b	9f
4:	movs	r5, #0				@ r5 = channel
5:	ldrb	r0, [r4, #0x14]
	lsrs	r0, r5
	lsls	r0, r0, #31
	beq	8f
	add	r7, r4, #0x5b0
	add	r7, r7, r5, lsl #10
	mov	r8, #255
	mov	r9, #0
	mov	r10, #0
	movs	r2, #0
6:	ldrb	r3, [r7, r2]
	cmp	r3, r8
	it	lo
	movlo	r8, r3
	cmp	r3, r9
	it	hi
	movhi	r9, r3
	add	r10, r10, r3
	adds	r2, #1
	cmp.w	r2, #1024
	blo	6b
	mov	r11, #1024
	mov	r0, r5
	bl	trend_volts
8:	adds	r5, #1
	cmp	r5, #2
	blo	5b
9:	add	sp, #4
	pop	{r4, r5, r6, r7, r8, r9, r10, r11, pc}

@ ----------------------------------------------------------------------------
@ trend_roll - acquisition task, after command 3 stored one new roll sample per channel
@ (0x2000057a CH1, 0x200006a7 CH2; time base index 20 on): each enabled channel's sample into its
@ accumulator. Keeps every register except s0..s4 and the flags.
@ ----------------------------------------------------------------------------
	.global	trend_roll
	.thumb_func
	.type	trend_roll, %function
trend_roll:
	push	{r0, r1, r2, r3, r4, r5, r8, r9, r10, r11, r12, lr}
	ldr	r0, =V4
	ldrb	r1, [r0, #V4_TR_ON]
	cmp	r1, #0
	beq	9f
	ldrb	r1, [r0, #V5_KIND]		@ another tool?
	cmp	r1, #TK_TREND			@ the trend view records
	bne	9f				@ no
	ldrb	r1, [r0, #V4_TR_FROZEN]
	cmp	r1, #0
	bne	9f
	ldr	r4, =RAM_BASE
	movs	r5, #0				@ r5 = channel
1:	ldrb	r0, [r4, #0x14]
	lsrs	r0, r5
	lsls	r0, r0, #31
	beq	2f
	movw	r0, #0x482
	movw	r1, #0x5af
	cmp	r5, #0
	it	ne
	movne	r0, r1
	ldrb	r8, [r4, r0]
	mov	r9, r8
	mov	r10, r8
	mov	r11, #1
	mov	r0, r5
	bl	trend_volts
2:	adds	r5, #1
	cmp	r5, #2
	blo	1b
9:	pop	{r0, r1, r2, r3, r4, r5, r8, r9, r10, r11, r12, pc}

@ ----------------------------------------------------------------------------
@ trend_volts - r0 = channel, r4 = 0x200000f8, r8 / r9 / r10 / r11 = minimum, maximum, sum and
@ number of ring bytes: volts = (byte - 128 - offset 0x200000fc) * volts per count, with the live
@ V/div step 0x200000fa and probe 0x200000fe (25 counts a division, C21), into the channel's
@ accumulator. Changes r0..r3, r12, s0..s4 and the flags.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	trend_volts, %function
trend_volts:
	add	r3, r4, r0
	ldrb	r1, [r3, #2]			@ V/div step
	ldrb	r2, [r3, #6]			@ probe
	ldrsb	r12, [r3, #4]			@ offset
	movs	r3, #3
	udiv	r3, r1, r3			@ decade
	add	r2, r2, r3			@ r2 = tens
	add	r3, r3, r3, lsl #1
	subs	r1, r1, r3			@ step mod 3
	adr	r3, tr_uv
	ldrh	r1, [r3, r1, lsl #1]		@ uV per count of the first decade
	movs	r3, #10
1:	cbz	r2, 2f
	muls	r1, r3, r1
	subs	r2, #1
	b	1b
2:	vmov	s3, r1
	vcvt.f32.u32	s3, s3
	ldr	r1, =0x358637BD			@ 1e-6
	vmov	s4, r1
	vmul.f32	s3, s3, s4		@ s3 = volts per count
	add	r12, r12, #128			@ r12 = byte value of 0 V
	sub	r1, r8, r12
	vmov	s0, r1
	vcvt.f32.s32	s0, s0
	vmul.f32	s0, s0, s3
	sub	r1, r9, r12
	vmov	s1, r1
	vcvt.f32.s32	s1, s1
	vmul.f32	s1, s1, s3
	vmov	s2, r10
	vcvt.f32.u32	s2, s2
	vmov	s4, r11
	vcvt.f32.u32	s4, s4
	vdiv.f32	s2, s2, s4
	vmov	s4, r12
	vcvt.f32.s32	s4, s4
	vsub.f32	s2, s2, s4
	vmul.f32	s2, s2, s3
	adds	r0, #1				@ source 1 / 2
	b	trend_add

	.p2align 2
tr_uv:	.short	400, 800, 2000, 0
	.ltorg

@ ============================================================================
@ display task
@ ============================================================================

@ ----------------------------------------------------------------------------
@ trend_display - display task: TR_CODE_SYNC (r0 non-zero: draw now) and, on the trend page, every
@ TR_WAIT_TICKS without a queued code (menu_anim_frame, r0 = 0). Frees the block of a closed or
@ earlier session; on the trend page takes the block once ("no memory" when that fails), records
@ the accumulators and draws every DRAW_MS. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	trend_display
	.thumb_func
	.type	trend_display, %function
trend_display:
	push	{r4, r5, r6, r7, r8, lr}
	mov	r8, r0				@ r8 = draw now
	ldr	r5, =V4
	ldr	r4, [r5, #V4_TR_PTR]		@ r4 = block
	cbz	r4, 2f
	ldrb	r0, [r5, #V4_TR_ON]
	cbz	r0, 1f
	ldrb	r0, [r5, #V5_KIND]		@ another tool open?
	cbnz	r0, 1f				@ the trend's block goes
	ldr	r0, [r4, #B_SESSION]
	ldrb	r1, [r5, #V4_TR_SESSION]
	cmp	r0, r1
	beq	2f
1:	mrs	r1, primask
	cpsid	i
	movs	r0, #0
	str	r0, [r5, #V4_TR_PTR]
	msr	primask, r1
	mov	r0, r4
	bl	free_units_of_32_bytes
	movs	r4, #0
2:	ldrb	r0, [r5, #V4_TR_ON]
	cmp	r0, #0
	beq	9f
	ldrb	r0, [r5, #V5_KIND]		@ another tool?
	cmp	r0, #TK_TREND			@ only the trend view draws here
	bne	9f				@ no
	ldr	r0, =UI_PAGE
	ldrb	r0, [r0]
	cmp	r0, #8
	bne	9f
	ldr	r0, =TICKS
	ldr	r7, [r0]			@ r7 = now
	cmp	r4, #0
	bne	5f
	ldrb	r0, [r5, #V4_TR_NOMEM]
	ldrb	r6, [r5, #V4_TR_SESSION]
	cmp	r0, r6
	beq	9f				@ already refused in this session
	movw	r0, #B_SIZE
	bl	alloc_units_of_32_bytes
	mov	r4, r0
	cmp	r0, #0
	bne	3f
	strb	r6, [r5, #V4_TR_NOMEM]
	bl	trend_nomem
	b	9f
3:	movw	r1, #B_SIZE
	bl	trend_zero
	str	r6, [r4, #B_SESSION]
	mov	r0, #1000
	str	r0, [r4, #B_COLMS]
	str	r7, [r4, #B_START]
	str	r7, [r4, #B_ENTRY]
	movs	r0, #0xFF
	str	r0, [r4, #B_QTY]
	str	r0, [r4, #B_AQTY]
	str	r4, [r5, #V4_TR_PTR]		@ published: the sources add from here on
	mov	r8, #1
5:	mov	r0, r4
	mov	r1, r7
	bl	trend_advance
	cmp	r8, #0
	bne	6f
	ldr	r0, [r4, #B_DRAWN]
	subs	r0, r7, r0
	cmp.w	r0, #DRAW_MS
	blo	9f
6:	str	r7, [r4, #B_DRAWN]
	mov	r0, r4
	mov	r1, r7
	bl	trend_draw
9:	pop	{r4, r5, r6, r7, r8, pc}

@ ----------------------------------------------------------------------------
@ trend_zero - r0 = word-aligned address, r1 = bytes (a multiple of 4). Leaf; changes r1, r2.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	trend_zero, %function
	.global	trend_zero			@ also zoom.s
trend_zero:
	movs	r2, #0
1:	subs	r1, #4
	str	r2, [r0, r1]
	bne	1b
	bx	lr

@ ----------------------------------------------------------------------------
@ trend_advance - r0 = block, r1 = tick now (display task): the clear request, freezing, the
@ accumulators into the open column, then the columns the time has passed (merging when the 300th
@ is used up). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	trend_advance, %function
trend_advance:
	push	{r4, r5, r6, r7, r8, r9, r10, lr}
	sub	sp, #48				@ the accumulators taken
	mov	r4, r0
	mov	r7, r1
	ldr	r5, =V4
	ldrb	r0, [r5, #V4_TR_CMD]
	cbz	r0, 2f
	movs	r0, #0				@ clear: columns, accumulators, time
	strb	r0, [r5, #V4_TR_CMD]
	add	r0, r4, #B_STORE
	movw	r1, #3 * SRC_BYTES
	bl	trend_zero
	mrs	r1, primask
	cpsid	i
	movs	r0, #0
	str	r0, [r4, #B_ACC + 12]
	str	r0, [r4, #B_ACC + 28]
	str	r0, [r4, #B_ACC + 44]
	msr	primask, r1
	str	r0, [r4, #B_COL]
	str	r0, [r4, #B_PAUSED]
	mov	r0, #1000
	str	r0, [r4, #B_COLMS]
	str	r7, [r4, #B_START]
2:	ldrb	r0, [r5, #V4_TR_FROZEN]
	ldr	r1, [r4, #B_PAUSED]
	cbz	r0, 3f
	cmp	r1, #0
	bne	99f
	movs	r0, #1
	str	r0, [r4, #B_PAUSED]
	str	r7, [r4, #B_PAUSE]
	b	99f
3:	cbz	r1, 4f
	ldr	r0, [r4, #B_PAUSE]		@ frozen time does not count
	subs	r0, r7, r0
	ldr	r1, [r4, #B_START]
	add	r1, r1, r0
	str	r1, [r4, #B_START]
	movs	r0, #0
	str	r0, [r4, #B_PAUSED]
4:	mrs	r6, primask
	cpsid	i
	ldr	r8, [r4, #B_RESTART]
	movs	r0, #0
	str	r0, [r4, #B_RESTART]
	ldr	r9, [r4, #B_AQTY]
	movs	r2, #0
5:	add	r3, r4, r2
	ldr	r1, [r3, #B_ACC]
	str	r1, [sp, r2]
	adds	r2, #4
	cmp	r2, #48
	blo	5b
	str	r0, [r4, #B_ACC + 12]
	str	r0, [r4, #B_ACC + 28]
	str	r0, [r4, #B_ACC + 44]
	msr	primask, r6
	str	r9, [r4, #B_QTY]
	cmp	r8, #0
	beq	6f
	add	r0, r4, #B_STORE		@ another quantity: the meter trace starts again
	movw	r1, #SRC_BYTES
	bl	trend_zero
6:	movs	r6, #0				@ r6 = source
7:	add	r1, sp, r6, lsl #4
	ldr	r0, [r1, #12]
	cbz	r0, 8f
	vmov	s1, r0
	vcvt.f32.u32	s1, s1
	vldr	s0, [r1, #8]
	vdiv.f32	s0, s0, s1		@ sum -> mean
	vstr	s0, [r1, #8]
	movw	r0, #SRC_BYTES
	mul	r0, r6, r0
	ldr	r2, [r4, #B_COL]
	add	r0, r0, r2, lsl #4
	add	r0, r0, r4
	adds	r0, #B_STORE
	bl	trend_combine
8:	adds	r6, #1
	cmp	r6, #3
	blo	7b
10:	ldr	r0, [r4, #B_START]
	ldr	r1, [r4, #B_COLMS]
	subs	r2, r7, r0
	cmp	r2, r1
	blo	99f
	add	r0, r0, r1
	str	r0, [r4, #B_START]
	ldr	r0, [r4, #B_COL]
	adds	r0, #1
	str	r0, [r4, #B_COL]
	cmp.w	r0, #COLUMNS
	blo	10b
	mov	r0, r4
	bl	trend_merge
	movs	r0, #COLUMNS / 2
	str	r0, [r4, #B_COL]
	ldr	r0, [r4, #B_COLMS]
	lsls	r0, r0, #1
	str	r0, [r4, #B_COLMS]
	b	10b
99:	add	sp, #48
	pop	{r4, r5, r6, r7, r8, r9, r10, pc}

@ ----------------------------------------------------------------------------
@ trend_combine - r0 = record, r1 = record added into it: {min, max, mean, count}; the mean is
@ weighted by the counts; a record with count 0 adds nothing. Leaf; changes r2, r3, r12, s0..s3
@ and the flags.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	trend_combine, %function
trend_combine:
	ldr	r2, [r1, #12]
	cmp	r2, #0
	beq	9f
	ldr	r3, [r0, #12]
	cmp	r3, #0
	bne	1f
	str	r2, [r0, #12]
	ldr	r2, [r1, #0]
	str	r2, [r0, #0]
	ldr	r2, [r1, #4]
	str	r2, [r0, #4]
	ldr	r2, [r1, #8]
	str	r2, [r0, #8]
	bx	lr
1:	vldr	s0, [r0, #0]
	vldr	s1, [r1, #0]
	vcmp.f32	s1, s0
	vmrs	APSR_nzcv, fpscr
	it	mi
	vstrmi	s1, [r0, #0]
	vldr	s0, [r0, #4]
	vldr	s1, [r1, #4]
	vcmp.f32	s1, s0
	vmrs	APSR_nzcv, fpscr
	it	gt
	vstrgt	s1, [r0, #4]
	add	r12, r2, r3
	str	r12, [r0, #12]
	vldr	s0, [r0, #8]
	vldr	s1, [r1, #8]
	vsub.f32	s1, s1, s0
	vmov	s2, r2
	vcvt.f32.u32	s2, s2
	vmov	s3, r12
	vcvt.f32.u32	s3, s3
	vmul.f32	s1, s1, s2
	vdiv.f32	s1, s1, s3
	vadd.f32	s0, s0, s1
	vstr	s0, [r0, #8]
9:	bx	lr

@ ----------------------------------------------------------------------------
@ trend_merge - r0 = block: columns 2i and 2i + 1 of every source into column i, columns 150..299
@ emptied. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	trend_merge, %function
trend_merge:
	push	{r4, r5, r6, r7, lr}
	sub	sp, #20
	add	r4, r0, #B_STORE		@ r4 = source
	movs	r7, #3
1:	movs	r5, #0				@ r5 = new column
2:	add	r6, r4, r5, lsl #5		@ r6 = old pair
	ldr	r0, [r6, #0]
	str	r0, [sp, #0]
	ldr	r0, [r6, #4]
	str	r0, [sp, #4]
	ldr	r0, [r6, #8]
	str	r0, [sp, #8]
	ldr	r0, [r6, #12]
	str	r0, [sp, #12]
	mov	r0, sp
	add	r1, r6, #16
	bl	trend_combine
	add	r6, r4, r5, lsl #4
	ldr	r0, [sp, #0]
	str	r0, [r6, #0]
	ldr	r0, [sp, #4]
	str	r0, [r6, #4]
	ldr	r0, [sp, #8]
	str	r0, [r6, #8]
	ldr	r0, [sp, #12]
	str	r0, [r6, #12]
	adds	r5, #1
	cmp	r5, #COLUMNS / 2
	blo	2b
	add	r0, r4, #SRC_BYTES / 2
	movw	r1, #SRC_BYTES / 2
	bl	trend_zero
	add.w	r4, r4, #SRC_BYTES
	subs	r7, #1
	bne	1b
	add	sp, #20
	pop	{r4, r5, r6, r7, pc}

	.ltorg

@ ----------------------------------------------------------------------------
@ trend_region - r0 = x, r1 = y, r2 = width, r3 = height: the region record over the buffer r6,
@ cleared to black. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	trend_region, %function
	.global	trend_region			@ also zoom.s
trend_region:
	push	{r4, lr}
	ldr	r4, =LCD_RECT
	strh	r0, [r4, #0]
	strh	r1, [r4, #2]
	strh	r2, [r4, #4]
	strh	r3, [r4, #6]
	str	r6, [r4, #8]
	mul	r1, r2, r3
	lsls	r1, r1, #1
	mov	r0, r6
	bl	trend_zero
	pop	{r4, pc}

@ ----------------------------------------------------------------------------
@ trend_flush - sends the region to the display and waits until the transfer ends. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	trend_flush, %function
	.global	trend_flush			@ also zoom.s
trend_flush:
	push	{r4, lr}
	bl	fn_08042ee0
	ldr	r0, =LCD_SEM
	ldr	r0, [r0]
	mov	r1, #0xFFFFFFFF
	bl	semaphore_take_timeout
	pop	{r4, pc}

@ ----------------------------------------------------------------------------
@ trend_text - r0 = x, r1 = y, r2 = width, r3 = text, r12 = colour: one 16 px line, left aligned,
@ small font. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	trend_text, %function
	.global	trend_text			@ also zoom.s
trend_text:
	push	{r4, lr}
	sub	sp, #16
	str	r3, [sp, #0]
	ldr	r4, =FONT_SMALL
	str	r4, [sp, #4]
	str	r12, [sp, #8]
	movs	r4, #0
	str	r4, [sp, #12]
	movs	r3, #16
	bl	draw_wrapped_text_in_box
	add	sp, #16
	pop	{r4, pc}

@ ----------------------------------------------------------------------------
@ trend_nomem - "no memory" in the middle of the screen. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	trend_nomem, %function
	.global	trend_nomem			@ also zoom.s
trend_nomem:
	push	{r4, r5, r6, lr}
	movw	r0, #6400			@ 200 x 16 x 2
	bl	alloc_units_of_32_bytes
	mov	r6, r0
	cbz	r0, 9f
	movs	r0, #60
	movs	r1, #100
	movs	r2, #200
	movs	r3, #16
	bl	trend_region
	movs	r0, #60
	movs	r1, #100
	movs	r2, #200
	ldr	r3, =tr_t_nomem
	movw	r12, #C_WHITE
	bl	trend_text
	bl	trend_flush
	mov	r0, r6
	bl	free_units_of_32_bytes
9:	pop	{r4, r5, r6, pc}

@ ----------------------------------------------------------------------------
@ trend_draw - r0 = block, r1 = tick now: the whole page. Top line (y 0..17): elapsed time, time
@ per column, "HOLD" while frozen. Below, 74 px for each source that is on (the meter, CH1, CH2 by
@ the mode byte): label, min, max, average and last, then the graph, 300 columns from x 10, 42 px.
@ Unused slots are cleared. Nothing when the buffer cannot be taken. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	trend_draw, %function
trend_draw:
	push	{r4, r5, r6, r7, r8, r9, r10, lr}
	sub	sp, #8
	mov	r4, r0
	mov	r9, r1				@ r9 = now
	movw	r0, #DRAW_BYTES
	bl	alloc_units_of_32_bytes
	mov	r6, r0
	cmp	r0, #0
	beq	98f
	movs	r0, #0
	movs	r1, #0
	mov	r2, #320
	movs	r3, #18
	bl	trend_region
	ldr	r0, [r4, #B_COL]		@ elapsed = columns passed + the open one's part
	ldr	r1, [r4, #B_COLMS]
	ldr	r2, [r4, #B_PAUSED]
	mov	r3, r9
	cmp	r2, #0
	it	ne
	ldrne	r3, [r4, #B_PAUSE]
	ldr	r2, [r4, #B_START]
	subs	r3, r3, r2
	mla	r0, r0, r1, r3			@ ms
	mov	r2, #1000
	udiv	r0, r0, r2			@ s
	udiv	r7, r1, r2			@ r7 = s per column
	movw	r2, #3600
	udiv	r5, r0, r2			@ r5 = hours
	mls	r0, r5, r2, r0
	movs	r2, #60
	udiv	r3, r0, r2			@ r3 = minutes
	mls	r0, r3, r2, r0			@ r0 = seconds
	str	r0, [sp, #0]
	str	r7, [sp, #4]
	mov	r2, r5
	ldr	r0, =TEXT_BUF
	ldr	r1, =tr_f_time
	bl	format_to_buffer_080073b4
	movs	r0, #4
	movs	r1, #1
	movw	r2, #240
	ldr	r3, =TEXT_BUF
	movw	r12, #C_WHITE
	bl	trend_text
	ldr	r0, [r4, #B_PAUSED]
	cbz	r0, 1f
	mov	r0, #264
	movs	r1, #1
	movs	r2, #52
	ldr	r3, =tr_t_hold
	movw	r12, #C_CH1
	bl	trend_text
1:	ldr	r0, =V4 + V5_PTR		@ the tools block
	ldr	r0, [r0]
	cbz	r0, 11f				@ none: never zoomed
	ldrh	r1, [r0, #T_VIEW]		@ horizontal and vertical zoom
	cbz	r1, 11f				@ unzoomed: no note
	adds	r0, #T_VIEW
	bl	zoom_tag			@ zoom.s: "ZOOM 4x V1x H"
	mov	r3, r0
	movs	r0, #150			@ between the time and HOLD
	movs	r1, #1
	movs	r2, #112
	movw	r12, #C_CH2
	bl	trend_text
11:	bl	trend_flush
	movs	r7, #18				@ r7 = y of the next slot
	movs	r5, #0				@ r5 = source
2:	cbz	r5, 3f
	ldr	r0, =RAM_BASE
	ldrb	r0, [r0, #0x14]
	subs	r1, r5, #1
	lsrs	r0, r1
	lsls	r0, r0, #31
	beq	4f
3:	mov	r0, r5
	mov	r1, r7
	mov	r2, r9
	bl	trend_strip
	adds	r7, #74
4:	adds	r5, #1
	cmp	r5, #3
	blo	2b
5:	cmp	r7, #240
	bhs	6f
	movs	r0, #0
	mov	r1, r7
	mov	r2, #320
	movs	r3, #32
	bl	trend_region
	bl	trend_flush
	movs	r0, #0
	add	r1, r7, #32
	mov	r2, #320
	movs	r3, #42
	bl	trend_region
	bl	trend_flush
	adds	r7, #74
	b	5b
6:	mov	r0, r6
	bl	free_units_of_32_bytes
	b	99f
98:	bl	trend_nomem			@ no drawing buffer: say so, tried again in DRAW_MS
99:	add	sp, #8
	pop	{r4, r5, r6, r7, r8, r9, r10, pc}

	.ltorg

@ ----------------------------------------------------------------------------
@ trend_strip - r0 = source, r1 = y, r2 = tick now, r4 = block, r6 = drawing buffer: the texts and
@ the graph of one source. Band minimum..maximum in the source's colour, the mean as a white line,
@ empty columns left as gaps; both scaled to the source's minimum and maximum. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	trend_strip, %function
trend_strip:
	push	{r4, r5, r6, r7, r8, r9, r10, r11, lr}
	sub	sp, #28				@ [sp] the total {min, max, mean, count}, [sp,#16] now,
						@ [sp,#20] the column's record
	mov	r5, r0				@ r5 = source
	mov	r7, r1				@ r7 = y
	str	r2, [sp, #16]
	movs	r0, #0
	str	r0, [sp, #12]
	movw	r0, #SRC_BYTES
	mul	r0, r5, r0
	add	r0, r0, r4
	add	r8, r0, #B_STORE		@ r8 = the source's columns
	movs	r9, #0
1:	mov	r0, sp
	add	r1, r8, r9, lsl #4
	bl	trend_combine
	add	r9, r9, #1
	cmp.w	r9, #COLUMNS
	blo	1b
	movs	r0, #0
	mov	r1, r7
	mov	r2, #320
	movs	r3, #32
	bl	trend_region
	ldr	r3, =tr_t_ch1			@ label and colour
	movw	r10, #C_CH1
	cmp	r5, #1
	beq	3f
	ldr	r3, =tr_t_ch2
	movw	r10, #C_CH2
	cmp	r5, #2
	beq	3f
	movw	r10, #C_METER
	ldr	r3, =tr_t_meter
	ldr	r0, =HOLD_B
	ldrb	r0, [r0]
	cmp	r0, #0
	it	ne
	ldrne	r3, =tr_t_mhold
	ldr	r0, =V4
	ldrb	r0, [r0, #V4_TR_SEEN]
	cbnz	r0, 3f
	ldr	r0, [sp, #16]
	ldr	r1, [r4, #B_ENTRY]
	subs	r0, r0, r1
	movw	r1, #NO_METER_MS
	cmp	r0, r1
	it	hs
	ldrhs	r3, =tr_t_nometer
3:	movs	r0, #2
	mov	r1, r7
	movs	r2, #56
	mov	r12, r10
	bl	trend_text
	ldr	r0, [sp, #12]
	cmp	r0, #0
	beq	6f
	ldr	r11, =tr_t_volt			@ r11 = unit
	mov	r9, #1				@ r9 = 1: SI prefix
	cbnz	r5, 4f
	ldr	r0, [r4, #B_QTY]
	ldr	r11, =tr_t_empty
	cmp	r0, #5
	bhi	4f
	cmp	r0, #3
	it	eq
	moveq	r9, #0
	cmp	r0, #5
	it	eq
	moveq	r9, #0
	adr	r1, tr_qty_unit
	ldrb	r0, [r1, r0]
	ldr	r1, =d_0804c404
	ldr	r11, [r1, r0, lsl #2]
4:	ldr	r0, [sp, #0]
	ldr	r1, =tr_t_min
	mov	r2, r11
	mov	r3, r9
	bl	trend_value
	mov	r3, r0
	movs	r0, #60
	mov	r1, r7
	movs	r2, #128
	movw	r12, #C_WHITE
	bl	trend_text
	ldr	r0, [sp, #4]
	ldr	r1, =tr_t_max
	mov	r2, r11
	mov	r3, r9
	bl	trend_value
	mov	r3, r0
	movs	r0, #190
	mov	r1, r7
	movs	r2, #128
	movw	r12, #C_WHITE
	bl	trend_text
	ldr	r0, [sp, #8]
	ldr	r1, =tr_t_avg
	mov	r2, r11
	mov	r3, r9
	bl	trend_value
	mov	r3, r0
	movs	r0, #60
	add	r1, r7, #16
	movs	r2, #128
	movw	r12, #C_WHITE
	bl	trend_text
	add	r0, r4, r5, lsl #2
	ldr	r0, [r0, #B_LAST]
	ldr	r1, =tr_t_last
	mov	r2, r11
	mov	r3, r9
	bl	trend_value
	mov	r3, r0
	movs	r0, #190
	add	r1, r7, #16
	movs	r2, #128
	movw	r12, #C_WHITE
	bl	trend_text
6:	bl	trend_flush
	movs	r0, #0
	add	r1, r7, #32
	mov	r2, #320
	movs	r3, #42
	bl	trend_region
	ldr	r0, [sp, #12]
	cmp	r0, #0
	beq	8f
	vldr	s14, [sp, #0]			@ s14 = lowest
	vldr	s13, [sp, #4]			@ s13 = highest
	vldr	s0, [sp, #4]
	vsub.f32	s0, s0, s14
	movs	r0, #0
	vmov	s15, r0				@ s15 = px per unit, 0 when all are equal
	vcmp.f32	s0, #0
	vmrs	APSR_nzcv, fpscr
	ble	61f
	movs	r0, #0
	movt	r0, #0x4224			@ 41.0
	vmov	s1, r0
	vdiv.f32	s15, s1, s0
61:	movs	r9, #0				@ r9 = column
	mov	r11, #-1			@ r11 = mean of the column before, -1 none
7:	mov	r0, r9				@ screen column
	mov	r1, r8				@ the source's columns
	bl	trend_column			@ r0 = the record this column shows
	str	r0, [sp, #20]
	ldr	r1, [r0, #12]
	cmp	r1, #0
	bne	71f
	mov	r11, #-1
	b	73f
71:	vldr	s0, [r0, #4]			@ maximum: the upper end
	bl	trend_y
	mov	r2, r1
	ldr	r0, [sp, #20]
	vldr	s0, [r0, #0]
	bl	trend_y
	mov	r3, r1				@ lower end
	mov	r1, r2
	mov	r2, r3
	mov	r3, r10
	mov	r0, r9
	bl	trend_vline
	ldr	r0, [sp, #20]
	vldr	s0, [r0, #8]
	bl	trend_y
	mov	r2, r1				@ r2 = this mean's y
	cmp	r11, #-1
	it	eq
	moveq	r11, r1
	cmp	r11, r2
	ite	lo
	movlo	r1, r11
	movhs	r1, r2
	mov	r3, r11
	mov	r11, r2
	cmp	r3, r2
	it	hi
	movhi	r2, r3				@ r1..r2 = from the mean before to this one
	mov	r0, r9
	movw	r3, #C_WHITE
	bl	trend_vline
73:	add	r9, r9, #1
	cmp.w	r9, #COLUMNS
	blo	7b
8:	bl	trend_flush
	add	sp, #28
	pop	{r4, r5, r6, r7, r8, r9, r10, r11, pc}

	.p2align 2
tr_qty_unit:	@ unit text index per quantity: V ohm F degC A degF
	.byte	1, 2, 8, 9, 12, 13
	.p2align 2

@ ----------------------------------------------------------------------------
@ trend_column - r0 = screen column 0..299, r1 = the source's columns. Output: r0 = the record the screen
@ column shows: column r0 unzoomed, else the first column view_columns names for it (a zoomed view
@ shows at most half of the 300 columns, so every recorded column is first in some screen column).
@ Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	trend_column, %function
trend_column:
	push	{r4, r5, lr}
	sub	sp, #4
	mov	r4, r0				@ r4 = column
	mov	r5, r1				@ r5 = columns
	ldr	r0, =V4 + V5_PTR		@ the tools block
	ldr	r0, [r0]
	cmp	r0, #0				@ none?
	beq	8f				@ unzoomed
	adds	r0, #T_VIEW			@ the view state
	ldrb	r1, [r0]			@ horizontal zoom
	cmp	r1, #0				@ unzoomed?
	beq	8f				@ its own record
	mov	r1, #COLUMNS			@ items
	mov	r2, r4				@ screen column
	mov	r3, #COLUMNS			@ screen columns
	bl	view_columns			@ r0 = the item
	mov	r4, r0
8:	add	r0, r5, r4, lsl #4		@ its record
	add	sp, #4
	pop	{r4, r5, pc}

@ ----------------------------------------------------------------------------
@ trend_y - s0 = value, s14 = lowest, s15 = px per unit, s13 = highest: r1 = row 0..41 of the graph
@ (20 when all values are equal); with a vertical zoom the row view_row gives for the visible part.
@ Keeps r0, r2, r3; changes r1, s0..s5 and the flags.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	trend_y, %function
trend_y:
	movs	r1, #20
	vcmp.f32	s15, #0
	vmrs	APSR_nzcv, fpscr
	beq	9f
	ldr	r1, =V4 + V5_PTR		@ the tools block
	ldr	r1, [r1]
	cbz	r1, 1f				@ none
	ldrb	r1, [r1, #T_VIEW + 1]		@ vertical zoom
	cbz	r1, 1f				@ none
	push	{r0, r2, r3, lr}
	ldr	r0, =V4 + V5_PTR
	ldr	r0, [r0]
	adds	r0, #T_VIEW			@ the view state
	movs	r1, #42				@ rows
	vmov.f32	s1, s14			@ lowest
	vmov.f32	s2, s13			@ highest
	bl	view_row			@ r0 = row
	mov	r1, r0
	pop	{r0, r2, r3, pc}
1:	vsub.f32	s0, s0, s14
	vmul.f32	s0, s0, s15
	vcvt.s32.f32	s0, s0
	vmov	r1, s0
	rsb	r1, r1, #41
	cmp	r1, #0
	it	lt
	movlt	r1, #0
	cmp	r1, #41
	it	gt
	movgt	r1, #41
9:	bx	lr

@ ----------------------------------------------------------------------------
@ trend_vline - r0 = column, r1 = first row, r2 = last row, r3 = colour, r6 = buffer of a 320 px
@ wide region: pixels at x = column + 10. Leaf; changes r0..r2, r12.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	trend_vline, %function
trend_vline:
	adds	r0, #10
	mov	r12, #320
	mla	r0, r1, r12, r0
	add	r0, r6, r0, lsl #1
1:	strh	r3, [r0]
	add	r0, r0, #640
	adds	r1, #1
	cmp	r1, r2
	ble	1b
	bx	lr

@ ----------------------------------------------------------------------------
@ trend_value - r0 = f32 bits, r1 = label, r2 = unit text, r3 = 1: with SI prefix (n u m k M):
@ "label value unit" with four significant digits at 0x20008360. Output: r0 = 0x20008360.
@ Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	trend_value, %function
	.global	trend_value			@ also zoom.s
trend_value:
	push	{r4, r5, r6, r7, lr}
	sub	sp, #36				@ [sp] / [sp,#4] arguments, [sp,#8] the number
	mov	r4, r1
	mov	r5, r2
	ldr	r6, =tr_t_empty			@ r6 = prefix
	cbz	r3, 3f
	vmov	s0, r0
	vabs.f32	s1, s0
	vcmp.f32	s1, #0
	vmrs	APSR_nzcv, fpscr
	beq	3f
	adr	r7, tr_prefix
	movs	r2, #5				@ the last row takes the rest
1:	vldr	s2, [r7, #0]
	vcmp.f32	s1, s2
	vmrs	APSR_nzcv, fpscr
	bmi	2f
	adds	r7, #12
	subs	r2, #1
	bne	1b
2:	vldr	s2, [r7, #4]
	vmul.f32	s0, s0, s2
	vmov	r0, s0
	ldr	r6, [r7, #8]
3:	bl	float_to_double
	mov	r2, r0
	mov	r3, r1
	add	r0, sp, #8
	ldr	r1, =tr_f_number
	bl	format_to_buffer_080073b4
	str	r6, [sp, #0]
	str	r5, [sp, #4]
	ldr	r0, =TEXT_BUF
	ldr	r1, =tr_f_value
	mov	r2, r4
	add	r3, sp, #8
	bl	format_to_buffer_080073b4
	ldr	r0, =TEXT_BUF
	add	sp, #36
	pop	{r4, r5, r6, r7, pc}

	.p2align 2
tr_prefix:	@ {magnitude below, factor, prefix}
	.word	0x358637BD, 0x4E6E6B28, tr_t_n		@ 1e-6, 1e9
	.word	0x3A83126F, 0x49742400, tr_t_u		@ 1e-3, 1e6
	.word	0x3F800000, 0x447A0000, tr_t_m		@ 1, 1e3
	.word	0x447A0000, 0x3F800000, tr_t_empty	@ 1e3, 1
	.word	0x49742400, 0x3A83126F, tr_t_k		@ 1e6, 1e-3
	.word	0x7F800000, 0x358637BD, tr_t_mega	@ the rest, 1e-6
	.ltorg

tr_f_time:	.asciz	"%u:%02u:%02u  %us/col"
tr_f_number:	.asciz	"%.4g"
tr_f_value:	.asciz	"%s %s%s%s"
tr_t_meter:	.asciz	"METER"
tr_t_mhold:	.asciz	"M HOLD"
tr_t_nometer:	.asciz	"no meter"
tr_t_ch1:	.asciz	"CH1"
tr_t_ch2:	.asciz	"CH2"
tr_t_hold:	.asciz	"HOLD"
tr_t_nomem:	.asciz	"no memory"
tr_t_min:	.asciz	"min"
tr_t_max:	.asciz	"max"
tr_t_avg:	.asciz	"avg"
tr_t_last:	.asciz	"last"
tr_t_volt:	.asciz	"V"
tr_t_n:		.asciz	"n"
tr_t_u:		.asciz	"u"
tr_t_m:		.asciz	"m"
tr_t_k:		.asciz	"k"
tr_t_mega:	.asciz	"M"
tr_t_empty:	.asciz	""
	.p2align 2
