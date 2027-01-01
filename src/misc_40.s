@ misc_40.s - fn_080098e0: scales a float/byte pair, derives a display class and a position pair, and sends three codes to a queue.
@ Part of the FNIRSI 2C53T firmware rewrite (hand-written Thumb-2 assembly).
	.syntax unified
	.arch armv7e-m
	.fpu fpv4-sp-d16
	.thumb

	.include "src/parts/reserved_ram.inc"

@ ----------------------------------------------------------------------------
@ fn_080098e0 - if byte [0x20001035] != 0: value computation and class selection;
@ then a case switch on [0x20001025]; then always sends codes to a queue.
@ Part 1 (only when [0x20001035] != 0):
@   converts the float [0x20001038] with float_to_double (08045d70) and the byte
@   [0x2000103c] with u32_to_double (080455da), and the float [0x20001028] and the
@   byte [0x2000102f] the same way; calls double_pow (080438e0) with the double
@   1000.0 (loaded from 0x08009bf0) and the byte as a double, multiplies with
@   double_mul (0804577c), and combines both products with double_sub (08045b94).
@   Clears [0x2000102f], then up to four times tests |value| against 10000.0
@   (high word 0x40c38800, at 0x08009c00) with double_lt (08045e0c); while that
@   returns 0 it divides by 1000.0 (0x408f4000) with double_div (08045124) and
@   counts in [0x2000102f]. Stores the result as float (double_to_float, 08044f48)
@   in [0x20001028] and sets the class [0x2000102c] to 1 when |v| >= 1000 and
@   class >= 2, to 2 when |v| >= 100 and class >= 3, to 3 when |v| >= 10 and
@   class >= 4.
@ Part 2: switch on [0x20001025] (values above 7 skip it):
@   case 0 with [0x20001027]: 0 sets [0x20001026] = 0 and [0x20001030] = 0xff;
@     1 sets [0x20001026] = [0x2000102e] and [0x20001030] = [0x2000102f] when
@     [0x2000102e] is 1 or 2; 2 sets [0x20001026] = 3 when [0x2000102e] == 2 and
@     [0x20001030] = [0x2000102f] + 2; 3 sets [0x20001026] = 5 and
@     [0x20001030] = [0x2000102f] + 2; values above 3 change nothing; then sends
@     code 0x1b.
@   case 1: [0x20001026] = [0x2000102e] when it is 1 or 2, [0x20001030] = [0x2000102f]
@   case 2: [0x2000102e] == 1 gives 4 and +0, == 2 gives 3 and +2
@   case 3: 5 and +2
@   case 4: 6 and +5
@   case 5: 7 and +9
@   case 6: [0x20001026] = 9 when [0x2000102e] == 2, 8 when == 1,
@     [0x20001030] = [0x2000102f] + 10
@   case 7: 0xb when == 2, 10 when == 1, +10
@ Then posts the redraw codes with queue_send_timeout (08041cf0, timeout -1) to
@ the queue whose handle is at [0x20002d6c]. Two entries mark the call kind in the
@ byte [sp, #6] of the frame:
@   fn_080098e0        key handlers: posts (0x1b as above,) 0x1c and 0x1e, and
@                      invalidates the posted copies (meter_gauge_check);
@   fn_080098e0_meter  meter task: posts 0x1b / 0x1c only when the reading changed
@                      (meter_gauge_check); 0x1e comes from meter_panel_post.
@ ----------------------------------------------------------------------------
	.section .text.fn_080098e0,"ax",%progbits
	.global fn_080098e0
	.thumb_func
	.type fn_080098e0, %function
fn_080098e0:
	movs r0, #0                     @ key handler
	b.n .Lentry
	.global fn_080098e0_meter
	.thumb_func
	.type fn_080098e0_meter, %function
fn_080098e0_meter:
	movs r0, #1                     @ meter task
.Lentry:
	push.w {r4, r5, r6, r7, r8, r9, r10, lr}
	vpush {d8, d9, d10}
	sub sp, #8
	strb.w r0, [sp, #6]
	movw r8, #0xf8
	movt r8, #0x2000                @ r8 = 0x200000f8 (base of the block at 0x20001035..)
	ldrb.w r0, [r8, #0xf3d]
	cmp r0, #0
	beq.w .L08009a9a
	ldr.w r0, [r8, #0xf40]
	bl float_to_double
	mov r4, r0
	ldrb.w r0, [r8, #0xf44]
	mov r5, r1
	bl u32_to_double
	vldr d8, .L08009bf0             @ 1000.0
	vmov d1, r0, r1
	vmov.f32 s0, s16
	vmov.f32 s1, s17
	bl double_pow
	vmov r0, r1, d0
	mov r2, r4
	mov r3, r5
	bl double_mul
	mov r4, r0
	ldr.w r0, [r8, #0xf30]
	mov r5, r1
	bl float_to_double
	mov r6, r0
	ldrb.w r0, [r8, #0xf37]
	mov r7, r1
	bl u32_to_double
	vmov d1, r0, r1
	vmov.f32 s0, s16
	vmov.f32 s1, s17
	bl double_pow
	vmov r0, r1, d0
	mov r2, r6
	mov r3, r7
	bl double_mul
	mov r2, r4
	mov r3, r5
	bl double_sub
	vldr d0, .L08009bf8
	mov r7, r0
	mov r6, r1
	vmov d9, r0, r1
	vmov r0, r1, d0
	vldr d0, .L08009c00             @ 10000.0
	lsr.w r10, r1, #0x1f
	mov r1, r6
	vmov r5, r9, d0
	movs r4, #0
	bfi r1, r10, #0x1f, #0x1
	mov r0, r7
	mov r2, r5
	mov r3, r9
	vmov d10, r7, r1
	strb.w r4, [r8, #0xf37]
	bl double_lt
	cbnz r0, .L080099c2
	movs r4, #1
	vmov r2, r3, d8
	mov r0, r7
	mov r1, r6
	strb.w r4, [r8, #0xf37]
	bl double_div
	vmov d9, r0, r1
	bfi r1, r10, #0x1f, #0x1
	vmov d10, r0, r1
.L080099c2:
	vmov r0, r1, d10
	mov r2, r5
	mov r3, r9
	bl double_lt
	cbnz r0, .L080099ee
	adds r4, #1
	vmov r0, r1, d9
	vmov r2, r3, d8
	strb.w r4, [r8, #0xf37]
	bl double_div
	vmov d9, r0, r1
	bfi r1, r10, #0x1f, #0x1
	vmov d10, r0, r1
.L080099ee:
	vmov r0, r1, d10
	mov r2, r5
	mov r3, r9
	bl double_lt
	cbnz r0, .L08009a1a
	adds r4, #1
	vmov r0, r1, d9
	vmov r2, r3, d8
	strb.w r4, [r8, #0xf37]
	bl double_div
	vmov d9, r0, r1
	bfi r1, r10, #0x1f, #0x1
	vmov d10, r0, r1
.L08009a1a:
	vmov r0, r1, d10
	mov r2, r5
	mov r3, r9
	bl double_lt
	cbnz r0, .L08009a3e
	adds	r0, r4, #1
	strb.w r0, [r8, #0xf37]
	vmov r0, r1, d9
	vmov r2, r3, d8
	bl double_div
	vmov d9, r0, r1
.L08009a3e:
	vmov r0, r1, d9
	bl double_to_float
	bic.w r1, r0, #0x80000000       @ |value|
	vldr s2, .L08009c08             @ 1000.0f
	vmov s0, r1
	ldrb.w r1, [r8, #0xf34]
	vcmp.f32 s0, s2
	vmrs APSR_nzcv, fpscr
	str.w r0, [r8, #0xf30]
	blt.n .L08009a6c
	cmp r1, #1
	bls.n .L08009a6c
	movs r0, #1
	b.n .L08009a96
.L08009a6c:
	vldr s2, .L08009c0c             @ 100.0f
	vcmp.f32 s0, s2
	vmrs APSR_nzcv, fpscr
	blt.n .L08009a82
	cmp r1, #2
	bls.n .L08009a82
	movs r0, #2
	b.n .L08009a96
.L08009a82:
	vmov.f32 s2, #10.0
	vcmp.f32 s0, s2
	vmrs APSR_nzcv, fpscr
	blt.n .L08009a9a
	cmp r1, #4
	blo.n .L08009a9a
	movs r0, #3
.L08009a96:
	strb.w r0, [r8, #0xf34]
.L08009a9a:
	ldrb.w r0, [r8, #0xf2d]
	movw r5, #0x2d6c
	cmp r0, #7
	movt r5, #0x2000
	bhi.w .L08009bba
	tbb [pc, r0]
.Ltbl1:
	.byte (.L08009ab8 - .Ltbl1)/2
	.byte (.L08009ae6 - .Ltbl1)/2
	.byte (.L08009afe - .Ltbl1)/2
	.byte (.L08009b0e - .Ltbl1)/2
	.byte (.L08009ad4 - .Ltbl1)/2
	.byte (.L08009b20 - .Ltbl1)/2
	.byte (.L08009b34 - .Ltbl1)/2
	.byte (.L08009b44 - .Ltbl1)/2
.L08009ab8:
	ldrb.w r0, [r8, #0xf2f]
	cmp r0, #3
	bhi.n .L08009ba6
	movs r1, #5
	tbb [pc, r0]
.Ltbl2:
	.byte (.L08009aca - .Ltbl2)/2
	.byte (.L08009b7a - .Ltbl2)/2
	.byte (.L08009b8e - .Ltbl2)/2
	.byte (.L08009b98 - .Ltbl2)/2
.L08009aca:
	movs r0, #0
	strb.w r0, [r8, #0xf2e]
	movs r0, #0xff
	b.n .L08009ba2
.L08009ad4:
	ldrb.w r1, [r8, #0xf37]
	movs r0, #6
	strb.w r0, [r8, #0xf2e]
	adds	r0, r1, #5
	strb.w r0, [r8, #0xf38]
	b.n .L08009bba
.L08009ae6:
	ldrb.w r0, [r8, #0xf36]
	subs	r1, r0, #1
	cmp r1, #2
	it cc
	strbcc.w r0, [r8, #0xf2e]
	ldrb.w r0, [r8, #0xf37]
	strb.w r0, [r8, #0xf38]
	b.n .L08009bba
.L08009afe:
	ldrb.w r0, [r8, #0xf36]
	cmp r0, #1
	beq.n .L08009b54
	cmp r0, #2
	bne.n .L08009bba
	movs r0, #3
	b.n .L08009b10
.L08009b0e:
	movs r0, #5
.L08009b10:
	ldrb.w r1, [r8, #0xf37]
	strb.w r0, [r8, #0xf2e]
	adds	r0, r1, #2
	strb.w r0, [r8, #0xf38]
	b.n .L08009bba
.L08009b20:
	ldrb.w r1, [r8, #0xf37]
	movs r0, #7
	strb.w r0, [r8, #0xf2e]
	add.w r0, r1, #9
	strb.w r0, [r8, #0xf38]
	b.n .L08009bba
.L08009b34:
	ldrb.w r0, [r8, #0xf36]
	cmp r0, #2
	beq.n .L08009b64
	cmp r0, #1
	bne.n .L08009b6e
	movs r0, #8
	b.n .L08009b6a
.L08009b44:
	ldrb.w r0, [r8, #0xf36]
	cmp r0, #2
	beq.n .L08009b68
	cmp r0, #1
	bne.n .L08009b6e
	movs r0, #0xa
	b.n .L08009b6a
.L08009b54:
	ldrb.w r1, [r8, #0xf37]
	movs r0, #4
	strb.w r0, [r8, #0xf2e]
	strb.w r1, [r8, #0xf38]
	b.n .L08009bba
.L08009b64:
	movs r0, #9
	b.n .L08009b6a
.L08009b68:
	movs r0, #0xb
.L08009b6a:
	strb.w r0, [r8, #0xf2e]
.L08009b6e:
	ldrb.w r0, [r8, #0xf37]
	adds r0, #0xa
	strb.w r0, [r8, #0xf38]
	b.n .L08009bba
.L08009b7a:
	ldrb.w r0, [r8, #0xf36]
	subs	r1, r0, #1
	cmp r1, #2
	it cc
	strbcc.w r0, [r8, #0xf2e]
	ldrb.w r0, [r8, #0xf37]
	b.n .L08009ba2
.L08009b8e:
	ldrb.w r0, [r8, #0xf36]
	cmp r0, #2
	bne.n .L08009b9c
	movs r1, #3
.L08009b98:
	strb.w r1, [r8, #0xf2e]
.L08009b9c:
	ldrb.w r0, [r8, #0xf37]
	adds r0, #2
.L08009ba2:
	strb.w r0, [r8, #0xf38]
.L08009ba6:
	movs r4, #1                     @ auto: 0x1b belongs to this redraw
	b.n .Lpost_check
.L08009bba:
	movs r4, #0
.Lpost_check:
	ldrb.w r0, [sp, #6]             @ call kind: 1 meter task, 0 key handler
	bl meter_gauge_check
	cbz r0, .Lpost_panel            @ meter frame with the posted reading: no 0x1b / 0x1c
	cbz r4, .Lpost_gauge
	movs r1, #0x1b
	ldr r0, [r5, #0]
	strb.w r1, [sp, #7]
	add.w r1, sp, #7
	mov.w r2, #0xffffffff
	bl queue_send_timeout
.Lpost_gauge:
	movs r1, #0x1c
	ldr r0, [r5, #0]
	strb.w r1, [sp, #7]
	add.w r1, sp, #7
	mov.w r2, #0xffffffff
	bl queue_send_timeout
.Lpost_panel:
	ldrb.w r0, [sp, #6]
	cmp r0, #0
	bne.n .Lpost_done               @ meter task: 0x1e comes from meter_panel_post
	movs r1, #0x1e
	ldr r0, [r5, #0]
	strb.w r1, [sp, #7]
	add.w r1, sp, #7
	mov.w r2, #0xffffffff
	bl queue_send_timeout
.Lpost_done:
	add sp, #8
	vpop {d8, d9, d10}
	pop.w {r4, r5, r6, r7, r8, r9, r10, pc}
	.p2align 2
.L08009bf0:
	.word 0x00000000                @ 1000.0 (double), low word
	.word 0x408f4000                @ high word
.L08009bf8:
	.word 0x00000000                @ 0.0 (double), low word
	.word 0x00000000                @ high word
.L08009c00:
	.word 0x00000000                @ 10000.0 (double), low word
	.word 0x40c38800                @ high word
.L08009c08:
	.word 0x447a0000                @ 1000.0f
.L08009c0c:
	.word 0x42c80000                @ 100.0f

@ ----------------------------------------------------------------------------
@ meter_gauge_check - decides whether fn_080098e0 posts the title and gauge redraws (0x1b / 0x1c).
@ In: r0 = call kind (1 meter task, 0 key handler). Out: r0 = 1 post, 0 skip.
@ Key handler: clears V3_M_VAL and V3_P_VAL, so the next meter frame posts again; answers 1.
@ Meter task: answers 0 when V3_M_VAL is 1 and the 20 bytes 0x20001024..0x20001037 equal V3_M_LAST;
@ otherwise sets V3_M_VAL, copies the bytes to V3_M_LAST and answers 1. V3_M_VAL is set before the
@ copy: a key call that preempts the copy leaves it 0.
@ Leaf. Clobbers r1..r3, r12 and the flags; uses no stack.
@ ----------------------------------------------------------------------------
	.global meter_gauge_check
	.thumb_func
	.type meter_gauge_check, %function
meter_gauge_check:
	movw r1, #(V3 & 0xffff)
	movt r1, #(V3 >> 16)
	cmp r0, #0
	bne.n .Lgauge_meter
	strb r0, [r1, #V3_M_VAL]
	strb r0, [r1, #V3_P_VAL]
	movs r0, #1
	bx lr
.Lgauge_meter:
	adds r1, #V3_M_LAST             @ r1 = V3_M_LAST, V3_M_VAL is the byte below it
	movw r2, #0x1024
	movt r2, #0x2000                @ r2 = 0x20001024
	ldrb.w r0, [r1, #(V3_M_VAL - V3_M_LAST)]
	cmp r0, #1
	bne.n .Lgauge_store
	movs r3, #0
.Lgauge_compare:
	ldr r0, [r2, r3]
	ldr.w r12, [r1, r3]
	cmp r0, r12
	bne.n .Lgauge_store
	adds r3, #4
	cmp r3, #20
	bne.n .Lgauge_compare
	movs r0, #0
	bx lr
.Lgauge_store:
	movs r0, #1
	strb.w r0, [r1, #(V3_M_VAL - V3_M_LAST)]
	movs r3, #0
.Lgauge_copy:
	ldr r0, [r2, r3]
	str r0, [r1, r3]
	adds r3, #4
	cmp r3, #20
	bne.n .Lgauge_copy
	movs r0, #1
	bx lr

@ ----------------------------------------------------------------------------
@ meter_panel_post - posts the MAX / MEAN / MIN panel redraw (0x1e) for the meter task, called after
@ the statistics update on both exits of that block in fn_0803dac0 (meter_link_39.s). Posts when
@ V3_P_VAL is not 1 or the 21 bytes 0x20001040..0x20001054 differ from V3_P_LAST; then V3_P_VAL = 1
@ (before the copy) and V3_P_LAST takes the bytes. No arguments, no result.
@ Keeps r4..r11 (the wait loop of fn_0803dac0 needs r4, r6, r7, r11); clobbers r0..r3, r12, flags.
@ ----------------------------------------------------------------------------
	.global meter_panel_post
	.thumb_func
	.type meter_panel_post, %function
meter_panel_post:
	push {r0, lr}                   @ [sp] holds the code sent
	movw r0, #((V3 + V3_P_LAST) & 0xffff)
	movt r0, #((V3 + V3_P_LAST) >> 16)
	movw r1, #0x1040
	movt r1, #0x2000
	ldrb.w r3, [r0, #(V3_P_VAL - V3_P_LAST)]
	cmp r3, #1
	bne.n .Lpanel_store
	movs r2, #0
.Lpanel_compare:
	ldrb r3, [r1, r2]
	ldrb.w r12, [r0, r2]
	cmp r3, r12
	bne.n .Lpanel_store
	adds r2, #1
	cmp r2, #21
	bne.n .Lpanel_compare
	pop {r0, pc}
.Lpanel_store:
	movs r3, #1
	strb.w r3, [r0, #(V3_P_VAL - V3_P_LAST)]
	movs r2, #0
.Lpanel_copy:
	ldrb r3, [r1, r2]
	strb r3, [r0, r2]
	adds r2, #1
	cmp r2, #21
	bne.n .Lpanel_copy
	movs r3, #0x1e
	strb.w r3, [sp]
	movw r0, #0x2d6c
	movt r0, #0x2000
	ldr r0, [r0]
	mov r1, sp
	mov.w r2, #0xffffffff
	bl queue_send_timeout
	pop {r0, pc}
