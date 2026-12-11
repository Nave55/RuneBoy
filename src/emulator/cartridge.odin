package emulator

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import sc "core:strconv"
import "core:strings"
import "core:time"

MbcType :: enum {
	NONE,
	MBC1,
	MBC2,
	MBC3,
	MBC5,
}

MbcState :: struct {
	rom_bank:     u16,
	ram_bank:     u8,
	ram_enable:   bool,
	banking_mode: u8,
}

// MBC3 real-time clock. Register order matches the RAM bank numbers 0x08..0x0C:
// seconds, minutes, hours, day low, day high (bit 0 = day bit 8, bit 6 = halt, bit 7 = day carry).
RTC_REGS :: 5
RTC_SAVE_SIZE :: 48 // BGB / VBA-M layout: 5 live u32, 5 latched u32, u64 unix time

@(rodata)
RTC_WRITE_MASK := [RTC_REGS]u8{0x3F, 0x3F, 0x1F, 0xFF, 0xC1}

Rtc :: struct {
	regs:       [RTC_REGS]u8, // the running clock
	latched:    [RTC_REGS]u8, // what the game reads, copied from regs by the latch sequence
	latch_prev: u8, // last value written to 0x6000-0x7FFF (latching needs 0x00 then 0x01)
	sub:        u32, // T-cycles into the current second
}

Cartride :: struct {
	rom_0:       [ROM_0_SIZE]u8, // Non-switchable / bank 0 ROM (0x0000-0x3FFF)
	rom_x:       [ROM_X_SIZE]u8, // Switchable ROM bank 1 (0x4000-0x7FFF)
	sram:        [SRAM_MAX]u8, // External cartridge RAM (all banks)
	banks:       []u8, // Banks 2..N
	header:      Header,
	mbc_state:   MbcState,
	mbc_type:    MbcType,
	rtc:         Rtc,
	has_rtc:     bool,
	has_battery: bool,
	sram_dirty:  bool, // RAM or clock changed since the last save
	save_loaded: bool, // the .sav has been read; nothing is written before this
}

Header :: struct {
	title:     string,
	lic_code:  u8,
	cgb:       u8,
	cart_type: u8,
	rom_size:  u8,
	ram_size:  u8,
	dest_code: u8,
	checksum:  u8,
	valid:     bool,
}

@(rodata)
_LicenseCode := [?]string {
	0x00 = "None",
	0x01 = "Nintendo R&D1",
	0x08 = "Capcom",
	0x13 = "Electronic Arts",
	0x18 = "Hudson Soft",
	0x19 = "b-ai",
	0x20 = "kss",
	0x22 = "pow",
	0x24 = "PCM Complete",
	0x25 = "san-x",
	0x28 = "Kemco Japan",
	0x29 = "seta",
	0x30 = "Viacom",
	0x31 = "Nintendo",
	0x32 = "Bandai",
	0x33 = "Ocean/Acclaim",
	0x34 = "Konami",
	0x35 = "Hector",
	0x37 = "Taito",
	0x38 = "Hudson",
	0x39 = "Banpresto",
	0x41 = "Ubi Soft",
	0x42 = "Atlus",
	0x44 = "Malibu",
	0x46 = "angel",
	0x47 = "Bullet-Proof",
	0x49 = "irem",
	0x50 = "Absolute",
	0x51 = "Acclaim",
	0x52 = "Activision",
	0x53 = "American sammy",
	0x54 = "Konami",
	0x55 = "Hi tech entertainment",
	0x56 = "LJN",
	0x57 = "Matchbox",
	0x58 = "Mattel",
	0x59 = "Milton Bradley",
	0x60 = "Titus",
	0x61 = "Virgin",
	0x64 = "LucasArts",
	0x67 = "Ocean",
	0x69 = "Electronic Arts",
	0x70 = "Infogrames",
	0x71 = "Interplay",
	0x72 = "Broderbund",
	0x73 = "sculptured",
	0x75 = "sci",
	0x78 = "THQ",
	0x79 = "Accolade",
	0x80 = "misawa",
	0x83 = "lozc",
	0x86 = "Tokuma Shoten Intermedia",
	0x87 = "Tsukuda Original",
	0x91 = "Chunsoft",
	0x92 = "Video system",
	0x93 = "Ocean/Acclaim",
	0x95 = "Varie",
	0x96 = "Yonezawa/s'pal",
	0x97 = "Kaneko",
	0x99 = "Pack in soft",
	0xA4 = "Konami (Yu-Gi-Oh!)",
}

@(rodata)
_CartType := [?]string {
	0x00 = "ROM ONLY",
	0x01 = "MBC1",
	0x02 = "MBC1+RAM",
	0x03 = "MBC1+RAM+BATTERY",
	0x05 = "MBC2",
	0x06 = "MBC2+BATTERY",
	0x08 = "ROM+RAM",
	0x09 = "ROM+RAM+BATTERY",
	0x0B = "MMM01",
	0x0C = "MMM01+RAM",
	0x0D = "MMM01+RAM+BATTERY",
	0x0F = "MBC3+TIMER+BATTERY",
	0x10 = "MBC3+TIMER+RAM+BATTERY",
	0x11 = "MBC3",
	0x12 = "MBC3+RAM",
	0x13 = "MBC3+RAM+BATTERY",
	0x19 = "MBC5",
	0x1A = "MBC5+RAM",
	0x1B = "MBC5+RAM+BATTERY",
	0x1C = "MBC5+RUMBLE",
	0x1D = "MBC5+RUMBLE+RAM",
	0x1E = "MBC5+RUMBLE+RAM+BATTERY",
	0x20 = "MBC6",
	0x22 = "MBC7+SENSOR+RUMBLE+RAM+BATTERY",
	0xFC = "POCKET CAMERA",
	0xFD = "BANDAI TAMA5",
	0xFE = "HuC3",
	0xFF = "HuC1+RAM+BATTERY",
}

@(rodata)
_RomSize := [?]string {
	0x00 = "32KB (no banking)",
	0x01 = "64KB (4 banks)",
	0x02 = "128KB (8 banks)",
	0x03 = "256KB (16 banks)",
	0x04 = "512KB (32 banks)",
	0x05 = "1MB (64 banks)",
	0x06 = "2MB (128 banks)",
	0x07 = "4MB (256 banks)",
	0x08 = "8MB (512 banks)",
	0x52 = "1.1MB (72 banks)",
	0x53 = "1.2MB (80 banks)",
	0x54 = "1.5MB (96 banks)",
}

@(rodata)
_Ram_Size := [?]string {
	0x00 = "None",
	0x01 = "Unused",
	0x02 = "8KB (1 bank)",
	0x03 = "32KB (4 banks of 8KB each)",
	0x04 = "128KB (16 banks of 8KB each)",
	0x05 = "64KB (8 banks of 8KB each)",
}

_rom_bank_count :: proc(cart: ^Cartride) -> int {
	count := 2 + (len(cart.banks) + 0x3FFF) / 0x4000
	return max(count, 2)
}

_read_bank :: proc(cart: ^Cartride, bank: int, offset: int) -> u8 {
	if offset < 0 || offset >= 0x4000 do return 0xFF

	count := _rom_bank_count(cart)
	b := bank % count
	if b == 0 do return cart.rom_0[offset]
	if b == 1 do return cart.rom_x[offset]

	idx := (b - 2) * 0x4000 + offset
	if idx < 0 || idx >= len(cart.banks) do return 0xFF
	return cart.banks[idx]
}

// ROM reads in the 0x0000-0x7FFF range.
// Bank 0 lives in rom_0, bank 1 in rom_x, and all later banks are stored in banks.
_read_rom :: proc(em: ^Emulator, addr: u16) -> u8 {
	cart := &em.cartridge
	st := &cart.mbc_state

	if addr < 0x4000 {
		if cart.mbc_type == .MBC1 && st.banking_mode == 1 {
			bank := int(st.rom_bank) & 0x60
			return _read_bank(cart, bank, int(addr))
		}
		return cart.rom_0[int(addr)]
	}

	offset := int(addr - 0x4000)

	switch cart.mbc_type {
	case .NONE: return cart.rom_x[offset]

	case .MBC1:
		bank := int(st.rom_bank) & 0x1F
		if bank == 0 do bank = 1
		if st.banking_mode == 0 {
			bank |= int(st.rom_bank) & 0x60
		}
		return _read_bank(cart, bank, offset)

	case .MBC2:
		bank := int(st.rom_bank) & 0x0F
		if bank == 0 do bank = 1
		return _read_bank(cart, bank, offset)

	case .MBC3:
		bank := int(st.rom_bank) & 0x7F
		if bank == 0 do bank = 1
		return _read_bank(cart, bank, offset)

	case .MBC5: return _read_bank(cart, int(st.rom_bank) & 0x1FF, offset)
	}

	return 0xFF
}

_write_rom :: proc(em: ^Emulator, addr: u16, val: u8) {
	cart := &em.cartridge
	st := &cart.mbc_state

	switch cart.mbc_type {
	case .NONE: return

	case .MBC1: switch {
			case addr >= 0x0000 && addr <= 0x1FFF: _set_ram_enable(em, (val & 0x0F) == 0x0A)
			case addr >= 0x2000 && addr <= 0x3FFF:
				low := u16(val & 0x1F)
				if low == 0 do low = 1
				st.rom_bank = (st.rom_bank & 0x60) | low
			case addr >= 0x4000 && addr <= 0x5FFF:
				upper := val & 0x03
				st.ram_bank = upper
				st.rom_bank = (st.rom_bank & 0x1F) | (u16(upper) << 5)
			case addr >= 0x6000 && addr <= 0x7FFF: st.banking_mode = val & 0x01
			}

	case .MBC2: switch {
			case addr <= 0x3FFF && (addr & 0x0100) == 0: _set_ram_enable(em, (val & 0x0F) == 0x0A)
			case addr <= 0x3FFF && (addr & 0x0100) != 0:
				bank := u16(val & 0x0F)
				if bank == 0 do bank = 1
				st.rom_bank = bank
			}

	case .MBC3: switch {
			case addr >= 0x0000 && addr <= 0x1FFF: _set_ram_enable(em, (val & 0x0F) == 0x0A)
			case addr >= 0x2000 && addr <= 0x3FFF:
				bank := u16(val & 0x7F)
				if bank == 0 do bank = 1
				st.rom_bank = bank
			case addr >= 0x4000 && addr <= 0x5FFF: st.ram_bank = val
			case addr >= 0x6000 && addr <= 0x7FFF:
				// latch: writing 0x00 then 0x01 copies the running clock into the readable registers
				if cart.has_rtc && cart.rtc.latch_prev == 0x00 && val == 0x01 {
					cart.rtc.latched = cart.rtc.regs
				}
				cart.rtc.latch_prev = val
			}

	case .MBC5: switch {
			case addr >= 0x0000 && addr <= 0x1FFF: _set_ram_enable(em, (val & 0x0F) == 0x0A)
			case addr >= 0x2000 && addr <= 0x2FFF: st.rom_bank = (st.rom_bank & 0x100) | u16(val)
			case addr >= 0x3000 && addr <= 0x3FFF:
				st.rom_bank = (st.rom_bank & 0x0FF) | (u16(val & 0x01) << 8)
			case addr >= 0x4000 && addr <= 0x5FFF:
				if cart.header.cart_type >= 0x1C && cart.header.cart_type <= 0x1E {
						st.ram_bank = val & 0x07
					}
					else {
						st.ram_bank = val & 0x0F
					}
			}
	}
}

_cartridge_has_ram :: proc(cart: ^Cartride) -> bool {
	switch cart.header.cart_type {
	case 0x02, 0x03, 0x08, 0x09, 0x10, 0x12, 0x13, 0x1A, 0x1B, 0x1D, 0x1E: return true
	}
	return false
}

_cartridge_ram_capacity :: proc(cart: ^Cartride) -> int {
	requested := 0
	switch cart.header.ram_size {
	case 0x01: requested = 0x0800
	case 0x02: requested = 0x2000
	case 0x03: requested = 0x8000
	case 0x04: requested = 0x20000
	case 0x05: requested = 0x10000
	case: return 0
	}
	return min(requested, len(cart.sram))
}

_read_cartridge_ram :: proc(em: ^Emulator, addr: u16) -> u8 {
	cart := &em.cartridge
	st := &cart.mbc_state

	if cart.mbc_type == .MBC2 {
		if !st.ram_enable do return 0xFF
		idx := (int(addr - 0xA000)) & 0x01FF
		if idx >= len(cart.sram) do return 0xFF
		return 0xF0 | (cart.sram[idx] & 0x0F)
	}

	if cart.mbc_type != .NONE && !st.ram_enable do return 0xFF

	// MBC3 banks 0x08-0x0C select the clock registers instead of RAM
	if cart.mbc_type == .MBC3 && st.ram_bank >= 0x08 {
		if !cart.has_rtc || st.ram_bank > 0x0C do return 0xFF
		return cart.rtc.latched[st.ram_bank - 0x08]
	}

	if !_cartridge_has_ram(cart) do return 0xFF

	ram_capacity := _cartridge_ram_capacity(cart)
	if ram_capacity == 0 do return 0xFF

	bank := 0
	switch cart.mbc_type {
	case .NONE: bank = 0
	case .MBC1: if st.banking_mode == 1 do bank = int(st.ram_bank & 0x03)
	case .MBC2: bank = 0 // MBC2's 512-byte RAM is handled above.
	case .MBC3:
		if st.ram_bank > 3 do return 0xFF // RTC registers are not implemented.
		bank = int(st.ram_bank)
	case .MBC5: bank = int(st.ram_bank)
	}

	bank_count := (ram_capacity + 0x1FFF) / 0x2000
	if bank >= bank_count do return 0xFF

	bank_size := 0x2000
	if cart.header.ram_size == 0x01 do bank_size = 0x0800
	offset := int(addr - 0xA000)
	if bank_size == 0x0800 do offset &= 0x07FF
	idx := bank * bank_size + offset
	if idx < 0 || idx >= ram_capacity do return 0xFF
	return cart.sram[idx]
}

_write_cartridge_ram :: proc(em: ^Emulator, addr: u16, val: u8) {
	cart := &em.cartridge
	st := &cart.mbc_state

	if cart.mbc_type == .MBC2 {
		if !st.ram_enable do return
		idx := (int(addr - 0xA000)) & 0x01FF
		if idx < len(cart.sram) {
			cart.sram[idx] = val & 0x0F
			cart.sram_dirty = true
		}
		return
	}

	if cart.mbc_type != .NONE && !st.ram_enable do return

	if cart.mbc_type == .MBC3 && st.ram_bank >= 0x08 {
		if !cart.has_rtc || st.ram_bank > 0x0C do return
		i := st.ram_bank - 0x08
		v := val & RTC_WRITE_MASK[i]
		cart.rtc.regs[i] = v
		cart.rtc.latched[i] = v // reads show the new value straight away
		if i == 0 do cart.rtc.sub = 0 // writing seconds restarts the current second
		cart.sram_dirty = true
		return
	}

	if !_cartridge_has_ram(cart) do return

	ram_capacity := _cartridge_ram_capacity(cart)
	if ram_capacity == 0 do return

	bank := 0
	switch cart.mbc_type {
	case .NONE: bank = 0
	case .MBC1: if st.banking_mode == 1 do bank = int(st.ram_bank & 0x03)
	case .MBC2: bank = 0 // MBC2's 512-byte RAM is handled above.
	case .MBC3:
		if st.ram_bank > 3 do return // RTC registers are not implemented.
		bank = int(st.ram_bank)
	case .MBC5: bank = int(st.ram_bank)
	}

	bank_count := (ram_capacity + 0x1FFF) / 0x2000
	if bank >= bank_count do return

	bank_size := 0x2000
	if cart.header.ram_size == 0x01 do bank_size = 0x0800
	offset := int(addr - 0xA000)
	if bank_size == 0x0800 do offset &= 0x07FF
	idx := bank * bank_size + offset
	if idx < 0 || idx >= ram_capacity do return
	cart.sram[idx] = val
	cart.sram_dirty = true
}

_get_title :: proc(self: ^Cartride) -> string {
	// CGB carts reuse 0x143 as the CGB flag, so the title is at most 15 characters there
	end := (self.rom_0[0x143] & 0x80) != 0 ? 0x143 : 0x144
	n := 0
	for 0x134 + n < end && self.rom_0[0x134 + n] != 0 do n += 1
	if n == 0 do return "Unknown"
	return strings.trim_space(string(self.rom_0[0x134:0x134 + n]))
}

_get_licence_code :: proc(self: ^Cartride) -> u8 {
	if self.rom_0[0x14B] != 0x33 {
		return self.rom_0[0x14B]
	}

	// New licensee code is 2 ASCII characters at 0x144..0x145 (e.g., "01", "A4")
	code := string(self.rom_0[0x144:0x146])
	if val, ok := sc.parse_uint(code, 16); ok && val <= 0xFF {
		return u8(val)
	}
	return 0x00
}

_get_cgb_flag :: proc(self: ^Cartride) -> u8 {
	return self.rom_0[0x143]
}

_get_cart_type :: proc(self: ^Cartride) -> u8 {
	return self.rom_0[0x147]
}

_get_rom_size :: proc(self: ^Cartride) -> u8 {
	return self.rom_0[0x148]
}

_get_ram_size :: proc(self: ^Cartride) -> u8 {
	return self.rom_0[0x149]
}

_get_dest_code :: proc(self: ^Cartride) -> u8 {
	return self.rom_0[0x14A]
}

_get_check_sum :: proc(self: ^Cartride) -> u8 {
	return self.rom_0[0x14D]
}

_check_check_sum :: proc(self: ^Cartride) -> bool {
	sum := u16(0)
	for i in 0x134 ..= 0x14C {
		sum = sum - u16(self.rom_0[i]) - 1
	}

	return u8(sum & 0xFF) == self.header.checksum
}

_cgb_mode :: proc(val: u8) -> string {
	if val == 0x80 {
		return "Supports CGB functions and monochrome gameboys"
	} else if val == 0xC0 {
		return "Works on CGB only"
	} else {
		return "Does not support CGB functions"
	}
}

_dest_code :: proc(val: u8) -> string {
	if val == 0x00 {
		return "Japan (and possibly overseas)"
	} else if val == 0x01 {
		return "Overseas only"
	} else {
		return "Unknown"
	}
}

_set_cart_header :: proc(self: ^Emulator) {
	cart := &self.cartridge
	cart.header.title = _get_title(cart)
	cart.header.lic_code = _get_licence_code(cart)
	cart.header.cgb = _get_cgb_flag(cart)
	cart.header.cart_type = _get_cart_type(cart)
	cart.header.rom_size = _get_rom_size(cart)
	cart.header.ram_size = _get_ram_size(cart)
	cart.header.dest_code = _get_dest_code(cart)
	cart.header.checksum = _get_check_sum(cart)
	cart.header.valid = _check_check_sum(cart)
}

_lookup :: proc(table: []string, i: u8) -> string {
	if int(i) >= len(table) || table[i] == "" do return "Unknown"
	return table[i]
}

_read_header :: proc(self: ^Emulator) {
	header := &self.cartridge.header

	fmt.println("HEADER INFO:")
	fmt.printfln("  TITLE:     %v", header.title)
	fmt.printfln("  LIC CODE:  %v", _lookup(_LicenseCode[:], header.lic_code))
	fmt.printfln("  CGB CODE:  %v", _cgb_mode(header.cgb))
	fmt.printfln("  CART TYPE: %v", _lookup(_CartType[:], header.cart_type))
	fmt.printfln("  ROM SIZE:  %v", _lookup(_RomSize[:], header.rom_size))
	fmt.printfln("  RAM SIZE:  %v", _lookup(_Ram_Size[:], header.ram_size))
	fmt.printfln("  DEST CODE: %v", _dest_code(header.dest_code))
	fmt.printfln("  CHECKSUM:  0x%02X (%v)", header.checksum, header.valid ? "Valid" : "Invalid")
}

_set_cart_type :: proc(self: ^Emulator) {
	cart := &self.cartridge
	switch cart.header.cart_type {
	case 0x01, 0x02, 0x03: cart.mbc_type = .MBC1
	case 0x05, 0x06: cart.mbc_type = .MBC2
	case 0x0F, 0x10, 0x11, 0x12, 0x13: cart.mbc_type = .MBC3
	case 0x19, 0x1A, 0x1B, 0x1C, 0x1D, 0x1E: cart.mbc_type = .MBC5
	case: cart.mbc_type = .NONE
	}

	switch cart.header.cart_type {
	case 0x03, 0x06, 0x09, 0x0F, 0x10, 0x13, 0x1B, 0x1E: cart.has_battery = true
	}
	cart.has_rtc = cart.header.cart_type == 0x0F || cart.header.cart_type == 0x10
}

// Reads a ROM from `path`, or from "roms/<path>" when `path` itself does not exist.
// Also returns the battery save path: a "saves" folder beside the ROM's folder, so
// ".../roms/crystal.gbc" saves to ".../saves/crystal.sav".
_load_rom_file :: proc(path: string, allocator: mem.Allocator) -> (data: []u8, save_path: string) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	full := path
	if !os.exists(full) do full = fmt.tprintf("roms/%v", path)

	err: os.Error
	data, err = os.read_entire_file_from_path(full, allocator)
	if err != nil {
		fmt.eprintfln("failed to read rom '%v': %v", full, err)
		os.exit(1)
	}
	if len(data) < 0x150 {
		fmt.eprintfln("'%v' is too small to be a Game Boy rom", full)
		os.exit(1)
	}

	// split "<parent>/<rom dir>/<name>.<ext>"
	sep := strings.last_index_any(full, "/\\")
	rom_dir := sep >= 0 ? full[:sep] : ""
	name := full[sep + 1:]
	if dot := strings.last_index_byte(name, '.'); dot > 0 do name = name[:dot]

	parent := "" // keeps its trailing separator; empty means the working directory
	if p := strings.last_index_any(rom_dir, "/\\"); p >= 0 do parent = rom_dir[:p + 1]

	save_path = strings.concatenate({parent, "saves/", name, ".sav"}, allocator)
	return
}

// Loads first 16KB into rom_0, next 16KB into rom_x, and remaining banks into `banks`.
_cartridge_load_data :: proc(self: ^Emulator, data: []u8) {
	cart := &self.cartridge
	for i in 0 ..< ROM_0_SIZE do cart.rom_0[i] = 0xFF
	for i in 0 ..< ROM_X_SIZE do cart.rom_x[i] = 0xFF

	rom_0_len := min(len(data), ROM_0_SIZE)
	if rom_0_len > 0 {
		copy_slice(cart.rom_0[:rom_0_len], data[:rom_0_len])
	}

	rom_x_start := ROM_0_SIZE
	if len(data) > rom_x_start {
		rom_x_len := min(len(data) - rom_x_start, ROM_X_SIZE)
		copy_slice(cart.rom_x[:rom_x_len], data[rom_x_start:rom_x_start + rom_x_len])
	}

	banks_start := ROM_0_SIZE + ROM_X_SIZE
	if len(data) > banks_start {
		cart.banks = data[banks_start:]
	} else {
		cart.banks = nil
	}

	_set_cart_header(self)
	_set_cart_type(self)
	cart.mbc_state = MbcState {
		rom_bank     = 1,
		ram_bank     = 0,
		ram_enable   = false,
		banking_mode = 0,
	}
}

// battery saves

// Games disable cartridge RAM once they finish writing to it, so that is when the .sav is written.
_set_ram_enable :: proc(em: ^Emulator, enable: bool) {
	cart := &em.cartridge
	was := cart.mbc_state.ram_enable
	cart.mbc_state.ram_enable = enable
	if was && !enable && cart.sram_dirty do cartridge_save(em)
}

// Bytes of cartridge RAM that go in the .sav (MBC2's 512 x 4-bit RAM is stored as 512 bytes).
_save_ram_size :: proc(cart: ^Cartride) -> int {
	if cart.mbc_type == .MBC2 do return 0x200
	if !_cartridge_has_ram(cart) do return 0
	return _cartridge_ram_capacity(cart)
}

// Writes cartridge RAM (and the clock, for MBC3+TIMER) to the .sav in the saves folder.
// Layout: RAM, then for RTC carts 48 bytes in the BGB / VBA-M format, so saves move between emulators.
cartridge_save :: proc(em: ^Emulator) {
	cart := &em.cartridge
	if !cart.save_loaded || !cart.has_battery || em.save_path == "" do return

	ram_len := _save_ram_size(cart)
	size := ram_len + (cart.has_rtc ? RTC_SAVE_SIZE : 0)
	if size == 0 do return

	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	buf := make([]u8, size, context.temp_allocator)
	copy(buf, cart.sram[:ram_len])

	if cart.has_rtc {
		out := buf[ram_len:]
		for i in 0 ..< RTC_REGS {
			_put_u32le(out[i * 4:], u32(cart.rtc.regs[i]))
			_put_u32le(out[(RTC_REGS + i) * 4:], u32(cart.rtc.latched[i]))
		}
		now := u64(time.time_to_unix(time.now()))
		_put_u32le(out[40:], u32(now))
		_put_u32le(out[44:], u32(now >> 32))
	}

	// create the saves folder on the first save, so games without a battery never make one
	if sep := strings.last_index_any(em.save_path, "/\\"); sep > 0 {
		dir := em.save_path[:sep]
		if !os.exists(dir) do _ = os.make_directory(dir)
	}

	if err := os.write_entire_file(em.save_path, buf); err != nil {
		fmt.eprintfln("warning: could not write save '%v': %v", em.save_path, err)
		return
	}
	cart.sram_dirty = false
}

// Loads the .sav, if there is one. Call after _cartridge_load_data.
_cartridge_load_save :: proc(em: ^Emulator) {
	cart := &em.cartridge
	cart.save_loaded = true
	if !cart.has_battery || em.save_path == "" || !os.exists(em.save_path) do return

	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	data, err := os.read_entire_file_from_path(em.save_path, context.temp_allocator)
	if err != nil {
		fmt.eprintfln("warning: could not read save '%v': %v", em.save_path, err)
		cart.save_loaded = false // never overwrite a save we could not read
		return
	}

	ram_len := _save_ram_size(cart)
	n := min(ram_len, len(data))
	copy(cart.sram[:n], data[:n])
	if cart.mbc_type == .MBC2 {
		for &b in cart.sram[:n] do b &= 0x0F
	}

	// 48-byte clock block (64-bit time), or the older 44-byte one (32-bit time)
	if cart.has_rtc && len(data) >= ram_len + 44 {
		rtc := data[ram_len:]
		for i in 0 ..< RTC_REGS {
			cart.rtc.regs[i] = u8(_get_u32le(rtc[i * 4:])) & RTC_WRITE_MASK[i]
			cart.rtc.latched[i] = u8(_get_u32le(rtc[(RTC_REGS + i) * 4:])) & RTC_WRITE_MASK[i]
		}
		saved := i64(_get_u32le(rtc[40:]))
		if len(rtc) >= 48 do saved |= i64(_get_u32le(rtc[44:])) << 32
		// the cartridge battery kept the clock running while the emulator was closed
		_rtc_add_seconds(&cart.rtc, time.time_to_unix(time.now()) - saved)
	}
}

_put_u32le :: proc(b: []u8, v: u32) {
	b[0] = u8(v)
	b[1] = u8(v >> 8)
	b[2] = u8(v >> 16)
	b[3] = u8(v >> 24)
}

_get_u32le :: proc(b: []u8) -> u32 {
	return u32(b[0]) | u32(b[1]) << 8 | u32(b[2]) << 16 | u32(b[3]) << 24
}

// real-time clock

// Advances the clock by `cycles` real-time T-cycles. Called from _tick.
_rtc_step :: #force_inline proc(cart: ^Cartride, cycles: u64) {
	if !cart.has_rtc || (cart.rtc.regs[4] & 0x40) != 0 do return
	cart.rtc.sub += u32(cycles)
	for cart.rtc.sub >= CPU_CLOCK_HZ {
		cart.rtc.sub -= CPU_CLOCK_HZ
		_rtc_tick_second(&cart.rtc)
	}
}

// One second. Out-of-range values a game wrote keep counting up to the register's bit width and
// wrap to 0 without carrying, as on the real chip.
_rtc_tick_second :: proc(rtc: ^Rtc) {
	r := &rtc.regs
	r[0] = (r[0] + 1) & 0x3F
	if r[0] != 60 do return
	r[0] = 0
	r[1] = (r[1] + 1) & 0x3F
	if r[1] != 60 do return
	r[1] = 0
	r[2] = (r[2] + 1) & 0x1F
	if r[2] != 24 do return
	r[2] = 0
	day := (u16(r[4] & 0x01) << 8 | u16(r[3])) + 1
	if day > 0x1FF {
		day = 0
		r[4] |= 0x80 // day counter overflow; stays set until the game clears it
	}
	r[3] = u8(day)
	r[4] = (r[4] & 0xFE) | u8(day >> 8)
}

// Advances the clock by `n` seconds at once (time spent with the emulator closed).
_rtc_add_seconds :: proc(rtc: ^Rtc, n: i64) {
	if n <= 0 || (rtc.regs[4] & 0x40) != 0 do return
	r := &rtc.regs
	left := n

	// out-of-range values don't follow normal arithmetic: step them one second at a time
	for left > 0 && (r[0] >= 60 || r[1] >= 60 || r[2] >= 24) {
		_rtc_tick_second(rtc)
		left -= 1
	}
	if left == 0 do return

	day := i64(r[4] & 0x01) << 8 | i64(r[3])
	total := i64(r[0]) + i64(r[1]) * 60 + i64(r[2]) * 3600 + day * 86400 + left
	r[0] = u8(total % 60)
	total /= 60
	r[1] = u8(total % 60)
	total /= 60
	r[2] = u8(total % 24)
	total /= 24
	if total > 0x1FF {
		r[4] |= 0x80
		total %= 0x200
	}
	r[3] = u8(total & 0xFF)
	r[4] = (r[4] & 0xFE) | u8(total >> 8)
}
