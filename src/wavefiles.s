@ wavefiles.s - signal generator waveforms from files (design r4.4 with the corrections C28..C32):
@ "*.CSV" files of the folder 2:/Waveform, listed on the generator page after the 13 built-in
@ waveforms (waveform byte 0x20000f51 = 13 + k for the k-th listed file), at most 32, in directory
@ order; directories, hidden and system entries and names starting with '.' are not listed.
@ Part of the FNIRSI 2C53T firmware rewrite (hand-written Thumb-2 assembly).
@
@ File: one number per line: optional sign, digits, optional decimal point and digits, optional
@ exponent. Spaces and tabs around it, CR, LF, a UTF-8 byte order mark, blank lines and lines
@ starting with '#' are accepted; of a line with commas the first column counts. 2..4096 values,
@ at most 256 KB, each finite and not larger than 1e30 in magnitude. The values are resampled
@ linearly to 100 points and scaled from minimum..maximum to 0..4095 (all equal: 2048 each); the
@ fill then applies the amplitude as for the built-in waveforms.
@
@ Owners: the display task alone scans, allocates and frees the name block, reads files, writes the
@ 100-value cache and deletes. The key task (wave_key) changes only V4_WV_ASK, V4_WV_MSG and
@ V4_WV_IDX; the key handlers reach wave_fill through fill_output_waveform_table and read
@ V4_WV_COUNT. A file that cannot be used gives the output table its zero level.
@
@ Name block: 32 halfword offsets (from the block start), then the zero-terminated names.
@ The settings page 0x08006000 is neither written nor read here.

	.syntax unified
	.arch armv7e-m
	.fpu fpv4-sp-d16
	.thumb

	.include "src/parts/usb_ctl.inc"
	.include "src/parts/reserved_ram.inc"

	.equ	SHAPE_B,	0x20000F51	@ waveform byte
	.equ	AMPL_B,		0x20000F59	@ amplitude 1..30
	.equ	TABLE,		0x20000F5A	@ 100 halfwords, the output table
	.equ	SET_SUB,	0x20001061	@ generator page: 0 = the waveform list has the keys
	.equ	FIRST_ROW,	0x20001062	@ first row shown of the waveform list
	.equ	FONT_SMALL,	0x200010E4
	.equ	BUILTINS,	13
	.equ	WV_MAX,		32		@ files listed
	.equ	NAMES_HEAD,	64		@ the offsets of the name block
	.equ	ZERO_LEVEL,	20		@ table value of a cache value 0 (as the built-ins)
	.equ	CACHE_BYTES,	200
	.equ	MAX_VALUES,	4096
	.equ	MAX_FILE,	0x40000
	.equ	PATH_BYTES,	272		@ "2:/Waveform/" + a name of at most 255 bytes
	.equ	CTX,		PATH_BYTES	@ work block: path, parser context, read buffer
	.equ	CHUNK,		256
	.equ	BUF,		CTX + 56
	.equ	WORK_SIZE,	BUF + CHUNK

	.equ	C_PASS,		0		@ parser context: 0 first pass, 1 second pass
	.equ	C_COUNT,	4		@ values so far
	.equ	C_MIN,		8		@ f32
	.equ	C_MAX,		12		@ f32
	.equ	C_TOTAL,	16		@ values of the first pass
	.equ	C_PREV,		20		@ f32, the value before (second pass)
	.equ	C_OUT,		24		@ next cache entry 0..100
	.equ	C_STATE,	28		@ position in the line (wv_feed)
	.equ	C_MANT,		32		@ mantissa, at most 9 digits
	.equ	C_SCALE,	36		@ power of ten of the mantissa
	.equ	C_EXP,		40		@ written exponent, at most 9999
	.equ	C_SIGN,		44		@ bit 0 negative, bit 1 negative exponent
	.equ	C_BYTES,	48		@ bytes read
	.equ	C_CACHE,	52

	.section .text.wavefiles,"ax",%progbits
	.p2align 2

@ ============================================================================
@ any task
@ ============================================================================

@ ----------------------------------------------------------------------------
@ wave_boot - system_bring_up, before the first table fill: a saved waveform above 12 becomes Sine
@ (the file list is not saved). Leaf; changes r0, r1 and the flags.
@ ----------------------------------------------------------------------------
	.global	wave_boot
	.thumb_func
	.type	wave_boot, %function
wave_boot:
	ldr	r0, =SHAPE_B
	ldrb	r1, [r0]
	cmp	r1, #BUILTINS - 1
	bls	1f
	movs	r1, #0
	strb	r1, [r0]
1:	bx	lr

@ ----------------------------------------------------------------------------
@ wave_picture_shape / wave_picture_r1 - the waveform number used for the page pictures: the
@ waveform byte, or 0 (Sine) for a file. Result in r0 / r1. Leaf; changes only that register and
@ the flags.
@ ----------------------------------------------------------------------------
	.global	wave_picture_shape
	.thumb_func
	.type	wave_picture_shape, %function
wave_picture_shape:
	ldr	r0, =SHAPE_B
	ldrb	r0, [r0]
	cmp	r0, #BUILTINS - 1
	it	hi
	movhi	r0, #0
	bx	lr

	.global	wave_picture_r1
	.thumb_func
	.type	wave_picture_r1, %function
wave_picture_r1:
	ldr	r1, =SHAPE_B
	ldrb	r1, [r1]
	cmp	r1, #BUILTINS - 1
	it	hi
	movhi	r1, #0
	bx	lr

@ ----------------------------------------------------------------------------
@ wave_cmp_next - r0 = the waveform byte (key 12 on the list): sets the flags of r0 against the
@ last row from which the cursor moves down (11 + listed files). Leaf; changes r1 and the flags.
@ ----------------------------------------------------------------------------
	.global	wave_cmp_next
	.thumb_func
	.type	wave_cmp_next, %function
wave_cmp_next:
	ldr	r1, =V4
	ldrb	r1, [r1, #V4_WV_COUNT]
	adds	r1, #BUILTINS - 2
	cmp	r0, r1
	bx	lr

@ ----------------------------------------------------------------------------
@ wave_fill - the file case of fill_output_waveform_table (tail call, waveform above 12), also run
@ by the display task after a load: 100 table values a * cache / 33 + 20 as the built-ins when the
@ cache holds the selected file, else the zero level. Nothing for a built-in waveform. Interrupts
@ are off for the 100 values. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	wave_fill
	.thumb_func
	.type	wave_fill, %function
wave_fill:
	push	{r4, r5, r6, lr}
	mrs	r6, primask
	cpsid	i
	ldr	r0, =SHAPE_B
	ldrb	r1, [r0]			@ r1 = waveform
	cmp	r1, #BUILTINS
	blo	9f
	ldrb	r2, [r0, #AMPL_B - SHAPE_B]	@ r2 = amplitude
	ldr	r0, =V4
	ldrb	r3, [r0, #V4_WV_LOADED]
	ldr	r0, [r0, #V4_WV_CACHE]		@ r0 = cache
	cmp	r3, r1
	it	ne
	movne	r0, #0
	ldr	r3, =TABLE
	movs	r4, #0				@ r4 = index
	movs	r5, #33
1:	movs	r1, #0
	cmp	r0, #0
	beq	2f
	ldrh	r1, [r0, r4, lsl #1]
	muls	r1, r2, r1
	udiv	r1, r1, r5
2:	adds	r1, #ZERO_LEVEL
	strh	r1, [r3, r4, lsl #1]
	adds	r4, #1
	cmp	r4, #100
	blo	1b
9:	msr	primask, r6
	pop	{r4, r5, r6, pc}

	.ltorg

@ ============================================================================
@ key task
@ ============================================================================

@ ----------------------------------------------------------------------------
@ wv_post - r0 = display code: sends it to the display queue (waits). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	wv_post, %function
wv_post:
	push	{r0, lr}
	ldr	r0, =DISPLAY_QUEUE
	ldr	r0, [r0]
	mov	r1, sp
	mov	r2, #0xFFFFFFFF
	bl	queue_send_timeout
	pop	{r0, pc}

@ ----------------------------------------------------------------------------
@ wave_key - r0 = key code (key task, from key_task_dispatch, after usercal_key). Generator page:
@ with the list in charge, key 6 on a file row asks to delete it and key 5 asks to delete all
@ listed files; in the question key 15 deletes, key 10 does not, 1 / 17 / 18 / 19 / 22 drop the
@ question and act as usual, other keys do nothing. Refused with a message while the PC has the
@ drive. A shown message goes with the next key.
@ Output: r0 = 1 consumed, 0 the key goes on to its usual handler. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	wave_key
	.thumb_func
	.type	wave_key, %function
wave_key:
	push	{r4, r5, r6, lr}
	mov	r4, r0				@ r4 = key
	ldr	r5, =V4
	ldrb	r6, [r5, #V4_WV_ASK]		@ r6 = question
	ldr	r0, =UI_PAGE
	ldrb	r0, [r0]
	and	r0, r0, #0x7F
	cmp	r0, #3
	beq	1f
	movs	r0, #0				@ another page: no message, no question
	strb	r0, [r5, #V4_WV_MSG]
	cmp	r6, #WV_ASK_BUSY
	it	ne
	strbne	r0, [r5, #V4_WV_ASK]
	b	9f
1:	cmp	r6, #0
	beq	4f
	cmp	r4, #1				@ keys that leave the page
	beq	3f
	cmp	r4, #17
	beq	3f
	cmp	r4, #18
	beq	3f
	cmp	r4, #19
	beq	3f
	cmp	r4, #22
	beq	3f
	cmp	r6, #WV_ASK_BUSY
	beq	8f
	cmp	r4, #15
	bne	2f
	movs	r0, #WV_ASK_BUSY
	strb	r0, [r5, #V4_WV_ASK]
	movs	r0, #WV_CODE_DELETE
	bl	wv_post
	b	8f
2:	cmp	r4, #10
	bne	8f
	movs	r0, #0
	strb	r0, [r5, #V4_WV_ASK]
	movs	r0, #0x17			@ the list again
	bl	wv_post
	b	8f
3:	cmp	r6, #WV_ASK_BUSY
	beq	9f
	movs	r0, #0
	strb	r0, [r5, #V4_WV_ASK]
	b	9f
4:	ldrb	r0, [r5, #V4_WV_MSG]
	cmp	r0, #0
	beq	5f
	movs	r0, #0
	strb	r0, [r5, #V4_WV_MSG]
	movs	r0, #0x17
	bl	wv_post
5:	ldr	r0, =SET_SUB
	ldrb	r0, [r0]
	cmp	r0, #0
	bne	9f
	ldrb	r1, [r5, #V4_WV_COUNT]		@ r1 = files
	cmp	r4, #6
	bne	6f
	ldr	r0, =SHAPE_B
	ldrb	r0, [r0]
	subs	r0, #BUILTINS			@ r0 = file index
	blo	9f
	cmp	r0, r1
	bhs	9f
	movs	r2, #WV_ASK_ONE
	b	7f
6:	cmp	r4, #5
	bne	9f
	cmp	r1, #0
	beq	9f
	movs	r0, #WV_IDX_ALL
	movs	r2, #WV_ASK_ALL
7:	strb	r0, [r5, #V4_WV_IDX]
	ldr	r0, =V
	ldrb	r0, [r0, #V_HOSTDRV]
	cmp	r0, #0
	beq	71f
	movs	r0, #WV_MSG_DRIVE
	strb	r0, [r5, #V4_WV_MSG]
	b	72f
71:	strb	r2, [r5, #V4_WV_ASK]
72:	movs	r0, #0x17
	bl	wv_post
8:	movs	r0, #1
	pop	{r4, r5, r6, pc}
9:	movs	r0, #0
	pop	{r4, r5, r6, pc}

	.ltorg

@ ============================================================================
@ display task
@ ============================================================================

@ ----------------------------------------------------------------------------
@ wave_open - display code 0x16 (the title of the generator page, sent when the page opens): scans
@ the folder, then draws the title (fn_080106e8). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	wave_open
	.thumb_func
	.type	wave_open, %function
wave_open:
	push	{r4, lr}
	ldr	r0, =UI_PAGE
	ldrb	r0, [r0]
	cmp	r0, #3
	bne	1f
	bl	wave_scan
1:	pop	{r4, lr}
	b.w	fn_080106e8

@ ----------------------------------------------------------------------------
@ wv_match - r0 = directory entry record (attribute at +8, name at +0x16). Output: r0 = length of
@ the name when it is listed, else 0. Leaf; changes r1..r3 and the flags.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	wv_match, %function
wv_match:
	ldrb	r1, [r0, #8]
	tst	r1, #0x1E			@ hidden, system, volume label, directory
	bne	9f
	adds	r0, #0x16
	ldrb	r1, [r0]
	cmp	r1, #'.'
	beq	9f
	movs	r2, #0				@ r2 = length
1:	ldrb	r1, [r0, r2]
	cmp	r1, #0
	beq	2f
	adds	r2, #1
	cmp	r2, #255
	blo	1b
2:	cmp	r2, #5
	blo	9f
	adds	r3, r0, r2
	ldrb	r1, [r3, #-4]
	cmp	r1, #'.'
	bne	9f
	ldrb	r1, [r3, #-3]
	orr	r1, r1, #0x20
	cmp	r1, #'c'
	bne	9f
	ldrb	r1, [r3, #-2]
	orr	r1, r1, #0x20
	cmp	r1, #'s'
	bne	9f
	ldrb	r1, [r3, #-1]
	orr	r1, r1, #0x20
	cmp	r1, #'v'
	bne	9f
	mov	r0, r2
	bx	lr
9:	movs	r0, #0
	bx	lr

@ ----------------------------------------------------------------------------
@ wave_scan - lists the files of 2:/Waveform into a new name block and installs it (wv_install);
@ drops a question and a message and sets the first row shown to min(waveform, rows - 6). While
@ the PC has the drive, or without memory, or after a read error, the list stays as it is and a
@ message is set. A folder that does not open gives an empty list. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	wave_scan
	.thumb_func
	.type	wave_scan, %function
wave_scan:
	push	{r4, r5, r6, r7, r8, r9, r10, r11, lr}
	sub	sp, #12
	ldr	r4, =V4
	movs	r0, #0
	strb	r0, [r4, #V4_WV_ASK]
	strb	r0, [r4, #V4_WV_MSG]
	movs	r5, #0				@ r5 = directory object
	movs	r6, #0				@ r6 = entry record
	movs	r7, #0				@ r7 = new name block
	movs	r0, #0x30
	bl	alloc_units_of_32_bytes
	mov	r5, r0
	cmp	r0, #0
	beq	70f
	mov.w	r0, #0x118
	bl	alloc_units_of_32_bytes
	mov	r6, r0
	cmp	r0, #0
	beq	70f
	bl	storage_lock
	ldr	r0, =V
	ldrb	r0, [r0, #V_HOSTDRV]
	cmp	r0, #0
	beq	1f
	movs	r0, #WV_MSG_DRIVE
	b	61f
1:	movs	r8, #0				@ pass 1: r8 = files, r9 = bytes of their names
	movs	r9, #0
	mov	r0, r5
	ldr	r1, =wv_dir
	bl	dir_open
	cmp	r0, #0
	bne	5f				@ no folder: an empty list
2:	mov	r0, r5
	mov	r1, r6
	bl	dir_read_entry
	cmp	r0, #0
	bne	6f
	ldrb	r0, [r6, #0x16]
	cmp	r0, #0
	beq	3f
	mov	r0, r6
	bl	wv_match
	cmp	r0, #0
	beq	2b
	add	r9, r9, r0
	add	r9, r9, #1
	add	r8, r8, #1
	cmp	r8, #WV_MAX
	blo	2b
3:	mov	r0, r5
	bl	object_release
	cmp	r8, #0
	beq	5f
	add	r9, r9, #NAMES_HEAD		@ r9 = block size
	mov	r0, r9
	bl	alloc_units_of_32_bytes
	mov	r7, r0
	cmp	r0, #0
	bne	4f
	movs	r0, #WV_MSG_NOMEM
	b	61f
4:	mov	r0, r5				@ pass 2: r10 = index, r11 = offset of the next name
	ldr	r1, =wv_dir
	bl	dir_open
	movs	r10, #0
	mov	r11, #NAMES_HEAD
	cmp	r0, #0
	bne	49f
41:	cmp	r10, r8
	bhs	48f
	mov	r0, r5
	mov	r1, r6
	bl	dir_read_entry
	cmp	r0, #0
	bne	48f
	ldrb	r0, [r6, #0x16]
	cmp	r0, #0
	beq	48f
	mov	r0, r6
	bl	wv_match
	cmp	r0, #0
	beq	41b
	add	r1, r11, r0
	add	r1, r1, #1
	cmp	r1, r9
	bhi	48f
	strh	r11, [r7, r10, lsl #1]
	add	r2, r6, #0x16
	add	r3, r7, r11
	mov	r11, r1
	movs	r1, #0
42:	cmp	r1, r0
	bhs	43f
	ldrb	r12, [r2, r1]
	strb	r12, [r3, r1]
	adds	r1, #1
	b	42b
43:	movs	r12, #0
	strb	r12, [r3, r1]
	add	r10, r10, #1
	b	41b
48:	mov	r0, r5
	bl	object_release
49:	mov	r8, r10
5:	bl	storage_unlock
	mov	r0, r7
	mov	r1, r8
	bl	wv_install
	movs	r7, #0				@ the block belongs to the list now
	b	75f
6:	mov	r0, r5				@ read error: the list stays
	bl	object_release
	movs	r0, #WV_MSG_READ
61:	strb	r0, [r4, #V4_WV_MSG]
	bl	storage_unlock
	b	75f
70:	movs	r0, #WV_MSG_NOMEM
	strb	r0, [r4, #V4_WV_MSG]
75:	cmp	r5, #0
	beq	76f
	mov	r0, r5
	bl	free_units_of_32_bytes
76:	cmp	r6, #0
	beq	77f
	mov	r0, r6
	bl	free_units_of_32_bytes
77:	ldr	r0, =UI_PAGE			@ byte 0x20001062 belongs to the shown page
	ldrb	r0, [r0]
	and	r0, r0, #0x7F
	cmp	r0, #3
	bne	78f
	ldrb	r1, [r4, #V4_WV_COUNT]		@ first row = min(waveform, rows - 6)
	adds	r1, #BUILTINS - 6
	ldr	r0, =SHAPE_B
	ldrb	r0, [r0]
	cmp	r0, r1
	it	hi
	movhi	r0, r1
	ldr	r1, =FIRST_ROW
	strb	r0, [r1]
78:	add	sp, #12
	pop	{r4, r5, r6, r7, r8, r9, r10, r11, pc}

	.ltorg

@ ----------------------------------------------------------------------------
@ wv_install - r0 = new name block (0: none), r1 = its files. A selected file keeps its selection
@ by name; when its name is gone the waveform becomes Sine. The cache is marked empty; the old
@ block is freed. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	wv_install, %function
wv_install:
	push	{r4, r5, r6, r7, r8, r9, r10, lr}
	ldr	r4, =V4
	mov	r5, r0				@ r5 = new block
	mov	r6, r1				@ r6 = its files
	ldr	r0, =SHAPE_B
	ldrb	r7, [r0]			@ r7 = waveform
	mov	r8, r7				@ r8 = waveform afterwards
	cmp	r7, #BUILTINS
	blo	5f
	movs	r8, #0
	ldr	r9, [r4, #V4_WV_NAMES]
	sub	r0, r7, #BUILTINS
	ldrb	r1, [r4, #V4_WV_COUNT]
	cmp	r9, #0
	beq	5f
	cmp	r0, r1
	bhs	5f
	ldrh	r0, [r9, r0, lsl #1]
	add	r9, r9, r0			@ r9 = the selected name
	movs	r10, #0				@ r10 = new index
1:	cmp	r10, r6
	bhs	5f
	ldrh	r0, [r5, r10, lsl #1]
	add	r0, r0, r5
	mov	r1, r9
2:	ldrb	r2, [r0], #1
	ldrb	r3, [r1], #1
	cmp	r2, r3
	bne	3f
	cmp	r2, #0
	bne	2b
	add	r8, r10, #BUILTINS
	b	5f
3:	add	r10, r10, #1
	b	1b
5:	mrs	r3, primask
	cpsid	i
	ldr	r9, [r4, #V4_WV_NAMES]		@ r9 = old block
	str	r5, [r4, #V4_WV_NAMES]
	strb	r6, [r4, #V4_WV_COUNT]
	movs	r0, #0
	strb	r0, [r4, #V4_WV_LOADED]
	ldr	r0, =SHAPE_B
	ldrb	r1, [r0]
	cmp	r1, r7				@ unchanged since read above
	it	eq
	strbeq	r8, [r0]
	msr	primask, r3
	cmp	r9, #0
	beq	6f
	mov	r0, r9
	bl	free_units_of_32_bytes
6:	cmp	r7, r8
	beq	9f
	cmp	r8, #BUILTINS
	bhs	9f
	bl	fill_output_waveform_table
9:	pop	{r4, r5, r6, r7, r8, r9, r10, pc}

@ ----------------------------------------------------------------------------
@ wv_path - r0 = destination (PATH_BYTES), r1 = file index below the count: writes
@ "2:/Waveform/<name>". Leaf; changes r0..r3 and the flags.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	wv_path, %function
wv_path:
	ldr	r2, =V4
	ldr	r2, [r2, #V4_WV_NAMES]
	ldrh	r3, [r2, r1, lsl #1]
	add	r3, r3, r2			@ r3 = name
	ldr	r2, =wv_dir
1:	ldrb	r1, [r2], #1
	cmp	r1, #0
	beq	2f
	strb	r1, [r0], #1
	b	1b
2:	movs	r1, #'/'
	strb	r1, [r0], #1
3:	ldrb	r1, [r3], #1
	strb	r1, [r0], #1
	cmp	r1, #0
	bne	3b
	bx	lr

@ ----------------------------------------------------------------------------
@ wave_prepare - at the start of every drawing of the waveform list: keeps the waveform inside the
@ list and the selected row among the six shown, and loads the selected file into the cache and
@ the output table when the cache does not hold it (not while a question is open). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	wave_prepare
	.thumb_func
	.type	wave_prepare, %function
wave_prepare:
	push	{r4, r5, r6, lr}
	ldr	r4, =V4
	ldrb	r5, [r4, #V4_WV_COUNT]
	adds	r5, #BUILTINS			@ r5 = rows
	ldr	r0, =SHAPE_B
	ldrb	r6, [r0]			@ r6 = waveform
	cmp	r6, r5
	blo	1f
	movs	r6, #0
	strb	r6, [r0]
	bl	fill_output_waveform_table
1:	ldr	r0, =FIRST_ROW
	ldrb	r1, [r0]
	subs	r2, r5, #6
	cmp	r1, r2
	it	hi
	movhi	r1, r2
	cmp	r6, r1
	it	lo
	movlo	r1, r6
	adds	r2, r1, #5
	cmp	r6, r2
	it	hi
	subhi	r1, r6, #5
	strb	r1, [r0]
	ldrb	r0, [r4, #V4_WV_ASK]
	cmp	r0, #0
	bne	9f
	cmp	r6, #BUILTINS
	blo	9f
	ldrb	r0, [r4, #V4_WV_LOADED]
	cmp	r0, r6
	beq	9f
	mov	r0, r6
	bl	wv_load
9:	pop	{r4, r5, r6, pc}

	.ltorg

@ ----------------------------------------------------------------------------
@ wv_load - r0 = waveform 13 + k of a listed file: reads the file twice (checks, then the 100
@ values) into the cache and fills the output table. A file that is refused gives the zero level
@ and a message and is not read again until another is loaded or the folder is scanned. While the
@ PC has the drive, or without memory, only the message is set. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	wv_load, %function
wv_load:
	push	{r4, r5, r6, r7, r8, r9, r10, lr}
	ldr	r4, =V4
	mov	r7, r0				@ r7 = waveform
	movs	r5, #0				@ r5 = file object
	movs	r6, #0				@ r6 = work block
	movs	r8, #WV_MSG_NOMEM		@ r8 = message
	movs	r0, #0
	strb	r0, [r4, #V4_WV_LOADED]
	ldr	r9, [r4, #V4_WV_CACHE]		@ r9 = cache
	cmp	r9, #0
	bne	1f
	movs	r0, #CACHE_BYTES
	bl	alloc_units_of_32_bytes
	mov	r9, r0
	str	r0, [r4, #V4_WV_CACHE]
	cmp	r0, #0
	beq	8f
1:	movw	r0, #0x102C
	bl	alloc_units_of_32_bytes
	mov	r5, r0
	cmp	r0, #0
	beq	8f
	movw	r0, #WORK_SIZE
	bl	alloc_units_of_32_bytes
	mov	r6, r0
	cmp	r0, #0
	beq	8f
	sub	r1, r7, #BUILTINS
	bl	wv_path				@ r0 = work block
	bl	storage_lock
	movs	r8, #WV_MSG_DRIVE
	ldr	r0, =V
	ldrb	r0, [r0, #V_HOSTDRV]
	cmp	r0, #0
	bne	7f
	add	r10, r6, #CTX			@ r10 = parser context
	movs	r0, #0
	str	r0, [r10, #C_PASS]
	str	r0, [r10, #C_TOTAL]
	str	r9, [r10, #C_CACHE]
	mov	r0, r5
	mov	r1, r6
	bl	wv_read_pass
	cmp	r0, #0
	bne	6f
	ldr	r0, [r10, #C_COUNT]
	cmp	r0, #2
	blo	6f
	str	r0, [r10, #C_TOTAL]
	movs	r0, #1
	str	r0, [r10, #C_PASS]
	mov	r0, r5
	mov	r1, r6
	bl	wv_read_pass
	cmp	r0, #0
	bne	6f
	ldr	r0, [r10, #C_OUT]
	cmp	r0, #100
	bne	6f
	movs	r8, #0
	b	7f
6:	movs	r8, #WV_MSG_BAD
7:	bl	storage_unlock
8:	cmp	r8, #WV_MSG_BAD
	bne	82f
	movs	r0, #0
	movs	r1, #0
81:	strh	r0, [r9, r1]
	adds	r1, #2
	cmp	r1, #CACHE_BYTES
	blo	81b
	b	83f
82:	cmp	r8, #0
	bne	84f
83:	strb	r7, [r4, #V4_WV_LOADED]
84:	cmp	r8, #0				@ success leaves a message that is shown
	beq	87f
	strb	r8, [r4, #V4_WV_MSG]
87:	cmp	r6, #0
	beq	85f
	mov	r0, r6
	bl	free_units_of_32_bytes
85:	cmp	r5, #0
	beq	86f
	mov	r0, r5
	bl	free_units_of_32_bytes
86:	ldrb	r0, [r4, #V4_WV_LOADED]
	cmp	r0, #0
	beq	9f
	bl	wave_fill
9:	pop	{r4, r5, r6, r7, r8, r9, r10, pc}

	.ltorg

@ ----------------------------------------------------------------------------
@ wv_read_pass - r0 = file object, r1 = work block (path, context with C_PASS, C_TOTAL and
@ C_CACHE set, read buffer): reads the whole file through wv_feed, a final line end added.
@ Output: r0 = 0 every line accepted, 1 refused or a file error. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	wv_read_pass, %function
wv_read_pass:
	push	{r4, r5, r6, r7, r8, lr}
	sub	sp, #8
	mov	r4, r0				@ r4 = file object
	mov	r5, r1				@ r5 = work block
	add	r6, r5, #CTX			@ r6 = context
	movs	r0, #0
	str	r0, [r6, #C_COUNT]
	str	r0, [r6, #C_OUT]
	str	r0, [r6, #C_STATE]
	str	r0, [r6, #C_BYTES]
	mov	r0, r4
	mov	r1, r5
	movs	r2, #1
	bl	file_open
	cmp	r0, #0
	bne	8f
1:	movs	r0, #0
	str	r0, [sp]
	mov	r0, r4
	add	r1, r5, #BUF
	mov.w	r2, #CHUNK
	mov	r3, sp
	bl	file_read
	cmp	r0, #0
	bne	7f
	ldr	r7, [sp]			@ r7 = bytes in the buffer
	cmp	r7, #0
	beq	5f
	movs	r8, #0				@ r8 = index
	ldr	r0, [r6, #C_BYTES]
	cmp	r0, #0
	bne	3f
	cmp	r7, #3				@ byte order mark at the start
	blo	3f
	ldrb	r0, [r5, #BUF]
	cmp	r0, #0xEF
	bne	3f
	ldrb	r0, [r5, #BUF + 1]
	cmp	r0, #0xBB
	bne	3f
	ldrb	r0, [r5, #BUF + 2]
	cmp	r0, #0xBF
	it	eq
	moveq	r8, #3
3:	ldr	r0, [r6, #C_BYTES]
	add	r0, r0, r7
	str	r0, [r6, #C_BYTES]
	cmp	r0, #MAX_FILE
	bhi	7f
4:	cmp	r8, r7
	bhs	1b
	add	r1, r5, #BUF
	ldrb	r1, [r1, r8]
	mov	r0, r6
	bl	wv_feed
	cmp	r0, #0
	bne	7f
	add	r8, r8, #1
	b	4b
5:	mov	r0, r6				@ end of file: close the last line
	movs	r1, #10
	bl	wv_feed
	cmp	r0, #0
	bne	7f
	mov	r0, r4
	bl	file_close
	movs	r0, #0
	b	9f
7:	mov	r0, r4
	bl	file_close
8:	movs	r0, #1
9:	add	sp, #8
	pop	{r4, r5, r6, r7, r8, pc}

@ ----------------------------------------------------------------------------
@ wv_feed - r0 = parser context, r1 = next byte. Positions (C_STATE): 0 line start, 1 after the
@ sign, 2 integer digits, 3 point without an integer digit, 4 fraction, 5 after 'e', 6 after the
@ exponent sign, 7 exponent digits, 8 blanks after the number, 9 rest of the line ignored.
@ Output: r0 = 0 accepted, 1 refused. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	wv_feed, %function
wv_feed:
	ldr	r2, [r0, #C_STATE]		@ r2 = position
	cmp	r1, #10				@ line end
	beq	20f
	cmp	r1, #13
	beq	20f
	cmp	r2, #9
	beq	80f
	cmp	r1, #32				@ space
	beq	30f
	cmp	r1, #9
	beq	30f
	sub	r3, r1, #'0'			@ r3 = digit value
	cmp	r3, #10
	blo	40f
	cmp	r1, #44				@ comma
	beq	50f
	cmp	r1, #'.'
	beq	60f
	orr	r12, r1, #0x20
	cmp	r12, #'e'
	beq	65f
	cmp	r1, #'+'
	beq	70f
	cmp	r1, #'-'
	beq	70f
	cmp	r1, #35				@ number sign
	bne	81f
	cmp	r2, #0
	bne	81f
	movs	r2, #9
	b	79f
20:	cmp	r2, #0				@ blank line
	beq	80f
	cmp	r2, #9
	beq	22f
	b	50f
22:	movs	r2, #0
	b	79f
30:	cmp	r2, #0				@ blank
	beq	80f
	cmp	r2, #8
	beq	80f
	cmp	r2, #2
	beq	31f
	cmp	r2, #4
	beq	31f
	cmp	r2, #7
	bne	81f
31:	movs	r2, #8
	b	79f
40:	cmp	r2, #8				@ digit
	beq	81f
	cmp	r2, #5
	bhs	45f
	cmp	r2, #0				@ a number without a sign starts here
	bne	41f
	str	r2, [r0, #C_SIGN]
41:	cmp	r2, #1
	bhi	42f
	movs	r12, #0				@ first digit: empty mantissa
	str	r12, [r0, #C_MANT]
	str	r12, [r0, #C_SCALE]
	str	r12, [r0, #C_EXP]
	movs	r2, #2
	b	43f
42:	cmp	r2, #3
	bne	43f
	movs	r2, #4
43:	ldr	r12, [r0, #C_MANT]
	ldr	r1, =100000000
	cmp	r12, r1
	bhs	44f				@ full: the digit only moves the scale
	add	r12, r12, r12, lsl #2
	add	r12, r3, r12, lsl #1
	str	r12, [r0, #C_MANT]
	cmp	r2, #4
	bne	79f
	ldr	r12, [r0, #C_SCALE]
	sub	r12, r12, #1
	str	r12, [r0, #C_SCALE]
	b	79f
44:	cmp	r2, #2
	bne	79f
	ldr	r12, [r0, #C_SCALE]
	add	r12, r12, #1
	str	r12, [r0, #C_SCALE]
	b	79f
45:	movs	r2, #7				@ exponent digit
	ldr	r12, [r0, #C_EXP]
	add	r12, r12, r12, lsl #2
	add	r12, r3, r12, lsl #1
	movw	r1, #9999
	cmp	r12, r1
	it	hi
	movhi	r12, r1
	str	r12, [r0, #C_EXP]
	b	79f
50:	cmp	r2, #2				@ comma or line end: a complete number is due
	beq	51f
	cmp	r2, #4
	beq	51f
	cmp	r2, #7
	beq	51f
	cmp	r2, #8
	bne	81f
51:	movs	r2, #9
	cmp	r1, #44				@ comma
	it	ne
	movne	r2, #0
	str	r2, [r0, #C_STATE]
	b.w	wv_emit
60:	cmp	r2, #2				@ point
	beq	62f
	cmp	r2, #1
	beq	61f
	cmp	r2, #0
	bne	81f
	str	r2, [r0, #C_SIGN]
61:	movs	r12, #0
	str	r12, [r0, #C_MANT]
	str	r12, [r0, #C_SCALE]
	str	r12, [r0, #C_EXP]
	movs	r2, #3
	b	79f
62:	movs	r2, #4
	b	79f
65:	cmp	r2, #2				@ exponent letter
	beq	66f
	cmp	r2, #4
	bne	81f
66:	movs	r2, #5
	b	79f
70:	cmp	r2, #0				@ sign
	bne	72f
	movs	r12, #0
	cmp	r1, #'-'
	it	eq
	moveq	r12, #1
	str	r12, [r0, #C_SIGN]
	movs	r2, #1
	b	79f
72:	cmp	r2, #5
	bne	81f
	cmp	r1, #'-'
	bne	73f
	ldr	r12, [r0, #C_SIGN]
	orr	r12, r12, #2
	str	r12, [r0, #C_SIGN]
73:	movs	r2, #6
79:	str	r2, [r0, #C_STATE]
80:	movs	r0, #0
	bx	lr
81:	movs	r0, #1
	bx	lr

	.ltorg

@ ----------------------------------------------------------------------------
@ wv_emit - r0 = parser context with a complete number: forms the value, refuses more than 4096
@ values and magnitudes above 1e30, then in the first pass keeps minimum and maximum and in the
@ second writes the cache entries that lie between this value and the one before.
@ Output: r0 = 0 accepted, 1 refused. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	wv_emit, %function
wv_emit:
	ldr	r1, [r0, #C_COUNT]
	cmp	r1, #MAX_VALUES
	bhs	81f
	ldr	r2, [r0, #C_MANT]
	vmov	s0, r2
	vcvt.f32.u32	s0, s0			@ s0 = value
	cmp	r2, #0
	beq	4f
	ldr	r2, [r0, #C_EXP]
	ldr	r3, [r0, #C_SIGN]
	tst	r3, #2
	it	ne
	rsbne	r2, r2, #0
	ldr	r3, [r0, #C_SCALE]
	adds	r2, r2, r3			@ r2 = power of ten
	cmp	r2, #80
	it	gt
	movgt	r2, #80
	cmn	r2, #80
	it	lt
	mvnlt	r2, #79
	vmov.f32	s1, #10.0
1:	cmp	r2, #0
	beq	4f
	blt	2f
	vmul.f32	s0, s0, s1
	subs	r2, #1
	b	1b
2:	vdiv.f32	s0, s0, s1
	adds	r2, #1
	b	1b
4:	ldr	r2, =0x7149F2CA			@ 1e30
	vmov	s1, r2
	vcmp.f32	s0, s1			@ s0 is not negative here
	vmrs	APSR_nzcv, fpscr
	bhi	81f				@ above, or unordered
	ldr	r2, [r0, #C_SIGN]
	tst	r2, #1
	it	ne
	vnegne.f32	s0, s0
	adds	r3, r1, #1
	str	r3, [r0, #C_COUNT]		@ r1 = index of this value
	ldr	r2, [r0, #C_PASS]
	cmp	r2, #0
	bne	5f
	cmp	r1, #0
	beq	41f
	vldr	s1, [r0, #C_MIN]
	vcmp.f32	s0, s1
	vmrs	APSR_nzcv, fpscr
	it	mi
	vstrmi	s0, [r0, #C_MIN]
	vldr	s1, [r0, #C_MAX]
	vcmp.f32	s0, s1
	vmrs	APSR_nzcv, fpscr
	it	gt
	vstrgt	s0, [r0, #C_MAX]
	b	80f
41:	vstr	s0, [r0, #C_MIN]
	vstr	s0, [r0, #C_MAX]
	b	80f
5:	ldr	r2, [r0, #C_TOTAL]
	cmp	r1, r2
	bhs	81f				@ more values than in the first pass
	subs	r2, #1				@ r2 = n - 1
	cmp	r1, #0
	beq	79f
	vldr	s1, [r0, #C_PREV]
	vldr	s2, [r0, #C_MIN]
	vldr	s3, [r0, #C_MAX]
	vsub.f32	s3, s3, s2		@ s3 = span
	push	{r4, r5}
	movs	r4, #99
	muls	r4, r1, r4			@ r4 = position of this value, in 1/99 of a step
	ldr	r3, [r0, #C_OUT]
6:	cmp	r3, #100
	bhs	7f
	mul	r5, r3, r2			@ position of entry r3
	cmp	r5, r4
	bgt	7f
	subs	r5, r5, r4
	adds	r5, #99				@ distance from the value before, 0..99
	vmov	s4, r5
	vcvt.f32.s32	s4, s4
	movs	r5, #99
	vmov	s5, r5
	vcvt.f32.s32	s5, s5
	vdiv.f32	s4, s4, s5
	vsub.f32	s5, s0, s1
	vmul.f32	s4, s4, s5
	vadd.f32	s4, s4, s1		@ s4 = interpolated value
	movw	r5, #2048
	vcmp.f32	s3, #0.0
	vmrs	APSR_nzcv, fpscr
	beq	65f
	vsub.f32	s4, s4, s2
	vdiv.f32	s4, s4, s3
	movw	r5, #4095
	vmov	s5, r5
	vcvt.f32.s32	s5, s5
	vmul.f32	s4, s4, s5
	vcvtr.s32.f32	s4, s4
	vmov	r5, s4
	usat	r5, #12, r5
65:	ldr	r12, [r0, #C_CACHE]
	strh	r5, [r12, r3, lsl #1]
	adds	r3, #1
	b	6b
7:	str	r3, [r0, #C_OUT]
	pop	{r4, r5}
79:	vstr	s0, [r0, #C_PREV]
80:	movs	r0, #0
	bx	lr
81:	movs	r0, #1
	bx	lr

	.ltorg

@ ----------------------------------------------------------------------------
@ wave_delete - display code WV_CODE_DELETE (key 15 in the question): deletes the asked file, or
@ every listed file, checks that each is gone (file_open: not found, dir_open: fails), scans
@ again and redraws the page. Refused with a message while the PC has the drive. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	wave_delete
	.thumb_func
	.type	wave_delete, %function
wave_delete:
	push	{r4, r5, r6, r7, r8, r9, r10, lr}
	ldr	r4, =V4
	ldrb	r0, [r4, #V4_WV_ASK]
	cmp	r0, #WV_ASK_BUSY
	bne	99f
	bl	tool_gen_owned			@ tools.s: the open tool drives the generator?
	cbz	r0, .Lwv_free
	movs	r0, #0				@ yes: the question is dropped, no file is touched
	strb	r0, [r4, #V4_WV_ASK]
	b	99f
.Lwv_free:
	movs	r9, #WV_MSG_NOMEM		@ r9 = message
	movs	r6, #0				@ r6 = path
	movw	r0, #0x102C
	bl	alloc_units_of_32_bytes
	mov	r5, r0				@ r5 = object for the checks
	cmp	r0, #0
	beq	7f
	mov.w	r0, #PATH_BYTES
	bl	alloc_units_of_32_bytes
	mov	r6, r0
	cmp	r0, #0
	beq	7f
	bl	storage_lock
	movs	r9, #WV_MSG_DRIVE
	ldr	r0, =V
	ldrb	r0, [r0, #V_HOSTDRV]
	cmp	r0, #0
	bne	6f
	movs	r9, #0
	ldrb	r7, [r4, #V4_WV_IDX]		@ r7 = next index, r8 = end
	ldrb	r8, [r4, #V4_WV_COUNT]
	cmp	r7, #WV_IDX_ALL
	bne	1f
	movs	r7, #0
	b	2f
1:	cmp	r7, r8
	bhs	6f
	add	r8, r7, #1
2:	cmp	r7, r8
	bhs	6f
	mov	r0, r6
	mov	r1, r7
	bl	wv_path
	mov	r0, r6
	bl	path_delete_at
	mov	r0, r5
	mov	r1, r6
	movs	r2, #1
	bl	file_open
	mov	r10, r0
	cmp	r0, #0
	bne	3f
	mov	r0, r5
	bl	file_close
	b	4f
3:	mov	r0, r5
	mov	r1, r6
	bl	dir_open
	cmp	r0, #0
	bne	31f
	mov	r0, r5
	bl	object_release
	b	4f
31:	cmp	r10, #4				@ not found by both: gone
	beq	5f
4:	movs	r9, #WV_MSG_DELETE
5:	adds	r7, #1
	b	2b
6:	bl	storage_unlock
7:	cmp	r5, #0
	beq	71f
	mov	r0, r5
	bl	free_units_of_32_bytes
71:	cmp	r6, #0
	beq	72f
	mov	r0, r6
	bl	free_units_of_32_bytes
72:	bl	wave_scan			@ also ends the question
	cmp	r9, #0
	beq	73f
	strb	r9, [r4, #V4_WV_MSG]
73:	bl	fn_08012778			@ display codes 8, 0x17, 0x18, 0x19
	bl	fn_080107c8
	bl	fn_080108c0
	bl	fn_08010924
99:	pop	{r4, r5, r6, r7, r8, r9, r10, pc}

	.ltorg

@ ----------------------------------------------------------------------------
@ wave_display_name - r0 = file index, r1 = destination (24 bytes): the name without ".CSV", at
@ most 20 characters (".." added when cut), bytes outside printable ASCII as '?'. An index
@ outside the list gives an empty text. Output: r0 = characters written. Leaf; changes r1..r3,
@ r12 and the flags.
@ ----------------------------------------------------------------------------
	.global	wave_display_name
	.thumb_func
	.type	wave_display_name, %function
wave_display_name:
	push	{r4, r5, r6, lr}
	mov	r4, r1				@ r4 = destination
	movs	r5, #0				@ r5 = characters
	ldr	r2, =V4
	ldrb	r3, [r2, #V4_WV_COUNT]
	ldr	r2, [r2, #V4_WV_NAMES]
	cmp	r0, r3
	bhs	8f
	ldrh	r3, [r2, r0, lsl #1]
	add	r2, r2, r3			@ r2 = name
	movs	r6, #0				@ r6 = its length
1:	ldrb	r3, [r2, r6]
	cmp	r3, #0
	beq	2f
	adds	r6, #1
	b	1b
2:	subs	r6, #4
3:	cmp	r5, r6
	bge	8f
	cmp	r5, #20
	bhs	6f
	ldrb	r3, [r2, r5]
	sub	r12, r3, #0x20
	cmp	r12, #0x5F
	it	hs
	movhs	r3, #63				@ question mark
	strb	r3, [r4, r5]
	adds	r5, #1
	b	3b
6:	movs	r3, #'.'
	strb	r3, [r4, r5]
	adds	r5, #1
	strb	r3, [r4, r5]
	adds	r5, #1
8:	movs	r3, #0
	strb	r3, [r4, r5]
	mov	r0, r5
	pop	{r4, r5, r6, pc}

@ ----------------------------------------------------------------------------
@ wave_row_name - r0 = waveform of a list row (draw_six_row_list_from_first_index, whose frame has
@ 24 bytes at sp + 0x10): r0 = its name, r10 = the font (built-in: 20 px, file: 16 px). Changes
@ r1..r3, r12 and the flags; keeps r4..r9 and r11.
@ ----------------------------------------------------------------------------
	.global	wave_row_name
	.thumb_func
	.type	wave_row_name, %function
wave_row_name:
	cmp	r0, #BUILTINS
	bhs	1f
	movw	r10, #0x1144
	movt	r10, #0x2000
	ldr	r1, =d_0804c61c
	ldr	r0, [r1, r0, lsl #2]
	bx	lr
1:	movw	r10, #(FONT_SMALL & 0xFFFF)
	movt	r10, #(FONT_SMALL >> 16)
	push	{r4, lr}
	add	r4, sp, #0x18			@ the caller's sp + 0x10
	mov	r1, r4
	subs	r0, #BUILTINS
	bl	wave_display_name
	mov	r0, r4
	pop	{r4, pc}

@ ----------------------------------------------------------------------------
@ wv_text - r0 = y, r1 = height, r2 = text: one box of the list panel (0..99), small font, white,
@ centred. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.thumb_func
	.type	wv_text, %function
wv_text:
	push	{r4, lr}
	sub	sp, #16
	str	r2, [sp, #0]
	ldr	r4, =FONT_SMALL
	str	r4, [sp, #4]
	movw	r4, #0xFFFF
	str	r4, [sp, #8]
	movs	r4, #1
	str	r4, [sp, #12]
	mov	r3, r1
	mov	r1, r0
	movs	r0, #0
	movs	r2, #100
	bl	draw_wrapped_text_in_box
	add	sp, #16
	pop	{r4, pc}

@ ----------------------------------------------------------------------------
@ wave_question - draws the open delete question into the list panel in place of the rows.
@ Output: r0 = 1 drawn, 0 no question. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	wave_question
	.thumb_func
	.type	wave_question, %function
wave_question:
	push	{r4, r5, lr}
	sub	sp, #28				@ sp: 24 bytes of text
	ldr	r4, =V4
	ldrb	r5, [r4, #V4_WV_ASK]		@ r5 = question
	movs	r0, #0
	cmp	r5, #0
	beq	9f
	cmp	r5, #WV_ASK_BUSY
	bne	1f
	movs	r0, #0x60
	movs	r1, #0x24
	ldr	r2, =wv_t_busy
	bl	wv_text
	b	8f
1:	cmp	r5, #WV_ASK_ALL
	beq	3f
	movs	r0, #0x30
	movs	r1, #0x18
	ldr	r2, =wv_t_delete
	bl	wv_text
	ldrb	r0, [r4, #V4_WV_IDX]
	mov	r1, sp
	bl	wave_display_name
	movs	r1, #63				@ question mark
	strb	r1, [sp, r0]
	adds	r0, #1
	movs	r1, #0
	strb	r1, [sp, r0]
	b	5f
3:	movs	r0, #0x30
	movs	r1, #0x18
	ldr	r2, =wv_t_delall
	bl	wv_text
	ldrb	r0, [r4, #V4_WV_COUNT]		@ "N wave files?"
	movs	r1, #10
	udiv	r2, r0, r1
	mls	r0, r2, r1, r0
	mov	r3, sp
	cmp	r2, #0
	beq	4f
	adds	r2, #'0'
	strb	r2, [r3], #1
4:	adds	r0, #'0'
	strb	r0, [r3], #1
	ldr	r0, =wv_t_files
41:	ldrb	r1, [r0], #1
	strb	r1, [r3], #1
	cmp	r1, #0
	bne	41b
5:	movs	r0, #0x4A
	movs	r1, #0x34
	mov	r2, sp
	bl	wv_text
	movs	r0, #0x90
	movs	r1, #0x18
	ldr	r2, =wv_t_yes
	bl	wv_text
	movs	r0, #0xB0
	movs	r1, #0x18
	ldr	r2, =wv_t_no
	bl	wv_text
8:	movs	r0, #1
9:	add	sp, #28
	pop	{r4, r5, pc}

@ ----------------------------------------------------------------------------
@ wave_message - draws the message, when one is set, over the bottom row of the list, or over the
@ top row when the bottom one is selected. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	wave_message
	.thumb_func
	.type	wave_message, %function
wave_message:
	push	{r4, lr}
	ldr	r0, =V4
	ldrb	r0, [r0, #V4_WV_MSG]
	cmp	r0, #0
	beq	9f
	cmp	r0, #WV_MSG_LAST
	bhi	9f
	ldr	r1, =wv_messages - 4
	ldr	r4, [r1, r0, lsl #2]		@ r4 = text
	movs	r0, #0xCC
	ldr	r1, =SHAPE_B
	ldrb	r1, [r1]
	ldr	r2, =FIRST_ROW
	ldrb	r2, [r2]
	subs	r1, r1, r2
	cmp	r1, #5
	it	eq
	moveq	r0, #0x18
	push	{r0, r1}
	adds	r1, r0, #3
	adds	r1, #0x20			@ y + 0x23
	bl	draw_gradient_bar
	pop	{r0, r1}
	movs	r1, #0x24
	mov	r2, r4
	bl	wv_text
9:	pop	{r4, pc}

	.ltorg

	.p2align 2
wv_messages:
	.word	wv_m_drive, wv_m_bad, wv_m_delete, wv_m_nomem, wv_m_read

	.global	wv_dir
wv_dir:		.asciz	"2:/Waveform"
wv_t_delete:	.asciz	"Delete"
wv_t_delall:	.asciz	"Delete all"
wv_t_files:	.asciz	" wave files?"
wv_t_yes:	.asciz	"HOLD = yes"
wv_t_no:	.asciz	"back = no"
wv_t_busy:	.asciz	"Deleting"
wv_m_drive:	.asciz	"PC has the drive"
wv_m_bad:	.asciz	"Bad wave file"
wv_m_delete:	.asciz	"Delete failed"
wv_m_nomem:	.asciz	"No memory"
wv_m_read:	.asciz	"Read error"
	.p2align 2
