package emulator

import "core:fmt"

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

_bool_to_u8 :: proc(val: bool) -> u8 {
	return val ? 1 : 0
}

// CPU / IO state the boot ROM leaves behind, used when starting without a boot ROM.
_init_registers :: proc(self: ^Emulator) {
	self.in_boot = false
	r := &self.cpu.registers
	r.pc = 0x0100
	r.sp = 0xFFFE

	switch {
	case self.cgb:
		// Game Boy Color running a color cartridge
		r.a, r.b, r.c, r.d, r.e, r.h, r.l = 0x11, 0x00, 0x00, 0xFF, 0x56, 0x00, 0x0D
		r.f = {true, false, false, false}
	case self.prefs.model == .CGB:
		// Game Boy Color running a monochrome cartridge (A = 0x11 identifies the GBC)
		r.a, r.b, r.c, r.d, r.e, r.h, r.l = 0x11, 0x00, 0x00, 0x00, 0x08, 0x00, 0x7C
		r.f = {true, false, false, false}
	case:
		// original Game Boy
		r.a, r.b, r.c, r.d, r.e, r.h, r.l = 0x01, 0x00, 0x13, 0x00, 0xD8, 0x01, 0x4D
		r.f = {true, false, true, true}
		self.timer_counter = 0xABCC
	}

	_ppu_init_defaults(&self.ppu)
	_apu_post_boot(self)
}
