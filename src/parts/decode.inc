@ decode.inc - the bus decoder block, result records and setup bytes (design r4.5, r5.6, r5 corrections R4,
@ R12, R17, R18).  Shared by src/decode.s, src/decode_uart.s, src/decode_chip.s and src/tools.s.

	.equ	RAM_BASE,	0x200000F8

@ selector V3 + V3_SERVO
	.equ	D_SERVO,	1
	.equ	D_SPORT,	2
	.equ	D_MBUS,		3
	.equ	D_PB1,		4
	.equ	D_PBD,		5
	.equ	D_UART,		6
	.equ	D_RS485,	7
	.equ	D_MIDI,		8
	.equ	D_DMX,		9
	.equ	D_MBRTU,	10
	.equ	D_MBASC,	11
	.equ	D_OWIRE,	12
	.equ	D_SWD,		13
	.equ	D_I3C,		14

@ the decoder block (DB_SIZE bytes)
	.equ	DB_BITS,	0x000		@ bitmap A: 2048 bits, bit i = sample i
	.equ	DB_BITSB,	0x100		@ bitmap B: the data line of the two-wire buses
	.equ	DB_CHARS,	0x200		@ 128 x {u8 value, u8 flags, u16 sample of the start bit};
						@ SWD: one byte per clocked bit
	.equ	DB_R0,		0x400		@ result area 0
	.equ	RSZ,		156		@ bytes of a result
	.equ	DB_DISP,	DB_R0 + 2 * RSZ	@ the display task's copy
	.equ	DB_SRC,		DB_R0 + 3 * RSZ	@ the sample source (below)
	.equ	DB_CTX,		0x5F0		@ decode parameters (C_*)
	.equ	DB_SIZE,	2048
	.equ	MAXCHARS,	128

	.equ	S_TYPE,		0		@ 0 one ring, 1 interleaved, 2 CH1 - CH2
	.equ	S_P1,		4
	.equ	S_P2,		8
	.equ	S_O1,		12		@ subtracted from P1 (interleaved: even samples)
	.equ	S_O2,		16		@ subtracted from P2 (interleaved: odd samples)
	.equ	S_K1,		20		@ CH1-CH2: 100 uV per count
	.equ	S_K2,		24

	.equ	C_FMT,		0		@ character format (FMT_*)
	.equ	C_MASK,		4		@ candidate rates, bit i = rate i
	.equ	C_RESYNC,	8		@ 1 = a stream without idle may be joined (R12)
	.equ	C_BRKNS,	12		@ break: 0 none, 1 one character of low, else ns of low
	.equ	C_MABNS,	16		@ ns of mark wanted after a break
	.equ	C_SPACING,	20		@ ns per sample
	.equ	C_POL,		24		@ 0 as sampled, 1 inverted, 2 idle is the longest level
	.equ	C_ZERO,		28		@ 1 = threshold 0 V (differential)
	.equ	C_DIFF,		32		@ 1 = CH1 - CH2
	.equ	C_NCH,		36		@ characters decoded
	.equ	C_SIZE,		48

	.equ	FMT_BITS,	0x00F		@ data bits 5..9
	.equ	FMT_PAR,	0x030		@ 0 none, 0x10 even, 0x20 odd
	.equ	FMT_STOP2,	0x040		@ two stop bits
	.equ	FMT_MSB,	0x080		@ MSB first
	.equ	FMT_INV,	0x200		@ inverted line
	.equ	FMT_8N1,	0x008
	.equ	FMT_8E1,	0x018
	.equ	FMT_8N2,	0x048
	.equ	FMT_7E1,	0x017

	.equ	NRATES,		21
	.equ	RATE_19200,	6
	.equ	RATE_31250,	7
	.equ	RATE_57600,	10
	.equ	RATE_250000,	15
	.equ	MASK_AUTO,	0x1FD5FF	@ every rate but the PROFIBUS-only 45.45k, 93.75k, 187.5k
	.equ	MASK_MBUS,	0x00003F	@ 300..9600
	.equ	MASK_PB,	0x1F2A60	@ 9600, 19200, 45.45k, 93.75k, 187.5k, 500k..12M
	.equ	NFRAMES,	30		@ frames of the setup: (bits 8 7 9 6 5) x (N E O) x (1, 2 stop)

@ a result
	.equ	R_EPOCH,	0		@ V4_DC_EPOCH of the decode
	.equ	R_STATUS,	1		@ ST_*
	.equ	R_RATE,		2		@ index into the rate table
	.equ	R_HFLAGS,	3		@ H_*
	.equ	R_KEY,		4		@ word: decode_key
	.equ	R_NREC,		8		@ records stored, 0..9
	.equ	R_NALL,		9		@ records found, up to 255
	.equ	R_TB,		10		@ ST_SLOW: slowest usable time base index
	.equ	R_FMT,		11		@ low byte of the character format
	.equ	R_REC,		12		@ 9 records of 16 bytes
	.equ	MAXREC,		9		@ and rows under the header line

	.equ	ST_OK,		0
	.equ	ST_SIGNAL,	1		@ swing below 12 counts
	.equ	ST_SLOW,	2		@ too few samples per bit
	.equ	ST_DATA,	3		@ nothing decoded
	.equ	ST_CHANNEL,	4		@ the selected channel is off
	.equ	ST_BOTH,	5		@ both channels are needed
	.equ	ST_NORESET,	6		@ 1-Wire: no reset pulse in the capture

	.equ	H_TIE,		1		@ two rates score alike
	.equ	H_HEAD,		2		@ the capture starts inside a transmission
	.equ	H_TAIL,		4		@ a character or transfer is cut by the capture end
	.equ	H_POS,		8		@ stream without idle: the position in it is unknown
	.equ	H_CLK,		16		@ a clock level of one sample: edges may be missed
	.equ	H_NOBREAK,	32		@ DMX512: no break in the capture

@ a record
	.equ	T_KIND,		0		@ K_*
	.equ	T_FLAGS,	1		@ F_*
	.equ	T_LEN,		2		@ a length or count (per kind)
	.equ	T_N,		3		@ bytes stored in T_D
	.equ	T_D,		4		@ 12 bytes

	.equ	F_CHK,		1		@ CRC / LRC / checksum / FCS wrong
	.equ	F_PAR,		2		@ parity error (also a character flag)
	.equ	F_FRM,		4		@ framing error (also a character flag)
	.equ	F_CUT,		8		@ cut by an idle or the capture end
	.equ	F_BAD,		16		@ start, length, end byte or timing wrong
	.equ	F_GAP15,	32		@ Modbus RTU: a pause above 1.5 characters inside a frame
	.equ	CF_BIT8,	0x20		@ character: data bit 8 (9 data bits)
	.equ	CF_BREAK,	0x40		@ character: a break (value 1 = long enough mark after it)
	.equ	CF_GAP,		0x80		@ character: an idle of one character or more precedes it

	.equ	K_SPORT,	1		@ 2..4 M-Bus, 5..10 PROFIBUS (src/decode.s)
	.equ	K_UART,		11		@ D0..7 values, D8 parity, D9 framing, D10 bit 8 masks
	.equ	K_BREAK,	12		@ break; F_BAD: mark after break too short
	.equ	K_MIDI,		13		@ D0 status (0 none), D1.. data, T_N data bytes
	.equ	K_SYSEX,	14		@ T_LEN data bytes, D0.. the first 12
	.equ	K_DMXSC,	15		@ D0 start code
	.equ	K_DMXSL,	16		@ D0..1 first slot (0 unknown), D2.. values
	.equ	K_MB,		17		@ Modbus RTU head: D0 address, D1 function, D2..3 CRC read,
						@ D4..5 CRC computed, T_LEN data bytes
	.equ	K_MBA,		18		@ Modbus ASCII head: as K_MB with the LRC in D2 and D4
	.equ	K_MBDATA,	19		@ Modbus data: T_LEN data bytes, D0.. the first 10
	.equ	K_MBEXC,	20		@ Modbus exception: D0 code
	.equ	K_OWRESET,	21		@ D0 = 1 presence seen
	.equ	K_OWCMD,	22		@ D0 ROM command
	.equ	K_OWROM,	23		@ D0..7 ROM code, F_CHK its CRC
	.equ	K_OWBYTES,	24		@ D0..7 bytes
	.equ	K_OWSEARCH,	25		@ D0..1 time slots after a search command
	.equ	K_SWD,		26		@ D0 request, D1 ACK, D2..5 data, D6 1 = data present
	.equ	K_SWDLR,	27		@ D0..1 ones of the line reset
	.equ	K_I3C,		28		@ D0 address byte, D1 I3_*, D2..9 data, D10 parity mask,
						@ T_LEN data bytes of the segment
	.equ	K_DAA,		29		@ D0..7 PID, BCR, DCR; D8 assigned address, D9 I3_*
	.equ	K_HDR,		30		@ HDR mode entered: nothing after it is decoded

	.equ	I3_SR,		1		@ began with a repeated START
	.equ	I3_STOP,	2		@ ended by a STOP
	.equ	I3_NACK,	4		@ not acknowledged
	.equ	I3_PARITY,	8		@ K_DAA: assigned address parity wrong

@ setup bytes in the tools block (T_DEC, src/parts/tools.inc): stored value 0 = the default, else
@ value = (stored + default) modulo the count (decode_opt, src/decode.s)
	.equ	O_RATE,		0		@ UART / RS-485: 0 auto, n = rate n - 1
	.equ	O_FRAME,	1		@ UART / RS-485: frame 0..29
	.equ	O_LINE,		2		@ bit 0 MSB first, bit 1 inverted, bit 2 show as text
	.equ	O_INPUT,	3		@ RS-485: 0 CH1 - CH2, 1 the selected channel
	.equ	O_MRATE,	4		@ Modbus rate, as O_RATE (default 19200)
	.equ	O_MFRAME,	5		@ Modbus RTU frame (default 8E1)
	.equ	O_AFRAME,	6		@ Modbus ASCII frame (default 7E1)
	.equ	O_SWD,		7		@ bits 0..1 turnaround - 1, bit 2 overrun data phase
	.equ	O_COUNT,	8
	.equ	BUF_LEN,	48		@ one text line with its NUL

@ bit \idx of the bitmap at \base into \dst (\tmp is changed; \dst may be \idx)
.macro	BITAT base, dst, idx, tmp
	lsr.w	\tmp, \idx, #5			@ word of the bit
	ldr.w	\tmp, [\base, \tmp, lsl #2]	@ read it
	and.w	\dst, \idx, #31			@ bit inside the word
	lsr.w	\dst, \tmp, \dst		@ move it down
	and.w	\dst, \dst, #1			@ alone
.endm
.macro	BIT dst, idx, tmp
	BITAT	r4, \dst, \idx, \tmp		@ bitmap A of the block at r4
.endm
