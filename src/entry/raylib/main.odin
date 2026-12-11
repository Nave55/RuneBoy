package main

import rlb "../../backends/raylib"
import emu "../../emulator"
import fe "../../frontend"
import "core:mem"
import vm "core:mem/virtual"

main :: proc() {
	arena: vm.Arena
	if err := vm.arena_init_static(&arena, 16 * mem.Megabyte); err == .None {
		allocator := vm.arena_allocator(&arena)
		em := emu.emulator_init(false, allocator)

		backend: rlb.State
		platform := rlb.platform(&backend)
		fe.run(em, &platform, true)
		emu.cartridge_save(em)
	}

	vm.arena_destroy(&arena)
}
