@ servo.s - RC servo PWM decoder (oscilloscope menu item "Decode", entry "Servo PWM").
@ Part of the FNIRSI 2C53T firmware rewrite (hand-written Thumb-2 assembly).
@
@ The osc task reads the raw ring of the selected channel (1024 bytes at 0x200006a8 / 0x20000aa8) when
@ an acquisition is complete, and stores the result in V3_S_* (src/parts/reserved_ram.inc); the display
@ task draws it. Widths and periods are whole samples: the spacing per time base index 13..17 is 8,
@ 20, 40, 80, 200 us (time per division / 25). The frame rate is given at indices 15..17, where 1024
@ samples span 41 ms or more.
	.syntax unified
	.arch armv7e-m
	.fpu fpv4-sp-d16
	.thumb

	.include "src/parts/reserved_ram.inc"

	.equ	DECODE_ENTRIES,	6		@ values of the "Decode" submenu

	.section .text.servo,"ax",%progbits
	.p2align 2

@ ----------------------------------------------------------------------------
@ servo_applies - whether a decoded value belongs to what is on screen.
@ Input: none. Output: r0 = 1 when the scope runs (0x20000126 != 0), the trigger mode 0x2000010f is
@ not Single (2), the time base index 0x20000125 is 13..17, XY (0x2000012c) is off and the selected
@ channel 0x2000010e is on in the mode byte 0x2000010c; else 0. Changes r1..r3 and the flags.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	servo_applies, %function
servo_applies:
	movw	r1, #0xf8
	movt	r1, #0x2000
	movs	r0, #0
	ldrb.w	r2, [r1, #0x2e]			@ running
	cmp	r2, #0
	beq.n	.Lsa_out
	ldrb	r2, [r1, #0x17]			@ trigger mode
	cmp	r2, #2
	beq.n	.Lsa_out
	ldrb.w	r2, [r1, #0x2d]			@ time base index
	subs	r2, #13
	cmp	r2, #4
	bhi.n	.Lsa_out
	ldrb.w	r2, [r1, #0x34]			@ XY
	cmp	r2, #0
	bne.n	.Lsa_out
	ldrb	r2, [r1, #0x16]			@ channel
	cmp	r2, #1
	bhi.n	.Lsa_out
	ldrb	r3, [r1, #0x14]			@ mode: bit ch = channel on
	lsrs	r3, r2
	and	r0, r3, #1
.Lsa_out:
	bx	lr
	.size	servo_applies, . - servo_applies

@ ----------------------------------------------------------------------------
@ servo_decode - decodes the first complete pulse of the ring.
@ No parameters, no return value; keeps r4..r11. Called by the osc task (fn_08020e98, scope_acq_43.s)
@ right after fn_080242ec on a complete acquisition (0x20000ea8 == 1, before the next ring read is
@ requested). Does nothing while V3_SERVO is off. When servo_applies is 0, or max - min of the ring is
@ below 12 counts, or there is no pulse that starts after a low and ends, or its width is outside
@ 500..2500 us: V3_S_OK = 0. Levels: threshold (min + max) / 2, hysteresis an eighth of (max - min)
@ (high above threshold + (max - min) / 16, low below threshold - (max - min) / 16).
@ Else stores the width, the spacing, the position (width - 1500) / 5 rounded and limited to
@ -100..+100, min / max width since switched on, and the rate in 0.1 Hz when the time base index is
@ at least 15 and a next pulse starts (V3_S_OK = 2; else rate 0, V3_S_OK = 1), and V3_S_KEY =
@ 2 * time base index + channel of the ring decoded. V3_S_OK is written last.
@ ----------------------------------------------------------------------------
	.p2align 2
	.global	servo_decode
	.thumb_func
	.type	servo_decode, %function
servo_decode:
	push.w	{r4, r5, r6, r7, r8, r9, r10, lr}
	movw	r4, #(V3 & 0xffff)
	movt	r4, #(V3 >> 16)			@ r4 = V3
	ldrb.w	r0, [r4, #V3_SERVO]
	cmp	r0, #1				@ 1 = servo PWM (2..5: decode.s)
	bne.w	.Lsd_out
	bl	servo_applies
	cmp	r0, #0
	beq.w	.Lsd_none
	movw	r1, #0xf8
	movt	r1, #0x2000
	ldrb	r0, [r1, #0x16]
	addw	r5, r1, #0x5b0
	add.w	r5, r5, r0, lsl #10		@ r5 = ring of the channel
	ldrb.w	r10, [r1, #0x2d]		@ r10 = time base index
	movs	r0, #0				@ index
	movs	r6, #255			@ min
	movs	r7, #0				@ max
.Lsd_range:
	ldrb	r1, [r5, r0]
	cmp	r1, r6
	it	lo
	movlo	r6, r1
	cmp	r1, r7
	it	hi
	movhi	r7, r1
	adds	r0, #1
	cmp.w	r0, #1024
	blo.n	.Lsd_range
	subs	r1, r7, r6			@ r1 = max - min
	cmp	r1, #12
	blt.w	.Lsd_none
	adds	r6, r6, r7
	lsrs	r6, r6, #1			@ threshold
	lsrs	r1, r1, #4
	adds	r7, r6, r1			@ r7 = upper level
	subs	r6, r6, r1			@ r6 = lower level

	movs	r0, #0				@ index
	movs	r2, #0				@ 0 want low, 1 want rise, 2 want fall, 3 want next rise, 4 done
	movs	r3, #0				@ rise
	mov.w	r8, #0				@ fall
	mov.w	r9, #0				@ next rise
.Lsd_scan:
	ldrb	r1, [r5, r0]
	tst.w	r2, #1				@ odd states wait for a high sample
	bne.n	.Lsd_high
	cmp	r1, r6
	bhs.n	.Lsd_step
	cmp	r2, #2
	it	eq
	moveq	r8, r0
	adds	r2, #1
	b.n	.Lsd_step
.Lsd_high:
	cmp	r1, r7
	bls.n	.Lsd_step
	cmp	r2, #1
	ite	eq
	moveq	r3, r0
	movne	r9, r0
	adds	r2, #1
.Lsd_step:
	adds	r0, #1
	cmp	r2, #4
	beq.n	.Lsd_scanned
	cmp.w	r0, #1024
	blo.n	.Lsd_scan
.Lsd_scanned:
	cmp	r2, #3
	blo.w	.Lsd_none
	sub.w	r0, r10, #13
	adr.w	r1, .Lsd_spacing
	ldrh.w	r5, [r1, r0, lsl #1]		@ r5 = spacing in us
	sub.w	r6, r8, r3
	muls	r6, r5, r6			@ r6 = width in us
	cmp.w	r6, #500
	blo.w	.Lsd_none
	movw	r0, #2500
	cmp	r6, r0
	bhi.w	.Lsd_none

	movs	r7, #1				@ r7 = V3_S_OK
	movs	r1, #0				@ r1 = rate
	cmp.w	r10, #15
	blo.n	.Lsd_rated
	cmp	r2, #4
	bne.n	.Lsd_rated
	sub.w	r0, r9, r3
	muls	r0, r5, r0			@ period in us
	movw	r1, #0x9680
	movt	r1, #0x98			@ 10000000
	add.w	r1, r1, r0, lsr #1
	udiv	r1, r1, r0			@ 0.1 Hz
	movs	r7, #2
.Lsd_rated:
	subw	r0, r6, #1500
	cmp	r0, #0
	ite	ge
	addge	r0, #2
	sublt	r0, #2
	movs	r2, #5
	sdiv	r0, r0, r2			@ position
	cmp	r0, #100
	it	gt
	movgt	r0, #100
	cmn.w	r0, #100
	it	lt
	mvnlt	r0, #99
	strh.w	r6, [r4, #V3_S_WID]
	strh.w	r5, [r4, #V3_S_RES]
	strh.w	r1, [r4, #V3_S_RATE]
	strh.w	r0, [r4, #V3_S_POS]
	ldrh.w	r0, [r4, #V3_S_MIN]
	ldrh.w	r1, [r4, #V3_S_MAX]
	cmp	r1, #0				@ first value since switched on
	it	eq
	moveq	r0, r6
	cmp	r6, r0
	it	lo
	movlo	r0, r6
	cmp	r6, r1
	it	hi
	movhi	r1, r6
	strh.w	r0, [r4, #V3_S_MIN]
	strh.w	r1, [r4, #V3_S_MAX]
	movw	r1, #0xf8
	movt	r1, #0x2000
	ldrb	r0, [r1, #0x16]			@ channel
	add.w	r0, r0, r10, lsl #1
	strb.w	r0, [r4, #V3_S_KEY]		@ 2 * time base index + channel
	strb.w	r7, [r4, #V3_S_OK]
	b.n	.Lsd_out
.Lsd_none:
	movs	r0, #0
	strb.w	r0, [r4, #V3_S_OK]
.Lsd_out:
	pop.w	{r4, r5, r6, r7, r8, r9, r10, pc}
	.p2align 2
.Lsd_spacing:
	.short	8, 20, 40, 80, 200		@ us per sample, time base index 13..17
	.size	servo_decode, . - servo_decode

@ ----------------------------------------------------------------------------
@ servo_toggle - switches the servo PWM decoder on or off (menu apply). Switching on clears the
@ result and the min / max widths and switches a bus decoder off (decode_select, decode.s). No
@ parameters, no return value; changes r0..r2.
@ ----------------------------------------------------------------------------
	.p2align 2
	.global	servo_toggle
	.thumb_func
	.type	servo_toggle, %function
servo_toggle:
	movs	r0, #1
	b.w	decode_select
	.size	servo_toggle, . - servo_toggle

@ ----------------------------------------------------------------------------
@ servo_line - draws the result, at the top right of the trace area (x 0xa8..0x133, y 0x1a..0x49;
@ the cursor list ends at x 0xa3), in white, font 0x200010e4:
@   "SERVO 1520us +-40us"   width and sample spacing, or "SERVO --"
@   "+4 50.0Hz"             position, and the rate when known (line absent without a width)
@   "min 1480us max 1520us" once a width was seen since switched on
@ No parameters, no return value; keeps r4..r11. Called by draw_waveform_display
@ (draw_waveform_display_p6.inc .L0801bf8a). Does nothing while V3_SERVO is off; clears V3_S_OK first
@ when servo_applies is 0. The result is read until two reads agree (the writer has the higher
@ priority); it is drawn as "--" (min / max kept) when its V3_S_KEY names another channel or time
@ base than the current ones, so a switch never shows the old width as current.
@ ----------------------------------------------------------------------------
	.p2align 2
	.global	servo_line
	.thumb_func
	.type	servo_line, %function
servo_line:
	push.w	{r4, r5, r8, r9, r10, r11, lr}
	sub	sp, #0x14
	movw	r4, #(V3 & 0xffff)
	movt	r4, #(V3 >> 16)
	ldrb.w	r0, [r4, #V3_SERVO]
	cmp	r0, #1
	bne.w	.Lsl_out
	bl	servo_applies
	cmp	r0, #0
	it	eq
	strbeq.w	r0, [r4, #V3_S_OK]
	add.w	r5, r4, #V3_S_OK
.Lsl_read:
	ldm.w	r5, {r8, r9, r10, r11}		@ OK | width, spacing | rate, position | min, max
	ldm.w	r5, {r0, r1, r2, r3}
	cmp	r0, r8
	it	eq
	cmpeq	r1, r9
	it	eq
	cmpeq	r2, r10
	it	eq
	cmpeq	r3, r11
	bne.n	.Lsl_read
	bl	servo_applies			@ r1 = 0x200000f8 when it returns 1
	cmp	r0, #0
	beq.n	.Lsl_stale
	ldrb	r2, [r1, #0x16]			@ channel
	ldrb.w	r3, [r1, #0x2d]			@ time base index
	add.w	r2, r2, r3, lsl #1
	ubfx	r3, r11, #16, #8		@ V3_S_KEY of the result read
	cmp	r2, r3
	beq.n	.Lsl_shown
.Lsl_stale:
	bic	r8, r8, #0xff			@ decoded for another channel or time base: "--"
.Lsl_shown:

	movw	r0, #0x8360
	movt	r0, #0x2000
	tst.w	r8, #0xff
	beq.n	.Lsl_dashes
	movw	r1, #:lower16:t_servo_width
	movt	r1, #:upper16:t_servo_width
	lsr.w	r2, r8, #16
	uxth.w	r3, r9
	b.n	.Lsl_first
.Lsl_dashes:
	movw	r1, #:lower16:t_servo_none
	movt	r1, #:upper16:t_servo_none
.Lsl_first:
	bl	format_to_buffer_080073b4
	movs	r0, #0x1a
	bl	.Lsl_text

	tst.w	r8, #0xff
	beq.n	.Lsl_range
	sxth.w	r3, r10				@ position
	movw	r2, #:lower16:t_servo_plus
	movt	r2, #:upper16:t_servo_plus
	cmp	r3, #0
	it	le
	addle	r2, #1				@ the empty string: no "+"
	movw	r1, #:lower16:t_servo_pos
	movt	r1, #:upper16:t_servo_pos
	uxtb.w	r0, r8
	cmp	r0, #2
	bne.n	.Lsl_second
	lsr.w	r0, r9, #16			@ rate in 0.1 Hz
	movs	r1, #10
	udiv	r12, r0, r1
	mls	r0, r12, r1, r0
	str	r12, [sp, #0]
	str	r0, [sp, #4]
	movw	r1, #:lower16:t_servo_rate
	movt	r1, #:upper16:t_servo_rate
.Lsl_second:
	movw	r0, #0x8360
	movt	r0, #0x2000
	bl	format_to_buffer_080073b4
	movs	r0, #0x2a
	bl	.Lsl_text

.Lsl_range:
	uxth.w	r3, r11				@ max
	cmp	r3, #0
	beq.n	.Lsl_out
	movw	r0, #0x8360
	movt	r0, #0x2000
	movw	r1, #:lower16:t_servo_range
	movt	r1, #:upper16:t_servo_range
	lsr.w	r2, r10, #16			@ min
	bl	format_to_buffer_080073b4
	movs	r0, #0x3a
	bl	.Lsl_text
.Lsl_out:
	add	sp, #0x14
	pop.w	{r4, r5, r8, r9, r10, r11, pc}

@ draws the text in 0x20008360 at (0xa8, r0, 0x8c, 0x10), colour 0xffff, flag 0.
.Lsl_text:
	push	{r4, lr}
	sub	sp, #0x10
	mov	r4, r0
	movw	r0, #0x8360
	movt	r0, #0x2000
	movw	r1, #0x10e4
	movt	r1, #0x2000
	movw	r2, #0xffff
	movs	r3, #0
	str	r0, [sp, #0]
	str	r1, [sp, #4]
	str	r2, [sp, #8]
	str	r3, [sp, #12]
	movs	r0, #0xa8
	mov	r1, r4
	movs	r2, #0x8c
	movs	r3, #0x10
	bl	draw_wrapped_text_in_box
	add	sp, #0x10
	pop	{r4, pc}
	.size	servo_line, . - servo_line

@ ----------------------------------------------------------------------------
@ servo_panel - the "Decode" submenu (state 9, item 8), six rows 0x23 apart from y 0x1e: values
@ 0 "Servo PWM", 1 "S.Port", 2 "M-Bus", 3 "PROFIBUS CH1", 4 "PROFIBUS CH1-CH2" (src/decode.s),
@ each marked when on, and 5 "Trend view" (src/trend.s). The row of the value is selected while the
@ submenu is open. No parameters, no return value. Called by draw_panels_by_selector_20001062
@ (ui_pages_73.s).
@ ----------------------------------------------------------------------------
	.p2align 2
	.global	servo_panel
	.thumb_func
	.type	servo_panel, %function
servo_panel:
	push	{r4, r5, r6, lr}
	ldr	r0, =0x20001061			@ sub, item, value bytes
	movs	r4, #0xFF			@ r4 = selected value, 0xFF none
	ldrb	r1, [r0]
	cbz	r1, 1f
	ldrb	r4, [r0, #2]
1:	ldr	r0, =V3 + V3_SERVO
	ldrb	r6, [r0]			@ r6 = decoder on
	movs	r5, #0				@ r5 = row
2:	movs	r1, #0
	cmp	r4, r5
	it	eq
	moveq	r1, #1
	movs	r2, #0
	cmp	r5, #DECODE_ENTRIES - 1		@ Trend view has no mark
	beq	3f
	adds	r0, r5, #1
	cmp	r6, r0
	it	eq
	moveq	r2, #1
3:	ldr	r3, =decode_labels
	ldr	r3, [r3, r5, lsl #2]
	movs	r0, #0x23
	muls	r0, r5, r0
	adds	r0, #0x1e
	movt	r0, #0x70			@ label box width
	bl	menu_row
	adds	r5, #1
	cmp	r5, #DECODE_ENTRIES
	blo	2b
	pop	{r4, r5, r6, pc}
	.size	servo_panel, . - servo_panel

@ ----------------------------------------------------------------------------
@ decode_apply - key 15 in the open Decode submenu (ui_keys_66.s): runs the entry of the value
@ 0x20001063 through the table decode_entries. Output: r0 = 1 the menu is to be repainted, 0 the
@ page changed (or the value has no entry). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.p2align 2
	.global	decode_apply
	.thumb_func
	.type	decode_apply, %function
decode_apply:
	ldr	r0, =0x20001063
	ldrb	r0, [r0]
	cmp	r0, #DECODE_ENTRIES
	bhs	1f
	ldr	r1, =decode_entries
	ldr	r1, [r1, r0, lsl #2]
	bx	r1
1:	movs	r0, #0
	bx	lr

	.thumb_func
	.type	dec_servo, %function
dec_servo:
	push	{r4, lr}
	bl	servo_toggle
	movs	r0, #1
	pop	{r4, pc}

	.thumb_func
	.type	dec_sport, %function
dec_sport:
	movs	r0, #2
	b	dec_bus
	.thumb_func
	.type	dec_mbus, %function
dec_mbus:
	movs	r0, #3
	b	dec_bus
	.thumb_func
	.type	dec_pb1, %function
dec_pb1:
	movs	r0, #4
	b	dec_bus
	.thumb_func
	.type	dec_pbd, %function
dec_pbd:
	movs	r0, #5
	.thumb_func
dec_bus:
	push	{r4, lr}
	bl	decode_select
	movs	r0, #1
	pop	{r4, pc}

	.thumb_func
	.type	dec_trend, %function
dec_trend:
	push	{r4, lr}
	bl	trend_enter
	movs	r0, #0
	pop	{r4, pc}

	.p2align 2
decode_entries:				@ one function per value, DECODE_ENTRIES of them
	.word	dec_servo, dec_sport, dec_mbus, dec_pb1, dec_pbd, dec_trend
decode_labels:				@ the panel's row texts, by value
	.word	t_servo_pwm, dec_t_sport, dec_t_mbus, dec_t_pb1, dec_t_pbd, dec_t_trend
	.ltorg
dec_t_sport:	.asciz	"S.Port"
dec_t_mbus:	.asciz	"M-Bus"
dec_t_pb1:	.asciz	"PROFIBUS CH1"
dec_t_pbd:	.asciz	"PROFIBUS CH1-CH2"
dec_t_trend:	.asciz	"Trend view"
	.p2align 2
