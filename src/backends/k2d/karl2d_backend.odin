package karl2d_backend

// karl2d implementation of the frontend Platform interface: window, rendering, keyboard and
// audio output. Everything lives in State, which the caller owns.

// import fe "../../frontend"
// import "core:math"
// import "core:slice"
// import "core:sync"
// import k2 "vendor:karl2d"

// BACKGROUND_COLOR :: k2.Color{18, 18, 22, 255}

// OUT_RATE :: k2.AUDIO_MIX_SAMPLE_RATE // 44100
// RING_FRAMES :: 8192
// RING_FILL :: 1536
// PULL_FRAMES :: 512

// Ring :: struct {
// 	frames: [RING_FRAMES][2]f32,
// 	read:   u64,
// 	write:  u64,
// }

// State :: struct {
// 	texture:  k2.Texture,
// 	view_w:   int,
// 	view_h:   int,
// 	running:  bool,
// 	// audio
// 	bus:      k2.Audio_Bus,
// 	in_rate:  f64,
// 	step:     f64,
// 	frac:     f64,
// 	prev:     [2]f32,
// 	pull_buf: [PULL_FRAMES * 2]i16,
// 	ring:     Ring,
// }

// platform :: proc(state: ^State) -> fe.Platform {
// 	return fe.Platform {
// 		video = {
// 			data = state,
// 			init = _video_init,
// 			shutdown = _video_shutdown,
// 			should_close = _should_close,
// 			set_title = _set_title,
// 			toggle_fullscreen = _toggle_fullscreen,
// 			draw = _draw,
// 		},
// 		audio = {
// 			data = state,
// 			init = _audio_init,
// 			shutdown = _audio_shutdown,
// 			update = _audio_update,
// 			set_volume = _set_volume,
// 			queue_target = 2048,
// 		},
// 		input = {data = state, poll = _poll},
// 		time = _time,
// 	}
// }

// // video

// _video_init :: proc(data: rawptr, title: string, width, height: int) -> bool {
// 	s := (^State)(data)
// k2.init(
// 	width,
// 	height,
// 	title,
// 	{window_mode = .Windowed_Resizable, fps_limit = 60, disable_vsync = true},
// )

// 	k := max(1, int(math.round_f32(f32(k2.get_screen_width()) / fe.SCREEN_WIDTH)))
// 	k2.set_screen_size(fe.SCREEN_WIDTH * k, fe.SCREEN_HEIGHT * k)

// 	s.texture = k2.create_texture(fe.SCREEN_WIDTH, fe.SCREEN_HEIGHT, .RGBA_8_Norm)
// 	k2.set_texture_filter(s.texture, .Point)
// 	s.view_w = k2.get_screen_width()
// 	s.view_h = k2.get_screen_height()
// 	s.running = true
// 	return true
// }

// _video_shutdown :: proc(data: rawptr) {
// 	s := (^State)(data)
// 	k2.destroy_texture(s.texture)
// 	k2.shutdown()
// }

// _should_close :: proc(data: rawptr) -> bool {
// 	return !(^State)(data).running
// }

// _set_title :: proc(data: rawptr, title: string) {
// 	k2.set_window_title(title)
// }

// _toggle_fullscreen :: proc(data: rawptr) {
// 	full := k2.get_window_mode() == .Borderless_Fullscreen
// 	k2.set_window_mode(full ? .Windowed_Resizable : .Borderless_Fullscreen)
// }

// _draw :: proc(data: rawptr, framebuffer: []u32, osd: string) {
// 	s := (^State)(data)
// 	k2.update_texture(
// 		s.texture,
// 		slice.to_bytes(framebuffer),
// 		{0, 0, fe.SCREEN_WIDTH, fe.SCREEN_HEIGHT},
// 	)
// 	k2.clear(BACKGROUND_COLOR)

// 	sw := f32(s.view_w)
// 	sh := f32(s.view_h)
// 	scale: f32 = min(sw / fe.SCREEN_WIDTH, sh / fe.SCREEN_HEIGHT)
// 	if scale >= 1 do scale = math.floor_f32(scale)
// 	w: f32 = fe.SCREEN_WIDTH * scale
// 	h: f32 = fe.SCREEN_HEIGHT * scale
// 	dst := k2.Rect{math.floor_f32((sw - w) / 2), math.floor_f32((sh - h) / 2), w, h}
// 	k2.draw_texture_fit(s.texture, {0, 0, fe.SCREEN_WIDTH, fe.SCREEN_HEIGHT}, dst)

// 	if osd != "" {
// 		font_size := max(16, int(scale) * 4)
// 		tw := int(k2.measure_text(osd, f32(font_size)).x)
// 		x := int(dst.x) + 8
// 		y := int(dst.y) + 8
// 		k2.draw_rect({f32(x - 4), f32(y - 4), f32(tw + 8), f32(font_size + 8)}, {0, 0, 0, 170})
// 		k2.draw_text(osd, {f32(x), f32(y)}, f32(font_size), {245, 245, 245, 255}) // raylib RAYWHITE
// 	}

// 	k2.present()
// }

// // input

// _poll :: proc(data: rawptr, state: ^fe.Input_State) {
// 	s := (^State)(data)
// 	s.running = k2.update()

// 	for ev in k2.get_events() {
// 		#partial switch e in ev {
// 		case k2.Event_Screen_Resize: s.view_w, s.view_h = e.width, e.height
// 		case k2.Event_Window_Scale_Changed: s.view_w, s.view_h = e.screen_width, e.screen_height
// 		}
// 	}

// 	state.buttons[.A] = k2.key_is_held(.Z)
// 	state.buttons[.B] = k2.key_is_held(.X)
// 	state.buttons[.START] = k2.key_is_held(.Enter)
// 	state.buttons[.SELECT] = k2.key_is_held(.Right_Shift) || k2.key_is_held(.Backspace)
// 	state.buttons[.UP] = k2.key_is_held(.Up)
// 	state.buttons[.DOWN] = k2.key_is_held(.Down)
// 	state.buttons[.LEFT] = k2.key_is_held(.Left)
// 	state.buttons[.RIGHT] = k2.key_is_held(.Right)

// 	if k2.key_went_down(.F1) do state.pressed += {.Toggle_Model}
// 	if k2.key_went_down(.F2) do state.pressed += {.Cycle_Palette}
// 	if k2.key_went_down(.F3) do state.pressed += {.Toggle_Color_Correction}
// 	if k2.key_went_down(.F5) do state.pressed += {.Reset}
// 	if k2.key_went_down(.F11) do state.pressed += {.Toggle_Fullscreen}
// 	if k2.key_went_down(.P) do state.pressed += {.Pause}
// 	if k2.key_went_down(.M) do state.pressed += {.Mute}
// 	if k2.key_went_down(.Equal) do state.pressed += {.Volume_Up}
// 	if k2.key_went_down(.Minus) do state.pressed += {.Volume_Down}
// 	state.fast_forward = k2.key_is_held(.Tab)
// }

// _time :: proc() -> f64 {
// 	return k2.get_time()
// }

// // audio

// _audio_init :: proc(data: rawptr, sample_rate: int) -> bool {
// 	s := (^State)(data)
// 	s.in_rate = f64(sample_rate)
// 	s.step = s.in_rate / f64(OUT_RATE)
// 	s.bus = k2.create_audio_bus()
// 	k2.set_audio_bus_effect(s.bus, _mix_effect, s)
// 	return true
// }

// _audio_shutdown :: proc(data: rawptr) {
// 	s := (^State)(data)
// 	k2.set_audio_bus_effect(s.bus, nil)
// 	k2.destroy_audio_bus(s.bus)
// }

// _set_volume :: proc(data: rawptr, volume: f32) {
// 	k2.set_audio_bus_volume(k2.AUDIO_BUS_MASTER, volume)
// }

// _audio_update :: proc(data: rawptr, source: fe.Audio_Source) {
// 	s := (^State)(data)
// 	r := &s.ring
// 	queued := int(r.write - sync.atomic_load_explicit(&r.read, .Acquire))
// 	need := RING_FILL - queued
// 	if need <= 0 do return

// 	w := r.write
// 	limit := sync.atomic_load_explicit(&r.read, .Acquire) + RING_FRAMES
// 	in_frames := int(f64(need) * s.step) + 1

// 	for in_frames > 0 {
// 		n := min(in_frames, PULL_FRAMES)
// 		in_frames -= n
// 		buf := s.pull_buf[:n * 2]
// 		source.pull(source.data, buf)

// 		for i in 0 ..< n {
// 			cur := [2]f32{f32(buf[i * 2]), f32(buf[i * 2 + 1])} / 32768
// 			for s.frac < 1 {
// 				if w < limit {
// 					r.frames[w & (RING_FRAMES - 1)] = s.prev + (cur - s.prev) * f32(s.frac)
// 					w += 1
// 				}
// 				s.frac += s.step
// 			}
// 			s.frac -= 1
// 			s.prev = cur
// 		}
// 	}

// 	sync.atomic_store_explicit(&r.write, w, .Release)
// }

// _mix_effect :: proc(samples: [][2]k2.Audio_Sample, user_data: rawptr) {
// 	r := &(^State)(user_data).ring
// 	rd := r.read
// 	avail := int(sync.atomic_load_explicit(&r.write, .Acquire) - rd)
// 	n := min(avail, len(samples))

// 	for i in 0 ..< n do samples[i] = r.frames[(rd + u64(i)) & (RING_FRAMES - 1)]
// 	for i in n ..< len(samples) do samples[i] = {}

// 	sync.atomic_store_explicit(&r.read, rd + u64(n), .Release)
// }
