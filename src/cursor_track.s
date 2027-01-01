@ cursor_track.s - scope cursor tracking (the "Track" entry of the Cursors submenu) and the menu
@ row of the submenu entries added by this rewrite.
@ Part of the FNIRSI 2C53T firmware rewrite (hand-written Thumb-2 assembly).
@
@ The switch is the byte V3 + V3_TRACK (src/parts/reserved_ram.inc; not saved, 0 at power-on). It acts
@ only while bit 0 of byte 0x20000332 (X1 / X2 on) is set. It never writes 0x20000332: the cursor keys
@ compare that byte with exactly 1 / 2 / 3, and with 1 they keep moving X1 and X2.
	.syntax unified
	.arch armv7e-m
	.fpu fpv4-sp-d16
	.thumb

	.include "src/parts/reserved_ram.inc"

	.section .text.cursor_track,"ax",%progbits
	.p2align 2

@ ----------------------------------------------------------------------------
@ cursor_bits - the cursor lines and readouts that are shown.
@ Input: none. Output: r0 = byte 0x20000332, with bit 1 (Y1 / Y2) also set when V3_TRACK is on and
@ bit 0 is set. Called by draw_waveform_display (draw_waveform_display_p6.inc) and fn_08025fc0
@ (measure_32.s) in place of their `ldrb.w r0` of that byte. Keeps every register but r0 and lr;
@ changes the flags. Uses 4 bytes of stack.
@ ----------------------------------------------------------------------------
	.global	cursor_bits
	.thumb_func
	.type	cursor_bits, %function
cursor_bits:
	push	{r1}
	movw	r1, #0x332
	movt	r1, #0x2000
	ldrb	r0, [r1]
	lsls	r1, r0, #31
	beq.n	.Lcb_out
	movw	r1, #((V3 + V3_TRACK) & 0xffff)
	movt	r1, #((V3 + V3_TRACK) >> 16)
	ldrb	r1, [r1]
	cmp	r1, #0
	it	ne
	orrne	r0, r0, #2
.Lcb_out:
	pop	{r1}
	bx	lr
	.size	cursor_bits, . - cursor_bits

@ ----------------------------------------------------------------------------
@ cursor_track - puts Y1 / Y2 on the trace of the selected channel at X1 / X2.
@ No parameters, no return value; keeps r4..r11. Called by the osc task (fn_08020e98,
@ parts/fn_08020e98_p2.inc .L080224b2) after the measurements of a pass and before the redraw post.
@ Returns at once unless V3_TRACK is on, bit 0 of 0x20000332 is set and XY (0x2000012c) is off.
@ Channel ch = byte 0x2000010e, tracked only when it lies in the range draw_waveform_display draws:
@ high nibble <= ch < low nibble of byte 0x2000010d (running, 0x20000126 != 0) or 0x20000eb7
@ (stopped). Sample index of a cursor at screen x = X + 0x9f, as the trace is drawn
@ (draw_waveform_display_p6.inc):
@  - running, or stopped with the 64-bit value at 0x20000f00 < 1000: sample i is drawn at column
@    i + 9, so i = X + 150, valid from halfword 0x20000eac for halfword 0x20000eae samples;
@  - stopped with f00 >= 1000: sample i is drawn at column trunc(i / k + start + 9), k = f00 / 1000 *
@    scale (byte 0x20000efc, 1 when the pointer word 0x20000ef4 + 4 ch is 0); the first sample of the
@    cursor's column is taken, valid below min(mult * (f00 * count / 1000), 301 - [0x20000ed8]).
@ Inside that range Y = sample - 0x80, limited to -100..+100, is stored to 0x2000032e (X1) and
@ 0x20000330 (X2); outside it the Y value is left as it is. Then fn_08025fc0 recomputes the readouts.
@ Fewer than 2 samples draw nothing and move nothing.
@ ----------------------------------------------------------------------------
	.p2align 2
	.global	cursor_track
	.thumb_func
	.type	cursor_track, %function
cursor_track:
	push	{r4, r5, r6, r7, r8, lr}
	movw	r0, #((V3 + V3_TRACK) & 0xffff)
	movt	r0, #((V3 + V3_TRACK) >> 16)
	ldrb	r0, [r0]
	cmp	r0, #0
	beq.w	.Lct_out
	movw	r4, #0xf8
	movt	r4, #0x2000			@ r4 = 0x200000f8
	ldrb.w	r0, [r4, #0x23a]
	lsls	r0, r0, #31
	beq.w	.Lct_out
	ldrb.w	r0, [r4, #0x34]			@ XY
	cmp	r0, #0
	bne.w	.Lct_out
	ldrb	r5, [r4, #0x16]			@ r5 = ch
	cmp	r5, #1
	bhi.w	.Lct_readout
	ldrb.w	r2, [r4, #0x2e]			@ running
	ldrb	r1, [r4, #0x15]
	cmp	r2, #0
	it	eq
	ldrbeq.w	r1, [r4, #0xdbf]
	lsrs	r0, r1, #4
	cmp	r5, r0
	blo.w	.Lct_readout
	and	r1, r1, #0xf
	cmp	r5, r1
	bhs.w	.Lct_readout
	ldrh.w	r7, [r4, #0xdb6]		@ count
	cmp	r7, #2
	blo.w	.Lct_readout
	ldrh.w	r6, [r4, #0xdb4]		@ start
	cmp	r2, #0
	bne.w	.Lct_direct
	ldr.w	r0, [r4, #0xe08]		@ f00 low
	ldr.w	r1, [r4, #0xe0c]		@ f00 high
	cmp	r1, #0
	bne.n	.Lct_scaled
	cmp.w	r0, #1000
	blo.w	.Lct_direct

.Lct_scaled:
	umull	r0, r2, r0, r7			@ f00 * count
	mla	r1, r1, r7, r2
	mov.w	r2, #1000
	movs	r3, #0
	bl	divide_u64			@ r0:r1 = f00 * count / 1000
	add.w	r2, r4, r5, lsl #2
	ldr.w	r2, [r2, #0xdfc]		@ pointer word of ch
	ldrb.w	r8, [r4, #0xe04]		@ scale
	cmp	r2, #0
	it	eq
	moveq.w	r8, #1
	umull	r0, r2, r0, r8			@ r2:r0 = mult * quotient
	mla	r2, r1, r8, r2
	ldrh.w	r3, [r4, #0xde0]
	movw	r7, #0x12d
	subs	r7, r7, r3			@ r7 = 301 - [0x20000ed8]
	ble.w	.Lct_readout
	cmp	r2, #0
	bne.n	.Lct_bounded
	cmp	r0, r7
	it	lo
	movlo	r7, r0
.Lct_bounded:
	cmp	r7, #2
	blo.w	.Lct_readout
	ldr.w	r0, [r4, #0xe08]
	ldr.w	r1, [r4, #0xe0c]
	bl	u64_to_float			@ no call after this one until the cursors are done
	vmov	s4, r0
	movs	r0, #0
	movt	r0, #0x447a			@ 1000.0f
	vmov	s6, r0
	vdiv.f32	s4, s4, s6
	vmov	s6, r8
	vcvt.f32.u32	s6, s6
	vmul.f32	s4, s4, s6			@ s4 = k
	vmov.f32	s6, #1.0
	vcmp.f32	s4, s6
	vmrs	APSR_nzcv, fpscr
	blt.w	.Lct_readout
	vmov	s8, r6
	vcvt.f32.u32	s8, s8			@ s8 = start
	mov	r3, r6				@ r3 = start
	movs	r6, #0				@ scaled: samples 0 .. r7 - 1
	movs	r2, #1				@ r2 = scaled
	b.n	.Lct_cursors

.Lct_direct:
	add	r7, r6				@ end = start + count
	movw	r0, #0x12d
	cmp	r7, r0
	it	hi
	movhi	r7, r0
	movs	r2, #0

.Lct_cursors:
	movw	r0, #0x12d
	mla	r5, r5, r0, r4
	addw	r5, r5, #0x356			@ r5 = display samples of ch
	mov.w	r8, #0				@ 0: X1 / Y1, 2: X2 / Y2
.Lct_one:
	add.w	r0, r4, r8
	ldrsh.w	r0, [r0, #0x232]
	adds	r0, #150			@ r0 = X + 150
	cmp	r2, #0
	beq.n	.Lct_have
	subs	r1, r0, r3			@ r1 = n = X + 150 - start
	blt.n	.Lct_next
	vmov	s0, r1
	vcvt.f32.s32	s0, s0
	vmul.f32	s0, s0, s4			@ n * k
	movs	r0, #0
	movt	r0, #0x4400			@ 512.0f
	vmov	s2, r0
	vcmp.f32	s0, s2
	vmrs	APSR_nzcv, fpscr
	bge.n	.Lct_next			@ past the 301 samples
	vcvt.s32.f32	s0, s0
	vmov	r12, s0				@ r12 = i
	add	r1, r3
	adds	r1, #9				@ r1 = wanted column
.Lct_up:
	mov	r0, r12
	bl	.Lct_column
	cmp	r0, r1
	bge.n	.Lct_down
	add.w	r12, r12, #1
	b.n	.Lct_up
.Lct_down:
	cmp.w	r12, #0
	beq.n	.Lct_found
	sub.w	r0, r12, #1
	bl	.Lct_column
	cmp	r0, r1
	blt.n	.Lct_found
	sub.w	r12, r12, #1
	b.n	.Lct_down
.Lct_found:
	mov	r0, r12
.Lct_have:
	cmp	r0, r6
	blo.n	.Lct_next
	cmp	r0, r7
	bhs.n	.Lct_next
	ldrb	r0, [r5, r0]
	subs	r0, #0x80
	cmp	r0, #100
	it	gt
	movgt	r0, #100
	cmn.w	r0, #100
	it	lt
	mvnlt	r0, #99
	add.w	r1, r4, r8
	strh.w	r0, [r1, #0x236]
.Lct_next:
	add.w	r8, r8, #2
	cmp.w	r8, #4
	blo.n	.Lct_one
.Lct_readout:
	bl	fn_08025fc0
.Lct_out:
	pop	{r4, r5, r6, r7, r8, pc}

@ column of sample r0 in the stopped, scaled trace: trunc(r0 / s4 + s8 + 9), the drawing's own float
@ steps. Output r0; changes s0, s2.
.Lct_column:
	vmov	s0, r0
	vcvt.f32.s32	s0, s0
	vdiv.f32	s0, s0, s4
	vadd.f32	s0, s0, s8
	vmov.f32	s2, #9.0
	vadd.f32	s0, s0, s2
	vcvt.s32.f32	s0, s0
	vmov	r0, s0
	bx	lr
	.size	cursor_track, . - cursor_track

@ ----------------------------------------------------------------------------
@ cursor_track_panel - the third entry "Track" of the Cursors submenu (state 9, item 1, value 2),
@ at the row pitch of the two entries above it (rows 0xce..0xed).
@ No parameters, no return value. Called by draw_panels_by_selector_20001062 case 1.
@ ----------------------------------------------------------------------------
	.p2align 2
	.global	cursor_track_panel
	.thumb_func
	.type	cursor_track_panel, %function
cursor_track_panel:
	movw	r0, #0xf8
	movt	r0, #0x2000
	ldrb.w	r1, [r0, #0xf69]
	cmp	r1, #0
	beq.n	.Lctp_sel
	ldrb.w	r1, [r0, #0xf6b]
	cmp	r1, #2
	ite	eq
	moveq	r1, #1
	movne	r1, #0
.Lctp_sel:
	movw	r2, #((V3 + V3_TRACK) & 0xffff)
	movt	r2, #((V3 + V3_TRACK) >> 16)
	ldrb	r2, [r2]
	movw	r3, #:lower16:t_track
	movt	r3, #:upper16:t_track
	movs	r0, #0xcd
	movt	r0, #0x5c			@ label box width
	b.w	menu_row
	.size	cursor_track_panel, . - cursor_track_panel

@ ----------------------------------------------------------------------------
@ menu_row - one entry of a submenu panel, laid out as the vendor rows of cases 0 and 1.
@ r0 = label box y (bits 0..15; the row fill is y + 1 .. y + 0x20) | label box width << 16,
@ r1 != 0: selected, r2 != 0: marked on, r3 = label text.
@ Selected: picture 72.jpg at (0x79, y) and mark 75.jpg (on) at (0xa6, y + 8) or 78.jpg (off) at
@ (0xa5, y + 8); not selected: fill 0x18c3 on x 0x7a..0x12f, clipped to the region record
@ 0x20008350, and mark 74.jpg (on) or 77.jpg (off) at (0xa6, y + 10). Label at (0xb6, y, width,
@ 0x22), font 0x20001114, colour d_0804c180[2] selected, [1] otherwise, flag 1. No return value.
@ ----------------------------------------------------------------------------
	.p2align 2
	.global	menu_row
	.thumb_func
	.type	menu_row, %function
menu_row:
	push.w	{r4, r5, r6, r7, r8, r9, r10, lr}
	sub	sp, #0x10
	uxth	r4, r0				@ r4 = y
	lsrs	r8, r0, #16			@ r8 = width
	mov	r5, r1
	mov	r6, r2
	mov	r7, r3
	cmp	r5, #0
	beq.n	.Lmr_fill
	movw	r0, #:lower16:t_080bc499	@ 72.jpg
	movt	r0, #:upper16:t_080bc499
	movs	r1, #0x79
	mov	r2, r4
	bl	decode_image_file_with_offset
	cmp	r6, #0
	beq.n	.Lmr_sel_off
	movw	r0, #:lower16:t_080bc54a	@ 75.jpg
	movt	r0, #:upper16:t_080bc54a
	movs	r1, #0xa6
	b.n	.Lmr_sel_mark
.Lmr_sel_off:
	movw	r0, #:lower16:t_080bc5fc	@ 78.jpg
	movt	r0, #:upper16:t_080bc5fc
	movs	r1, #0xa5
.Lmr_sel_mark:
	add.w	r2, r4, #8
	bl	decode_image_file_with_offset
	b.n	.Lmr_label

.Lmr_fill:
	movw	r0, #0x8350
	movt	r0, #0x2000
	ldrh	r9, [r0, #0]			@ region x
	ldrh	r10, [r0, #4]			@ region width
	ldrh	r12, [r0, #6]			@ region height
	ldr	lr, [r0, #8]			@ region buffer
	ldrh	r0, [r0, #2]			@ region y
	adds	r2, r4, #1
	subs	r2, r2, r0			@ r2 = first row in the buffer
	add.w	r3, r2, #0x20			@ r3 = one past the last row
	movw	r0, #0x18c3
.Lmr_row:
	cmp	r2, r12
	bhs.n	.Lmr_row_next			@ outside the region (also above it)
	movs	r1, #0x7a
.Lmr_pixel:
	sub.w	r5, r1, r9			@ r5 = column in the buffer
	cmp	r5, r10
	bhs.n	.Lmr_pixel_next
	mla	r5, r2, r10, r5
	strh.w	r0, [lr, r5, lsl #1]
.Lmr_pixel_next:
	adds	r1, #1
	cmp.w	r1, #0x130
	blo.n	.Lmr_pixel
.Lmr_row_next:
	adds	r2, #1
	cmp	r2, r3
	bne.n	.Lmr_row
	movs	r5, #0				@ r5 = selected again
	cmp	r6, #0
	beq.n	.Lmr_off
	movw	r0, #:lower16:t_080bc4f2	@ 74.jpg
	movt	r0, #:upper16:t_080bc4f2
	b.n	.Lmr_mark
.Lmr_off:
	movw	r0, #:lower16:t_080bc5cf	@ 77.jpg
	movt	r0, #:upper16:t_080bc5cf
.Lmr_mark:
	movs	r1, #0xa6
	add.w	r2, r4, #10
	bl	decode_image_file_with_offset

.Lmr_label:
	cmp	r5, #0
	ite	ne
	movne	r0, #2
	moveq	r0, #1
	movw	r1, #:lower16:d_0804c180
	movt	r1, #:upper16:d_0804c180
	ldrh.w	r0, [r1, r0, lsl #1]
	movw	r1, #0x1114
	movt	r1, #0x2000
	str	r7, [sp, #0]
	str	r1, [sp, #4]
	str	r0, [sp, #8]
	movs	r0, #1
	str	r0, [sp, #12]
	movs	r0, #0xb6
	mov	r1, r4
	mov	r2, r8
	movs	r3, #0x22
	bl	draw_wrapped_text_in_box
	add	sp, #0x10
	pop.w	{r4, r5, r6, r7, r8, r9, r10, pc}
	.size	menu_row, . - menu_row
