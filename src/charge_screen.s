@ charge_screen.s - screen off while charging after 30 s without a key (design r2 2.7, with the
@ critique corrections N5, n4 and n7).
@ Part of the FNIRSI 2C53T firmware rewrite (hand-written Thumb-2 assembly).
@
@ system_bring_up (system_58.s) shows the charging pictures in a loop while the meter is off on
@ external power: each pass draws one picture (PC7 / PC14 select which, or none), then V1.2.0 read
@ PC8 (power key, low = pressed): high -> next pass; low -> a 5 ms SysTick one-shot, SysTick stopped,
@ PC8 read again: low -> leave the loop and start the meter, high -> next pass. The backlight
@ 0x40015034 stays at 100 (system_58.s:1074-1075) the whole time.
@ This firmware branches from the end of each pass to charge_tick, which keeps that PC8 behaviour
@ and adds: idle time counted with the DWT cycle counter; at 30000 ms the backlight goes to 0 (the
@ picture stays in the LCD, N5); then every 5 ms the watchdog is fed and the key matrix scanned; a
@ key that was not pressed at the screen-off, seen on 3 scans in a row, sets the backlight to 100
@ again and restarts the idle time. The power key keeps its meaning in both states.
	.syntax unified
	.arch armv7e-m
	.fpu fpv4-sp-d16
	.thumb

	.include "src/parts/reserved_ram.inc"

	.equ	GPIOC_BASE,	0x40011000	@ port C; +8 = input data (PC8 = bit 8, system_58.s:1173-1176)
	.equ	BACKLIGHT_PWM,	0x40015034	@ backlight compare value (100 before the loop, system_58.s:1075)
	.equ	SYST_CSR,	0xE000E010	@ SysTick control; +4 reload, +8 current value (ARMv7-M)
	.equ	DEMCR,		0xE000EDFC	@ debug exception and monitor control; bit 24 TRCENA (ARMv7-M)
	.equ	DWT_CTRL,	0xE0001000	@ bit 0 CYCCNTENA, bit 25 NOCYCCNT (ARMv7-M)
	.equ	DWT_CYCCNT,	0xE0001004	@ 32-bit cycle counter at the core clock (ARMv7-M)
	.equ	IWDG_KR,	0x40003000	@ watchdog key register, 0xAAAA = reload (boot_install.s:43)
	.equ	CYCLES_PER_MS,	0x20002B20	@ word: core cycles per ms ([0x20002B1C] * 1000, system_62.s:524-531;
						@ the vendor 5 ms delay loads 5 * this into SysTick, system_58.s:1193-1199)
	.equ	OFF_MS,		30000		@ idle time before the backlight goes off

	.section .text.charge_screen,"ax",%progbits
	.p2align 2

@ ----------------------------------------------------------------------------
@ charge_tick - end of one pass of the charging picture loop (system_58.s, was .L0802b3ba..
@ `b .L0802b354`). Reached by a branch with r2 = 0x40011000 and r7 = 0; uses no stack of its own
@ (key_matrix_mask, called in the screen-off state, uses 56 bytes). Changes r0, r1, r3, r12, lr;
@ keeps r4-r11 and sp, which the loop and the code after it use (r4-r6, r9, r11 in the loop, r8 and
@ r10 after it). Exits:
@ - `b charge_loop_next` (.L0802b364, the next pass): r7 = 0 untouched;
@ - `b charge_debounce_done` (.L0802b354) after the vendor 5 ms debounce, copied unchanged, with
@   r1 = 0xE000E010 and r2 = 0x40011000: that code stops SysTick, zeroes its value and leaves the loop
@   (charge_loop_exit) when PC8 still reads low, else starts the next pass. Before it DEMCR and
@   DWT_CTRL get back the values saved at the first pass, the backlight is set to 100 when it was
@   off, and the state returns to 0, so a bounce starts the idle time again.
@ Idle time (V2 block, src/parts/reserved_ram.inc): state V2_CH_STATE 0 = not started: DEMCR and
@ DWT_CTRL saved, TRCENA set first, then NOCYCCNT read (n7): set -> DEMCR restored, state 2 (no
@ counter: the screen never goes off, as V1.2.0); clear -> CYCCNTENA set, CYCCNT noted, state 3.
@ State 3: the counter has to have moved since the last pass, else both registers are restored and
@ the state is 2; when it moved the state becomes 1. States 3 and 1 add (CYCCNT - last) mod 2^32 to
@ the idle time, converted to ms with [0x20002B20] (whole ms to V2_CH_MS, the remainder kept in
@ V2_CH_ACC, always below one ms of cycles); the longest pass is kept in V2_CH_MAXP. A pass longer
@ than 2^32 cycles would be undercounted (design r2 M1). At OFF_MS: screen-off loop below.
@ ----------------------------------------------------------------------------
	.global	charge_tick
	.thumb_func
	.type	charge_tick, %function
charge_tick:
	ldr	r0, [r2, #8]
	lsls	r0, r0, #0x17			@ PC8 -> N
	bpl.w	ct_power_key			@ low: power key pressed
	movw	r12, #(V2 & 0xffff)
	movt	r12, #(V2 >> 16)
	ldrb	r0, [r12, #V2_CH_STATE]
	cmp	r0, #2
	beq.w	charge_loop_next		@ no cycle counter: V1.2.0 behaviour
	cmp	r0, #0
	bne.n	ct_count
	@ state 0: first pass (again)
	movw	r1, #(DEMCR & 0xffff)
	movt	r1, #(DEMCR >> 16)
	ldr	r0, [r1]
	str	r0, [r12, #V2_CH_DEMCR]
	orr	r0, r0, #0x01000000		@ TRCENA: the DWT reads as built only with it set (n7)
	str	r0, [r1]
	movw	r1, #(DWT_CTRL & 0xffff)
	movt	r1, #(DWT_CTRL >> 16)
	ldr	r0, [r1]
	str	r0, [r12, #V2_CH_DWTC]
	tst	r0, #0x02000000			@ NOCYCCNT
	bne.n	ct_no_counter
	orr	r0, r0, #1			@ CYCCNTENA
	str	r0, [r1]
	ldr	r0, [r1, #4]			@ CYCCNT
	str	r0, [r12, #V2_CH_LAST]
	movs	r0, #0
	str	r0, [r12, #V2_CH_ACC]
	str	r0, [r12, #V2_CH_MS]
	strb	r0, [r12, #V2_CH_OFF]
	strb	r0, [r12, #V2_CH_HITS]
	movs	r0, #3
	strb	r0, [r12, #V2_CH_STATE]
	b.w	charge_loop_next

ct_count:					@ states 1 and 3; r0 = state, r12 = V2
	movw	r1, #(DWT_CYCCNT & 0xffff)
	movt	r1, #(DWT_CYCCNT >> 16)
	ldr	r1, [r1]
	ldr	r3, [r12, #V2_CH_LAST]
	str	r1, [r12, #V2_CH_LAST]
	subs	r1, r1, r3			@ r1 = cycles of this pass (mod 2^32)
	cmp	r0, #3
	bne.n	1f
	cmp	r1, #0
	beq.n	ct_dwt_dead			@ the counter did not move: no counter (n7)
	movs	r0, #1
	strb	r0, [r12, #V2_CH_STATE]
1:	ldr	r3, [r12, #V2_CH_MAXP]
	cmp	r1, r3
	it	hi
	strhi	r1, [r12, #V2_CH_MAXP]
	movw	r0, #(CYCLES_PER_MS & 0xffff)
	movt	r0, #(CYCLES_PER_MS >> 16)
	ldr	r0, [r0]			@ r0 = cycles per ms
	cmp	r0, #0
	beq.n	ct_dwt_dead			@ no clock figure: nothing to count with
	udiv	r3, r1, r0			@ r3 = whole ms of this pass
	mls	r1, r3, r0, r1			@ r1 = the cycles left over (< r0)
	ldr	lr, [r12, #V2_CH_ACC]
	add	r1, r1, lr			@ < 2 * r0: no overflow
	cmp	r1, r0
	itt	hs
	subhs	r1, r1, r0
	addhs	r3, r3, #1
	str	r1, [r12, #V2_CH_ACC]
	ldr	r1, [r12, #V2_CH_MS]
	add	r1, r1, r3
	str	r1, [r12, #V2_CH_MS]
	movw	r3, #OFF_MS
	cmp	r1, r3
	blo.w	charge_loop_next
	b.n	ct_screen_off

ct_dwt_dead:					@ restore both registers, state 2
	movw	r1, #(DWT_CTRL & 0xffff)
	movt	r1, #(DWT_CTRL >> 16)
	ldr	r0, [r12, #V2_CH_DWTC]
	str	r0, [r1]
ct_no_counter:					@ DWT_CTRL not written yet: restore DEMCR, state 2
	movw	r1, #(DEMCR & 0xffff)
	movt	r1, #(DEMCR >> 16)
	ldr	r0, [r12, #V2_CH_DEMCR]
	str	r0, [r1]
	movs	r0, #2
	strb	r0, [r12, #V2_CH_STATE]
	b.w	charge_loop_next

@ Screen off (N5: backlight 0 only, the LCD keeps the picture). Baseline = the keys pressed now.
ct_screen_off:
	movw	r1, #(BACKLIGHT_PWM & 0xffff)
	movt	r1, #(BACKLIGHT_PWM >> 16)
	movs	r0, #0
	str	r0, [r1]
	movs	r0, #1
	strb	r0, [r12, #V2_CH_OFF]
	movs	r0, #0
	strb	r0, [r12, #V2_CH_HITS]
	bl	key_matrix_mask
	movw	r12, #(V2 & 0xffff)
	movt	r12, #(V2 >> 16)
	str	r0, [r12, #V2_CH_BASE]
ct_off_loop:
	movw	r2, #(GPIOC_BASE & 0xffff)
	movt	r2, #(GPIOC_BASE >> 16)
	ldr	r0, [r2, #8]
	lsls	r0, r0, #0x17			@ PC8 -> N
	bpl.n	ct_power_key
	movw	r0, #(CYCLES_PER_MS & 0xffff)	@ 5 ms SysTick one-shot, as the vendor debounce
	movt	r0, #(CYCLES_PER_MS >> 16)
	ldr	r0, [r0]
	movw	r1, #(SYST_CSR & 0xffff)
	add.w	r0, r0, r0, lsl #2
	movt	r1, #(SYST_CSR >> 16)
	str	r0, [r1, #4]
	str	r7, [r1, #8]
	ldr	r0, [r1]
	orr	r0, r0, #1
	str	r0, [r1]
2:	ldr	r0, [r1]
	and	r0, r0, #0x10001		@ enabled and COUNTFLAG not yet set
	cmp	r0, #1
	beq.n	2b
	ldr	r0, [r1]
	bic	r0, r0, #1			@ SysTick stopped, value 0 (as system_58.s:1151-1154)
	str	r0, [r1]
	str	r7, [r1, #8]
	movw	r1, #(IWDG_KR & 0xffff)
	movt	r1, #(IWDG_KR >> 16)
	movw	r0, #0xAAAA
	str	r0, [r1]			@ watchdog reload (no effect when it was never started)
	bl	key_matrix_mask
	movw	r12, #(V2 & 0xffff)
	movt	r12, #(V2 >> 16)
	ldr	r1, [r12, #V2_CH_BASE]
	bics	r0, r0, r1			@ keys pressed now that were not pressed at the screen-off
	beq.n	3f
	ldrb	r0, [r12, #V2_CH_HITS]
	adds	r0, r0, #1
	strb	r0, [r12, #V2_CH_HITS]
	cmp	r0, #3
	blo.n	ct_off_loop
	@ wake: backlight 100, idle time 0, the off time is not a pass
	movw	r1, #(BACKLIGHT_PWM & 0xffff)
	movt	r1, #(BACKLIGHT_PWM >> 16)
	movs	r0, #100
	str	r0, [r1]
	movs	r0, #0
	strb	r0, [r12, #V2_CH_OFF]
	strb	r0, [r12, #V2_CH_HITS]
	str	r0, [r12, #V2_CH_MS]
	str	r0, [r12, #V2_CH_ACC]
	movw	r1, #(DWT_CYCCNT & 0xffff)
	movt	r1, #(DWT_CYCCNT >> 16)
	ldr	r0, [r1]
	str	r0, [r12, #V2_CH_LAST]
	b.w	charge_loop_next
3:	strb	r0, [r12, #V2_CH_HITS]		@ r0 = 0: the run of hits is broken
	b.n	ct_off_loop

@ Power key (PC8 low), from either state: registers back, backlight back, then the vendor debounce.
ct_power_key:
	movw	r12, #(V2 & 0xffff)
	movt	r12, #(V2 >> 16)
	ldrb	r0, [r12, #V2_CH_STATE]
	cmp	r0, #1
	beq.n	4f
	cmp	r0, #3
	bne.n	5f
4:	movw	r1, #(DWT_CTRL & 0xffff)
	movt	r1, #(DWT_CTRL >> 16)
	ldr	r0, [r12, #V2_CH_DWTC]
	str	r0, [r1]
	movw	r1, #(DEMCR & 0xffff)
	movt	r1, #(DEMCR >> 16)
	ldr	r0, [r12, #V2_CH_DEMCR]
	str	r0, [r1]
	movs	r0, #0
	strb	r0, [r12, #V2_CH_STATE]
5:	ldrb	r0, [r12, #V2_CH_OFF]
	cmp	r0, #0
	beq.n	6f
	movw	r1, #(BACKLIGHT_PWM & 0xffff)
	movt	r1, #(BACKLIGHT_PWM >> 16)
	movs	r0, #100
	str	r0, [r1]
	movs	r0, #0
	strb	r0, [r12, #V2_CH_OFF]
	strb	r0, [r12, #V2_CH_HITS]
6:	movw	r2, #(GPIOC_BASE & 0xffff)
	movt	r2, #(GPIOC_BASE >> 16)
	@ from here to the end: system_58.s:1193-1222 of V1.2.0, unchanged (5 ms SysTick one-shot)
	movw	r0, #0x2b20
	movt	r0, #0x2000
	ldr	r0, [r0]
	movw	r1, #0xe010
	add.w	r0, r0, r0, lsl #2
	movt	r1, #0xe000
	str	r0, [r1, #4]		@ delay 5 units
	str	r7, [r1, #8]
	ldr	r0, [r1]
	orr	r0, r0, #1
	str	r0, [r1]
	nop
7:	ldr	r0, [r1]
	and	r0, r0, #0x10001
	cmp	r0, #1
	bne.w	charge_debounce_done
	ldr	r0, [r1]
	and	r0, r0, #0x10001
	cmp	r0, #1
	bne.w	charge_debounce_done
	ldr	r0, [r1]
	and	r0, r0, #0x10001
	cmp	r0, #1
	bne.w	charge_debounce_done
	ldr	r0, [r1]
	and	r0, r0, #0x10001
	cmp	r0, #1
	beq.n	7b
	b.w	charge_debounce_done
	.size	charge_tick, . - charge_tick

@ ----------------------------------------------------------------------------
@ key_matrix_mask - returns r0 = the 15-bit key mask of one scan of the key pins. An instruction
@ copy of the scan part of the key scanner fn_080400b8 (keys_26.s, its start up to .L08040374:
@ pin setup through set_nibble_fields_from_bit_mask, the 4-bit row code, the three tbb switches),
@ with the mask built in the halfword V2 + V2_CH_SCAN instead of 0x20002D56, so the key task's
@ state (0x20002D56, the debounce counters at 0x20002D58) is not touched; fn_080400b8 itself is
@ unchanged. Bit 0 = PC8 low (power key). Leaves the key pins configured as the scanner does.
@ AAPCS: keeps r4-r11, clobbers r1-r3, r12, lr (set_nibble_fields_from_bit_mask), 56 bytes of stack.
@ Used only by charge_tick while the screen is off (design r2 2.7).
@ ----------------------------------------------------------------------------
	.global	key_matrix_mask
	.thumb_func
	.type	key_matrix_mask, %function
key_matrix_mask:
	push.w {r4, r5, r6, r7, r8, r9, r10, r11, lr}
	sub sp, #0x14
	movw r11, #((V2 + V2_CH_SCAN) & 0xffff)
	movw r5, #0x1008
	movs r0, #0
	movt r11, #((V2 + V2_CH_SCAN) >> 16)
	movt r5, #0x4001
	strb.w r0, [sp, #0xa]
	strh.w r0, [r11]
	ldr r0, [r5]
	lsls r0, r0, #0x17
	bmi.n .Lkm_080400ea
	ldrh.w r0, [r11]
	orr.w r0, r0, #1
	strh.w r0, [r11]
.Lkm_080400ea:
	movw r9, #0x800
	movt r9, #0x4001
	ldr.w r0, [r9, #0x408]
	lsls r0, r0, #0x18
	bpl.n .Lkm_08040106
	ldrh.w r0, [r11]
	orr.w r0, r0, #0x40
	strh.w r0, [r11]
.Lkm_08040106:
	ldr r0, [r5]
	lsls r0, r0, #0x12
	bmi.n .Lkm_08040118
	ldrh.w r0, [r11]
	orr.w r0, r0, #0x400
	strh.w r0, [r11]
.Lkm_08040118:
	movw r0, #0x1800
	movt r0, #0x100
	str r0, [sp, #0x10]
	movs r0, #0x80
	add r6, sp, #0xc
	movw r10, #0x1800
	str r0, [sp, #0xc]
	mov r0, r9
	mov r1, r6
	movt r10, #0x4001
	bl set_nibble_fields_from_bit_mask
	movs r0, #1
	str r0, [sp, #0xc]
	add.w r0, r9, #0x400
	mov r1, r6
	str r0, [sp, #4]
	bl set_nibble_fields_from_bit_mask
	movs r0, #0x20
	sub.w r7, r5, #8
	str r0, [sp, #0xc]
	mov r0, r7
	mov r1, r6
	bl set_nibble_fields_from_bit_mask
	movs r0, #4
	str r0, [sp, #0xc]
	mov r0, r10
	mov r1, r6
	bl set_nibble_fields_from_bit_mask
	movw r0, #0x1028
	strh.w r0, [sp, #0x11]
	mov.w r0, #0x100
	str r0, [sp, #0xc]
	mov r0, r9
	mov r1, r6
	bl set_nibble_fields_from_bit_mask
	mov.w r4, #0x400
	mov r0, r7
	mov r1, r6
	str r4, [sp, #0xc]
	bl set_nibble_fields_from_bit_mask
	mov.w r8, #8
	mov r0, r10
	mov r1, r6
	str.w r8, [sp, #0xc]
	bl set_nibble_fields_from_bit_mask
	mov.w r3, #0x100
	movs r0, #0
	str.w r8, [r10, #0x14]
	str.w r3, [r9, #0x14]
	str r4, [r5, #0xc]
	strb.w r0, [sp, #0xb]
	ldr.w r0, [r9, #8]
	ldrb.w r1, [sp, #0xb]
	mvns r0, r0
	uxtb r0, r0
	orr.w r0, r1, r0, lsr #7
	strb.w r0, [sp, #0xb]
	ldr r0, [r5]
	movs r1, #2
	ldrb.w r2, [sp, #0xb]
	bic.w r0, r1, r0, lsr #4
	orrs r0, r2
	strb.w r0, [sp, #0xb]
	ldr.w r0, [r9, #0x408]
	ldrb.w r1, [sp, #0xb]
	movs r2, #4
	bic.w r0, r2, r0, lsl #2
	orrs r0, r1
	strb.w r0, [sp, #0xb]
	ldr.w r0, [r10, #8]
	ldrb.w r1, [sp, #0xb]
	bic.w r0, r8, r0, lsl #1
	orrs r0, r1
	strb.w r0, [sp, #0xb]
	ldrb.w r0, [sp, #0xb]
	cmp r0, #1
	beq.n .Lkm_0804021a
	ldrb.w r0, [sp, #0xb]
	cmp r0, #2
	beq.n .Lkm_0804021a
	ldrb.w r0, [sp, #0xb]
	cmp r0, #4
	beq.n .Lkm_0804021a
	ldrb.w r0, [sp, #0xb]
	cmp r0, #8
	bne.w .Lkm_08040374
.Lkm_0804021a:
	movw r0, #0x1800
	movt r0, #0x100
	add r6, sp, #0xc
	strd r3, r0, [sp, #0xc]
	mov r0, r9
	mov r1, r6
	bl set_nibble_fields_from_bit_mask
	mov r0, r7
	mov r1, r6
	str r4, [sp, #0xc]
	bl set_nibble_fields_from_bit_mask
	mov r0, r10
	mov r1, r6
	str.w r8, [sp, #0xc]
	bl set_nibble_fields_from_bit_mask
	movw r0, #0x1028
	strh.w r0, [sp, #0x11]
	mov.w r8, #0x80
	mov r0, r9
	mov r1, r6
	str.w r8, [sp, #0xc]
	bl set_nibble_fields_from_bit_mask
	ldr r0, [sp, #4]
	movs r4, #1
	mov r1, r6
	str r4, [sp, #0xc]
	bl set_nibble_fields_from_bit_mask
	movs r5, #0x20
	mov r0, r7
	mov r1, r6
	str r5, [sp, #0xc]
	bl set_nibble_fields_from_bit_mask
	movs r7, #4
	mov r0, r10
	mov r1, r6
	str r7, [sp, #0xc]
	bl set_nibble_fields_from_bit_mask
	movw r2, #0x1008
	movw r0, #0xfc0c
	movt r2, #0x4001
	movt r0, #0xffff
	str.w r8, [r9, #0x14]
	str r5, [r2, #0xc]
	str r4, [r2, r0]
	str.w r7, [r10, #0x14]
	ldr.w r0, [r10, #8]
	lsls r0, r0, #0x1c
	bmi.n .Lkm_080402e6
	ldrb.w r0, [sp, #0xb]
	subs r0, #1
	cmp r0, #7
	bhi.n .Lkm_080402e6
	tbb [pc, r0]
.Lkm_080402b4:
	.byte (.Lkm_080402bc - .Lkm_080402b4)/2
	.byte (.Lkm_080402c6 - .Lkm_080402b4)/2
	.byte (.Lkm_080402e6 - .Lkm_080402b4)/2
	.byte (.Lkm_080402d0 - .Lkm_080402b4)/2
	.byte (.Lkm_080402e6 - .Lkm_080402b4)/2
	.byte (.Lkm_080402e6 - .Lkm_080402b4)/2
	.byte (.Lkm_080402e6 - .Lkm_080402b4)/2
	.byte (.Lkm_080402da - .Lkm_080402b4)/2
.Lkm_080402bc:
	ldrh.w r0, [r11]
	orr.w r0, r0, #0x80
	b.n .Lkm_080402e2
.Lkm_080402c6:
	ldrh.w r0, [r11]
	orr.w r0, r0, #0x800
	b.n .Lkm_080402e2
.Lkm_080402d0:
	ldrh.w r0, [r11]
	orr.w r0, r0, #0x100
	b.n .Lkm_080402e2
.Lkm_080402da:
	ldrh.w r0, [r11]
	orr.w r0, r0, #0x200
.Lkm_080402e2:
	strh.w r0, [r11]
.Lkm_080402e6:
	ldr.w r0, [r9, #8]
	lsls r0, r0, #0x17
	bmi.n .Lkm_0804032e
	ldrb.w r0, [sp, #0xb]
	subs r0, #1
	cmp r0, #7
	bhi.n .Lkm_0804032e
	tbb [pc, r0]
.Lkm_080402fc:
	.byte (.Lkm_08040304 - .Lkm_080402fc)/2
	.byte (.Lkm_0804030e - .Lkm_080402fc)/2
	.byte (.Lkm_0804032e - .Lkm_080402fc)/2
	.byte (.Lkm_08040318 - .Lkm_080402fc)/2
	.byte (.Lkm_0804032e - .Lkm_080402fc)/2
	.byte (.Lkm_0804032e - .Lkm_080402fc)/2
	.byte (.Lkm_0804032e - .Lkm_080402fc)/2
	.byte (.Lkm_08040322 - .Lkm_080402fc)/2
.Lkm_08040304:
	ldrh.w r0, [r11]
	orr.w r0, r0, #0x20
	b.n .Lkm_0804032a
.Lkm_0804030e:
	ldrh.w r0, [r11]
	orr.w r0, r0, #0x10
	b.n .Lkm_0804032a
.Lkm_08040318:
	ldrh.w r0, [r11]
	orr.w r0, r0, #8
	b.n .Lkm_0804032a
.Lkm_08040322:
	ldrh.w r0, [r11]
	orr.w r0, r0, #0x2000
.Lkm_0804032a:
	strh.w r0, [r11]
.Lkm_0804032e:
	ldr r0, [r2]
	lsls r0, r0, #0x15
	bmi.n .Lkm_08040374
	ldrb.w r0, [sp, #0xb]
	subs r0, #1
	cmp r0, #7
	bhi.n .Lkm_08040374
	tbb [pc, r0]
.Lkm_08040342:
	.byte (.Lkm_0804034a - .Lkm_08040342)/2
	.byte (.Lkm_08040354 - .Lkm_08040342)/2
	.byte (.Lkm_08040374 - .Lkm_08040342)/2
	.byte (.Lkm_0804035e - .Lkm_08040342)/2
	.byte (.Lkm_08040374 - .Lkm_08040342)/2
	.byte (.Lkm_08040374 - .Lkm_08040342)/2
	.byte (.Lkm_08040374 - .Lkm_08040342)/2
	.byte (.Lkm_08040368 - .Lkm_08040342)/2
.Lkm_0804034a:
	ldrh.w r0, [r11]
	orr.w r0, r0, #0x1000
	b.n .Lkm_08040370
.Lkm_08040354:
	ldrh.w r0, [r11]
	orr.w r0, r0, #4
	b.n .Lkm_08040370
.Lkm_0804035e:
	ldrh.w r0, [r11]
	orr.w r0, r0, #0x4000
	b.n .Lkm_08040370
.Lkm_08040368:
	ldrh.w r0, [r11]
	orr.w r0, r0, #2
.Lkm_08040370:
	strh.w r0, [r11]
.Lkm_08040374:					@ end of the copied scan: return the mask
	ldrh.w r0, [r11]
	add sp, #0x14
	pop.w {r4, r5, r6, r7, r8, r9, r10, r11, pc}
	.size	key_matrix_mask, . - key_matrix_mask
	.p2align 2
