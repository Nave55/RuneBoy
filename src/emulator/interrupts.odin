package emulator

InterruptFlags :: struct {
	joypad: bool, // bit 4
	serial: bool, // bit 3
	timer:  bool, // bit 2
	lcd:    bool, // bit 1
	vblank: bool, // bit 0
}

Interrupts :: struct {
	interrupt_enable:  InterruptFlags, // IE
	interrupt_request: InterruptFlags, // IF
	pending_if:        u8,
}

_set_interrupt_flags :: proc(self: ^Emulator, flags: ^InterruptFlags, val: u8) {
	flags.vblank = (val & 0x01) != 0
	flags.lcd = (val & 0x02) != 0
	flags.timer = (val & 0x04) != 0
	flags.serial = (val & 0x08) != 0
	flags.joypad = (val & 0x10) != 0
}

_read_interrupt_flags :: proc(self: InterruptFlags) -> u8 {
	return(
		_bool_to_u8(self.joypad) << 4 |
		_bool_to_u8(self.serial) << 3 |
		_bool_to_u8(self.timer) << 2 |
		_bool_to_u8(self.lcd) << 1 |
		_bool_to_u8(self.vblank) \
	)
}

_read_if :: proc(em: ^Emulator) -> u8 {
	return 0xE0 | _read_interrupt_flags(em.interrupt_request)
}

_clear_if_for_vector :: proc(em: ^Emulator, vector: u16) {
	if vector == 0x40 do em.interrupt_request.vblank = false
	if vector == 0x48 do em.interrupt_request.lcd = false
	if vector == 0x50 do em.interrupt_request.timer = false
	if vector == 0x58 do em.interrupt_request.serial = false
	if vector == 0x60 do em.interrupt_request.joypad = false
}

_interrupt_pending :: proc(em: ^Emulator) -> bool {
	req := em.interrupt_request
	ena := em.interrupt_enable

	return(
		(req.vblank && ena.vblank) ||
		(req.lcd && ena.lcd) ||
		(req.timer && ena.timer) ||
		(req.serial && ena.serial) ||
		(req.joypad && ena.joypad) \
	)
}

_highest_priority_interrupt :: proc(req: InterruptFlags, ena: InterruptFlags) -> u16 {
	if req.vblank && ena.vblank do return 0x40
	if req.lcd && ena.lcd do return 0x48
	if req.timer && ena.timer do return 0x50
	if req.serial && ena.serial do return 0x58
	if req.joypad && ena.joypad do return 0x60
	return 0
}

_apply_buffered_if :: proc(em: ^Emulator) {
	if em.pending_if == 0 do return
	if (em.pending_if & 0x01) != 0 do em.interrupt_request.vblank = true
	if (em.pending_if & 0x02) != 0 do em.interrupt_request.lcd = true
	if (em.pending_if & 0x04) != 0 do em.interrupt_request.timer = true
	if (em.pending_if & 0x08) != 0 do em.interrupt_request.serial = true
	if (em.pending_if & 0x10) != 0 do em.interrupt_request.joypad = true
	em.pending_if = 0
}
