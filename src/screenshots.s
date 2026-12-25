@ screenshots.s - the gallery marks of this firmware's screenshot list (design r2 2.2).
@ Part of the FNIRSI 2C53T firmware rewrite (hand-written Thumb-2 assembly).
@
@ V1.2.0 kept at most 48 screenshot numbers at 0x20000f1d.. and their marks in the 8 bytes
@ 0x20000f0a..0x20000f11 (byte = page cursor/6, bit = cursor%6, 6 bits per byte). This firmware
@ keeps up to 254 numbers in SHOT_LIST and 48 mark bytes in SHOT_SEL (43 in use: 254 / 6 rounded
@ up), in the RAM block taken out of the allocator pool (src/parts/reserved_ram.inc). The key
@ handlers that cleared, filled or tested the 8 bytes inline call these routines instead
@ (ui_keys_67.s, ui_keys_68.s); the bit set / clear and the drawing address SHOT_SEL directly.
	.syntax unified
	.arch armv7e-m
	.fpu fpv4-sp-d16
	.thumb

	.include "src/parts/reserved_ram.inc"

	.equ	SHOT_COUNT_B,	0x20000F13	@ screenshot count (scan_capture_files result; ui_pages_70.s)

	.section .text.screenshots,"ax",%progbits
	.p2align 2

@ ----------------------------------------------------------------------------
@ sel_clear - all 48 bytes of SHOT_SEL := 0. Replaces V1.2.0's two `str.w rX` of 0 to the words
@ 0x20000f0a / 0x20000f0e at the six clear sites (ui_keys_67.s fn_0800d120, fn_0800d548,
@ fn_0800d834; ui_keys_68.s fn_0800e2f4, fn_0800e3e4, fn_0800e4f4; each pushes lr in its
@ prologue, so the bl is free). Keeps every register r0-r12 and the flags (APSR saved with mrs
@ and restored with msr), so the code around each site sees what it saw after the two stores.
@ Uses 16 bytes of stack.
@ ----------------------------------------------------------------------------
	.global	sel_clear
	.thumb_func
	.type	sel_clear, %function
sel_clear:
	push	{r0, r1, r2, r3}
	mrs	r3, apsr
	movw	r0, #(SHOT_SEL & 0xffff)
	movt	r0, #(SHOT_SEL >> 16)
	movs	r1, #0
	movs	r2, #48
1:	subs	r2, #4
	str	r1, [r0, r2]
	bne	1b
	msr	apsr_nzcvq, r3
	pop	{r0, r1, r2, r3}
	bx	lr
	.size	sel_clear, . - sel_clear

@ ----------------------------------------------------------------------------
@ sel_fill - r1 = 0: all marks cleared; r1 != 0: every screenshot marked. With c = count byte
@ 0x20000f13 (at most 254): byte j of SHOT_SEL := 0x3F while page j is full (6 * (j + 1) <= c),
@ (1 << (c % 6)) - 1 for the page that holds the last screenshots, 0 for the pages after it, so no
@ mark is ever set at or above the count (the delete loop of ui_pages_71.s relies on that).
@ Replaces V1.2.0's two `str.w r1` (r1 = 0 or 0x3f3f3f3f) to 0x20000f0a / 0x20000f0e in the
@ select-all key (ui_keys_67.s fn_0800d2f8, which pushes lr). Keeps every register r0-r12 and the
@ flags. Uses 24 bytes of stack.
@ ----------------------------------------------------------------------------
	.global	sel_fill
	.thumb_func
	.type	sel_fill, %function
sel_fill:
	push	{r0, r1, r2, r3, r4, lr}
	mrs	r4, apsr
	movw	r0, #(SHOT_SEL & 0xffff)
	movt	r0, #(SHOT_SEL >> 16)
	movs	r2, #0				@ r2 = screenshots still to mark (0: clear)
	cbz	r1, 2f
	movw	r2, #(SHOT_COUNT_B & 0xffff)
	movt	r2, #(SHOT_COUNT_B >> 16)
	ldrb	r2, [r2]
	cmp	r2, #SHOT_MAX
	it	hi
	movhi	r2, #SHOT_MAX
2:	movs	r3, #0				@ r3 = byte index j
3:	movs	r1, #0x3f			@ a full page
	cmp	r2, #6
	bhs	4f
	movs	r1, #1				@ the last page: its r2 lowest bits; 0 after it
	lsls	r1, r2
	subs	r1, #1
4:	strb	r1, [r0, r3]
	cmp	r2, #6
	ite	hs
	subhs	r2, #6
	movlo	r2, #0
	adds	r3, #1
	cmp	r3, #48
	blo	3b
	msr	apsr_nzcvq, r4
	pop	{r0, r1, r2, r3, r4, pc}
	.size	sel_fill, . - sel_fill

@ ----------------------------------------------------------------------------
@ sel_any - returns r1 = the OR of the 43 mark bytes of SHOT_SEL in use, and Z set exactly when it
@ is 0 (cmp r1, #0 last: the caller's beq tests it, critique N3). Replaces V1.2.0's inline OR of
@ the 8 bytes 0x20000f0a..0x20000f11 in ui_keys_67.s fn_0800d418 (which pushes lr). Keeps r0 and
@ r2-r12. Uses 16 bytes of stack.
@ ----------------------------------------------------------------------------
	.global	sel_any
	.thumb_func
	.type	sel_any, %function
sel_any:
	push	{r0, r2, r3, r4}
	movw	r0, #(SHOT_SEL & 0xffff)
	movt	r0, #(SHOT_SEL >> 16)
	movs	r1, #0
	movs	r2, #SHOT_PAGES
1:	subs	r2, #1
	ldrb	r3, [r0, r2]
	orrs	r1, r3
	cmp	r2, #0
	bne	1b
	pop	{r0, r2, r3, r4}
	cmp	r1, #0
	bx	lr
	.size	sel_any, . - sel_any
	.p2align 2
