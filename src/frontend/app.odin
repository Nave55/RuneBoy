package frontend

import emu "../emulator"
import "core:fmt"

// DO NOT ALTER UNLESS YOU KNOW WHAT YOU ARE DOING
// YOU SHOULD ONLY BE MODIFYING THE BACKEND

// Library-independent frontend: main loop, frame pacing, hotkeys, on-screen messages and audio
// clock tracking. All platform work goes through the Platform interface (platform.odin).

DEFAULT_SCALE :: 5
GB_FPS :: 59.7275 // 4194304 Hz / 70224 cycles per frame
FIXED_DT :: 1.0 / GB_FPS
MAX_FRAMES_PER_TICK :: 4 // limit catch-up after a stall
FAST_FORWARD_FRAMES :: 4
AUDIO_RATE_ADJUST :: 0.005 // max +-0.5% resampling to track the audio clock (inaudible)
OSD_SECONDS :: 2.0

App :: struct {
	title_buf:    [256]u8,
	osd_buf:      [32]u8, // formatted on-screen messages
	osd_text:     string, // on screen display
	time_acc:     f64, // frame pacing accumulator
	osd_timer:    f64, // on screen display timer
	volume:       int, // 0..10, in 10% steps
	paused:       bool,
	muted:        bool,
	fast_forward: bool,
	audio_ok:     bool,
}

// Runs until the window closes. Returns false if the window could not be opened.
run :: proc(em: ^emu.Emulator, p: ^Platform) -> bool {
	if em.prefs.header == true do emu._read_header(em)
	app: App

	if !p.video.init(
		p.video.data,
		_title(&app, em),
		SCREEN_WIDTH * DEFAULT_SCALE,
		SCREEN_HEIGHT * DEFAULT_SCALE,
	) {
		fmt.eprintln("error: could not open a window")
		return false
	}

	app.volume = 3
	app.audio_ok = p.audio.init != nil && p.audio.init(p.audio.data, emu.AUDIO_SAMPLE_RATE)
	if !app.audio_ok do fmt.eprintln("warning: no audio device, running without sound")

	source := Audio_Source {
		data = em,
		pull = _pull_samples,
	}
	_osd_show(&app, emu._emulator_mode_name(em))

	last := p.time()
	for !p.video.should_close(p.video.data) {
		now := p.time()
		dt := now - last
		last = now

		input: Input_State
		p.input.poll(p.input.data, &input)
		_handle_actions(&app, em, p, input)
		for down, button in input.buttons do emu._set_button(em, button, down)

		n := _frames_to_run(&app, dt)
		for _ in 0 ..< n do emu._emulator_run_frame(em)

		if app.audio_ok {
			p.audio.update(p.audio.data, source)
			_track_audio_clock(em, p.audio.queue_target)
		}

		app.osd_timer = max(app.osd_timer - dt, 0)
		p.video.draw(p.video.data, em.framebuffer[:], _osd(&app))
	}

	emu._cartridge_save(em)

	if app.audio_ok && p.audio.shutdown != nil do p.audio.shutdown(p.audio.data)
	p.video.shutdown(p.video.data)
	free_all(context.temp_allocator)
	return true
}

_apply_volume :: proc(app: ^App, p: ^Platform) {
	if app.audio_ok && p.audio.set_volume != nil {
		p.audio.set_volume(p.audio.data, app.muted ? 0 : f32(app.volume) / 10)
	}
}

_handle_actions :: proc(app: ^App, em: ^emu.Emulator, p: ^Platform, input: Input_State) {
	app.fast_forward = input.fast_forward

	if .Toggle_Model in input.pressed {
		emu._emulator_toggle_model(em)
		p.video.set_title(p.video.data, _title(app, em))
		_osd_show(app, emu._emulator_mode_name(em))
	}

	if .Cycle_Palette in input.pressed {
		emu._emulator_cycle_dmg_theme(em)
		if em.cgb {
			_osd_show(app, "Palette only applies to monochrome games")
		} else {
			_osd_show(app, emu.DMG_THEMES[em.ppu.dmg_theme].name)
		}
	}

	if .Toggle_Color_Correction in input.pressed {
		emu._emulator_toggle_color_correction(em)
		_osd_show(app, em.ppu.color_correct ? "Color correction on" : "Color correction off")
	}

	if .Reset in input.pressed {
		emu._emulator_reset(em)
		_osd_show(app, "Reset")
	}

	if .Toggle_Fullscreen in input.pressed do p.video.toggle_fullscreen(p.video.data)

	if .Pause in input.pressed {
		app.paused = !app.paused
		_osd_show(app, app.paused ? "Paused" : "Resumed")
	}

	if .Mute in input.pressed {
		app.muted = !app.muted
		_apply_volume(app, p)
		_osd_show(app, app.muted ? "Muted" : "Sound on")
	}

	if .Volume_Up in input.pressed || .Volume_Down in input.pressed {
		app.volume = clamp(app.volume + (.Volume_Up in input.pressed ? 1 : -1), 0, 10)
		app.muted = false
		_apply_volume(app, p)
		_osd_show(app, fmt.bprintf(app.osd_buf[:], "Volume %d%%", app.volume * 10))
	}
}

// How many Game Boy frames to emulate this tick: paced by wall-clock time at the real
// 59.73 Hz, independent of the monitor's refresh rate.
_frames_to_run :: proc(app: ^App, dt: f64) -> int {
	if app.paused do return 0

	// The loop runs at about the Game Boy's rate (raylib's SetTargetFPS(60)): one frame per loop.
	// Following the clock exactly would now and then give 0 frames one loop and 2 the next.
	if !app.fast_forward && abs(dt - FIXED_DT) < FIXED_DT * 0.15 {
		app.time_acc = 0
		return 1
	}

	if app.fast_forward do return FAST_FORWARD_FRAMES

	app.time_acc += dt
	n := 0
	for n < MAX_FRAMES_PER_TICK && app.time_acc >= FIXED_DT {
		app.time_acc -= FIXED_DT
		n += 1
	}
	if n == MAX_FRAMES_PER_TICK do app.time_acc = 0 // after a long stall, don't try to catch up
	return n
}

// Nudges the APU's output rate so the sample queue stays near the backend's target. This keeps
// audio in step with the sound card's clock while the game itself runs on wall-clock time.
_track_audio_clock :: proc(em: ^emu.Emulator, target: int) {
	if target <= 0 do return
	queued := f64(emu._audio_ring_count(&em.apu))
	t := f64(target)
	err := clamp((queued - t) / t, -1, 1)
	// too much queued -> more CPU cycles per sample -> fewer samples produced
	em.apu.cycles_per_sample = emu.APU_CYCLES_PER_SAMPLE * (1 + err * AUDIO_RATE_ADJUST)
}

_pull_samples :: proc(data: rawptr, out: []i16) {
	em := (^emu.Emulator)(data)
	emu._audio_ring_pop_into(&em.apu, out)
}

_title :: proc(app: ^App, em: ^emu.Emulator) -> string {
	return fmt.bprintf(
		app.title_buf[:],
		"RuneBoy - %s [%s]",
		em.header.title,
		emu._emulator_mode_name(em),
	)
}

// `text` must outlive the message (string literals and long-lived strings only).
_osd_show :: proc(app: ^App, text: string) {
	app.osd_text = text
	app.osd_timer = OSD_SECONDS
}

_osd :: proc(app: ^App) -> string {
	if app.paused do return "Paused"
	if app.fast_forward do return ">> Fast forward"
	if app.osd_timer > 0 do return app.osd_text
	return ""
}
