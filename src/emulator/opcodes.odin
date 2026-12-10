package emulator

// Instruction helpers shared by the decoder in cpu.odin.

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
