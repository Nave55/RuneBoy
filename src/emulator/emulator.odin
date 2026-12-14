package emulator

import "core:fmt"
import "core:os"

Model :: enum u8 {
	DMG, // original Game Boy
	CGB, // Game Boy Color
}

// User settings that survive a reset / model switch.
Prefs :: struct {
	model:         Model,
	bootrom:       bool, // run the DMG boot ROM (DMG model only)
	dmg_theme:     int, // -1 = automatic
	color_correct: bool, // CGB LCD color correction
	header:        bool,
}

Emulator :: struct {
	using mmu:        Mmu,
	using ppu:        Ppu,
	using cpu:        Cpu,
	using cartridge:  Cartride,
	using interrupts: Interrupts,
	using joypad:     JoypadState,
	using timer:      Timer,
	using apu:        Apu,
	prefs:            Prefs,
	rom_data:         []u8,
	save_path:        string,
	paused:           bool,
	cgb:              bool, // running in CGB mode (CGB hardware + CGB cartridge)
	double_speed:     bool, // CGB KEY1 current speed
	speed_prepare:    bool, // CGB KEY1 bit 0
	dma_stall:        u64, // CPU cycles the CPU is blocked by a general purpose HDMA
	serial_data:      u8, // SB
	serial_control:   u8, // SC
	serial_timer:     i64,
	serial_active:    bool,
	dma_reg:          u8,
	step_elapsed:     u64, // real-time T-cycles elapsed in the current emulator_step
}

Options :: struct {
	rom_path:     string,
	model:        Model,
	model_forced: bool,
	bootrom:      bool,
	header:       bool,
}

// The rom is looked up as given first, then inside "roms/".
_parse_options :: proc() -> (opts: Options, ok: bool) {
	for arg in os.args[1:] {
		switch arg {
		case "--dmg":
			opts.model = .DMG
			opts.model_forced = true
		case "--gbc", "--cgb":
			opts.model = .CGB
			opts.model_forced = true
		case "--boot": opts.bootrom = true
		case "--header": opts.header = true
		case: if opts.rom_path == "" do opts.rom_path = arg
		}
	}
	return opts, opts.rom_path != ""
}

emulator_init :: proc(allocator := context.allocator) -> ^Emulator {
	opts, ok := _parse_options()
	if !ok {
		fmt.eprintln("usage: gameboy [--dmg | --gbc] [--boot] <rom file>")
		os.exit(1)
	}

	data, save_path := _load_rom_file(opts.rom_path, allocator)

	model := opts.model
	if !opts.model_forced {
		// default: Game Boy Color hardware for color carts, original Game Boy otherwise
		cgb_flag: u8 = len(data) > 0x143 ? data[0x143] : 0
		model = (cgb_flag & 0x80) != 0 ? Model.CGB : Model.DMG
	}

	em := new(Emulator, allocator)
	em.save_path = save_path
	em.rom_data = data
	em.prefs = Prefs {
		model         = model,
		bootrom       = opts.bootrom,
		dmg_theme     = -1,
		color_correct = true,
		header        = opts.header,
	}

	_emulator_reset(em)
	return em
}

// used when starting without a boot ROM to intialize the registers properly.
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

// Power-cycles the console with the currently loaded ROM and the current prefs.
_emulator_reset :: proc(em: ^Emulator) {
	_cartridge_save(em)
	data := em.rom_data
	save_path := em.save_path
	prefs := em.prefs

	em^ = {}
	em.rom_data = data
	em.save_path = save_path
	em.prefs = prefs

	_cartridge_load_data(em, data)
	_cartridge_load_save(em)

	em.cgb = prefs.model == .CGB && (em.header.cgb & 0x80) != 0
	em.ppu.cgb_mode = em.cgb
	em.ppu.color_correct = prefs.color_correct
	em.ppu.dmg_theme = prefs.dmg_theme
	if em.ppu.dmg_theme < 0 {
		// DMG game on GBC hardware gets a colorized palette
		em.ppu.dmg_theme = prefs.model == .CGB ? DMG_THEME_COLORIZED : DMG_THEME_GREEN
	}
	_ppu_init(&em.ppu)
	_apu_init(&em.apu)

	if prefs.model == .CGB && (em.header.cgb & 0x80) == 0 {
		fmt.println("note: DMG cartridge on GBC hardware, running in compatibility mode")
	}
	if prefs.model == .DMG && em.header.cgb == 0xC0 {
		fmt.println("warning: this cartridge only works on a Game Boy Color")
	}

	// the CGB boot ROM is only used for color carts
	use_boot := prefs.bootrom && (prefs.model == .DMG || em.cgb)
	em.in_boot = use_boot
	if !use_boot do _init_registers(em)
}

_emulator_set_model :: proc(em: ^Emulator, model: Model) {
	em.prefs.model = model
	_emulator_reset(em)
}

_emulator_toggle_model :: proc(em: ^Emulator) {
	_emulator_set_model(em, em.prefs.model == .CGB ? Model.DMG : Model.CGB)
}

_emulator_cycle_dmg_theme :: proc(em: ^Emulator) {
	em.ppu.dmg_theme = (em.ppu.dmg_theme + 1) % len(DMG_THEMES)
	em.prefs.dmg_theme = em.ppu.dmg_theme
	_ppu_refresh_dmg_palettes(&em.ppu)
}

_emulator_toggle_color_correction :: proc(em: ^Emulator) {
	em.ppu.color_correct = !em.ppu.color_correct
	em.prefs.color_correct = em.ppu.color_correct
	_ppu_refresh_cgb_palettes(&em.ppu)
}

_emulator_mode_name :: proc(em: ^Emulator) -> string {
	if em.cgb do return "GBC"
	if em.prefs.model == .CGB do return "GBC (DMG compat)"
	return "DMG"
}

// Returns the elapsed real-time T-cycles (half in CGB double speed).
_tick :: proc(em: ^Emulator, cpu_cycles: u64) -> u64 {
	em.clock.t += cpu_cycles
	old_div := em.timer_counter
	_advance_timer(em, cpu_cycles)
	_apu_div_tick(em, old_div, cpu_cycles)

	if em.serial_active {
		em.serial_timer -= i64(cpu_cycles)
		if em.serial_timer <= 0 {
			// no link partner: 0xFF is shifted in
			em.serial_active = false
			em.serial_data = 0xFF
			em.serial_control &= 0x7F
			em.pending_if |= 0x08
		}
	}

	elapsed := em.double_speed ? cpu_cycles >> 1 : cpu_cycles
	_ppu_step(em, elapsed)
	_apu_step(em, elapsed)
	em.step_elapsed += elapsed
	return elapsed
}

// Runs one CPU instruction. Returns the number of real-time T-cycles that elapsed.
_emulator_step :: proc(em: ^Emulator, file: ^os.File = nil) -> u64 {
	em.step_elapsed = 0
	em.clock.t = 0
	_apply_buffered_if(em)

	switch {
	case em.locked: _tick(em, 4)

	case em.stopped:
		// STOP: CPU and timer are frozen until a button is pressed.
		b := em.joypad.buttons
		if b.a || b.b || b.select || b.start || b.right || b.left || b.up || b.down {
			em.stopped = false
		}
		_apu_step(em, 4)
		em.step_elapsed += 4

	case em.halted:
		_tick(em, 4)
		if _interrupt_pending(em) do em.halted = false

	case em.ime && _interrupt_pending(em): _cpu_interrupt(em)

	case:
		ei_pending := em.ime_scheduled // EI takes effect after the *next* instruction
		_cpu_execute_next(em)
		if ei_pending && em.ime_scheduled {
			em.ime = true
			em.ime_scheduled = false
		}
	}


	// CPU blocked by HDMA (stall ticks can trigger further H-Blank blocks)
	for em.dma_stall > 0 {
		stall := em.dma_stall
		em.dma_stall = 0
		_tick(em, stall)
	}

	_rtc_step(&em.cartridge, em.step_elapsed)
	em.clock.m = em.clock.t / 4
	return em.step_elapsed
}

// Runs until the PPU finishes a frame (entering V-Blank) so the picture never tears.
// With the LCD off, runs one frame's worth of cycles instead.
_emulator_run_frame :: proc(em: ^Emulator) {
	em.ppu.frame_ready = false
	cycles: u64 = 0
	for {
		cycles += _emulator_step(em)
		if em.ppu.frame_ready do break
		if cycles >= CYCLES_PER_FRAME && !em.lcd_control.lcd_and_ppu_enable do break
		if cycles >= 2 * CYCLES_PER_FRAME do break
	}
}
