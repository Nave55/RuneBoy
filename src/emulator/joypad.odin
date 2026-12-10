package emulator

// Select lines written by the game to $FF00 (true = that group is selected, i.e. bit driven low)
Joypad :: struct {
	select_buttons: bool, // bit 5
	select_d_pad:   bool, // bit 4
	start_or_down:  bool, // unused, kept so old code still compiles
	select_or_up:   bool,
	b_or_left:      bool,
	a_or_right:     bool,
}

// Physical button state. true = pressed. Feed this from your input code via set_button().
Button :: enum u8 {
	A,
	B,
	SELECT,
	START,
	RIGHT,
	LEFT,
	UP,
	DOWN,
}

Buttons :: struct {
	a, b, select, start, right, left, up, down: bool,
}

JoypadState :: struct {
	pad_current: Joypad,
	pad_prev:    Joypad,
	buttons:     Buttons,
	prev_lower:  u8,
}

// Writing $FF00 only changes the two select bits; bits 0-3 are read-only.
_set_joypad :: proc(self: ^Joypad, register: u8) {
	self.select_buttons = (register & 0x20) == 0
	self.select_d_pad = (register & 0x10) == 0
}

// Low nibble as the game sees it: 1 = released, 0 = pressed (for selected groups)
_joypad_lower :: proc(j: JoypadState) -> u8 {
	low: u8 = 0x0F
	b := j.buttons
	if j.pad_current.select_d_pad {
		if b.right do low &= ~u8(0x01)
		if b.left do low &= ~u8(0x02)
		if b.up do low &= ~u8(0x04)
		if b.down do low &= ~u8(0x08)
	}
	if j.pad_current.select_buttons {
		if b.a do low &= ~u8(0x01)
		if b.b do low &= ~u8(0x02)
		if b.select do low &= ~u8(0x04)
		if b.start do low &= ~u8(0x08)
	}
	return low
}

_read_joypad :: proc(j: JoypadState) -> u8 {
	return(
		0xC0 |
		(1 - _bool_to_u8(j.pad_current.select_buttons)) << 5 |
		(1 - _bool_to_u8(j.pad_current.select_d_pad)) << 4 |
		_joypad_lower(j) \
	)
}

// Request the joypad interrupt on any 1 -> 0 transition of bits 0-3
_joypad_poll :: proc(j: ^JoypadState, req: ^InterruptFlags) {
	lower := _joypad_lower(j^)
	if (j.prev_lower & ~lower & 0x0F) != 0 do req.joypad = true
	j.prev_lower = lower
}

_update_joypads :: proc(self: ^Emulator, register: u8) {
	self.joypad.pad_prev = self.joypad.pad_current
	_set_joypad(&self.joypad.pad_current, register)
	_joypad_poll(&self.joypad, &self.interrupt_request)
}

// Call from your input code when a key goes down / up.
_set_button :: proc(em: ^Emulator, button: Button, pressed: bool) {
	b := &em.joypad.buttons
	switch button {
	case .A: b.a = pressed
	case .B: b.b = pressed
	case .SELECT: b.select = pressed
	case .START: b.start = pressed
	case .RIGHT: b.right = pressed
	case .LEFT: b.left = pressed
	case .UP: b.up = pressed
	case .DOWN: b.down = pressed
	}
	_joypad_poll(&em.joypad, &em.interrupt_request)
}
