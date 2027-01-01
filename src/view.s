@ view.s - the view engine of the tools that zoom and pan a record of samples (design r5, batch 1 part of the
@ framework).  Pure functions over a 12-byte view state; no hardware, no settings, no flash.
@ Part of the FNIRSI 2C53T firmware rewrite (hand-written Thumb-2 assembly).
@
@ State (12 bytes, word aligned; a tool keeps its own, T_VIEW of the tools block serves one):
@   xz    u8   horizontal zoom, visible items = max(N >> xz, min(N, 10))
@   yz    u8   vertical zoom 0..3, visible part of the full range = 1 >> yz
@   axis  u8   the axis the arrow keys move and zoom: 0 horizontal, 1 vertical
@   xp    u32  first visible item in 1/256 item
@   yc    s32  centre of the visible range in 1/256 of the full range height, 0 = the middle
@ N is the number of items of the record (1 .. 0x400000), W the number of screen columns.
@
@ How a tool uses the engine (the trend view in src/trend.s and the zoom view in src/zoom.s do it so; the
@ Bode plot of batch 5 and the eye diagram of batch 6 hook in the same way):
@   open hook    view_reset on the tools block's T_VIEW
@   key hook     view_key(T_VIEW, key, N) for the keys 5, 7, 11..14; 1 = draw again; 2 (key 7 on an
@                unzoomed view) is the tool's own.  N: trend 300 columns, zoom view the samples, bins or
@                values of what it shows, Bode its number of points, eye the 150 columns of its map
@   display      view_clamp(state, N) when N can have changed since the last key, then for every screen
@                column view_columns (smallest and largest of the items first..last, so one item is not
@                lost), view_row for every value with the tool's full range, view_column_of for a mark at
@                an item, and zoom_tag (src/zoom.s) for the factors on the top line

	.syntax unified
	.arch armv7e-m
	.fpu fpv4-sp-d16
	.thumb

	.equ	VW_XZ,		0
	.equ	VW_YZ,		1
	.equ	VW_AXIS,	2
	.equ	VW_XP,		4
	.equ	VW_YC,		8
	.equ	VW_MIN,		10		@ fewest items a zoom shows
	.equ	VW_YZMAX,	3		@ largest vertical zoom

	.section .text.view,"ax",%progbits
	.p2align 2

@ ----------------------------------------------------------------------------
@ view_reset - r0 = state: whole record, whole range, horizontal axis. Leaf; changes r1.
@ ----------------------------------------------------------------------------
	.global	view_reset
	.thumb_func
	.type	view_reset, %function
view_reset:
	movs	r1, #0				@ all zero
	str	r1, [r0, #0]			@ zooms and axis
	str	r1, [r0, #VW_XP]		@ first item
	str	r1, [r0, #VW_YC]		@ centre
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ view_visible - r0 = state, r1 = N. Output: r0 = items visible. Leaf; changes r2, r3.
@ ----------------------------------------------------------------------------
	.global	view_visible
	.thumb_func
	.type	view_visible, %function
view_visible:
	ldrb	r2, [r0, #VW_XZ]		@ zoom
	lsr	r0, r1, r2			@ N >> xz
	mov	r3, r1				@ at least min(N, 10)
	cmp	r3, #VW_MIN			@ more than the minimum?
	it	hi				@ yes
	movhi	r3, #VW_MIN			@ the minimum
	cmp	r0, r3				@ below it?
	it	lo				@ yes
	movlo	r0, r3				@ raise
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ view_clamp - r0 = state, r1 = N: the first visible item moved back inside a record of N items. Keeps
@ r4..r11.
@ ----------------------------------------------------------------------------
	.global	view_clamp
	.thumb_func
	.type	view_clamp, %function
view_clamp:
	push	{r4, r5, r6, lr}		@ work registers
	mov	r4, r0				@ r4 = state
	mov	r5, r1				@ r5 = N
	bl	view_visible			@ items visible
	subs	r0, r5, r0			@ N - visible
	lsls	r0, r0, #8			@ largest position
	ldr	r1, [r4, #VW_XP]		@ position
	cmp	r1, r0				@ past it?
	it	hi				@ yes
	strhi	r0, [r4, #VW_XP]		@ the end
	pop	{r4, r5, r6, pc}		@ done

@ ----------------------------------------------------------------------------
@ view_column_of - r0 = state, r1 = N (at most 16384), r2 = item 0..N-1, r3 = W (at most 301). Output:
@ r0 = screen column of the item's left edge, -1 left of the screen, W or more right of it. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	view_column_of
	.thumb_func
	.type	view_column_of, %function
view_column_of:
	push	{r4, r5, r6, lr}		@ work registers
	mov	r4, r0				@ r4 = state
	mov	r5, r2				@ r5 = item
	mov	r6, r3				@ r6 = W
	bl	view_visible			@ items visible
	lsls	r1, r0, #8			@ span in 1/256 item
	lsls	r2, r5, #8			@ the item in 1/256
	ldr	r3, [r4, #VW_XP]		@ first visible position
	subs	r2, r2, r3			@ from the left edge
	blo	1f				@ left of it
	muls	r2, r6, r2			@ x columns
	udiv	r0, r2, r1			@ / span
	pop	{r4, r5, r6, pc}		@ done
1:	mvn	r0, #0				@ -1
	pop	{r4, r5, r6, pc}		@ done

@ ----------------------------------------------------------------------------
@ view_columns - r0 = state, r1 = N, r2 = column 0..W-1, r3 = W. Output: r0 = first item of the column,
@ r1 = last item (both 0..N-1), r2 = position of the column's left edge inside the first item in 1/256.
@ Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	view_columns
	.thumb_func
	.type	view_columns, %function
view_columns:
	push	{r4, r5, r6, r7, r8, lr}	@ work registers
	mov	r4, r0				@ r4 = state
	mov	r5, r1				@ r5 = N
	mov	r6, r2				@ r6 = column
	mov	r7, r3				@ r7 = W
	bl	view_visible			@ items visible
	lsl	r8, r0, #8			@ r8 = span in 1/256 item
	umull	r0, r1, r6, r8			@ column * span
	mov	r2, r7				@ / W
	bl	view_udiv64			@ r0 = quotient
	ldr	r4, [r4, #VW_XP]		@ r4 = first visible position
	add	r3, r4, r0			@ a = position of the left edge
	adds	r6, #1				@ next column
	umull	r0, r1, r6, r8			@ (column + 1) * span
	mov	r2, r7				@ / W
	mov	r6, r3				@ r6 = a
	bl	view_udiv64			@ quotient
	add	r1, r4, r0			@ b = position of the right edge
	subs	r1, #1				@ b - 1
	lsrs	r1, r1, #8			@ last item
	lsrs	r0, r6, #8			@ first item
	cmp	r1, r0				@ a column inside one item?
	it	lo				@ yes
	movlo	r1, r0				@ last = first
	subs	r5, #1				@ N - 1
	cmp	r0, r5				@ past the record?
	it	hi				@ yes
	movhi	r0, r5				@ clamp
	cmp	r1, r5				@ past the record?
	it	hi				@ yes
	movhi	r1, r5				@ clamp
	uxtb	r2, r6				@ fraction of a
	pop	{r4, r5, r6, r7, r8, pc}	@ done

@ view_udiv64 - r0:r1 = dividend, r2 = divisor, r1 < divisor. Output: r0 = quotient. Shift and subtract,
@ 32 steps. Changes r0, r1, r3.
	.thumb_func
	.type	view_udiv64, %function
view_udiv64:
	movs	r3, #32				@ bits
1:	lsls	r0, r0, #1			@ carry = top bit of the low word; quotient bits enter below
	adcs	r1, r1, r1			@ into the remainder
	bcs	2f				@ the remainder passed 32 bits: it holds the divisor
	cmp	r1, r2				@ enough for the divisor?
	blo	3f				@ no
2:	subs	r1, r1, r2			@ take it
	adds	r0, #1				@ quotient bit
3:	subs	r3, #1				@ next bit
	bne	1b				@ more
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ view_row - r0 = state, r1 = H (rows, 1..256), s0 = value, s1 = lowest and s2 = highest value of the
@ full range (s2 > s1). Output: r0 = row 0 (top) .. H-1, clamped, r1 = 1 when the value lies inside the
@ visible range, else 0. Changes r2, s0..s5 and the flags.
@ ----------------------------------------------------------------------------
	.global	view_row
	.thumb_func
	.type	view_row, %function
view_row:
	ldrb	r2, [r0, #VW_YZ]		@ vertical zoom
	ldr	r0, [r0, #VW_YC]		@ centre in 1/256 of the range height
	vsub.f32	s3, s2, s1		@ s3 = full height
	vadd.f32	s4, s1, s2		@ sum of the ends
	vmov.f32	s5, #0.5		@ half
	vmul.f32	s4, s4, s5		@ s4 = middle
	vsub.f32	s0, s0, s4		@ value from the middle
	vdiv.f32	s0, s0, s3		@ in units of the full height
	vmov	s4, r0				@ centre
	vcvt.f32.s32	s4, s4, #8		@ / 256
	vsub.f32	s0, s0, s4		@ from the visible centre
	movs	r0, #1				@ 1 << yz
	lsls	r0, r2				@ vertical factor
	vmov	s4, r0				@ as integer
	vcvt.f32.u32	s4, s4			@ as float
	vmul.f32	s0, s0, s4		@ in units of the visible height
	vsub.f32	s0, s5, s0		@ 0 at the top, 1 at the bottom
	vcmp.f32	s0, #0.0		@ above the top?
	vmrs	APSR_nzcv, fpscr		@ flags
	bmi	2f				@ yes: top row, outside
	movs	r0, #1				@ inside, unless the bottom is passed
	vmov.f32	s4, #1.0		@ bottom end
	vcmp.f32	s0, s4			@ below the bottom?
	vmrs	APSR_nzcv, fpscr		@ flags
	itt	gt				@ yes
	movgt	r0, #0				@ outside
	vmovgt.f32	s0, s4			@ clamp
	subs	r2, r1, #1			@ H - 1
	vmov	s4, r2				@ as integer
	vcvt.f32.u32	s4, s4			@ as float
	vmul.f32	s0, s0, s4		@ row
	vcvtr.u32.f32	s0, s0			@ rounded
	mov	r1, r0				@ inside flag
	vmov	r0, s0				@ row
	bx	lr				@ done
2:	movs	r0, #0				@ top row
	movs	r1, #0				@ outside
	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ view_key - r0 = state, r1 = key, r2 = N. Keys: 13 zoom out, 14 zoom in (around the middle), 11 / 12
@ move by 1/8 of the visible part (11 to larger items or higher values), 5 other axis, 7 reset.
@ Output: r0 = 0 not a view key, 1 the view changed or the key was taken, 2 key 7 on a view already at
@ its reset state (the tool decides what that means). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	view_key
	.thumb_func
	.type	view_key, %function
view_key:
	push	{r4, r5, r6, r7, r8, lr}	@ work registers
	mov	r4, r0				@ r4 = state
	mov	r5, r1				@ r5 = key
	mov	r6, r2				@ r6 = N
	cmp	r5, #5				@ axis?
	bne	1f				@ no
	ldrb	r0, [r4, #VW_AXIS]		@ axis
	eor	r0, r0, #1			@ the other
	strb	r0, [r4, #VW_AXIS]		@ store
	b	8f				@ taken
1:	cmp	r5, #7				@ reset?
	bne	2f				@ no
	ldr	r0, [r4, #0]			@ zooms and axis
	bic	r0, r0, #0x00FF0000		@ the axis does not count
	ldr	r1, [r4, #VW_XP]		@ position
	orrs	r0, r0, r1			@ zero when unzoomed and unmoved
	ldr	r1, [r4, #VW_YC]		@ centre
	orrs	r0, r0, r1			@ zero when centred
	beq	7f				@ already reset
	mov	r0, r4				@ state
	bl	view_reset			@ reset
	b	8f				@ taken
2:	cmp	r5, #11				@ view keys 11..14
	blo	9f				@ not ours
	cmp	r5, #14				@ up to 14
	bhi	9f				@ not ours
	ldrb	r0, [r4, #VW_AXIS]		@ which axis
	cmp	r0, #0				@ horizontal
	bne	5f				@ vertical
	mov	r0, r4				@ state
	mov	r1, r6				@ N
	bl	view_visible			@ visible now
	mov	r7, r0				@ r7 = visible
	cmp	r5, #13				@ zoom out?
	beq	3f				@ yes
	cmp	r5, #14				@ zoom in?
	beq	4f				@ yes
	lsrs	r0, r7, #3			@ visible / 8
	it	eq				@ at least one item
	moveq	r0, #1				@ one
	lsls	r0, r0, #8			@ in 1/256
	ldr	r1, [r4, #VW_XP]		@ position
	cmp	r5, #11				@ towards larger items?
	ite	eq				@ yes
	addeq	r1, r1, r0			@ right
	subne	r1, r1, r0			@ left
	b	6f				@ clamp and store
3:	ldrb	r0, [r4, #VW_XZ]		@ zoom
	cmp	r0, #0				@ whole record already?
	beq	8f				@ yes
	subs	r0, #1				@ out
	b	31f				@ apply
4:	cmp	r7, #VW_MIN			@ at the fewest items?
	bls	8f				@ yes
	ldrb	r0, [r4, #VW_XZ]		@ zoom
	adds	r0, #1				@ in
31:	strb	r0, [r4, #VW_XZ]		@ store
	mov	r0, r4				@ state
	mov	r1, r6				@ N
	bl	view_visible			@ visible after
	subs	r0, r7, r0			@ difference (may be negative)
	ldr	r1, [r4, #VW_XP]		@ position
	add	r1, r1, r0, lsl #7		@ half the difference in 1/256: the middle stays
6:	cmp	r1, #0				@ before the record?
	it	lt				@ yes
	movlt	r1, #0				@ start
	mov	r8, r1				@ keep
	mov	r0, r4				@ state
	mov	r1, r6				@ N
	bl	view_visible			@ visible
	subs	r0, r6, r0			@ N - visible
	lsls	r0, r0, #8			@ largest position
	cmp	r8, r0				@ past it?
	it	gt				@ yes
	movgt	r8, r0				@ end
	str	r8, [r4, #VW_XP]		@ store
	b	8f				@ taken
5:	ldrb	r0, [r4, #VW_YZ]		@ vertical zoom
	ldr	r1, [r4, #VW_YC]		@ centre
	cmp	r5, #13				@ out?
	bne	51f				@ no
	cmp	r0, #0				@ whole range?
	beq	8f				@ yes
	subs	r0, #1				@ out
	b	53f				@ clamp
51:	cmp	r5, #14				@ in?
	bne	52f				@ no
	cmp	r0, #VW_YZMAX			@ largest?
	beq	8f				@ yes
	adds	r0, #1				@ in
	b	53f				@ clamp
52:	movs	r2, #32				@ 1/8 of the range in 1/256
	lsrs	r2, r0				@ of the visible part
	cmp	r5, #11				@ up?
	ite	eq				@ yes
	addeq	r1, r1, r2			@ higher
	subne	r1, r1, r2			@ lower
53:	strb	r0, [r4, #VW_YZ]		@ store the zoom
	movs	r2, #128			@ half the range in 1/256
	lsr	r3, r2, r0			@ half the visible part
	subs	r2, r2, r3			@ largest distance of the centre
	cmp	r1, r2				@ too high?
	it	gt				@ yes
	movgt	r1, r2				@ top
	rsbs	r2, r2, #0			@ lowest
	cmp	r1, r2				@ too low?
	it	lt				@ yes
	movlt	r1, r2				@ bottom
	str	r1, [r4, #VW_YC]		@ store
	b	8f				@ taken
7:	movs	r0, #2				@ already reset
	pop	{r4, r5, r6, r7, r8, pc}	@ done
8:	movs	r0, #1				@ taken
	pop	{r4, r5, r6, r7, r8, pc}	@ done
9:	movs	r0, #0				@ not a view key
	pop	{r4, r5, r6, r7, r8, pc}	@ done
