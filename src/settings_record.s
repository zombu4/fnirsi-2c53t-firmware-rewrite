@ settings_record.s - the settings record of this firmware in the settings page, bytes 0x130..0x13F
@ (design r2 2.1, owner decision 1, 2026-12-25), and the boot step that loads it (design r2 2.3 / 2.4).
@ Part of the FNIRSI 2C53T firmware rewrite (hand-written Thumb-2 assembly).
@
@ Record (16 bytes, REC_* in src/parts/reserved_ram.inc):
@   0x130 u32 magic 0x52534332 ("2CSR")   0x134 version 1   0x135 length 3
@   0x136 last instrument 0..3 (UI page 1 meter, 2 scope, 3 generator; 0 none)
@   0x137 meter function 0..12 (PROTOCOL.md DMM_FUNCTION code) or 0xFF (none)
@   0x138 grid brightness 1..10   0x139..0x13E 0   0x13F check: the 16 bytes sum to 0x5A (mod 256)
@ Calibration: the vendor packer writes 0x000..0x12F only (settings_53.s) and is unchanged; 0x140..0x7FF
@ are programmed from the page copy as before; V1.2.0 wrote heap leftovers to 0x130..0x1FF at every
@ save (settings_53.s header), so these 16 bytes held nothing. The record changes only when one of
@ its fields changes, so it adds at most the one page erase per power-off that V1.2.0 always did.
	.syntax unified
	.arch armv7e-m
	.fpu fpv4-sp-d16
	.thumb

	.include "src/parts/reserved_ram.inc"

	.equ	UI_PAGE_B,	0x20001060	@ UI page byte, bit 7 = low battery (usb_ctl.s build_state)
	.equ	STARTUP_B,	0x2000105C	@ Startup on Boot choice 0..4 (ui_keys_66.s, ui_pages_77.s case 1)

	.section .text.settings_record,"ax",%progbits
	.p2align 2

@ ----------------------------------------------------------------------------
@ record_read - r0 = address of a 16-byte record (flash page or buffer). Returns r0 = last
@ instrument 0..3, r1 = meter function 0..12 or 0xFF, r2 = grid level 1..10. Any mismatch of
@ magic, version, length or check, or any field out of range, returns the defaults 0, 0xFF, 5.
@ Leaf; clobbers r3, r12 and the flags; keeps r4-r11, lr. (design r2 2.1)
@ ----------------------------------------------------------------------------
	.global	record_read
	.thumb_func
	.type	record_read, %function
record_read:
	ldr	r1, [r0, #0]
	movw	r2, #(REC_MAGIC & 0xffff)
	movt	r2, #(REC_MAGIC >> 16)
	cmp	r1, r2
	bne	8f
	ldrh	r1, [r0, #4]			@ version | length << 8
	movw	r2, #(REC_VERSION | (REC_LENGTH << 8))
	cmp	r1, r2
	bne	8f
	movs	r1, #0				@ sum of the 16 bytes
	movs	r2, #0
1:	ldrb	r3, [r0, r2]
	add	r1, r1, r3
	adds	r2, #1
	cmp	r2, #16
	blo	1b
	uxtb	r1, r1
	cmp	r1, #REC_CHECK
	bne	8f
	ldrb	r3, [r0, #6]			@ last instrument
	cmp	r3, #3
	bhi	8f
	ldrb	r1, [r0, #7]			@ meter function
	cmp	r1, #12
	bls	2f
	cmp	r1, #0xff
	bne	8f
2:	ldrb	r2, [r0, #8]			@ grid level
	sub	r12, r2, #1
	cmp	r12, #9
	bhi	8f
	mov	r0, r3
	bx	lr
8:	movs	r0, #0
	movs	r1, #0xff
	movs	r2, #5
	bx	lr
	.size	record_read, . - record_read

@ ----------------------------------------------------------------------------
@ record_pack - writes the record into the settings buffer r10 at 0x130..0x13F. Called first in
@ settings_pack_done (storage.s, after its push of r0-r3, r5, lr), which then compares the whole
@ 0x200-byte buffer with the page: an unchanged record adds no erase. The buffer starts as the page's
@ first 0x200 bytes (settings_buffer_alloc). Only buffer bytes 0x130..0x13F are written.
@ - Marker byte [r10] != 0x55 (factory reset, save_settings_to_flash with another parameter):
@   the defaults 0 / 0xFF / 5.
@ - Else, UI page byte bit 7 set (low battery): nothing is written, the buffer keeps the page's
@   bytes, so the record never causes an erase on low battery (critique N4).
@ - Else the page's record (record_read of buffer + 0x130; defaults when it is not valid) with:
@   function := FSAVE - 1 when FSAVE is 1..13 (0: not loaded, the page's function is kept; n5);
@   grid := GRIDLVL, 0 -> 5, above 10 -> 10; last instrument := LMODE when it is 1..3, whatever
@   the startup choice (owner decision 4, 2026-12-25: "Always").
@ Then magic, version, length, the three fields, six zero bytes and the check byte.
@ Uses r0-r3, r12 (settings_pack_done restores r0-r3); keeps r4-r11 (r4 pushed here, r5-r11 unused).
@ ----------------------------------------------------------------------------
	.global	record_pack
	.thumb_func
	.type	record_pack, %function
record_pack:
	push	{r4, lr}
	ldrb.w	r0, [r10, #0]			@ marker
	cmp	r0, #0x55
	beq	1f
	movs	r0, #0				@ factory reset: defaults
	movs	r1, #0xff
	movs	r2, #5
	b	5f
1:	movw	r3, #(UI_PAGE_B & 0xffff)
	movt	r3, #(UI_PAGE_B >> 16)
	ldrb	r3, [r3]
	tst	r3, #0x80
	bne	9f				@ low battery: buffer bytes 0x130..0x13F as copied
	add	r0, r10, #REC_OFF
	bl	record_read			@ r0 last instrument, r1 function, r2 grid of the page
	movw	r3, #(V2 & 0xffff)
	movt	r3, #(V2 >> 16)
	ldrb	r12, [r3, #V2_FSAVE]
	sub	r4, r12, #1			@ FSAVE 1..13 -> function 0..12
	cmp	r4, #12
	it	ls
	movls	r1, r4				@ (FSAVE 0 gives 0xFFFFFFFF: page's function kept)
	ldrb	r2, [r3, #V2_GRIDLVL]
	cmp	r2, #0
	it	eq
	moveq	r2, #5
	cmp	r2, #10
	it	hi
	movhi	r2, #10
	ldrb	r12, [r3, #V2_LMODE]
	sub	r4, r12, #1
	cmp	r4, #2
	it	ls
	movls	r0, r12				@ last instrument 1..3 kept always
5:	add	r3, r10, #REC_OFF
	movw	r12, #(REC_MAGIC & 0xffff)
	movt	r12, #(REC_MAGIC >> 16)
	str	r12, [r3, #0]
	movw	r12, #(REC_VERSION | (REC_LENGTH << 8))
	strh	r12, [r3, #4]
	strb	r0, [r3, #6]
	strb	r1, [r3, #7]
	strb	r2, [r3, #8]
	movs	r12, #0
	strb	r12, [r3, #9]
	strh	r12, [r3, #10]
	strh	r12, [r3, #12]
	strb	r12, [r3, #14]
	movs	r0, #0				@ sum of bytes 0..14
	movs	r1, #0
6:	ldrb	r2, [r3, r1]
	add	r0, r0, r2
	adds	r1, #1
	cmp	r1, #15
	blo	6b
	rsb	r0, r0, #REC_CHECK		@ byte 15 makes the sum 0x5A
	strb	r0, [r3, #15]
9:	pop	{r4, pc}
	.size	record_pack, . - record_pack

@ ----------------------------------------------------------------------------
@ startup_mode_get - boot step of system_bring_up (system_bring_up_p4.inc), a bl in place of
@ V1.2.0's `ldrb.w r0, [r10, #0xf64]` (the Startup on Boot byte 0x2000105C), same size. Reads the
@ record of the settings page (record_read of 0x08006130) into V2: LMODE := last instrument,
@ FSAVE := function + 1 (0xFF gives 0: none), GRIDLVL := grid level. Returns r0 = the startup
@ mode the boot code dispatches on: choice s = byte 0x2000105C; s <= 3 -> s; s = 4 ("Last used")
@ -> LMODE (0 when none yet: the main menu, as choice 0); s > 4 -> 0. Keeps every register but
@ r0 (the flags are not used by the boot code: cbz follows). (design r2 2.3, 2.4)
@ ----------------------------------------------------------------------------
	.global	startup_mode_get
	.thumb_func
	.type	startup_mode_get, %function
startup_mode_get:
	push	{r1, r2, r3, r4, r12, lr}
	movw	r0, #((SETTINGS_PAGE + REC_OFF) & 0xffff)
	movt	r0, #((SETTINGS_PAGE + REC_OFF) >> 16)
	bl	record_read
	movw	r3, #(V2 & 0xffff)
	movt	r3, #(V2 >> 16)
	strb	r0, [r3, #V2_LMODE]
	adds	r1, #1				@ 0xFF -> 0x100: the byte stores 0
	strb	r1, [r3, #V2_FSAVE]
	strb	r2, [r3, #V2_GRIDLVL]
	movw	r1, #(STARTUP_B & 0xffff)
	movt	r1, #(STARTUP_B >> 16)
	ldrb	r0, [r1]
	cmp	r0, #4
	blo	9f				@ 0..3 as V1.2.0
	ite	eq
	ldrbeq	r0, [r3, #V2_LMODE]		@ 4: the instrument used last
	movne	r0, #0				@ above 4: main menu
9:	pop	{r1, r2, r3, r4, r12, pc}
	.size	startup_mode_get, . - startup_mode_get
	.p2align 2
