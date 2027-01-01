@ diode.s - multimeter diode test (design r3.1): one beep when the probes first touch a junction, and
@ the colour of the reading after its forward voltage.
@ Part of the FNIRSI 2C53T firmware rewrite (hand-written Thumb-2 assembly).
@
@ Diode test is meter index 2 (byte 0x20001025) with sub-function 1 (0x2000102e). The state bytes are
@ V3 + V3_D_OLN / V3_D_ARM / V3_D_CLS (src/parts/reserved_ram.inc).
	.syntax unified
	.arch armv7e-m
	.fpu fpv4-sp-d16
	.thumb

	.include "src/parts/reserved_ram.inc"

	.section .text.diode,"ax",%progbits
	.p2align 2

@ ----------------------------------------------------------------------------
@ diode_frame - called by the meter task (fn_0803dac0, meter_link_39.s) for every decoded frame,
@ before fn_080098e0_meter. No arguments, no result. Reads the frame fields of the block at 0x200000f8.
@  - not the diode test: clears V3_D_OLN, V3_D_ARM and V3_D_CLS;
@  - diode test with the page byte 0x20001060 not 1 or hold (0x20001034) on: changes nothing;
@  - status 2 (".OL"): V3_D_CLS = 0, V3_D_OLN counts up to 255, from the second on V3_D_ARM = 1;
@  - other non-zero status (AUTO, blank, ...): V3_D_CLS = 0, count and arming unchanged;
@  - status 0 (number): V3_D_OLN = 0; when armed, disarm and beep (zero the key scanner's tick count
@    0x20002d67, then write level 10 to 0x40015434, as the continuity beep of fn_08009c10; the sound
@    setting is not used); then V3_D_CLS from the forward voltage in tenths of a millivolt
@    (value * 1000 when the unit step 0x2000102f is not 0): 1 below 150 mV, 2 from 150, 3 from 450,
@    4 from 900 mV. A class already held is kept up to 10 mV outside its band.
@ Leaf. Clobbers r0..r3, r12, s0, s1 and the flags; uses no stack.
@ ----------------------------------------------------------------------------
	.global	diode_frame
	.thumb_func
	.type	diode_frame, %function
diode_frame:
	movw	r1, #0x00f8
	movt	r1, #0x2000                 @ r1 = 0x200000f8
	movw	r2, #(V3 & 0xffff)
	movt	r2, #(V3 >> 16)             @ r2 = V3
	ldrb.w	r0, [r1, #0xf2d]            @ meter index 0x20001025
	cmp	r0, #2
	bne.n	.Ldf_other
	ldrb.w	r0, [r1, #0xf36]            @ sub-function 0x2000102e
	cmp	r0, #1
	bne.n	.Ldf_other
	ldrb.w	r0, [r1, #0xf68]            @ page byte 0x20001060
	cmp	r0, #1
	bne.n	.Ldf_ret
	ldrb.w	r0, [r1, #0xf3c]            @ hold 0x20001034
	cmp	r0, #0
	bne.n	.Ldf_ret
	ldrb.w	r0, [r1, #0xf35]            @ status 0x2000102d
	cmp	r0, #0
	beq.n	.Ldf_number
	movs	r3, #0
	strb	r3, [r2, #V3_D_CLS]
	cmp	r0, #2                      @ ".OL": the probes are open
	bne.n	.Ldf_ret
	ldrb	r0, [r2, #V3_D_OLN]
	cmp	r0, #255
	beq.n	.Ldf_counted
	adds	r0, #1
	strb	r0, [r2, #V3_D_OLN]
.Ldf_counted:
	cmp	r0, #2
	blo.n	.Ldf_ret
	movs	r0, #1
	strb	r0, [r2, #V3_D_ARM]
.Ldf_ret:
	bx	lr
.Ldf_other:
	movs	r0, #0
	strb	r0, [r2, #V3_D_OLN]
	strb	r0, [r2, #V3_D_ARM]
	strb	r0, [r2, #V3_D_CLS]
	bx	lr
.Ldf_number:
	movs	r0, #0
	strb	r0, [r2, #V3_D_OLN]
	ldrb	r0, [r2, #V3_D_ARM]
	cmp	r0, #0
	beq.n	.Ldf_value
	movs	r0, #0
	strb	r0, [r2, #V3_D_ARM]
	movw	r3, #0x2d67
	movt	r3, #0x2000
	strb	r0, [r3]                    @ tick count first: the scanner cannot cut the new beep
	movw	r3, #0x5434
	movt	r3, #0x4001                 @ 0x40015434, buzzer compare
	movs	r0, #10
	str	r0, [r3]
.Ldf_value:
	ldr.w	r0, [r1, #0xf30]            @ reading, float 0x20001028
	vmov	s0, r0
	ldrb.w	r0, [r1, #0xf37]            @ unit step 0x2000102f: 0 mV, 1 V
	cmp	r0, #0
	beq.n	.Ldf_millivolt
	movw	r0, #0x0000
	movt	r0, #0x447a                 @ 1000.0f
	vmov	s1, r0
	vmul.f32	s0, s0, s1
.Ldf_millivolt:
	vmov.f32	s1, #10.0
	vmul.f32	s0, s0, s1
	vcvtr.s32.f32	s0, s0
	vmov	r0, s0                      @ r0 = forward voltage in 0.1 mV
	ldrb	r3, [r2, #V3_D_CLS]
	cmp	r3, #0
	beq.n	.Ldf_classify
	cmp	r3, #4
	bhi.n	.Ldf_classify
	adr.w	r12, diode_bounds
	add.w	r12, r12, r3, lsl #2        @ -> upper bound of the held class
	ldr.w	r1, [r12, #-4]
	subs	r1, #100
	cmp	r0, r1
	blt.n	.Ldf_classify
	ldr.w	r1, [r12]
	adds	r1, #100
	cmp	r0, r1
	blt.n	.Ldf_ret2                   @ within 10 mV of the held band: keep it
.Ldf_classify:
	movs	r3, #1
	movw	r1, #1500
	cmp	r0, r1
	it	ge
	movge	r3, #2
	movw	r1, #4500
	cmp	r0, r1
	it	ge
	movge	r3, #3
	movw	r1, #9000
	cmp	r0, r1
	it	ge
	movge	r3, #4
	strb	r3, [r2, #V3_D_CLS]
.Ldf_ret2:
	bx	lr
	.size	diode_frame, . - diode_frame

@ ----------------------------------------------------------------------------
@ diode_colour - r6 := RGB565 colour of the meter reading and its unit. Called with bl by
@ draw_arc_gauge (waveform_84.s) in place of `movw r6, #0x55f` (4 bytes, so nothing moves). In the
@ diode test with status 0: diode_colours[V3_D_CLS]; otherwise, and for class 0, 0x055f.
@ Keeps r0..r5 and r7..r12; changes r6, lr and the flags (no flag is read after the call site).
@ Uses 4 bytes of stack (r0).
@ ----------------------------------------------------------------------------
	.global	diode_colour
	.thumb_func
	.type	diode_colour, %function
diode_colour:
	push	{r0}
	movw	r0, #0x00f8
	movt	r0, #0x2000
	ldrb.w	r6, [r0, #0xf2d]            @ meter index
	cmp	r6, #2
	bne.n	.Ldc_plain
	ldrb.w	r6, [r0, #0xf36]            @ sub-function
	cmp	r6, #1
	bne.n	.Ldc_plain
	ldrb.w	r6, [r0, #0xf35]            @ status
	cmp	r6, #0
	bne.n	.Ldc_plain
	movw	r0, #(V3 & 0xffff)
	movt	r0, #(V3 >> 16)
	ldrb	r6, [r0, #V3_D_CLS]
	cmp	r6, #4
	bhi.n	.Ldc_plain
	adr.w	r0, diode_colours
	ldrh.w	r6, [r0, r6, lsl #1]
	pop	{r0}
	bx	lr
.Ldc_plain:
	movw	r6, #0x055f
	pop	{r0}
	bx	lr
	.size	diode_colour, . - diode_colour

	.p2align 2
diode_bounds:                               @ class c covers bounds[c-1] .. bounds[c] - 1, in 0.1 mV
	.word	0x80001000, 1500, 4500, 9000, 0x40000000
diode_colours:                              @ classes 0..4: normal, short, Schottky, silicon, LED / series
	.short	0x055f, 0xf800, 0xffe0, 0x07e0, 0x055f
	.p2align 2
