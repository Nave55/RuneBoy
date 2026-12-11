package main

import rlb "backends/raylib"
import "core:mem"
import vm "core:mem/virtual"
import emu "emulator"
import fe "frontend"

// ---------------------------------------------------------------------------------------------
// RuneBoy Info -
// To compiler just run odin build src -o:speed -out="foo.exe"
// To run for base game boy: ./runeboy.exe *.exe
// To run as gbc: ./runeboy.exe *.exe gbc
//
// To use other backends for graphics, audio or input write a backend
// package that fills in fe.Platform and swap these out
//
// More detailed info will be in readme in repository
// ---------------------------------------------------------------------------------------------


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
