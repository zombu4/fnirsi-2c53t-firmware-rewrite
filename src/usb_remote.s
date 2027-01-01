@ usb_remote.s - remote control of the meter functions over the USB control channel (PROTOCOL.md
@ sections 4.3 .. 4.10 and 4.12): multimeter, oscilloscope, settings, screenshot, files and events.
@ Part of the FNIRSI 2C53T firmware rewrite.
@
@ Jobs. A command that changes what the meter does runs in the task that owns that state, the same
@ way a key press does:
@ - the usb task stores a job function in V_KJOB (key task) or V_DJOB (display task) and posts the
@   code REMOTE_CODE (0x80) to that task's queue (key queue *0x20002D70, display queue *0x20002D6C);
@ - the key task's dispatcher (fn_08040008, keys_26.s) and the display task's dispatcher (fn_0803da50,
@   ui_keys_68.s) call key_task_dispatch / display_task_dispatch instead of their table lookup; for
@   REMOTE_CODE these take the job (interrupts off while it is read and cleared, so it runs once) and
@   run it on the private stack JOB_STACK_TOP (the tasks' own stacks are 0x80 / 0x180 words and their
@   free margin is not measured), store its status in V_JRES and return to the dispatcher's loop;
@   every other code goes to the vendor table exactly as before;
@ - the key task skips its dispatch while autoset / auto-correction run (bytes 0x20000127, 0x20000128,
@   0x2000012B, 0x20001024) and while a screenshot is saved (0x20000F08 1 or 0xFF): a job posted then is
@   dropped by the dispatcher, the usb task takes it back after 500 ms and answers status 4 (busy). Nothing
@   runs it later: the host sends the request again. Keys of KEY, PAGE and DRIVE 0 go the same way
@   (post_key, usb_ctl.s: KEYIN_CODE), so a key the meter ignores is answered with status 4 too.
@ Jobs change settings through the vendor key handlers (the functions of the key table d_08046548), so
@ every change has the vendor's side effects (meter-chip commands, FPGA commands, redraws); scope menu
@ items are applied through the menu's own handler (menu_apply).
@
@ Facts used (research 2026-11-18, file:line in the vendor-port sources):
@ - Meter page (UI page 1): index 0x20001025 (0 auto, 1 voltage, 2 diode / continuity, 3 resistance,
@   4 capacitance, 5 temperature, 6 small current, 7 large current), sub-function 0x2000102E (1 / 2),
@   temperature unit 0x20001031, hold 0x20001034 (key 15, fn_0800bd60; page 1 draws "HOLD" from it,
@   waveform_84.s), relative 0x20001035 (key 7, fn_0800d548; reading = value - reference, misc_40.s),
@   keys 13 / 14 (fn_0800b1f8 / fn_0800b7cc) index - 1 / + 1, key 2 (fn_0800cb50) auto, key 4
@   (fn_0800d120) toggles the sub-function or the temperature unit; all six do nothing while the high
@   nibble of 0x20001055 is 0xB (ui_keys_64..67.s).
@ - Scope page (UI page 2): selection 0x2000044C (low nibble 0 V/div + timebase, 1 offset, 2 trigger
@   level, 3 cursors; bit 7 channel), key 5 (fn_0800d2f8) cycles it, key 4 toggles bit 7 when both
@   channels are on; keys 11 / 12 (fn_0800a148 / fn_0800a900) + 1 / - 1 of the selected value; keys
@   13 / 14 (fn_0800b1f8 / fn_0800b7cc) timebase + 1 / - 1 at selection 0; key 15 (fn_0800bd60) run /
@   stop; key 2 (fn_0800cb50) autoset; key 16 (fn_0800df58) auto-correction.  Per channel n: coupling
@   0x200000F8 + n (0 AC, 1 DC), V/div step 0x200000FA + n (0..9), offset 0x200000FC + n (s8,
@   -100..100), probe 0x200000FE + n (0 x1, 1 x10), FFT 0x20000102 + n; channel enable bits 0x2000010C;
@   timebase 0x20000125 (0..28); running 0x20000126; trigger source 0x2000010E, mode 0x2000010F (0
@   normal, 1 auto, 2 single), edge 0x20000110, level 0x20000114 (s16, -100..100); display samples
@   0x2000044E + 0x12D * n (301 bytes), start / count halfwords 0x20000EAC / 0x20000EAE.
@ - Scope menu = UI page 9: 0x20001061 sub-mode (1 = choosing a value), 0x20001062 item, 0x20001063
@   value; key 15 at sub-mode 1 applies (item 3 / 4 = CH1 / CH2: value 0 enable, 1 probe, 2 coupling,
@   3 FFT; item 5 trigger: 0 mode, 1 edge, 2 source); the menu redraws (display codes 0x13 / 0x14,
@   fn_080103f4 / fn_08010584) return at once unless the page is 9.
@ - Settings: backlight 0x20001059 (25..100, also written to 0x40015034), sound 0x2000105A (0..10),
@   startup option 0x2000105C (0..4: the menu's entries None, Multimeter, Oscilloscope, Signal
@   Generator and this firmware's Last used), auto shutdown 0x2000105D (0 off, 1..3), grid
@   brightness V2 + V2_GRIDLVL (1..10, src/parts/reserved_ram.inc); save_settings_to_flash
@   (settings_53.s) writes the settings page and ends in settings_saved.
@ - Screen read-back: fn_080097e8 (lcd_hw_27.s) reads the rectangle of the record 0x20008350 (x, y,
@   w, h halfwords, +8 buffer) from the LCD as RGB565.
@ - Files: file_open (mode 1 read, 10 write + create / truncate), file_read / file_write (r3 = count),
@   file_seek, file_close, dir_open, dir_read_entry (record: +0 size, +8 attribute, +0x16 long name,
@   empty name = end), object_release (directory close), path_delete (path at 0x20008360; 96 bytes
@   below the 32-byte pool at 0x200083C0); file object 0x102C bytes (+0x0C size), directory object
@   0x30, entry record 0x118 (filesystem_06..08.s).

	.syntax unified
	.arch armv7e-m
	.fpu fpv4-sp-d16
	.thumb


	.include "common/layout.inc"
	.include "src/parts/usb_ctl.inc"
	.include "src/parts/reserved_ram.inc"
	.include "src/parts/tools.inc"

	.equ	DMM_INDEX,	0x20001025
	.equ	DMM_SUB,	0x2000102E
	.equ	DMM_TUNIT,	0x20001031
	.equ	DMM_HOLD_B,	0x20001034
	.equ	DMM_REL_B,	0x20001035
	.equ	DMM_DETECT,	0x20001055
	.equ	SC_SEL,		0x2000044C
	.equ	KEY_REPEAT,	0x20002D50		@ halfword: key repeat mask
	.equ	FPGA_QUEUE,	0x20002D78		@ queue of the FPGA task's commands (scope_acq_49.s)
	.equ	SC_COUPLING,	0x200000F8
	.equ	SC_VDIV,	0x200000FA
	.equ	SC_OFFSET,	0x200000FC
	.equ	SC_PROBE,	0x200000FE
	.equ	SC_FFT,		0x20000102
	.equ	SC_ENABLE,	0x2000010C
	.equ	SC_TSOURCE,	0x2000010E
	.equ	SC_TMODE,	0x2000010F
	.equ	SC_TEDGE,	0x20000110
	.equ	SC_TLEVEL,	0x20000114
	.equ	SC_TIMEBASE,	0x20000125
	.equ	SC_RUNNING,	0x20000126
	.equ	SC_SAMPLES,	0x2000044E
	.equ	SC_START,	0x20000EAC
	.equ	SET_BACKLIGHT,	0x20001059
	.equ	SET_SOUND,	0x2000105A
	.equ	SET_STARTUP,	0x2000105C
	.equ	SET_AUTOOFF,	0x2000105D
	.equ	BACKLIGHT_PWM,	0x40015034
	.equ	BATTERY_LEVEL,	0x2000105F
	.equ	LCD_RECT,	0x20008350
	.equ	PATH_BUF,	0x20008360
	.equ	PATH_BUF_SIZE,	96
	.equ	FILE_CHUNK,	500		@ file bytes per FILE_READ answer (status + total + 500 <= 512)

	.section .text.usb_ctl,"ax",%progbits
	.p2align 2

@ ============================================================================
@ Task side: dispatcher hooks and job execution
@ ============================================================================

@ key_task_dispatch - called by the key task's dispatcher with r0 = received code (keys_26.s).
@ REMOTE_CODE runs the posted job; RESTORE_CODE (posted by meter_track) runs meter_restore; LINK_CODE
@ (posted by meterbox_track) runs meterbox_job; tools_menu_key and tool_key (tools.s) see keys first; other
@ codes are recorded for the KEY_PRESSED event and go to the vendor handler of the key table
@ d_08046548 (code n -> word n - 1), as the dispatcher did itself. The meter's function keys 2
@ (auto), 4 (sub-function / unit), 13 and 14 (index - 1 / + 1) on UI page 1 (page byte & 0x7F, n6)
@ go through meter_key, which records the function they chose in FSAVE (design r2 2.3).
	.global	key_task_dispatch
	.thumb_func
	.type	key_task_dispatch, %function
key_task_dispatch:
	cmp	r0, #POWEROFF_CODE		@ a timer's power-off request (storage.s)
	it	eq				@ yes
	moveq	r0, #1				@ it runs as the power key does
	cmp	r0, #REMOTE_CODE
	bne	1f
	movs	r0, #V_KJOB
	b	run_posted_job
1:	cmp	r0, #RESTORE_CODE
	beq	meter_restore
	cmp	r0, #LINK_CODE
	beq.w	meterbox_job			@ meterbox.s: the meter link follows the page
	cmp	r0, #REARM_CODE
	beq.w	qual_rearm_job			@ trigger2.s: a rejected Single shot runs again
	cmp	r0, #TOOLJOB_CODE
	beq.w	tool_job			@ sweep.s: the scope change a tool asked for
	cmp	r0, #CLOSE_CODE
	beq.w	tool_nomem_close		@ tools.s: a tool page that got no memory
	cmp	r0, #RETRY_CODE
	beq.w	tool_retry_job			@ tools.s: a pending restore before a tool opens
	cmp	r0, #KEYIN_CODE			@ a key handed over by the usb task (post_key)?
	bne	3f				@ no: a key from the queue
	ldr	r1, =V2				@ the mailbox's block
	cpsid	i				@ the usb task may be giving the key up
	ldrb	r0, [r1, #V2_UKEY]		@ a published key, or a UK_ state
	subs	r2, r0, #1			@ 0 .. UK_KEYS - 1 for a published key
	cmp	r2, #UK_KEYS			@ published?
	bhs	4f				@ no
	ldr	r2, =TICKS			@ the kernel's tick count
	ldr	r2, [r2]			@ now
	ldr	r3, =KEY_DEADLINE		@ the word with the end of the time to take it
	ldr	r12, [r3]			@ that end
	subs	r12, r2, r12			@ now - end (the sign holds across a wrap)
	bpl	5f				@ the time has passed: refused
	add	r2, r2, #500			@ the handler's 500 ticks run from this admission
	str	r2, [r3]			@ their end, written before the usb task can see UK_RUN
	movs	r2, #UK_RUN			@ taken: its handler runs
	strb	r2, [r1, #V2_UKEY]		@ tells the usb task
	b	4f				@ admitted
5:	movs	r0, #UK_DROP			@ refused, and r0 no longer names a key: nothing runs below
	strb	r0, [r1, #V2_UKEY]		@ the waiting usb task answers busy and frees the mailbox
4:	cmp	r0, #UK_CANCEL			@ the code of a key that was given up?
	itt	eq				@ yes
	moveq	r2, #0				@ free
	strbeq	r2, [r1, #V2_UKEY]		@ a later key can be published
	cpsie	i				@ interrupts on again
	subs	r2, r0, #1			@ published, as read above?
	cmp	r2, #UK_KEYS			@ compare
	it	hs				@ no
	bxhs	lr				@ then nothing runs
3:	push	{r4, lr}			@ every key: run it, then look at a pending restore
	bl	key_handle			@ the key's own handlers
	ldr	r1, =V2				@ the mailbox's block
	ldrb	r0, [r1, #V2_UKEY]		@ did the handler of a handed-over key just return?
	cmp	r0, #UK_RUN			@ one key runs at a time, so this one was it
	itt	eq				@ yes
	moveq	r0, #0				@ free
	strbeq	r0, [r1, #V2_UKEY]		@ the usb task builds its answer now
	pop	{r4, lr}			@ back
	b.w	tool_pending_track		@ tools.s: records the change for a pending restore, no stack here

@ keyin_drop - key task: its gates drop a KEYIN_CODE (keys_26.s). A published key is marked UK_DROP (the
@ waiting usb task answers busy and frees the mailbox); a given-up one is freed here. Clobbers r0-r2.
	.global	keyin_drop
	.thumb_func
	.type	keyin_drop, %function
keyin_drop:
	ldr	r1, =V2				@ the mailbox's block
	cpsid	i				@ the usb task may be giving the key up
	ldrb	r0, [r1, #V2_UKEY]		@ a published key, or a UK_ state
	subs	r2, r0, #1			@ 0 .. UK_KEYS - 1 for a published key
	cmp	r2, #UK_KEYS			@ published?
	itt	lo				@ yes
	movlo	r2, #UK_DROP			@ refused
	strblo	r2, [r1, #V2_UKEY]		@ tells the usb task
	cmp	r0, #UK_CANCEL			@ given up already?
	itt	eq				@ yes
	moveq	r2, #0				@ free
	strbeq	r2, [r1, #V2_UKEY]		@ a later key can be published
	cpsie	i				@ interrupts on again
	bx	lr				@ back

@ key_handle - r0 = key code: records it and gives it to the hooks, then to the vendor handler.
	.thumb_func
	.type	key_handle, %function
key_handle:
	push	{r0, lr}
	bl	key_event_record
	ldr	r0, [sp]
	bl	qual_key			@ trigger2.s: a key ends a pending re-arm
	cbnz	r0, 5f
	ldr	r0, [sp]
	bl	tool_key			@ tools.s: keys while a tool page is open
	cbnz	r0, 5f
	ldr	r0, [sp]
	bl	tools_menu_key			@ tools.s: the Tools submenu of the scope menu
	cbnz	r0, 5f
	ldr	r0, [sp]
	bl	usercal_key			@ usercal.s: calibration mode, its settings, shortcuts
	cbnz	r0, 5f
	ldr	r0, [sp]
	bl	wave_key			@ wavefiles.s: delete keys of the waveform list
5:	cmp	r0, #0
	pop	{r0, lr}
	it	ne
	bxne	lr				@ consumed
	cmp	r0, #2				@ meter function keys 2, 4, 13, 14
	beq	3f
	cmp	r0, #4
	beq	3f
	cmp	r0, #13
	beq	3f
	cmp	r0, #14
	bne	2f
3:	ldr	r1, =UI_PAGE
	ldrb	r1, [r1]
	and	r1, r1, #0x7F
	cmp	r1, #1
	beq	meter_key			@ on the meter page
2:	ldr	r1, =d_08046548 - 4
	ldr	r1, [r1, r0, lsl #2]
	bx	r1

@ meter_key - r0 = key code 2, 4, 13 or 14, UI page 1 (key task, from key_task_dispatch). b :=
@ dmm_function_code; runs the vendor handler of the key; then, when the page is still 1 (& 0x7F):
@ a := dmm_function_code; a <= 12 and (a != b, or key 2 with a = 0) -> FSAVE := a + 1 (n5), then
@ RST := 0 (a pending restore would undo the user's choice; FSAVE first, n6). A handler muted by the
@ automatic detection leaves a = b and records nothing. Returns to the dispatcher's loop. Clobbers
@ r0-r3, r12 (as the vendor handlers do); keeps r4-r11. (design r2 2.3)
	.thumb_func
	.type	meter_key, %function
meter_key:
	push	{r4, r5, r6, lr}
	mov	r4, r0
	bl	dmm_function_code
	mov	r5, r0				@ b: function before the key
	ldr	r1, =d_08046548 - 4
	ldr	r1, [r1, r4, lsl #2]
	blx	r1				@ the vendor key handler
	ldr	r0, =UI_PAGE
	ldrb	r0, [r0]
	and	r0, r0, #0x7F
	cmp	r0, #1
	bne	9f
	bl	dmm_function_code		@ a: function after the key
	cmp	r0, #12
	bhi	9f
	cmp	r0, r5
	bne	5f
	cmp	r4, #2				@ unchanged: recorded only for key 2 (auto) at auto
	bne	9f
	cmp	r0, #0
	bne	9f
5:	ldr	r1, =V2
	adds	r0, #1
	strb	r0, [r1, #V2_FSAVE]
	movs	r0, #0
	strb	r0, [r1, #V2_RST]
9:	pop	{r4, r5, r6, pc}

@ meter_restore - key task, code RESTORE_CODE (posted by meter_track; runs on the key task's stack,
@ not the job stack, which display jobs share). RST != 2 -> returns. The meter not ready
@ (dmm_ready != 0: other page or automatic detection) -> RST := 1 (meter_track posts again when its
@ gates open). Else dmm_function_set(FSAVE - 1): status 0 -> RST := 0; any other -> TRIES + 1 and
@ RST := 0 at 3 tries (give up: the meter stays as it is, FSAVE is kept), else 1. FSAVE is never
@ written here, so a dropped or failed restore keeps the saved function (M4). Clobbers r0-r3, r12;
@ keeps r4-r11. (design r2 2.3)
@ On the tool page, or the scope page with the meter box, the page byte reads 1 for the call
@ (trend_page_borrow / _return).
	.thumb_func
	.type	meter_restore, %function
meter_restore:
	push	{r3, r4, r5, lr}
	movs	r5, #0
	ldr	r4, =V2
	ldrb	r0, [r4, #V2_RST]
	cmp	r0, #2
	bne	9f
	bl	trend_page_borrow
	mov	r5, r0
	bl	dmm_ready
	cbz	r0, 1f
	movs	r0, #1				@ not ready: post again later
	strb	r0, [r4, #V2_RST]
	b	9f
1:	ldrb	r0, [r4, #V2_FSAVE]
	subs	r0, #1				@ function 0..12
	cmp	r0, #12
	bhi	8f				@ none saved
	bl	dmm_function_set
	cbz	r0, 8f
	ldrb	r0, [r4, #V2_TRIES]		@ failed
	adds	r0, #1
	strb	r0, [r4, #V2_TRIES]
	cmp	r0, #3
	ite	hs
	movhs	r0, #0				@ give up
	movlo	r0, #1				@ try again
	strb	r0, [r4, #V2_RST]
	b	9f
8:	movs	r0, #0				@ restored (or nothing to restore)
	strb	r0, [r4, #V2_RST]
9:	mov	r0, r5
	bl	trend_page_return
	pop	{r3, r4, r5, pc}

@ display_task_dispatch - called by the display task's dispatcher with r0 = received code
@ (ui_keys_68.s). REMOTE_CODE runs the posted job; other codes go to the vendor table d_0804be74
@ (code n -> word n), as the dispatcher did itself. Codes from UC_CODE_DRAW on go to
@ usercal_display (usercal.s); in calibration mode code 0x1E (statistics panel) draws the
@ calibration panel in its place. CFG_CODE writes TOOLS.BIN. The meter drawing codes 0x1A..0x1E are
@ dropped while the page byte is borrowed, and off the meter page with the meter box on or on the tool page.
	.global	display_task_dispatch
	.thumb_func
	.type	display_task_dispatch, %function
display_task_dispatch:
	cmp	r0, #REMOTE_CODE
	bne	1f
	movs	r0, #V_DJOB
	b	run_posted_job
1:	cmp	r0, #TR_CODE_SYNC		@ tools.s: trend_display, then another tool's drawing
	beq.w	tool_display
	cmp	r0, #CFG_CODE			@ tools.s: write TOOLS.BIN
	beq.w	tools_cfg_save
	cmp	r0, #RESTMSG_CODE		@ tools.s: a setting a tool could not put back
	beq.w	tool_restore_msg
	sub	r1, r0, #0x1A			@ meter drawing codes 0x1A..0x1E
	cmp	r1, #4
	bhi	12f
	ldr	r1, =V4 + V5_PTR		@ the tools block
	ldr	r1, [r1]
	cbz	r1, 12f				@ none
	ldr	r2, =UI_PAGE			@ the page shown
	ldrb	r2, [r2]
	and	r2, r2, #0x7F
	ldrb	r3, [r1, #T_BORROW]		@ page byte borrowed by the key task
	cmp	r3, #0
	bne	11f				@ yes: not the meter page on screen
	cmp	r2, #1				@ the meter page draws them
	beq	12f
	ldrb	r3, [r1, #T_BOX]		@ meter box on
	cmp	r3, #0
	bne	11f
	cmp	r2, #8				@ tool page
	bne	12f
11:	bx	lr				@ dropped: nothing of the meter is drawn here
12:	cmp	r0, #WV_CODE_DELETE		@ wavefiles.s
	beq.w	wave_delete
	cmp	r0, #0x16			@ generator page opened: scan the wave files
	beq.w	wave_open
	cmp	r0, #UC_CODE_DRAW
	bhs	usercal_display
	cmp	r0, #0x1E
	bne	2f
	ldr	r1, =V4
	ldrb	r1, [r1, #V4_CAL]
	cmp	r1, #0
	bne	usercal_panel
2:	ldr	r1, =d_0804be74
	ldr	r1, [r1, r0, lsl #2]
	bx	r1

@ run_posted_job - r0 = offset of the job word in V. Takes the job (read and cleared with interrupts
@ off), runs it on the job stack with r0 = request payload, stores its status in V_JRES.
	.thumb_func
run_posted_job:
	push	{r4, lr}
	ldr	r4, =V
	cpsid	i
	ldr	r3, [r4, r0]
	movs	r1, #0
	str	r1, [r4, r0]
	cpsie	i
	cbz	r3, 9f
	mov	r1, sp
	ldr	r2, =JOB_STACK_TOP
	mov	sp, r2
	push	{r1, r2}			@ the task's stack pointer, kept on the job stack
	ldr	r0, =FRAME + 5
	blx	r3
	pop	{r1, r2}
	mov	sp, r1
	strb	r0, [r4, #V_JRES]
9:	pop	{r4, pc}

@ key_event_record - r0 = key code; appends it to the key event ring while DTR is set (dropped
@ when the ring is full). Key task only (single writer of V_EVKH). Interrupts off from the DTR test to the
@ new head (task context, entered with them on): session_end empties the ring before or after, never between.
	.thumb_func
key_event_record:
	ldr	r3, =V
	cpsid	i				@ no bus reset or DTR change during the record
	ldrb	r1, [r3, #V_DTR]
	cbz	r1, 9f
	ldrb	r1, [r3, #V_EVKH]
	adds	r2, r1, #1
	and	r2, r2, #7
	ldrb	r12, [r3, #V_EVKT]
	cmp	r2, r12
	beq	9f
	add	r12, r3, #V_EVK
	strb	r0, [r12, r1]
	strb	r2, [r3, #V_EVKH]
9:	cpsie	i				@ interrupts on again
	bx	lr

@ ============================================================================
@ usb task side
@ ============================================================================

@ run_job - r0 = job function, r1 = 0 key task / 1 display task. Posts the job and waits for its
@ status. Returns the status, or 4 when the task did not take the job within 500 ms (the job is
@ taken back; once taken it is always waited for).
	.thumb_func
run_job:
	push	{r3, r4, r5, r6, r7, lr}
	ldr	r4, =V
	mov	r5, r1
	movs	r2, #0xFF
	strb	r2, [r4, #V_JRES]
	cbnz	r1, 1f
	str	r0, [r4, #V_KJOB]
	ldr	r0, =KEY_QUEUE
	b	2f
1:	str	r0, [r4, #V_DJOB]
	ldr	r0, =DISPLAY_QUEUE
2:	ldr	r0, [r0]
	movs	r1, #REMOTE_CODE
	str	r1, [sp]
	mov	r1, sp
	movs	r2, #0
	bl	queue_send_timeout
	cmp	r0, #1
	bne	6f
	movw	r6, #500
3:	movs	r0, #1
	bl	fn_08041390
	bl	msc_service			@ the drive is served while the job runs
	ldrb	r0, [r4, #V_JRES]
	cmp	r0, #0xFF
	bne	9f
	subs	r6, #1
	bne	3b
6:	cpsid	i				@ not posted / not finished: take the job back unless the
						@ task has it already (a code left from an earlier attempt)
	cmp	r5, #0
	ite	eq
	moveq	r7, #V_KJOB
	movne	r7, #V_DJOB
	ldr	r0, [r4, r7]
	cbz	r0, 4f
	movs	r0, #0
	str	r0, [r4, r7]
	cpsie	i
	movs	r0, #4
	b	9f
4:	cpsie	i				@ taken: it runs to its end
5:	movs	r0, #1
	bl	fn_08041390
	bl	msc_service
	ldrb	r0, [r4, #V_JRES]
	cmp	r0, #0xFF
	beq	5b
9:	pop	{r3, r4, r5, r6, r7, pc}

@ job_then_state - r0 = job function, r1 = task. Runs the job; status 0 answers with the STATE
@ record, any other status answers that status alone.
	.global	job_then_state		@ also GEN_SET (usb_ctl.s)
	.thumb_func
job_then_state:
	push	{r4, lr}
	bl	run_job
	cbnz	r0, 1f
	ldr	r0, =ANSWER + 1
	bl	build_state
	add	r1, r0, #1
	movs	r0, #0
	bl	answer
	pop	{r4, pc}
1:	movs	r1, #1
	bl	answer
	pop	{r4, pc}

@ answer_status - r0 = status; answers it with no data.
	.thumb_func
answer_status:
	movs	r1, #1
	b	answer

@ ============================================================================
@ Multimeter (PROTOCOL.md 4.3); jobs run in the key task
@ ============================================================================

@ DMM_FUNCTION: function 0..12.
	.global	cmd_dmm_function
	.thumb_func
cmd_dmm_function:
	cmp	r6, #1
	bne	9f
	ldrb	r0, [r5]
	cmp	r0, #12
	bhi	9f
	ldr	r0, =job_dmm_function
	movs	r1, #0
	b	job_then_state
9:	movs	r0, #2
	b	answer_status

@ DMM_HOLD / DMM_RELATIVE: on 0 / 1.
	.global	cmd_dmm_hold
	.thumb_func
cmd_dmm_hold:
	ldr	r0, =job_dmm_hold
	b	1f
	.global	cmd_dmm_relative
	.thumb_func
cmd_dmm_relative:
	ldr	r0, =job_dmm_relative
1:	cmp	r6, #1
	bne	9f
	ldrb	r1, [r5]
	cmp	r1, #1
	bhi	9f
	movs	r1, #0
	b	job_then_state
9:	movs	r0, #2
	b	answer_status

@ dmm_ready - 0 when the meter page is open and no automatic detection runs, else the status (3 other
@ page, 4 detection: the key handlers do nothing then).
	.thumb_func
dmm_ready:
	ldr	r0, =UI_PAGE
	ldrb	r0, [r0]
	cmp	r0, #1
	bne	1f
	ldr	r0, =DMM_DETECT
	ldrb	r0, [r0]
	lsrs	r0, r0, #4
	cmp	r0, #0xB
	beq	2f
	movs	r0, #0
	bx	lr
1:	movs	r0, #3
	bx	lr
2:	movs	r0, #4
	bx	lr

@ byte_is_set - r0 = address; returns 1 when the byte is non-zero, else 0.
	.thumb_func
byte_is_set:
	ldrb	r0, [r0]
	cmp	r0, #0
	it	ne
	movne	r0, #1
	bx	lr

@ job_dmm_function - r0 = payload {function}. dmm_function_set(function); on status 0 the function
@ counts as the user's choice (owner decision 3): FSAVE := function + 1, then RST := 0 (n6).
@ Returns the status. (design r2 2.3)
	.global	job_dmm_function		@ also the shortcut action of usercal.s
	.thumb_func
	.type	job_dmm_function, %function
job_dmm_function:
	push	{r4, lr}
	ldrb	r4, [r0]
	mov	r0, r4
	bl	dmm_function_set
	cbnz	r0, 9f
	ldr	r1, =V2
	adds	r2, r4, #1
	strb	r2, [r1, #V2_FSAVE]
	strb	r0, [r1, #V2_RST]		@ r0 = 0
9:	pop	{r4, pc}

@ dmm_function_set - r0 = function 0..12 (PROTOCOL.md). Steps the meter index with keys 14 / 13 the
@ short way round (at most 8 steps), then sets the sub-function or temperature unit with key 4;
@ verifies the result with dmm_function_code. Function 0 (auto) is key 2. Returns 0 when the meter
@ shows the function, 4 when not, or dmm_ready's 3 / 4 (other page / detection: no key pressed).
@ It is the former body of job_dmm_function, shared with meter_restore (design r2 2.3). Clobbers
@ r0-r3, r12; keeps r4-r11.
	.global	dmm_function_set			@ also meterbox.s
	.thumb_func
	.type	dmm_function_set, %function
dmm_function_set:
	push	{r4, r5, r6, lr}
	mov	r4, r0				@ r4 = requested function
	bl	dmm_ready
	cmp	r0, #0
	bne	9f
	cbnz	r4, 1f
	ldr	r0, =DMM_INDEX			@ auto
	ldrb	r0, [r0]
	cmp	r0, #0
	beq	7f
	bl	fn_0800cb50
	b	7f
1:	adr	r0, dmm_index_of
	ldrb	r5, [r0, r4]			@ r5 = target index
	movs	r6, #8
2:	ldr	r0, =DMM_INDEX
	ldrb	r0, [r0]
	cmp	r0, r5
	beq	3f
	subs	r6, #1
	bmi	7f
	sub	r1, r5, r0
	and	r1, r1, #7
	cmp	r1, #4
	bhi	21f
	bl	fn_0800b7cc			@ key 14: index + 1
	b	2b
21:	bl	fn_0800b1f8			@ key 13: index - 1
	b	2b
3:	adr	r0, dmm_sub_of
	ldrb	r1, [r0, r4]			@ r1 = sub-function wanted, 0 = none
	cbz	r1, 4f
	ldr	r0, =DMM_SUB
	ldrb	r0, [r0]
	cmp	r0, r1
	beq	7f
	bl	fn_0800d120			@ key 4: the other sub-function
	b	7f
4:	cmp	r4, #7				@ temperature: 7 C (unit byte 0), 8 F (non-zero)
	blo	7f
	cmp	r4, #8
	bhi	7f
	ldr	r0, =DMM_TUNIT
	bl	byte_is_set
	sub	r1, r4, #7
	cmp	r0, r1
	beq	7f
	bl	fn_0800d120			@ key 4: the other unit
7:	bl	dmm_function_code
	cmp	r0, r4
	ite	eq
	moveq	r0, #0
	movne	r0, #4
9:	pop	{r4, r5, r6, pc}

dmm_index_of:					@ meter index per PROTOCOL.md function 0..12
	.byte	0, 1, 1, 2, 2, 3, 4, 5, 5, 6, 6, 7, 7
dmm_sub_of:					@ sub-function per function (1 DC / diode, 2 AC / continuity)
	.byte	0, 1, 2, 2, 1, 0, 0, 0, 0, 1, 2, 1, 2
	.p2align 1
	.ltorg					@ literals of the code above (the section is longer than the
						@ 4 KB reach of ldr from its start to the pool at its end)

@ job_dmm_hold / job_dmm_relative - r0 = payload {on}. Presses key 15 / 7 when the flag differs;
@ status 3 when the key handler did not change it (relative is refused by the meter for auto, diode /
@ continuity and temperature, and while it has no reading).
	.global	job_dmm_hold				@ also meterbox.s
	.thumb_func
job_dmm_hold:
	push	{r4, r5, r6, lr}
	ldr	r5, =DMM_HOLD_B
	ldr	r6, =fn_0800bd60
	b	1f
	.thumb_func
job_dmm_relative:
	push	{r4, r5, r6, lr}
	ldr	r5, =DMM_REL_B
	ldr	r6, =fn_0800d548
1:	ldrb	r4, [r0]
	bl	dmm_ready
	cbnz	r0, 9f
	mov	r0, r5
	bl	byte_is_set
	cmp	r0, r4
	beq	8f
	blx	r6
	mov	r0, r5
	bl	byte_is_set
	cmp	r0, r4
	beq	8f
	movs	r0, #3
	b	9f
8:	movs	r0, #0
9:	pop	{r4, r5, r6, pc}

@ ============================================================================
@ Oscilloscope (PROTOCOL.md 4.4); jobs run in the key task
@ ============================================================================

@ scope_ready - 0 when the scope page is open, else 3.
	.thumb_func
scope_ready:
	ldr	r0, =UI_PAGE
	ldrb	r0, [r0]
	and	r0, r0, #0x7F			@ without the low battery bit
	cmp	r0, #2
	ite	eq
	moveq	r0, #0
	movne	r0, #3
	bx	lr

@ read_var - r0 = address, r1 = kind (0 u8, 1 s8, 2 s16); returns the value sign-extended.
	.thumb_func
read_var:
	cmp	r1, #1
	beq	1f
	bhi	2f
	ldrb	r0, [r0]
	bx	lr
1:	ldrsb	r0, [r0]
	bx	lr
2:	ldrsh	r0, [r0]
	bx	lr

@ step_to - r0 = variable address, r1 = target, r2 = kind (read_var), r3 = 0 keys 11 / 12, 1 keys
@ 13 / 14. Presses the + 1 key (11 / 13) or the - 1 key (12 / 14) until the variable equals the
@ target. Returns 0, or 4 when a press left the variable unchanged (the handler refused) or after
@ 256 presses (the largest range, -100..100, needs 200).
	.thumb_func
step_to:
	push	{r4, r5, r6, r7, r8, r9, r10, lr}
	mov	r4, r0
	mov	r5, r1
	mov	r6, r2
	mov	r7, r3
	mov	r10, #256
1:	subs	r10, r10, #1
	bmi	7f
	mov	r0, r4
	mov	r1, r6
	bl	read_var
	cmp	r0, r5
	beq	8f
	mov	r8, r0
	bgt	3f
	cbnz	r7, 2f
	bl	fn_0800a148			@ key 11: + 1
	b	5f
2:	bl	fn_0800b1f8			@ key 13: timebase + 1
	b	5f
3:	cbnz	r7, 4f
	bl	fn_0800a900			@ key 12: - 1
	b	5f
4:	bl	fn_0800b7cc			@ key 14: timebase - 1
5:	mov	r0, r4
	mov	r1, r6
	bl	read_var
	cmp	r0, r8
	bne	1b
7:	movs	r0, #4
	pop	{r4, r5, r6, r7, r8, r9, r10, pc}
8:	movs	r0, #0
	pop	{r4, r5, r6, r7, r8, r9, r10, pc}

@ select_value - r0 = selection 0..2, r1 = channel 0 / 1 or 0xFF (any). Presses key 5 until the
@ selection is reached (at most 4 presses) and key 4 when the other channel is selected. Returns 0;
@ 3 when the channel is not enabled alone and cannot be selected; 4 when the keys did not get there.
	.thumb_func
select_value:
	push	{r4, r5, r6, lr}
	mov	r4, r0
	mov	r5, r1
	movs	r6, #5
1:	ldr	r0, =SC_SEL
	ldrb	r0, [r0]
	and	r0, r0, #0xF
	cmp	r0, r4
	beq	2f
	subs	r6, #1
	beq	7f
	bl	fn_0800d2f8			@ key 5: next selection
	b	1b
2:	cmp	r5, #0xFF
	beq	8f
	ldr	r0, =SC_SEL
	ldrb	r0, [r0]
	lsrs	r0, r0, #7
	cmp	r0, r5
	beq	8f
	ldr	r0, =SC_ENABLE
	ldrb	r0, [r0]
	cmp	r0, #3
	bne	6f
	bl	fn_0800d120			@ key 4: other channel
	ldr	r0, =SC_SEL
	ldrb	r0, [r0]
	lsrs	r0, r0, #7
	cmp	r0, r5
	beq	8f
7:	movs	r0, #4
	pop	{r4, r5, r6, pc}
6:	movs	r0, #3
	pop	{r4, r5, r6, pc}
8:	movs	r0, #0
	pop	{r4, r5, r6, pc}

@ menu_apply - r0 = menu item (3 CH1, 4 CH2, 5 trigger), r1 = value index. Applies that menu entry
@ through the menu's handler (key 15 on page 9, sub-mode 1): page 9, sub-mode 1, item and value are
@ set, fn_0800bd60 runs, then the page byte (bit 7, the low-battery flag, as it is now) and the three
@ menu bytes are put back. The menu's own redraws do nothing once the page is no longer 9.
	.thumb_func
menu_apply:
	push	{r4, r5, r6, lr}
	mov	r5, r0				@ the item, kept over page_borrow
	mov	r6, r1				@ the value
	movs	r0, #9				@ the menu page
	bl	page_borrow			@ trend.s: r0 = the page byte as it was
	ldr	r4, =UI_PAGE
	ldr	r1, [r4]			@ page, sub-mode, item, value (0x20001060..63)
	bfi	r1, r0, #0, #8			@ with the page byte as it was
	movs	r2, #1
	strb	r2, [r4, #1]
	strb	r5, [r4, #2]
	strb	r6, [r4, #3]
	mov	r5, r1				@ r5 = the four bytes as they were
	bl	fn_0800bd60
	mrs	r2, primask			@ the timer stays out
	cpsid	i				@ held off
	ldrb	r0, [r4, #0]			@ the page byte now
	and	r0, r0, #0x80			@ a warning set during the handler
	orr	r0, r0, r5			@ with the saved byte, its warning kept
	bfi	r5, r0, #0, #8			@ into the low byte of the saved word
	str	r5, [r4]			@ page and menu bytes back
	msr	primask, r2			@ interrupts as before
	pop	{r4, r5, r6, pc}

@ SCOPE_TIMEBASE: index 0..28.
	.global	cmd_scope_timebase
	.thumb_func
cmd_scope_timebase:
	cmp	r6, #1
	bne	9f
	ldrb	r0, [r5]
	cmp	r0, #28
	bhi	9f
	ldr	r0, =job_usb_timebase
	movs	r1, #0
	b	job_then_state
9:	movs	r0, #2
	b	answer_status

	.global	job_scope_timebase			@ also tool_restore_hw (tools.s)
	.thumb_func
job_scope_timebase:
	ldr	r1, =scope_timebase_now		@ the job
	b	scope_borrowed			@ under a plain scope page

@ scope_borrowed - r0 = payload, r1 = scope job: the key handlers act on page byte 2 only, so under the low
@ battery warning (byte 0x82) the job runs with the page borrowed as plain 2 and the warning comes back
@ after it. Returns the job's status. Keeps r4..r11.
	.thumb_func
	.type	scope_borrowed, %function
scope_borrowed:
	push	{r4, r5, r6, lr}
	mov	r4, r0				@ payload
	mov	r5, r1				@ the job
	movs	r6, #0				@ r6 = the borrowed byte, 0 none
	ldr	r0, =UI_PAGE			@ the page byte
	ldrb	r0, [r0]			@ read it
	cmp	r0, #0x82			@ the scope page with the warning?
	bne	1f				@ no
	movs	r0, #2				@ plain scope page
	bl	page_borrow			@ trend.s
	mov	r6, r0				@ as it was
1:	mov	r0, r4				@ payload
	blx	r5				@ the job
	cbz	r6, 9f				@ nothing borrowed
	mov	r4, r0				@ its status
	mov	r0, r6				@ the byte as it was
	bl	page_return			@ trend.s: back
	mov	r0, r4				@ status
9:	pop	{r4, r5, r6, pc}

@ job_usb_* - the posted form of the scope jobs (USB commands): after a success the fields asked for are
@ recorded for a pending tool restore (tools.s). r0 = payload.
	.macro	USBJOB name, job, record
	.thumb_func
	.type	\name, %function
\name:
	push	{r4, lr}
	mov	r4, r0				@ payload
	bl	\job				@ the job
	cbnz	r0, 9f				@ refused: nothing recorded
	mov	r0, r4				@ payload
	bl	\record				@ tools.s
	movs	r0, #0				@ done
9:	pop	{r4, pc}
	.endm

	USBJOB	job_usb_run, job_scope_run, tool_rec_run
	USBJOB	job_usb_timebase, job_scope_timebase, tool_rec_timebase
	USBJOB	job_usb_trigger, job_scope_trigger, tool_rec_trigger

@ job_usb_channel - r0 = payload: as the jobs above. The channel's fields and what the keys change with
@ them (trigger level and source, selection byte, key repeat mask) are taken first; a command that fails
@ after writing has them put back (channel_undo_now), which reads all of it back; what did not return is
@ tried again under a fresh page borrow, three passes in all, so the host's refused command leaves the
@ scope as it was and a pending tool restore records nothing of it. When it still differs the status is 8
@ and what stands is not taken as the user's choice (tool_pending_rebase). Output: r0 = the status.
	.equ	UNDO_LEVEL,	8		@ halfword in the record: trigger level (after the payload form)
	.equ	UNDO_SOURCE,	10		@ trigger source
	.equ	UNDO_SEL,	11		@ selection byte
	.equ	UNDO_REPEAT,	12		@ halfword: key repeat mask
	.equ	UNDO_BYTES,	16		@ size of the record, 8-byte multiple
	.equ	UNDO_PASSES,	3		@ passes of the undo
	.global	job_usb_channel
	.thumb_func
	.type	job_usb_channel, %function
job_usb_channel:
	push	{r4, r5, r6, lr}		@ four words
	sub	sp, #UNDO_BYTES			@ [sp] = the record before, sp 8-byte aligned
	mov	r4, r0				@ r4 = the command's payload
	bl	tool_pending_track		@ tools.s: changes up to here are the user's
	ldrb	r0, [r4, #0]			@ channel
	mov	r1, sp				@ where to
	bl	channel_take			@ the fields before
	ldr	r0, =SC_TLEVEL			@ trigger level
	ldrh	r0, [r0]			@ as it is
	strh	r0, [sp, #UNDO_LEVEL]		@ kept
	ldr	r0, =SC_TSOURCE			@ trigger source
	ldrb	r0, [r0]			@ as it is
	strb	r0, [sp, #UNDO_SOURCE]		@ kept
	ldr	r0, =SC_SEL			@ selection byte
	ldrb	r0, [r0]			@ as it is
	strb	r0, [sp, #UNDO_SEL]		@ kept
	ldr	r0, =KEY_REPEAT			@ key repeat mask
	ldrh	r0, [r0]			@ as it is
	strh	r0, [sp, #UNDO_REPEAT]		@ kept
	mov	r0, r4				@ payload
	bl	job_scope_channel		@ the job
	mov	r5, r0				@ r5 = its status
	cmp	r0, #0				@ failed?
	bne	1f				@ yes: put back
	mov	r0, r4				@ payload
	bl	tool_rec_channel		@ tools.s: the user's choice
	b	3f				@ done
1:	movs	r6, #UNDO_PASSES		@ passes left
2:	mov	r0, sp				@ the record before
	ldr	r1, =channel_undo_now		@ put back what was written, read back
	bl	scope_borrowed			@ under a plain scope page
	cmp	r0, #0				@ all as before?
	beq	3f				@ yes: the job's status stands
	subs	r6, #1				@ one pass less
	bne	2b				@ again
	movs	r5, #8				@ status: failed and not all put back
	bl	tool_pending_rebase		@ tools.s: the half state is not the user's
3:	mov	r0, r5				@ the status
	add	sp, #UNDO_BYTES			@ drop the record
	pop	{r4, r5, r6, pc}		@ done

@ channel_take - r0 = channel 0 / 1, r1 = 8 bytes: the channel's settings in SCOPE_CHANNEL's payload form.
@ Leaf; changes r2.
	.thumb_func
	.type	channel_take, %function
channel_take:
	strb	r0, [r1, #0]			@ channel
	ldr	r2, =SC_ENABLE			@ enable bits
	ldrb	r2, [r2]			@ read them
	lsrs	r2, r0				@ this channel's
	and	r2, r2, #1			@ on or off
	strb	r2, [r1, #1]			@ enabled
	ldr	r2, =SC_VDIV			@ V/div steps
	ldrb	r2, [r2, r0]			@ this channel's
	strb	r2, [r1, #2]			@ step
	ldr	r2, =SC_OFFSET			@ offsets
	ldrb	r2, [r2, r0]			@ this channel's
	strb	r2, [r1, #3]			@ offset
	ldr	r2, =SC_COUPLING		@ couplings
	ldrb	r2, [r2, r0]			@ this channel's
	cmp	r2, #0				@ AC = 0
	it	ne				@ else
	movne	r2, #1				@ DC = 1
	strb	r2, [r1, #4]			@ coupling
	ldr	r2, =SC_PROBE			@ probes
	ldrb	r2, [r2, r0]			@ this channel's
	strb	r2, [r1, #5]			@ probe
	ldr	r2, =SC_FFT			@ FFT bytes
	ldrb	r2, [r2, r0]			@ this channel's
	cmp	r2, #0				@ off = 0
	it	ne				@ else
	movne	r2, #1				@ on = 1
	strb	r2, [r1, #6]			@ FFT
	bx	lr				@ done

@ channel_menus (inline: a called routine's frame would exceed the key task's stack bound) - r4 = payload,
@ r5 = channel, r6 = menu item: probe, coupling and FFT (menu entries 1..3, each a toggle, which the
@ vendor handler takes on a channel that is on or off) applied where they differ from the payload;
@ r8 = 1 when one was. Changes r0..r3, r12.
	.macro	channel_menus
	ldr	r0, =SC_PROBE			@ probes
	ldrb	r0, [r0, r5]			@ this channel's
	ldrb	r1, [r4, #5]			@ wanted
	cmp	r0, r1				@ same?
	beq	.Lcm_coupling\@			@ yes
	mov	r0, r6				@ item
	movs	r1, #1				@ entry
	bl	menu_apply			@ probe
	mov	r8, #1				@ applied
.Lcm_coupling\@:
	ldr	r0, =SC_COUPLING		@ couplings
	ldrb	r0, [r0, r5]			@ this channel's
	cmp	r0, #0				@ AC = 0
	it	ne				@ else
	movne	r0, #1				@ DC = 1
	ldrb	r1, [r4, #4]			@ wanted
	cmp	r0, r1				@ same?
	beq	.Lcm_fft\@			@ yes
	mov	r0, r6				@ item
	movs	r1, #2				@ entry
	bl	menu_apply			@ coupling
	mov	r8, #1				@ applied
.Lcm_fft\@:
	ldr	r0, =SC_FFT			@ FFT bytes
	ldrb	r0, [r0, r5]			@ this channel's
	cmp	r0, #0				@ off = 0
	it	ne				@ else
	movne	r0, #1				@ on = 1
	ldrb	r1, [r4, #6]			@ wanted
	cmp	r0, r1				@ same?
	beq	.Lcm_done\@			@ yes
	mov	r0, r6				@ item
	movs	r1, #3				@ entry
	bl	menu_apply			@ FFT
	mov	r8, #1				@ applied
.Lcm_done\@:
	.endm

@ channel_undo_now - r0 = the record of job_usb_channel (scope page): probe, coupling, FFT, then V/div and
@ offset with the channel on (switched on for it when they differ), then the enable bit, the trigger
@ source, the trigger level (after every step that moves it), the selection byte and the key repeat mask go
@ back where they differ. Each is tried whether or not one before it failed, then all of it is read back.
@ Output: r0 = 0 all as in the record, 1 something is not. Keeps r4..r11.
	.thumb_func
	.type	channel_undo_now, %function
channel_undo_now:
	push	{r4, r5, r6, r7, r8, lr}	@ six words
	sub	sp, #8				@ the channel's fields for the read back
	mov	r4, r0				@ r4 = record
	movs	r8, #0				@ r8 = 1 once something was changed
	bl	scope_ready			@ the scope page?
	cmp	r0, #0				@ yes
	bne.w	8f				@ no: no key acts, only the read back
	ldrb	r5, [r4, #0]			@ r5 = channel
	add	r6, r5, #3			@ r6 = menu item 3 / 4
	movs	r7, #1				@ one bit
	lsl	r7, r7, r5			@ r7 = enable bit
	channel_menus				@ probe, coupling, FFT
	ldr	r0, =SC_VDIV			@ V/div steps
	ldrb	r0, [r0, r5]			@ this channel's
	ldrb	r1, [r4, #2]			@ as before
	cmp	r0, r1				@ same?
	bne	11f				@ no: to be set
	ldr	r0, =SC_OFFSET			@ offsets
	ldrb	r0, [r0, r5]			@ this channel's
	ldrb	r1, [r4, #3]			@ as before
	cmp	r0, r1				@ same?
	beq	20f				@ both as before
11:	ldr	r0, =SC_ENABLE			@ enable bits
	ldrb	r0, [r0]			@ read them
	tst	r0, r7				@ on?
	bne	12f				@ yes
	mov	r0, r6				@ the channel's menu item
	movs	r1, #0				@ its entry 0: on, for the keys to act
	bl	menu_apply			@ switch on
	mov	r8, #1				@ changed
12:	ldr	r0, =SC_ENABLE			@ enable bits
	ldrb	r0, [r0]			@ read them
	tst	r0, r7				@ on now?
	beq	20f				@ refused: read back finds it
	mov	r8, #1				@ changed
	movs	r0, #0				@ selection 0: V/div
	mov	r1, r5				@ this channel
	bl	select_value			@ select it
	cbnz	r0, 1f				@ not reached
	ldr	r0, =SC_VDIV			@ V/div steps
	add	r0, r0, r5			@ this channel's
	ldrb	r1, [r4, #2]			@ as before
	movs	r2, #0				@ u8
	movs	r3, #0				@ keys 11 / 12
	bl	step_to				@ back
1:	movs	r0, #1				@ selection 1: offset
	mov	r1, r5				@ this channel
	bl	select_value			@ select it
	cbnz	r0, 20f				@ not reached
	ldr	r0, =SC_OFFSET			@ offsets
	add	r0, r0, r5			@ this channel's
	ldrsb	r1, [r4, #3]			@ as before
	movs	r2, #1				@ s8
	movs	r3, #0				@ keys 11 / 12
	bl	step_to				@ back
20:	ldr	r0, =SC_ENABLE			@ enable bits
	ldrb	r0, [r0]			@ read them
	tst	r0, r7				@ this channel's
	ite	ne				@ as 0 / 1
	movne	r0, #1				@ on
	moveq	r0, #0				@ off
	ldrb	r1, [r4, #1]			@ as before
	cmp	r0, r1				@ same?
	beq	3f				@ yes
	mov	r0, r6				@ the channel's menu item
	movs	r1, #0				@ its entry 0: on / off
	bl	menu_apply			@ toggle back
	mov	r8, #1				@ redraw
3:	ldr	r0, =SC_TSOURCE			@ trigger source (the enable handler moves it)
	ldrb	r0, [r0]			@ as it is
	ldrb	r1, [r4, #UNDO_SOURCE]		@ as before
	cmp	r0, r1				@ same?
	beq	4f				@ yes
	movs	r0, #5				@ the trigger menu item
	movs	r1, #2				@ its entry 2: source
	bl	menu_apply			@ toggle back
	mov	r8, #1				@ redraw
4:	ldr	r0, =SC_TLEVEL			@ trigger level: the offset and V/div keys move it
	ldrh	r1, [r4, #UNDO_LEVEL]		@ as before
	ldrh	r2, [r0]			@ as it is
	cmp	r1, r2				@ same?
	beq	5f				@ yes
	strh	r1, [r0]			@ back, as keys 11 / 12 store it
	mov	r8, #1				@ redraw
5:	ldr	r0, =SC_SEL			@ selection byte
	ldrb	r1, [r4, #UNDO_SEL]		@ as before
	ldrb	r2, [r0]			@ as it is
	cmp	r1, r2				@ same?
	beq	6f				@ yes
	strb	r1, [r0]			@ back
	mov	r8, #1				@ redraw
6:	ldr	r0, =KEY_REPEAT			@ key repeat mask (key 5 writes it with the selection)
	ldrh	r1, [r4, #UNDO_REPEAT]		@ as before
	strh	r1, [r0]			@ back
	cmp	r8, #0				@ anything changed?
	beq	8f				@ no
	ldr	r0, =SC_TMODE			@ trigger mode
	ldrb	r0, [r0]			@ as it is
	cmp	r0, #2				@ Single: the level keys send command 8 here (ui_keys_64.s)
	bne	7f				@ other modes: they send none
	ldr	r0, =SC_RUNNING			@ run flag
	ldrb	r0, [r0]			@ running?
	cmp	r0, #0				@ stopped: the keys send none
	beq	7f				@ none
	movs	r0, #8				@ command 8: the FPGA task reads the level and sends it
	strb	r0, [sp]			@ the queue item (this area is filled again below)
	ldr	r0, =FPGA_QUEUE			@ the FPGA task's queue
	ldr	r0, [r0]			@ handle
	mov	r1, sp				@ the item
	mov	r2, #0xFFFFFFFF			@ wait for room, as the keys do
	bl	queue_send_timeout		@ the level of the record reaches the FPGA
7:	bl	scope_redraw			@ the scope page again
8:	ldrb	r0, [r4, #0]			@ channel
	mov	r1, sp				@ where to
	bl	channel_take			@ its fields as they are now
	ldr	r0, [sp, #0]			@ channel, enabled, V/div, offset
	ldr	r1, [r4, #0]			@ before
	cmp	r0, r1				@ same?
	bne	9f				@ no
	ldr	r0, [sp, #4]			@ coupling, probe, FFT
	ldr	r1, [r4, #4]			@ before (its top byte is no field)
	eors	r0, r0, r1			@ the bits that differ
	lsls	r0, r0, #8			@ of the three fields
	bne	9f				@ not the same
	ldr	r0, =SC_TLEVEL			@ trigger level
	ldrh	r0, [r0]			@ now
	ldrh	r1, [r4, #UNDO_LEVEL]		@ before
	cmp	r0, r1				@ same?
	bne	9f				@ no
	ldr	r0, =SC_TSOURCE			@ trigger source
	ldrb	r0, [r0]			@ now
	ldrb	r1, [r4, #UNDO_SOURCE]		@ before
	cmp	r0, r1				@ same?
	bne	9f				@ no
	ldr	r0, =SC_SEL			@ selection byte
	ldrb	r0, [r0]			@ now
	ldrb	r1, [r4, #UNDO_SEL]		@ before
	cmp	r0, r1				@ same?
	bne	9f				@ no
	ldr	r0, =KEY_REPEAT			@ key repeat mask
	ldrh	r0, [r0]			@ now
	ldrh	r1, [r4, #UNDO_REPEAT]		@ before
	cmp	r0, r1				@ same?
	bne	9f				@ no
	movs	r0, #0				@ all as before
	b	10f				@ done
9:	movs	r0, #1				@ something is not
10:	add	sp, #8				@ drop the fields
	pop	{r4, r5, r6, r7, r8, pc}	@ done

	.thumb_func
	.type	scope_timebase_now, %function
scope_timebase_now:
	push	{r4, lr}
	ldrb	r4, [r0]
	bl	scope_ready
	cbnz	r0, 9f
	movs	r0, #0
	movs	r1, #0xFF
	bl	select_value
	cbnz	r0, 9f
	ldr	r0, =SC_TIMEBASE
	mov	r1, r4
	movs	r2, #0
	movs	r3, #1
	bl	step_to
9:	pop	{r4, pc}

@ SCOPE_CHANNEL: channel 0 / 1, enabled 0 / 1, V/div step 0..9, offset s8 -100..100, coupling 0 AC /
@ 1 DC, probe 0 x1 / 1 x10, FFT 0 / 1.
	.global	cmd_scope_channel
	.thumb_func
cmd_scope_channel:
	cmp	r6, #7
	bne	9f
	ldrb	r0, [r5, #0]
	cmp	r0, #1
	bhi	9f
	ldrb	r0, [r5, #1]
	cmp	r0, #1
	bhi	9f
	ldrb	r0, [r5, #2]
	cmp	r0, #9
	bhi	9f
	ldrsb	r0, [r5, #3]
	cmn	r0, #100
	blt	9f
	cmp	r0, #100
	bgt	9f
	ldrb	r0, [r5, #4]
	ldrb	r1, [r5, #5]
	orrs	r0, r0, r1
	ldrb	r1, [r5, #6]
	orrs	r0, r0, r1
	cmp	r0, #1
	bhi	9f
	ldr	r0, =job_usb_channel
	movs	r1, #0
	b	job_then_state
9:	movs	r0, #2
	b	answer_status

@ job_scope_channel - r0 = payload. A channel that is off and stays off cannot have its V/div or offset
@ changed: a payload that differs there is status 3 before anything is pressed. Else enables the channel
@ first (menu entry 0), sets probe, coupling and FFT (the channel_menus macro; on or off), the V/div step
@ (selection 0) and the offset (selection 1) with keys 11 / 12 while the channel is on, and disables the
@ channel last. A menu change ends with send_state_message_sequence, the scope page's full redraw (as when
@ the menu is closed). Status 4: a value read back differs.
	.global	job_scope_channel			@ also tool_restore_hw (tools.s)
	.thumb_func
job_scope_channel:
	ldr	r1, =scope_channel_now		@ the job
	b	scope_borrowed			@ under a plain scope page

	.thumb_func
	.type	scope_channel_now, %function
scope_channel_now:
	push	{r4, r5, r6, r7, r8, lr}
	mov	r4, r0				@ r4 = payload
	movs	r8, #0				@ r8 = 1 once a menu entry was applied
	bl	scope_ready
	cmp	r0, #0
	bne	9f
	ldrb	r5, [r4, #0]			@ r5 = channel
	add	r6, r5, #3			@ r6 = menu item 3 / 4
	movs	r7, #1
	lsl	r7, r7, r5			@ r7 = enable bit
	ldrb	r0, [r4, #1]			@ enabled wanted?
	cmp	r0, #0				@ off
	bne	11f				@ on: V/div and offset can be set
	ldr	r0, =SC_ENABLE			@ enable bits
	ldrb	r0, [r0]			@ read them
	tst	r0, r7				@ on now?
	bne	11f				@ yes: set before it is disabled
	ldr	r0, =SC_VDIV			@ off and staying off: V/div
	ldrb	r0, [r0, r5]			@ as it is
	ldrb	r1, [r4, #2]			@ wanted
	cmp	r0, r1				@ same?
	bne	7f				@ no: refused, nothing changed
	ldr	r0, =SC_OFFSET			@ offset
	ldrsb	r0, [r0, r5]			@ as it is
	ldrsb	r1, [r4, #3]			@ wanted
	cmp	r0, r1				@ same?
	bne	7f				@ no: refused, nothing changed
11:	ldrb	r0, [r4, #1]			@ enabled wanted?
	cbz	r0, 1f				@ off
	ldr	r0, =SC_ENABLE
	ldrb	r0, [r0]
	tst	r0, r7
	bne	1f
	mov	r0, r6
	movs	r1, #0
	bl	menu_apply			@ enable
	movs	r8, #1
1:	channel_menus				@ probe, coupling, FFT
	cmp	r8, #0
	beq	41f
	bl	scope_redraw
41:	ldr	r0, =SC_ENABLE			@ read back what the menu was to set
	ldrb	r0, [r0]
	ldrb	r1, [r4, #1]			@ enabled wanted?
	cbz	r1, 42f				@ off: looked at after the disable
	tst	r0, r7				@ on now?
	beq	5f				@ refused
42:	ldr	r0, =SC_PROBE
	ldrb	r0, [r0, r5]			@ probe now
	ldrb	r1, [r4, #5]			@ wanted
	cmp	r0, r1				@ same?
	bne	5f				@ refused
	ldr	r0, =SC_COUPLING
	ldrb	r0, [r0, r5]			@ coupling now
	cmp	r0, #0				@ AC = 0
	it	ne				@ else
	movne	r0, #1				@ DC = 1
	ldrb	r1, [r4, #4]			@ wanted
	cmp	r0, r1				@ same?
	bne	5f				@ refused
	ldr	r0, =SC_FFT
	ldrb	r0, [r0, r5]			@ FFT now
	cmp	r0, #0				@ off = 0
	it	ne				@ else
	movne	r0, #1				@ on = 1
	ldrb	r1, [r4, #6]			@ wanted
	cmp	r0, r1				@ same?
	bne	5f				@ refused
	ldr	r0, =SC_ENABLE
	ldrb	r0, [r0]
	tst	r0, r7
	beq	8f				@ off and staying off: V/div and offset were checked above
	movs	r0, #0				@ V/div step at selection 0
	mov	r1, r5
	bl	select_value
	cmp	r0, #0				@ failed?
	bne	9f				@ its status
	ldr	r0, =SC_VDIV
	add	r0, r0, r5
	ldrb	r1, [r4, #2]
	movs	r2, #0
	movs	r3, #0
	bl	step_to
	cmp	r0, #0				@ failed?
	bne	9f				@ its status
	movs	r0, #1				@ offset at selection 1
	mov	r1, r5
	bl	select_value
	cmp	r0, #0				@ failed?
	bne	9f				@ its status
	ldr	r0, =SC_OFFSET
	add	r0, r0, r5
	ldrsb	r1, [r4, #3]
	movs	r2, #1
	movs	r3, #0
	bl	step_to
	cbnz	r0, 9f
	ldrb	r0, [r4, #1]			@ disable last
	cbnz	r0, 8f
	mov	r0, r6
	movs	r1, #0
	bl	menu_apply
	bl	scope_redraw
	b	10f				@ read back: off now?
7:	movs	r0, #3				@ V/div or offset of a channel that stays off
	b	9f
8:	movs	r0, #0
9:	pop	{r4, r5, r6, r7, r8, pc}
10:	ldr	r0, =SC_ENABLE			@ after the disable
	ldrb	r0, [r0]
	tst	r0, r7				@ still on?
	bne	5f				@ the menu handler did not do it
	movs	r0, #0				@ done
	b	9b
5:	movs	r0, #4				@ the menu handler did not do what was asked
	b	9b

@ scope_redraw - the scope page's full redraw: send_state_message_sequence for the current page.
	.thumb_func
scope_redraw:
	b	send_state_message_sequence

@ SCOPE_TRIGGER: source 0 CH1 / 1 CH2, edge 0 / 1, level s16 -100..100, mode 0 normal / 1 auto /
@ 2 single.
	.global	cmd_scope_trigger
	.thumb_func
cmd_scope_trigger:
	cmp	r6, #5
	bne	9f
	ldrb	r0, [r5, #0]
	ldrb	r1, [r5, #1]
	orrs	r0, r0, r1
	cmp	r0, #1
	bhi	9f
	ldrsh	r0, [r5, #2]
	cmn	r0, #100
	blt	9f
	cmp	r0, #100
	bgt	9f
	ldrb	r0, [r5, #4]
	cmp	r0, #2
	bhi	9f
	ldr	r0, =job_usb_trigger
	movs	r1, #0
	b	job_then_state
9:	movs	r0, #2
	b	answer_status

@ job_scope_trigger - r0 = payload. Source (menu entry 2; only while both channels are on, as in the
@ menu: status 3 otherwise), edge (entry 1, toggles 0 / 1), mode (entry 0, cycles 0 -> 1 -> 2), then
@ the level (selection 2, keys 11 / 12).
	.global	job_scope_trigger			@ also ua_job (uartsend.s)
	.thumb_func
job_scope_trigger:
	ldr	r1, =scope_trigger_now		@ the job
	b	scope_borrowed			@ under a plain scope page

	.thumb_func
	.type	scope_trigger_now, %function
scope_trigger_now:
	push	{r4, r5, r6, lr}
	mov	r4, r0
	movs	r6, #0				@ r6 = 1 once a menu entry was applied
	bl	scope_ready
	cmp	r0, #0
	bne	9f
	ldr	r0, =SC_TSOURCE
	ldrb	r0, [r0]
	ldrb	r1, [r4, #0]
	cmp	r0, r1
	beq	1f
	ldr	r0, =SC_ENABLE
	ldrb	r0, [r0]
	cmp	r0, #3
	bne	7f
	movs	r0, #5
	movs	r1, #2
	bl	menu_apply			@ source
	movs	r6, #1
	ldr	r0, =SC_TSOURCE			@ read back
	ldrb	r0, [r0]
	ldrb	r1, [r4, #0]			@ wanted
	cmp	r0, r1				@ changed?
	bne	6f				@ refused
1:	movs	r5, #3				@ edge: at most 2 toggles
2:	ldr	r0, =SC_TEDGE
	ldrb	r0, [r0]
	ldrb	r1, [r4, #1]
	cmp	r0, r1
	beq	3f
	subs	r5, #1
	beq	6f
	movs	r0, #5
	movs	r1, #1
	bl	menu_apply
	movs	r6, #1
	b	2b
3:	movs	r5, #4				@ mode: at most 3 steps
4:	ldr	r0, =SC_TMODE
	ldrb	r0, [r0]
	ldrb	r1, [r4, #4]
	cmp	r0, r1
	beq	5f
	subs	r5, #1
	beq	6f
	movs	r0, #5
	movs	r1, #0
	bl	menu_apply
	movs	r6, #1
	b	4b
5:	cbz	r6, 51f
	bl	scope_redraw
51:	movs	r0, #2				@ level at selection 2
	movs	r1, #0xFF
	bl	select_value
	cbnz	r0, 9f
	ldr	r0, =SC_TLEVEL
	ldrsh	r1, [r4, #2]
	movs	r2, #2
	movs	r3, #0
	bl	step_to
	b	9f
6:	movs	r0, #4
	b	9f
7:	movs	r0, #3
9:	pop	{r4, r5, r6, pc}

@ SCOPE_TABLES: the timebase texts (29, index order) and the V/div texts (13, index probe * 3 +
@ step), each zero-terminated, after the two counts. From the firmware's own text tables
@ (d_0804c988 timebase, 29 words; d_0804c954 V/div, 13 words).
	.global	cmd_scope_tables
	.thumb_func
cmd_scope_tables:
	push	{r4, r5, r6, r7, r8, lr}
	ldr	r4, =ANSWER + 1
	movs	r0, #29
	strb	r0, [r4], #1
	movs	r0, #13
	strb	r0, [r4], #1
	ldr	r5, =d_0804c988
	movs	r6, #29
	bl	copy_texts
	ldr	r5, =d_0804c954
	movs	r6, #13
	bl	copy_texts
	ldr	r1, =ANSWER
	sub	r1, r4, r1
	movs	r0, #0
	bl	answer
	pop	{r4, r5, r6, r7, r8, pc}

@ copy_texts - r5 = word table, r6 = count, r4 = output (advanced): copies each text with its zero.
	.thumb_func
copy_texts:
1:	ldr	r0, [r5], #4
2:	ldrb	r1, [r0], #1
	strb	r1, [r4], #1
	cmp	r1, #0
	bne	2b
	subs	r6, #1
	bne	1b
	bx	lr

@ SCOPE_RUN: 0 stop, 1 run (key 15 when it differs). Single shots are trigger mode 2 + run.
	.global	cmd_scope_run
	.thumb_func
cmd_scope_run:
	cmp	r6, #1
	bne	9f
	ldrb	r0, [r5]
	cmp	r0, #1
	bhi	9f
	ldr	r0, =job_usb_run
	movs	r1, #0
	b	job_then_state
9:	movs	r0, #2
	b	answer_status

	.thumb_func
job_scope_run:
	ldr	r1, =scope_run_now		@ the job
	b	scope_borrowed			@ under a plain scope page

	.thumb_func
	.type	scope_run_now, %function
scope_run_now:
	push	{r4, lr}
	ldrb	r4, [r0]
	bl	scope_ready
	cbnz	r0, 9f
	bl	qual_disarm			@ trigger2.s: the host's run / stop ends a pending re-arm
	ldr	r0, =SC_RUNNING
	bl	byte_is_set
	cmp	r0, r4
	beq	8f
	bl	fn_0800bd60			@ key 15: run / stop
	ldr	r0, =SC_RUNNING			@ read back
	bl	byte_is_set
	cmp	r0, r4				@ as asked?
	beq	8f				@ yes
	movs	r0, #4				@ the handler did not do it
	b	9f
8:	movs	r0, #0
9:	pop	{r4, pc}

@ SCOPE_AUTOSET (key 2) / SCOPE_AUTOCORRECT (key 16): started; the scope runs them by itself (STATE
@ shows the page; other scope commands answer status 4 until they are done).
	.global	cmd_scope_autoset
	.thumb_func
cmd_scope_autoset:
	ldr	r0, =job_scope_autoset
	b	1f
	.global	cmd_scope_autocorrect
	.thumb_func
cmd_scope_autocorrect:
	ldr	r0, =job_scope_autocorrect
1:	cbnz	r6, 9f
	movs	r1, #0
	b	job_then_state
9:	movs	r0, #2
	b	answer_status

	.thumb_func
job_scope_autoset:
	push	{r4, r5, r6, lr}
	ldr	r4, =fn_0800cb50		@ key 2's handler
	ldr	r5, =0x20000127			@ its running flag
	b	1f
	.thumb_func
job_scope_autocorrect:
	push	{r4, r5, r6, lr}
	ldr	r4, =fn_0800df58		@ key 16's handler
	ldr	r5, =0x20000128			@ its running flag
1:	bl	scope_ready
	cbnz	r0, 9f
	ldr	r0, =UI_PAGE			@ the page byte
	ldrb	r0, [r0]
	cmp	r0, #2				@ under the low battery warning the acquisition does not run:
	bne	7f				@ a started one would hold the keys, so nothing starts
	blx	r4
	ldrb	r0, [r5]			@ started?
	cmp	r0, #0
	ite	ne
	movne	r0, #0				@ yes
	moveq	r0, #3				@ refused
	b	9f
7:	movs	r0, #3				@ refused
9:	pop	{r4, r5, r6, pc}

@ SCOPE_WAVE: channel 0 / 1. Answer: channel, timebase, V/div step, probe, coupling, offset (s8),
@ enabled, running, start (u16), count (u16), the 301 display samples (128 = centre). Copied with the
@ scheduler suspended, so the samples are one consistent set.
	.global	cmd_scope_wave
	.thumb_func
cmd_scope_wave:
	push	{r4, r5, r6, lr}
	cmp	r6, #1
	bne	9f
	ldrb	r5, [r5]
	cmp	r5, #1
	bhi	9f
	ldr	r4, =ANSWER
	bl	sched_suspend
	strb	r5, [r4, #1]
	ldr	r0, =SC_TIMEBASE
	ldrb	r0, [r0]
	strb	r0, [r4, #2]
	ldr	r0, =SC_VDIV
	ldrb	r0, [r0, r5]
	strb	r0, [r4, #3]
	ldr	r0, =SC_PROBE
	ldrb	r0, [r0, r5]
	strb	r0, [r4, #4]
	ldr	r0, =SC_COUPLING
	ldrb	r0, [r0, r5]
	strb	r0, [r4, #5]
	ldr	r0, =SC_OFFSET
	ldrb	r0, [r0, r5]
	strb	r0, [r4, #6]
	ldr	r0, =SC_ENABLE
	ldrb	r0, [r0]
	lsrs	r0, r0, r5
	and	r0, r0, #1
	strb	r0, [r4, #7]
	ldr	r0, =SC_RUNNING
	bl	byte_is_set
	strb	r0, [r4, #8]
	ldr	r0, =SC_START
	ldrh	r1, [r0, #0]
	strh	r1, [r4, #9]
	ldrh	r1, [r0, #2]
	strh	r1, [r4, #11]
	ldr	r0, =SC_SAMPLES
	movw	r1, #0x12D
	mla	r0, r1, r5, r0
	add	r2, r4, #13
	movw	r3, #0x12D
1:	ldrb	r1, [r0], #1
	strb	r1, [r2], #1
	subs	r3, #1
	bne	1b
	bl	sched_resume
	movs	r0, #0
	movw	r1, #13 + 0x12D
	bl	answer
	pop	{r4, r5, r6, pc}
9:	movs	r0, #2
	bl	answer_status
	pop	{r4, r5, r6, pc}

@ ============================================================================
@ Settings (PROTOCOL.md 4.8)
@ ============================================================================

@ SETTINGS_GET: backlight, sound, auto shutdown, startup option, grid brightness.
	.global	cmd_settings_get
	.thumb_func
cmd_settings_get:
	push	{r4, lr}
	bl	settings_answer
	pop	{r4, pc}

@ settings_answer - answers status 0 and the five settings: backlight, sound, auto shutdown, startup
@ option 0..4, grid brightness 1..10 (GRIDLVL, 0 -> 5 and above 10 -> 10 as the grid draws it;
@ design r2 2.5). 6 bytes.
	.thumb_func
settings_answer:
	ldr	r2, =ANSWER
	ldr	r0, =SET_BACKLIGHT
	ldrb	r1, [r0, #0]
	strb	r1, [r2, #1]
	ldrb	r1, [r0, #1]			@ 0x2000105A sound
	strb	r1, [r2, #2]
	ldrb	r1, [r0, #4]			@ 0x2000105D auto shutdown
	strb	r1, [r2, #3]
	ldrb	r1, [r0, #3]			@ 0x2000105C startup option
	strb	r1, [r2, #4]
	ldr	r0, =V2
	ldrb	r1, [r0, #V2_GRIDLVL]		@ grid brightness
	cmp	r1, #0
	it	eq
	moveq	r1, #5
	cmp	r1, #10
	it	hi
	movhi	r1, #10
	strb	r1, [r2, #5]
	movs	r0, #0
	movs	r1, #6
	b	answer

@ SETTINGS_SET: the same four values (backlight 25..100, sound 0..10, auto shutdown 0..3, startup
@ option 0..4, 4 = Last used), optionally a fifth, grid brightness 1..10 (payload 4 or 5 bytes;
@ design r2 2.5), in effect at once (backlight register written as the backlight keys do, the grid
@ from the next frame on), not saved (SETTINGS_SAVE or a power-off saves them).
	.global	cmd_settings_set
	.thumb_func
cmd_settings_set:
	push	{r4, lr}
	cmp	r6, #4
	beq	1f
	cmp	r6, #5
	bne	9f
	ldrb	r0, [r5, #4]			@ grid brightness 1..10
	subs	r0, #1
	cmp	r0, #9
	bhi	9f
1:	ldrb	r0, [r5, #0]
	cmp	r0, #25
	blo	9f
	cmp	r0, #100
	bhi	9f
	ldrb	r0, [r5, #1]
	cmp	r0, #10
	bhi	9f
	ldrb	r0, [r5, #2]
	cmp	r0, #3
	bhi	9f
	ldrb	r0, [r5, #3]
	cmp	r0, #4				@ startup 0..4 (V1.2.0 menu 0..3 plus Last used)
	bhi	9f
	ldr	r4, =SET_BACKLIGHT
	ldrb	r0, [r5, #0]
	strb	r0, [r4, #0]
	ldr	r1, =BACKLIGHT_PWM
	str	r0, [r1]
	ldrb	r0, [r5, #1]
	strb	r0, [r4, #1]
	ldrb	r0, [r5, #2]
	strb	r0, [r4, #4]
	ldrb	r0, [r5, #3]
	strb	r0, [r4, #3]
	cmp	r6, #5
	bne	2f
	ldrb	r0, [r5, #4]
	ldr	r1, =V2
	strb	r0, [r1, #V2_GRIDLVL]
2:	bl	settings_answer
	pop	{r4, pc}
9:	movs	r0, #2
	bl	answer_status
	pop	{r4, pc}

@ SETTINGS_SAVE: answers, takes the meter off the bus and calls save_settings_to_flash(0x55), the
@ vendor's settings write (it never returns); its end, settings_saved, restarts the meter instead of
@ switching it off because V_SAVERST is set.  Status 4 while an adjustment runs (adjust_busy, storage.s):
@ the calibration tables are part old and part new, so nothing is saved and the meter keeps running. The
@ save is admitted in the key task (job_save_reserve) before status 0 is sent, so no adjustment starts
@ between the answer and the write; status 4 also when the key task does not take that job.
	.global	cmd_settings_save
	.thumb_func
cmd_settings_save:
	cbnz	r6, 9f
	push	{r4, lr}
	bl	adjust_busy			@ autoset / auto-correction / zero measurement running?
	cmp	r0, #0				@ none?
	bne.w	8f				@ one runs: refused (the key task would drop the job)
	ldr	r0, =job_save_reserve		@ admit the save in the key task
	movs	r1, #0				@ key task
	bl	run_job				@ its status
	cmp	r0, #0				@ admitted?
	bne.w	7f				@ no: that status
	movs	r0, #0
	bl	answer_status
	bl	drain_and_disconnect
	ldr	r0, =V
	movs	r1, #1
	strb	r1, [r0, #V_SAVERST]
	movs	r0, #0x55
	bl	save_settings_to_flash
1:	b	1b				@ not reached
8:	movs	r0, #4				@ busy: try again when the adjustment is done
7:	pop	{r4, lr}			@ back as entered
	b	answer_status
9:	movs	r0, #2
	b	answer_status
	.ltorg					@ literals of the code above (4 KB ldr reach)

@ job_save_reserve - key task job of SETTINGS_SAVE: status 4 while an adjustment runs, else V2_SAVING is
@ set and no start handler starts one any more (adj_begin, storage.s); the save ends in a restart.
	.thumb_func
	.type	job_save_reserve, %function
job_save_reserve:
	push	{r4, lr}
	bl	adjust_busy			@ one running now?
	cmp	r0, #0				@ none?
	bne	1f				@ one: refused
	ldr	r1, =V2				@ the reservation's block
	movs	r2, #1				@ admitted
	strb	r2, [r1, #V2_SAVING]		@ until the restart
	pop	{r4, pc}			@ r0 = 0
1:	movs	r0, #4				@ busy
	pop	{r4, pc}

@ drive_enter - usb task, DRIVE on, after the closes: the key task looks for an adjustment and shows
@ page 7 in one step. Returns r0 = 0 (page 7 is set) or 4. Changes r0..r3, r12 and the flags.
	.global	drive_enter			@ usb_ctl.s
	.thumb_func
	.type	drive_enter, %function
drive_enter:
	ldr	r0, =job_drive_enter		@ the step
	movs	r1, #0				@ key task
	b	run_job				@ its status

@ job_drive_enter - key task job: status 4 while an adjustment runs (its acquisition stops on page 7 and
@ would never finish), else page 7; from then on no start handler acts (they need the scope page).
	.thumb_func
	.type	job_drive_enter, %function
job_drive_enter:
	push	{r4, lr}
	bl	adjust_busy			@ one running now?
	cmp	r0, #0				@ none?
	bne	1f				@ one: refused
	ldr	r1, =UI_PAGE			@ the page byte
	movs	r2, #7				@ the drive page
	strb	r2, [r1]			@ shown
	pop	{r4, pc}			@ r0 = 0
1:	movs	r0, #4				@ busy
	pop	{r4, pc}
	.ltorg					@ their literals

@ drive_close_trend - usb task, DRIVE on: while a tool page is open, or the meter box is on, the key
@ task closes the tool and takes the link off (job_trend_close, trend.s). Returns r0 = 0 (done or
@ nothing to do), else run_job's status 4.
@ Changes r0..r3, r12 and the flags.
	.global	drive_close_trend
	.thumb_func
	.type	drive_close_trend, %function
drive_close_trend:
	ldr	r0, =V4
	ldrb	r1, [r0, #V4_TR_ON]
	cbnz	r1, 2f				@ a tool page is open
	ldr	r0, [r0, #V5_PTR]		@ the tools block
	cbz	r0, 1f				@ none: nothing to close
	ldrb	r0, [r0, #T_BOX]		@ meter box on?
	cbz	r0, 1f				@ no: nothing to close
2:	ldr	r0, =job_trend_close
	movs	r1, #0
	b	run_job
1:	movs	r0, #0				@ nothing to do
	bx	lr

@ drive_close_cal - usb task, DRIVE on: in calibration mode the key task ends it (job_cal_close,
@ usercal.s). Returns r0 = 0 (ended or not in the mode), else run_job's status 4.
@ Changes r0..r3, r12 and the flags.
	.global	drive_close_cal
	.thumb_func
	.type	drive_close_cal, %function
drive_close_cal:
	ldr	r0, =V4
	ldrb	r0, [r0, #V4_CAL]
	cmp	r0, #0
	beq	1f
	ldr	r0, =job_cal_close
	movs	r1, #0
	b	run_job
1:	bx	lr
	.ltorg

@ settings_saved - the end of save_settings_to_flash (settings_53.s, interrupts off, page written):
@ restart when the save came from SETTINGS_SAVE (PC9, the power hold, stays high, so the meter stays
@ on also on battery); else PC9 low (0x40011014 = bit 9, the vendor's power off) and power_off_wait as
@ for the power key.
	.global	settings_saved
	.thumb_func
	.type	settings_saved, %function
settings_saved:
	ldr	r0, =V
	ldrb	r1, [r0, #V_SAVERST]
	cbz	r1, 1f
	movs	r1, #0
	strb	r1, [r0, #V_SAVERST]
	ldr	r0, =0xE000ED0C			@ AIRCR: VECTKEY | SYSRESETREQ
	ldr	r1, =0x05FA0004
	dsb
	str	r1, [r0]
	dsb
2:	b	2b
1:	ldr	r0, =0x40011014			@ port C bit clear: PC9 low
	mov	r1, #0x200
	str	r1, [r0]
	b	power_off_wait

@ ============================================================================
@ Screen (PROTOCOL.md 4.9); the job runs in the display task
@ ============================================================================

@ SCREENSHOT: the display task (the only writer of the LCD) reads the screen back half a row at a
@ time and sends each as a stream frame (cmd 0x60: offset u32, 320 bytes RGB565); nothing is drawn
@ meanwhile, so the image is one consistent picture. Then the answer: total (u32, 153600), width
@ (u16 320), height (u16 240), format (u8 0 = RGB565).
	.global	cmd_screenshot
	.thumb_func
cmd_screenshot:
	push	{r4, lr}
	cbnz	r6, 9f
	ldr	r0, =job_screenshot
	movs	r1, #1
	bl	run_job
	cbnz	r0, 8f
	ldr	r2, =ANSWER
	movs	r0, #0
	movt	r0, #2				@ 0x00025800 = 153600 bytes
	movw	r1, #0x5800
	orr	r0, r0, r1
	str	r0, [r2, #1]
	movw	r0, #320
	strh	r0, [r2, #5]
	movs	r0, #240
	strh	r0, [r2, #7]
	movs	r0, #0
	strb	r0, [r2, #9]
	movs	r1, #10
	bl	answer
	pop	{r4, pc}
8:	bl	answer_status
	pop	{r4, pc}
9:	movs	r0, #2
	bl	answer_status
	pop	{r4, pc}

@ job_screenshot - display task. For y = 0..239, x = 0 / 160: rectangle (x, y, 160, 1) through
@ fn_080097e8 into ANSWER + 4 (free while the usb task waits), offset in front, stream frame.
	.thumb_func
job_screenshot:
	push	{r4, r5, r6, r7, r8, lr}
	ldr	r4, =LCD_RECT
	ldr	r5, =ANSWER
	movs	r6, #0				@ r6 = y
	movs	r7, #0				@ r7 = byte offset in the image
1:	movs	r8, #0				@ r8 = x
2:	strh	r8, [r4, #0]
	strh	r6, [r4, #2]
	movs	r0, #160
	strh	r0, [r4, #4]
	movs	r0, #1
	strh	r0, [r4, #6]
	add	r0, r5, #4
	str	r0, [r4, #8]
	bl	fn_080097e8
	str	r7, [r5, #0]
	bl	tx_room_or_timeout		@ the host stopped reading: give up (status 4)
	cbz	r0, 9f
	movs	r0, #3				@ stream frame, cmd 0x60
	movs	r1, #0x60
	mov	r2, r5
	movw	r3, #4 + 320
	bl	send_frame
	add	r7, r7, #320
	add	r8, r8, #160
	cmp	r8, #320
	blo	2b
	adds	r6, #1
	cmp	r6, #240
	blo	1b
	movs	r0, #0
	pop	{r4, r5, r6, r7, r8, pc}
9:	movs	r0, #4
	pop	{r4, r5, r6, r7, r8, pc}

@ tx_room_or_timeout - waits (1 tick at a time, at most 1000) until the tx ring has room for one
@ screenshot frame (332 bytes) or the host is no longer configured; r0 = 1 room, 0 timeout or the session of
@ the SCREENSHOT request has ended (no further strip is read).
	.thumb_func
tx_room_or_timeout:
	push	{r4, r5, r6, lr}
	ldr	r4, =V
	movw	r5, #1000
1:	ldr	r0, [r4, #V_SESS]		@ the session now
	ldr	r1, [r4, #V_RSESS]		@ the request's
	cmp	r0, r1				@ still it?
	bne	9f				@ ended: the job is obsolete
	ldrb	r0, [r4, #V_CONF]
	cbz	r0, 8f				@ not configured: send_frame drops the frame, no wait
	ldr	r0, [r4, #V_TXH]		@ free = tail - head - 1 (mod 1024)
	ldr	r1, [r4, #V_TXT]
	sub	r1, r1, r0
	subs	r1, #1
	bfc	r1, #10, #22
	cmp	r1, #332
	bhs	8f
	subs	r5, #1
	beq	9f
	movs	r0, #1
	bl	fn_08041390
	b	1b
8:	movs	r0, #1
	pop	{r4, r5, r6, pc}
9:	movs	r0, #0
	pop	{r4, r5, r6, pc}

@ ============================================================================
@ Files (PROTOCOL.md 4.10); usb task, multi-call sequences under the storage lock (src/storage.s)
@ ============================================================================

@ path_arg - r0 = text, r1 = its length (from the payload). Zero-terminates it in place (the frame
@ buffer has room after the payload: the CRC is already checked). Returns r0 = the path, or 0 when
@ it is empty or the drive is not "2:" (drive 3: holds the firmware's system files; 0: and 1: are
@ not mounted). Used by FILE_DELETE and FILE_WRITE.
@ path_arg_read - the same, but drive "3:" is allowed too (FILE_LIST, FILE_READ: reading the system
@ files changes nothing).
@ Both change r0..r3 only.
	.thumb_func
path_arg:
	movs	r2, #'2'			@ r2 = highest drive digit allowed
	b	1f
	.thumb_func
path_arg_read:
	movs	r2, #'3'
1:	cbz	r1, 9f
	movs	r3, #0
	strb	r3, [r0, r1]
	ldrb	r3, [r0, #0]
	cmp	r3, #'2'
	blo	9f
	cmp	r3, r2
	bhi	9f
	ldrb	r3, [r0, #1]
	cmp	r3, #':'
	bne	9f
	bx	lr
9:	movs	r0, #0
	bx	lr

@ path_arg_write - FILE_WRITE's and FILE_DELETE's path check: r0 = text, r1 = its length. Returns
@ r0 = the path when path_arg accepts it (drive 2:) or when it is exactly "3:/System file/", a picture
@ number 1..PIC_MAX in decimal without leading zero, and ".jpg" (the user-interface pictures, NNN.jpg;
@ one name per number, so at most PIC_MAX files; nothing else on drive 3: can be written or deleted:
@ the directory, the volume and 9999.bin, whose presence selects drive 2: for the USB drive in
@ filesystem_startup_setup, stay as they are); else 0. Changes r0..r3, r12.
	.equ	PIC_MAX,	199		@ highest picture number (V1.2.0's set: 1..167; 168..199 the menu icon
						@ frames, src/menu_anim.s)
	.thumb_func
path_arg_write:
	cbnz	r1, 1f				@ an empty path is refused before anything is read (path_arg
	movs	r0, #0				@ returns 0 then without zero-terminating, and the scan below
	bx	lr				@ would read stale frame bytes)
1:	push	{r4, r5, r6, lr}
	mov	r4, r0				@ r4 = scan pointer
	mov	r5, r0				@ r5 = the text
	bl	path_arg			@ zero-terminates the text
	cbnz	r0, 8f
	ldr	r1, =sysjpg_prefix		@ r1 = "3:/System file/", compared up to its zero
1:	ldrb	r2, [r1], #1
	cbz	r2, 2f
	ldrb	r3, [r4], #1
	cmp	r2, r3
	bne	9f
	b	1b
2:	ldrb	r3, [r4]
	cmp	r3, #'0'			@ no leading zero (this also refuses 0)
	beq	9f
	movs	r6, #0				@ r6 = value
	mov	r12, #0				@ r12 = digits
3:	ldrb	r3, [r4]
	sub	r2, r3, #'0'
	cmp	r2, #9
	bhi	4f
	add	r6, r6, r6, lsl #2		@ value * 10 + digit
	add	r6, r2, r6, lsl #1
	adds	r4, #1
	add	r12, r12, #1
	b	3b
4:	cmp	r12, #1
	blo	9f
	cmp	r12, #3
	bhi	9f
	cmp	r6, #PIC_MAX
	bhi	9f
	ldr	r1, =sysjpg_suffix		@ ".jpg" and the terminating zero
5:	ldrb	r2, [r1], #1
	ldrb	r3, [r4], #1
	cmp	r2, r3
	bne	9f
	cmp	r2, #0
	bne	5b
	mov	r0, r5				@ r0 = the path
8:	pop	{r4, r5, r6, pc}
9:	movs	r0, #0
	pop	{r4, r5, r6, pc}

sysjpg_prefix:	.asciz	"3:/System file/"
sysjpg_suffix:	.asciz	".jpg"
	.p2align 1

@ files_ready - 0 when file access is allowed, else 3 (drive shared with the host).
	.thumb_func
files_ready:
	ldr	r0, =V
	ldrb	r0, [r0, #V_SHARED]
	cmp	r0, #0
	it	ne
	movne	r0, #3
	bx	lr

@ FILE_LIST: first entry index (u16), directory path. Answer: next index (u16, 0xFFFF = no more
@ entries), then entries {size u32, attribute u8, name length u8, name} until the frame is full.
	.global	cmd_file_list
	.thumb_func
cmd_file_list:
	push	{r4, r5, r6, r7, r8, r9, r10, r11, lr}
	sub	sp, #4
	bl	files_ready
	cmp	r0, #0
	bne	90f
	cmp	r6, #3
	blo	92f
	ldrh	r9, [r5, #0]			@ r9 = entries to skip
	add	r0, r5, #2
	sub	r1, r6, #2
	bl	path_arg_read
	cmp	r0, #0
	beq	92f
	mov	r10, r0				@ r10 = path
	movs	r0, #0x30			@ directory object
	bl	alloc_units_of_32_bytes
	mov	r7, r0
	cmp	r0, #0
	beq	95f
	movw	r0, #0x118			@ entry record
	bl	alloc_units_of_32_bytes
	mov	r8, r0
	cmp	r0, #0
	beq	94f
	ldr	r4, =ANSWER + 3			@ r4 = output, entries
	movs	r11, #0				@ r11 = index of the entry being read
	bl	storage_lock
	mov	r0, r7
	mov	r1, r10
	bl	dir_open
	cmp	r0, #0
	bne	93f
1:	mov	r0, r7				@ next entry
	mov	r1, r8
	bl	dir_read_entry
	cmp	r0, #0
	bne	6f
	ldrb	r0, [r8, #0x16]
	cbz	r0, 5f				@ end of directory
	cmp	r11, r9
	blo	4f				@ still skipping
	add	r0, r8, #0x16			@ name length
	movs	r1, #0
2:	ldrb	r2, [r0, r1]
	cbz	r2, 3f
	adds	r1, #1
	cmp	r1, #255
	blo	2b
3:	ldr	r2, =ANSWER + 512
	sub	r2, r2, r4
	add	r3, r1, #6
	cmp	r3, r2
	bhi	7f				@ does not fit: the next answer starts here
	ldr	r2, [r8, #0]
	str	r2, [r4, #0]
	ldrb	r2, [r8, #8]
	strb	r2, [r4, #4]
	strb	r1, [r4, #5]
	adds	r4, #6
	add	r0, r8, #0x16
21:	cbz	r1, 4f
	ldrb	r2, [r0], #1
	strb	r2, [r4], #1
	subs	r1, #1
	b	21b
4:	add	r11, r11, #1
	b	1b
5:	movw	r11, #0xFFFF			@ no more entries
7:	mov	r0, r7
	bl	object_release
	bl	storage_unlock
	ldr	r0, =ANSWER
	strh	r11, [r0, #1]
	mov	r0, r8
	bl	free_units_of_32_bytes
	mov	r0, r7
	bl	free_units_of_32_bytes
	ldr	r1, =ANSWER
	sub	r1, r4, r1
	movs	r0, #0
	bl	answer
	b	99f
6:	mov	r0, r7				@ read error
	bl	object_release
93:	bl	storage_unlock			@ open error
	mov	r0, r8
	bl	free_units_of_32_bytes
94:	mov	r0, r7
	bl	free_units_of_32_bytes
95:	movs	r0, #5
	bl	answer_status
	b	99f
92:	movs	r0, #2
90:	bl	answer_status
99:	add	sp, #4
	pop	{r4, r5, r6, r7, r8, r9, r10, r11, pc}

@ FILE_READ: offset (u32), path (at most 95 characters). Answer: total (u32, the file size), then up
@ to 500 bytes from the offset (none at or past the end). The file stays open (V_ROBJ, its path kept
@ behind the file object) while the host reads it in order: a request for the same path at the next
@ offset continues without opening and seeking again. It is closed at the end of the file, by any
@ other command (dispatch), when the drive is shared and before power-off / reset.
	.equ	RPATH,		0x102C		@ path copy behind the file object
	.global	cmd_file_read
	.thumb_func
cmd_file_read:
	push	{r4, r5, r6, r7, r8, lr}
	sub	sp, #8
	bl	files_ready
	cmp	r0, #0
	bne	90f
	cmp	r6, #5
	blo	92f
	ldr	r8, [r5, #0]			@ r8 = offset
	sub	r1, r6, #4
	cmp	r1, #PATH_BUF_SIZE
	bhs	92f
	add	r0, r5, #4
	bl	path_arg_read
	cmp	r0, #0
	beq	92f
	mov	r6, r0				@ r6 = path
	ldr	r4, =V				@ r4 = V
	ldr	r7, [r4, #V_ROBJ]		@ r7 = file object
	cbz	r7, 10f
	movw	r0, #RPATH			@ open already: same file at this offset?
	add	r0, r0, r7
	mov	r1, r6
	bl	str_equal
	cbz	r0, 5f
	ldr	r0, [r4, #V_RPOS]
	cmp	r0, r8
	bne	5f
	bl	storage_lock
	b	30f
5:	bl	read_close
10:	movw	r0, #RPATH + PATH_BUF_SIZE
	bl	alloc_units_of_32_bytes
	mov	r7, r0
	cmp	r0, #0
	beq	95f
	movw	r0, #RPATH			@ keep the path
	add	r0, r0, r7
	movs	r1, #0
11:	ldrb	r2, [r6, r1]
	strb	r2, [r0, r1]
	adds	r1, #1
	cmp	r2, #0
	bne	11b
	bl	storage_lock
	mov	r0, r7
	mov	r1, r6
	movs	r2, #1				@ read
	bl	file_open
	cmp	r0, #0
	bne	93f
	str	r7, [r4, #V_ROBJ]
	cmp	r8, #0
	beq	30f
	ldr	r5, [r7, #0x0C]
	cmp	r8, r5
	bhs	30f
	mov	r0, r7
	mov	r1, r8
	bl	file_seek
	cmp	r0, #0
	bne	94f
30:	ldr	r5, [r7, #0x0C]			@ r5 = size
	ldr	r0, =ANSWER
	str	r5, [r0, #1]
	movs	r0, #0
	str	r0, [sp]
	cmp	r8, r5
	bhs	40f
	sub	r2, r5, r8
	cmp	r2, #FILE_CHUNK
	it	hi
	movhi	r2, #FILE_CHUNK
	mov	r0, r7
	ldr	r1, =ANSWER + 5
	mov	r3, sp
	bl	file_read
	cmp	r0, #0
	bne	94f
40:	ldr	r0, [sp]
	add	r8, r8, r0
	str	r8, [r4, #V_RPOS]
	cmp	r8, r5
	blo	41f
	bl	read_close			@ end of the file
41:	bl	storage_unlock
	ldr	r1, [sp]
	adds	r1, #5
	movs	r0, #0
	bl	answer
	b	99f
94:	bl	read_close			@ seek / read error
	bl	storage_unlock
	b	95f
93:	bl	storage_unlock			@ open error
	mov	r0, r7
	bl	free_units_of_32_bytes
95:	movs	r0, #5
	bl	answer_status
	b	99f
92:	movs	r0, #2
90:	bl	answer_status
99:	add	sp, #8
	pop	{r4, r5, r6, r7, r8, pc}

@ read_close - closes and frees the FILE_READ file (nothing when none). Any task context.
	.global	read_close
	.thumb_func
read_close:
	push	{r4, lr}
	ldr	r4, =V
	ldr	r0, [r4, #V_ROBJ]
	cbz	r0, 1f
	bl	file_close
	ldr	r0, [r4, #V_ROBJ]
	bl	free_units_of_32_bytes
	movs	r0, #0
	str	r0, [r4, #V_ROBJ]
1:	pop	{r4, pc}

@ str_equal - r0, r1 = zero-terminated texts; r0 = 1 when equal, else 0.
	.thumb_func
str_equal:
1:	ldrb	r2, [r0], #1
	ldrb	r3, [r1], #1
	cmp	r2, r3
	bne	2f
	cmp	r2, #0
	bne	1b
	movs	r0, #1
	bx	lr
2:	movs	r0, #0
	bx	lr

@ FILE_WRITE: offset (u32), total (u32), path (zero-terminated), chunk. Offset 0 creates / truncates
@ the file and keeps it open (on drive 3: only the picture names of path_arg_write); each further chunk must continue at the bytes written so far; the file
@ is closed when the total is reached (or by a new offset 0, or by FILE_DELETE). The transfer's path is kept
@ behind the file object and its total in V_WTOT: a later chunk naming another path or total answers status 3
@ and writes nothing. A chunk longer than what remains of the total answers status 2; a first chunk so rejected
@ closes and opens nothing. The object is stored in V_WOBJ only once it is an open file, under the storage
@ lock (storage_quiesce closes what V_WOBJ names).
	.equ	FWOBJ_PATH,	0x102C		@ bytes of the file object; the transfer's path follows
	.global	cmd_file_write
	.thumb_func
cmd_file_write:
	push	{r4, r5, r6, r7, r8, lr}
	sub	sp, #8
	ldr	r4, =V
	bl	files_ready
	cmp	r0, #0
	bne	90f
	cmp	r6, #10
	blo	92f
	add	r7, r5, #8			@ r7 = path
	sub	r1, r6, #8			@ path length up to its zero
	movs	r2, #0
1:	cmp	r2, r1
	bhs	92f				@ no zero: bad request
	ldrb	r3, [r7, r2]
	cbz	r3, 2f
	adds	r2, #1
	b	1b
2:	add	r8, r7, r2
	add	r8, r8, #1			@ r8 = chunk
	sub	r6, r1, r2
	subs	r6, #1				@ r6 = chunk length
	ldr	r0, [r5, #0]
	cmp	r0, #0				@ a later chunk?
	bne	4f				@ yes: continuation
	mov	r0, r7				@ offset 0: open
	mov	r1, r2
	bl	path_arg_write			@ drive 2:, or 3:/System file/NNN.jpg
	cmp	r0, #0
	beq	96f
	ldr	r0, [r5, #4]			@ the announced total
	cmp	r6, r0				@ first chunk longer than it?
	bhi	92f				@ yes: nothing is closed or opened
	bl	write_close
	ldr	r0, [r5, #4]
	str	r0, [r4, #V_WTOT]
	movs	r0, #0
	str	r0, [r4, #V_WPOS]
	movw	r0, #FWOBJ_PATH			@ the file object,
	add	r0, r0, r8			@ and behind it the path
	subs	r0, r0, r7			@ with its zero (chunk - path bytes)
	bl	alloc_units_of_32_bytes
	cmp	r0, #0
	beq	95f
	str	r0, [sp, #4]			@ the object, private until it is a file
	movw	r1, #FWOBJ_PATH			@ offset of the kept path
	add	r1, r1, r0			@ its place
	movs	r2, #0				@ index
3:	ldrb	r3, [r7, r2]			@ keep the transfer's path for its later chunks
	strb	r3, [r1, r2]			@ behind the file object
	adds	r2, #1				@ next byte
	cmp	r3, #0				@ the zero copied?
	bne	3b				@ no
	bl	storage_lock
	ldr	r0, [sp, #4]			@ the private object
	mov	r1, r7
	movs	r2, #10				@ write, create / truncate
	bl	file_open
	mov	r7, r0				@ r7 = result of the open
	cbnz	r7, 8f				@ failed: nothing to publish
	ldr	r0, [sp, #4]			@ the open file
	str	r0, [r4, #V_WOBJ]		@ published before the lock is released
	bl	storage_unlock
	b	5f
8:	bl	storage_unlock			@ open error
	ldr	r0, [sp, #4]			@ the private object
	bl	free_units_of_32_bytes		@ given back
	b	95f
4:	ldr	r1, [r4, #V_WOBJ]		@ continuation
	cmp	r1, #0
	beq	91f
	ldr	r0, [r5, #4]			@ this chunk's total
	ldr	r1, [r4, #V_WTOT]		@ the open transfer's total
	cmp	r0, r1				@ the same transfer?
	bne	91f				@ no: nothing of it is open
	ldr	r1, [r4, #V_WOBJ]		@ the open file object
	movw	r0, #FWOBJ_PATH			@ offset of the kept path
	add	r1, r1, r0			@ the open transfer's path
	mov	r0, r7				@ this chunk's path
	bl	str_equal			@ the same file?
	cmp	r0, #0				@ different?
	beq	91f				@ yes: nothing is written
	ldr	r0, [r5, #0]			@ this chunk's offset
	ldr	r1, [r4, #V_WPOS]
	cmp	r0, r1
	bne	92f
5:	ldr	r0, [r4, #V_WTOT]
	ldr	r1, [r4, #V_WPOS]
	subs	r0, r0, r1			@ what remains of the total
	cmp	r6, r0				@ a longer chunk? (no sum that could wrap)
	bhi	92f
	cbz	r6, 6f
	bl	storage_lock
	ldr	r0, [r4, #V_WOBJ]
	mov	r1, r8
	mov	r2, r6
	mov	r3, sp
	bl	file_write
	mov	r7, r0
	bl	storage_unlock
	cmp	r7, #0
	bne	94f
	ldr	r0, [sp]
	cmp	r0, r6
	bne	94f
	ldr	r0, [r4, #V_WPOS]
	add	r0, r0, r6
	str	r0, [r4, #V_WPOS]
6:	ldr	r0, [r4, #V_WPOS]
	ldr	r1, [r4, #V_WTOT]
	cmp	r0, r1
	bne	7f
	bl	write_close			@ complete
7:	movs	r0, #0
	b	90f
94:	bl	write_close
95:	movs	r0, #5
	b	90f
96:	movs	r0, #6				@ path not allowed
	b	90f
91:	movs	r0, #3				@ no file open
	b	90f
92:	movs	r0, #2
90:	bl	answer_status
	add	sp, #8
	pop	{r4, r5, r6, r7, r8, pc}

@ write_close - closes and frees the FILE_WRITE file (nothing when none). write_free - frees only.
	.global	write_close
	.thumb_func
write_close:
	push	{r4, lr}
	ldr	r4, =V
	ldr	r0, [r4, #V_WOBJ]
	cbz	r0, 1f
	bl	storage_lock
	ldr	r0, [r4, #V_WOBJ]
	bl	file_close
	bl	storage_unlock
	bl	write_free
1:	pop	{r4, pc}

	.thumb_func
write_free:
	push	{r4, lr}
	ldr	r4, =V
	ldr	r0, [r4, #V_WOBJ]
	cbz	r0, 1f
	bl	free_units_of_32_bytes
	movs	r0, #0
	str	r0, [r4, #V_WOBJ]
1:	pop	{r4, pc}

@ FILE_DELETE: path (a file or an empty directory on drive 2:, or a picture 3:/System file/NNN.jpg
@ as path_arg_write allows; at most 95 characters). Runs as a
@ display-task job: path_delete takes its path from the buffer 0x20008360, which the vendor's
@ display-task code fills outside any file call, so only that task may use it. OK when afterwards
@ neither file_open nor dir_open finds the path; status 5 otherwise (e.g. a directory that is not
@ empty).
	.global	cmd_file_delete
	.thumb_func
cmd_file_delete:
	push	{r4, lr}
	bl	files_ready
	cmp	r0, #0
	bne	90f
	cmp	r6, #PATH_BUF_SIZE
	bhs	92f
	mov	r0, r5
	mov	r1, r6
	bl	path_arg_write			@ drive 2:, or 3:/System file/NNN.jpg; zero-terminates the path
	cmp	r0, #0
	beq	96f
	ldr	r0, =job_file_delete
	movs	r1, #1
	bl	run_job
	b	90f
96:	movs	r0, #6
	b	90f
92:	movs	r0, #2
90:	bl	answer_status
	pop	{r4, pc}

@ job_file_delete - display task, r0 = zero-terminated path. Closes an open FILE_WRITE file, copies
@ the path to 0x20008360 and deletes it under the storage lock, then checks it is gone.
	.thumb_func
job_file_delete:
	push	{r4, r5, r6, r7, r8, lr}
	mov	r4, r0				@ r4 = path
	bl	write_close
	movw	r0, #0x102C			@ object for the checks (also large enough for a directory)
	bl	alloc_units_of_32_bytes
	mov	r7, r0
	cmp	r0, #0
	beq	95f
	bl	storage_lock
	ldr	r0, =PATH_BUF
	movs	r1, #0
1:	ldrb	r2, [r4, r1]
	strb	r2, [r0, r1]
	adds	r1, #1
	cmp	r2, #0
	bne	1b
	bl	path_delete
	mov	r0, r7
	mov	r1, r4
	movs	r2, #1
	bl	file_open
	mov	r5, r0
	cmp	r0, #0
	bne	2f
	mov	r0, r7
	bl	file_close
	b	3f
2:	mov	r0, r7
	mov	r1, r4
	bl	dir_open
	mov	r6, r0
	cmp	r0, #0
	bne	3f
	mov	r0, r7
	bl	object_release
3:	bl	storage_unlock
	mov	r0, r7
	bl	free_units_of_32_bytes
	cmp	r5, #4				@ file_open: not found (or a directory)
	bne	95f
	cmp	r6, #0				@ dir_open found it: still there
	beq	95f
	movs	r0, #0
	b	9f
95:	movs	r0, #5
9:	pop	{r4, r5, r6, r7, r8, pc}

@ FLASH_READ (diagnostics): address (u32, below 16 MB), length (u16, 1..256) of the external SPI flash
@ (drive 3: from 0, drive 2: from 0x200000); read-only, through serial_device_read (storage lock).
	.global	cmd_flash_read
	.thumb_func
cmd_flash_read:
	push	{r4, lr}
	cmp	r6, #6
	bne	9f
	ldr	r1, [r5, #0]			@ address
	ldrh	r2, [r5, #4]			@ length
	cbz	r2, 9f
	cmp	r2, #256
	bhi	9f
	cmp	r1, #0x1000000
	bhs	9f
	add	r0, r1, r2
	cmp	r0, #0x1000000
	bhi	9f
	mov	r4, r2
	ldr	r0, =ANSWER + 1
	bl	serial_device_read
	movs	r0, #0
	add	r1, r4, #1
	bl	answer
	pop	{r4, pc}
9:	movs	r0, #2
	bl	answer_status
	pop	{r4, pc}

@ FLASH_ID (diagnostics): the external flash's JEDEC identification: command 0x9F, then three bytes
@ (manufacturer, memory type, capacity), with the flash selected by PB12 as serial_device_read does
@ (0x40010C14 = 0x1000 select, 0x40010C10 = 0x1000 deselect), under the storage lock; read-only.
	.global	cmd_flash_id
	.thumb_func
cmd_flash_id:
	push	{r4, r5, r6, lr}
	bl	storage_lock
	ldr	r4, =0x40010C00			@ port B
	mov	r0, #0x1000
	str	r0, [r4, #0x14]			@ select
	nop
	movs	r0, #0x9F
	bl	serial_device_transfer_byte
	ldr	r5, =ANSWER + 1
	movs	r6, #3
1:	movs	r0, #0xFF
	bl	serial_device_transfer_byte
	strb	r0, [r5], #1
	subs	r6, #1
	bne	1b
	mov	r0, #0x1000
	str	r0, [r4, #0x10]			@ deselect
	nop
	bl	storage_unlock
	movs	r0, #0
	movs	r1, #4				@ status + 3 bytes
	bl	answer
	pop	{r4, r5, r6, pc}

@ METER_LOG (diagnostics): records the bytes the multimeter chip sends on USART2 (the receive
@ interrupt fn_0802e7b4, src/meter_link_39.s, calls meter_log_byte) into a buffer of MLOG_SIZE
@ bytes taken from the allocator. Listening only: nothing is sent to the chip. Request: op (u8)
@ 1 = start (buffer taken if there is none, count 0), 0 = stop (buffer given back), 2 = read, with
@ offset (u16): answer count (u16), then up to 256 recorded bytes from the offset. Recording stops
@ by itself when the buffer is full. Status 3 for read while not recording, 5 when no buffer.
	.equ	MLOG_SIZE,	2048
	.global	cmd_meter_log
	.thumb_func
cmd_meter_log:
	push	{r4, r5, r6, r7, lr}
	ldr	r4, =V
	cmp	r6, #1
	blo	92f
	ldrb	r0, [r5]
	cmp	r0, #1
	beq	1f
	cmp	r0, #2
	beq	2f
	cmp	r0, #0
	bne	92f
	mrs	r7, primask			@ stop: the interrupt no longer sees the buffer
	cpsid	i
	ldr	r0, [r4, #V_MLBUF]
	movs	r1, #0
	str	r1, [r4, #V_MLBUF]
	msr	primask, r7
	cbz	r0, 8f
	bl	free_units_of_32_bytes
8:	movs	r0, #0
	bl	answer_status
	pop	{r4, r5, r6, r7, pc}
1:	mrs	r7, primask			@ start
	cpsid	i
	movs	r0, #0
	str	r0, [r4, #V_MLCNT]
	msr	primask, r7
	ldr	r0, [r4, #V_MLBUF]
	cmp	r0, #0
	bne	8b
	mov	r0, #MLOG_SIZE
	bl	alloc_units_of_32_bytes
	cmp	r0, #0
	beq	95f
	str	r0, [r4, #V_MLBUF]		@ one word store: the interrupt sees 0 or the buffer
	b	8b
2:	cmp	r6, #3				@ read
	blo	92f
	ldrb	r1, [r5, #1]
	ldrb	r2, [r5, #2]
	orr	r1, r1, r2, lsl #8		@ r1 = offset
	ldr	r0, [r4, #V_MLBUF]
	cmp	r0, #0
	beq	93f
	ldr	r2, [r4, #V_MLCNT]		@ r2 = bytes recorded
	ldr	r3, =ANSWER + 1
	strb	r2, [r3, #0]
	lsrs	r7, r2, #8
	strb	r7, [r3, #1]
	subs	r7, r2, r1			@ r7 = recorded bytes from the offset on
	it	lt
	movlt	r7, #0
	cmp	r7, #256
	it	hi
	movhi	r7, #256
	add	r0, r0, r1			@ r0 = source
	adds	r3, #2				@ r3 = destination
	movs	r2, #0
3:	cmp	r2, r7
	bhs	4f
	ldrb	r1, [r0, r2]
	strb	r1, [r3, r2]
	adds	r2, #1
	b	3b
4:	movs	r0, #0
	add	r1, r7, #3			@ status, count, bytes
	bl	answer
	pop	{r4, r5, r6, r7, pc}
92:	movs	r0, #2
	b	90f
93:	movs	r0, #3
	b	90f
95:	movs	r0, #5
90:	bl	answer_status
	pop	{r4, r5, r6, r7, pc}

@ METER_SEND (diagnostics): m1 (u8), m0 (u8). Posts the halfword m1 << 8 | m0 to the queue of the
@ dvom_TX task (handle word 0x20002D74), which sends the multimeter chip the frame
@ AA 55 m1 m0 00 00 00 00 00 (m1 + m0) exactly as for the vendor's own key handlers
@ (fn_0803e3f4, src/meter_link_39.s). Only on the meter page (page byte 1: the chip's link is on);
@ status 3 otherwise or when the queue does not exist, 4 when the queue is full (timeout 0).
	.equ	DVOM_TX_QUEUE,	0x20002D74
	.global	cmd_meter_send
	.thumb_func
cmd_meter_send:
	push	{r4, lr}
	sub	sp, #8
	cmp	r6, #2
	bne	92f
	ldr	r0, =UI_PAGE
	ldrb	r0, [r0]
	and	r0, r0, #0x7F
	cmp	r0, #1
	bne	93f
	ldr	r0, =DVOM_TX_QUEUE
	ldr	r0, [r0]
	cmp	r0, #0
	beq	93f
	ldrb	r1, [r5, #0]			@ m1
	ldrb	r2, [r5, #1]			@ m0
	orr	r1, r2, r1, lsl #8
	strh	r1, [sp, #0]
	mov	r1, sp
	movs	r2, #0
	bl	queue_send_timeout
	cmp	r0, #0
	beq	94f
	movs	r0, #0
	b	90f
92:	movs	r0, #2
	b	90f
93:	movs	r0, #3
	b	90f
94:	movs	r0, #4
90:	bl	answer_status
	add	sp, #8
	pop	{r4, pc}

@ TEXT_COLOUR (display): colour (u16, RGB565) in which every text the firmware draws in white
@ (0xFFFF) appears from the next redraw on; 0 = the default warm white 0xFF9A (RGB 255 / 240 / 215),
@ 0xFFFF = pure white. blend_glyph_into_region_buffer (src/gfx_12.s) reads it. Kept until the meter
@ restarts.
	.global	text_colour
	.set	text_colour, V + V_TXTCOL
	.global	cmd_text_colour
	.thumb_func
cmd_text_colour:
	push	{r4, lr}
	cmp	r6, #2
	bne	92f
	ldrb	r0, [r5, #0]
	ldrb	r1, [r5, #1]
	orr	r0, r0, r1, lsl #8
	ldr	r1, =text_colour
	strh	r0, [r1]
	movs	r0, #0
	b	90f
92:	movs	r0, #2
90:	bl	answer_status
	pop	{r4, pc}

	.ltorg					@ literals of the code above (4 KB ldr reach)

@ USERCAL_GET (user calibration, src/usercal.s): first entry (u8). Answers status, entries in the
@ table (u8), entries that follow n (u8, at most 40), n entries of 12 bytes.
	.global	cmd_usercal_get
	.thumb_func
cmd_usercal_get:
	push	{r4, lr}
	cmp	r6, #1
	bne	9f
	ldrb	r0, [r5]
	ldr	r1, =ANSWER + 3
	bl	usercal_get
	ldr	r2, =ANSWER + 1
	strb	r0, [r2, #0]
	strb	r1, [r2, #1]
	add	r1, r1, r1, lsl #1
	lsls	r1, r1, #2
	adds	r1, #3				@ status, total, n, entries
	movs	r0, #0
	bl	answer
	pop	{r4, pc}
9:	movs	r0, #2
	bl	answer_status
	pop	{r4, pc}

@ USERCAL_SET: one entry (12 bytes: function, sub, step, places, gain f32, offset f32). Status 2
@ for a value outside the limits, 3 while the drive is shared or without a table, 6 when the table
@ is full; else the entry is stored and the file written (display-task job).
	.global	cmd_usercal_set
	.thumb_func
cmd_usercal_set:
	push	{r4, lr}
	cmp	r6, #12
	bne	92f
	mov	r0, r5
	bl	usercal_check_entry
	cmp	r0, #0
	bne	92f
	ldrb	r0, [r4, #V_HOSTDRV]
	cmp	r0, #0
	bne	93f
	ldr	r0, =V4
	ldr	r0, [r0, #V4_UC_PTR]
	cmp	r0, #0
	beq	93f
	ldr	r0, =job_usercal_set
	movs	r1, #1
	bl	run_job
	b	90f
92:	movs	r0, #2
	b	90f
93:	movs	r0, #3
90:	bl	answer_status
	pop	{r4, pc}

@ USERCAL_RESET: no payload removes every entry; 4 bytes (function, sub, step, places) remove that
@ entry. The file is written (display-task job). Status 3 while the drive is shared or without a
@ table.
	.global	cmd_usercal_reset
	.thumb_func
cmd_usercal_reset:
	push	{r4, lr}
	cmp	r6, #0
	beq	1f
	cmp	r6, #4
	bne	92f
1:	ldrb	r0, [r4, #V_HOSTDRV]
	cmp	r0, #0
	bne	93f
	ldr	r0, =V4
	ldr	r0, [r0, #V4_UC_PTR]
	cmp	r0, #0
	beq	93f
	ldr	r0, =job_usercal_reset
	cmp	r6, #0
	bne	2f
	ldr	r0, =job_usercal_reset_all
2:	movs	r1, #1
	bl	run_job
	b	90f
92:	movs	r0, #2
	b	90f
93:	movs	r0, #3
90:	bl	answer_status
	pop	{r4, pc}

@ job_usercal_set - display task, r0 = the entry. Returns 6 (table full) or usercal_save's status.
	.thumb_func
job_usercal_set:
	push	{r4, lr}
	ldr	r1, [r0, #4]
	ldr	r2, [r0, #8]
	ldr	r0, [r0, #0]
	bl	usercal_put
	cbz	r0, 1f
	movs	r0, #6
	pop	{r4, pc}
1:	ldr	r0, =V4
	movs	r1, #1
	strb	r1, [r0, #V4_UC_DIRTY]
	bl	usercal_save
	pop	{r4, pc}

@ job_usercal_reset / _all - display task; job_usercal_reset has r0 = the 4 key bytes. Returns
@ usercal_save's status.
	.thumb_func
job_usercal_reset:
	push	{r4, lr}
	ldr	r0, [r0]
	bl	usercal_remove
	ldr	r0, =V4
	movs	r1, #1
	strb	r1, [r0, #V4_UC_DIRTY]
	bl	usercal_save
	pop	{r4, pc}
	.thumb_func
job_usercal_reset_all:
	push	{r4, lr}
	bl	usercal_clear
	bl	usercal_save
	pop	{r4, pc}
	.ltorg

@ meter_log_byte - r2 = a byte received from the multimeter chip (USART2 receive interrupt): stored
@ when METER_LOG records and the buffer has room. Keeps every register; changes the flags (the
@ caller sets them again with adds before it tests any).
	.global	meter_log_byte
	.thumb_func
	.type	meter_log_byte, %function
meter_log_byte:
	push	{r0, r1, r3, lr}
	ldr	r0, =V
	ldr	r1, [r0, #V_MLBUF]
	cbz	r1, 9f
	ldr	r3, [r0, #V_MLCNT]
	cmp	r3, #MLOG_SIZE
	bhs	9f
	strb	r2, [r1, r3]
	adds	r3, #1
	str	r3, [r0, #V_MLCNT]
9:	pop	{r0, r1, r3, pc}

@ ============================================================================
@ Events (PROTOCOL.md 4.12): called by the usb task every tick
@ ============================================================================

@ events_tick - while DTR is set: key codes from the ring (KEY_PRESSED 0x90), a change of the UI
@ page (PAGE_CHANGED 0x91, page without the low-battery bit), the low-battery state (bit 7 of the
@ page byte, set by the battery handler below level 6: BATTERY_LOW 0x92 with the level, once per
@ state). Without DTR the page and battery state are followed silently and keys are not recorded (keys
@ already in the ring are consumed without a frame). Every event belongs to the session read with it
@ (V_ESESS, send_frame); a key is taken from the ring with interrupts off, so session_end cannot fall
@ between the look, the new tail and that session.
	.global	events_tick
	.thumb_func
events_tick:
	push	{r4, r5, r6, lr}
	ldr	r4, =V
	cpsid	i				@ DTR and session of one moment
	ldrb	r6, [r4, #V_DTR]
	ldr	r0, [r4, #V_SESS]		@ the session now
	str	r0, [r4, #V_ESESS]		@ page and battery events belong to it
	cpsie	i				@ interrupts on again
1:	cpsid	i				@ no session end while a key is taken
	ldrb	r0, [r4, #V_EVKT]		@ keys
	ldrb	r1, [r4, #V_EVKH]
	cmp	r0, r1
	beq	2f
	add	r1, r4, #V_EVK
	ldrb	r1, [r1, r0]
	adds	r0, #1
	and	r0, r0, #7
	strb	r0, [r4, #V_EVKT]
	ldr	r0, [r4, #V_SESS]		@ the key's session (session_end empties the ring)
	str	r0, [r4, #V_ESESS]		@ its event goes to no other
	ldrh	r0, [r4, #V_DTREP]		@ the DTR epoch the key is taken in
	strh	r0, [r4, #V_KEYEP]		@ send_frame publishes it in this epoch only
	ldrb	r2, [r4, #V_DTR]		@ is the port open now?
	cpsie	i				@ interrupts on again
	cmp	r2, #0				@ closed
	beq	1b				@ then the key is dropped
	movs	r0, #0x90
	bl	send_event
	b	1b
2:	cpsie	i				@ the ring is empty: interrupts on again
	ldr	r0, =UI_PAGE
	ldrb	r5, [r0]
	and	r0, r5, #0x7F
	ldrb	r1, [r4, #V_LPAGE]
	bl	meter_track			@ last instrument, meter function restore (keeps r0-r3)
	cmp	r0, r1
	beq	3f
	strb	r0, [r4, #V_LPAGE]
	cbz	r6, 3f
	mov	r1, r0
	movs	r0, #0x91
	bl	send_event
3:	ands	r5, r5, #0x80
	ldrb	r1, [r4, #V_LBATT]
	bne	4f
	movs	r0, #0				@ not low (any more)
	strb	r0, [r4, #V_LBATT]
	b	9f
4:	cbnz	r1, 9f
	movs	r0, #1
	strb	r0, [r4, #V_LBATT]
	cbz	r6, 9f
	ldr	r1, =BATTERY_LEVEL
	ldrb	r1, [r1]
	movs	r0, #0x92
	bl	send_event
9:	pop	{r4, r5, r6, pc}

@ meter_track - usb task, every tick from events_tick before its page compare; r0 = UI page & 0x7F,
@ r1 = V_LPAGE (the page of the previous tick; 0 after usb_ctl_install). Keeps r0-r3 (N2; events_tick
@ compares them next) and r4-r11; the flags are not kept. (design r2 2.3, owner decision 4)
@ - Last instrument: page 1, 2, 3 -> LMODE := page; page 9 (scope menu) -> LMODE := 2.
@ - Page != 1 -> RST := 0.
@ - Page 1 entered (r1 != 1: boot, menu, key 17 or any other path) with a saved function (FSAVE
@   1..13) -> RST := 1, TRIES := 0.
@ - RST = 1 and every gate open: page byte == 1 (not low battery), DMM_DETECT >> 4 != 0xB, bytes
@   0x20001024 == 0, adjust_busy == 0 and 0x20000F08 not 1 / 0xFF (the key task
@   drops codes otherwise, keys_26.s fn_08040008) -> RST := 2, RST_MS := 0, RESTORE_CODE posted to
@   the key queue without waiting; a failed post -> RST := 1. RST is written before the post, so the
@   key task never sees the code with RST != 2.
@ - RST = 2: RST_MS + 1 per tick; at 500 the code counts as dropped: TRIES + 1, RST := 0 at 3
@   tries (give up), else 1.
@ - Trend page open (V4_TR_ON): LMODE and RST are left as they are, no entry; the RST gates take
@   page byte 8, and when the trend switched the meter link on (V4_TR_LINK) a received frame
@   (V4_TR_SEEN) too. Back on page 1 from a trend opened there (r1 = 8) is not an entry.
@ - Meter box on (meterbox.s, meterbox_track): LINK_CODE is posted when the link does not fit the
@   page; on the scope page and its menu RST is kept and the RST gates take that page byte; while the
@   page byte is borrowed nothing is done. The RST gates also wait (meterbox_settled) after the link
@   was switched on by meter_link_sync.
	.thumb_func
	.type	meter_track, %function
meter_track:
	push	{r0, r1, r2, r3, r4, r5, r6, lr}
	sub	sp, #8				@ queue item
	bl	meterbox_track			@ meterbox.s: link follows the page with the box (r3)
	ldr	r4, =V2
	cmp	r3, #1				@ page byte borrowed by the key task?
	beq	9f				@ nothing this tick
	ldr	r2, =V4
	ldrb	r2, [r2, #V4_TR_ON]
	cmp	r2, #0
	bne	2f				@ the trend page
	sub	r2, r0, #1			@ last instrument
	cmp	r2, #2
	it	ls
	strbls	r0, [r4, #V2_LMODE]
	cmp	r0, #9
	itt	eq
	moveq	r2, #2
	strbeq	r2, [r4, #V2_LMODE]
	cmp	r3, #2				@ scope page or menu with the meter box on?
	beq	2f				@ the meter runs: its restore state is kept
	cmp	r0, #1
	beq	1f
	movs	r2, #0				@ not the meter page
	strb	r2, [r4, #V2_RST]
	b	9f
1:	cmp	r1, #1
	beq	2f				@ not an entry
	cmp	r1, #8
	bne	11f
	ldr	r2, =V4				@ back from the trend page
	ldrb	r2, [r2, #V4_TR_ORIGIN]
	cmp	r2, #1
	beq	2f				@ opened on the meter page: the meter stayed on
11:	ldrb	r2, [r4, #V2_FSAVE]
	subs	r2, #1
	cmp	r2, #12
	bhi	2f				@ nothing saved
	movs	r2, #1
	strb	r2, [r4, #V2_RST]
	movs	r2, #0
	strb	r2, [r4, #V2_TRIES]
2:	ldrb	r2, [r4, #V2_RST]
	cmp	r2, #1
	beq	4f
	cmp	r2, #2
	bne	9f
	ldrh	r3, [r4, #V2_RST_MS]		@ posted: wait for the key task
	adds	r3, #1
	strh	r3, [r4, #V2_RST_MS]
	movw	r2, #500
	cmp	r3, r2
	blo	9f
	ldrb	r3, [r4, #V2_TRIES]		@ code dropped
	adds	r3, #1
	strb	r3, [r4, #V2_TRIES]
	cmp	r3, #3
	ite	hs
	movhs	r2, #0
	movlo	r2, #1
	strb	r2, [r4, #V2_RST]
	b	9f
4:	ldr	r0, =UI_PAGE			@ gates
	ldrb	r0, [r0]
	cmp	r0, #8
	beq	41f
	bl	meterbox_page			@ the meter page, or the scope with the box
	cmp	r0, #0
	beq	9f
	b	42f
41:	ldr	r0, =V4
	ldrb	r1, [r0, #V4_TR_LINK]
	cbz	r1, 42f
	ldrb	r1, [r0, #V4_TR_SEEN]
	cmp	r1, #0
	beq	9f
42:	bl	meterbox_settled		@ a link just switched on: wait for a frame and 1.5 s
	cmp	r0, #0
	beq	9f
	ldr	r0, =DMM_DETECT
	ldrb	r0, [r0]
	lsrs	r0, r0, #4
	cmp	r0, #0xB
	beq	9f
	ldr	r0, =0x20001024			@ auto-correction
	ldrb	r0, [r0]
	cmp	r0, #0
	bne	9f
	bl	adjust_busy			@ storage.s: 0x20000127 / 128 / 12B or the latch V2_ADJ, as the
	cmp	r0, #0				@ key task's gate reads them
	bne	9f				@ it would drop the code: no post, no try spent
	ldr	r0, =0x20000F08			@ screenshot being saved
	ldrb	r0, [r0]
	cmp	r0, #1
	beq	9f
	cmp	r0, #0xFF
	beq	9f
	movs	r2, #2				@ RST before the post
	strb	r2, [r4, #V2_RST]
	movs	r2, #0
	strh	r2, [r4, #V2_RST_MS]
	ldr	r0, =KEY_QUEUE
	ldr	r0, [r0]
	movs	r1, #RESTORE_CODE
	str	r1, [sp]
	mov	r1, sp
	movs	r2, #0
	bl	queue_send_timeout
	cmp	r0, #1
	beq	9f
	movs	r2, #1				@ queue full: post again next tick
	strb	r2, [r4, #V2_RST]
9:	add	sp, #8
	pop	{r0, r1, r2, r3, r4, r5, r6, pc}

@ send_event - r0 = event cmd, r1 = data byte: one event frame (type 4).
	.thumb_func
send_event:
	push	{r1, lr}
	mov	r1, r0
	movs	r0, #4
	mov	r2, sp
	movs	r3, #1
	bl	send_frame
	pop	{r1, pc}

	.ltorg

	.if	JOB_STACK_TOP - JOB_STACK_LOW < 1024		@ bound per job: tests/test_stack_depth.py
	.error	"job stack below 1024 bytes"
	.endif
	.if	JOB_STACK_TOP > SHOT_LIST			@ the reserved variables start there
	.error	"job stack overlaps the reserved variables"
	.endif

