@ usercal.s - software calibration of the multimeter readings, the Settings items "Calibration" and
@ "Shortcuts", the long-press shortcuts, the page-independent screenshot and their file
@ 2:/Settings/USERCAL.BIN (design r4.2 / r4.3 with the corrections adopted and round 2).
@ Part of the FNIRSI 2C53T firmware rewrite (hand-written Thumb-2 assembly).
@
@ State: the V4 bytes (src/parts/reserved_ram.inc) and one block of UC_BLOCK_SIZE bytes from the
@ allocator, taken at boot and kept. The settings page 0x08006000 is neither written nor read here.
@
@ Calibration entry (UC_ENTRY bytes): byte 0 function 0..12 (PROTOCOL.md DMM_FUNCTION code, both
@ temperature units as 7), 1 sub-function 0x2000102E (0 for temperature), 2 unit step 0x2000102F
@ (0 for temperature), 3 decimal places 0x2000102C; +4 f32 gain 0.9..1.1; +8 f32 offset in the unit
@ of the step (degrees C for temperature), at most 1000 counts of the last place. The corrected
@ reading is value * gain + offset; the first four bytes are the entry's key word.
@
@ File: u32 magic "UCAL", u8 version 1, u8 entry count 0..48, u16 0, the entries, 7 shortcut bytes,
@ one 0, u32 sum of all bytes before it. The filesystem layer has no rename, so a save writes the
@ file and reads it back; a file that fails any check at boot is ignored.
@
@ Shortcut action codes: 0 none, 1 screenshot; meter rows also 2 relative, 3 hold, 4 calibration,
@ 5..17 meter function 0..12; generator rows also 18..30 waveform 0..12; 31 trend view (every
@ row). Rows 0..3: meter long codes 16, 20, 21, 23 (default of row 3: 31, else 0); rows 4..6:
@ generator long codes 16, 20, 21.

	.syntax unified
	.arch armv7e-m
	.fpu fpv4-sp-d16
	.thumb

	.include "src/parts/usb_ctl.inc"
	.include "src/parts/reserved_ram.inc"

	.equ	RAM_BASE,	0x200000F8	@ base of the offsets below
	.equ	O_PLACES,	0xf34		@ 0x2000102C decimal places of the reading
	.equ	O_STATUS,	0xf35		@ 0x2000102D 0 = a number
	.equ	O_SUB,		0xf36		@ 0x2000102E
	.equ	O_STEP,		0xf37		@ 0x2000102F
	.equ	O_UNIT,		0xf38		@ 0x20001030 unit text index, 0xFF none
	.equ	O_TUNIT,	0xf39		@ 0x20001031 non-zero: degrees F
	.equ	O_INDEX,	0xf2d		@ 0x20001025 meter index, 5 = temperature
	.equ	O_VALUE,	0xf30		@ 0x20001028 reading, f32

	.equ	VALUE_F,	0x20001028
	.equ	HOLD_B,		0x20001034
	.equ	REL_B,		0x20001035
	.equ	SET_SUB,	0x20001061	@ settings: 0 list, 1 item open
	.equ	SET_ITEM,	0x20001062	@ low nibble item, high nibble first row shown
	.equ	SET_VALUE,	0x20001063	@ row inside the open item
	.equ	KEY_REPEAT,	0x20002D50	@ halfword: bits of the keys that repeat
	.equ	LCD_SEM,	0x20002D84
	.equ	LCD_RECT,	0x20008350
	.equ	PATH_BUF,	0x20008360
	.equ	SHOT_STATE,	0x20000F08	@ 1 saving, 2 saved, 3 failed
	.equ	SHOT_NEXT,	0x20000F09
	.equ	SHOT_COUNT,	0x20000F13
	.equ	GEN_SHAPE,	0x20000F51

	.equ	UC_ENTRY,	12
	.equ	UC_GET_MAX,	40		@ entries in one USERCAL_GET answer
	.equ	UC_MAX,		48
	.equ	BL_COUNT,	0x000		@ block: u32 number of entries
	.equ	BL_ENTRIES,	0x004		@ 48 entries
	.equ	BL_RING,	0x244		@ 8 f32: the last raw readings of calibration mode
	.equ	BL_IMAGE,	0x264		@ file image (up to 596 bytes, 600 reserved)
	.equ	BL_VERIFY,	0x4C0		@ 64 bytes read back
	.equ	UC_BLOCK_SIZE,	0x500
	.equ	IMAGE_READ,	597		@ one byte more than the longest file
	.equ	UC_MAGIC,	0x4C414355	@ "UCAL"
	.equ	COLOUR_WHITE,	0xFFFF
	.equ	COLOUR_SEL,	0xFFE0
	.equ	FONT_SMALL,	0x200010E4

	.section .text.usercal,"ax",%progbits
	.p2align 2

@ ----------------------------------------------------------------------------
@ usercal_boot_load - boot step of system_bring_up (system_bring_up_p4.inc), after the file system
@ is mounted and before the scheduler starts: takes the block, then reads 2:/Settings/USERCAL.BIN
@ and installs it when every check passes (usercal_parse). No memory: no calibration and the
@ default shortcuts. Input / output: none. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	usercal_boot_load
	.thumb_func
	.type	usercal_boot_load, %function
usercal_boot_load:
	push	{r4, r5, r6, r7, r8, lr}
	sub	sp, #8
	ldr	r4, =V4
	movs	r0, #ACT_TREND			@ default shortcut: meter long 23 opens the trend
	strb	r0, [r4, #V4_UC_SC + 3]
	movw	r0, #UC_BLOCK_SIZE
	bl	alloc_units_of_32_bytes
	str	r0, [r4, #V4_UC_PTR]
	cmp	r0, #0
	beq	9f
	mov	r5, r0				@ r5 = block
	movs	r0, #0
	str	r0, [r5, #BL_COUNT]
	movw	r0, #0x102c			@ file object
	bl	alloc_units_of_32_bytes
	mov	r6, r0
	cmp	r0, #0
	beq	9f
	ldr	r1, =uc_path
	movs	r2, #1
	bl	file_open
	cmp	r0, #0
	bne	8f
	movs	r0, #0
	str	r0, [sp]
	mov	r0, r6
	add	r1, r5, #BL_IMAGE
	movw	r2, #IMAGE_READ
	mov	r3, sp
	bl	file_read
	mov	r7, r0
	mov	r0, r6
	bl	file_close
	cmp	r7, #0
	bne	8f
	add	r0, r5, #BL_IMAGE
	ldr	r1, [sp]
	bl	usercal_parse
8:	mov	r0, r6
	bl	free_units_of_32_bytes
9:	add	sp, #8
	pop	{r4, r5, r6, r7, r8, pc}

@ ----------------------------------------------------------------------------
@ usercal_parse - r0 = file image (word aligned), r1 = its length. Checks magic, version, count,
@ length, sum, every entry and every shortcut byte; when all pass, installs the entries and the
@ shortcuts (interrupts off). Output: r0 = 0 installed, 1 ignored. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	usercal_parse
	.thumb_func
	.type	usercal_parse, %function
usercal_parse:
	push	{r4, r5, r6, r7, r8, lr}
	mov	r4, r0				@ r4 = image
	mov	r5, r1				@ r5 = length
	cmp	r5, #20
	blo	9f
	ldr	r0, [r4, #0]
	ldr	r1, =UC_MAGIC
	cmp	r0, r1
	bne	9f
	ldrb	r0, [r4, #4]
	cmp	r0, #1
	bne	9f
	ldrb	r6, [r4, #5]			@ r6 = entries
	cmp	r6, #UC_MAX
	bhi	9f
	add	r0, r6, r6, lsl #1
	lsls	r0, r0, #2
	adds	r0, #20
	cmp	r0, r5
	bne	9f
	subs	r1, r5, #4			@ sum of the bytes before the sum word
	movs	r0, #0
	movs	r2, #0
1:	ldrb	r3, [r4, r2]
	add	r0, r0, r3
	adds	r2, #1
	cmp	r2, r1
	blo	1b
	ldr	r3, [r4, r1]
	cmp	r0, r3
	bne	9f
	add	r7, r4, #8			@ r7 = entry
	mov	r8, r6
2:	cmp	r8, #0
	beq	3f
	mov	r0, r7
	bl	usercal_check_entry
	cmp	r0, #0
	bne	9f
	adds	r7, #UC_ENTRY
	sub	r8, r8, #1
	b	2b
3:	mov	r8, #0				@ r7 = the shortcut bytes
4:	mov	r0, r8
	ldrb	r1, [r7, r8]
	bl	usercal_action_ok
	cmp	r0, #0
	beq	9f
	add	r8, r8, #1
	cmp	r8, #7
	blo	4b
	ldr	r0, =V4
	ldr	r1, [r0, #V4_UC_PTR]
	cmp	r1, #0
	beq	9f
	mrs	r12, primask
	cpsid	i
	movs	r2, #0				@ shortcuts
5:	ldrb	r3, [r7, r2]
	add	r5, r0, r2
	strb	r3, [r5, #V4_UC_SC]
	adds	r2, #1
	cmp	r2, #7
	blo	5b
	add	r2, r6, r6, lsl #1
	lsls	r2, r2, #2			@ entry bytes
	add	r3, r4, #8
	add	r5, r1, #BL_ENTRIES
	movs	r0, #0
6:	cmp	r0, r2
	bhs	7f
	ldr	r7, [r3, r0]
	str	r7, [r5, r0]
	adds	r0, #4
	b	6b
7:	str	r6, [r1, #BL_COUNT]
	msr	primask, r12
	movs	r0, #0
	pop	{r4, r5, r6, r7, r8, pc}
9:	movs	r0, #1
	pop	{r4, r5, r6, r7, r8, pc}

@ ----------------------------------------------------------------------------
@ usercal_check_entry - r0 = entry (any alignment). Output: r0 = 0 when function <= 12, places
@ <= 4, gain is in 0.9..1.1 and |offset| <= 1000 counts of the last place (a NaN or infinity
@ fails), else 1. Leaf; changes r1..r3, s0..s2 and the flags.
@ ----------------------------------------------------------------------------
	.global	usercal_check_entry
	.thumb_func
	.type	usercal_check_entry, %function
usercal_check_entry:
	ldrb	r1, [r0, #0]
	cmp	r1, #12
	bhi	9f
	ldrb	r2, [r0, #3]
	cmp	r2, #4
	bhi	9f
	ldr	r1, [r0, #4]			@ gain
	vmov	s0, r1
	movw	r3, #0x6666
	movt	r3, #0x3F66			@ 0.9
	vmov	s1, r3
	vcmp.f32	s0, s1
	vmrs	APSR_nzcv, fpscr
	blt	9f				@ below, or unordered
	movw	r3, #0xCCCD
	movt	r3, #0x3F8C			@ 1.1
	vmov	s1, r3
	vcmp.f32	s0, s1
	vmrs	APSR_nzcv, fpscr
	bhi	9f
	ldr	r1, [r0, #8]			@ offset
	vmov	s0, r1
	adr	r3, uc_p10
	ldr	r1, [r3, r2, lsl #2]
	vmov	s1, r1
	vmul.f32	s0, s0, s1		@ offset in counts
	vabs.f32	s0, s0
	movs	r1, #0
	movt	r1, #0x447A			@ 1000.0
	vmov	s1, r1
	vcmp.f32	s0, s1
	vmrs	APSR_nzcv, fpscr
	bhi	9f				@ above, or unordered
	movs	r0, #0
	bx	lr
9:	movs	r0, #1
	bx	lr

	.p2align 2
uc_p10:	.word	0x3F800000, 0x41200000, 0x42C80000, 0x447A0000, 0x461C4000	@ 1, 10, 100, 1000, 10000

@ ----------------------------------------------------------------------------
@ usercal_action_ok - r0 = shortcut row 0..6, r1 = action code. Output: r0 = 1 when the row can
@ hold the code, else 0. Leaf; changes the flags only besides r0.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	usercal_action_ok, %function
usercal_action_ok:
	cmp	r1, #1
	bls	8f
	cmp	r1, #ACT_TREND			@ every row
	beq	8f
	cmp	r0, #4
	bhs	1f
	cmp	r1, #17				@ meter rows 2..17
	bls	8f
	b	9f
1:	cmp	r1, #18				@ generator rows 18..30
	blo	9f
	cmp	r1, #30
	bls	8f
9:	movs	r0, #0
	bx	lr
8:	movs	r0, #1
	bx	lr

@ ----------------------------------------------------------------------------
@ usercal_find - r0 = key word. Output: r0 = address of its entry, or 0. The caller holds
@ interrupts off and has seen a block. Leaf; changes r1..r3 and the flags.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	usercal_find, %function
usercal_find:
	ldr	r1, =V4
	ldr	r1, [r1, #V4_UC_PTR]
	ldr	r2, [r1, #BL_COUNT]
	adds	r1, #BL_ENTRIES
1:	cmp	r2, #0
	beq	9f
	ldr	r3, [r1]
	cmp	r3, r0
	beq	8f
	adds	r1, #UC_ENTRY
	subs	r2, #1
	b	1b
8:	mov	r0, r1
	bx	lr
9:	movs	r0, #0
	bx	lr

@ ----------------------------------------------------------------------------
@ usercal_put - r0 = key word, r1 = gain bits, r2 = offset bits: replaces the key's entry or
@ appends one (interrupts off). Output: r0 = 0 stored, 1 table full or no block. Does not mark
@ the file for saving. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	usercal_put
	.thumb_func
	.type	usercal_put, %function
usercal_put:
	push	{r4, r5, r6, r7, r8, lr}
	mov	r4, r0
	mov	r5, r1
	mov	r6, r2
	ldr	r7, =V4
	ldr	r7, [r7, #V4_UC_PTR]
	cmp	r7, #0
	beq	9f
	mrs	r8, primask
	cpsid	i
	bl	usercal_find
	cmp	r0, #0
	bne	2f
	ldr	r1, [r7, #BL_COUNT]
	cmp	r1, #UC_MAX
	bhs	8f
	add	r0, r1, r1, lsl #1
	add	r0, r7, r0, lsl #2
	adds	r0, #BL_ENTRIES
	adds	r1, #1
	str	r1, [r7, #BL_COUNT]
2:	str	r4, [r0, #0]
	str	r5, [r0, #4]
	str	r6, [r0, #8]
	msr	primask, r8
	movs	r0, #0
	pop	{r4, r5, r6, r7, r8, pc}
8:	msr	primask, r8
9:	movs	r0, #1
	pop	{r4, r5, r6, r7, r8, pc}

@ ----------------------------------------------------------------------------
@ usercal_remove - r0 = key word: removes its entry, the last entry takes its place (interrupts
@ off). Output: r0 = 1 removed, 0 no such entry. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	usercal_remove
	.thumb_func
	.type	usercal_remove, %function
usercal_remove:
	push	{r4, r5, r6, lr}
	ldr	r4, =V4
	ldr	r4, [r4, #V4_UC_PTR]
	cmp	r4, #0
	beq	9f
	mrs	r5, primask
	cpsid	i
	bl	usercal_find
	cmp	r0, #0
	beq	8f
	ldr	r1, [r4, #BL_COUNT]
	subs	r1, #1
	str	r1, [r4, #BL_COUNT]
	add	r2, r1, r1, lsl #1
	add	r2, r4, r2, lsl #2
	adds	r2, #BL_ENTRIES			@ the last entry
	ldr	r3, [r2, #0]
	str	r3, [r0, #0]
	ldr	r3, [r2, #4]
	str	r3, [r0, #4]
	ldr	r3, [r2, #8]
	str	r3, [r0, #8]
	msr	primask, r5
	movs	r0, #1
	pop	{r4, r5, r6, pc}
8:	msr	primask, r5
9:	movs	r0, #0
	pop	{r4, r5, r6, pc}

@ ----------------------------------------------------------------------------
@ usercal_clear - removes every entry and marks the file for saving. Leaf; changes r0, r1 and the
@ flags.
@ ----------------------------------------------------------------------------
	.global	usercal_clear
	.thumb_func
	.type	usercal_clear, %function
usercal_clear:
	ldr	r0, =V4
	movs	r1, #1
	strb	r1, [r0, #V4_UC_DIRTY]
	ldr	r0, [r0, #V4_UC_PTR]
	cbz	r0, 1f
	movs	r1, #0
	str	r1, [r0, #BL_COUNT]
1:	bx	lr

	.ltorg

@ ----------------------------------------------------------------------------
@ usercal_get - r0 = first entry wanted, r1 = destination: copies up to UC_GET_MAX entries from
@ there (interrupts off). Output: r0 = entries in the table, r1 = entries copied. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	usercal_get
	.thumb_func
	.type	usercal_get, %function
usercal_get:
	push	{r4, r5, r6, lr}
	ldr	r4, =V4
	ldr	r4, [r4, #V4_UC_PTR]
	mov	r5, r0				@ r5 = first
	movs	r0, #0
	movs	r2, #0				@ r2 = entries copied
	cbz	r4, 9f
	mrs	r6, primask
	cpsid	i
	ldr	r0, [r4, #BL_COUNT]
	cmp	r5, r0
	bhs	8f
	subs	r2, r0, r5
	cmp	r2, #UC_GET_MAX
	it	hi
	movhi	r2, #UC_GET_MAX
	add	r3, r5, r5, lsl #1
	add	r4, r4, r3, lsl #2
	adds	r4, #BL_ENTRIES
	add	r3, r2, r2, lsl #1
	lsls	r3, r3, #2			@ bytes
	movs	r5, #0
1:	ldrb	r12, [r4, r5]
	strb	r12, [r1, r5]
	adds	r5, #1
	cmp	r5, r3
	blo	1b
8:	msr	primask, r6
9:	mov	r1, r2
	pop	{r4, r5, r6, pc}

@ ----------------------------------------------------------------------------
@ usercal_save - display task only (also inside its jobs): writes 2:/Settings/USERCAL.BIN when
@ V4_UC_DIRTY is set. With no entry and no shortcut the file is deleted instead. The file is read
@ back and compared. Output: r0 = 0 saved (or nothing to save), 3 no block or the host has the
@ drive (stays marked), 5 file error (stays marked). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	usercal_save
	.thumb_func
	.type	usercal_save, %function
usercal_save:
	push	{r4, r5, r6, r7, r8, r9, r10, lr}
	sub	sp, #8
	ldr	r4, =V4
	ldr	r5, [r4, #V4_UC_PTR]		@ r5 = block
	movs	r0, #3
	cmp	r5, #0
	beq	99f
	ldrb	r0, [r4, #V4_UC_DIRTY]
	cmp	r0, #0
	beq	99f				@ r0 = 0
	bl	storage_lock			@ held to 98: storage_share (usb task) cannot hand the
	ldr	r0, =V				@ drive to the host between two file calls
	ldrb	r0, [r0, #V_HOSTDRV]
	cmp	r0, #0
	it	ne
	movne	r0, #3
	bne	98f
	strb	r0, [r4, #V4_UC_DIRTY]		@ r0 = 0; a change made from here on marks it again
	movw	r0, #0x102c
	bl	alloc_units_of_32_bytes
	mov	r6, r0				@ r6 = file object
	cmp	r0, #0
	beq	95f
	ldr	r1, [r5, #BL_COUNT]		@ anything to keep?
	movs	r2, #0
1:	add	r3, r4, r2
	ldrb	r3, [r3, #V4_UC_SC]
	cmp	r2, #3				@ row 3 counts when it is not its default
	it	eq
	eoreq	r3, r3, #ACT_TREND
	orrs	r1, r3
	adds	r2, #1
	cmp	r2, #7
	blo	1b
	cmp	r1, #0
	bne	3f
	ldr	r0, =PATH_BUF			@ nothing: delete the file
	ldr	r1, =uc_path
2:	ldrb	r2, [r1], #1
	strb	r2, [r0], #1
	cmp	r2, #0
	bne	2b
	bl	path_delete
	mov	r0, r6
	ldr	r1, =uc_path
	movs	r2, #1
	bl	file_open
	cmp	r0, #0
	bne	90f				@ gone
	mov	r0, r6
	bl	file_close
	b	94f
3:	ldr	r0, =uc_dir
	bl	dir_create			@ does nothing when the folder exists
	bl	usercal_build
	mov	r7, r0				@ r7 = image length
	mov	r0, r6
	ldr	r1, =uc_path
	movs	r2, #10				@ write, create / truncate
	bl	file_open
	cmp	r0, #0
	bne	94f
	movs	r0, #0
	str	r0, [sp]
	mov	r0, r6
	add	r1, r5, #BL_IMAGE
	mov	r2, r7
	mov	r3, sp
	bl	file_write
	mov	r8, r0
	mov	r0, r6
	bl	file_close
	cmp	r0, #0
	bne	94f
	cmp	r8, #0
	bne	94f
	ldr	r0, [sp]
	cmp	r0, r7
	bne	94f
	mov	r0, r6				@ read it back
	ldr	r1, =uc_path
	movs	r2, #1
	bl	file_open
	cmp	r0, #0
	bne	94f
	mov	r9, #0				@ r9 = bytes compared
4:	movs	r0, #0
	str	r0, [sp]
	mov	r0, r6
	add	r1, r5, #BL_VERIFY
	movs	r2, #64
	mov	r3, sp
	bl	file_read
	cmp	r0, #0
	bne	93f
	ldr	r0, [sp]
	cmp	r0, #0
	beq	7f
	add	r1, r9, r0
	cmp	r1, r7
	bhi	93f
	add	r2, r5, #BL_VERIFY
	add	r3, r5, #BL_IMAGE
	add	r3, r3, r9
	mov	r9, r1
5:	ldrb	r1, [r2], #1
	ldrb	r12, [r3], #1
	cmp	r1, r12
	bne	93f
	subs	r0, #1
	bne	5b
	b	4b
7:	mov	r0, r6
	bl	file_close
	cmp	r9, r7
	bne	94f
90:	mov	r0, r6
	bl	free_units_of_32_bytes
	movs	r0, #0
	b	98f
93:	mov	r0, r6
	bl	file_close
94:	mov	r0, r6
	bl	free_units_of_32_bytes
95:	movs	r0, #1
	strb	r0, [r4, #V4_UC_DIRTY]
	movs	r0, #5
98:	bl	storage_unlock			@ keeps r0
99:	add	sp, #8
	pop	{r4, r5, r6, r7, r8, r9, r10, pc}

@ ----------------------------------------------------------------------------
@ usercal_build - builds the file image in the block from the entries and shortcuts (interrupts off
@ while they are copied). The caller has seen a block. Output: r0 = length. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	usercal_build, %function
usercal_build:
	push	{r4, r5, r6, lr}
	ldr	r4, =V4
	ldr	r5, [r4, #V4_UC_PTR]
	add	r6, r5, #BL_IMAGE		@ r6 = image
	ldr	r0, =UC_MAGIC
	str	r0, [r6, #0]
	mrs	r12, primask
	cpsid	i
	ldr	r0, [r5, #BL_COUNT]
	lsls	r1, r0, #8
	adds	r1, #1				@ version 1, count, 0, 0
	str	r1, [r6, #4]
	add	r2, r0, r0, lsl #1
	lsls	r2, r2, #2			@ entry bytes
	add	r0, r5, #BL_ENTRIES
	add	r1, r6, #8
	movs	r3, #0
1:	cmp	r3, r2
	bhs	2f
	ldr	r5, [r0, r3]
	str	r5, [r1, r3]
	adds	r3, #4
	b	1b
2:	add	r1, r1, r2			@ r1 = the shortcut bytes
	movs	r3, #0
	str	r3, [r1, #4]
	str	r3, [r1, #0]
3:	add	r0, r4, r3
	ldrb	r0, [r0, #V4_UC_SC]
	strb	r0, [r1, r3]
	adds	r3, #1
	cmp	r3, #7
	blo	3b
	msr	primask, r12
	adds	r1, #8				@ r1 = the sum word
	movs	r0, #0
	mov	r2, r6
4:	ldrb	r3, [r2], #1
	add	r0, r0, r3
	cmp	r2, r1
	blo	4b
	str	r0, [r1]
	subs	r0, r1, r6
	adds	r0, #4
	pop	{r4, r5, r6, pc}

@ ----------------------------------------------------------------------------
@ usercal_post - r0 = display code, r1 = ticks to wait: sends the code to the display queue.
@ Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	usercal_post, %function
usercal_post:
	push	{r0, lr}
	mov	r2, r1
	mov	r1, sp
	ldr	r0, =DISPLAY_QUEUE
	ldr	r0, [r0]
	bl	queue_send_timeout
	pop	{r0, pc}

@ ----------------------------------------------------------------------------
@ usercal_changed - key task: marks the file and asks the display task to write it. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	usercal_changed, %function
usercal_changed:
	ldr	r0, =V4
	movs	r1, #1
	strb	r1, [r0, #V4_UC_DIRTY]
	movs	r0, #UC_CODE_SAVE
	mov	r1, #0xFFFFFFFF
	b	usercal_post

@ ----------------------------------------------------------------------------
@ usercal_key_of - output: r0 = key word of the reading now in RAM (function, sub, step, places;
@ temperature: function 7, sub 0, step 0; places above 4 count as 4). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	usercal_key_of, %function
usercal_key_of:
	push	{r4, r5, r6, lr}
	ldr	r4, =RAM_BASE
	ldrb.w	r5, [r4, #O_PLACES]
	cmp	r5, #4
	it	hi
	movhi	r5, #4
	lsls	r5, r5, #24
	movs	r6, #7				@ temperature
	ldrb.w	r0, [r4, #O_INDEX]
	cmp	r0, #5
	beq	1f
	bl	dmm_function_code		@ changes r0, r1
	mov	r6, r0
	ldrb.w	r0, [r4, #O_SUB]
	orr	r6, r6, r0, lsl #8
	ldrb.w	r0, [r4, #O_STEP]
	orr	r6, r6, r0, lsl #16
1:	orr	r0, r6, r5
	pop	{r4, r5, r6, pc}

@ ----------------------------------------------------------------------------
@ usercal_apply - called by the meter task (fn_0803dac0, meter_link_39.s) for every frame at
@ .L0803e386, before diode_frame. Acts on a frame that stored a new number (V4_UC_FRESH, set by
@ usercal_mark_fresh): corrects the reading with the entry of its key (in degrees C when the
@ reading is shown in F); in calibration mode the raw reading is recorded instead. Keeps V4_UC_MARK
@ (entry in use) and makes the gauge redraw when it changes; a frame that shows a text clears it.
@ No arguments, no result. Changes r0..r3, r12, s0..s3 and the flags; keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	usercal_apply
	.thumb_func
	.type	usercal_apply, %function
usercal_apply:
	push	{r3, r4, r5, r6, r7, lr}
	ldr	r4, =V4
	ldr	r7, =RAM_BASE
	movs	r6, #0				@ r6 = entry in use
	ldrb	r0, [r4, #V4_UC_FRESH]
	cmp	r0, #0
	bne	1f
	ldrb.w	r0, [r7, #O_STATUS]
	cmp	r0, #0
	bne	7f				@ a text: no mark
	pop	{r3, r4, r5, r6, r7, pc}
1:	strb	r6, [r4, #V4_UC_FRESH]
	ldrb.w	r0, [r7, #O_STATUS]
	cmp	r0, #0
	bne	7f
	bl	usercal_key_of
	mov	r5, r0
	ldrb	r0, [r4, #V4_CAL]
	cmp	r0, #0
	beq	2f
	mov	r0, r5
	bl	usercal_cal_frame
	b	7f
2:	ldr	r0, [r4, #V4_UC_PTR]
	cmp	r0, #0
	beq	7f
	mrs	r12, primask
	cpsid	i
	mov	r0, r5
	bl	usercal_find
	cmp	r0, #0
	beq	3f
	ldr	r1, [r0, #4]
	ldr	r2, [r0, #8]
	msr	primask, r12
	vmov	s1, r1				@ gain
	vmov	s2, r2				@ offset
	ldr.w	r0, [r7, #O_VALUE]
	vmov	s0, r0
	bl	usercal_is_f			@ r0 = 1 degrees F (changes r0, r1 only)
	mov	r5, r0
	cbz	r0, 4f
	bl	usercal_f_to_c_s0
4:	vmul.f32	s0, s0, s1
	vadd.f32	s0, s0, s2
	cbz	r5, 5f
	vmov.f32	s3, #9.0
	vmul.f32	s0, s0, s3
	vmov.f32	s3, #5.0
	vdiv.f32	s0, s0, s3
	movs	r0, #0
	movt	r0, #0x4200			@ 32.0
	vmov	s3, r0
	vadd.f32	s0, s0, s3
5:	vmov	r0, s0
	str.w	r0, [r7, #O_VALUE]
	movs	r6, #1
	b	7f
3:	msr	primask, r12
7:	ldrb	r0, [r4, #V4_UC_MARK]
	cmp	r0, r6
	beq	8f
	strb	r6, [r4, #V4_UC_MARK]
	ldr	r0, =V3 + V3_M_VAL
	movs	r1, #0
	strb	r1, [r0]
8:	pop	{r3, r4, r5, r6, r7, pc}

@ ----------------------------------------------------------------------------
@ usercal_mark_fresh - called by the meter task at .L0803e132, where a frame stores a new number.
@ Sets V4_UC_FRESH and V4_TR_FRESH. Keeps r0, s0..s3 and r4..r11; changes r1, r2.
@ ----------------------------------------------------------------------------
	.global	usercal_mark_fresh
	.thumb_func
	.type	usercal_mark_fresh, %function
usercal_mark_fresh:
	ldr	r1, =V4
	movs	r2, #1
	strb	r2, [r1, #V4_UC_FRESH]
	strb	r2, [r1, #V4_TR_FRESH]
	bx	lr

@ ----------------------------------------------------------------------------
@ usercal_is_f - output: r0 = 1 when the reading is a temperature shown in degrees F, else 0.
@ Leaf; changes r0, r1 and the flags.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	usercal_is_f, %function
usercal_is_f:
	ldr	r1, =RAM_BASE
	ldrb.w	r0, [r1, #O_INDEX]
	cmp	r0, #5
	bne	9f
	ldrb.w	r0, [r1, #O_TUNIT]
	cmp	r0, #0
	it	ne
	movne	r0, #1
	bx	lr
9:	movs	r0, #0
	bx	lr

@ ----------------------------------------------------------------------------
@ usercal_f_to_c_s0 - s0 := (s0 - 32) * 5 / 9. Leaf; changes r0, s3.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	usercal_f_to_c_s0, %function
usercal_f_to_c_s0:
	movs	r0, #0
	movt	r0, #0x4200			@ 32.0
	vmov	s3, r0
	vsub.f32	s0, s0, s3
	vmov.f32	s3, #5.0
	vmul.f32	s0, s0, s3
	vmov.f32	s3, #9.0
	vdiv.f32	s0, s0, s3
	bx	lr

	.ltorg

@ ----------------------------------------------------------------------------
@ usercal_cal_frame - r0 = key word of a new reading, calibration mode (meter task). A new key
@ empties the ring and sets the editor to the reading; the reading goes into the ring of the last
@ 8; the panel redraw is posted without waiting while the meter page shows. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	usercal_cal_frame, %function
usercal_cal_frame:
	push	{r4, r5, r6, lr}
	ldr	r4, =V4
	mov	r5, r0
	ldr	r0, =VALUE_F
	ldr	r6, [r0]			@ r6 = raw reading bits
	str	r6, [r4, #V4_CAL_LAST]
	ldr	r0, [r4, #V4_CAL_RKEY]
	cmp	r0, r5
	beq	2f
	str	r5, [r4, #V4_CAL_RKEY]
	movs	r0, #0
	strb	r0, [r4, #V4_CAL_RCNT]
	strb	r0, [r4, #V4_CAL_RIDX]
	strb	r0, [r4, #V4_CAL_EXP]
	lsrs	r0, r5, #24
	adr	r1, uc_p10b
	ldr	r0, [r1, r0, lsl #2]
	vmov	s0, r6
	vmov	s1, r0
	vmul.f32	s0, s0, s1
	vcvtr.s32.f32	s0, s0
	vmov	r0, s0
	bl	usercal_clamp_counts
	str	r0, [r4, #V4_CAL_EDIT]
2:	ldr	r0, [r4, #V4_UC_PTR]
	cmp	r0, #0
	beq	9f
	add	r0, r0, #BL_RING
	ldrb	r1, [r4, #V4_CAL_RIDX]
	and	r1, r1, #7
	str	r6, [r0, r1, lsl #2]
	adds	r1, #1
	and	r1, r1, #7
	strb	r1, [r4, #V4_CAL_RIDX]
	ldrb	r1, [r4, #V4_CAL_RCNT]
	cmp	r1, #8
	bhs	3f
	adds	r1, #1
	strb	r1, [r4, #V4_CAL_RCNT]
3:	ldr	r0, =UI_PAGE
	ldrb	r0, [r0]
	and	r0, r0, #0x7F
	cmp	r0, #1
	bne	9f
	movs	r0, #UC_CODE_DRAW
	movs	r1, #0
	pop	{r4, r5, r6, lr}		@ tail call: the meter task has 0x80 words of stack
	b	usercal_post			@ (tests/test_stack_depth.py)
9:	pop	{r4, r5, r6, pc}

@ ----------------------------------------------------------------------------
@ usercal_clamp_counts - r0 = signed counts; output r0 limited to -99999..99999. Leaf; changes r1.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	usercal_clamp_counts, %function
usercal_clamp_counts:
	movw	r1, #0x869F
	movt	r1, #1				@ 99999
	cmp	r0, r1
	it	gt
	movgt	r0, r1
	rsbs	r1, r1, #0
	cmp	r0, r1
	it	lt
	movlt	r0, r1
	bx	lr

	.p2align 2
uc_p10b: .word	0x3F800000, 0x41200000, 0x42C80000, 0x447A0000, 0x461C4000	@ 1, 10, 100, 1000, 10000

@ ----------------------------------------------------------------------------
@ usercal_enter - key task: starts calibration mode on the meter page (from another page through
@ key 17's handler), with hold and relative off and keys 11..14 repeating. Nothing without a block.
@ Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	usercal_enter
	.thumb_func
	.type	usercal_enter, %function
usercal_enter:
	push	{r4, r5, r6, lr}
	ldr	r4, =V4
	ldr	r0, [r4, #V4_UC_PTR]
	cmp	r0, #0
	beq	9f
	ldr	r0, =UI_PAGE
	ldrb	r0, [r0]
	and	r0, r0, #0x7F
	cmp	r0, #1
	beq	1f
	bl	fn_0800e2f4
1:	ldr	r0, =HOLD_B
	movs	r1, #0
	strb	r1, [r0]
	ldr	r0, =REL_B
	ldrb	r0, [r0]
	cbz	r0, 2f
	bl	fn_0800d548			@ key 7: relative off
2:	ldr	r0, =KEY_REPEAT
	ldrh	r1, [r0]
	strh	r1, [r4, #V4_CAL_OMASK]
	movw	r1, #0x3C00			@ keys 11..14
	strh	r1, [r0]
	movs	r0, #0
	strb	r0, [r4, #V4_CAL_MSG]
	strb	r0, [r4, #V4_CAL_EXP]
	strb	r0, [r4, #V4_CAL_RCNT]
	strb	r0, [r4, #V4_CAL_RIDX]
	str	r0, [r4, #V4_CAL_EDIT]
	strb	r0, [r4, #V4_UC_MARK]
	mov	r0, #0xFFFFFFFF
	str	r0, [r4, #V4_CAL_RKEY]
	str	r0, [r4, #V4_CAL_PKEY]
	movs	r0, #1
	strb	r0, [r4, #V4_CAL]
	ldr	r0, =V3 + V3_M_VAL
	movs	r1, #0
	strb	r1, [r0]
	movs	r0, #0x1C			@ gauge: without the CAL mark
	mov	r1, #0xFFFFFFFF
	bl	usercal_post
	movs	r0, #UC_CODE_DRAW
	mov	r1, #0xFFFFFFFF
	bl	usercal_post
9:	pop	{r4, r5, r6, pc}

@ ----------------------------------------------------------------------------
@ usercal_exit - key task: ends calibration mode. r0 = 1: the meter page stays, so the saved
@ repeat mask is put back (0: another page has set its own). Leaf; changes r1, r2.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	usercal_exit, %function
usercal_exit:
	ldr	r1, =V4
	movs	r2, #0
	strb	r2, [r1, #V4_CAL]
	ldr	r1, =V3 + V3_P_VAL		@ the next frame draws the statistics panel again
	strb	r2, [r1]
	ldr	r1, =V4
	cbz	r0, 1f
	ldrh	r1, [r1, #V4_CAL_OMASK]
	ldr	r2, =KEY_REPEAT
	strh	r1, [r2]
1:	bx	lr

@ ----------------------------------------------------------------------------
@ job_cal_close - key task job (drive_close_cal, usb_remote.s, before the drive is shared): ends
@ calibration mode. While the meter page still shows the saved repeat mask is put back; another
@ page has set its own. Returns 0.
@ ----------------------------------------------------------------------------
	.global	job_cal_close
	.thumb_func
	.type	job_cal_close, %function
job_cal_close:
	push	{r4, lr}
	ldr	r0, =V4
	ldrb	r0, [r0, #V4_CAL]
	cmp	r0, #0
	beq	1f
	ldr	r0, =UI_PAGE
	ldrb	r0, [r0]
	and	r0, r0, #0x7F
	cmp	r0, #1
	ite	eq
	moveq	r0, #1
	movne	r0, #0
	bl	usercal_exit
1:	movs	r0, #0
	pop	{r4, pc}

	.ltorg

@ ----------------------------------------------------------------------------
@ usercal_cal_key - r0 = key code, calibration mode on the meter page (key task). Keys: 11 / 12
@ value + / - one step, 13 / 14 step x10 / /10, 15 store the point, 7 remove this range's entry,
@ 10 end the mode; 1, 17, 18, 19, 22 end the mode and act as usual; every other key is ignored.
@ Output: r0 = 1 consumed, 0 the key goes on to its usual handler. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	usercal_cal_key, %function
usercal_cal_key:
	push	{r4, r5, r6, lr}
	ldr	r4, =V4
	mov	r5, r0
	cmp	r5, #1
	beq	1f
	cmp	r5, #17
	beq	1f
	cmp	r5, #18
	beq	1f
	cmp	r5, #19
	beq	1f
	cmp	r5, #22
	bne	2f
1:	movs	r0, #1
	bl	usercal_exit
	movs	r0, #0
	pop	{r4, r5, r6, pc}
2:	cmp	r5, #10
	bne	3f
	movs	r0, #1
	bl	usercal_exit
	bl	send_state_message_sequence	@ the meter page again
	b	8f
3:	cmp	r5, #11
	beq	4f
	cmp	r5, #12
	bne	5f
4:	ldrb	r0, [r4, #V4_CAL_EXP]
	movs	r1, #1				@ r1 = 10^exp
	movs	r2, #10
41:	cbz	r0, 42f
	muls	r1, r2, r1
	subs	r0, #1
	b	41b
42:	cmp	r5, #12
	it	eq
	rsbeq	r1, r1, #0
	ldr	r0, [r4, #V4_CAL_EDIT]
	add	r0, r0, r1
	bl	usercal_clamp_counts
	str	r0, [r4, #V4_CAL_EDIT]
	b	7f
5:	cmp	r5, #13
	bne	51f
	ldrb	r0, [r4, #V4_CAL_EXP]
	cmp	r0, #4
	bhs	8f
	adds	r0, #1
	strb	r0, [r4, #V4_CAL_EXP]
	b	7f
51:	cmp	r5, #14
	bne	52f
	ldrb	r0, [r4, #V4_CAL_EXP]
	cmp	r0, #0
	beq	8f
	subs	r0, #1
	strb	r0, [r4, #V4_CAL_EXP]
	b	7f
52:	cmp	r5, #15
	bne	53f
	bl	usercal_store
	b	7f
53:	cmp	r5, #7
	bne	8f
	ldr	r0, [r4, #V4_CAL_RKEY]
	bl	usercal_remove
	mov	r6, r0
	movs	r0, #1
	strb	r0, [r4, #V4_CAL]
	movs	r0, #UC_MSG_RESET
	strb	r0, [r4, #V4_CAL_MSG]
	cbz	r6, 7f
	bl	usercal_changed
7:	movs	r0, #UC_CODE_DRAW
	mov	r1, #0xFFFFFFFF
	bl	usercal_post
8:	movs	r0, #1
	pop	{r4, r5, r6, pc}

@ ----------------------------------------------------------------------------
@ usercal_store - key 15 in calibration mode. The point is the mean of the last 8 readings of the
@ current range and the edited reference. Point 1 stores an offset (gain 1); point 2, on the same
@ range with readings and references each at least 100 counts apart, replaces it with gain and
@ offset. Non-finite or out-of-limit results are refused before anything is stored. Temperatures in
@ F are converted to degrees C first. Sets V4_CAL_MSG. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	usercal_store, %function
usercal_store:
	push	{r4, r5, r6, r7, r8, lr}
	ldr	r4, =V4
	ldr	r7, =RAM_BASE
	movs	r6, #UC_MSG_NONUM
	ldrb.w	r0, [r7, #O_STATUS]
	cmp	r0, #0
	bne	9f
	movs	r6, #UC_MSG_WAIT
	ldrb	r0, [r4, #V4_CAL_RCNT]
	cmp	r0, #8
	blo	9f
	bl	usercal_key_of
	mov	r5, r0				@ r5 = key
	ldr	r0, [r4, #V4_CAL_RKEY]
	cmp	r0, r5
	bne	9f
	ldr	r0, [r4, #V4_UC_PTR]
	add	r0, r0, #BL_RING
	vldr	s0, [r0, #0]			@ sum of the 8 readings
	movs	r1, #4
1:	adds	r2, r0, r1
	vldr	s1, [r2]
	vadd.f32	s0, s0, s1
	adds	r1, #4
	cmp	r1, #32
	blo	1b
	vmov.f32	s1, #8.0
	vdiv.f32	s0, s0, s1		@ s0 = raw mean, as shown
	lsrs	r0, r5, #24
	adr	r1, uc_p10c
	ldr	r0, [r1, r0, lsl #2]
	vmov	s7, r0				@ s7 = counts per unit
	ldr	r0, [r4, #V4_CAL_EDIT]
	vmov	s1, r0
	vcvt.f32.s32	s1, s1
	vdiv.f32	s1, s1, s7		@ s1 = reference, as shown
	vmov.f32	s2, s0
	vmov.f32	s6, s1
	bl	usercal_is_f			@ changes r0, r1 only
	mov	r8, r0				@ r8 = 1: degrees F
	cbz	r0, 2f
	bl	usercal_f_to_c_s0		@ changes r0, s3
	vmov.f32	s4, s0			@ raw in C
	vmov.f32	s0, s6
	bl	usercal_f_to_c_s0
	vmov.f32	s6, s0			@ reference in C
	vmov.f32	s0, s2			@ raw as shown again
	vmov.f32	s2, s4			@ raw in C
2:	@ s0 / s1 = raw / reference as shown, s2 / s6 = raw / reference in the stored unit
	ldrb	r0, [r4, #V4_CAL]
	cmp	r0, #2
	beq	4f
	vsub.f32	s4, s6, s2		@ offset
	vmul.f32	s5, s4, s7
	vabs.f32	s5, s5
	movs	r0, #0
	movt	r0, #0x447A			@ 1000.0
	vmov	s8, r0
	movs	r6, #UC_MSG_RANGE
	vcmp.f32	s5, s8
	vmrs	APSR_nzcv, fpscr
	bhi	9f				@ above, or unordered
	vstr	s0, [r4, #V4_CAL_RAW1]
	vstr	s1, [r4, #V4_CAL_REF1]
	str	r5, [r4, #V4_CAL_PKEY]
	mov	r0, r5
	movs	r1, #0
	movt	r1, #0x3F80			@ gain 1.0
	vmov	r2, s4
	bl	usercal_put
	movs	r6, #UC_MSG_FULL
	cmp	r0, #0
	bne	9f
	movs	r0, #2
	strb	r0, [r4, #V4_CAL]
	movs	r6, #UC_MSG_POINT1
	b	8f
4:	movs	r6, #UC_MSG_CHANGED
	ldr	r0, [r4, #V4_CAL_PKEY]
	cmp	r0, r5
	bne	9f
	movs	r6, #UC_MSG_CLOSE
	movs	r0, #0
	movt	r0, #0x42C8			@ 100.0
	vmov	s8, r0
	vldr	s9, [r4, #V4_CAL_RAW1]
	vsub.f32	s10, s0, s9
	vmul.f32	s10, s10, s7
	vabs.f32	s10, s10
	vcmp.f32	s10, s8
	vmrs	APSR_nzcv, fpscr
	blt	9f				@ below, or unordered
	vldr	s11, [r4, #V4_CAL_REF1]
	vsub.f32	s10, s1, s11
	vmul.f32	s10, s10, s7
	vabs.f32	s10, s10
	vcmp.f32	s10, s8
	vmrs	APSR_nzcv, fpscr
	blt	9f
	cmp	r8, #0
	beq	5f
	vmov.f32	s0, s9
	bl	usercal_f_to_c_s0
	vmov.f32	s9, s0
	vmov.f32	s0, s11
	bl	usercal_f_to_c_s0
	vmov.f32	s11, s0
5:	vsub.f32	s4, s6, s11		@ reference difference
	vsub.f32	s5, s2, s9		@ raw difference
	vdiv.f32	s4, s4, s5		@ s4 = gain
	vmul.f32	s5, s4, s9
	vsub.f32	s5, s11, s5		@ s5 = offset
	movs	r6, #UC_MSG_RANGE
	movw	r0, #0x6666
	movt	r0, #0x3F66			@ 0.9
	vmov	s8, r0
	vcmp.f32	s4, s8
	vmrs	APSR_nzcv, fpscr
	blt	9f
	movw	r0, #0xCCCD
	movt	r0, #0x3F8C			@ 1.1
	vmov	s8, r0
	vcmp.f32	s4, s8
	vmrs	APSR_nzcv, fpscr
	bhi	9f
	vmul.f32	s9, s5, s7
	vabs.f32	s9, s9
	movs	r0, #0
	movt	r0, #0x447A			@ 1000.0
	vmov	s8, r0
	vcmp.f32	s9, s8
	vmrs	APSR_nzcv, fpscr
	bhi	9f
	mov	r0, r5
	vmov	r1, s4
	vmov	r2, s5
	bl	usercal_put
	movs	r6, #UC_MSG_FULL
	cmp	r0, #0
	bne	9f
	movs	r0, #1
	strb	r0, [r4, #V4_CAL]
	movs	r6, #UC_MSG_STORED
8:	movs	r0, #0				@ the next point needs 8 new readings
	strb	r0, [r4, #V4_CAL_RCNT]
	strb	r0, [r4, #V4_CAL_RIDX]
	bl	usercal_changed
9:	strb	r6, [r4, #V4_CAL_MSG]
	pop	{r4, r5, r6, r7, r8, pc}

	.p2align 2
uc_p10c: .word	0x3F800000, 0x41200000, 0x42C80000, 0x447A0000, 0x461C4000	@ 1, 10, 100, 1000, 10000
	.ltorg

@ ----------------------------------------------------------------------------
@ usercal_key - r0 = key code (key task, from key_task_dispatch, after the key event). Handles the
@ keys of calibration mode, the open settings items Calibration (6) and Shortcuts (7), and the
@ long-press shortcuts of the meter and generator pages.
@ Output: r0 = 1 consumed, 0 the key goes on to its usual handler. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	usercal_key
	.thumb_func
	.type	usercal_key, %function
usercal_key:
	push	{r4, r5, r6, lr}
	mov	r4, r0				@ r4 = key
	ldr	r5, =V4
	ldr	r0, =UI_PAGE
	ldrb	r6, [r0]			@ r6 = page byte
	ldrb	r0, [r5, #V4_CAL]
	cbz	r0, 2f
	and	r0, r6, #0x7F
	cmp	r0, #1
	beq	1f
	movs	r0, #0				@ left the meter page another way
	bl	usercal_exit
	b	2f
1:	mov	r0, r4
	bl	usercal_cal_key
	pop	{r4, r5, r6, pc}
2:	cmp	r6, #4
	bne	5f
	ldr	r0, =SET_SUB
	ldrb	r0, [r0]
	cmp	r0, #1
	bne	9f
	ldr	r0, =SET_ITEM
	ldrb	r0, [r0]
	and	r0, r0, #0xF
	cmp	r0, #6
	blo	9f
	cmp	r4, #15
	bne	3f
	bl	usercal_settings_apply
	b	8f
3:	cmp	r0, #7
	bne	9f
	cmp	r4, #13
	beq	4f
	cmp	r4, #14
	bne	9f
4:	mov	r0, r4
	bl	usercal_settings_cycle
	b	8f
5:	and	r1, r6, #0x7F			@ shortcuts
	cmp	r1, #3				@ generator page with a wave file delete question
	bne	51f				@ (wavefiles.s): no shortcut, wave_key takes the key
	ldrb	r0, [r5, #V4_WV_ASK]
	cmp	r0, #0
	bne	9f
51:	movs	r2, #0				@ r2 = row
	cmp	r4, #16
	beq	6f
	movs	r2, #1
	cmp	r4, #20
	beq	6f
	movs	r2, #2
	cmp	r4, #21
	beq	6f
	movs	r2, #3
	cmp	r4, #23
	bne	9f
	cmp	r1, #1
	bne	9f
6:	cmp	r1, #1
	beq	7f
	cmp	r1, #3
	bne	9f
	adds	r2, #4				@ generator rows 4..6
7:	add	r2, r2, r5
	ldrb	r0, [r2, #V4_UC_SC]
	cmp	r0, #0
	beq	9f
	bl	usercal_action
8:	movs	r0, #1
	pop	{r4, r5, r6, pc}
9:	movs	r0, #0
	pop	{r4, r5, r6, pc}

@ ----------------------------------------------------------------------------
@ usercal_action - r0 = action code 1..30 (key task): screenshot, relative (key 7), hold (key 15),
@ calibration mode, a meter function (as DMM_FUNCTION, recorded as the user's choice), a
@ generator waveform (as GEN_SET applies it) or ACT_TREND (31, the trend page). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	usercal_action, %function
usercal_action:
	push	{r4, lr}
	sub	sp, #8
	mov	r4, r0
	cmp	r4, #ACT_TREND
	bne	1f
	bl	trend_enter
	b	9f
1:	cmp	r4, #1
	bne	2f
	ldr	r0, =SHOT_STATE
	ldrb	r1, [r0]
	cmp	r1, #1
	beq	9f
	cmp	r1, #0xFF
	beq	9f
	movs	r1, #1				@ keys are dropped while it is saved
	strb	r1, [r0]
	movs	r0, #UC_CODE_SHOT
	mov	r1, #0xFFFFFFFF
	bl	usercal_post
	b	9f
2:	cmp	r4, #2
	bne	3f
	bl	fn_0800d548
	b	9f
3:	cmp	r4, #3
	bne	4f
	bl	fn_0800bd60
	b	9f
4:	cmp	r4, #4
	bne	5f
	bl	usercal_enter
	b	9f
5:	cmp	r4, #17
	bhi	6f
	subs	r0, r4, #5
	strb	r0, [sp]
	mov	r0, sp
	bl	job_dmm_function
	b	9f
6:	subs	r4, #18				@ waveform 0..12
	cmp	r4, #12
	bhi	9f
	bl	tool_gen_owned			@ tools.s: the open tool drives the generator?
	cmp	r0, #0
	bne	9f				@ yes: the shortcut does nothing
	ldr	r0, =GEN_SHAPE
	strb	r4, [r0]
	ldr	r0, =SET_ITEM			@ first row shown of the generator list
	ldrb	r1, [r0]
	cmp	r4, r1
	it	lo
	movlo	r1, r4
	adds	r2, r1, #5
	cmp	r4, r2
	it	hi
	subhi	r1, r4, #5
	strb	r1, [r0]
	bl	fill_output_waveform_table
	bl	fn_08029d40
	movs	r0, #8
	mov	r1, #0xFFFFFFFF
	bl	usercal_post
	movs	r0, #0x17
	mov	r1, #0xFFFFFFFF
	bl	usercal_post
	movs	r0, #0x18
	mov	r1, #0xFFFFFFFF
	bl	usercal_post
	movs	r0, #0x19
	mov	r1, #0xFFFFFFFF
	bl	usercal_post
9:	add	sp, #8
	pop	{r4, pc}

@ ----------------------------------------------------------------------------
@ usercal_settings_apply - key 15 in the open item 6 (row 0 Calibrate, row 1 Reset all) or 7
@ (closes the panel). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	usercal_settings_apply, %function
usercal_settings_apply:
	push	{r4, lr}
	ldr	r0, =SET_ITEM
	ldrb	r0, [r0]
	and	r0, r0, #0xF
	cmp	r0, #7
	beq	2f
	ldr	r0, =SET_VALUE
	ldrb	r0, [r0]
	cbnz	r0, 1f
	ldr	r0, =SET_SUB			@ the item closes; the meter page takes over
	movs	r1, #0
	strb	r1, [r0]
	bl	usercal_enter
	pop	{r4, pc}
1:	bl	usercal_clear
	bl	usercal_changed
	b	3f
2:	ldr	r0, =SET_SUB
	movs	r1, #0
	strb	r1, [r0]
	ldr	r0, =SET_VALUE
	strb	r1, [r0]
3:	movs	r0, #0x21
	mov	r1, #0xFFFFFFFF
	bl	usercal_post
	pop	{r4, pc}

@ ----------------------------------------------------------------------------
@ usercal_settings_cycle - r0 = key 13 (previous action) or 14 (next action) for the selected row
@ of the Shortcuts panel. Meter rows run 0..17, 31; generator rows 0, 1, 31, 18..30. Keeps
@ r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	usercal_settings_cycle, %function
usercal_settings_cycle:
	push	{r4, r5, r6, lr}
	mov	r4, r0
	ldr	r0, =SET_VALUE
	ldrb	r5, [r0]			@ r5 = row
	cmp	r5, #6
	bhi	9f
	ldr	r6, =V4 + V4_UC_SC
	ldrb	r0, [r6, r5]
	cmp	r4, #14
	bne	3f
	adds	r0, #1				@ next
	cmp	r5, #4
	bhs	1f
	cmp	r0, #18				@ after 17: the trend
	it	eq
	moveq	r0, #ACT_TREND
	cmp	r0, #ACT_TREND			@ after the trend: none
	it	hi
	movhi	r0, #0
	b	5f
1:	cmp	r0, #31				@ after 30: none
	it	eq
	moveq	r0, #0
	cmp	r0, #2				@ after screenshot: the trend
	it	eq
	moveq	r0, #ACT_TREND
	cmp	r0, #32				@ after the trend: the first waveform
	it	eq
	moveq	r0, #18
	b	5f
3:	cmp	r5, #4				@ previous
	bhs	4f
	subs	r0, #1
	it	mi
	movmi	r0, #ACT_TREND
	cmp	r0, #30				@ before the trend: the last meter code
	it	eq
	moveq	r0, #17
	b	5f
4:	cbnz	r0, 41f
	movs	r0, #30
	b	5f
41:	cmp	r0, #ACT_TREND
	beq	42f
	cmp	r0, #18
	ite	eq
	moveq	r0, #ACT_TREND
	subne	r0, r0, #1
	b	5f
42:	movs	r0, #1
5:	strb	r0, [r6, r5]
	bl	usercal_changed
	movs	r0, #0x21
	mov	r1, #0xFFFFFFFF
	bl	usercal_post
9:	pop	{r4, r5, r6, pc}

	.ltorg

@ ----------------------------------------------------------------------------
@ usercal_display - r0 = display code UC_CODE_DRAW..UC_CODE_SHOT (display task, from
@ display_task_dispatch; returns to the dispatcher's loop). Other codes do nothing.
@ ----------------------------------------------------------------------------
	.global	usercal_display
	.thumb_func
	.type	usercal_display, %function
usercal_display:
	cmp	r0, #UC_CODE_DRAW
	bne	1f
	b	usercal_panel
1:	cmp	r0, #UC_CODE_SAVE
	bne	2f
	b	usercal_save
2:	cmp	r0, #UC_CODE_SHOT
	bne	3f
	b	usercal_shot
3:	bx	lr

@ ----------------------------------------------------------------------------
@ usercal_text - r0 = x, r1 = y, r2 = width, r3 = text, r12 = colour: one 16 px line, left
@ aligned, small font, into the region record. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	usercal_text, %function
usercal_text:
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
@ usercal_format_counts - r0 = value bits (f32), r1 = places 0..4: "%.Nf" of the value at
@ 0x20008360 (display task). Output: r0 = 0x20008360. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	usercal_format_counts, %function
usercal_format_counts:
	push	{r4, lr}
	sub	sp, #8				@ [sp] = the format's %s argument
	ldr	r4, =uc_t_empty			@ no unit here
	str	r4, [sp]
	ldr	r2, =d_0804c3f0
	ldr	r4, [r2, r1, lsl #2]
	bl	float_to_double
	mov	r2, r0
	mov	r3, r1
	ldr	r0, =PATH_BUF
	mov	r1, r4
	bl	format_to_buffer_080073b4
	ldr	r0, =PATH_BUF
	add	sp, #8
	pop	{r4, pc}

@ ----------------------------------------------------------------------------
@ usercal_panel - calibration mode's panel over the statistics area (10, 184, 300 x 52), meter
@ page only: point and message, the raw reading with its unit, the reference and the step.
@ Display task. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	usercal_panel
	.thumb_func
	.type	usercal_panel, %function
usercal_panel:
	push	{r4, r5, r6, r7, r8, lr}
	ldr	r4, =V4
	ldrb	r0, [r4, #V4_CAL]
	cmp	r0, #0
	beq	99f
	ldr	r0, =UI_PAGE
	ldrb	r0, [r0]
	and	r0, r0, #0x7F
	cmp	r0, #1
	bne	99f
	ldr	r5, =LCD_RECT
	movs	r0, #10
	strh	r0, [r5, #0]
	movs	r0, #184
	strh	r0, [r5, #2]
	movw	r0, #300
	strh	r0, [r5, #4]
	movs	r0, #52
	strh	r0, [r5, #6]
	movw	r6, #31200			@ 300 * 52 * 2
	mov	r0, r6
	bl	alloc_units_of_32_bytes
	mov	r7, r0				@ r7 = region buffer
	str	r0, [r5, #8]
	cmp	r0, #0
	beq	99f
	movs	r1, #0
1:	subs	r6, #4
	str	r1, [r7, r6]
	bne	1b
	ldr	r3, =uc_t_p1			@ line 1
	ldrb	r0, [r4, #V4_CAL]
	cmp	r0, #2
	bne	2f
	ldr	r3, =uc_t_p2
2:	movs	r0, #12
	movs	r1, #184
	movs	r2, #64
	movw	r12, #COLOUR_SEL
	bl	usercal_text
	ldrb	r0, [r4, #V4_CAL_MSG]
	cmp	r0, #UC_MSG_LAST
	it	hi
	movhi	r0, #0
	ldr	r1, =uc_messages
	ldr	r3, [r1, r0, lsl #2]
	movs	r0, #80
	movs	r1, #184
	movs	r2, #228
	movw	r12, #COLOUR_WHITE
	bl	usercal_text
	movs	r0, #12				@ line 2: raw
	movs	r1, #200
	movs	r2, #40
	ldr	r3, =uc_t_raw
	movw	r12, #COLOUR_WHITE
	bl	usercal_text
	movs	r0, #12				@ line 3: reference
	movs	r1, #216
	movs	r2, #40
	ldr	r3, =uc_t_ref
	movw	r12, #COLOUR_WHITE
	bl	usercal_text
	ldr	r8, [r4, #V4_CAL_RKEY]
	cmp	r8, #-1
	beq	8f				@ no reading yet
	lsr	r8, r8, #24			@ r8 = places
	ldr	r0, [r4, #V4_CAL_LAST]
	mov	r1, r8
	bl	usercal_format_counts
	mov	r3, r0
	movs	r0, #56
	movs	r1, #200
	movs	r2, #100
	movw	r12, #COLOUR_WHITE
	bl	usercal_text
	ldr	r0, =RAM_BASE
	ldrb.w	r0, [r0, #O_UNIT]
	cmp	r0, #13
	bhi	3f
	ldr	r1, =d_0804c404
	ldr	r3, [r1, r0, lsl #2]
	movs	r0, #164
	movs	r1, #200
	movs	r2, #48
	movw	r12, #COLOUR_WHITE
	bl	usercal_text
3:	ldr	r0, [r4, #V4_CAL_EDIT]		@ reference = edit / 10^places
	vmov	s0, r0
	vcvt.f32.s32	s0, s0
	adr	r1, uc_p10d
	ldr	r0, [r1, r8, lsl #2]
	vmov	s1, r0
	vdiv.f32	s0, s0, s1
	vmov	r0, s0
	mov	r1, r8
	bl	usercal_format_counts
	mov	r3, r0
	movs	r0, #56
	movs	r1, #216
	movs	r2, #100
	movw	r12, #COLOUR_SEL
	bl	usercal_text
	movs	r0, #164
	movs	r1, #216
	movs	r2, #48
	ldr	r3, =uc_t_step
	movw	r12, #COLOUR_WHITE
	bl	usercal_text
	ldrb	r0, [r4, #V4_CAL_EXP]		@ step = 10^exp / 10^places
	cmp	r0, #4
	it	hi
	movhi	r0, #4
	adr	r1, uc_p10d
	ldr	r0, [r1, r0, lsl #2]
	vmov	s0, r0
	ldr	r0, [r1, r8, lsl #2]
	vmov	s1, r0
	vdiv.f32	s0, s0, s1
	vmov	r0, s0
	mov	r1, r8
	bl	usercal_format_counts
	mov	r3, r0
	movs	r0, #216
	movs	r1, #216
	movs	r2, #90
	movw	r12, #COLOUR_WHITE
	bl	usercal_text
8:	bl	fn_08042ee0
	ldr	r0, =LCD_SEM
	ldr	r0, [r0]
	mov	r1, #0xFFFFFFFF
	bl	semaphore_take_timeout
	mov	r0, r7
	bl	free_units_of_32_bytes
99:	pop	{r4, r5, r6, r7, r8, pc}

	.p2align 2
uc_p10d: .word	0x3F800000, 0x41200000, 0x42C80000, 0x447A0000, 0x461C4000	@ 1, 10, 100, 1000, 10000

@ ----------------------------------------------------------------------------
@ usercal_mark_draw - "CAL" at (198, 68) while an entry corrects the reading (V4_UC_MARK) and
@ calibration mode is off. Called by draw_arc_gauge (waveform_84.s) before its epilogue, which
@ restores r4..r11. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	usercal_mark_draw
	.thumb_func
	.type	usercal_mark_draw, %function
usercal_mark_draw:
	push	{r4, lr}
	ldr	r4, =V4
	ldrb	r0, [r4, #V4_UC_MARK]
	cbz	r0, 9f
	ldrb	r0, [r4, #V4_CAL]
	cbnz	r0, 9f
	movs	r0, #198
	movs	r1, #68
	movs	r2, #40
	ldr	r3, =uc_t_cal
	movw	r12, #COLOUR_SEL
	bl	usercal_text
9:	pop	{r4, pc}

@ ----------------------------------------------------------------------------
@ usercal_settings_draw - the right panel of the settings page for item 6 (Calibration) or 7
@ (Shortcuts); called by draw_page_by_selector_nibble with its region open. The selected row of an
@ open item is drawn in the selection colour. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	usercal_settings_draw
	.thumb_func
	.type	usercal_settings_draw, %function
usercal_settings_draw:
	push	{r4, r5, r6, r7, r8, lr}
	movs	r6, #0xFF			@ r6 = selected row, 0xFF none
	ldr	r0, =SET_SUB
	ldrb	r0, [r0]
	cmp	r0, #1
	bne	11f
	ldr	r0, =SET_VALUE
	ldrb	r6, [r0]
11:	ldr	r0, =SET_ITEM
	ldrb	r0, [r0]
	and	r0, r0, #0xF
	cmp	r0, #7
	beq	5f
	cmp	r0, #6
	bne	9f
	ldr	r0, =V4				@ item 6: entry count and two rows
	ldr	r0, [r0, #V4_UC_PTR]
	movs	r2, #0
	cbz	r0, 1f
	ldr	r2, [r0, #BL_COUNT]
1:	ldr	r0, =PATH_BUF
	ldr	r1, =uc_f_entries
	bl	format_to_buffer_080073b4
	movs	r0, #0x82
	movs	r1, #0x30
	movs	r2, #0xB0
	ldr	r3, =PATH_BUF
	movw	r12, #COLOUR_WHITE
	bl	usercal_text
	movs	r0, #0x82
	movs	r1, #0x60
	movs	r2, #0xB0
	ldr	r3, =uc_t_calibrate
	movw	r12, #COLOUR_WHITE
	cmp	r6, #0
	bne	2f
	movw	r12, #COLOUR_SEL
2:	bl	usercal_text
	movs	r0, #0x82
	movs	r1, #0x88
	movs	r2, #0xB0
	ldr	r3, =uc_t_resetall
	movw	r12, #COLOUR_WHITE
	cmp	r6, #1
	bne	3f
	movw	r12, #COLOUR_SEL
3:	bl	usercal_text
	b	9f
5:	movs	r4, #0				@ item 7: seven rows, 30 px apart
6:	movs	r0, #30
	mul	r5, r4, r0
	adds	r5, #0x24			@ r5 = y
	movw	r7, #COLOUR_WHITE
	cmp	r4, r6
	bne	61f
	movw	r7, #COLOUR_SEL			@ r7 = colour
61:	ldr	r0, =uc_row_names
	ldr	r3, [r0, r4, lsl #2]
	movs	r0, #0x76
	mov	r1, r5
	movs	r2, #0x52
	mov	r12, r7
	bl	usercal_text
	ldr	r0, =V4 + V4_UC_SC
	ldrb	r0, [r0, r4]
	cmp	r0, #ACT_TREND
	bne	62f
	ldr	r3, =uc_a_trend
	b	71f
62:	cmp	r0, #18
	blo	7f
	subs	r0, #18
	cmp	r0, #12
	bhi	8f
	ldr	r1, =d_0804c61c			@ the generator's waveform names
	ldr	r3, [r1, r0, lsl #2]
	b	71f
7:	ldr	r1, =uc_action_names
	ldr	r3, [r1, r0, lsl #2]
71:	movs	r0, #0xCC
	mov	r1, r5
	movs	r2, #0x72
	mov	r12, r7
	bl	usercal_text
8:	adds	r4, #1
	cmp	r4, #7
	blo	6b
9:	pop	{r4, r5, r6, r7, r8, pc}

	.ltorg

@ ----------------------------------------------------------------------------
@ usercal_shot - display task: saves the screen, whatever page it shows, as the next numbered
@ "2:/Screenshot file/N.bmp" (the 54-byte header of save_screen_bmp, rows read back with
@ fn_080097e8 and turned into RGB555) with a "2:/Screenshot simple file/N.bin" of zeros (record
@ type 0: the gallery lists it and draws no trace). SHOT_STATE := 2 saved, 3 failed. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	usercal_shot
	.thumb_func
	.type	usercal_shot, %function
usercal_shot:
	push	{r4, r5, r6, r7, r8, r9, r10, lr}
	movs	r5, #0				@ r5 = file object
	movs	r6, #0				@ r6 = row buffer
	movs	r7, #3				@ r7 = result
	bl	storage_lock			@ held to 90: storage_share (usb task) cannot hand the
	ldr	r0, =V				@ drive to the host between two file calls
	ldrb	r0, [r0, #V_HOSTDRV]
	cmp	r0, #0
	bne	90f
	ldr	r0, =t_080bc18b			@ the list and the next number
	bl	scan_capture_files
	ldr	r1, =SHOT_COUNT
	strb	r0, [r1]
	cmp	r0, #SHOT_MAX
	bhs	90f
	ldr	r0, =SHOT_NEXT
	ldrb	r8, [r0]			@ r8 = number
	cmp	r8, #0xFF
	beq	90f
	movw	r0, #0x102c
	bl	alloc_units_of_32_bytes
	mov	r5, r0
	cmp	r0, #0
	beq	90f
	movw	r0, #640
	bl	alloc_units_of_32_bytes
	mov	r6, r0
	cmp	r0, #0
	beq	90f
	ldr	r0, =PATH_BUF
	ldr	r1, =t_080bcad2
	mov	r2, r8
	bl	format_to_buffer_080073b4
	mov	r0, r5
	ldr	r1, =PATH_BUF
	movs	r2, #10
	bl	file_open
	cmp	r0, #0
	bne	90f
	ldr	r0, =uc_bmp_header
	movs	r1, #0
1:	ldrb	r2, [r0, r1]
	strb	r2, [r6, r1]
	adds	r1, #1
	cmp	r1, #54
	blo	1b
	movs	r2, #54
	bl	usercal_shot_write
	cmp	r0, #0
	bne	80f
	mov	r9, #0				@ r9 = row
2:	ldr	r0, =LCD_RECT
	movs	r1, #0
	strh	r1, [r0, #0]
	strh	r9, [r0, #2]
	movw	r1, #320
	strh	r1, [r0, #4]
	movs	r1, #1
	strh	r1, [r0, #6]
	str	r6, [r0, #8]
	bl	fn_080097e8
	movs	r0, #0
3:	ldrh	r1, [r6, r0]			@ RGB565 -> RGB555, as save_screen_bmp
	lsrs	r2, r1, #6
	lsls	r2, r2, #5
	and	r1, r1, #0x1F
	orrs	r1, r2
	strh	r1, [r6, r0]
	adds	r0, #2
	cmp	r0, #640
	blo	3b
	movw	r2, #640
	bl	usercal_shot_write
	cmp	r0, #0
	bne	80f
	add	r9, r9, #1
	cmp	r9, #240
	blo	2b
	mov	r0, r5
	bl	file_close
	cmp	r0, #0
	bne	81f
	movs	r0, #0				@ the record: 0x25f zero bytes (within the row buffer)
	movs	r1, #0
4:	str	r1, [r6, r0]
	adds	r0, #4
	cmp	r0, #608
	blo	4b
	ldr	r0, =PATH_BUF
	ldr	r1, =t_080bc859
	mov	r2, r8
	bl	format_to_buffer_080073b4
	mov	r0, r5
	ldr	r1, =PATH_BUF
	movs	r2, #10
	bl	file_open
	cmp	r0, #0
	bne	82f
	movw	r2, #0x25f
	bl	usercal_shot_write
	mov	r9, r0
	mov	r0, r5
	bl	file_close
	orr	r0, r0, r9
	cmp	r0, #0
	bne	83f
	movs	r7, #2
	b	85f
83:	bl	path_delete			@ the .bin
82:	ldr	r0, =PATH_BUF
	ldr	r1, =t_080bcad2
	mov	r2, r8
	bl	format_to_buffer_080073b4
	b	81f
80:	mov	r0, r5
	bl	file_close
81:	bl	path_delete			@ the .bmp (its path is in PATH_BUF)
85:	ldr	r0, =t_080bc18b
	bl	scan_capture_files
	ldr	r1, =SHOT_COUNT
	strb	r0, [r1]
90:	bl	storage_unlock
	cbz	r6, 91f
	mov	r0, r6
	bl	free_units_of_32_bytes
91:	cbz	r5, 92f
	mov	r0, r5
	bl	free_units_of_32_bytes
92:	ldr	r0, =SHOT_STATE
	strb	r7, [r0]
	pop	{r4, r5, r6, r7, r8, r9, r10, pc}

@ ----------------------------------------------------------------------------
@ usercal_shot_write - r2 = count: writes the row buffer r6 to the file r5. Output: r0 = 0 all
@ written, else non-zero. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	usercal_shot_write, %function
usercal_shot_write:
	push	{r4, lr}
	sub	sp, #8
	mov	r4, r2
	movs	r0, #0
	str	r0, [sp]
	mov	r0, r5
	mov	r1, r6
	mov	r3, sp
	bl	file_write
	cbnz	r0, 9f
	ldr	r1, [sp]
	cmp	r1, r4
	it	ne
	movne	r0, #1
9:	add	sp, #8
	pop	{r4, pc}

	.ltorg

@ texts and tables ------------------------------------------------------------
	.p2align 2
	.global	usercal_item_names
usercal_item_names:				@ the settings list (draw_six_row_list): the 6 words of
	.word	t_080bcdd0, t_080bce6b, t_080bc8de	@ d_0804c258, then items 6 and 7
	.word	t_080bc35e, t_080bce87, t_080bcdab
	.word	uc_t_calibration, uc_t_shortcuts
uc_messages:
	.word	uc_m_keys, uc_m_wait, uc_m_stored, uc_m_range, uc_m_changed, uc_m_close
	.word	uc_m_point1, uc_m_reset, uc_m_full, uc_m_nonum
uc_row_names:
	.word	uc_r0, uc_r1, uc_r2, uc_r3, uc_r4, uc_r5, uc_r6
uc_action_names:				@ action codes 0..17
	.word	uc_a_none, uc_a_shot, uc_a_rel, uc_a_hold, uc_t_calibration
	.word	uc_a_auto, uc_a_vdc, uc_a_vac, uc_a_cont, uc_a_diode, uc_a_res, uc_a_cap
	.word	uc_a_tc, uc_a_tf, uc_a_sdc, uc_a_sac, uc_a_ldc, uc_a_lac
uc_bmp_header:					@ 320 x -240, 16 bits per pixel, 2835 pixels per metre
	.byte	0x42, 0x4D, 0x36, 0x58, 0x02, 0x00, 0, 0, 0, 0, 0x36, 0, 0, 0
	.byte	0x28, 0, 0, 0, 0x40, 0x01, 0, 0, 0x10, 0xFF, 0xFF, 0xFF, 1, 0, 0x10, 0
	.byte	0, 0, 0, 0, 0x00, 0x58, 0x02, 0x00, 0x13, 0x0B, 0, 0, 0x13, 0x0B, 0, 0
	.byte	0, 0, 0, 0, 0, 0, 0, 0
uc_dir:		.asciz	"2:/Settings"
	.global	uc_path
uc_path:	.asciz	"2:/Settings/USERCAL.BIN"
uc_t_calibration: .asciz "Calibration"
uc_t_shortcuts:	.asciz	"Shortcuts"
uc_t_p1:	.asciz	"CAL P1"
uc_t_p2:	.asciz	"CAL P2"
uc_t_raw:	.asciz	"raw"
uc_t_ref:	.asciz	"ref"
uc_t_step:	.asciz	"step"
uc_t_empty:	.asciz	""
uc_t_cal:	.asciz	"CAL"
uc_t_calibrate:	.asciz	"Calibrate"
uc_t_resetall:	.asciz	"Reset all"
uc_f_entries:	.asciz	"Entries: %d"
uc_m_keys:	.asciz	"HOLD store, REL reset"
uc_m_wait:	.asciz	"wait for readings"
uc_m_stored:	.asciz	"two points stored"
uc_m_range:	.asciz	"refused: out of limits"
uc_m_changed:	.asciz	"refused: range changed"
uc_m_close:	.asciz	"refused: points too close"
uc_m_point1:	.asciz	"point 1 stored"
uc_m_reset:	.asciz	"range reset"
uc_m_full:	.asciz	"table full"
uc_m_nonum:	.asciz	"no reading"
uc_r0:		.asciz	"Meter AUTO"
uc_r1:		.asciz	"Meter REL"
uc_r2:		.asciz	"Meter SHOT"
uc_r3:		.asciz	"Meter HOLD"
uc_r4:		.asciz	"Gen AUTO"
uc_r5:		.asciz	"Gen REL"
uc_r6:		.asciz	"Gen SHOT"
uc_a_none:	.asciz	"None"
uc_a_shot:	.asciz	"Screenshot"
uc_a_rel:	.asciz	"Relative"
uc_a_hold:	.asciz	"Hold"
uc_a_auto:	.asciz	"Auto"
uc_a_vdc:	.asciz	"V DC"
uc_a_vac:	.asciz	"V AC"
uc_a_cont:	.asciz	"Continuity"
uc_a_diode:	.asciz	"Diode"
uc_a_res:	.asciz	"Resistance"
uc_a_cap:	.asciz	"Capacitance"
uc_a_tc:	.asciz	"Temp C"
uc_a_tf:	.asciz	"Temp F"
uc_a_sdc:	.asciz	"mA DC"
uc_a_sac:	.asciz	"mA AC"
uc_a_ldc:	.asciz	"A DC"
uc_a_lac:	.asciz	"A AC"
uc_a_trend:	.asciz	"Trend view"
	.p2align 2
