@ tools.s - the tool framework of UI page 8 (design r5.0 with the corrections R5..R8, R16, R19, R23) and the
@ oscilloscope "Tools" menu.  Part of the FNIRSI 2C53T firmware rewrite (hand-written Thumb-2 assembly).
@ The settings page 0x08006000 and the calibration words are neither written nor read here.
@
@ Tool page: page byte 8; the byte V4 + V5_KIND selects the tool (TK_*, parts/tools.inc).  A kind is one
@ row of tool_kinds below:
@   open    (key task) r0 = page opened from 1 / 2 / 3; page 8 and V4_TR_ON = 1 are already set
@   close   (key task) puts back what open and the tool changed beyond TKF_GEN / TKF_SCOPE
@   display (display task) r0 = TR_CODE_SYNC or 0 (frame timer), called after trend_display has freed a
@           closed or earlier block; kind 0 is trend_display itself and is not called again
@   key     (key task) r0 = key, returns r0 = 1 consumed
@   flags   TKF_GEN: T_GENOWN is 1 while open (GEN_SET answers 4, wave jobs and shortcuts do nothing);
@           TKF_SCOPE: channels, time base, trigger mode and run state are driven back to the snapshot
@ A kind is added by adding its row; tool_open refuses kinds at or above TOOL_KINDS.
@ Blocks of a tool: word 0 = (kind << 8) | V4_TR_SESSION; only the display task takes and frees them
@ (trend_display frees a block of another kind or session); writers in higher priority tasks use the
@ published pointer only.
@
@ Settings snapshot: tool_open copies the bytes of tool_segments into T_SNAP before the first change.
@ tool_snap_ram copies them back into RAM (the generator segments only while T_GENOWN); it runs before every
@ settings save while a tool is open (tool_before_save) and at the end of every close.  The hardware is
@ driven back first (tool_restore_hw), because the step keys compare the RAM byte with the target.
@
@ Menu (item 8 "Tools"): V5_MENU_CAT = 0 shows the categories, else category n of tool_cats; its rows are
@ the entries {label, apply, mark, value} of that category:
@   apply (key task) r0 = +1 (key 15) or -1 (key 4, setup category only); returns r0 = 1 repaint the menu,
@         0 the page changed
@   mark  (display task) returns r0 = 1 when the row is marked on; 0 = never marked
@   value (display task) returns r0 = text shown as "label: text"; 0 = no value
@ At most 6 rows per category; new categories go before "Setup", which stays last (CAT_SETUP).
@
@ The setup category shows the settings of the decoder that is on (UART, RS-485, Modbus, SWD), else those
@ of the meter box.
@
@ TOOLS.BIN (2:/Settings/TOOLS.BIN): "TOOL", version 1, body length 24, u16 sequence number, body {meter box
@ on, the 3 Bode / ESR / UART setup bytes of T_TCFG, the 8 decoder setup bytes, the 8 software trigger setup
@ bytes Q_CFG, the eye setup word T_ECFG}, u32 sum of the bytes before it.  A body of another length gets a
@ higher version once released.  The trigger type itself is not saved.  TOOLS.BAK has the same layout: a save
@ writes the file that is not the newest valid one, so an interrupted or failed write leaves the last good
@ settings (the file system has no rename).

	.syntax unified
	.arch armv7e-m
	.fpu fpv4-sp-d16
	.thumb

	.include "src/parts/reserved_ram.inc"
	.include "src/parts/tools.inc"
	.include "common/layout.inc"
	.include "src/parts/usb_ctl.inc"
	.include "src/parts/decode.inc"

	.equ	RAM_BASE,	0x200000F8
	.equ	SET_SUB,	0x20001061
	.equ	SET_ITEM,	0x20001062
	.equ	SET_VALUE,	0x20001063
	.equ	KEY_REPEAT,	0x20002D50
	.equ	SCOPE_MENU_F,	0x2000044D	@ scope menu flag
	.equ	MENU_ITEM_TOOLS, 8		@ the scope menu item "Tools"
	.equ	CFG_BYTES,	36		@ bytes of TOOLS.BIN
	.equ	CFG_MAGIC,	0x4C4F4F54	@ "TOOL"
	.equ	CFG_HEAD,	0x00001801	@ version 1, body length 24, u16 0
	.equ	SEG_ENABLE,	0x014		@ offset of the segment with the channel enable bits
	.equ	SEG_LEVELS,	0x01A		@ offset of the segment with the two trigger level words
	.equ	SCOPE_SEGS,	6		@ entries of tool_segments that belong to the scope
	.equ	ALL_SEGS,	8		@ entries including the generator's
	.equ	SCOPE_SNAP_N,	23		@ bytes of the scope entries (the generator's follow)
	.equ	S_ENABLE,	T_SNAP + 12	@ snapshot: channel enable bits 0x2000010C
	.equ	S_TSOURCE,	T_SNAP + 13	@ snapshot: trigger source 0x2000010E
	.equ	S_TMODE,	T_SNAP + 14	@ snapshot: trigger mode 0x2000010F
	.equ	S_TEDGE,	T_SNAP + 15	@ snapshot: trigger edge 0x20000110
	.equ	S_TLEVEL,	T_SNAP + 18	@ snapshot: trigger level halfword 0x20000114
	.equ	S_TBASE,	T_SNAP + 20	@ snapshot: time base index 0x20000125
	.equ	S_RUN,		T_SNAP + 21	@ snapshot: run flag 0x20000126
	.equ	S_GEN,		T_SNAP + SCOPE_SNAP_N	@ snapshot: 0x20000F50..51, 0x20000F54..59
	.equ	CAT_SWT,	5		@ the category "SW trigger" (trigger2.s)
	.equ	SWT_SETUP_ROW,	5		@ its row "Trigger setup"
	.equ	CAT_SETUP,	6		@ the setup category (the last one)
	.equ	NCATS,		6		@ categories
	.equ	TOOL_KINDS,	6		@ rows of tool_kinds (checked where the table ends)

	.section .text.tools,"ax",%progbits
	.p2align 2

@ ============================================================================
@ the block and its small queries
@ ============================================================================

@ ----------------------------------------------------------------------------
@ tools_boot_load - boot step of system_bring_up (system_bring_up_p4.inc), after the file system is mounted
@ and before the scheduler starts: takes and zeroes the tools block, publishes it in V5_PTR, then installs
@ the newest of 2:/Settings/TOOLS.BIN and TOOLS.BAK that passes every check (neither: the defaults stay;
@ the files are left as they are). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	tools_boot_load
	.thumb_func
	.type	tools_boot_load, %function
tools_boot_load:
	push	{r4, r5, r6, r7, r8, lr}	@ six words: sp stays 8-byte aligned
	sub	sp, #8				@ [sp] = byte count of the read
	movw	r0, #T_SIZE			@ the block
	bl	alloc_units_of_32_bytes		@ from the allocator
	mov	r5, r0				@ r5 = block
	cmp	r0, #0				@ no memory?
	beq	9f				@ tools stay off
	movs	r1, #0				@ zero fill
	movs	r2, #0				@ offset
1:	str	r1, [r5, r2]			@ one word
	adds	r2, #4				@ next word
	cmp	r2, #T_SIZE			@ the whole block
	blo	1b				@ more
	ldr	r4, =V4				@ the variables
	strb	r1, [r4, #V5_KIND]		@ kind 0
	strb	r1, [r4, #V5_MENU_CAT]		@ the menu starts at the categories
	str	r5, [r4, #V5_PTR]		@ published
	movw	r0, #0x102c			@ a file object
	bl	alloc_units_of_32_bytes		@ from the allocator
	mov	r6, r0				@ r6 = file object
	cmp	r0, #0				@ no memory?
	bne	6f				@ a file object there
	movs	r0, #1				@ neither slot was read
	strb	r0, [r5, #T_BOOTBAD]		@ so a save reads them before it writes
	b	9f				@ defaults
6:	mov	r1, r5				@ the block
	bl	tools_cfg_pick			@ both files: which is the newest valid one
	mov	r4, r2				@ r4 = 1: one of them could not be read
	cmp	r0, #2				@ neither?
	beq	7f				@ defaults
	cmp	r0, #0				@ TOOLS.BIN?
	ite	eq				@ yes
	addeq	r0, r5, #T_IMAGE		@ its image
	addne	r0, r5, #T_VERIFY		@ TOOLS.BAK's
	bl	tools_cfg_parse			@ check and install
7:	cbz	r4, 8f				@ both were read
	movs	r0, #1				@ the unreadable one may be newer
	strb	r0, [r5, #T_BOOTBAD]		@ remembered until a save has read both
8:	mov	r0, r6				@ the file object
	bl	free_units_of_32_bytes		@ back to the allocator
9:	add	sp, #8				@ drop the count
	pop	{r4, r5, r6, r7, r8, pc}	@ done

@ ----------------------------------------------------------------------------
@ tools_block - returns r0 = the tools block or 0. Leaf.
@ ----------------------------------------------------------------------------
	.global	tools_block
	.thumb_func
	.type	tools_block, %function
tools_block:
	ldr	r0, =V4 + V5_PTR		@ the pointer word
	ldr	r0, [r0]			@ the block
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ tools_box - returns r0 = 1 when the meter box is on, else 0. Leaf; changes r0 and the flags.
@ ----------------------------------------------------------------------------
	.global	tools_box
	.thumb_func
	.type	tools_box, %function
tools_box:
	ldr	r0, =V4 + V5_PTR		@ the pointer word
	ldr	r0, [r0]			@ the block
	cmp	r0, #0				@ none?
	it	ne				@ with a block
	ldrbne	r0, [r0, #T_BOX]		@ its box flag
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ tool_gen_owned - returns r0 = 1 while the open tool owns the generator, else 0. Leaf; changes r0 and the
@ flags.
@ ----------------------------------------------------------------------------
	.global	tool_gen_owned
	.thumb_func
	.type	tool_gen_owned, %function
tool_gen_owned:
	ldr	r0, =V4 + V5_PTR		@ the pointer word
	ldr	r0, [r0]			@ the block
	cmp	r0, #0				@ none?
	it	ne				@ with a block
	ldrbne	r0, [r0, #T_GENOWN]		@ its owner flag
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ tool_sleep_gate - r0 = auto shutdown setting (fn_080406c8, timer task). Returns r0 = 0 (no shutdown) on the
@ tool page while the kind is the trend view or T_NOSLEEP is set, else r0 unchanged. Keeps r1; changes r2,
@ r3 and the flags.
@ ----------------------------------------------------------------------------
	.global	tool_sleep_gate
	.thumb_func
	.type	tool_sleep_gate, %function
tool_sleep_gate:
	ldr	r2, =UI_PAGE			@ the page byte
	ldrb	r2, [r2]			@ read it
	and	r2, r2, #0x7F			@ without the low battery bit
	cmp	r2, #8				@ the tool page?
	bne	9f				@ no: the setting stands
	ldr	r3, =V4				@ the variables
	ldrb	r2, [r3, #V5_KIND]		@ the kind
	cmp	r2, #TK_TREND			@ trend view
	beq	8f				@ it keeps the meter awake
	ldr	r2, [r3, #V5_PTR]		@ the block
	cbz	r2, 9f				@ none
	ldrb	r2, [r2, #T_NOSLEEP]		@ a measurement running?
	cbz	r2, 9f				@ no: the setting stands
8:	movs	r0, #0				@ no auto shutdown
9:	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ tool_psc_store - s0 = timer prescaler (u32 in a float register), r4 = the generator timer 0x40001400
@ (fn_08029d40, settings_53.s). Stores it at +0x28. A prescaler above 16 bits (1 Hz) is halved and the
@ period +0x2C doubled from 20 to 40, which keeps the output frequency. Changes r0 and the flags.
@ ----------------------------------------------------------------------------
	.global	tool_psc_store
	.thumb_func
	.type	tool_psc_store, %function
tool_psc_store:
	vmov	r0, s0				@ the prescaler
	cmp	r0, #0x10000			@ above 16 bits?
	blo	1f				@ no: as computed
	adds	r0, #1				@ divider
	lsrs	r0, r0, #1			@ half the divider
	subs	r0, #1				@ prescaler of it
	str	r0, [r4, #0x28]			@ prescaler
	movs	r0, #39				@ period 40 instead of 20
	str	r0, [r4, #0x2c]			@ period register
	bx	lr				@ done
1:	str	r0, [r4, #0x28]			@ prescaler
	bx	lr				@ done

	.ltorg

@ ============================================================================
@ settings snapshot
@ ============================================================================

	.p2align 2
tool_segments:	@ {offset from 0x200000F8, bytes}: the packed settings words a tool can change
	.hword	0x000, 12			@ 0xF8 coupling, V/div, offsets, probe, 0x100..0x101, FFT 0x102..103
	.hword	0x014, 1			@ 0x10C channels on
	.hword	0x016, 3			@ 0x10E source, 0x10F trigger mode, 0x110 edge
	.hword	0x01A, 4			@ 0x112..0x115 trigger level words
	.hword	0x02D, 2			@ 0x125 time base, 0x126 run flag
	.hword	0x354, 1			@ 0x44C selection
	.hword	0xE58, 2			@ generator: 0xF50 output, 0xF51 waveform
	.hword	0xE5C, 6			@ generator: 0xF54 frequency, 0xF58 duty, 0xF59 amplitude

@ ----------------------------------------------------------------------------
@ tool_snap_take - copies every segment into T_SNAP and sets T_SNAPOK. Nothing without a block. Leaf apart
@ from its own registers; changes r0..r3, r12 and the flags.
@ ----------------------------------------------------------------------------
	.global	tool_snap_take
	.thumb_func
	.type	tool_snap_take, %function
tool_snap_take:
	push	{r4, r5, r6, lr}		@ work registers
	ldr	r0, =V4 + V5_PTR		@ the pointer word
	ldr	r4, [r0]			@ r4 = block
	cbz	r4, 9f				@ none
	add	r5, r4, #T_SNAP			@ r5 = next snapshot byte
	ldr	r6, =tool_segments		@ r6 = next segment
	movs	r3, #ALL_SEGS			@ r3 = segments left
1:	ldrh	r0, [r6], #2			@ offset
	ldrh	r1, [r6], #2			@ length
	ldr	r2, =RAM_BASE			@ the settings block
	add	r0, r0, r2			@ source
2:	ldrb	r2, [r0], #1			@ one byte
	strb	r2, [r5], #1			@ into the snapshot
	subs	r1, #1				@ count
	bne	2b				@ more of the segment
	subs	r3, #1				@ segment done
	bne	1b				@ next segment
	movs	r0, #1				@ valid from here on
	strb	r0, [r4, #T_SNAPOK]		@ mark it
	movs	r0, #0				@ no restore of this snapshot has failed
	strb	r0, [r4, #T_SEENOK]		@ so no RAM copy to compare with
9:	pop	{r4, r5, r6, pc}		@ done

@ ----------------------------------------------------------------------------
@ tool_snap_ram - RAM only: copies T_SNAP back while T_SNAPOK, the generator segments only while T_GENOWN.
@ Changes r0..r3, r12 and the flags; keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	tool_snap_ram
	.thumb_func
	.type	tool_snap_ram, %function
tool_snap_ram:
	push	{r4, r5, r6, lr}		@ work registers
	ldr	r0, =V4 + V5_PTR		@ the pointer word
	ldr	r4, [r0]			@ r4 = block
	cbz	r4, 9f				@ none
	ldrb	r0, [r4, #T_SNAPOK]		@ a snapshot?
	cbz	r0, 9f				@ no
	add	r5, r4, #T_SNAP			@ r5 = next snapshot byte
	ldr	r6, =tool_segments		@ r6 = next segment
	ldrb	r0, [r4, #T_GENOWN]		@ generator owned?
	movs	r3, #SCOPE_SEGS			@ scope segments only
	cmp	r0, #0				@ not owned
	it	ne				@ owned
	movne	r3, #ALL_SEGS			@ generator segments too
1:	ldrh	r0, [r6], #2			@ offset
	ldrh	r1, [r6], #2			@ length
	ldr	r2, =RAM_BASE			@ the settings block
	add	r0, r0, r2			@ destination
2:	ldrb	r2, [r5], #1			@ one snapshot byte
	strb	r2, [r0], #1			@ back into RAM
	subs	r1, #1				@ count
	bne	2b				@ more of the segment
	subs	r3, #1				@ segment done
	bne	1b				@ next segment
9:	pop	{r4, r5, r6, pc}		@ done

@ ----------------------------------------------------------------------------
@ tool_before_save - just before the settings are written (save_settings_to_flash, interrupts off from here
@ until they are packed): with a tool open, closing, or a restore pending (T_REST) the settings read as
@ before the tool was opened, and with the zoom view's run state pending (T_ZPEND) the run flag reads as
@ wanted. Changes r0..r3, r12 and the flags.
@ ----------------------------------------------------------------------------
	.global	tool_before_save
	.thumb_func
	.type	tool_before_save, %function
tool_before_save:
	ldr	r0, =V4				@ the variables
	ldrb	r1, [r0, #V4_TR_ON]		@ tool page open?
	cmp	r1, #0				@ closed
	beq	1f				@ closing or pending?
	ldrb	r1, [r0, #V5_KIND]		@ the kind
	cmp	r1, #TK_ZOOM			@ zoom view: no snapshot, only its run state
	beq.w	zoom_before_save		@ zoom.s
	b.w	tool_snap_ram			@ open: the user's values
1:	ldr	r1, [r0, #V5_PTR]		@ the block
	cmp	r1, #0				@ none?
	beq	2f				@ nothing to do
	ldrb	r2, [r1, #T_ZPEND]		@ a run state not back: wanted + 1
	cbz	r2, 4f				@ none
	subs	r2, #1				@ wanted
	ldr	r3, =RAM_BASE			@ settings
	strb	r2, [r3, #0x2e]			@ what is saved
4:	ldrb	r1, [r1, #T_REST]		@ settings not back yet?
	cmp	r1, #0				@ no
	bne	3f				@ yes: the user's values
2:	bx	lr				@ nothing to do
3:	push	{r4, lr}			@ keep lr
	bl	tool_snap_merge			@ changes made since a failed restore are the user's
	pop	{r4, lr}			@ back
	b.w	tool_snap_ram			@ the snapshot into RAM

	.ltorg

@ ----------------------------------------------------------------------------
@ tool_snap_merge - while T_SEENOK (a restore failed and T_SEEN holds the scope settings as it left them):
@ what differs in RAM from that copy was changed by the user since, and goes into the snapshot: the trigger
@ level words whole, the channel enable bits bit by bit, every other byte whole.  The copy is used up.
@ Interrupts off meanwhile.  Changes r0..r3, r12 and the flags; keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	tool_snap_merge, %function
tool_snap_merge:
	push	{r4, r5, r6, r7, r8, r9, lr}	@ work registers
	mrs	r9, primask			@ no task changes settings meanwhile
	cpsid	i				@ held off
	ldr	r0, =V4 + V5_PTR		@ the pointer word
	ldr	r4, [r0]			@ r4 = block
	cmp	r4, #0				@ none?
	beq	9f				@ nothing
	ldrb	r0, [r4, #T_SEENOK]		@ a copy from a failed restore?
	cmp	r0, #0				@ none
	beq	9f				@ nothing
	movs	r0, #0				@ used once
	strb	r0, [r4, #T_SEENOK]		@ gone
	add	r5, r4, #T_SNAP			@ r5 = next snapshot byte
	add	r6, r4, #T_SEEN			@ r6 = next copied byte
	ldr	r7, =tool_segments		@ r7 = next segment
	movs	r3, #SCOPE_SEGS			@ r3 = segments left
1:	ldrh	r8, [r7], #2			@ r8 = offset
	ldrh	r1, [r7], #2			@ r1 = bytes
	ldr	r2, =RAM_BASE			@ the settings block
	add	r2, r2, r8			@ r2 = RAM
	cmp	r8, #SEG_LEVELS			@ the trigger level words?
	beq	5f				@ whole halfwords
2:	ldrb	r0, [r2], #1			@ the byte now
	ldrb	r12, [r6], #1			@ as the failed restore left it
	eors	r12, r12, r0			@ the bits changed since
	beq	3f				@ none: the snapshot stands
	cmp	r8, #SEG_ENABLE			@ the channel enable bits?
	it	ne				@ no: the whole byte
	movne	r12, #0xFF			@ every bit of it
	ldrb	lr, [r5]			@ the snapshot's byte
	eor	r0, r0, lr			@ where the two differ
	and	r0, r0, r12			@ of the bits taken over
	eor	r0, r0, lr			@ those from RAM, the rest from the snapshot
	strb	r0, [r5]			@ merged
3:	adds	r5, #1				@ next snapshot byte
	subs	r1, #1				@ count
	bne	2b				@ more of the segment
	b	6f				@ segment done
5:	ldrh	r0, [r2], #2			@ the level word now
	ldrh	r12, [r6], #2			@ as the failed restore left it
	cmp	r0, r12				@ changed since?
	it	ne				@ yes
	strhne	r0, [r5]			@ the whole word
	adds	r5, #2				@ next snapshot word
	subs	r1, #2				@ count
	bne	5b				@ more of the segment
6:	subs	r3, #1				@ segment done
	bne	1b				@ next segment
9:	msr	primask, r9			@ interrupts as before
	pop	{r4, r5, r6, r7, r8, r9, pc}	@ done

@ ----------------------------------------------------------------------------
@ tool_restore_failed - (key task) after a restore that did not go through, at the close and at a retry: the
@ scope is stopped (it is not as the user left it) and the scope settings in RAM are kept in T_SEEN, so that
@ tool_snap_merge can tell the user's later changes from what the restore left.  A stop that does not go
@ through either is recorded (T_STOPFAIL) and said under the message.  Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	tool_restore_failed, %function
tool_restore_failed:
	push	{r4, lr}			@ keep lr
	movs	r0, #0				@ wanted: stopped
	bl	trend_run_set			@ trend.s: stop, checked (the restore stays pending either way)
	ldr	r1, =V4 + V5_PTR		@ the pointer word
	ldr	r1, [r1]			@ the block
	cbz	r1, 1f				@ none
	strb	r0, [r1, #T_STOPFAIL]		@ 1: it did not stop
1:	pop	{r4, lr}			@ back
	b.w	tool_seen_take			@ what it left

@ ----------------------------------------------------------------------------
@ tool_seen_take - copies the scope settings in RAM into T_SEEN and marks it (T_SEENOK). Nothing without a
@ block. Changes r0..r3, r12 and the flags; keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	tool_seen_take, %function
tool_seen_take:
	push	{r4, r5, r6, lr}		@ work registers
	ldr	r0, =V4 + V5_PTR		@ the pointer word
	ldr	r4, [r0]			@ r4 = block
	cbz	r4, 9f				@ none
	mrs	r12, primask			@ the copy and its mark are one step
	cpsid	i				@ held off
	add	r5, r4, #T_SEEN			@ r5 = next copied byte
	ldr	r6, =tool_segments		@ r6 = next segment
	movs	r3, #SCOPE_SEGS			@ r3 = segments left
2:	ldrh	r0, [r6], #2			@ offset
	ldrh	r1, [r6], #2			@ bytes
	ldr	r2, =RAM_BASE			@ the settings block
	add	r0, r0, r2			@ source
3:	ldrb	r2, [r0], #1			@ one byte
	strb	r2, [r5], #1			@ copied
	subs	r1, #1				@ count
	bne	3b				@ more of the segment
	subs	r3, #1				@ segment done
	bne	2b				@ next segment
	movs	r0, #1				@ the copy stands
	strb	r0, [r4, #T_SEENOK]		@ mark
	msr	primask, r12			@ interrupts as before
9:	pop	{r4, r5, r6, pc}		@ done

	.ltorg

@ ----------------------------------------------------------------------------
@ tool_pending_track - key task, after every key while a restore is pending (T_REST, no tool open): what
@ differs from T_SEEN goes into the snapshot (the user's choice) and T_SEEN is taken anew, so that a setting
@ changed and changed back counts both times. The zoom view's pending run state (T_ZPEND) ends once the run
@ flag reads as wanted (the user's run / stop, or a Single that ended). Output: r0 = the tools block while
@ a restore is pending, else 0.
@ Changes r1..r3, r12 and the flags; keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	tool_pending_track	@ also usb_remote.s
	.thumb_func
	.type	tool_pending_track, %function
tool_pending_track:
	ldr	r0, =V4				@ the variables
	ldrb	r1, [r0, #V4_TR_ON]		@ a tool open?
	cbnz	r1, 8f				@ then nothing is pending
	ldr	r0, [r0, #V5_PTR]		@ the block
	cbz	r0, 9f				@ none: r0 = 0
	ldrb	r1, [r0, #T_ZPEND]		@ a run state not back: wanted + 1
	cbz	r1, 1f				@ none
	ldr	r2, =RAM_BASE			@ settings
	ldrb	r2, [r2, #0x2e]			@ run flag
	cmp	r2, #0				@ running?
	it	ne				@ yes
	movne	r2, #1				@ as 1
	adds	r2, #1				@ as the wanted byte counts
	cmp	r1, r2				@ as wanted now?
	bne	1f				@ no: still pending
	movs	r1, #0				@ done with it
	strb	r1, [r0, #T_ZPEND]		@ cleared
1:	ldrb	r1, [r0, #T_REST]		@ settings not back yet?
	cbz	r1, 8f				@ they are
	push	{r3, r4, r5, lr}		@ r4 = block, r5 = interrupt mask (r3: alignment)
	mov	r4, r0				@ kept
	mrs	r5, primask			@ merge and new base are one step
	cpsid	i				@ held off
	bl	tool_snap_merge			@ changes since the last copy
	bl	tool_seen_take			@ the new base
	msr	primask, r5			@ interrupts as before
	mov	r0, r4				@ the block
	pop	{r3, r4, r5, pc}		@ done
8:	movs	r0, #0				@ not pending
9:	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ tool_pending_rebase - key task, after a USB scope command that failed and could not be undone: while a
@ restore is pending, what stands now is taken into T_SEEN without going into the snapshot, so the half state
@ is not the user's choice. Changes r0..r3, r12 and the flags; keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	tool_pending_rebase	@ usb_remote.s
	.thumb_func
	.type	tool_pending_rebase, %function
tool_pending_rebase:
	ldr	r0, =V4				@ the variables
	ldrb	r1, [r0, #V4_TR_ON]		@ a tool open?
	cbnz	r1, 9f				@ then nothing is pending
	ldr	r0, [r0, #V5_PTR]		@ the block
	cbz	r0, 9f				@ none
	ldrb	r1, [r0, #T_REST]		@ settings not back yet?
	cbz	r1, 9f				@ they are
	b.w	tool_seen_take			@ the new base, nothing merged
9:	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ tool_rec_run / _timebase / _channel / _trigger - r0 = the payload of a USB scope job that succeeded (key
@ task): while a restore is pending the fields it asked for go into the snapshot, also when they already
@ stood so. The tool's own restore calls the jobs directly and records nothing. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	tool_rec_run		@ usb_remote.s
	.thumb_func
	.type	tool_rec_run, %function
tool_rec_run:
	push	{r4, lr}			@ r4 = payload
	mov	r4, r0				@ kept
	ldr	r1, =V4 + V5_PTR		@ the pointer word
	ldr	r1, [r1]			@ the block
	cbz	r1, 1f				@ none
	movs	r2, #0				@ the host chose run / stop: the zoom view's
	strb	r2, [r1, #T_ZPEND]		@ pending run state ends
1:	bl	tool_pending_track		@ r0 = block while pending
	cbz	r0, 9f				@ not pending
	ldrb	r1, [r4, #0]			@ run / stop
	strb	r1, [r0, #S_RUN]		@ wanted
9:	pop	{r4, pc}			@ done

	.global	tool_rec_timebase	@ usb_remote.s
	.thumb_func
	.type	tool_rec_timebase, %function
tool_rec_timebase:
	push	{r4, lr}			@ r4 = payload
	mov	r4, r0				@ kept
	bl	tool_pending_track		@ r0 = block while pending
	cbz	r0, 9f				@ not pending
	ldrb	r1, [r4, #0]			@ time base
	strb	r1, [r0, #S_TBASE]		@ wanted
9:	pop	{r4, pc}			@ done

	.global	tool_rec_channel	@ usb_remote.s
	.thumb_func
	.type	tool_rec_channel, %function
tool_rec_channel:
	push	{r4, lr}			@ r4 = payload
	mov	r4, r0				@ kept
	bl	tool_pending_track		@ r0 = block while pending
	cbz	r0, 9f				@ not pending
	ldrb	r1, [r4, #0]			@ channel
	add	r2, r0, r1			@ per channel bytes of the block
	ldrb	r3, [r4, #2]			@ V/div step
	strb	r3, [r2, #T_SNAP + 2]		@ wanted
	ldrb	r3, [r4, #3]			@ offset
	strb	r3, [r2, #T_SNAP + 4]		@ wanted
	ldrb	r3, [r4, #4]			@ coupling 0 AC / 1 DC
	strb	r3, [r2, #T_SNAP + 0]		@ wanted
	ldrb	r3, [r4, #5]			@ probe
	strb	r3, [r2, #T_SNAP + 6]		@ wanted
	ldrb	r3, [r4, #6]			@ FFT
	strb	r3, [r2, #T_SNAP + 10]		@ wanted
	movs	r3, #1				@ enable bit
	lsls	r3, r1				@ of this channel
	ldrb	r2, [r0, #S_ENABLE]		@ enable bits wanted
	bics	r2, r3				@ this one cleared
	ldrb	r3, [r4, #1]			@ enabled 0 / 1
	lsls	r3, r1				@ in place
	orrs	r2, r3				@ inserted
	strb	r2, [r0, #S_ENABLE]		@ wanted
9:	pop	{r4, pc}			@ done

	.global	tool_rec_trigger	@ usb_remote.s
	.thumb_func
	.type	tool_rec_trigger, %function
tool_rec_trigger:
	push	{r4, lr}			@ r4 = payload
	mov	r4, r0				@ kept
	bl	tool_pending_track		@ r0 = block while pending
	cbz	r0, 9f				@ not pending
	ldrb	r1, [r4, #0]			@ source
	strb	r1, [r0, #S_TSOURCE]		@ wanted
	ldrb	r1, [r4, #1]			@ edge
	strb	r1, [r0, #S_TEDGE]		@ wanted
	ldrh	r1, [r4, #2]			@ level
	strh	r1, [r0, #S_TLEVEL]		@ wanted
	ldrb	r1, [r4, #4]			@ mode
	strb	r1, [r0, #S_TMODE]		@ wanted
9:	pop	{r4, pc}			@ done

	.ltorg

@ ----------------------------------------------------------------------------
@ tool_owner -Output: r0 = the published block of the open tool's kind when its tag is (kind << 8 | session)
@ of this visit, else 0. Called with interrupts off where the answer must still hold at a hardware write.
@ Leaf; changes r1..r3.
@ ----------------------------------------------------------------------------
	.global	tool_owner
	.thumb_func
	.type	tool_owner, %function
tool_owner:
	ldr	r1, =V4				@ the variables
	ldrb	r0, [r1, #V4_TR_ON]		@ tool open?
	cbz	r0, 9f				@ no: r0 = 0
	ldr	r2, [r1, #V5_PTR]		@ the tools block
	cbz	r2, 8f				@ none
	ldrb	r3, [r1, #V5_KIND]		@ the kind
	cmp	r3, #TK_BODE			@ trend and zoom hold no block of these
	blo	8f				@ none
	ldr	r0, [r2, #T_MPTR]		@ Bode, ESR
	cmp	r3, #TK_UART			@ UART send?
	it	eq				@ yes
	ldreq	r0, [r2, #T_UPTR]		@ its block
	cmp	r3, #TK_EYE			@ eye diagram?
	it	eq				@ yes
	ldreq	r0, [r2, #T_EPTR]		@ its block
	cbz	r0, 9f				@ none
	ldrb	r1, [r1, #V4_TR_SESSION]	@ session
	orr	r1, r1, r3, lsl #8		@ the tag of this visit
	ldr	r3, [r0]			@ the block's tag
	cmp	r3, r1				@ of this visit?
	it	ne				@ no
	movne	r0, #0				@ not its owner
	bx	lr				@ done
8:	movs	r0, #0				@ none
9:	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ tool_nomem_close - key task (CLOSE_CODE): the open tool got no memory for its block: the page closes and
@ what it reserved goes back. Nothing when that visit is over. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	tool_nomem_close
	.thumb_func
	.type	tool_nomem_close, %function
tool_nomem_close:
	ldr	r0, =V4				@ the variables
	ldrb	r1, [r0, #V4_TR_ON]		@ open?
	cbz	r1, 9f				@ no
	ldrb	r1, [r0, #V4_TR_SESSION]	@ this visit
	ldrb	r2, [r0, #V4_TR_NOMEM]		@ the refused one
	cmp	r1, r2				@ same?
	bne	9f				@ no
	ldr	r0, =UI_PAGE			@ the page byte
	ldrb	r0, [r0]			@ read it
	and	r0, r0, #0x7F			@ without the low battery bit
	cmp	r0, #8				@ still shown?
	beq.w	tool_close			@ back to the page it was opened from
	b.w	tool_abandon			@ changed elsewhere
9:	bx	lr				@ done

	.ltorg

@ ----------------------------------------------------------------------------
@ tool_restore_hw - r0 = TKF_* flags of the closing kind (key task): drives the hardware back to T_SNAP.
@ While T_GENOWN and the generator bytes differ: the bytes are put back and the table and timer are loaded
@ again. TKF_SCOPE: the scope through the USB jobs (page byte borrowed as 2, tool_scope_once, up to three
@ tries), then trigger mode and run state as the trend view does. Output: r0 = 0 done or nothing saved, else
@ T_RFAIL (also stored): 1..4 with the run state left as it is, 5 the run state did not get back. Keeps
@ r4..r11.
@ ----------------------------------------------------------------------------
	.global	tool_restore_hw
	.thumb_func
	.type	tool_restore_hw, %function
tool_restore_hw:
	push	{r4, r5, r6, r7, lr}		@ work registers
	sub	sp, #12				@ [sp] = job payload (8 bytes), sp 8-byte aligned
	mov	r7, r0				@ r7 = flags
	ldr	r0, =V4 + V5_PTR		@ the pointer word
	ldr	r4, [r0]			@ r4 = block
	cmp	r4, #0				@ none?
	beq	9f				@ nothing saved
	ldrb	r0, [r4, #T_SNAPOK]		@ a snapshot?
	cmp	r0, #0				@ none
	beq	9f				@ nothing saved
	ldrb	r0, [r4, #T_GENOWN]		@ generator owned?
	cbz	r0, 3f				@ no
	ldr	r5, =0x20000F50			@ the generator bytes
	ldr	r0, [r4, #S_GEN]		@ snapshot: output, waveform, low half of the frequency
	ldrh	r1, [r5, #0]			@ output, waveform now
	uxth	r2, r0				@ output, waveform then
	cmp	r1, r2				@ same?
	bne	1f				@ no: load again
	ldr	r1, [r5, #4]			@ frequency now
	ldr	r2, [r4, #S_GEN + 2]		@ frequency then
	cmp	r1, r2				@ same?
	bne	1f				@ no
	ldrh	r1, [r5, #8]			@ duty, amplitude now
	ldrh	r2, [r4, #S_GEN + 6]		@ duty, amplitude then
	cmp	r1, r2				@ same?
	beq	3f				@ nothing changed
1:	ldrh	r1, [r4, #S_GEN]		@ output, waveform
	strh	r1, [r5, #0]			@ back
	ldr	r1, [r4, #S_GEN + 2]		@ frequency
	str	r1, [r5, #4]			@ back
	ldrh	r1, [r4, #S_GEN + 6]		@ duty, amplitude
	strh	r1, [r5, #8]			@ back
	bl	fill_output_waveform_table	@ the sample table
	bl	fn_08029d40			@ frequency and output
3:	tst	r7, #TKF_SCOPE			@ does the kind drive the scope?
	beq	9f				@ no
	ldr	r5, =UI_PAGE			@ the page byte
	ldrb	r6, [r5]			@ r6 = as it is
	movs	r7, #3				@ r7 = tries
4:	movs	r0, #2				@ the scope page for the jobs, on every try: a warning
	bl	page_borrow			@ set during the last one would mute the key handlers
	and	r0, r0, #0x80			@ the low battery bit the byte had
	orr	r6, r6, r0			@ kept for the return, or the next store would lose it
	mov	r0, r4				@ the tools block
	bl	tool_scope_once			@ 0, or what did not go back
	cmp	r0, #0				@ all back?
	beq	5f				@ yes
	subs	r7, #1				@ tries left
	bne	4b				@ again
5:	mov	r7, r0				@ r7 = 0 or what failed
	mov	r0, r6				@ the byte as it was
	bl	page_return			@ trend.s: back, a warning set meanwhile kept
	mov	r0, r7				@ the result
	strb	r0, [r4, #T_RFAIL]		@ 0 or what failed
	cmp	r0, #0				@ failed?
	bne	99f				@ the run state stays as it is
	ldr	r5, =V4				@ the variables
	ldrb	r0, [r4, #S_RUN]		@ run flag before
	strb	r0, [r5, #V4_TR_SAVED_A]	@ for the trigger / run restore
	ldrb	r0, [r4, #S_TMODE]		@ trigger mode before
	strb	r0, [r5, #V4_TR_SAVED_M]	@ the same
	bl	trend_scope_restore		@ mode, re-arm, run / stop
	cmp	r0, #0				@ run state back?
	beq	9f				@ yes
	movs	r0, #5				@ no: what failed is the run state
	strb	r0, [r4, #T_RFAIL]		@ the restore stays pending
	b	99f				@ report it
9:	movs	r0, #0				@ done
99:	add	sp, #12				@ drop the payload
	pop	{r4, r5, r6, r7, pc}		@ done

	.ltorg

@ ----------------------------------------------------------------------------
@ tool_scope_once - r0 = tools block (key task, page byte borrowed as 2): one pass of the scope restore. Both
@ channels on with their ranges and offsets, the trigger source while both are there, then the channels that
@ were off, the time base, edge and level; every job's status counts and the settings are read back. Output:
@ r0 = 0 all as in the snapshot, else the first that is not (T_RFAIL). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	tool_scope_once, %function
tool_scope_once:
	push	{r4, r5, r6, lr}		@ work registers
	mov	r4, r0				@ r4 = block
	movs	r5, #0				@ r5 = channel
1:	mov	r0, r4				@ block
	mov	r1, r5				@ channel
	movs	r2, #1				@ on
	bl	tool_chan_back			@ range, offset, coupling, probe, FFT
	cmp	r0, #0				@ refused?
	bne	7f				@ yes
	adds	r5, #1				@ next
	cmp	r5, #2				@ both
	blo	1b				@ the other
	mov	r0, r4				@ block
	bl	tool_trig_back			@ source, both channels there
	cmp	r0, #0				@ refused?
	bne	8f				@ yes
	movs	r5, #0				@ channel
2:	ldrb	r0, [r4, #S_ENABLE]		@ enable bits
	lsrs	r0, r5				@ this channel's
	lsls	r0, r0, #31			@ on before?
	bne	3f				@ it stays on
	mov	r0, r4				@ block
	mov	r1, r5				@ channel
	movs	r2, #0				@ off
	bl	tool_chan_back			@ as before
	cmp	r0, #0				@ refused?
	bne	7f				@ yes
3:	adds	r5, #1				@ next
	cmp	r5, #2				@ both
	blo	2b				@ the other
	sub	sp, #8				@ payload: time base
	ldrb	r0, [r4, #S_TBASE]		@ time base
	strb	r0, [sp, #0]			@ payload
	mov	r0, sp				@ the payload
	bl	job_scope_timebase		@ keys, as SCOPE_TIMEBASE
	add	sp, #8				@ drop
	cmp	r0, #0				@ refused?
	bne	6f				@ yes
	mov	r0, r4				@ edge and level after the channels' offsets
	bl	tool_trig_back			@ as SCOPE_TRIGGER
	cmp	r0, #0				@ refused?
	bne	8f				@ yes
	ldr	r2, =RAM_BASE			@ read back: the settings
	movs	r5, #0				@ channel
4:	adds	r6, r4, r5			@ per channel bytes of the block
	adds	r3, r2, r5			@ and of the settings
	ldrb	r0, [r3, #2]			@ V/div step
	ldrb	r1, [r6, #T_SNAP + 2]		@ before
	cmp	r0, r1				@ same?
	bne	7f				@ no
	ldrb	r0, [r3, #4]			@ offset
	ldrb	r1, [r6, #T_SNAP + 4]		@ before
	cmp	r0, r1				@ same?
	bne	7f				@ no
	ldrb	r0, [r3, #6]			@ probe
	ldrb	r1, [r6, #T_SNAP + 6]		@ before
	cmp	r0, r1				@ same?
	bne	7f				@ no
	ldrb	r0, [r3, #0]			@ coupling: AC 0, else DC
	ldrb	r1, [r6, #T_SNAP + 0]		@ before
	cmp	r0, #0				@ 0 / 1
	it	ne
	movne	r0, #1
	cmp	r1, #0				@ 0 / 1
	it	ne
	movne	r1, #1
	cmp	r0, r1				@ same?
	bne	7f				@ no
	ldrb	r0, [r3, #10]			@ FFT: off 0, else on
	ldrb	r1, [r6, #T_SNAP + 10]		@ before
	cmp	r0, #0				@ 0 / 1
	it	ne
	movne	r0, #1
	cmp	r1, #0				@ 0 / 1
	it	ne
	movne	r1, #1
	cmp	r0, r1				@ same?
	bne	7f				@ no
	ldrb	r0, [r2, #0x14]			@ channels on
	ldrb	r1, [r4, #S_ENABLE]		@ before
	eors	r0, r1				@ differences
	lsrs	r0, r5				@ this channel's
	lsls	r0, r0, #31			@ differs?
	bne	7f				@ yes
	adds	r5, #1				@ next
	cmp	r5, #2				@ both
	blo	4b				@ the other
	ldrb	r0, [r2, #0x2d]			@ time base
	ldrb	r1, [r4, #S_TBASE]		@ before
	cmp	r0, r1				@ same?
	bne	6f				@ no
	ldrb	r0, [r2, #0x16]			@ trigger source
	ldrb	r1, [r4, #S_TSOURCE]		@ before
	cmp	r0, r1				@ same?
	bne	8f				@ no
	ldrb	r0, [r2, #0x18]			@ edge
	ldrb	r1, [r4, #S_TEDGE]		@ before
	cmp	r0, r1				@ same?
	bne	8f				@ no
	ldrh	r0, [r2, #0x1c]			@ level
	ldrh	r1, [r4, #S_TLEVEL]		@ before
	cmp	r0, r1				@ same?
	bne	8f				@ no
	movs	r0, #0				@ all back
	pop	{r4, r5, r6, pc}		@ done
6:	movs	r0, #4				@ time base
	pop	{r4, r5, r6, pc}		@ done
7:	adds	r0, r5, #1			@ CH1 1, CH2 2
	pop	{r4, r5, r6, pc}		@ done
8:	movs	r0, #3				@ trigger
	pop	{r4, r5, r6, pc}		@ done

	.ltorg

@ ----------------------------------------------------------------------------
@ tool_chan_back - r0 = tools block, r1 = channel 0 / 1, r2 = on 0 / 1 (key task, page byte borrowed as 2):
@ the channel's settings of the snapshot through the SCOPE_CHANNEL job. Output: r0 = its status. Keeps
@ r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	tool_chan_back, %function
tool_chan_back:
	push	{r4, lr}
	sub	sp, #8				@ payload
	strb	r1, [sp, #0]			@ channel
	strb	r2, [sp, #1]			@ enabled
	add	r1, r0, r1			@ per channel bytes
	ldrb	r0, [r1, #T_SNAP + 2]		@ V/div step
	strb	r0, [sp, #2]			@ payload
	ldrb	r0, [r1, #T_SNAP + 4]		@ offset
	strb	r0, [sp, #3]			@ payload
	ldrb	r0, [r1, #T_SNAP + 0]		@ coupling
	cmp	r0, #0				@ AC = 0
	it	ne				@ else
	movne	r0, #1				@ DC = 1
	strb	r0, [sp, #4]			@ payload
	ldrb	r0, [r1, #T_SNAP + 6]		@ probe
	strb	r0, [sp, #5]			@ payload
	ldrb	r0, [r1, #T_SNAP + 10]		@ FFT
	cmp	r0, #0				@ off = 0
	it	ne				@ else
	movne	r0, #1				@ on = 1
	strb	r0, [sp, #6]			@ payload
	mov	r0, sp				@ the payload
	bl	job_scope_channel		@ keys, as SCOPE_CHANNEL
	add	sp, #8				@ drop
	pop	{r4, pc}			@ done

	.ltorg

@ ----------------------------------------------------------------------------
@ tool_rfail_post - while the zoom view's run state is pending (T_ZPEND: reported as failure 5) or a
@ restore is pending (T_REST and T_RFAIL): the display task is asked to say what
@ did not go back. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	tool_rfail_post, %function
tool_rfail_post:
	ldr	r0, =V4 + V5_PTR		@ the pointer word
	ldr	r0, [r0]			@ the block
	cmp	r0, #0				@ none?
	beq	9f				@ nothing
	ldrb	r1, [r0, #T_ZPEND]		@ the zoom view's run state not back?
	cmp	r1, #0				@ it is
	beq	1f				@ look at the restore
	movs	r1, #5				@ what failed: the run state
	strb	r1, [r0, #T_RFAIL]		@ for the message
	movs	r1, #0				@ no safety stop belongs to it
	strb	r1, [r0, #T_STOPFAIL]		@ so no second line
	b	2f				@ say it
1:	ldrb	r1, [r0, #T_REST]		@ still pending?
	cmp	r1, #0				@ no
	beq	9f				@ nothing
	ldrb	r1, [r0, #T_RFAIL]		@ something failed?
	cmp	r1, #0				@ no
	beq	9f				@ nothing
2:	movs	r0, #RESTMSG_CODE		@ say it
	b.w	tools_post			@ display queue
9:	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ tool_restore_msg - display task (RESTMSG_CODE): "not restored: <setting>" in the middle of the screen.
@ The state is read as it is now, not as when the code was posted: nothing is drawn once no run state is
@ pending (T_ZPEND cleared, or the run flag reads as wanted) and no restore is pending (T_REST); the
@ "still running" line only while the scope runs. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	tool_restore_msg
	.thumb_func
	.type	tool_restore_msg, %function
tool_restore_msg:
	push	{r4, r5, r6, lr}
	ldr	r0, =V4 + V5_PTR		@ the pointer word
	ldr	r0, [r0]			@ the block
	cmp	r0, #0				@ none?
	beq	9f				@ nothing
	ldrb	r4, [r0, #T_RFAIL]		@ r4 = what failed
	ldrb	r5, [r0, #T_STOPFAIL]		@ r5 = 1: the scope did not stop either
	subs	r4, #1				@ 0..4
	cmp	r4, #4				@ one of the five?
	bhi	9f				@ nothing failed
	ldr	r2, =RAM_BASE			@ settings
	ldrb	r2, [r2, #0x2e]			@ run flag now
	cmp	r2, #0				@ running?
	ite	ne				@ as 0 / 1
	movne	r2, #1				@ running
	moveq	r5, #0				@ stopped: no "still running" line
	ldrb	r1, [r0, #T_ZPEND]		@ a run state pending: wanted + 1
	cmp	r1, #0				@ none?
	beq	1f				@ none: look at the restore
	adds	r3, r2, #1			@ the run flag as the wanted byte counts
	cmp	r1, r3				@ still not as wanted?
	bne	2f				@ yes: say it
1:	ldrb	r1, [r0, #T_REST]		@ a restore still pending?
	cmp	r1, #0				@ no?
	beq	9f				@ nothing left to say
2:	movw	r0, #MSG_BYTES			@ the pixels
	bl	alloc_units_of_32_bytes		@ from the allocator
	mov	r6, r0				@ r6 = buffer
	cmp	r0, #0				@ no memory?
	beq	9f				@ nothing shown
	movs	r0, #60
	movs	r1, #100
	movs	r2, #200
	movs	r3, #16
	bl	trend_region			@ trend.s: cleared region
	movs	r0, #60
	movs	r1, #100
	movs	r2, #200
	ldr	r3, =tool_rfail_texts		@ the texts
	ldr	r3, [r3, r4, lsl #2]		@ of this setting
	movw	r12, #0xFFFF			@ white
	bl	trend_text			@ one line
	bl	trend_flush			@ to the screen
	cmp	r5, #0				@ the stop failed too?
	beq	8f				@ no
	movs	r0, #60				@ the line below: left edge
	movs	r1, #116			@ top
	movs	r2, #200			@ width
	movs	r3, #16				@ height
	bl	trend_region			@ trend.s: cleared region
	movs	r0, #60				@ left edge
	movs	r1, #116			@ top
	movs	r2, #200			@ width
	ldr	r3, =tool_t_running		@ the text
	movw	r12, #0xFFFF			@ white
	bl	trend_text			@ one line
	bl	trend_flush			@ to the screen
8:	mov	r0, r6
	bl	free_units_of_32_bytes		@ back
9:	pop	{r4, r5, r6, pc}		@ done

	.ltorg

	.p2align 2
tool_rfail_texts:
	.word	tool_t_rf1, tool_t_rf2, tool_t_rf3, tool_t_rf4, tool_t_rf5

@ ----------------------------------------------------------------------------
@ tool_trig_back - r0 = tools block (key task, page byte borrowed as 2): trigger source, edge and level of
@ the snapshot into the hardware through the SCOPE_TRIGGER job (the UART scope job changes them); the mode is
@ passed as it is now, trend_scope_restore puts the user's back. Output: r0 = the job's status. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	tool_trig_back, %function
tool_trig_back:
	push	{r4, lr}
	sub	sp, #8				@ payload: source, edge, level (s16), mode
	ldrb	r1, [r0, #S_TSOURCE]		@ source
	strb	r1, [sp, #0]
	ldrb	r1, [r0, #S_TEDGE]		@ edge
	strb	r1, [sp, #1]
	ldrh	r1, [r0, #S_TLEVEL]		@ level
	strh	r1, [sp, #2]
	ldr	r1, =RAM_BASE			@ settings
	ldrb	r1, [r1, #0x17]			@ trigger mode now: no change of it here
	strb	r1, [sp, #4]
	mov	r0, sp				@ the payload
	bl	job_scope_trigger		@ keys, as SCOPE_TRIGGER
	add	sp, #8
	pop	{r4, pc}

	.ltorg

@ ============================================================================
@ open and close (key task)
@ ============================================================================

@ ----------------------------------------------------------------------------
@ tool_entry - r0 = kind. Output: r0 = address of its tool_kinds row. Leaf; changes r1.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	tool_entry, %function
tool_entry:
	movs	r1, #TE_SIZE			@ row size
	muls	r0, r1, r0			@ offset of the row
	ldr	r1, =tool_kinds			@ the table
	add	r0, r0, r1			@ the row
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ tool_open - r0 = kind: opens the tool page from the meter page (1), the scope page or its menu (2 / 9) or
@ the generator page (3). Nothing from another page, when a tool is open, for an unknown kind or without the
@ tools block. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	tool_open
	.thumb_func
	.type	tool_open, %function
tool_open:
	push	{r4, r5, r6, r7, r8, lr}	@ six words: sp stays 8-byte aligned
	mov	r7, r0				@ r7 = kind
	cmp	r7, #TOOL_KINDS			@ known?
	bhs	9f				@ no
	ldr	r5, =V4				@ r5 = variables
	ldrb	r0, [r5, #V4_TR_ON]		@ already open?
	cmp	r0, #0				@ closed
	bne	9f				@ open: nothing
	ldr	r0, [r5, #V5_PTR]		@ the block
	cmp	r0, #0				@ none?
	beq	9f				@ tools are off
	ldr	r4, =UI_PAGE			@ r4 = page byte address
	ldrb	r6, [r4]			@ the page byte
	and	r6, r6, #0x7F			@ r6 = page opened from
	movs	r0, #1				@ origin: meter
	cmp	r6, #1				@ meter page?
	beq	1f				@ yes
	movs	r0, #3				@ origin: generator
	cmp	r6, #3				@ generator page?
	beq	1f				@ yes
	movs	r0, #2				@ origin: scope
	cmp	r6, #2				@ scope page?
	beq	1f				@ yes
	cmp	r6, #9				@ scope menu?
	bne	9f				@ any other page: nothing
1:	strb	r0, [r5, #V4_TR_ORIGIN]		@ where to go back to
	ldr	r0, [r5, #V5_PTR]		@ the block
	ldrb	r0, [r0, #T_ZPEND]		@ the zoom view's run state still not back?
	cbz	r0, 10f				@ it is
	subs	r0, #1				@ the state wanted
	bl	trend_run_set			@ trend.s: tried again
	cmp	r0, #0				@ back now?
	bne	12f				@ no: said, no new tool over it
	ldr	r1, [r5, #V5_PTR]		@ the block (r0 = 0)
	strb	r0, [r1, #T_ZPEND]		@ done with it
10:	ldr	r0, [r5, #V5_PTR]		@ the block
	ldrb	r0, [r0, #T_REST]		@ a restore still pending?
	cbz	r0, 11f				@ no
	ldr	r0, [r5, #V5_PTR]		@ no new tool over the kept snapshot:
	strb	r7, [r0, #T_RKIND]		@ the kind wanted
	movs	r0, #RETRY_CODE			@ restore first, from the top of the key task
	push	{r0, r1}			@ the queue item
	ldr	r0, =KEY_QUEUE			@ key queue
	ldr	r0, [r0]			@ handle
	mov	r1, sp				@ the code
	movs	r2, #0				@ do not wait (full: the key is pressed again)
	bl	queue_send_timeout		@ post
	add	sp, #8				@ drop
	b	9f				@ done
12:	bl	tool_rfail_post			@ "not restored: run/stop"
	b	9f				@ no tool until it is back
11:	ldrb	r0, [r5, #V4_TR_ORIGIN]		@ page opened from
	movs	r1, #0				@ scope: the item bytes return as 0
	movs	r2, #0				@ item
	movs	r3, #0				@ value
	cmp	r0, #2				@ from the scope?
	beq	2f				@ yes
	ldrb	r1, [r4, #1]			@ sub byte of the page
	ldrb	r2, [r4, #2]			@ item byte
	ldrb	r3, [r4, #3]			@ value byte
2:	strb	r1, [r5, #V4_TR_SUB]		@ saved
	strb	r2, [r5, #V4_TR_ITEM]		@ saved
	strb	r3, [r5, #V4_TR_VAL]		@ saved
	strb	r7, [r5, #V5_KIND]		@ the kind
	bl	tool_snap_take			@ the settings before the first change
	ldr	r1, [r5, #V5_PTR]		@ block
	movs	r0, #1				@ saves take them from the snapshot
	strb	r0, [r1, #T_REST]		@ until they are back
	mov	r0, r7				@ kind
	bl	tool_entry			@ its row
	mov	r8, r0				@ r8 = row
	ldr	r0, [r0, #TE_FLAGS]		@ flags
	and	r0, r0, #TKF_GEN		@ generator owner
	ldr	r1, [r5, #V5_PTR]		@ block
	strb	r0, [r1, #T_GENOWN]		@ set or clear
	movs	r0, #0				@ no hardware change owed yet
	strb	r0, [r1, #T_ACT]		@ the open hook may set it
	ldr	r0, =KEY_REPEAT			@ key repeat mask
	ldrh	r0, [r0]			@ as it is
	strh	r0, [r5, #V4_TR_REPEAT]		@ saved
	movs	r0, #0				@ clear the page state
	strb	r0, [r5, #V4_TR_SEEN]		@ no meter frame yet
	strb	r0, [r5, #V4_TR_FRESH]		@ no new number
	strb	r0, [r5, #V4_TR_FROZEN]		@ running
	strb	r0, [r5, #V4_TR_CMD]		@ no command
	strb	r0, [r5, #V4_TR_LINK]		@ link not switched by the tool
	strb	r0, [r5, #V4_TR_NOMEM]		@ no refusal yet in this visit (session numbers repeat)
	ldrb	r1, [r5, #V4_TR_SESSION]	@ session
	adds	r1, #1				@ next one
	uxtb	r1, r1				@ 1..255
	cmp	r1, #0				@ wrapped?
	it	eq				@ 0 is not a session
	moveq	r1, #1				@ so 1
	strb	r1, [r5, #V4_TR_SESSION]	@ store it
	cmp	r6, #9				@ opened from the scope menu?
	bne	3f				@ no
	ldr	r1, =SCOPE_MENU_F		@ scope menu flag
	strb	r0, [r1]			@ closed
3:	strb	r0, [r4, #1]			@ sub byte 0 on the tool page
	strb	r0, [r4, #3]			@ value byte 0
	ldr	r1, =KEY_REPEAT			@ key repeat mask
	strh	r0, [r1]			@ no repeat on the tool page
	mrs	r12, primask			@ the timer stays out: read and store are one step
	cpsid	i				@ held off
	ldrb	r0, [r4]			@ page byte
	and	r0, r0, #0x80			@ keep the low battery bit
	orr	r0, r0, #8			@ page 8
	strb	r0, [r4]			@ the tool page
	msr	primask, r12			@ interrupts as before
	movs	r0, #1				@ open
	strb	r0, [r5, #V4_TR_ON]		@ from here on
	ldrb	r0, [r5, #V4_TR_ORIGIN]		@ page opened from
	ldr	r1, [r8, #TE_OPEN]		@ the kind's open hook
	blx	r1				@ its changes
	bl	send_state_message_sequence	@ page 8: TR_CODE_SYNC
9:	pop	{r4, r5, r6, r7, r8, pc}	@ done

@ ----------------------------------------------------------------------------
@ tool_retry_job - key task (RETRY_CODE, posted by tool_open while a restore is pending): the restore is tried
@ again; when it is done the settings go back and the tool wanted opens, else the message is shown. Keeps
@ r4..r11.
@ ----------------------------------------------------------------------------
	.global	tool_retry_job
	.thumb_func
	.type	tool_retry_job, %function
tool_retry_job:
	push	{r4, lr}
	ldr	r0, =V4				@ the variables
	ldrb	r1, [r0, #V4_TR_ON]		@ a tool open?
	cmp	r1, #0				@ then nothing is pending
	bne	9f				@ done
	ldr	r4, [r0, #V5_PTR]		@ r4 = block
	cmp	r4, #0				@ none?
	beq	9f				@ nothing
	ldrb	r0, [r4, #T_REST]		@ still pending?
	cmp	r0, #0				@ no
	beq	9f				@ nothing
	bl	tool_snap_merge			@ what the user changed since stays
	movs	r0, #TKF_SCOPE			@ only the scope can be pending
	bl	tool_restore_hw			@ again
	cmp	r0, #0				@ done now?
	bne	8f				@ no
	bl	tool_snap_ram			@ the settings bytes back
	movs	r0, #0				@ done with that snapshot
	strb	r0, [r4, #T_SNAPOK]		@ invalid
	strb	r0, [r4, #T_REST]		@ nothing pending
	ldrb	r0, [r4, #T_RKIND]		@ the tool wanted
	pop	{r4, lr}
	b.w	tool_open			@ open it
8:	bl	tool_restore_failed		@ stopped, and what it left is kept
	bl	tool_rfail_post			@ say what is missing
9:	pop	{r4, pc}			@ done

	.ltorg

@ ----------------------------------------------------------------------------
@ tool_end - the part every way out shares: the page is closed, the kind's close hook runs (it stops any DMA
@ off the kind's block), then the display task is told to free the block (the post may wait and let that task
@ run), the hardware and the settings bytes go back to the snapshot. When the hardware does not go back, the
@ scope is stopped and the snapshot stays held (saves use it, the next tool_open tries again). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	tool_end, %function
tool_end:
	push	{r4, r5, r6, lr}		@ work registers
	ldr	r5, =V4				@ r5 = variables
	movs	r0, #0				@ closed
	strb	r0, [r5, #V4_TR_ON]		@ sources stop adding
	ldrb	r0, [r5, #V5_KIND]		@ the kind
	bl	tool_entry			@ its row
	mov	r4, r0				@ r4 = row
	ldr	r0, [r4, #TE_CLOSE]		@ close hook
	blx	r0				@ the kind's own state back
	bl	trend_post			@ the display task frees the block
	ldr	r0, [r4, #TE_FLAGS]		@ flags
	bl	tool_restore_hw			@ hardware back to the snapshot
	cbz	r0, 2f				@ it is
	bl	tool_restore_failed		@ stopped, and what it left is kept
	b	3f				@ the snapshot stays
2:	bl	tool_snap_ram			@ and the settings bytes
	ldr	r0, [r5, #V5_PTR]		@ the block
	cbz	r0, 9f				@ none
	movs	r1, #0				@ done with the snapshot
	strb	r1, [r0, #T_SNAPOK]		@ invalid
	strb	r1, [r0, #T_REST]		@ the settings are back
3:	ldr	r0, [r5, #V5_PTR]		@ the block
	cbz	r0, 9f				@ none
	movs	r1, #0				@ released
	strb	r1, [r0, #T_GENOWN]		@ generator free
	strb	r1, [r0, #T_NOSLEEP]		@ auto shutdown as set
9:	pop	{r4, r5, r6, pc}		@ done

@ ----------------------------------------------------------------------------
@ tool_close - closes the tool page (key task) and repaints the page it was opened from (the scope menu
@ returns to the scope page). The meter link follows that page. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	tool_close
	.thumb_func
	.type	tool_close, %function
tool_close:
	push	{r4, r5, r6, lr}		@ work registers
	ldr	r5, =V4				@ r5 = variables
	bl	tool_end			@ close and restore
	ldrb	r6, [r5, #V4_TR_ORIGIN]		@ r6 = page to go back to
	ldrb	r4, [r5, #V4_TR_LINK]		@ the tool switched the link on?
	bl	tools_box			@ meter box on?
	orrs	r0, r4				@ either needs the link looked at
	beq	1f				@ neither: the link stays as it is
	mov	r0, r6				@ target page
	bl	meter_link_sync			@ on or off as that page needs it
	movs	r0, #0				@ handled
	strb	r0, [r5, #V4_TR_LINK]		@ no longer the tool's
1:	ldr	r4, =UI_PAGE			@ page byte address
	ldrb	r0, [r5, #V4_TR_SUB]		@ saved sub
	strb	r0, [r4, #1]			@ back
	ldrb	r0, [r5, #V4_TR_ITEM]		@ saved item
	strb	r0, [r4, #2]			@ back
	ldrb	r0, [r5, #V4_TR_VAL]		@ saved value
	strb	r0, [r4, #3]			@ back
	ldrh	r0, [r5, #V4_TR_REPEAT]		@ saved key repeat mask
	ldr	r1, =KEY_REPEAT			@ its address
	strh	r0, [r1]			@ back
	mrs	r12, primask			@ the timer stays out: read and store are one step
	cpsid	i				@ held off
	ldrb	r0, [r4]			@ page byte
	and	r0, r0, #0x80			@ keep the low battery bit
	orrs	r0, r6				@ the origin page
	strb	r0, [r4]			@ show it
	msr	primask, r12			@ interrupts as before
	bl	send_state_message_sequence	@ full repaint
	bl	tool_rfail_post			@ over it: a setting that did not go back
	pop	{r4, r5, r6, pc}		@ done

@ ----------------------------------------------------------------------------
@ tool_abandon - the page changed without tool_close: the tool ends and restores; a link it switched on
@ follows the page shown now. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	tool_abandon
	.thumb_func
	.type	tool_abandon, %function
tool_abandon:
	push	{r4, r5, r6, lr}		@ work registers
	ldr	r5, =V4				@ r5 = variables
	bl	tool_end			@ close and restore
	bl	tool_rfail_post			@ a setting that did not go back
	ldrb	r0, [r5, #V4_TR_LINK]		@ the tool switched the link on?
	cbz	r0, 9f				@ no
	movs	r0, #0				@ handled
	strb	r0, [r5, #V4_TR_LINK]		@ no longer the tool's
	ldr	r0, =UI_PAGE			@ the page shown now
	ldrb	r0, [r0]			@ read it
	and	r0, r0, #0x7F			@ without the low battery bit
	bl	meter_link_sync			@ on or off as that page needs it
9:	pop	{r4, r5, r6, pc}		@ done

@ ----------------------------------------------------------------------------
@ tool_key - r0 = key (key task, key_task_dispatch): the open tool's key hook. Output: r0 = 1 consumed, 0 the
@ key goes on. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	tool_key
	.thumb_func
	.type	tool_key, %function
tool_key:
	ldr	r1, =V4				@ the variables
	ldrb	r2, [r1, #V4_TR_ON]		@ a tool open?
	cbnz	r2, 1f				@ yes
	movs	r0, #0				@ not ours
	bx	lr				@ done
1:	push	{r0, lr}			@ the key, and back
	ldrb	r0, [r1, #V5_KIND]		@ the kind
	bl	tool_entry			@ its row
	ldr	r2, [r0, #TE_KEY]		@ key hook
	pop	{r0, r1}			@ the key; r1 = return address
	mov	lr, r1				@ the hook returns to our caller
	bx	r2				@ the hook

@ ----------------------------------------------------------------------------
@ tool_display - r0 = TR_CODE_SYNC or 0 (display task): trend_display frees a closed, earlier or other
@ kind's block and draws the trend view; then the display hook of another kind. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	tool_display
	.thumb_func
	.type	tool_display, %function
tool_display:
	push	{r4, lr}			@ r4 = code
	mov	r4, r0				@ keep it
	bl	zoom_gc				@ zoom.s: free the block of a closed zoom view
	bl	eye_gc				@ eye.s: free the block of a closed eye diagram
	bl	sw_gc				@ sweep.s: free the blocks of a closed Bode / ESR / UART page
	mov	r0, r4				@ the code again
	bl	trend_display			@ free stale blocks; kind 0 draws
	ldr	r1, =V4				@ the variables
	ldrb	r0, [r1, #V4_TR_ON]		@ open?
	cbz	r0, 9f				@ no
	ldrb	r0, [r1, #V5_KIND]		@ the kind
	cbz	r0, 9f				@ trend view: done
	bl	tool_entry			@ its row
	ldr	r1, [r0, #TE_DISPLAY]		@ display hook
	mov	r0, r4				@ the code
	blx	r1				@ draw
	bl	tool_act_post			@ its block there now: the hardware change
9:	pop	{r4, pc}			@ done

@ ----------------------------------------------------------------------------
@ tool_act_post - display task: while T_ACT is 1 and the block of this visit exists (tool_owner), TOOLJOB_CODE
@ goes to the key task (tool_job does the change there). The claim (T_ACT 1 to 2) is made with interrupts off,
@ before the post, because the key task runs at once; a full queue puts it back to 1 for the next frame.
@ Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	tool_act_post, %function
tool_act_post:
	push	{r4, lr}			@ r4 = tools block
	sub	sp, #8				@ [sp] = queue item
	ldr	r4, =V4 + V5_PTR		@ the pointer word
	ldr	r4, [r4]			@ the tools block
	cmp	r4, #0				@ none?
	beq	9f				@ nothing
	mrs	r12, primask			@ the key task must not close meanwhile
	cpsid	i				@ held off
	ldrb	r0, [r4, #T_ACT]		@ owed?
	cmp	r0, #1				@ not yet posted
	bne	1f				@ no
	bl	tool_owner			@ the block of this visit
	cmp	r0, #0				@ none?
	beq	1f				@ nothing is changed
	movs	r0, #2				@ claimed
	strb	r0, [r4, #T_ACT]		@ before the key task can run
	msr	primask, r12			@ interrupts as before
	movs	r0, #TOOLJOB_CODE		@ queue code
	str	r0, [sp]			@ on the stack
	ldr	r0, =KEY_QUEUE			@ key queue
	ldr	r0, [r0]			@ handle
	mov	r1, sp				@ the code
	movs	r2, #0				@ do not wait
	bl	queue_send_timeout		@ post
	cmp	r0, #1				@ sent?
	beq	9f				@ yes
	movs	r0, #1				@ full
	strb	r0, [r4, #T_ACT]		@ next frame again
	b	9f				@ done
1:	msr	primask, r12			@ interrupts as before
9:	add	sp, #8				@ drop
	pop	{r4, pc}			@ done

	.ltorg

	.p2align 2
tool_kinds:	@ {open, close, display, key, flags}, one row per kind TK_*
	.word	trend_open_hook, trend_close_hook, trend_display, trend_key, 0		@ 0 trend view
	.word	zoom_open_hook, zoom_close_hook, zoom_display, zoom_key, 0		@ 1 zoom view
	.word	bode_open_hook, sw_close_hook, bode_display, bode_key, TKF_GEN | TKF_SCOPE	@ 2 Bode plot
	.word	esr_open_hook, sw_close_hook, esr_display, esr_key, TKF_GEN | TKF_SCOPE		@ 3 capacitor ESR
	.word	ua_open_hook, ua_close_hook, ua_display, ua_key, TKF_GEN | TKF_SCOPE		@ 4 UART send
	.word	eye_open_hook, eye_close_hook, eye_display, eye_key, 0			@ 5 eye diagram
tool_kinds_end:
	.if	(tool_kinds_end - tool_kinds) - TOOL_KINDS * TE_SIZE
	.error	"TOOL_KINDS does not match the rows of tool_kinds"
	.endif

@ ============================================================================
@ Tools menu
@ ============================================================================

@ ----------------------------------------------------------------------------
@ tools_post - r0 = display code: into the display queue (waits). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	tools_post			@ also sw_cfg_post (sweep.s)
	.thumb_func
	.type	tools_post, %function
tools_post:
	push	{r0, lr}			@ the code on the stack
	mov	r1, sp				@ its address
	ldr	r0, =DISPLAY_QUEUE		@ the queue
	ldr	r0, [r0]			@ handle
	mov	r2, #0xFFFFFFFF			@ wait
	bl	queue_send_timeout		@ send
	pop	{r0, pc}			@ done

@ ----------------------------------------------------------------------------
@ tools_rows - r0 = category 0..NCATS. Output: r0 = number of rows, r1 = its entries (0 for the
@ categories); the setup category follows the decoder that is on. Leaf; changes r0, r1.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	tools_rows, %function
tools_rows:
	cbnz	r0, 1f				@ a category
	movs	r0, #NCATS			@ the categories themselves
	movs	r1, #0				@ no entries
	bx	lr				@ done
1:	cmp	r0, #CAT_TRIG			@ the trigger setup panel?
	beq.w	qual_rows			@ trigger2.s: the rows of the type that is on
	cmp	r0, #CAT_EYE			@ the eye panel?
	beq.w	eye_menu_rows			@ eye.s: its rows
	cmp	r0, #CAT_SETUP			@ setup?
	bne	2f				@ no
	ldr	r1, =V3 + V3_SERVO		@ decoder on
	ldrb	r1, [r1]			@ read it
	cmp	r1, #D_UART			@ UART
	beq	3f
	cmp	r1, #D_RS485			@ RS-485
	beq	4f
	cmp	r1, #D_MBRTU			@ Modbus RTU
	beq	5f
	cmp	r1, #D_MBASC			@ Modbus ASCII
	beq	6f
	cmp	r1, #D_SWD			@ SWD
	beq	7f
2:	subs	r0, #1				@ index
	ldr	r1, =tool_cats			@ the table
	add	r1, r1, r0, lsl #4		@ 16 bytes each
	ldr	r0, [r1, #4]			@ rows
	ldr	r1, [r1, #8]			@ entries
	bx	lr				@ done
3:	movs	r0, #4				@ rate, frame, line, show
	ldr	r1, =tool_e_s_uart		@ entries
	bx	lr
4:	movs	r0, #5				@ and the input
	ldr	r1, =tool_e_s_uart		@ entries
	bx	lr
5:	movs	r0, #2				@ rate, frame
	ldr	r1, =tool_e_s_rtu		@ entries
	bx	lr
6:	movs	r0, #2				@ rate, frame
	ldr	r1, =tool_e_s_asc		@ entries
	bx	lr
7:	movs	r0, #2				@ turnaround, overrun
	ldr	r1, =tool_e_s_swd		@ entries
	bx	lr

@ ----------------------------------------------------------------------------
@ tools_menu_key - r0 = key (key task, key_task_dispatch). On the scope menu (page 9): opening the item
@ "Tools" starts at the categories; inside it 10 goes back to the categories, 11 / 13 and 12 / 14 move over
@ the rows that exist, 4 steps a setup value back. A key that closes the menu asks for TOOLS.BIN to be
@ written when a saved value changed. Output: r0 = 1 consumed, 0 the key goes on. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	tools_menu_key
	.thumb_func
	.type	tools_menu_key, %function
tools_menu_key:
	push	{r4, r5, r6, lr}		@ work registers
	mov	r4, r0				@ r4 = key
	ldr	r0, =UI_PAGE			@ the page byte
	ldrb	r0, [r0]			@ read it
	and	r0, r0, #0x7F			@ without the low battery bit
	cmp	r0, #9				@ the scope menu?
	bne	80f				@ no
	ldr	r5, =SET_VALUE			@ r5 = cursor byte address
	ldr	r0, =SET_ITEM			@ item byte
	ldrb	r0, [r0]			@ read it
	and	r6, r0, #0xF			@ r6 = item
	ldr	r0, =SET_SUB			@ sub byte
	ldrb	r0, [r0]			@ 0 list, 1 submenu
	cbnz	r0, 2f				@ in a submenu
	cmp	r4, #15				@ enter?
	bne	70f				@ no
	cmp	r6, #MENU_ITEM_TOOLS		@ the Tools item?
	bne	80f				@ no
	movs	r0, #0				@ start at the categories
	ldr	r1, =V4				@ variables
	strb	r0, [r1, #V5_MENU_CAT]		@ category none
	strb	r0, [r5]			@ first row
	b	80f				@ the vendor handler opens it
2:	cmp	r0, #1				@ submenu open?
	bne	70f				@ other state
	cmp	r6, #MENU_ITEM_TOOLS		@ of the Tools item?
	bne	70f				@ no
	ldr	r0, =V4				@ variables
	ldrb	r0, [r0, #V5_MENU_CAT]		@ category shown
	cmp	r4, #10				@ back?
	bne	3f				@ no
	cmp	r0, #0				@ at the categories?
	beq	70f				@ yes: the vendor closes the submenu
	cmp	r0, #CAT_EYE			@ in the eye panel?
	bne	30f				@ no
	bl	eye_menu_back			@ eye.s: back on the row "Eye" of "Measure"
	b	60f				@ repaint
30:	cmp	r0, #CAT_TRIG			@ in the trigger setup panel?
	bne	31f				@ no
	movs	r0, #SWT_SETUP_ROW		@ back on its row
	strb	r0, [r5]			@ cursor
	movs	r0, #CAT_SWT			@ of "SW trigger"
	ldr	r1, =V4				@ variables
	strb	r0, [r1, #V5_MENU_CAT]		@ shown
	b	60f				@ repaint
31:	subs	r0, #1				@ cursor on the category left
	strb	r0, [r5]			@ cursor
	movs	r0, #0				@ categories
	ldr	r1, =V4				@ variables
	strb	r0, [r1, #V5_MENU_CAT]		@ shown
	b	60f				@ repaint
3:	cmp	r4, #11				@ up
	beq	4f				@ move
	cmp	r4, #13				@ up
	beq	4f				@ move
	cmp	r4, #12				@ down
	beq	5f				@ move
	cmp	r4, #14				@ down
	beq	5f				@ move
	cmp	r4, #4				@ step back?
	bne	70f				@ any other key
	cmp	r0, #CAT_SETUP			@ only on a setup panel
	it	ne				@ the setup category
	cmpne	r0, #CAT_TRIG			@ or the trigger setup
	it	ne				@ neither
	cmpne	r0, #CAT_EYE			@ or the eye panel
	bne	80f				@ else the key goes on
	mvn	r0, #0				@ -1
	bl	tools_step			@ step the row under the cursor
	b	60f				@ repaint
4:	ldrb	r0, [r5]			@ cursor
	cmp	r0, #0				@ first row?
	beq	90f				@ stays
	subs	r0, #1				@ up
	strb	r0, [r5]			@ store
	b	60f				@ repaint
5:	bl	tools_rows			@ r0 = rows of the category shown
	ldrb	r1, [r5]			@ cursor
	adds	r1, #1				@ down
	cmp	r1, r0				@ past the last row?
	bhs	90f				@ stays
	strb	r1, [r5]			@ store
60:	movs	r0, #0x14			@ the submenu panel again
	bl	tools_post			@ repaint
	b	90f				@ consumed
70:	cmp	r4, #10				@ a key that closes the menu?
	beq	71f				@ back
	cmp	r4, #1				@ power
	beq	71f				@ yes
	cmp	r4, #17				@ page keys 17..19
	blo	80f				@ no
	cmp	r4, #19				@ up to 19
	bls	71f				@ yes
	cmp	r4, #22				@ main menu
	bne	80f				@ no
71:	ldr	r0, =V4 + V5_PTR		@ the block
	ldr	r0, [r0]			@ read it
	cbz	r0, 80f				@ none
	ldrb	r0, [r0, #T_DIRTY]		@ a saved value changed?
	cbz	r0, 80f				@ no
	movs	r0, #CFG_CODE			@ write TOOLS.BIN
	bl	tools_post			@ display task
80:	movs	r0, #0				@ the key goes on
	pop	{r4, r5, r6, pc}		@ done
90:	movs	r0, #1				@ consumed
	pop	{r4, r5, r6, pc}		@ done

@ ----------------------------------------------------------------------------
@ tools_step - r0 = +1 / -1 (key task): runs the apply function of the row under the cursor. Output: r0 =
@ what it returns (1 repaint, 0 page changed); 1 when the cursor names no row. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	tools_step, %function
tools_step:
	push	{r4, lr}			@ r4 = direction
	mov	r4, r0				@ keep it
	ldr	r0, =V4				@ variables
	ldrb	r0, [r0, #V5_MENU_CAT]		@ category shown
	bl	tools_rows			@ rows, entries
	ldr	r2, =SET_VALUE			@ cursor
	ldrb	r2, [r2]			@ read it
	cmp	r2, r0				@ a row?
	bhs	8f				@ no
	add	r1, r1, r2, lsl #4		@ 16 bytes per entry
	ldr	r1, [r1, #4]			@ apply
	mov	r0, r4				@ direction
	blx	r1				@ run it
	pop	{r4, pc}			@ its result
8:	movs	r0, #1				@ repaint
	pop	{r4, pc}			@ done

@ ----------------------------------------------------------------------------
@ tools_apply - key 15 in the open Tools submenu (ui_keys_66.s): a category opens at its first row, an entry
@ is applied. Output: r0 = 1 the menu is to be repainted, 0 the page changed. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	tools_apply
	.thumb_func
	.type	tools_apply, %function
tools_apply:
	ldr	r1, =V4				@ variables
	ldrb	r0, [r1, #V5_MENU_CAT]		@ category shown
	cbnz	r0, 1f				@ in a category
	ldr	r2, =SET_VALUE			@ cursor
	ldrb	r0, [r2]			@ category row
	cmp	r0, #NCATS			@ a category?
	bhs	2f				@ no: repaint
	adds	r0, #1				@ category number
	strb	r0, [r1, #V5_MENU_CAT]		@ shown
	movs	r0, #0				@ first row
	strb	r0, [r2]			@ cursor
2:	movs	r0, #1				@ repaint
	bx	lr				@ done
1:	movs	r0, #1				@ forwards
	b	tools_step			@ apply the entry

	.ltorg

@ ----------------------------------------------------------------------------
@ tools_panel - the "Tools" submenu (state 9, item 8), rows 0x23 apart from y 0x1e (display task, from
@ draw_panels_by_selector_20001062, ui_pages_73.s). With the item only highlighted the categories are shown.
@ Keeps r4..r11.
@ Frame: [sp] 16 bytes of draw arguments, [sp,#16] 32 bytes of row text.
@ ----------------------------------------------------------------------------
	.global	tools_panel
	.thumb_func
	.type	tools_panel, %function
tools_panel:
	push	{r4, r5, r6, r7, r8, r9, r10, lr}	@ eight words
	sub	sp, #48				@ arguments and text
	ldr	r0, =SET_SUB			@ sub byte
	ldrb	r0, [r0]			@ 0 = only highlighted
	movs	r4, #0xFF			@ r4 = selected row, 0xFF none
	movs	r7, #0				@ r7 = category shown
	cbz	r0, 1f				@ not open
	ldr	r1, =SET_VALUE			@ cursor
	ldrb	r4, [r1]			@ selected row
	ldr	r1, =V4				@ variables
	ldrb	r7, [r1, #V5_MENU_CAT]		@ category
1:	mov	r0, r7				@ category
	bl	tools_rows			@ rows, entries
	mov	r8, r0				@ r8 = rows
	mov	r9, r1				@ r9 = entries
	movs	r5, #0				@ r5 = row
2:	movs	r6, #0				@ r6 = mark
	cmp	r7, #0				@ categories?
	bne	3f				@ no
	ldr	r0, =tool_cats			@ the table
	add	r0, r0, r5, lsl #4		@ row
	ldr	r10, [r0, #0]			@ r10 = title
	b	6f				@ draw
3:	add	r0, r9, r5, lsl #4		@ the entry
	ldr	r10, [r0, #0]			@ r10 = label
	ldr	r1, [r0, #8]			@ mark function
	cbz	r1, 4f				@ never marked
	blx	r1				@ on?
	mov	r6, r0				@ mark
4:	add	r0, r9, r5, lsl #4		@ the entry again
	ldr	r1, [r0, #12]			@ value function
	cbz	r1, 6f				@ no value
	blx	r1				@ r0 = value text
	mov	r2, r0				@ value
	add	r0, sp, #16			@ text buffer
	mov	r1, r10				@ label
	bl	tools_join			@ "label: value"
	add	r10, sp, #16			@ show the joined text
6:	movs	r1, #0				@ not selected
	cmp	r4, r5				@ the cursor row?
	it	eq				@ yes
	moveq	r1, #1				@ selected
	mov	r2, r6				@ mark
	mov	r3, r10				@ text
	movs	r0, #0x23			@ row pitch
	muls	r0, r5, r0			@ offset
	adds	r0, #0x1e			@ y
	movt	r0, #0x70			@ label box width
	bl	menu_row			@ draw the row
	adds	r5, #1				@ next row
	cmp	r5, r8				@ all?
	blo	2b				@ more
	ldr	r2, =tool_t_blind		@ the trigger setup's note
	cmp	r7, #CAT_TRIG			@ trigger setup?
	beq	91f				@ yes
	cmp	r7, #CAT_SETUP			@ setup category?
	bne	9f				@ no
	ldr	r0, =tool_e_setup		@ the meter box rows
	cmp	r9, r0				@ shown?
	bne	9f				@ a decoder's settings: no note
	ldr	r2, =tool_t_grounds		@ "check grounds"
91:	movs	r0, #0x23			@ row pitch
	mul	r1, r0, r8			@ below the last row
	adds	r1, #0x22			@ y
	str	r2, [sp, #0]			@ text
	ldr	r0, =0x200010E4			@ small font
	str	r0, [sp, #4]			@ font
	movw	r0, #0xFFE0			@ yellow
	str	r0, [sp, #8]			@ colour
	movs	r0, #0				@ left aligned
	str	r0, [sp, #12]			@ flags
	movs	r0, #0x7a			@ x
	movs	r2, #0xb4			@ width
	movs	r3, #16				@ height
	bl	draw_wrapped_text_in_box	@ the note
9:	add	sp, #48				@ drop the frame
	pop	{r4, r5, r6, r7, r8, r9, r10, pc}	@ done

@ ----------------------------------------------------------------------------
@ tools_join - r0 = 32-byte buffer, r1 = label, r2 = value: "label: value", cut at 31 characters. Leaf;
@ changes r0..r3, r12.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	tools_join, %function
tools_join:
	add	r12, r0, #31			@ r12 = where the NUL goes at the latest
1:	ldrb	r3, [r1], #1			@ label character
	cbz	r3, 2f				@ end of the label
	cmp	r0, r12				@ full?
	bhs	9f				@ yes
	strb	r3, [r0], #1			@ copy
	b	1b				@ next
2:	adr	r1, tools_sep			@ ": "
3:	ldrb	r3, [r1], #1			@ separator character
	cbz	r3, 4f				@ end
	cmp	r0, r12				@ full?
	bhs	9f				@ yes
	strb	r3, [r0], #1			@ copy
	b	3b				@ next
4:	ldrb	r3, [r2], #1			@ value character
	cbz	r3, 9f				@ end
	cmp	r0, r12				@ full?
	bhs	9f				@ yes
	strb	r3, [r0], #1			@ copy
	b	4b				@ next
9:	movs	r3, #0				@ NUL
	strb	r3, [r0]			@ terminate
	bx	lr				@ done
	.p2align 2
tools_sep:	.asciz	": "
	.p2align 2

@ ----------------------------------------------------------------------------
@ the entries' apply and mark functions
@ ----------------------------------------------------------------------------
@ dec_apply_* - switches the decoder (decode_select, decode.s); dec_mark_* - 1 while it is on.
	.macro	DECODER name, value
	.thumb_func
	.type	apply_\name, %function
apply_\name:
	push	{r4, lr}			@ keep lr
	movs	r0, #\value			@ decoder number
	bl	decode_select			@ on, or off when it is on
	movs	r0, #1				@ repaint
	pop	{r4, pc}			@ done
	.thumb_func
	.type	mark_\name, %function
mark_\name:
	ldr	r0, =V3 + V3_SERVO		@ decoder on
	ldrb	r0, [r0]			@ read it
	subs	r0, #\value			@ zero when it is this one
	clz	r0, r0				@ 32 when zero
	lsrs	r0, r0, #5			@ 1 / 0
	bx	lr				@ done
	.endm

	DECODER	servo, 1
	DECODER	sport, 2
	DECODER	mbus, 3
	DECODER	pb1, 4
	DECODER	pbd, 5
	DECODER	uart, D_UART
	DECODER	rs485, D_RS485
	DECODER	midi, D_MIDI
	DECODER	dmx, D_DMX
	.ltorg
	DECODER	rtu, D_MBRTU
	DECODER	asc, D_MBASC
	DECODER	owire, D_OWIRE
	DECODER	swd, D_SWD
	DECODER	i3c, D_I3C
	.ltorg

@ ----------------------------------------------------------------------------
@ decoder settings: apply_o_* step one setting (r0 = +1 / -1), value_o_* give its text.  A setting is a
@ setup byte (decode.inc O_*) or a field of one: r1 = byte | first bit << 4 | bits << 8 (bits 0: the
@ whole byte, modulo decode_opt_count).
@ ----------------------------------------------------------------------------
	.macro	OPTION name, byte, shift, bits
	.thumb_func
	.type	apply_o_\name, %function
apply_o_\name:
	movw	r1, #(\byte | (\shift << 4) | (\bits << 8))
	b	tools_opt_step
	.endm

	OPTION	rate, O_RATE, 0, 0
	OPTION	frame, O_FRAME, 0, 0
	OPTION	line, O_LINE, 0, 2
	OPTION	show, O_LINE, 2, 1
	OPTION	input, O_INPUT, 0, 0
	OPTION	mrate, O_MRATE, 0, 0
	OPTION	mframe, O_MFRAME, 0, 0
	OPTION	aframe, O_AFRAME, 0, 0
	OPTION	turn, O_SWD, 0, 2
	OPTION	overrun, O_SWD, 2, 1

@ tools_opt_step - r0 = +1 / -1, r1 = the setting: stepped with wrap, marked for TOOLS.BIN, and the bus
@ result of the old setting voided. Output: r0 = 1 (repaint). Keeps r4..r11.
	.thumb_func
	.type	tools_opt_step, %function
tools_opt_step:
	push	{r4, r5, r6, r7, r8, lr}	@ six words
	mov	r4, r0				@ r4 = direction
	and	r5, r1, #15			@ r5 = byte
	ubfx	r6, r1, #4, #4			@ r6 = first bit
	ubfx	r7, r1, #8, #4			@ r7 = bits
	ldr	r0, =V4 + V5_PTR		@ the block
	ldr	r8, [r0]			@ r8 = block
	cmp.w	r8, #0				@ none?
	beq	9f				@ nothing to keep it in
	add	r3, r8, r5			@ the byte
	ldrb	r2, [r3, #T_DEC]		@ stored value
	cmp	r7, #0				@ the whole byte?
	bne	1f				@ no
	ldr	r0, =decode_opt_count		@ values of each setting
	ldrb	r0, [r0, r5]			@ of this one
	add	r2, r2, r4			@ step
	add	r2, r2, r0			@ not below zero
	udiv	r1, r2, r0			@ quotient
	mls	r2, r0, r1, r2			@ remainder
	b	2f
1:	movs	r0, #1				@ mask of the field
	lsls	r0, r7
	subs	r0, #1
	lsr.w	r1, r2, r6			@ the field
	add	r1, r1, r4			@ step
	ands	r1, r0				@ wrap
	lsls	r0, r6				@ mask in place
	bics	r2, r0				@ field cleared
	lsls	r1, r6				@ new field in place
	orrs	r2, r1				@ inserted
2:	strb	r2, [r3, #T_DEC]		@ store
	movs	r0, #0xFF			@ the whole byte is the setting
	cbz	r7, 3f				@ yes
	movs	r0, #1				@ mask of the field
	lsls	r0, r7				@ 1 << bits
	subs	r0, #1				@ mask
	lsls	r0, r6				@ in place
3:	ldrb	r1, [r3, #T_EDIT + 4]		@ user's bits of this body byte
	orrs	r1, r0				@ with this field
	strb	r1, [r3, #T_EDIT + 4]		@ marked for the merge
	movs	r0, #1				@ changed
	strb.w	r0, [r8, #T_DIRTY]		@ to be written
	ldr	r1, =V4				@ variables
	ldrb	r0, [r1, #V4_DC_EPOCH]		@ decode epoch
	adds	r0, #1				@ older results are void
	strb	r0, [r1, #V4_DC_EPOCH]		@ store
9:	movs	r0, #1				@ repaint
	pop	{r4, r5, r6, r7, r8, pc}	@ done

	.macro	VALUE name
	.thumb_func
	.type	value_o_\name, %function
value_o_\name:
	.endm

	VALUE	rate				@ "auto" or the rate
	movs	r0, #O_RATE			@ UART / RS-485 rate
	b	1f
	VALUE	mrate
	movs	r0, #O_MRATE			@ Modbus rate
1:	push	{r4, lr}
	bl	decode_opt			@ 0 auto, n = rate n - 1
	cbz	r0, 2f
	ldr	r1, =dc_rate_names		@ rate texts
	subs	r0, #1
	ldr	r0, [r1, r0, lsl #2]
	pop	{r4, pc}
2:	adr	r0, tools_auto
	pop	{r4, pc}
	.p2align 2
tools_auto:	.asciz	"auto"
	.p2align 2

	VALUE	frame				@ "8N1"
	movs	r0, #O_FRAME
	b	1f
	VALUE	mframe
	movs	r0, #O_MFRAME
	b	1f
	VALUE	aframe
	movs	r0, #O_AFRAME
1:	push	{r4, r5, r6, r7, r8, lr}	@ six words
	bl	decode_opt			@ frame number
	bl	decode_format			@ its format
	mov	r4, r0				@ r4 = format
	ldr	r0, =V4 + V5_PTR		@ the block
	ldr	r5, [r0]			@ r5 = block
	cmp	r5, #0				@ none?
	beq	2f				@ no buffer
	add	r7, r5, #T_TEXT			@ write position
	add	r6, r5, #T_TEXT + 8		@ its end
	mov	r0, r4				@ format
	bl	dl_frame			@ "8N1"
	movs	r0, #0				@ NUL
	strb	r0, [r7]
	add	r0, r5, #T_TEXT			@ the text
	pop	{r4, r5, r6, r7, r8, pc}
2:	adr	r0, tools_none			@ nothing
	pop	{r4, r5, r6, r7, r8, pc}
	.p2align 2
tools_none:	.asciz	""
	.p2align 2

	VALUE	line				@ bit order and polarity
	movs	r0, #O_LINE
	push	{r4, lr}
	bl	decode_opt
	and	r0, r0, #3
	ldr	r1, =tool_v_line
	ldr	r0, [r1, r0, lsl #2]
	pop	{r4, pc}
	VALUE	show				@ hexadecimal or text
	movs	r0, #O_LINE
	push	{r4, lr}
	bl	decode_opt
	ubfx	r0, r0, #2, #1
	ldr	r1, =tool_v_show
	ldr	r0, [r1, r0, lsl #2]
	pop	{r4, pc}
	VALUE	input				@ RS-485 input
	movs	r0, #O_INPUT
	push	{r4, lr}
	bl	decode_opt
	and	r0, r0, #1
	ldr	r1, =tool_v_input
	ldr	r0, [r1, r0, lsl #2]
	pop	{r4, pc}
	VALUE	turn				@ SWD turnaround clocks
	movs	r0, #O_SWD
	push	{r4, lr}
	bl	decode_opt
	and	r0, r0, #3
	ldr	r1, =tool_v_turn
	ldr	r0, [r1, r0, lsl #2]
	pop	{r4, pc}
	VALUE	overrun				@ SWD overrun data phase
	movs	r0, #O_SWD
	push	{r4, lr}
	bl	decode_opt
	ubfx	r0, r0, #2, #1
	ldr	r1, =tool_v_onoff
	ldr	r0, [r1, r0, lsl #2]
	pop	{r4, pc}
	.ltorg

@ apply_trend - opens the trend view. r0 = 0 when the page changed, 1 when it was refused (still the menu).
	.thumb_func
	.type	apply_trend, %function
apply_trend:
	push	{r4, lr}			@ keep lr
	bl	trend_enter			@ open it
apply_opened:
	ldr	r0, =UI_PAGE			@ page byte
	ldrb	r0, [r0]			@ read it
	and	r0, r0, #0x7F			@ without the low battery bit
	subs	r0, #9				@ zero while the menu is still shown
	clz	r0, r0				@ 32 when zero
	lsrs	r0, r0, #5			@ 1 = repaint, 0 = the page changed
	pop	{r4, pc}			@ done

@ apply_zoom - opens the zoom view (zoom.s), same result as apply_trend.
	.thumb_func
	.type	apply_zoom, %function
apply_zoom:
	push	{r4, lr}			@ keep lr, popped by the shared end
	movs	r0, #TK_ZOOM			@ the zoom view
	bl	tool_open			@ open it
	b	apply_opened			@ repaint or not

@ apply_bode / apply_esr / apply_uart_send - open the Bode plot, the ESR page, UART send, same result as
@ apply_trend.
	.thumb_func
	.type	apply_bode, %function
apply_bode:
	push	{r4, lr}			@ keep lr, popped by the shared end
	movs	r0, #TK_BODE			@ Bode plot
	bl	tool_open			@ open it
	b	apply_opened			@ repaint or not

	.thumb_func
	.type	apply_esr, %function
apply_esr:
	push	{r4, lr}			@ keep lr, popped by the shared end
	movs	r0, #TK_ESR			@ capacitor ESR
	bl	tool_open			@ open it
	b	apply_opened			@ repaint or not

	.thumb_func
	.type	apply_uart_send, %function
apply_uart_send:
	push	{r4, lr}			@ keep lr, popped by the shared end
	movs	r0, #TK_UART			@ UART send
	bl	tool_open			@ open it
	b	apply_opened			@ repaint or not

@ apply_box - meter box on / off (meterbox.s).
	.thumb_func
	.type	apply_box, %function
apply_box:
	push	{r4, lr}			@ keep lr
	bl	meterbox_toggle			@ switch it
	movs	r0, #1				@ repaint
	pop	{r4, pc}			@ done

	.ltorg

@ ============================================================================
@ TOOLS.BIN
@ ============================================================================

@ ----------------------------------------------------------------------------
@ tools_cfg_read - r0 = file object, r1 = name, r2 = buffer (word aligned, CFG_BYTES + 1 bytes): r0 = 0 when
@ the file is exactly one image that passes tools_cfg_check, 1 absent or not such an image, 2 not readable
@ (a file system error other than 4 no file / 5 no path). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	tools_cfg_read, %function
tools_cfg_read:
	push	{r4, r5, r6, lr}
	sub	sp, #8				@ [sp] = byte count
	mov	r4, r0				@ r4 = file object
	mov	r5, r2				@ r5 = buffer
	movs	r2, #1				@ open for reading
	bl	file_open			@ open it
	cmp	r0, #0				@ opened?
	beq	1f				@ yes
	subs	r0, #4				@ 4 no file, 5 no path
	cmp	r0, #1				@ one of them?
	bls	8f				@ absent
	b	7f				@ not readable
1:	movs	r0, #0				@ count preset
	str	r0, [sp]			@ nothing read yet
	mov	r0, r4				@ the file
	mov	r1, r5				@ into the buffer
	movs	r2, #CFG_BYTES + 1		@ one byte more than the file may have
	mov	r3, sp				@ the count
	bl	file_read			@ read it
	mov	r6, r0				@ r6 = read result
	mov	r0, r4				@ the file
	bl	file_close			@ close it
	cmp	r6, #0				@ read error?
	bne	7f				@ not readable
	ldr	r0, [sp]			@ bytes read
	cmp	r0, #CFG_BYTES			@ exactly one image?
	bne	8f				@ not valid
	mov	r0, r5				@ the image
	bl	tools_cfg_check			@ magic, sum, values
	b	9f				@ done
7:	movs	r0, #2				@ not readable
	b	9f				@ done
8:	movs	r0, #1				@ not valid
9:	add	sp, #8				@ drop the count
	pop	{r4, r5, r6, pc}		@ done

@ ----------------------------------------------------------------------------
@ tools_cfg_pick - r0 = file object, r1 = tools block: reads TOOLS.BIN into T_IMAGE and TOOLS.BAK into
@ T_VERIFY. Output: r0 = 0 TOOLS.BIN, 1 TOOLS.BAK, 2 neither valid: of two valid ones the later sequence
@ number (header halfword 6, compared as a signed 16-bit difference); r1 = its number (0xFFFF for
@ neither, so the next one is 0); r2 = 1 when one of the two could not be read. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	tools_cfg_pick, %function
tools_cfg_pick:
	push	{r4, r5, r6, r7, r8, lr}	@ six words
	mov	r4, r0				@ r4 = file object
	mov	r5, r1				@ r5 = block
	ldr	r1, =cfg_path			@ TOOLS.BIN
	add	r2, r5, #T_IMAGE		@ its buffer
	bl	tools_cfg_read			@ valid?
	mov	r6, r0				@ r6 = 0 valid
	mov	r0, r4				@ file object
	ldr	r1, =cfg_bak			@ TOOLS.BAK
	add	r2, r5, #T_VERIFY		@ its buffer
	bl	tools_cfg_read			@ valid?
	orr	r8, r0, r6			@ bit 1: one of them not readable
	cmp	r0, #0				@ TOOLS.BAK?
	bne	2f				@ not valid
	cmp	r6, #0				@ TOOLS.BIN?
	bne	1f				@ only TOOLS.BAK
	ldrh	r0, [r5, #T_VERIFY + 6]		@ its number
	ldrh	r1, [r5, #T_IMAGE + 6]		@ TOOLS.BIN's
	subs	r0, r0, r1			@ later by
	sxth	r0, r0				@ across the wrap
	cmp	r0, #0				@ later?
	ble	3f				@ no: TOOLS.BIN
1:	movs	r0, #1				@ TOOLS.BAK
	ldrh	r1, [r5, #T_VERIFY + 6]		@ its number
	b	9f				@ done
2:	cmp	r6, #0				@ TOOLS.BIN?
	beq	3f				@ only TOOLS.BIN
	movs	r0, #2				@ neither
	movw	r1, #0xFFFF			@ the next number is 0
	b	9f				@ done
3:	movs	r0, #0				@ TOOLS.BIN
	ldrh	r1, [r5, #T_IMAGE + 6]		@ its number
9:	ubfx	r2, r8, #1, #1			@ a read error
	pop	{r4, r5, r6, r7, r8, pc}	@ done

@ ----------------------------------------------------------------------------
@ tools_cfg_parse - r0 = image of CFG_BYTES (word aligned): tools_cfg_check, then the values are installed
@ in the tools block. Output: r0 = 0 installed, 1 ignored. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	tools_cfg_parse
	.thumb_func
	.type	tools_cfg_parse, %function
tools_cfg_parse:
	push	{r4, lr}
	mov	r4, r0				@ the image
	bl	tools_cfg_check			@ passes?
	cmp	r0, #0				@ yes
	bne	9f				@ no
	add	r0, r4, #8			@ the body
	ldr	r2, =V4 + V5_PTR		@ the block
	ldr	r2, [r2]			@ read it
	cbz	r2, 8f				@ none
	bl	tools_cfg_install		@ into the block
	movs	r0, #0				@ installed
	pop	{r4, pc}			@ done
8:	movs	r0, #1				@ ignored
9:	pop	{r4, pc}			@ done

@ ----------------------------------------------------------------------------
@ tools_cfg_install - r0 = file body (24 bytes, word aligned), r2 = tools block: the values into the block.
@ Leaf; changes r1, r3.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	tools_cfg_install, %function
tools_cfg_install:
	ldr	r1, [r0, #0]			@ box, three bytes of the Bode / ESR / UART setup
	strb	r1, [r2, #T_BOX]		@ install the box flag
	lsrs	r3, r1, #8			@ the three setup bytes
	str	r3, [r2, #T_TCFG]		@ Bode / ESR / UART setup
	ldr	r1, [r0, #4]			@ setup bytes 0..3
	str	r1, [r2, #T_DEC]		@ decoder setup
	ldr	r1, [r0, #8]			@ setup bytes 4..7
	str	r1, [r2, #T_DEC + 4]		@ decoder setup
	ldr	r1, [r0, #12]			@ trigger setup 0..3
	str	r1, [r2, #Q_CFG]		@ software trigger setup
	ldr	r1, [r0, #16]			@ trigger setup 4..7
	str	r1, [r2, #Q_CFG + 4]		@ software trigger setup
	ldr	r1, [r0, #20]			@ eye setup
	str	r1, [r2, #T_ECFG]		@ eye setup
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ tools_cfg_body - r0 = destination (24 bytes, word aligned), r1 = tools block: the file body of the values
@ the block holds.  Leaf; changes r2, r3.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	tools_cfg_body, %function
tools_cfg_body:
	ldrb	r2, [r1, #T_BOX]		@ meter box on
	ldr	r3, [r1, #T_TCFG]		@ Bode / ESR / UART setup (24 bits)
	orr	r2, r2, r3, lsl #8		@ behind the box byte
	str	r2, [r0, #0]			@ first body word
	ldr	r2, [r1, #T_DEC]		@ setup bytes 0..3
	str	r2, [r0, #4]			@ stored
	ldr	r2, [r1, #T_DEC + 4]		@ setup bytes 4..7
	str	r2, [r0, #8]			@ stored
	ldr	r2, [r1, #Q_CFG]		@ trigger setup 0..3
	str	r2, [r0, #12]			@ stored
	ldr	r2, [r1, #Q_CFG + 4]		@ trigger setup 4..7
	str	r2, [r0, #16]			@ stored
	ldr	r2, [r1, #T_ECFG]		@ eye setup
	str	r2, [r0, #20]			@ last body word
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ tools_cfg_merge - r0 = the newest valid image, r1 = tools block (display task, after a boot that could not
@ read a slot): per bit, the bits marked in T_EDIT (the fields the user set since) come from RAM, every other
@ bit from the image: saved ^ ((saved ^ ram) & edit).  The result is installed in the block.  Interrupts off
@ meanwhile (the key task edits these values).  Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	tools_cfg_merge, %function
tools_cfg_merge:
	push	{r4, r5, r6, lr}		@ work registers
	sub	sp, #24				@ [sp] = the body of RAM
	mov	r4, r0				@ r4 = image
	mov	r5, r1				@ r5 = block
	mrs	r6, primask			@ no edit meanwhile
	cpsid	i				@ held off
	mov	r0, sp				@ destination
	bl	tools_cfg_body			@ RAM as it is now (r1 = block)
	movs	r2, #0				@ body byte
1:	add	r0, r4, r2			@ in the image
	ldrb	r0, [r0, #8]			@ the newest saved value
	mov	r1, sp				@ RAM's body
	ldrb	r1, [r1, r2]			@ its value now
	add	r3, r5, r2			@ in the block
	ldrb	r3, [r3, #T_EDIT]		@ the bits the user set since boot
	eors	r1, r1, r0			@ where RAM and the saved value differ
	ands	r1, r1, r3			@ of the user's fields
	eors	r1, r1, r0			@ those from RAM, the rest as saved
	mov	r3, sp				@ the merged body
	strb	r1, [r3, r2]			@ stored
	adds	r2, #1				@ next byte
	cmp	r2, #24				@ the whole body
	blo	1b				@ more
	mov	r0, sp				@ the merged body
	mov	r2, r5				@ the block
	bl	tools_cfg_install		@ into RAM
	ldr	r1, =V4				@ variables
	ldrb	r0, [r1, #V4_DC_EPOCH]		@ decode epoch
	adds	r0, #1				@ results of the old settings are void
	strb	r0, [r1, #V4_DC_EPOCH]		@ store
	msr	primask, r6			@ interrupts as before
	add	sp, #24				@ drop the body
	pop	{r4, r5, r6, pc}		@ done

@ ----------------------------------------------------------------------------
@ tools_cfg_check - r0 = image of CFG_BYTES (word aligned): magic, version, length, sum and the values.
@ Output: r0 = 0 all pass, 1 not. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	tools_cfg_check, %function
tools_cfg_check:
	ldr	r1, [r0, #0]			@ magic
	ldr	r2, =CFG_MAGIC			@ expected
	cmp	r1, r2				@ same?
	bne	9f				@ no
	ldrh	r1, [r0, #4]			@ version, body length (the halfword behind: sequence)
	movw	r2, #CFG_HEAD			@ expected
	cmp	r1, r2				@ same?
	bne	9f				@ no
	movs	r1, #0				@ sum
	movs	r2, #0				@ index
1:	ldrb	r3, [r0, r2]			@ one byte
	add	r1, r1, r3			@ add
	adds	r2, #1				@ next
	cmp	r2, #CFG_BYTES - 4		@ up to the sum word
	blo	1b				@ more
	ldr	r3, [r0, #CFG_BYTES - 4]	@ stored sum
	cmp	r1, r3				@ same?
	bne	9f				@ no
	ldr	r1, [r0, #8]			@ body: box, three bytes of the Bode / ESR / UART setup
	uxtb	r2, r1				@ the box byte
	cmp	r2, #1				@ box 0 or 1 (every setup value is taken modulo its count)
	bhi	9f				@ no
	movs	r2, #0				@ setup byte
3:	add	r3, r0, r2
	ldrb	r3, [r3, #12]			@ its value
	ldr	r12, =decode_opt_count		@ values of each setting
	ldrb	r12, [r12, r2]			@ of this one
	cmp	r3, r12				@ in range?
	bhs	9f				@ no
	adds	r2, #1
	cmp	r2, #O_COUNT
	blo	3b
	movs	r2, #0				@ trigger setup byte
4:	add	r3, r0, r2
	ldrb	r3, [r3, #20]			@ its value
	ldr	r12, =qual_count		@ values of each setting (trigger2.s)
	ldrb	r12, [r12, r2]			@ of this one
	cmp	r3, r12				@ in range?
	bhs	9f				@ no
	adds	r2, #1
	cmp	r2, #QF_COUNT
	blo	4b
	ldr	r12, [r0, #28]			@ eye setup word: input | scale << 4, rate, value, 0
	and	r2, r12, #15			@ input
	cmp	r2, #2				@ CH1, CH2, CH1 - CH2
	bhi	9f				@ no
	ubfx	r2, r12, #4, #4			@ scale
	cmp	r2, #5				@ six scales
	bhi	9f				@ no
	ubfx	r2, r12, #8, #8			@ rate choice
	cmp	r2, #22				@ auto, 21 rates, value
	bhi	9f				@ no
	lsrs	r2, r12, #16			@ value index, top byte 0
	cmp	r2, #89				@ 10..99
	bhi	9f				@ no
	movs	r0, #0				@ passes
	bx	lr				@ done
9:	movs	r0, #1				@ not valid
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ tool_cfg_drain - key or usb task, first step of save_settings_to_flash (which takes the storage lock for
@ good): unless the drive is shared, the storage lock (recursive) is taken first, so that a write under way
@ has ended; only then does a clear mark count, and the lock is kept. While TOOLS.BIN is marked the display
@ task is asked to write it (the write needs that task's stack) and each attempt is waited for (T_SAVES).
@ Done when the mark is clear with the storage lock taken. A failed attempt is repeated, up to three, within 100 x 10
@ ticks in all; on a forced low battery power off (page byte bit 7) one attempt within 50 x 10 ticks. Not
@ written after that: TOOLS.BIN or TOOLS.BAK, the newer valid one, stays as the last good save left it.
@ Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	tool_cfg_drain
	.thumb_func
	.type	tool_cfg_drain, %function
tool_cfg_drain:
	push	{r4, r5, r6, r7, r8, lr}	@ six words
	sub	sp, #8				@ [sp] = queue item
	ldr	r0, =V4 + V5_PTR		@ the block
	ldr	r4, [r0]			@ r4 = block
	cmp	r4, #0				@ none?
	beq	9f				@ nothing
	ldr	r0, =V				@ USB variables
	ldrb	r0, [r0, #V_HOSTDRV]		@ drive shared with the host?
	cmp	r0, #0				@ yes: nothing can be written
	bne	9f				@ leave
	bl	storage_lock			@ a write under way ends first (it cleared the mark early)
	ldrb	r0, [r4, #T_DIRTY]		@ a change not written?
	cmp	r0, #0				@ no
	beq	9f				@ nothing: the lock is kept
	bl	storage_unlock			@ the display task needs it to write
	ldr	r0, =UI_PAGE			@ the page byte
	ldrb	r0, [r0]			@ bit 7: battery low
	movs	r6, #3				@ r6 = attempts
	movs	r5, #100			@ r5 = turns of all of them together
	cmp	r0, #0x80			@ low battery?
	itt	hs				@ then be quick
	movhs	r6, #1				@ one attempt
	movhs	r5, #50				@ half as long
1:	ldrb	r8, [r4, #T_SAVES]		@ r8 = attempts made so far
	movs	r0, #CFG_CODE			@ write TOOLS.BIN
	str	r0, [sp]			@ item
	ldr	r0, =DISPLAY_QUEUE		@ display queue
	ldr	r0, [r0]			@ handle
	mov	r1, sp				@ item
	movs	r2, #100			@ bounded: power off must not hang
	bl	queue_send_timeout		@ post
2:	ldrb	r0, [r4, #T_DIRTY]		@ taken?
	cmp	r0, #0				@ yes
	beq	3f				@ see it written
	ldrb	r0, [r4, #T_SAVES]		@ that attempt over?
	cmp	r0, r8				@ a new count
	bne	4f				@ over, still marked
	movs	r0, #10				@ ticks
	bl	fn_08041390			@ the display task runs meanwhile
	subs	r5, #1				@ turns left
	bne	2b				@ wait on
	b	9f				@ the time is used up
3:	bl	storage_lock			@ waits for the write under way
	ldrb	r0, [r4, #T_DIRTY]		@ it failed: marked again?
	cmp	r0, #0				@ no
	beq	9f				@ written: the lock is kept
	bl	storage_unlock			@ for the next attempt
4:	subs	r6, #1				@ attempts left
	bne	1b				@ again
9:	add	sp, #8				@ drop
	pop	{r4, r5, r6, r7, r8, pc}	@ done

	.ltorg

@ ----------------------------------------------------------------------------
@ tools_cfg_save - display task (code CFG_CODE): when T_DIRTY is set, writes the one of 2:/Settings/TOOLS.BIN
@ and TOOLS.BAK that is not the newest valid image, with the next sequence number, and reads it back: the
@ newest valid image stays untouched until the new one is complete. The storage lock is held over the whole
@ operation; with the drive shared nothing is read or written and the value stays marked. Output: r0 = 0 saved or nothing to save, 3 drive shared or no block, 5 file
@ error (stays marked). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	tools_cfg_save
	.thumb_func
	.type	tools_cfg_save, %function
tools_cfg_save:
	push	{r4, r5, r6, r7, r8, lr}	@ six words
	sub	sp, #8				@ [sp] = byte count
	ldr	r0, =V4 + V5_PTR		@ the block
	ldr	r5, [r0]			@ r5 = block
	movs	r0, #3				@ no block
	cmp	r5, #0				@ none?
	beq	99f				@ leave
	ldrb	r0, [r5, #T_DIRTY]		@ changed?
	cmp	r0, #0				@ no
	beq	99f				@ r0 = 0
	bl	storage_lock			@ held to 98
	ldr	r0, =V				@ USB variables
	ldrb	r0, [r0, #V_HOSTDRV]		@ drive shared with the host?
	cmp	r0, #0				@ no
	it	ne				@ yes
	movne	r0, #3				@ status 3
	bne	98f				@ nothing written
	strb	r0, [r5, #T_DIRTY]		@ r0 = 0: a later change marks it again
	movw	r0, #0x102c			@ a file object
	bl	alloc_units_of_32_bytes		@ from the allocator
	mov	r6, r0				@ r6 = file object
	cmp	r0, #0				@ no memory?
	beq	95f				@ fail
	mov	r1, r5				@ the block
	bl	tools_cfg_pick			@ the newest valid file stays
	cmp	r2, #0				@ one could not be read?
	bne	94f				@ it may be the newest: nothing is written
	ldrb	r2, [r5, #T_BOOTBAD]		@ was one unreadable at boot?
	cbz	r2, 11f				@ no: RAM holds the newest settings and the edits
	mov	r7, r0				@ which is newest, kept
	mov	r8, r1				@ its number, kept
	cmp	r0, #2				@ neither valid?
	beq	12f				@ nothing to take over
	cmp	r0, #0				@ TOOLS.BIN?
	ite	eq				@ yes
	addeq	r0, r5, #T_IMAGE		@ its image
	addne	r0, r5, #T_VERIFY		@ TOOLS.BAK's
	mov	r1, r5				@ the block
	bl	tools_cfg_merge			@ its values under the edits made since boot
12:	movs	r0, #0				@ RAM is up to date from here on
	strb	r0, [r5, #T_BOOTBAD]		@ cleared
	mov	r0, r7				@ which is newest
	mov	r1, r8				@ its number
11:	cmp	r0, #0				@ TOOLS.BIN is it?
	ite	eq				@ yes
	ldreq	r4, =cfg_bak			@ r4 = write TOOLS.BAK
	ldrne	r4, =cfg_path			@ else TOOLS.BIN
	adds	r8, r1, #1			@ the next sequence number
	add	r7, r5, #T_IMAGE		@ r7 = image
	ldr	r0, =CFG_MAGIC			@ magic
	str	r0, [r7, #0]			@ at 0
	movw	r0, #CFG_HEAD			@ version 1, body length 24
	orr	r0, r0, r8, lsl #16		@ and the number
	str	r0, [r7, #4]			@ at 4
	add	r0, r7, #8			@ the body
	mov	r1, r5				@ from the block
	bl	tools_cfg_body			@ 24 bytes
	movs	r1, #0				@ sum
	movs	r2, #0				@ index
1:	ldrb	r3, [r7, r2]			@ one byte
	add	r1, r1, r3			@ add
	adds	r2, #1				@ next
	cmp	r2, #CFG_BYTES - 4		@ up to the sum word
	blo	1b				@ more
	str	r1, [r7, #CFG_BYTES - 4]	@ the sum
	ldr	r0, =cfg_dir			@ the folder
	bl	dir_create			@ does nothing when it exists
	mov	r0, r6				@ file
	mov	r1, r4				@ name: the older file
	movs	r2, #10				@ write, create / truncate
	bl	file_open			@ open
	cmp	r0, #0				@ error?
	bne	94f				@ fail
	movs	r0, #0				@ count
	str	r0, [sp]			@ preset
	mov	r0, r6				@ file
	mov	r1, r7				@ image
	movs	r2, #CFG_BYTES			@ length
	mov	r3, sp				@ count
	bl	file_write			@ write
	mov	r8, r0				@ r8 = result
	mov	r0, r6				@ file
	bl	file_close			@ close
	cmp	r0, #0				@ close error?
	bne	94f				@ fail
	cmp	r8, #0				@ write error?
	bne	94f				@ fail
	ldr	r0, [sp]			@ bytes written
	cmp	r0, #CFG_BYTES			@ all?
	bne	94f				@ fail
	mov	r0, r6				@ read it back
	mov	r1, r4				@ name
	movs	r2, #1				@ read
	bl	file_open			@ open
	cmp	r0, #0				@ error?
	bne	94f				@ fail
	movs	r0, #0				@ count
	str	r0, [sp]			@ preset
	mov	r0, r6				@ file
	add	r1, r5, #T_VERIFY		@ read-back buffer
	movs	r2, #CFG_BYTES			@ length
	mov	r3, sp				@ count
	bl	file_read			@ read
	mov	r8, r0				@ result
	mov	r0, r6				@ file
	bl	file_close			@ close
	cmp	r8, #0				@ read error?
	bne	94f				@ fail
	ldr	r0, [sp]			@ bytes read
	cmp	r0, #CFG_BYTES			@ all?
	bne	94f				@ fail
	add	r1, r5, #T_VERIFY		@ read back
	movs	r2, #0				@ offset
2:	ldr	r0, [r7, r2]			@ written word
	ldr	r3, [r1, r2]			@ read word
	cmp	r0, r3				@ same?
	bne	94f				@ fail
	adds	r2, #4				@ next word
	cmp	r2, #CFG_BYTES			@ all
	blo	2b				@ more
	mov	r0, r6				@ file object
	bl	free_units_of_32_bytes		@ back
	movs	r0, #0				@ saved
	b	98f				@ unlock
94:	mov	r0, r6				@ file object
	bl	free_units_of_32_bytes		@ back
95:	movs	r0, #1				@ still to be written
	strb	r0, [r5, #T_DIRTY]		@ marked
	movs	r0, #5				@ file error
98:	ldrb	r1, [r5, #T_SAVES]		@ one attempt more
	adds	r1, #1
	strb	r1, [r5, #T_SAVES]		@ tool_cfg_drain waits for it
	bl	storage_unlock			@ keeps r0
99:	add	sp, #8				@ drop the count
	pop	{r4, r5, r6, r7, r8, pc}	@ done

	.ltorg

@ ============================================================================
@ menu tables
@ ============================================================================
	.p2align 2
tool_cats:	@ {title, rows, entries, 0} per category; "Setup" last
	.word	tool_c_serial, 6, tool_e_serial, 0
	.word	tool_c_field, 5, tool_e_field, 0
	.word	tool_c_chip, 4, tool_e_chip, 0
	.word	tool_c_measure, 6, tool_e_measure, 0
	.word	tool_c_swt, 6, qual_e_types, 0
	.word	tool_c_setup, 2, tool_e_setup, 0

tool_e_serial:	@ {label, apply, mark, value}
	.word	tool_t_uart, apply_uart, mark_uart, 0
	.word	tool_t_rs485, apply_rs485, mark_rs485, 0
	.word	tool_t_midi, apply_midi, mark_midi, 0
	.word	tool_t_dmx, apply_dmx, mark_dmx, 0
	.word	tool_t_sport, apply_sport, mark_sport, 0
	.word	tool_t_usend, apply_uart_send, 0, 0
tool_e_field:
	.word	tool_t_rtu, apply_rtu, mark_rtu, 0
	.word	tool_t_asc, apply_asc, mark_asc, 0
	.word	tool_t_mbus, apply_mbus, mark_mbus, 0
	.word	tool_t_pb1, apply_pb1, mark_pb1, 0
	.word	tool_t_pbd, apply_pbd, mark_pbd, 0
tool_e_chip:
	.word	tool_t_owire, apply_owire, mark_owire, 0
	.word	tool_t_swd, apply_swd, mark_swd, 0
	.word	tool_t_i3c, apply_i3c, mark_i3c, 0
	.word	t_servo_pwm, apply_servo, mark_servo, 0
tool_e_s_uart:	@ UART (4 rows), RS-485 (5 rows)
	.word	tool_t_rate, apply_o_rate, 0, value_o_rate
	.word	tool_t_frame, apply_o_frame, 0, value_o_frame
	.word	tool_t_line, apply_o_line, 0, value_o_line
	.word	tool_t_show, apply_o_show, 0, value_o_show
	.word	tool_t_input, apply_o_input, 0, value_o_input
tool_e_s_rtu:
	.word	tool_t_rate, apply_o_mrate, 0, value_o_mrate
	.word	tool_t_frame, apply_o_mframe, 0, value_o_mframe
tool_e_s_asc:
	.word	tool_t_rate, apply_o_mrate, 0, value_o_mrate
	.word	tool_t_frame, apply_o_aframe, 0, value_o_aframe
tool_e_s_swd:
	.word	tool_t_turn, apply_o_turn, 0, value_o_turn
	.word	tool_t_overrun, apply_o_overrun, 0, value_o_overrun
tool_v_line:	.word	tool_w_lsb, tool_w_msb, tool_w_lsbinv, tool_w_msbinv
tool_v_show:	.word	tool_w_hex, tool_w_text
tool_v_input:	.word	tool_w_diff, tool_w_one
tool_v_turn:	.word	tool_w_1, tool_w_2, tool_w_3, tool_w_4
tool_v_onoff:	.word	tool_w_off, tool_w_on
tool_e_measure:
	.word	tool_t_trend, apply_trend, 0, 0
	.word	tool_t_box, apply_box, tools_box, 0
	.word	tool_t_zoom, apply_zoom, 0, 0
	.word	eye_t_eye, apply_eye_menu, 0, 0	@ eye.s: its panel
	.word	tool_t_bode, apply_bode, 0, 0
	.word	tool_t_esr, apply_esr, 0, 0
tool_e_setup:
	.word	tool_t_func, meterbox_function, 0, meterbox_function_name
	.word	tool_t_hold, meterbox_hold, 0, meterbox_hold_text

tool_t_rf1:	.asciz	"not restored: CH1"
tool_t_rf2:	.asciz	"not restored: CH2"
tool_t_rf3:	.asciz	"not restored: trigger"
tool_t_rf4:	.asciz	"not restored: time base"
tool_t_rf5:	.asciz	"not restored: run/stop"	@ the run flag did not get back
tool_t_running:	.asciz	"the scope is still running"	@ the safety stop failed as well
tool_c_serial:	.asciz	"Serial"
tool_c_field:	.asciz	"Field bus"
tool_c_chip:	.asciz	"Chip bus"
tool_c_measure:	.asciz	"Measure"
tool_c_setup:	.asciz	"Setup"
tool_t_sport:	.asciz	"S.Port"
tool_t_usend:	.asciz	"UART send"
tool_t_bode:	.asciz	"Bode"
tool_t_esr:	.asciz	"Cap ESR"
tool_t_mbus:	.asciz	"M-Bus"
tool_t_pb1:	.asciz	"PROFIBUS CH1"
tool_t_pbd:	.asciz	"PROFIBUS CH1-CH2"
tool_t_trend:	.asciz	"Trend view"
tool_t_box:	.asciz	"Meter box"
tool_t_zoom:	.asciz	"Zoom view"
tool_t_func:	.asciz	"Func"
tool_t_hold:	.asciz	"Hold"
tool_t_grounds:	.asciz	"check grounds"
tool_c_swt:	.asciz	"SW trigger"
tool_t_blind:	.asciz	"misses between shots"
tool_t_uart:	.asciz	"UART"
tool_t_rs485:	.asciz	"RS-485"
tool_t_midi:	.asciz	"MIDI"
tool_t_dmx:	.asciz	"DMX512"
tool_t_rtu:	.asciz	"Modbus RTU"
tool_t_asc:	.asciz	"Modbus ASCII"
tool_t_owire:	.asciz	"1-Wire"
tool_t_swd:	.asciz	"SWD"
tool_t_i3c:	.asciz	"I3C SDR"
tool_t_rate:	.asciz	"Rate"
tool_t_frame:	.asciz	"Frame"
tool_t_line:	.asciz	"Line"
tool_t_show:	.asciz	"Show"
tool_t_input:	.asciz	"Input"
tool_t_turn:	.asciz	"Turnaround"
tool_t_overrun:	.asciz	"Overrun"
tool_w_lsb:	.asciz	"LSB"
tool_w_msb:	.asciz	"MSB"
tool_w_lsbinv:	.asciz	"LSB inv"
tool_w_msbinv:	.asciz	"MSB inv"
tool_w_hex:	.asciz	"hex"
tool_w_text:	.asciz	"text"
tool_w_diff:	.asciz	"CH1-CH2"
tool_w_one:	.asciz	"channel"
tool_w_1:	.asciz	"1"
tool_w_2:	.asciz	"2"
tool_w_3:	.asciz	"3"
tool_w_4:	.asciz	"4"
tool_w_off:	.asciz	"off"
tool_w_on:	.asciz	"on"
cfg_path:	.asciz	"2:/Settings/TOOLS.BIN"
cfg_bak:	.asciz	"2:/Settings/TOOLS.BAK"
cfg_dir:	.asciz	"2:/Settings"
	.p2align 2
