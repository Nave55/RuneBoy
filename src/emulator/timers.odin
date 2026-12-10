package emulator

Timer :: struct {
	timer_counter:  u16,
	tac:            u8,
	counter:        u8, // TIMA
	modulo:         u8, // TMA
	timer_overflow: bool,
	timer_enabled:  bool,
}

_counter_mask :: proc(tac: u8) -> u16 {
	switch tac & 0x03 {
	case 0x00: return u16(1 << 9)
	case 0x01: return u16(1 << 3)
	case 0x02: return u16(1 << 5)
	case 0x03: return u16(1 << 7)
	}
	return 0
}

_counter_bit :: proc(em: ^Emulator) -> bool {
	return (em.timer_counter & _counter_mask(em.tac)) != 0
}

_increment_counter :: proc(em: ^Emulator) {
	if em.counter == 0xFF {
		em.counter = 0
		em.timer_overflow = true
	} else {
		em.counter += 1
	}
}

// Jumps straight to the next falling edge of the selected DIV bit instead of looping per T-cycle.
// DIV (timer_counter) always advances by exactly `cycles`.
_advance_timer :: proc(em: ^Emulator, cycles: u64) {
	remaining := cycles

	for {
		// TIMA is reloaded from TMA (and the interrupt requested) one M-cycle after overflowing
		if em.timer_overflow {
			em.timer_overflow = false
			em.counter = em.modulo
			em.pending_if |= 0x04
		}

		if remaining == 0 do return

		if !em.timer_enabled {
			em.timer_counter += u16(remaining)
			return
		}

		// selected bit k falls when the low k+1 bits are all ones and the counter increments
		period := u64(_counter_mask(em.tac)) << 1
		until := period - (u64(em.timer_counter) & (period - 1))

		if remaining < until {
			em.timer_counter += u16(remaining)
			return
		}

		em.timer_counter += u16(until)
		remaining -= until
		_increment_counter(em)
		// a reload that falls exactly at the end of this chunk happens on the next call
		if remaining == 0 do return
	}
}

_read_div :: proc(em: ^Emulator) -> u8 {
	return u8(em.timer_counter >> 8)
}

_write_div :: proc(em: ^Emulator) {
	old_bit := em.timer_enabled && _counter_bit(em)
	em.timer_counter = 0
	new_bit := em.timer_enabled && _counter_bit(em)

	if old_bit && !new_bit {
		if em.counter == 0xFF {
			em.counter = 0
			em.timer_overflow = true
		} else {
			em.counter += 1
		}
	}
}

_read_tima :: proc(em: ^Emulator) -> u8 {
	return em.counter
}

_write_tima :: proc(em: ^Emulator, val: u8) {
	// writing TIMA in the cycle after an overflow cancels the reload and the interrupt
	em.timer_overflow = false
	em.counter = val
}

_read_tma :: proc(em: ^Emulator) -> u8 {
	return em.modulo
}

_write_tma :: proc(em: ^Emulator, val: u8) {
	em.modulo = val
}

_read_tac :: proc(em: ^Emulator) -> u8 {
	return 0xF8 | (em.tac & 0x07)
}

_write_tac :: proc(em: ^Emulator, val: u8) {
	old_bit := em.timer_enabled && _counter_bit(em)
	em.tac = val & 0x07
	em.timer_enabled = (val & 0x04) != 0
	new_bit := em.timer_enabled && _counter_bit(em)

	if old_bit && !new_bit {
		if em.counter == 0xFF {
			em.counter = 0
			em.timer_overflow = true
		} else {
			em.counter += 1
		}
	}
}
