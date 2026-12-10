package emulator

CPU_CLOCK_HZ :: 4_194_304
AUDIO_SAMPLE_RATE :: 48_000
AUDIO_RING_FRAMES :: 8192 // power of two
AUDIO_MAX_QUEUE :: 4096 // drop samples above this so latency stays low
APU_HIGHPASS :: 0.996 // 0.999958 ^ (CPU_CLOCK_HZ / AUDIO_SAMPLE_RATE)
APU_GAIN :: 0.7
APU_CYCLES_PER_SAMPLE :: f64(CPU_CLOCK_HZ) / f64(AUDIO_SAMPLE_RATE)

@(rodata)
DUTY_TABLE := [4][8]u8 {
	{0, 0, 0, 0, 0, 0, 0, 1}, // 12.5%
	{1, 0, 0, 0, 0, 0, 0, 1}, // 25%
	{1, 0, 0, 0, 0, 1, 1, 1}, // 50%
	{0, 1, 1, 1, 1, 1, 1, 0}, // 75%
}

@(rodata)
NOISE_DIVISORS := [8]i32{8, 16, 32, 48, 64, 80, 96, 112}

// odinfmt: disable
// OR-masks applied when reading FF10-FF2F
@(rodata)
APU_READ_MASK := [0x20]u8 {
	0x80, 0x3F, 0x00, 0xFF, 0xBF, 0xFF, 0x3F, 0x00,
	0xFF, 0xBF, 0x7F, 0xFF, 0x9F, 0xFF, 0xBF, 0xFF,
	0xFF, 0x00, 0x00, 0xBF, 0x00, 0x00, 0x70, 0xFF,
	0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
}
// odinfmt: enable

Envelope :: struct {
	initial: u8,
	up:      bool,
	period:  u8,
	timer:   u8,
	volume:  u8,
}

SquareChannel :: struct {
	enabled:           bool,
	dac_on:            bool,
	length_enabled:    bool,
	length:            u16,
	duty:              u8,
	duty_pos:          u8,
	freq:              u16,
	timer:             i32,
	env:               Envelope,
	// sweep (channel 1 only)
	sweep_period:      u8,
	sweep_negate:      bool,
	sweep_shift:       u8,
	sweep_timer:       u8,
	sweep_enabled:     bool,
	sweep_shadow:      u16,
	sweep_negate_used: bool,
}

WaveChannel :: struct {
	enabled:        bool,
	dac_on:         bool,
	length_enabled: bool,
	length:         u16,
	freq:           u16,
	timer:          i32,
	pos:            u8,
	out_level:      u8,
	sample:         u8,
}

NoiseChannel :: struct {
	enabled:        bool,
	dac_on:         bool,
	length_enabled: bool,
	length:         u16,
	env:            Envelope,
	clock_shift:    u8,
	width7:         bool,
	divisor_code:   u8,
	timer:          i32,
	lfsr:           u16,
}

Apu :: struct {
	ch1:               SquareChannel,
	ch2:               SquareChannel,
	ch3:               WaveChannel,
	ch4:               NoiseChannel,
	wave_ram:          [16]u8,
	regs:              [0x20]u8, // last written values of FF10-FF2F
	power:             bool,
	fs_step:           u8, // next frame sequencer step (0..7)
	nr50:              u8,
	nr51:              u8,
	cycle_acc:         u64, // T-cycles not yet stepped (always < 4)
	sample_timer:      f64,
	cycles_per_sample: f64,
	sum_l:             f32,
	sum_r:             f32,
	sum_n:             u32,
	hp_l:              f32,
	hp_r:              f32,
	// output queue, drained by the frontend from the main thread
	audio_ring:        [AUDIO_RING_FRAMES]u32, // packed stereo i16 frames
	audio_read:        u64,
	audio_write:       u64,
}

// output queue

_audio_ring_count :: proc(apu: ^Apu) -> int {
	return int(apu.audio_write - apu.audio_read)
}

_audio_ring_push :: proc(apu: ^Apu, l, r: i16) {
	if apu.audio_write - apu.audio_read >= AUDIO_MAX_QUEUE do return
	apu.audio_ring[apu.audio_write & (AUDIO_RING_FRAMES - 1)] = u32(u16(l)) | (u32(u16(r)) << 16)
	apu.audio_write += 1
}

// Fills `out` with interleaved stereo i16 samples (len(out) / 2 frames); pads with silence.
_audio_ring_pop_into :: proc(apu: ^Apu, out: []i16) {
	frames := len(out) / 2
	n := min(_audio_ring_count(apu), frames)
	for i in 0 ..< n {
		v := apu.audio_ring[(apu.audio_read + u64(i)) & (AUDIO_RING_FRAMES - 1)]
		out[i * 2] = i16(u16(v & 0xFFFF))
		out[i * 2 + 1] = i16(u16(v >> 16))
	}
	for i in n * 2 ..< len(out) do out[i] = 0
	apu.audio_read += u64(n)
}

// setup

_apu_init :: proc(apu: ^Apu) {
	apu.cycles_per_sample = APU_CYCLES_PER_SAMPLE
	apu.ch4.lfsr = 0x7FFF
}

// Register state the boot ROM leaves behind (used when starting without it).
_apu_post_boot :: proc(em: ^Emulator) {
	_apu_write(em, 0xFF26, 0x80)
	_apu_write(em, 0xFF11, 0x80)
	_apu_write(em, 0xFF12, 0xF3)
	_apu_write(em, 0xFF24, 0x77)
	_apu_write(em, 0xFF25, 0xF3)
}

// register access

_apu_read :: proc(em: ^Emulator, addr: u16) -> u8 {
	if addr >= 0xFF30 do return em.wave_ram[addr - 0xFF30]
	if addr == 0xFF26 {
		return(
			0x70 |
			_bool_to_u8(em.power) << 7 |
			_bool_to_u8(em.ch4.enabled) << 3 |
			_bool_to_u8(em.ch3.enabled) << 2 |
			_bool_to_u8(em.ch2.enabled) << 1 |
			_bool_to_u8(em.ch1.enabled) \
		)
	}
	i := addr - 0xFF10
	return em.regs[i] | APU_READ_MASK[i]
}

_apu_write :: proc(em: ^Emulator, addr: u16, val: u8) {
	apu := &em.apu

	if addr >= 0xFF30 {
		em.wave_ram[addr - 0xFF30] = val
		return
	}

	if addr == 0xFF26 {
		on := (val & 0x80) != 0
		if !on && em.power do _apu_power_off(em)
		if on && !em.power {
			em.fs_step = 0
			em.ch1.duty_pos = 0
			em.ch2.duty_pos = 0
			em.ch3.sample = 0
		}
		em.power = on
		return
	}

	if !em.power {
		// On DMG the length counters stay writable while the APU is off.
		if !em.cgb {
			switch addr {
			case 0xFF11: em.ch1.length = 64 - u16(val & 0x3F)
			case 0xFF16: em.ch2.length = 64 - u16(val & 0x3F)
			case 0xFF1B: em.ch3.length = 256 - u16(val)
			case 0xFF20: em.ch4.length = 64 - u16(val & 0x3F)
			}
		}
		return
	}

	if addr > 0xFF26 do return // FF27-FF2F unused
	em.regs[addr - 0xFF10] = val

	switch addr {
	// --- channel 1
	case 0xFF10:
		ch := &em.ch1
		ch.sweep_period = (val >> 4) & 0x07
		ch.sweep_negate = (val & 0x08) != 0
		ch.sweep_shift = val & 0x07
		// leaving negate mode after a negate calculation disables the channel
		if !ch.sweep_negate && ch.sweep_negate_used do ch.enabled = false
	case 0xFF11: _square_write_nrx1(&em.ch1, val)
	case 0xFF12: _square_write_nrx2(&em.ch1, val)
	case 0xFF13: em.ch1.freq = (em.ch1.freq & 0x700) | u16(val)
	case 0xFF14: _square_write_nrx4(&em.apu, &em.ch1, val, true)

	// --- channel 2
	case 0xFF16: _square_write_nrx1(&em.ch2, val)
	case 0xFF17: _square_write_nrx2(&em.ch2, val)
	case 0xFF18: em.ch2.freq = (em.ch2.freq & 0x700) | u16(val)
	case 0xFF19: _square_write_nrx4(&em.apu, &em.ch2, val, false)

	// --- channel 3
	case 0xFF1A:
		em.ch3.dac_on = (val & 0x80) != 0
		if !em.ch3.dac_on do em.ch3.enabled = false
	case 0xFF1B: em.ch3.length = 256 - u16(val)
	case 0xFF1C: em.ch3.out_level = (val >> 5) & 0x03
	case 0xFF1D: em.ch3.freq = (em.ch3.freq & 0x700) | u16(val)
	case 0xFF1E:
		ch := &em.ch3
		ch.freq = (ch.freq & 0xFF) | (u16(val & 0x07) << 8)
		trigger := (val & 0x80) != 0
		_length_enable_write(
			apu,
			&ch.length_enabled,
			&ch.length,
			&ch.enabled,
			(val & 0x40) != 0,
			trigger,
			256,
		)
		if trigger {
			ch.enabled = ch.dac_on
			ch.pos = 0
			ch.timer = i32(2048 - ch.freq) * 2 + 6
		}

	// --- channel 4
	case 0xFF20: em.ch4.length = 64 - u16(val & 0x3F)
	case 0xFF21:
		_envelope_write(&em.ch4.env, val)
		em.ch4.dac_on = (val & 0xF8) != 0
		if !em.ch4.dac_on do em.ch4.enabled = false
	case 0xFF22:
		em.ch4.clock_shift = val >> 4
		em.ch4.width7 = (val & 0x08) != 0
		em.ch4.divisor_code = val & 0x07
	case 0xFF23:
		ch := &em.ch4
		trigger := (val & 0x80) != 0
		_length_enable_write(
			&em.apu,
			&ch.length_enabled,
			&ch.length,
			&ch.enabled,
			(val & 0x40) != 0,
			trigger,
			64,
		)
		if trigger {
			ch.enabled = ch.dac_on
			ch.lfsr = 0x7FFF
			ch.timer = _noise_period(ch)
			_envelope_trigger(&ch.env)
		}

	// --- control
	case 0xFF24: em.nr50 = val
	case 0xFF25: em.nr51 = val
	}
}

_apu_power_off :: proc(em: ^Emulator) {
	l1, l2, l3, l4 := em.ch1.length, em.ch2.length, em.ch3.length, em.ch4.length
	em.ch1 = {}
	em.ch2 = {}
	em.ch3 = {}
	em.ch4 = {}
	em.ch4.lfsr = 0x7FFF
	em.nr50 = 0
	em.nr51 = 0
	for i in 0 ..< 0x17 do em.regs[i] = 0
	if !em.cgb { 	// DMG keeps length counters through power off
		em.ch1.length, em.ch2.length, em.ch3.length, em.ch4.length = l1, l2, l3, l4
	}
}

_square_write_nrx1 :: proc(ch: ^SquareChannel, val: u8) {
	ch.duty = val >> 6
	ch.length = 64 - u16(val & 0x3F)
}

_square_write_nrx2 :: proc(ch: ^SquareChannel, val: u8) {
	_envelope_write(&ch.env, val)
	ch.dac_on = (val & 0xF8) != 0
	if !ch.dac_on do ch.enabled = false
}

_square_write_nrx4 :: proc(apu: ^Apu, ch: ^SquareChannel, val: u8, has_sweep: bool) {
	ch.freq = (ch.freq & 0xFF) | (u16(val & 0x07) << 8)
	trigger := (val & 0x80) != 0
	_length_enable_write(
		apu,
		&ch.length_enabled,
		&ch.length,
		&ch.enabled,
		(val & 0x40) != 0,
		trigger,
		64,
	)
	if !trigger do return

	ch.enabled = ch.dac_on
	ch.timer = i32(2048 - ch.freq) * 4
	_envelope_trigger(&ch.env)

	if has_sweep {
		ch.sweep_shadow = ch.freq
		ch.sweep_timer = ch.sweep_period == 0 ? 8 : ch.sweep_period
		ch.sweep_enabled = ch.sweep_period != 0 || ch.sweep_shift != 0
		ch.sweep_negate_used = false
		if ch.sweep_shift != 0 do _sweep_calc(ch)
	}
}

_envelope_write :: proc(env: ^Envelope, val: u8) {
	env.initial = val >> 4
	env.up = (val & 0x08) != 0
	env.period = val & 0x07
}

_envelope_trigger :: proc(env: ^Envelope) {
	env.volume = env.initial
	env.timer = env.period == 0 ? 8 : env.period
}

// Writing NRx4: handles the length-enable bit, including the extra length clock that happens
// when length is enabled during a frame-sequencer step that does not clock length.
_length_enable_write :: proc(
	apu: ^Apu,
	length_enabled: ^bool,
	length: ^u16,
	enabled: ^bool,
	new_enabled: bool,
	trigger: bool,
	max_length: u16,
) {
	no_length_clock_next := (apu.fs_step & 1) == 1
	if !length_enabled^ && new_enabled && no_length_clock_next && length^ > 0 {
		length^ -= 1
		if length^ == 0 && !trigger do enabled^ = false
	}
	length_enabled^ = new_enabled
	if trigger && length^ == 0 {
		length^ = max_length
		if new_enabled && no_length_clock_next do length^ -= 1
	}
}

_sweep_calc :: proc(ch: ^SquareChannel) -> u16 {
	delta := ch.sweep_shadow >> ch.sweep_shift
	nf: u16
	if ch.sweep_negate {
		nf = ch.sweep_shadow - delta
		ch.sweep_negate_used = true
	} else {
		nf = ch.sweep_shadow + delta
	}
	if nf > 2047 do ch.enabled = false
	return nf
}

_noise_period :: proc(ch: ^NoiseChannel) -> i32 {
	return NOISE_DIVISORS[ch.divisor_code] << ch.clock_shift
}

// frame sequencer (512 Hz)

// Clocked by the falling edge of DIV bit 4 (bit 5 in CGB double speed).
_apu_frame_sequencer :: proc(apu: ^Apu) {
	if !apu.power do return
	step := apu.fs_step

	if (step & 1) == 0 {
		_length_clock(&apu.ch1.length_enabled, &apu.ch1.length, &apu.ch1.enabled)
		_length_clock(&apu.ch2.length_enabled, &apu.ch2.length, &apu.ch2.enabled)
		_length_clock(&apu.ch3.length_enabled, &apu.ch3.length, &apu.ch3.enabled)
		_length_clock(&apu.ch4.length_enabled, &apu.ch4.length, &apu.ch4.enabled)
	}

	if step == 2 || step == 6 do _sweep_clock(&apu.ch1)

	if step == 7 {
		_envelope_clock(&apu.ch1.env)
		_envelope_clock(&apu.ch2.env)
		_envelope_clock(&apu.ch4.env)
	}

	apu.fs_step = (step + 1) & 7
}

// Called after the timer advanced by `cpu_cycles` from `old_div`, counts DIV falling edges.
_apu_div_tick :: proc(em: ^Emulator, old_div: u16, cpu_cycles: u64) {
	bit: u32 = em.double_speed ? 13 : 12
	o := u32(old_div)
	n := o + u32(cpu_cycles)
	edges := (n >> (bit + 1)) - (o >> (bit + 1))
	for _ in 0 ..< edges do _apu_frame_sequencer(&em.apu)
}

_length_clock :: proc(length_enabled: ^bool, length: ^u16, enabled: ^bool) {
	if length_enabled^ && length^ > 0 {
		length^ -= 1
		if length^ == 0 do enabled^ = false
	}
}

_envelope_clock :: proc(env: ^Envelope) {
	if env.period == 0 do return
	if env.timer > 0 do env.timer -= 1
	if env.timer == 0 {
		env.timer = env.period
		if env.up {
			if env.volume < 15 do env.volume += 1
		} else {
			if env.volume > 0 do env.volume -= 1
		}
	}
}

_sweep_clock :: proc(ch: ^SquareChannel) {
	if ch.sweep_timer > 0 do ch.sweep_timer -= 1
	if ch.sweep_timer != 0 do return

	ch.sweep_timer = ch.sweep_period == 0 ? 8 : ch.sweep_period
	if !ch.sweep_enabled || ch.sweep_period == 0 do return

	nf := _sweep_calc(ch)
	if nf <= 2047 && ch.sweep_shift != 0 {
		ch.sweep_shadow = nf
		ch.freq = nf
		_sweep_calc(ch) // second overflow check with the new value
	}
}

// sample generation

// `cycles` are real-time T-cycles (already halved in CGB double speed).
_apu_step :: proc(em: ^Emulator, cycles: u64) {
	apu := &em.apu
	apu.cycle_acc += cycles

	for apu.cycle_acc >= 4 {
		apu.cycle_acc -= 4

		l, r: f32
		if apu.power {
			// square 1 + 2
			apu.ch1.timer -= 4
			for apu.ch1.timer <= 0 {
				apu.ch1.timer += i32(2048 - apu.ch1.freq) * 4
				apu.ch1.duty_pos = (apu.ch1.duty_pos + 1) & 7
			}
			apu.ch2.timer -= 4
			for apu.ch2.timer <= 0 {
				apu.ch2.timer += i32(2048 - apu.ch2.freq) * 4
				apu.ch2.duty_pos = (apu.ch2.duty_pos + 1) & 7
			}

			// wave
			ch3 := &apu.ch3
			ch3.timer -= 4
			for ch3.timer <= 0 {
				ch3.timer += i32(2048 - ch3.freq) * 2
				ch3.pos = (ch3.pos + 1) & 31
				b := apu.wave_ram[ch3.pos >> 1]
				ch3.sample = (ch3.pos & 1) == 0 ? (b >> 4) : (b & 0x0F)
			}

			// noise
			ch4 := &apu.ch4
			ch4.timer -= 4
			for ch4.timer <= 0 {
				ch4.timer += _noise_period(ch4)
				if ch4.clock_shift < 14 {
					x := (ch4.lfsr & 1) ~ ((ch4.lfsr >> 1) & 1)
					ch4.lfsr = (ch4.lfsr >> 1) | (x << 14)
					if ch4.width7 do ch4.lfsr = (ch4.lfsr & ~u16(0x40)) | (x << 6)
				}
			}

			// digital outputs 0..15
			d1, d2, d3, d4: f32
			if apu.ch1.enabled && apu.ch1.dac_on {
				d1 = f32(DUTY_TABLE[apu.ch1.duty][apu.ch1.duty_pos] * apu.ch1.env.volume)
			}
			if apu.ch2.enabled && apu.ch2.dac_on {
				d2 = f32(DUTY_TABLE[apu.ch2.duty][apu.ch2.duty_pos] * apu.ch2.env.volume)
			}
			if ch3.enabled && ch3.dac_on && ch3.out_level != 0 {
				d3 = f32(ch3.sample >> (ch3.out_level - 1))
			}
			if ch4.enabled && ch4.dac_on && (ch4.lfsr & 1) == 0 {
				d4 = f32(ch4.env.volume)
			}

			p := apu.nr51
			if (p & 0x10) != 0 do l += d1
			if (p & 0x20) != 0 do l += d2
			if (p & 0x40) != 0 do l += d3
			if (p & 0x80) != 0 do l += d4
			if (p & 0x01) != 0 do r += d1
			if (p & 0x02) != 0 do r += d2
			if (p & 0x04) != 0 do r += d3
			if (p & 0x08) != 0 do r += d4

			// 4 channels * 15 = 60 max, master volume (n + 1) / 8
			l *= f32(((apu.nr50 >> 4) & 7) + 1) / (60.0 * 8.0)
			r *= f32((apu.nr50 & 7) + 1) / (60.0 * 8.0)
		}

		apu.sum_l += l
		apu.sum_r += r
		apu.sum_n += 1

		apu.sample_timer += 4
		if apu.sample_timer >= apu.cycles_per_sample {
			apu.sample_timer -= apu.cycles_per_sample
			_apu_emit_sample(apu)
		}
	}
}

_apu_emit_sample :: proc(apu: ^Apu) {
	n := f32(max(apu.sum_n, 1))
	in_l := apu.sum_l / n
	in_r := apu.sum_r / n
	apu.sum_l, apu.sum_r, apu.sum_n = 0, 0, 0

	out_l := in_l - apu.hp_l
	apu.hp_l = in_l - out_l * APU_HIGHPASS
	out_r := in_r - apu.hp_r
	apu.hp_r = in_r - out_r * APU_HIGHPASS

	_audio_ring_push(apu, _to_i16(out_l * APU_GAIN), _to_i16(out_r * APU_GAIN))
}

_to_i16 :: proc(v: f32) -> i16 {
	return i16(clamp(v, -1, 1) * 32767)
}
