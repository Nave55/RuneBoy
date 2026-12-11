package emulator

// DMG shade levels (kept for compatibility with older helpers in utils.odin)
Color :: enum u8 {
	WHITE      = 255,
	LIGHT_GRAY = 192,
	DARK_GRAY  = 96,
	BLACK      = 0,
}

ObjectPalette :: enum u8 {
	ZERO, // OBP0
	ONE, // OBP1
}

ObjectAtrributeFlags :: struct {
	priority:    bool, // bit 7, true = BG/Window color ids 1-3 are drawn over this OBJ
	y_flip:      bool, // bit 6
	x_flip:      bool, // bit 5
	dmg_palette: ObjectPalette, // bit 4
	cgb_bank:    bool, // bit 3 (CGB): tile data from VRAM bank 1
	cgb_palette: u8, // bits 0-2 (CGB): OBJ palette 0-7
}

ObjectAttributes :: struct {
	using flags: ObjectAtrributeFlags, // byte 3
	tile:        u8, // byte 2
	x:           i16, // byte 1 (already minus 8 = screen x of left edge)
	y:           i16, // byte 0 (already minus 16 = screen y of top edge)
}

LCDControl :: struct {
	lcd_and_ppu_enable:            bool, // bit 7
	window_tile_map:               bool, // bit 6, 0 - $9800, 1 - $9C00
	window_enable:                 bool, // bit 5
	bg_and_window_tiles:           bool, // bit 4, 0 - $8800 (signed), 1 - $8000
	bg_tile_map:                   bool, // bit 3, 0 - $9800, 1 - $9C00
	obj_size:                      bool, // bit 2, 0 - 8x8, 1 - 8x16
	obj_enable:                    bool, // bit 1
	bg_and_window_enable_priority: bool, // bit 0 (DMG: BG/window on, CGB: BG/window priority)
}

PpuMode :: enum u8 {
	HBLANK,
	VBLANK,
	OAM_ACCESS,
	VRAM_ACCESS,
}

LcdStatus :: struct {
	lyc_int_select:   bool, // bit 6
	mode2_int_select: bool, // bit 5
	mode1_int_select: bool, // bit 4
	mode0_int_select: bool, // bit 3
	lyc_eq_ly:        bool, // bit 2
	ppu_mode:         PpuMode, // bit 1-0
}

LcdRegisters :: struct {
	using stat: LcdStatus,
	ly:         u8,
	lyc:        u8,
}

ScreenInfo :: struct {
	scx: u8, // 0xFF43
	scy: u8, // 0xFF42
	wx:  u8, // 0xFF4B
	wy:  u8, // 0xFF4A
}

Sprites :: struct {
	using obj: ObjectAttributes,
	index:     int,
}

// Output colours are packed RGBA8 (R in the low byte) so the framebuffer can be
// uploaded to a R8G8B8A8 texture without conversion.
DmgTheme :: struct {
	name: string,
	bg:   [4]u32,
	obj0: [4]u32,
	obj1: [4]u32,
}

DMG_THEME_GREEN :: 0
DMG_THEME_GRAY :: 1
DMG_THEME_COLORIZED :: 2
DMG_THEME_SOFT_GRAY :: 3

@(rodata)
DMG_THEMES := [?]DmgTheme {
	{
		name = "Green",
		bg = {0xFFD0F8E0, 0xFF70C088, 0xFF566834, 0xFF201808},
		obj0 = {0xFFD0F8E0, 0xFF70C088, 0xFF566834, 0xFF201808},
		obj1 = {0xFFD0F8E0, 0xFF70C088, 0xFF566834, 0xFF201808},
	},
	{
		name = "Grayscale",
		bg = {0xFFFFFFFF, 0xFFAAAAAA, 0xFF555555, 0xFF000000},
		obj0 = {0xFFFFFFFF, 0xFFAAAAAA, 0xFF555555, 0xFF000000},
		obj1 = {0xFFFFFFFF, 0xFFAAAAAA, 0xFF555555, 0xFF000000},
	},
	{
		name = "Soft Gray",
		bg = {0xFFFFFFFF, 0xFFC0C0C0, 0xFF606060, 0xFF000000},
		obj0 = {0xFFFFFFFF, 0xFFC0C0C0, 0xFF606060, 0xFF000000},
		obj1 = {0xFFFFFFFF, 0xFFC0C0C0, 0xFF606060, 0xFF000000},
	},
	{
		name = "Colorized",
		bg = {0xFFFFFFFF, 0xFF63ADFF, 0xFF003184, 0xFF000000},
		obj0 = {0xFFFFFFFF, 0xFF8484FF, 0xFF3A3A94, 0xFF000000},
		obj1 = {0xFFFFFFFF, 0xFFFFA563, 0xFFFF0000, 0xFF000000},
	},
}

// VRAM, OAM and their decoded forms
PpuMemory :: struct {
	vram:        [2][VRAM_SIZE]u8,
	vram_bank:   u8, // VBK (CGB)
	// tile_set stores the decoded 2-bit colour ids (0..3) for each VRAM bank
	tile_set:    [2][TILE_SET_SIZE]u8,
	oam:         [OAM_SIZE]u8,
	object_data: [NUMBER_OF_OBJECTS]ObjectAttributes,
}

// Mode / line state machine
PpuTiming :: struct {
	mode_clock:           int,
	mode_3_duration:      int,
	line:                 u8,
	window_line:          u8, // internal window line counter
	wy_triggered:         bool, // LY == WY was seen this frame
	lcd_was_on:           bool,
	frame_ready:          bool, // set when the PPU enters V-Blank
	prev_lcd_inter_state: bool,
}

// Per-scanline working buffers, reused every line instead of living on the stack
PpuLineBuffers :: struct {
	sprites:        [10]Sprites, // filled by the OAM scan, highest priority first
	sprite_count:   int,
	bg_ids:         [160]u8, // BG/window colour id 0..3
	bg_pal:         [160]u8, // CGB BG palette number
	bg_prio:        [160]bool, // CGB BG-to-OBJ priority attribute
	sprite_claimed: [160]bool, // the first (highest priority) opaque sprite pixel owns the column
}

DmgPalettes :: struct {
	bgp_raw:   u8,
	obp0_raw:  u8,
	obp1_raw:  u8,
	dmg_theme: int,
	bg_rgba:   [4]u32, // colour id -> output colour, BGP applied
	obp0_rgba: [4]u32,
	obp1_rgba: [4]u32,
}

CgbPalettes :: struct {
	bcps:          u8,
	ocps:          u8,
	bg_pal_ram:    [64]u8,
	obj_pal_ram:   [64]u8,
	cgb_bg_rgba:   [32]u32, // palette * 4 + colour id
	cgb_obj_rgba:  [32]u32,
	color_correct: bool,
}

Hdma :: struct {
	hdma_src:    u16,
	hdma_dst:    u16,
	hdma_len:    u8, // remaining 16-byte blocks minus one
	hdma_active: bool, // H-Blank DMA in progress
}

Ppu :: struct {
	framebuffer:         [FRAME_BUFFER_SIZE]u32, // RGBA8
	using lcd_control:   LCDControl,
	using lcd_registers: LcdRegisters,
	using screen_info:   ScreenInfo,
	using ppu_mem:       PpuMemory,
	using ppu_timing:    PpuTiming,
	using line_buffers:  PpuLineBuffers,
	using dmg_palettes:  DmgPalettes,
	using cgb_palettes:  CgbPalettes,
	using hdma:          Hdma,
	cgb_mode:            bool,
}

_ppu_init :: proc(ppu: ^Ppu) {
	// the CGB boot ROM leaves all palettes white
	for i in 0 ..< 64 {
		ppu.bg_pal_ram[i] = 0xFF
		ppu.obj_pal_ram[i] = 0xFF
	}
	ppu.hdma_len = 0x7F
	_ppu_refresh_dmg_palettes(ppu)
	_ppu_refresh_cgb_palettes(ppu)
}

// Call this when starting WITHOUT the boot rom (from init_registers).
_ppu_init_defaults :: proc(ppu: ^Ppu) {
	_set_lcd_control(&ppu.lcd_control, 0x91)
	ppu.bgp_raw = 0xFC
	ppu.obp0_raw = 0xFF
	ppu.obp1_raw = 0xFF
	_ppu_refresh_dmg_palettes(ppu)
}

_ppu_refresh_dmg_palettes :: proc(ppu: ^Ppu) {
	theme := DMG_THEMES[clamp(ppu.dmg_theme, 0, len(DMG_THEMES) - 1)]
	for i in u8(0) ..< 4 {
		ppu.bg_rgba[i] = theme.bg[(ppu.bgp_raw >> (i * 2)) & 3]
		ppu.obp0_rgba[i] = theme.obj0[(ppu.obp0_raw >> (i * 2)) & 3]
		ppu.obp1_rgba[i] = theme.obj1[(ppu.obp1_raw >> (i * 2)) & 3]
	}
}

// RGB555 -> RGBA8. With correction the colours approximate the washed-out GBC LCD
// (the same formula Gambatte uses); without it the raw values are expanded to 8 bits.
_cgb_color :: proc(lo, hi: u8, correct: bool) -> u32 {
	v := u32(lo) | u32(hi) << 8
	r := v & 0x1F
	g := (v >> 5) & 0x1F
	b := (v >> 10) & 0x1F
	rr, gg, bb: u32
	if correct {
		rr = (r * 13 + g * 2 + b) >> 1
		gg = (g * 3 + b) << 1
		bb = (r * 3 + g * 2 + b * 11) >> 1
	} else {
		rr = (r << 3) | (r >> 2)
		gg = (g << 3) | (g >> 2)
		bb = (b << 3) | (b >> 2)
	}
	return rr | gg << 8 | bb << 16 | 0xFF000000
}

_refresh_cgb_color :: proc(ppu: ^Ppu, obj: bool, entry: int) {
	if obj {
		ppu.cgb_obj_rgba[entry] = _cgb_color(
			ppu.obj_pal_ram[entry * 2],
			ppu.obj_pal_ram[entry * 2 + 1],
			ppu.color_correct,
		)
	} else {
		ppu.cgb_bg_rgba[entry] = _cgb_color(
			ppu.bg_pal_ram[entry * 2],
			ppu.bg_pal_ram[entry * 2 + 1],
			ppu.color_correct,
		)
	}
}

_ppu_refresh_cgb_palettes :: proc(ppu: ^Ppu) {
	for i in 0 ..< 32 {
		_refresh_cgb_color(ppu, false, i)
		_refresh_cgb_color(ppu, true, i)
	}
}

// BCPD / OCPD write with auto-increment
_cgb_palette_write :: proc(ppu: ^Ppu, obj: bool, val: u8) {
	spec := obj ? &ppu.ocps : &ppu.bcps
	idx := int(spec^ & 0x3F)
	if obj {
		ppu.obj_pal_ram[idx] = val
	} else {
		ppu.bg_pal_ram[idx] = val
	}
	_refresh_cgb_color(ppu, obj, idx >> 1)
	if (spec^ & 0x80) != 0 do spec^ = 0x80 | ((spec^ + 1) & 0x3F)
}

_cgb_palette_read :: proc(ppu: ^Ppu, obj: bool) -> u8 {
	if obj do return ppu.obj_pal_ram[ppu.ocps & 0x3F]
	return ppu.bg_pal_ram[ppu.bcps & 0x3F]
}

_set_object_flags :: proc(self: ^ObjectAtrributeFlags, register: u8) {
	self.priority = (register & 0x80) != 0
	self.y_flip = (register & 0x40) != 0
	self.x_flip = (register & 0x20) != 0
	self.dmg_palette = (register & 0x10) != 0 ? ObjectPalette.ONE : ObjectPalette.ZERO
	self.cgb_bank = (register & 0x08) != 0
	self.cgb_palette = register & 0x07
}

_set_lcd_control :: proc(self: ^LCDControl, register: u8) {
	self^ = {
		lcd_and_ppu_enable            = (register & 0x80) != 0,
		window_tile_map               = (register & 0x40) != 0,
		window_enable                 = (register & 0x20) != 0,
		bg_and_window_tiles           = (register & 0x10) != 0,
		bg_tile_map                   = (register & 0x08) != 0,
		obj_size                      = (register & 0x04) != 0,
		obj_enable                    = (register & 0x02) != 0,
		bg_and_window_enable_priority = (register & 0x01) != 0,
	}
}

_read_lcd_control :: proc(self: LCDControl) -> u8 {
	return(
		_bool_to_u8(self.lcd_and_ppu_enable) << 7 |
		_bool_to_u8(self.window_tile_map) << 6 |
		_bool_to_u8(self.window_enable) << 5 |
		_bool_to_u8(self.bg_and_window_tiles) << 4 |
		_bool_to_u8(self.bg_tile_map) << 3 |
		_bool_to_u8(self.obj_size) << 2 |
		_bool_to_u8(self.obj_enable) << 1 |
		_bool_to_u8(self.bg_and_window_enable_priority) \
	)
}

_set_lcd_status :: proc(self: ^LcdStatus, register: u8) {
	self.lyc_int_select = (register & 0x40) != 0
	self.mode2_int_select = (register & 0x20) != 0
	self.mode1_int_select = (register & 0x10) != 0
	self.mode0_int_select = (register & 0x08) != 0
}

_read_lcd_status :: proc(self: LcdStatus) -> u8 {
	return(
		0x80 |
		_bool_to_u8(self.lyc_int_select) << 6 |
		_bool_to_u8(self.mode2_int_select) << 5 |
		_bool_to_u8(self.mode1_int_select) << 4 |
		_bool_to_u8(self.mode0_int_select) << 3 |
		_bool_to_u8(self.lyc_eq_ly) << 2 |
		u8(self.ppu_mode) \
	)
}

// OAM DMA (instant)
_dma_transfer :: proc(self: ^Emulator, value: u8) {
	self.dma_reg = value
	src := u16(value) << 8
	for offset in u16(0) ..< 160 {
		_write_oam(&self.ppu, offset, _read_memory_mmu(self, src + offset))
	}
}

// ------------------------------------------------------------------ CGB HDMA

_hdma_copy_block :: proc(em: ^Emulator) {
	for i in u16(0) ..< 16 {
		v := _read_memory_mmu(em, em.ppu.hdma_src + i)
		dst := (em.ppu.hdma_dst + i) & 0x1FFF
		_write_vram(&em.ppu, em.ppu.vram_bank, dst, v)
	}
	em.ppu.hdma_src += 16
	em.ppu.hdma_dst = (em.ppu.hdma_dst + 16) & 0x1FF0
}

_hdma_write_control :: proc(em: ^Emulator, val: u8) {
	ppu := &em.ppu
	if ppu.hdma_active && (val & 0x80) == 0 {
		// cancel a running H-Blank DMA
		ppu.hdma_active = false
		return
	}

	ppu.hdma_len = val & 0x7F
	if (val & 0x80) != 0 {
		ppu.hdma_active = true
		// if the LCD is off (or already in H-Blank) the first block is copied right away
		if !ppu.lcd_and_ppu_enable do _hdma_hblank_block(em)
		return
	}

	// general purpose DMA: everything at once, CPU halted meanwhile (8 M-cycles per block)
	blocks := u64(ppu.hdma_len) + 1
	for _ in 0 ..< blocks do _hdma_copy_block(em)
	ppu.hdma_len = 0x7F
	em.dma_stall += blocks * 32 * u64(em.double_speed ? 2 : 1)
}

_hdma_read_control :: proc(em: ^Emulator) -> u8 {
	if em.ppu.hdma_active do return em.ppu.hdma_len
	return 0x80 | em.ppu.hdma_len
}

_hdma_hblank_block :: proc(em: ^Emulator) {
	ppu := &em.ppu
	if !ppu.hdma_active do return
	_hdma_copy_block(em)
	em.dma_stall += 32 * u64(em.double_speed ? 2 : 1)
	if ppu.hdma_len == 0 {
		ppu.hdma_active = false
		ppu.hdma_len = 0x7F
	} else {
		ppu.hdma_len -= 1
	}
}

// ------------------------------------------------------------------ VRAM / OAM

_get_pixel_ind :: proc(t_ind, row, col: u16) -> u16 {
	return (t_ind * 64) + (row * 8) + col
}

// Write to vram and re-decode the affected tile row into color ids (0..3)
_write_vram :: proc(self: ^Ppu, bank: u8, index: u16, value: u8) {
	b := bank & 1
	self.vram[b][index] = value

	if index >= 0x1800 do return

	even_index := index & 0xFFFE
	lo := self.vram[b][even_index]
	hi := self.vram[b][even_index + 1]

	tile_index := index / 16
	row_index := (index % 16) / 2

	for col in u16(0) ..< 8 {
		bit := u8(7 - col)
		id := ((lo >> bit) & 1) | (((hi >> bit) & 1) << 1)
		self.tile_set[b][_get_pixel_ind(tile_index, row_index, col)] = id
	}
}

_write_oam :: proc(self: ^Ppu, index: u16, value: u8) {
	self.oam[index] = value

	object_index := index / 4
	if object_index >= NUMBER_OF_OBJECTS do return

	data := &self.object_data[object_index]

	switch index % 4 {
	case 0: data.y = i16(value) - 16
	case 1: data.x = i16(value) - 8
	case 2: data.tile = value
	case: _set_object_flags(&data.flags, value)
	}
}

// ------------------------------------------------------------------ STAT

_update_lcd_status :: proc(em: ^Emulator) {
	em.ly = em.line
	em.lyc_eq_ly = em.line == em.lyc
}

// STAT interrupt is a single line OR'd from all enabled sources; IF fires on rising edge only
_request_stat_if_needed :: proc(em: ^Emulator) {
	lcd_state :=
		(em.lyc_int_select && em.lyc_eq_ly) ||
		(em.ppu_mode == .HBLANK && em.mode0_int_select) ||
		(em.ppu_mode == .VBLANK && em.mode1_int_select) ||
		(em.ppu_mode == .OAM_ACCESS && em.mode2_int_select)

	if lcd_state && !em.prev_lcd_inter_state {
		em.interrupt_request.lcd = true
	}
	em.prev_lcd_inter_state = lcd_state
}

// Call after the CPU changes LYC or STAT so the compare flag / STAT line are updated immediately.
_ppu_refresh_stat :: proc(em: ^Emulator) {
	if !em.lcd_and_ppu_enable do return
	_update_lcd_status(em)
	_request_stat_if_needed(em)
}

// ------------------------------------------------------------------ rendering

// OAM scan, done once per line at the end of mode 2: pick the first 10 sprites that overlap the
// line, then order them highest priority first.
// DMG: lower X wins, ties go to the lower OAM index. CGB: OAM index only.
_oam_scan :: proc(ppu: ^Ppu) {
	ppu.sprite_count = 0

	height := ppu.obj_size ? 16 : 8
	line := int(ppu.line)
	count := 0

	for oam_index in 0 ..< NUMBER_OF_OBJECTS {
		obj := ppu.object_data[oam_index]
		top := int(obj.y)
		if line < top || line >= top + height do continue
		ppu.sprites[count] = {
			obj   = obj,
			index = oam_index,
		}
		count += 1
		if count == 10 do break
	}

	if !ppu.cgb_mode {
		// stable insertion sort by X (OAM order is kept for equal X)
		for i in 1 ..< count {
			current := ppu.sprites[i]
			j := i
			for j > 0 && current.obj.x < ppu.sprites[j - 1].obj.x {
				ppu.sprites[j] = ppu.sprites[j - 1]
				j -= 1
			}
			ppu.sprites[j] = current
		}
	}

	ppu.sprite_count = count
}

_mode_3_timing :: proc(ppu: ^Ppu) -> int {
	return 172 + int(ppu.scx & 7) + ppu.sprite_count * 6
}

// Tile number from a BG/window map -> index into tile_set.
// $8000 mode: unsigned from tile 0. $8800 mode: signed, with 0 at $9000 (= tile 256).
_resolve_tile_index :: proc(unsigned_mode: bool, n: u8) -> u16 {
	if unsigned_mode do return u16(n)
	return u16(256 + int(i8(n)))
}

// Renders up to 8 pixels of one BG/window tile starting at screen x. Returns pixels written.
_tile_span :: proc(ppu: ^Ppu, map_addr: int, tile_y, fine_x, x: int) -> int {
	tile_number := ppu.vram[0][map_addr]
	ti := int(_resolve_tile_index(ppu.bg_and_window_tiles, tile_number))

	bank := 0
	row := tile_y
	xflip := false
	pal: u8 = 0
	prio := false
	if ppu.cgb_mode {
		attr := ppu.vram[1][map_addr]
		pal = attr & 0x07
		bank = int((attr >> 3) & 1)
		xflip = (attr & 0x20) != 0
		if (attr & 0x40) != 0 do row = 7 - tile_y
		prio = (attr & 0x80) != 0
	}

	n := min(8 - fine_x, 160 - x)
	base := ti * 64 + row * 8
	for i in 0 ..< n {
		col := fine_x + i
		if xflip do col = 7 - col
		ppu.bg_ids[x + i] = ppu.tile_set[bank][base + col]
		ppu.bg_pal[x + i] = pal
		ppu.bg_prio[x + i] = prio
	}
	return n
}

_scanline :: proc(ppu: ^Ppu, line: u8) {
	y := int(line)
	fb := y * 160
	cgb := ppu.cgb_mode

	if y == int(ppu.wy) do ppu.wy_triggered = true

	// --- BG + Window ---
	// DMG: LCDC bit 0 blanks both. CGB: they are always drawn (bit 0 only affects priority).
	bg_on := cgb || ppu.bg_and_window_enable_priority
	if bg_on {
		map_base := ppu.bg_tile_map ? 0x1C00 : 0x1800
		bg_y := (y + int(ppu.scy)) & 0xFF
		row_map := map_base + (bg_y >> 3) * 32
		scx := int(ppu.scx)

		x := 0
		for x < 160 {
			bg_x := (x + scx) & 0xFF
			x += _tile_span(ppu, row_map + (bg_x >> 3), bg_y & 7, bg_x & 7, x)
		}

		if ppu.window_enable && ppu.wy_triggered && ppu.wx <= 166 {
			win_start := int(ppu.wx) - 7
			win_map := ppu.window_tile_map ? 0x1C00 : 0x1800
			win_y := int(ppu.window_line)
			win_row_map := win_map + (win_y >> 3) * 32

			wx_pos := max(win_start, 0)
			for wx_pos < 160 {
				wpx := wx_pos - win_start
				wx_pos += _tile_span(ppu, win_row_map + (wpx >> 3), win_y & 7, wpx & 7, wx_pos)
			}

			ppu.window_line += 1
		}
	}

	if cgb {
		for x in 0 ..< 160 {
			ppu.framebuffer[fb + x] = ppu.cgb_bg_rgba[int(ppu.bg_pal[x]) * 4 + int(ppu.bg_ids[x])]
		}
	} else if bg_on {
		for x in 0 ..< 160 do ppu.framebuffer[fb + x] = ppu.bg_rgba[ppu.bg_ids[x]]
	} else {
		// DMG with BG off: blank line, and colour id 0 everywhere so sprites always show
		ppu.bg_ids = {}
		white := DMG_THEMES[ppu.dmg_theme].bg[0]
		for x in 0 ..< 160 do ppu.framebuffer[fb + x] = white
	}

	// --- Sprites (list prepared by _oam_scan, highest priority first) ---
	if !ppu.obj_enable || ppu.sprite_count == 0 do return

	height := ppu.obj_size ? 16 : 8
	ppu.sprite_claimed = {}

	for i in 0 ..< ppu.sprite_count {
		s := ppu.sprites[i]
		sx := int(s.obj.x)
		if sx <= -8 || sx >= 160 do continue // fully off-screen

		sprite_line := y - int(s.obj.y)
		// LCDC.2 may have changed since the OAM scan; a negative row would index tile_set out of bounds
		if sprite_line < 0 || sprite_line >= height do continue
		if s.obj.y_flip do sprite_line = height - 1 - sprite_line

		tile_index := int(s.obj.tile)
		if height == 16 {
			tile_index &= 0xFE
			if sprite_line >= 8 {
				tile_index += 1
				sprite_line -= 8
			}
		}

		bank := (cgb && s.obj.cgb_bank) ? 1 : 0
		row_base := tile_index * 64 + sprite_line * 8

		for px in 0 ..< 8 {
			screen_x := sx + px
			if screen_x < 0 || screen_x >= 160 || ppu.sprite_claimed[screen_x] do continue

			tile_px := s.obj.x_flip ? 7 - px : px
			id := ppu.tile_set[bank][row_base + tile_px]
			if id == 0 do continue // transparent
			ppu.sprite_claimed[screen_x] = true

			bg_id := ppu.bg_ids[screen_x]
			if cgb {
				// LCDC bit 0 clear: sprites always on top
				if ppu.bg_and_window_enable_priority &&
				   bg_id != 0 &&
				   (ppu.bg_prio[screen_x] || s.obj.priority) {
					continue
				}
				ppu.framebuffer[fb + screen_x] =
					ppu.cgb_obj_rgba[int(s.obj.cgb_palette) * 4 + int(id)]
			} else {
				if s.obj.priority && bg_id != 0 do continue
				ppu.framebuffer[fb + screen_x] =
					s.obj.dmg_palette == .ONE ? ppu.obp1_rgba[id] : ppu.obp0_rgba[id]
			}
		}
	}
}

// odinfmt: disable
_ppu_step :: proc(em: ^Emulator, ticks: u64) {
	// LCD off: LY=0, mode 0, nothing runs
	if !em.lcd_and_ppu_enable {
		em.line = 0
		em.mode_clock = 0
		em.window_line = 0
		em.wy_triggered = false
		em.prev_lcd_inter_state = false
		em.lcd_was_on = false
		em.ppu_mode = .HBLANK
		_update_lcd_status(em)
		return
	}

	// LCD just turned on: start a fresh frame
	if !em.lcd_was_on {
		em.lcd_was_on = true
		em.line = 0
		em.mode_clock = 0
		em.window_line = 0
		em.wy_triggered = false
		em.ppu_mode = .OAM_ACCESS
		_update_lcd_status(em)
		_request_stat_if_needed(em)
	}

	remaining := int(ticks)

	for remaining > 0 {
		switch em.ppu_mode {
		case .OAM_ACCESS:
			needed := 80 - em.mode_clock
			if remaining < needed {
				em.mode_clock += remaining
				return
			}
			remaining -= needed
			em.mode_clock = 0
			_oam_scan(&em.ppu)
			em.mode_3_duration = _mode_3_timing(&em.ppu)
			em.ppu_mode = .VRAM_ACCESS
			_update_lcd_status(em)
			_request_stat_if_needed(em)

		case .VRAM_ACCESS:
			needed := em.mode_3_duration - em.mode_clock
			if remaining < needed {
				em.mode_clock += remaining
				return
			}
			remaining -= needed
			em.mode_clock = 0
			_scanline(&em.ppu, em.line)
			em.ppu_mode = .HBLANK
			_update_lcd_status(em)
			_request_stat_if_needed(em)
			if em.cgb && em.ppu.hdma_active do _hdma_hblank_block(em)

		case .HBLANK:
			needed := (456 - 80 - em.mode_3_duration) - em.mode_clock
			if remaining < needed {
				em.mode_clock += remaining
				return
			}
			remaining -= needed
			em.mode_clock = 0
			em.line += 1

			if em.line == 144 {
				em.ppu_mode = .VBLANK
				em.interrupt_request.vblank = true
				em.ppu.frame_ready = true
			} else {
				em.ppu_mode = .OAM_ACCESS
			}
			_update_lcd_status(em)
			_request_stat_if_needed(em)

		case .VBLANK:
			needed := 456 - em.mode_clock
			if remaining < needed {
				em.mode_clock += remaining
				return
			}
			remaining -= needed
			em.mode_clock = 0
			em.line += 1

			if em.line > 153 {
				em.line = 0
				em.window_line = 0
				em.wy_triggered = false
				em.ppu_mode = .OAM_ACCESS
			}
			_update_lcd_status(em)
			_request_stat_if_needed(em)
		}
	}
}
// odinfmt: enable
