package emulator

Clock :: struct {
	m: u64, // machine cycles of the last step
	t: u64, // CPU clock ticks of the last step
}

FlagRegister :: struct {
	z: bool, // zero
	n: bool, // subtract
	h: bool, // half carry
	c: bool, // carry
}

Registers :: struct {
	a:  u8,
	b:  u8,
	c:  u8,
	d:  u8,
	e:  u8,
	f:  FlagRegister,
	h:  u8,
	l:  u8,
	sp: u16,
	pc: u16,
}

Cpu :: struct {
	registers:     Registers,
	clock:         Clock,
	halted:        bool,
	stopped:       bool,
	locked:        bool, // an illegal opcode hangs the CPU until reset
	ime:           bool,
	ime_scheduled: bool, // EI: IME turns on after the next instruction
	bug:           bool, // HALT bug: the next opcode fetch does not increment PC
}

// given FlagRegister returns u8
_flags_to_u8 :: proc(flag: FlagRegister) -> u8 {
	return(
		(flag.z ? 1 : 0) << ZERO_FLAG_BYTE_POSITION |
		(flag.n ? 1 : 0) << SUBTRACT_FLAG_BYTE_POSITION |
		(flag.h ? 1 : 0) << HALF_CARRY_FLAG_BYTE_POSITION |
		(flag.c ? 1 : 0) << CARRY_FLAG_BYTE_POSITION \
	)
}

// given a u8 value returns corresponding FlagRegister
_u8_to_flags :: proc(val: u8) -> FlagRegister {
	return FlagRegister {
		((val >> ZERO_FLAG_BYTE_POSITION) & 0x01) != 0,
		((val >> SUBTRACT_FLAG_BYTE_POSITION) & 0x01) != 0,
		((val >> HALF_CARRY_FLAG_BYTE_POSITION) & 0x01) != 0,
		((val >> CARRY_FLAG_BYTE_POSITION) & 0x01) != 0,
	}
}

// get af register from a and f
get_af :: proc(self: Registers) -> u16 {
	return u16(self.a) << 8 | u16(_flags_to_u8(self.f))
}

// set a and f registers
set_af :: proc(self: ^Registers, value: u16) {
	self.a = u8((value & 0xFF00) >> 8)
	self.f = _u8_to_flags(u8(value & 0xFF))
}

// get bc register from b and c
get_bc :: proc(self: Registers) -> u16 {
	return u16(self.b) << 8 | u16(self.c)
}

// set b and c registers
set_bc :: proc(self: ^Registers, value: u16) {
	self.b = u8((value & 0xFF00) >> 8)
	self.c = u8(value & 0xFF)
}

// get de register from d and e
get_de :: proc(self: Registers) -> u16 {
	return u16(self.d) << 8 | u16(self.e)
}

// set d and e registers
set_de :: proc(self: ^Registers, value: u16) {
	self.d = u8((value & 0xFF00) >> 8)
	self.e = u8(value & 0xFF)
}

// get hl register form h and l
get_hl :: proc(self: Registers) -> u16 {
	return u16(self.h) << 8 | u16(self.l)
}

// set h and l registers
set_hl :: proc(self: ^Registers, value: u16) {
	self.h = u8((value & 0xFF00) >> 8)
	self.l = u8(value & 0xFF)
}

//  timed bus access

_cpu_tick :: #force_inline proc(em: ^Emulator) {
	_tick(em, 4)
}

_cpu_read8 :: proc(em: ^Emulator, addr: u16) -> u8 {
	_tick(em, 4)
	return _read_memory_mmu(em, addr)
}

_cpu_write8 :: proc(em: ^Emulator, addr: u16, val: u8) {
	_tick(em, 4)
	_write_memory_mmu(em, addr, val)
}

_fetch8 :: proc(em: ^Emulator) -> u8 {
	v := _cpu_read8(em, em.registers.pc)
	if em.bug {
		em.bug = false
	} else {
		em.registers.pc += 1
	}
	return v
}

_fetch16 :: proc(em: ^Emulator) -> u16 {
	lo := _fetch8(em)
	hi := _fetch8(em)
	return u16(hi) << 8 | u16(lo)
}

_push16 :: proc(em: ^Emulator, v: u16) {
	em.registers.sp -= 1
	_cpu_write8(em, em.registers.sp, u8(v >> 8))
	em.registers.sp -= 1
	_cpu_write8(em, em.registers.sp, u8(v & 0xFF))
}

_pop16 :: proc(em: ^Emulator) -> u16 {
	lo := _cpu_read8(em, em.registers.sp)
	em.registers.sp += 1
	hi := _cpu_read8(em, em.registers.sp)
	em.registers.sp += 1
	return u16(hi) << 8 | u16(lo)
}

//  operand decoding

// B, C, D, E, H, L, (HL), A
_r8 :: proc(em: ^Emulator, i: u8) -> u8 {
	r := &em.registers
	switch i {
	case 0: return r.b
	case 1: return r.c
	case 2: return r.d
	case 3: return r.e
	case 4: return r.h
	case 5: return r.l
	case 6: return _cpu_read8(em, get_hl(r^))
	}
	return r.a
}

_set_r8 :: proc(em: ^Emulator, i: u8, v: u8) {
	r := &em.registers
	switch i {
	case 0: r.b = v
	case 1: r.c = v
	case 2: r.d = v
	case 3: r.e = v
	case 4: r.h = v
	case 5: r.l = v
	case 6: _cpu_write8(em, get_hl(r^), v)
	case: r.a = v
	}
}

// BC, DE, HL, SP
_rp :: proc(r: ^Registers, p: u8) -> u16 {
	switch p {
	case 0: return get_bc(r^)
	case 1: return get_de(r^)
	case 2: return get_hl(r^)
	}
	return r.sp
}

_set_rp :: proc(r: ^Registers, p: u8, v: u16) {
	switch p {
	case 0: set_bc(r, v)
	case 1: set_de(r, v)
	case 2: set_hl(r, v)
	case: r.sp = v
	}
}

// NZ, Z, NC, C
_cond :: proc(r: ^Registers, cc: u8) -> bool {
	switch cc {
	case 0: return !r.f.z
	case 1: return r.f.z
	case 2: return !r.f.c
	}
	return r.f.c
}

// ADD, ADC, SUB, SBC, AND, XOR, OR, CP  (op = bits 5-3 of the opcode)
_alu :: proc(em: ^Emulator, op: u8, v: u8) {
	r := &em.registers
	a := r.a

	switch op {
	case 0, 1:
		// ADD / ADC
		c: u8 = op == 1 && r.f.c ? 1 : 0
		res := u16(a) + u16(v) + u16(c)
		r.f.h = (a & 0x0F) + (v & 0x0F) + c > 0x0F
		r.f.c = res > 0xFF
		r.f.n = false
		r.a = u8(res & 0xFF)
		r.f.z = r.a == 0

	case 2, 3, 7:
		// SUB / SBC / CP
		c: u8 = op == 3 && r.f.c ? 1 : 0
		res := int(a) - int(v) - int(c)
		r.f.h = int(a & 0x0F) - int(v & 0x0F) - int(c) < 0
		r.f.c = res < 0
		r.f.n = true
		out := u8(res & 0xFF)
		r.f.z = out == 0
		if op != 7 do r.a = out

	case 4:
		// AND
		r.a = a & v
		r.f = {r.a == 0, false, true, false}

	case 5:
		// XOR
		r.a = a ~ v
		r.f = {r.a == 0, false, false, false}

	case 6:
		// OR
		r.a = a | v
		r.f = {r.a == 0, false, false, false}
	}
}

// RLC, RRC, RL, RR, SLA, SRA, SWAP, SRL  (op = bits 5-3 of the CB opcode). Sets all flags.
_rot :: proc(em: ^Emulator, op: u8, v: u8) -> u8 {
	r := &em.registers
	res: u8
	carry: bool

	switch op {
	case 0:
		carry = (v & 0x80) != 0
		res = (v << 1) | (v >> 7)
	case 1:
		carry = (v & 0x01) != 0
		res = (v >> 1) | (v << 7)
	case 2:
		carry = (v & 0x80) != 0
		res = (v << 1) | _bool_to_u8(r.f.c)
	case 3:
		carry = (v & 0x01) != 0
		res = (v >> 1) | (_bool_to_u8(r.f.c) << 7)
	case 4:
		carry = (v & 0x80) != 0
		res = v << 1
	case 5:
		carry = (v & 0x01) != 0
		res = (v >> 1) | (v & 0x80)
	case 6:
		carry = false
		res = (v << 4) | (v >> 4)
	case 7:
		carry = (v & 0x01) != 0
		res = v >> 1
	}

	r.f = {res == 0, false, false, carry}
	return res
}

// ADD HL, rr
_add_hl :: proc(em: ^Emulator, v: u16) {
	r := &em.registers
	hl := get_hl(r^)
	res := u32(hl) + u32(v)
	r.f.n = false
	r.f.h = (hl & 0x0FFF) + (v & 0x0FFF) > 0x0FFF
	r.f.c = res > 0xFFFF
	set_hl(r, u16(res & 0xFFFF))
	_cpu_tick(em)
}

// SP + signed immediate, with the flags ADD SP,e and LD HL,SP+e share (computed on the low byte)
_sp_plus_e :: proc(em: ^Emulator) -> u16 {
	r := &em.registers
	e := u16(i16(i8(_fetch8(em))))
	sp := r.sp
	r.f.z = false
	r.f.n = false
	r.f.h = (sp & 0x0F) + (e & 0x0F) > 0x0F
	r.f.c = (sp & 0xFF) + (e & 0xFF) > 0xFF
	return sp + e
}

// JR e / JR cc, e  (the offset is always read)
_jr :: proc(em: ^Emulator, taken: bool) {
	e := u16(i16(i8(_fetch8(em))))
	if taken {
		_cpu_tick(em)
		em.registers.pc += e
	}
}

// DAA - Decimal Adjust Accumulator after a BCD ADD/ADC/SUB/SBC
_daa :: proc(em: ^Emulator) {
	r := &em.registers
	a := r.a
	adjust: u8 = 0
	carry := r.f.c

	if r.f.n {
		if r.f.h do adjust |= 0x06
		if carry do adjust |= 0x60
		a -= adjust
	} else {
		if r.f.h || (a & 0x0F) > 0x09 do adjust |= 0x06
		if carry || a > 0x99 {
			adjust |= 0x60
			carry = true
		}
		a += adjust
	}

	r.a = a
	r.f.z = a == 0
	r.f.h = false
	r.f.c = carry
}

// HALT
_halt :: proc(em: ^Emulator) {
	if _interrupt_pending(em) {
		// Interrupt already pending: HALT does not halt. With IME=0 this is the HALT bug
		// (the next opcode byte is read twice); with IME=1 the interrupt is serviced next.
		if !em.ime do em.bug = true
	} else {
		em.halted = true
	}
}

// STOP (also performs the CGB speed switch)
_stop :: proc(em: ^Emulator) {
	em.registers.pc += 1 // STOP is encoded as 10 00

	if em.cgb && em.speed_prepare {
		em.double_speed = !em.double_speed
		em.speed_prepare = false
		_write_div(em)
		return
	}

	_write_div(em)
	em.stopped = true
}

// Illegal opcodes (D3 DB DD E3 E4 EB EC ED F4 FC FD) hang the CPU until reset.
_lock_up :: proc(em: ^Emulator) {
	em.locked = true
}

// execution

// Services the highest priority pending interrupt (5 M-cycles).
_cpu_interrupt :: proc(em: ^Emulator) {
	r := &em.registers
	em.ime = false
	em.ime_scheduled = false
	if em.bug {
		// EI; HALT with an interrupt pending: the handler returns to the HALT itself
		em.bug = false
		r.pc -= 1
	}
	_cpu_tick(em)
	_cpu_tick(em)

	r.sp -= 1
	_cpu_write8(em, r.sp, u8(r.pc >> 8))
	// the vector is chosen *after* the high byte is pushed: if that push overwrote IE and
	// cancelled the interrupt, execution continues at 0x0000
	vector := _highest_priority_interrupt(em.interrupt_request, em.interrupt_enable)
	r.sp -= 1
	_cpu_write8(em, r.sp, u8(r.pc & 0xFF))

	r.pc = vector
	if vector != 0 do _clear_if_for_vector(em, vector)
	_cpu_tick(em)
}


// Fetches and executes one instruction.
_cpu_execute_next :: proc(em: ^Emulator) {
	r := &em.registers
	op := _fetch8(em)
	x := op >> 6
	y := (op >> 3) & 7
	z := op & 7
	p := y >> 1
	q := y & 1

	switch x {
	case 1: // 0x40-0x7F: LD r, r' (0x76 is HALT)
			if op == 0x76 {
				_halt(em)
			} else {
				_set_r8(em, y, _r8(em, z))
			}

	case 2: // 0x80-0xBF: ALU A, r
			_alu(em, y, _r8(em, z))

	case 0: switch z {
			case 0: switch y {
					case 0: // NOP
					case 1:
						// LD (nn), SP
						nn := _fetch16(em)
						_cpu_write8(em, nn, u8(r.sp & 0xFF))
						_cpu_write8(em, nn + 1, u8(r.sp >> 8))
					case 2: _stop(em)
					case 3: _jr(em, true)
					case: _jr(em, _cond(r, y - 4)) // JR cc, e
					}

			case 1: if q == 0 {
						_set_rp(r, p, _fetch16(em)) // LD rr, nn
					} else {
						_add_hl(em, _rp(r, p)) // ADD HL, rr
					}

			case 2:
				// LD (BC)/(DE)/(HL+)/(HL-), A  and  LD A, (BC)/(DE)/(HL+)/(HL-)
				addr: u16
				switch p {
				case 0: addr = get_bc(r^)
				case 1: addr = get_de(r^)
				case: addr = get_hl(r^)
				}
				if q == 0 {
					_cpu_write8(em, addr, r.a)
				} else {
					r.a = _cpu_read8(em, addr)
				}
				if p == 2 do set_hl(r, addr + 1)
				if p == 3 do set_hl(r, addr - 1)

			case 3:
				// INC rr / DEC rr
				_cpu_tick(em)
				v := _rp(r, p)
				_set_rp(r, p, q == 0 ? v + 1 : v - 1)

			case 4:
				// INC r
				v := _r8(em, y)
				res := v + 1
				r.f.z = res == 0
				r.f.n = false
				r.f.h = (v & 0x0F) == 0x0F
				_set_r8(em, y, res)

			case 5:
				// DEC r
				v := _r8(em, y)
				res := v - 1
				r.f.z = res == 0
				r.f.n = true
				r.f.h = (v & 0x0F) == 0
				_set_r8(em, y, res)

			case 6:
				// LD r, n
				n := _fetch8(em)
				_set_r8(em, y, n)

			case 7: switch y {
					case 0 ..= 3:
						// RLCA, RRCA, RLA, RRA: same as the CB rotates but Z is always cleared
						r.a = _rot(em, y, r.a)
						r.f.z = false
					case 4: _daa(em)
					case 5:
						// CPL
						r.a = ~r.a
						r.f.n = true
						r.f.h = true
					case 6:
						// SCF
						r.f.n = false
						r.f.h = false
						r.f.c = true
					case 7:
						// CCF
						r.f.n = false
						r.f.h = false
						r.f.c = !r.f.c
					}
			}

	case 3: switch z {
			case 0: switch y {
					case 0 ..= 3:
						// RET cc
						_cpu_tick(em)
						if _cond(r, y) {
							r.pc = _pop16(em)
							_cpu_tick(em)
						}
					case 4:
						// LDH (n), A
						n := _fetch8(em)
						_cpu_write8(em, 0xFF00 | u16(n), r.a)
					case 5:
						// ADD SP, e
						r.sp = _sp_plus_e(em)
						_cpu_tick(em)
						_cpu_tick(em)
					case 6:
						// LDH A, (n)
						n := _fetch8(em)
						r.a = _cpu_read8(em, 0xFF00 | u16(n))
					case 7:
						// LD HL, SP+e
						set_hl(r, _sp_plus_e(em))
						_cpu_tick(em)
					}

			case 1: if q == 0 {
						// POP rr (rr = BC, DE, HL, AF)
						v := _pop16(em)
						if p == 3 {
							set_af(r, v)
						} else {
							_set_rp(r, p, v)
						}
					} else {
						switch p {
						case 0:
							// RET
							r.pc = _pop16(em)
							_cpu_tick(em)
						case 1:
							// RETI (IME is enabled immediately, unlike EI)
							r.pc = _pop16(em)
							_cpu_tick(em)
							em.ime = true
						case 2: // JP HL
								r.pc = get_hl(r^)
						case 3:
							// LD SP, HL
							_cpu_tick(em)
							r.sp = get_hl(r^)
						}
					}

			case 2: switch y {
					case 0 ..= 3:
						// JP cc, nn
						nn := _fetch16(em)
						if _cond(r, y) {
							_cpu_tick(em)
							r.pc = nn
						}
					case 4: _cpu_write8(em, 0xFF00 | u16(r.c), r.a) // LDH (C), A
					case 5:
						// LD (nn), A
						nn := _fetch16(em)
						_cpu_write8(em, nn, r.a)
					case 6: r.a = _cpu_read8(em, 0xFF00 | u16(r.c)) // LDH A, (C)
					case 7:
						// LD A, (nn)
						nn := _fetch16(em)
						r.a = _cpu_read8(em, nn)
					}

			case 3: switch y {
					case 0:
						// JP nn
						nn := _fetch16(em)
						_cpu_tick(em)
						r.pc = nn
					case 1: _execute_cb(em)
					case 6:
						// DI
						em.ime = false
						em.ime_scheduled = false
					case 7: // EI
							em.ime_scheduled = true
					case: _lock_up(em) // D3, DB, E3, EB
					}

			case 4: if y <= 3 {
						// CALL cc, nn
						nn := _fetch16(em)
						if _cond(r, y) {
							_cpu_tick(em)
							_push16(em, r.pc)
							r.pc = nn
						}
					} else {
						_lock_up(em) // E4, EC, F4, FC
					}

			case 5: if q == 0 {
						// PUSH rr (rr = BC, DE, HL, AF)
						_cpu_tick(em)
						_push16(em, p == 3 ? get_af(r^) : _rp(r, p))
					} else if p == 0 {
						// CALL nn
						nn := _fetch16(em)
						_cpu_tick(em)
						_push16(em, r.pc)
						r.pc = nn
					} else {
						_lock_up(em) // DD, ED, FD
					}

			case 6:
				// ALU A, n
				n := _fetch8(em)
				_alu(em, y, n)

			case 7:
				// RST
				_cpu_tick(em)
				_push16(em, r.pc)
				r.pc = u16(y) * 8
			}
	}
}

// CB-prefixed instructions
_execute_cb :: proc(em: ^Emulator) {
	op := _fetch8(em)
	x := op >> 6
	y := (op >> 3) & 7
	z := op & 7
	v := _r8(em, z)

	switch x {
	case 0: // RLC, RRC, RL, RR, SLA, SRA, SWAP, SRL
			_set_r8(em, z, _rot(em, y, v))
	case 1:
		// BIT y, r
		r := &em.registers
		r.f.z = (v & (u8(1) << y)) == 0
		r.f.n = false
		r.f.h = true
	case 2: _set_r8(em, z, v & ~(u8(1) << y)) // RES y, r
	case 3: _set_r8(em, z, v | (u8(1) << y)) // SET y, r
	}
}
