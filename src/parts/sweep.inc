@ sweep.inc - the block of the Bode plot and the capacitor ESR (design r5.2 / r5.3 with R3, R13, R22).  Shared
@ by src/sweep.s, src/bode.s and src/esr.s.  The block is taken and freed by the display task and published at
@ T_MPTR of the tools block.  The osc task writes the sums only while MB_ARMED.

	.equ	MB_TAG,		0x00		@ word: (kind << 8) | session
	.equ	MB_STATE,	0x04		@ SW_*
	.equ	MB_CMD,		0x05		@ CMD_* from the key task, 0 none
	.equ	MB_RUN,		0x06		@ what the running sweep is: CMD_MEAS, CMD_THRU or CMD_SHORT
	.equ	MB_REQ,		0x07		@ scope change: 0 none, 1 asked, 2 done, 3 failed
	.equ	MB_ARMED,	0x08		@ 1 = the osc task accumulates
	.equ	MB_SKIP,	0x09		@ captures still to drop
	.equ	MB_WANT,	0x0A		@ captures to take
	.equ	MB_COUNT,	0x0B		@ captures taken
	.equ	MB_NGOOD,	0x0C		@ of these the ones in the sums
	.equ	MB_SHOW,	0x0D		@ Bode: 0 gain, 1 phase, 2 table
	.equ	MB_SETUP,	0x0E		@ Bode: 1 = the keys change the sweep setup
	.equ	MB_FIELD,	0x0F		@ Bode: setup field 0..3
	.equ	MB_MSG,		0x10		@ MSG_*
	.equ	MB_POINT,	0x11		@ point in work
	.equ	MB_NPTS,	0x12		@ points of the running sweep
	.equ	MB_NDONE,	0x13		@ points of the shown result
	.equ	MB_NTHRU,	0x14		@ points of the through reference, 0 none
	.equ	MB_TRIES,	0x15		@ range changes of this point
	.equ	MB_MARK,	0x16		@ Bode: marker point
	.equ	MB_DIRTY,	0x17		@ 1 = draw again
	.equ	MB_F,		0x18		@ f32: realised frequency of the point
	.equ	MB_DEAD,	0x1C		@ word: tick the present wait ends at
	.equ	MB_WTB,		0x20		@ wanted time base index
	.equ	MB_WVD1,	0x21		@ wanted V/div step of channel 1
	.equ	MB_WVD2,	0x22		@ of channel 2
	.equ	MB_WDC,		0x23		@ wanted coupling: 0 AC, 1 DC
	.equ	MB_DRAWN,	0x24		@ word: tick of the last drawing
	.equ	MB_HRE,		0x28		@ f32 sum: real part of CH2 / CH1
	.equ	MB_HIM,		0x2C		@ f32 sum: imaginary part
	.equ	MB_A1,		0x30		@ f32 sum: CH1 amplitude in volts (peak)
	.equ	MB_A2C,		0x34		@ f32 sum: CH2 amplitude in counts
	.equ	MB_FLAGS,	0x38		@ word: PF_* of the captures
	.equ	MB_PP1,		0x3C		@ halfword: largest peak to peak of channel 1
	.equ	MB_PP2,		0x3E		@ of channel 2
	.equ	MB_MEAN2,	0x40		@ f32: CH2 mean in counts of the last capture
	.equ	MB_PMEAN,	0x44		@ f32: of the one before (charge wait)
	.equ	MB_PSC,		0x48		@ halfword: generator timer prescaler
	.equ	MB_ARR,		0x4A		@ halfword: generator timer period
	.equ	MB_T0,		0x4C		@ word: tick the charge wait began
	.equ	MB_AGREE,	0x50		@ ESR: means taken of this frequency
	.equ	MB_SHORT,	0x51		@ ESR: 1 = the short values are valid
	.equ	MB_SETTLE,	0x52		@ ESR: 1 = waiting for the capacitor to charge
	.equ	MB_TABLE,	0x53		@ 1 = the generator table is written
	.equ	MB_PREV,	0x54		@ 2 x f32: the mean before (real, imaginary)
	.equ	MB_ESR,		0x60		@ ESR: 3 results of ER_SIZE bytes
	.equ	MB_ZS,		0xC0		@ ESR: 3 x {f32 real, f32 imaginary}: the short impedance
	.equ	MB_ZF,		0xD8		@ ESR: 3 bytes, the PF_* doubts of the short readings
	.equ	MB_LINE,	0xE0		@ 96 bytes: one text line / CSV line / file path
	.equ	MB_SWEEP,	0x140		@ 81 points of P_SIZE: H of the sweep
	.equ	MB_THRU,	MB_SWEEP + 81 * 20	@ 81 points: the through reference
	.equ	MB_SIZE,	0xE00		@ bytes of the block

	.equ	P_F,		0		@ f32: frequency in Hz
	.equ	P_RE,		4		@ f32: H real
	.equ	P_IM,		8		@ f32: H imaginary
	.equ	P_FLAGS,	12		@ word: PF_*
	.equ	P_AMP,		16		@ f32: CH1 amplitude in volts
	.equ	P_SIZE,		20
	.equ	NPOINTS,	81

	.equ	ER_ESR,		0		@ f32: ESR in ohm
	.equ	ER_C,		4		@ f32: capacitance in F
	.equ	ER_Z,		8		@ f32: |Z| in ohm
	.equ	ER_PHASE,	12		@ f32: phase in degrees
	.equ	ER_FLAGS,	16		@ word: PF_*
	.equ	ER_LIM,		20		@ f32: upper limit in ohm when PF_LIMIT
	.equ	ER_VALID,	24		@ word: 1 = a result is there
	.equ	ER_SIZE,	28

	.equ	PF_CLIP,	1		@ a channel at code 0 or 255
	.equ	PF_WEAK,	2		@ a swing under 48 codes
	.equ	PF_FREQ,	4		@ CH1 period differs from the set one by more than a sample
	.equ	PF_NOCYC,	8		@ fewer than five rising CH1 crossings found
	.equ	PF_UNSTABLE,	16		@ two means never agreed
	.equ	PF_LOAD,	32		@ generator overloaded
	.equ	PF_NOTCAP,	64		@ the reactance is not negative
	.equ	PF_LIMIT,	128		@ CH2 under two counts
	.equ	PF_OPEN,	256		@ ESR: under two counts across the resistor: open circuit

	.equ	SW_IDLE,	0		@ states
	.equ	SW_CFG,		1		@ set the scope
	.equ	SW_KEYWAIT,	2		@ waiting for the key task
	.equ	SW_SETTLE,	3		@ waiting for the signal
	.equ	SW_CAP,		4		@ the osc task accumulates

	.equ	CMD_MEAS,	1
	.equ	CMD_THRU,	2
	.equ	CMD_SHORT,	3
	.equ	CMD_STOP,	4
	.equ	CMD_SAVE,	5

	.equ	MSG_NONE,	0
	.equ	MSG_NOTHRU,	1		@ "do through first"
	.equ	MSG_BUSY,	2		@ "scope busy"
	.equ	MSG_DRIVE,	3		@ "drive in use"
	.equ	MSG_FILE,	4		@ "file error"
	.equ	MSG_SAVED,	5		@ "saved"
	.equ	MSG_CHARGE,	6		@ "capacitor charging"
	.equ	MSG_STILL,	7		@ "capacitor still charging"
	.equ	MSG_LOCKED,	8		@ "needs drive check"
	.equ	MSG_RUNNING,	9		@ "measuring"
	.equ	MSG_OPEN,	10		@ "open: no short"

	.equ	GEN_TMR,	0x40001400	@ the generator timer
	.equ	GEN_TABLE,	0x20000F5A	@ 100 halfwords, circular DMA into DAC channel 2
	.equ	STRIP_BYTES,	26880		@ 320 x 42 x 2
	.equ	LINE_BYTES,	10240		@ 320 x 16 x 2
