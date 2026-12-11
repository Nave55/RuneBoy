package frontend

import emu "../emulator"

// DO NOT ALTHER THIS FILE UNLESS YOU KNOW WHAT YOU ARE DOING
// YOU SHOULD ONLY BE MODIFYING THE BACKEND

// ---------------------------------------------------------------------------------------------
// Platform interface
//
// The frontend (app.odin) only ever talks to these structs. A backend (raylib, SDL, ...) fills
// them with its own procedures plus a `data` pointer to its state, in the same style as Odin's
// runtime.Allocator. Swapping libraries means writing a new backend package; nothing here or in
// the emulator changes.
//
// Every procedure receives the `data` pointer of the struct it lives in. A backend may point all
// three `data` fields at one shared state struct (the raylib backend does).
// ---------------------------------------------------------------------------------------------

// Game Boy screen size; the framebuffer passed to Video.present is always this size.
SCREEN_WIDTH :: 160
SCREEN_HEIGHT :: 144

Video :: struct {
	data:              rawptr,
	// Open the window. `title` is only valid during the call: copy it if the library keeps it.
	init:              proc(data: rawptr, title: string, width, height: int) -> bool,
	shutdown:          proc(data: rawptr),
	// lets renderer know to close window or not
	should_close:      proc(data: rawptr) -> bool,
	set_title:         proc(data: rawptr, title: string),
	toggle_fullscreen: proc(data: rawptr),
	// Show one frame. `framebuffer` is 160x144 RGBA8 (R in the low byte of each u32).
	// `osd` is a short status message to overlay, or "" for none.
	draw:              proc(data: rawptr, framebuffer: []u32, osd: string),
}

// Where an audio backend gets samples from. `pull` fills `out` with interleaved stereo i16
// samples (len(out) / 2 frames) and pads with silence if not enough are queued.
// It is NOT thread safe: call it from the thread that runs the emulator, e.g. inside `update`.
Audio_Source :: struct {
	data: rawptr,
	pull: proc(data: rawptr, out: []i16),
}

// All procedures are optional: leave `init` nil for no sound.
Audio :: struct {
	data:         rawptr,
	init:         proc(data: rawptr, sample_rate: int) -> bool,
	shutdown:     proc(data: rawptr),
	// Called once per main-loop tick after emulating: hand the device whatever it needs now.
	update:       proc(data: rawptr, source: Audio_Source),
	set_volume:   proc(data: rawptr, volume: f32),
	// How many sample frames the emulator should keep queued for this backend. Must cover at
	// least one `update` interval plus the largest block the backend pulls at once.
	queue_target: int,
}

// Frontend commands, so backends map their own keys / buttons / menus to them.
Action :: enum u8 {
	Toggle_Model, // switch GBC <-> DMG (resets)
	Cycle_Palette,
	Toggle_Color_Correction,
	Reset,
	Toggle_Fullscreen,
	Pause,
	Mute,
	Volume_Up,
	Volume_Down,
}

Input_State :: struct {
	buttons:      [emu.Button]bool, // currently held Game Boy buttons
	pressed:      bit_set[Action], // actions triggered this tick (edge, not level)
	fast_forward: bool, // held
}

Input :: struct {
	data: rawptr,
	poll: proc(data: rawptr, state: ^Input_State),
}

Platform :: struct {
	video: Video,
	audio: Audio,
	input: Input,
	time:  proc() -> f64, // monotonic seconds
}
