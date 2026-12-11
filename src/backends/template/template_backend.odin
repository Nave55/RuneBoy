package raylib_backend

// Backend template for window, rendering, keyboard and
// audio output. Everything lives in State, which the caller owns.

import fe "../../frontend"

AUDIO_CHUNK_FRAMES :: 1024 // ~21 ms per stream buffer at 48 kHz 
// BACKGROUND_COLOR :: [4]u8{18, 18, 22, 255}

State :: struct {
	// texture:  2d texture,
	title_buf: [256]u8, // must have so title remains for entirety
	osd_buf:   [128]u8,
	// stream:    audio stream,
	chunk:     [AUDIO_CHUNK_FRAMES * 2]i16, // interleaved stereo
}

// Returns a Platform backed by raylib. `state` must outlive it.
platform :: proc(state: ^State) -> fe.Platform {
	return fe.Platform {
		video = {
			data = state,
			init = _video_init,
			shutdown = _video_shutdown,
			should_close = _should_close,
			set_title = _set_title,
			toggle_fullscreen = _toggle_fullscreen,
			draw = _draw,
		},
		audio = {
			data = state,
			init = _audio_init,
			shutdown = _audio_shutdown,
			update = _audio_update,
			set_volume = _set_volume,
			queue_target = 2 * AUDIO_CHUNK_FRAMES,
		},
		input = {data = state, poll = _poll},
		time = _time,
	}
}

// video

_cstr :: proc(s: ^State, text: string) -> cstring {
	n := copy(s.title_buf[:len(s.title_buf) - 1], text)
	s.title_buf[n] = 0
	return cstring(raw_data(s.title_buf[:]))
}

_video_init :: proc(data: rawptr, title: string, width, height: int) -> bool {
	s := (^State)(data)
	return true
}

_video_shutdown :: proc(data: rawptr) {
	s := (^State)(data)
}

_should_close :: proc(data: rawptr) -> bool {
	// ex. rl.WindowShouldClose()
	return true
}

_set_title :: proc(data: rawptr, title: string) {
	// ex rl.WindowShouldClose()
}

_toggle_fullscreen :: proc(data: rawptr) {
	// ex: rl.ToggleBorderlessWindowed()
}

// Draws the framebuffer scaled to the window, keeping the aspect ratio. Integer scaling is used
// whenever the window is at least 1x, so pixels stay perfectly square.
_draw :: proc(data: rawptr, framebuffer: []u32, osd: string) {
	s := (^State)(data)
}

// input

_poll :: proc(data: rawptr, state: ^fe.Input_State) {
	// keyboard input
}

_time :: proc() -> f64 {
	// return elapsed time
	return 0
}

// audio

_audio_init :: proc(data: rawptr, sample_rate: int) -> bool {
	s := (^State)(data)
	return true
}

_audio_shutdown :: proc(data: rawptr) {
	s := (^State)(data)
}

// Refills whichever of two buffers has finished playing.
_audio_update :: proc(data: rawptr, source: fe.Audio_Source) {
	s := (^State)(data)
	for _ in 0 ..< 2 { 	// bounded so a rejected update can't spin
		// if audio stream is done playing do break
		source.pull(source.data, s.chunk[:])
		// update audio stream
	}
}

_set_volume :: proc(data: rawptr, volume: f32) {
}
