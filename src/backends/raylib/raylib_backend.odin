package raylib_backend

// raylib implementation of the frontend Platform interface: window, rendering, keyboard and
// audio output. Everything lives in State, which the caller owns.

import fe "../../frontend"
import "core:math"
import rl "vendor:raylib"

AUDIO_CHUNK_FRAMES :: 1024 // ~21 ms per raylib stream buffer at 48 kHz (raylib double-buffers)
BACKGROUND_COLOR: rl.Color : {18, 18, 22, 255}

State :: struct {
	texture:   rl.Texture2D,
	title_buf: [256]u8, // must have so title remains for entirety
	osd_buf:   [128]u8,
	stream:    rl.AudioStream,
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
	rl.SetTraceLogLevel(.WARNING)
	rl.SetConfigFlags({.WINDOW_RESIZABLE, .VSYNC_HINT})
	rl.InitWindow(i32(width), i32(height), _cstr(s, title))
	rl.SetExitKey(.KEY_NULL)
	if !rl.IsWindowReady() do return false
	rl.SetWindowMinSize(fe.SCREEN_WIDTH, fe.SCREEN_HEIGHT)
	refresh := rl.GetMonitorRefreshRate(rl.GetCurrentMonitor())
	rl.SetTargetFPS(refresh > 0 ? refresh : 60)

	img := rl.GenImageColor(fe.SCREEN_WIDTH, fe.SCREEN_HEIGHT, rl.BLACK)
	s.texture = rl.LoadTextureFromImage(img)
	rl.SetTextureFilter(s.texture, .POINT)
	rl.UnloadImage(img)
	return true
}

_video_shutdown :: proc(data: rawptr) {
	s := (^State)(data)
	rl.UnloadTexture(s.texture)
	rl.CloseWindow()
}

_should_close :: proc(data: rawptr) -> bool {
	return rl.WindowShouldClose()
}

_set_title :: proc(data: rawptr, title: string) {
	rl.SetWindowTitle(_cstr((^State)(data), title))
}

_toggle_fullscreen :: proc(data: rawptr) {
	rl.ToggleBorderlessWindowed()
}

// Draws the framebuffer scaled to the window, keeping the aspect ratio. Integer scaling is used
// whenever the window is at least 1x, so pixels stay perfectly square.
_draw :: proc(data: rawptr, framebuffer: []u32, osd: string) {
	s := (^State)(data)
	rl.UpdateTexture(s.texture, raw_data(framebuffer))

	rl.BeginDrawing()
	defer rl.EndDrawing()
	rl.ClearBackground(BACKGROUND_COLOR)

	sw := f32(rl.GetScreenWidth())
	sh := f32(rl.GetScreenHeight())
	scale: f32 = min(sw / fe.SCREEN_WIDTH, sh / fe.SCREEN_HEIGHT)
	if scale >= 1 do scale = math.floor_f32(scale)
	w: f32 = fe.SCREEN_WIDTH * scale
	h: f32 = fe.SCREEN_HEIGHT * scale
	dst := rl.Rectangle{math.floor_f32((sw - w) / 2), math.floor_f32((sh - h) / 2), w, h}
	rl.DrawTexturePro(
		s.texture,
		{0, 0, fe.SCREEN_WIDTH, fe.SCREEN_HEIGHT},
		dst,
		{0, 0},
		0,
		rl.WHITE,
	)

	if osd != "" {
		n := copy(s.osd_buf[:len(s.osd_buf) - 1], osd)
		s.osd_buf[n] = 0
		text := cstring(raw_data(s.osd_buf[:]))

		font_size: i32 = max(16, i32(scale) * 4)
		tw := rl.MeasureText(text, font_size)
		x := i32(dst.x) + 8
		y := i32(dst.y) + 8
		rl.DrawRectangle(x - 4, y - 4, tw + 8, font_size + 8, {0, 0, 0, 170})
		rl.DrawText(text, x, y, font_size, rl.RAYWHITE)
	}
}

// input

_poll :: proc(data: rawptr, state: ^fe.Input_State) {
	state.buttons[.A] = rl.IsKeyDown(.Z)
	state.buttons[.B] = rl.IsKeyDown(.X)
	state.buttons[.START] = rl.IsKeyDown(.ENTER)
	state.buttons[.SELECT] = rl.IsKeyDown(.RIGHT_SHIFT) || rl.IsKeyDown(.BACKSPACE)
	state.buttons[.UP] = rl.IsKeyDown(.UP)
	state.buttons[.DOWN] = rl.IsKeyDown(.DOWN)
	state.buttons[.LEFT] = rl.IsKeyDown(.LEFT)
	state.buttons[.RIGHT] = rl.IsKeyDown(.RIGHT)

	if rl.IsKeyPressed(.F1) do state.pressed += {.Toggle_Model}
	if rl.IsKeyPressed(.F2) do state.pressed += {.Cycle_Palette}
	if rl.IsKeyPressed(.F3) do state.pressed += {.Toggle_Color_Correction}
	if rl.IsKeyPressed(.F5) do state.pressed += {.Reset}
	if rl.IsKeyPressed(.F11) do state.pressed += {.Toggle_Fullscreen}
	if rl.IsKeyPressed(.P) do state.pressed += {.Pause}
	if rl.IsKeyPressed(.M) do state.pressed += {.Mute}
	if rl.IsKeyPressed(.EQUAL) do state.pressed += {.Volume_Up}
	if rl.IsKeyPressed(.MINUS) do state.pressed += {.Volume_Down}
	state.fast_forward = rl.IsKeyDown(.TAB)
}

_time :: proc() -> f64 {
	return rl.GetTime()
}

// audio

_audio_init :: proc(data: rawptr, sample_rate: int) -> bool {
	s := (^State)(data)
	rl.InitAudioDevice()
	if !rl.IsAudioDeviceReady() do return false
	// each of raylib's two stream buffers holds exactly one chunk
	rl.SetAudioStreamBufferSizeDefault(AUDIO_CHUNK_FRAMES)
	s.stream = rl.LoadAudioStream(u32(sample_rate), 16, 2)
	rl.PlayAudioStream(s.stream)
	return true
}

_audio_shutdown :: proc(data: rawptr) {
	s := (^State)(data)
	rl.StopAudioStream(s.stream)
	rl.UnloadAudioStream(s.stream)
	rl.CloseAudioDevice()
}

// Refills whichever of raylib's two buffers has finished playing.
_audio_update :: proc(data: rawptr, source: fe.Audio_Source) {
	s := (^State)(data)
	for _ in 0 ..< 2 { 	// bounded so a rejected update can't spin
		if !rl.IsAudioStreamProcessed(s.stream) do break
		source.pull(source.data, s.chunk[:])
		rl.UpdateAudioStream(s.stream, raw_data(s.chunk[:]), AUDIO_CHUNK_FRAMES)
	}
}

_set_volume :: proc(data: rawptr, volume: f32) {
	rl.SetMasterVolume(volume)
}
