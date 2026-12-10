package emulator

@(rodata)
DMG0_BOOT := #load("../../boot/dmg0_boot.bin")

@(rodata)
CGB_BOOT := #load("../../boot/cgb_boot.bin")

Mmu :: struct {
	wram:      [8][0x1000]u8, // Working RAM: bank 0 at C000, banks 1-7 at D000 (CGB SVBK)
	zero_page: [ZERO_PAGE_SIZE]u8, // High RAM
	wram_bank: u8, // SVBK
	ie_raw:    u8, // IE keeps all 8 bits
	in_boot:   bool,
}

HardwareRegister :: enum u8 {
	JOYPAD,
	DIV,
	TIMA,
	TMA,
	TAC,
	INTERRUPT_REQUEST,
	LCD_CONTRTOL,
	LCD_STAT,
	SCY,
	SCX,
	LY,
	LYC,
	DMA_TRANSFER,
	BGP,
	OBP0,
	OBP1,
	WY,
	WX,
	EXIT_BOOT,
	NOTHING,
}

Reg_Value :: [HardwareRegister]u16 {
	.JOYPAD            = 0xFF00,
	.DIV               = 0xFF04,
	.TIMA              = 0xFF05,
	.TMA               = 0xFF06,
	.TAC               = 0xFF07,
	.INTERRUPT_REQUEST = 0xFF0F,
	.LCD_CONTRTOL      = 0xFF40,
	.LCD_STAT          = 0xFF41,
	.SCY               = 0xFF42,
	.SCX               = 0xFF43,
	.LY                = 0xFF44,
	.LYC               = 0xFF45,
	.DMA_TRANSFER      = 0xFF46,
	.BGP               = 0xFF47,
	.OBP0              = 0xFF48,
	.OBP1              = 0xFF49,
	.WY                = 0xFF4A,
	.WX                = 0xFF4B,
	.EXIT_BOOT         = 0xFF51,
	.NOTHING           = 0xFF7F,
}

_read_boot_rom :: proc(self: ^Emulator, addr: u16) -> u8 {
	if self.in_boot {
		if self.prefs.model == .CGB {
			// CGB boot ROM: 0x000-0x0FF and 0x200-0x8FF; 0x100-0x1FF is the cartridge header
			if addr < 0x100 || (addr >= 0x200 && addr < 0x900) do return CGB_BOOT[addr]
		} else if addr < 0x100 {
			return DMG0_BOOT[addr]
		}
	}
	return _read_rom(self, addr)
}
// Bank mapped at D000-DFFF
_wram_hi_bank :: #force_inline proc(self: ^Emulator) -> u8 {
	if !self.cgb do return 1
	b := self.wram_bank & 0x07
	return b == 0 ? 1 : b
}

_read_hardware_register :: proc(self: ^Emulator, addr: u16) -> u8 {
	switch addr {
	case 0xFF00: return _read_joypad(self.joypad)
	case 0xFF01: return self.serial_data
	case 0xFF02: return 0x7E | self.serial_control
	case 0xFF04: return _read_div(self)
	case 0xFF05: return _read_tima(self)
	case 0xFF06: return _read_tma(self)
	case 0xFF07: return _read_tac(self)
	case 0xFF0F: return _read_if(self)

	case 0xFF10 ..= 0xFF3F: return _apu_read(self, addr)

	case 0xFF40: return _read_lcd_control(self.ppu.lcd_control)
	case 0xFF41: return _read_lcd_status(self.ppu.lcd_registers.stat)
	case 0xFF42: return self.ppu.screen_info.scy
	case 0xFF43: return self.ppu.screen_info.scx
	case 0xFF44: return self.ppu.lcd_registers.ly
	case 0xFF45: return self.ppu.lcd_registers.lyc
	case 0xFF46: return self.dma_reg
	case 0xFF47: return self.ppu.bgp_raw
	case 0xFF48: return self.ppu.obp0_raw
	case 0xFF49: return self.ppu.obp1_raw
	case 0xFF4A: return self.ppu.screen_info.wy
	case 0xFF4B: return self.ppu.screen_info.wx
	}

	if self.cgb {
		switch addr {
		case 0xFF4D:
			return 0x7E | _bool_to_u8(self.double_speed) << 7 | _bool_to_u8(self.speed_prepare)
		case 0xFF4F: return 0xFE | self.ppu.vram_bank
		case 0xFF55: return _hdma_read_control(self)
		case 0xFF68: return 0x40 | self.ppu.bcps
		case 0xFF69: return _cgb_palette_read(&self.ppu, false)
		case 0xFF6A: return 0x40 | self.ppu.ocps
		case 0xFF6B: return _cgb_palette_read(&self.ppu, true)
		case 0xFF70: return 0xF8 | self.wram_bank
		}
	}

	return 0xFF
}

_write_hardware_register :: proc(self: ^Emulator, addr: u16, val: u8) {
	switch addr {
	case 0xFF00: _update_joypads(self, val)

	case 0xFF01: self.serial_data = val
	case 0xFF02:
		self.serial_control = val & 0x81
		// internal clock: shift out 8 bits at 8192 Hz (512 CPU cycles per bit)
		if (val & 0x81) == 0x81 {
			self.serial_active = true
			self.serial_timer = 8 * 512
		}

	case 0xFF04:
		// resetting DIV can also clock the APU frame sequencer
		fs_bit: u16 = self.double_speed ? (1 << 13) : (1 << 12)
		if (self.timer_counter & fs_bit) != 0 do _apu_frame_sequencer(&self.apu)
		_write_div(self)
	case 0xFF05: _write_tima(self, val)
	case 0xFF06: _write_tma(self, val)
	case 0xFF07: _write_tac(self, val)
	case 0xFF0F: _set_interrupt_flags(self, &self.interrupt_request, val)

	case 0xFF10 ..= 0xFF3F: _apu_write(self, addr, val)

	case 0xFF40: _set_lcd_control(&self.ppu.lcd_control, val)
	case 0xFF41:
		_set_lcd_status(&self.ppu.lcd_registers.stat, val)
		_ppu_refresh_stat(self)
	case 0xFF42: self.ppu.screen_info.scy = val
	case 0xFF43: self.ppu.screen_info.scx = val
	case 0xFF45:
		self.ppu.lcd_registers.lyc = val
		_ppu_refresh_stat(self)
	case 0xFF46: _dma_transfer(self, val)
	case 0xFF47:
		self.ppu.bgp_raw = val
		_ppu_refresh_dmg_palettes(&self.ppu)
	case 0xFF48:
		self.ppu.obp0_raw = val
		_ppu_refresh_dmg_palettes(&self.ppu)
	case 0xFF49:
		self.ppu.obp1_raw = val
		_ppu_refresh_dmg_palettes(&self.ppu)
	case 0xFF4A: self.ppu.screen_info.wy = val
	case 0xFF4B: self.ppu.screen_info.wx = val
	case 0xFF50: if val != 0 do self.in_boot = false
	}

	if !self.cgb do return

	switch addr {
	case 0xFF4D: self.speed_prepare = (val & 0x01) != 0
	case 0xFF4F: self.ppu.vram_bank = val & 0x01
	case 0xFF51: self.ppu.hdma_src = (self.ppu.hdma_src & 0x00FF) | (u16(val) << 8)
	case 0xFF52: self.ppu.hdma_src = (self.ppu.hdma_src & 0xFF00) | u16(val & 0xF0)
	case 0xFF53: self.ppu.hdma_dst = (self.ppu.hdma_dst & 0x00FF) | (u16(val & 0x1F) << 8)
	case 0xFF54: self.ppu.hdma_dst = (self.ppu.hdma_dst & 0xFF00) | u16(val & 0xF0)
	case 0xFF55: _hdma_write_control(self, val)
	case 0xFF68: self.ppu.bcps = val & 0xBF
	case 0xFF69: _cgb_palette_write(&self.ppu, false, val)
	case 0xFF6A: self.ppu.ocps = val & 0xBF
	case 0xFF6B: _cgb_palette_write(&self.ppu, true, val)
	case 0xFF70: self.wram_bank = val & 0x07
	}
}

// read from the memory map. Dispatches on the top nibble of the address instead of a chain of range checks.
_read_memory_mmu :: proc(self: ^Emulator, addr: u16, print := false) -> u8 {
	switch addr >> 12 {
	case 0x0: return _read_boot_rom(self, addr)
	case 0x1 ..= 0x7: return _read_rom(self, addr)
	case 0x8, 0x9: return self.ppu.vram[self.ppu.vram_bank][addr - VRAM_START]
	case 0xA, 0xB: return _read_cartridge_ram(self, addr)
	case 0xC: return self.wram[0][addr - 0xC000]
	case 0xD: return self.wram[_wram_hi_bank(self)][addr - 0xD000]
	case 0xE: return self.wram[0][addr - 0xE000] // echo of C000-CFFF
	case 0xF: switch {
			case addr <= ERAM_END: return self.wram[_wram_hi_bank(self)][addr - 0xF000] // echo of D000-DDFF
			case addr <= OAM_END: return self.ppu.oam[addr - OAM_START]
			case addr <= UNUSED_END: return 0x00
			case addr <= IO_END: return _read_hardware_register(self, addr)
			case addr <= ZERO_PAGE_END: return self.zero_page[addr - ZERO_PAGE_START]
			case: return self.ie_raw
			}
	}
	return 0xFF
}

// write to the memory map
_write_memory_mmu :: proc(self: ^Emulator, addr: u16, val: u8, print := false) {
	switch addr >> 12 {
	case 0x0 ..= 0x7: _write_rom(self, addr, val)
	case 0x8, 0x9: _write_vram(&self.ppu, self.ppu.vram_bank, addr - VRAM_START, val)
	case 0xA, 0xB: _write_cartridge_ram(self, addr, val)
	case 0xC: self.wram[0][addr - 0xC000] = val
	case 0xD: self.wram[_wram_hi_bank(self)][addr - 0xD000] = val
	case 0xE: self.wram[0][addr - 0xE000] = val
	case 0xF: switch {
			case addr <= ERAM_END: self.wram[_wram_hi_bank(self)][addr - 0xF000] = val
			case addr <= OAM_END: _write_oam(&self.ppu, addr - OAM_START, val)
			case addr <= UNUSED_END: // not usable, writes are ignored
			case addr <= IO_END: _write_hardware_register(self, addr, val)
			case addr <= ZERO_PAGE_END: self.zero_page[addr - ZERO_PAGE_START] = val
			case:
				self.ie_raw = val
				_set_interrupt_flags(self, &self.interrupt_enable, val)
			}
	}
}
