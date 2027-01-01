@ toolmath.s - single precision helpers of the tool pages (design r5.2 .. r5.4): sine / cosine, arctangent,
@ decimal logarithm, text building and the one-line text drawing.  No hardware but the display path of the
@ line drawing; no settings, no flash writes.
@ Part of the FNIRSI 2C53T firmware rewrite (hand-written Thumb-2 assembly).

	.syntax unified
	.arch armv7e-m
	.fpu fpv4-sp-d16
	.thumb

	.equ	C_BLACK,	0

	.section .text.toolmath,"ax",%progbits
	.p2align 2

@ ----------------------------------------------------------------------------
@ tm_sincos - s0 = angle in radians (a few turns at most). Output: s0 = sine, s1 = cosine. The angle is
@ reduced to -pi/4 .. pi/4 and the quadrant; polynomials to x^7 / x^8. Changes r0, s0..s7 and the flags.
@ ----------------------------------------------------------------------------
	.global	tm_sincos
	.thumb_func
	.type	tm_sincos, %function
tm_sincos:
	ldr	r0, =0x3F22F983			@ 2 / pi
	vmov	s1, r0				@ factor
	vmul.f32	s1, s0, s1		@ angle in quarter turns
	vcvtr.s32.f32	s1, s1			@ nearest quarter
	vmov	r0, s1				@ r0 = quadrant number
	vcvt.f32.s32	s1, s1			@ as float
	ldr	r1, =0x3FC90FDB			@ pi / 2
	vmov	s2, r1				@ quarter turn
	vmls.f32	s0, s1, s2		@ s0 = reduced angle r
	vmul.f32	s2, s0, s0		@ s2 = r^2
	ldr	r1, =0xB9500D01			@ -1 / 5040
	vmov	s3, r1				@ highest sine term
	ldr	r1, =0x3C088889			@ 1 / 120
	vmov	s4, r1				@ next
	vmla.f32	s4, s3, s2		@ 1/120 - r^2/5040
	ldr	r1, =0xBE2AAAAB			@ -1 / 6
	vmov	s3, r1				@ next
	vmla.f32	s3, s4, s2		@ -1/6 + r^2 (...)
	vmov.f32	s4, #1.0		@ first term
	vmla.f32	s4, s3, s2		@ 1 + r^2 (...)
	vmul.f32	s5, s4, s0		@ s5 = sine of r
	ldr	r1, =0x37D00D01			@ 1 / 40320
	vmov	s3, r1				@ highest cosine term
	ldr	r1, =0xBAB60B61			@ -1 / 720
	vmov	s4, r1				@ next
	vmla.f32	s4, s3, s2		@ -1/720 + r^2/40320
	ldr	r1, =0x3D2AAAAB			@ 1 / 24
	vmov	s3, r1				@ next
	vmla.f32	s3, s4, s2		@ 1/24 + r^2 (...)
	vmov.f32	s4, #-0.5		@ second term
	vmla.f32	s4, s3, s2		@ -1/2 + r^2 (...)
	vmov.f32	s6, #1.0		@ first term
	vmla.f32	s6, s4, s2		@ s6 = cosine of r
	and	r0, r0, #3			@ quadrant 0..3
	cmp	r0, #1				@ first quarter on?
	beq	1f				@ quadrant 1
	cmp	r0, #2				@ half turn?
	beq	2f				@ quadrant 2
	cmp	r0, #3				@ three quarters?
	beq	3f				@ quadrant 3
	vmov.f32	s0, s5			@ sin = sin r
	vmov.f32	s1, s6			@ cos = cos r
	bx	lr				@ done
1:	vmov.f32	s0, s6			@ sin = cos r
	vneg.f32	s1, s5			@ cos = -sin r
	bx	lr				@ done
2:	vneg.f32	s0, s5			@ sin = -sin r
	vneg.f32	s1, s6			@ cos = -cos r
	bx	lr				@ done
3:	vneg.f32	s0, s6			@ sin = -cos r
	vmov.f32	s1, s5			@ cos = sin r
	bx	lr				@ done
	.ltorg

@ ----------------------------------------------------------------------------
@ tm_atan2deg - s0 = y, s1 = x. Output: s0 = the angle in degrees, -180 .. 180 (0 for y = x = 0).
@ Changes r0, r1, s0..s7 and the flags.
@ ----------------------------------------------------------------------------
	.global	tm_atan2deg
	.thumb_func
	.type	tm_atan2deg, %function
tm_atan2deg:
	vmov	r0, s0				@ r0 = y bits (its sign)
	vmov	r1, s1				@ r1 = x bits (its sign)
	vabs.f32	s2, s0			@ |y|
	vabs.f32	s3, s1			@ |x|
	vcmp.f32	s2, s3			@ which is larger?
	vmrs	APSR_nzcv, fpscr		@ flags
	ite	gt				@ steeper than 45 degrees
	vmovgt.f32	s4, s2			@ s4 = larger = |y|
	vmovle.f32	s4, s3			@ s4 = larger = |x|
	ite	gt				@ the same condition
	vmovgt.f32	s5, s3			@ s5 = smaller
	vmovle.f32	s5, s2			@ s5 = smaller
	ite	gt				@ remember it
	movgt	r2, #1				@ swapped
	movle	r2, #0				@ not
	vcmp.f32	s4, #0.0		@ both zero?
	vmrs	APSR_nzcv, fpscr		@ flags
	bne	1f				@ no
	vmov	s0, r2				@ r2 = 0 here: angle 0
	bx	lr				@ done
1:	vdiv.f32	s5, s5, s4		@ z = smaller / larger, 0 .. 1
	movs	r3, #0				@ no offset
	ldr	r12, =0x3ED413CD		@ tan (pi / 8)
	vmov	s4, r12				@ limit
	vcmp.f32	s5, s4			@ above it?
	vmrs	APSR_nzcv, fpscr		@ flags
	ble	2f				@ no
	vmov.f32	s4, #1.0		@ one
	vsub.f32	s6, s5, s4		@ z - 1
	vadd.f32	s7, s5, s4		@ z + 1
	vdiv.f32	s5, s6, s7		@ (z - 1) / (z + 1)
	movs	r3, #1				@ add pi / 4
2:	vmul.f32	s2, s5, s5		@ s2 = z^2
	ldr	r12, =0x3DE38E39		@ 1 / 9
	vmov	s3, r12				@ highest term
	ldr	r12, =0xBE124925		@ -1 / 7
	vmov	s4, r12				@ next
	vmla.f32	s4, s3, s2		@ -1/7 + z^2/9
	ldr	r12, =0x3E4CCCCD		@ 1 / 5
	vmov	s3, r12				@ next
	vmla.f32	s3, s4, s2		@ 1/5 + z^2 (...)
	ldr	r12, =0xBEAAAAAB		@ -1 / 3
	vmov	s4, r12				@ next
	vmla.f32	s4, s3, s2		@ -1/3 + z^2 (...)
	vmov.f32	s3, #1.0		@ first term
	vmla.f32	s3, s4, s2		@ 1 + z^2 (...)
	vmul.f32	s0, s3, s5		@ arctangent of z
	cmp	r3, #0				@ offset?
	beq	3f				@ no
	ldr	r12, =0x3F490FDB		@ pi / 4
	vmov	s3, r12				@ offset
	vadd.f32	s0, s0, s3		@ added
3:	cmp	r2, #0				@ swapped?
	beq	4f				@ no
	ldr	r12, =0x3FC90FDB		@ pi / 2
	vmov	s3, r12				@ quarter turn
	vsub.f32	s0, s3, s0		@ the complement
4:	cmp	r1, #0				@ x negative (sign bit)?
	bge	5f				@ no
	ldr	r12, =0x40490FDB		@ pi
	vmov	s3, r12				@ half turn
	vsub.f32	s0, s3, s0		@ mirrored
5:	cmp	r0, #0				@ y negative (sign bit)?
	bge	6f				@ no
	vneg.f32	s0, s0			@ below the axis
6:	ldr	r12, =0x42652EE1		@ 180 / pi
	vmov	s3, r12				@ factor
	vmul.f32	s0, s0, s3		@ degrees
	bx	lr				@ done
	.ltorg

@ ----------------------------------------------------------------------------
@ tm_log10 - s0 = value. Output: s0 = its decimal logarithm, -10 for a value of zero or below. Exponent
@ plus an odd series of (m - 1) / (m + 1) for the mantissa. Changes r0, r1, s0..s5 and the flags.
@ ----------------------------------------------------------------------------
	.global	tm_log10
	.thumb_func
	.type	tm_log10, %function
tm_log10:
	vcmp.f32	s0, #0.0		@ positive?
	vmrs	APSR_nzcv, fpscr		@ flags
	bgt	1f				@ yes
	vmov.f32	s0, #-10.0		@ the floor
	bx	lr				@ done
1:	vmov	r0, s0				@ the bits
	lsrs	r1, r0, #23			@ exponent field
	subs	r1, #127			@ r1 = exponent
	bfc	r0, #23, #9			@ mantissa bits
	orr	r0, r0, #0x3F800000		@ m in 1 .. 2
	ldr	r2, =0x3FB504F3			@ square root of 2
	cmp	r0, r2				@ above it (same sign, so integer order)?
	itt	hi				@ yes
	subhi	r0, r0, #0x00800000		@ m / 2
	addhi	r1, r1, #1			@ exponent + 1
	vmov	s1, r0				@ m
	vmov.f32	s2, #1.0		@ one
	vsub.f32	s3, s1, s2		@ m - 1
	vadd.f32	s4, s1, s2		@ m + 1
	vdiv.f32	s1, s3, s4		@ s1 = t
	vmul.f32	s2, s1, s1		@ s2 = t^2
	ldr	r0, =0x3E124925			@ 1 / 7
	vmov	s3, r0				@ highest term
	ldr	r0, =0x3E4CCCCD			@ 1 / 5
	vmov	s4, r0				@ next
	vmla.f32	s4, s3, s2		@ 1/5 + t^2/7
	ldr	r0, =0x3EAAAAAB			@ 1 / 3
	vmov	s3, r0				@ next
	vmla.f32	s3, s4, s2		@ 1/3 + t^2 (...)
	vmov.f32	s4, #1.0		@ first term
	vmla.f32	s4, s3, s2		@ 1 + t^2 (...)
	vmul.f32	s1, s1, s4		@ half the natural logarithm of m
	ldr	r0, =0x3F5E5BD9			@ 2 / ln 10
	vmov	s2, r0				@ factor
	vmul.f32	s1, s1, s2		@ log10 of m
	vmov	s3, r1				@ exponent as integer
	vcvt.f32.s32	s3, s3			@ as float
	ldr	r0, =0x3E9A209B			@ log10 of 2
	vmov	s4, r0				@ factor
	vmla.f32	s1, s3, s4		@ plus the exponent part
	vmov.f32	s0, s1			@ result
	bx	lr				@ done
	.ltorg

@ ----------------------------------------------------------------------------
@ tm_cat - r0 = end of a text (its NUL), r1 = text to append. Output: r0 = the new end. Leaf; changes r1, r2.
@ ----------------------------------------------------------------------------
	.global	tm_cat
	.thumb_func
	.type	tm_cat, %function
tm_cat:
1:	ldrb	r2, [r1], #1			@ one character
	strb	r2, [r0]			@ copy, the NUL too
	cmp	r2, #0				@ the end?
	beq	2f				@ yes
	adds	r0, #1				@ next place
	b	1b				@ next character
2:	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ tm_end - r0 = a text. Output: r0 = its NUL. Leaf; changes r1.
@ ----------------------------------------------------------------------------
	.global	tm_end
	.thumb_func
	.type	tm_end, %function
tm_end:
	ldrb	r1, [r0]			@ one character
	cmp	r1, #0				@ the end?
	beq	1f				@ yes
	adds	r0, #1				@ next
	b	tm_end				@ go on
1:	bx	lr				@ done

@ ----------------------------------------------------------------------------
@ tm_catg - r0 = end of a text, s0 = value: appended with six significant digits. Output: r0 = the new
@ end. Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	tm_catg
	.thumb_func
	.type	tm_catg, %function
tm_catg:
	push	{r4, lr}			@ r4 = destination
	mov	r4, r0				@ keep it
	vmov	r0, s0				@ value bits
	bl	float_to_double			@ r0:r1 = the value as double
	mov	r2, r0				@ low word of the argument
	mov	r3, r1				@ high word
	mov	r0, r4				@ destination
	adr	r1, tm_f_g			@ "%.6g"
	bl	format_to_buffer_080073b4	@ print
	mov	r0, r4				@ the text
	bl	tm_end				@ its end
	pop	{r4, pc}			@ done
	.p2align 2
tm_f_g:	.asciz	"%.6g"
	.p2align 2

@ ----------------------------------------------------------------------------
@ tm_catu - r0 = end of a text, r1 = unsigned value: appended in decimal. Output: r0 = the new end. Leaf;
@ changes r1, r2, r3, r12.
@ ----------------------------------------------------------------------------
	.global	tm_catu
	.thumb_func
	.type	tm_catu, %function
tm_catu:
	push	{r4, lr}			@ r4 = digit count
	sub	sp, #16				@ up to ten digits
	movs	r4, #0				@ none yet
	movs	r2, #10				@ base
1:	udiv	r3, r1, r2			@ quotient
	mls	r12, r3, r2, r1			@ remainder
	add	r12, r12, #48			@ as a character
	mov	r1, sp				@ digit buffer
	strb	r12, [r1, r4]			@ last digit first
	adds	r4, #1				@ counted
	mov	r1, r3				@ the rest
	cmp	r1, #0				@ more?
	bne	1b				@ yes
2:	subs	r4, #1				@ next digit, highest first
	bmi	3f				@ all written
	mov	r1, sp				@ digit buffer
	ldrb	r1, [r1, r4]			@ the digit
	strb	r1, [r0], #1			@ append
	b	2b				@ next
3:	movs	r1, #0				@ NUL
	strb	r1, [r0]			@ terminate
	add	sp, #16				@ drop the buffer
	pop	{r4, pc}			@ done

@ ----------------------------------------------------------------------------
@ tm_line - r0 = text line 0..14 (16 px each), r1 = text, r2 = colour, r6 = buffer of 320 x 16 pixels:
@ the whole line cleared, the text at x 4, sent to the display (display task). Keeps r4..r11.
@ ----------------------------------------------------------------------------
	.global	tm_line
	.thumb_func
	.type	tm_line, %function
tm_line:
	push	{r4, r5, r7, lr}		@ work registers
	lsls	r4, r0, #4			@ r4 = y
	mov	r5, r1				@ r5 = text
	mov	r7, r2				@ r7 = colour
	movs	r0, #0				@ x
	mov	r1, r4				@ y
	mov	r2, #320			@ width
	movs	r3, #16				@ height
	bl	trend_region			@ trend.s: cleared region
	movs	r0, #4				@ x
	mov	r1, r4				@ y
	mov	r2, #312			@ width
	mov	r3, r5				@ text
	mov	r12, r7				@ colour
	bl	trend_text			@ trend.s: one line
	bl	trend_flush			@ trend.s: to the screen
	pop	{r4, r5, r7, pc}		@ done
	.ltorg
