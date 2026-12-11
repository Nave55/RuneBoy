package main

// to use download karl2d and put in vendor then uncomment out
// this file and the one in backend

// import k2 "../../backends/k2d"
// import emu "../../emulator"
// import fe "../../frontend"
// import "core:mem"
// import vm "core:mem/virtual"

// main :: proc() {
// 	context.logger = {}
// 	arena: vm.Arena
// 	if err := vm.arena_init_static(&arena, 10 * mem.Megabyte); err == .None {
// 		allocator := vm.arena_allocator(&arena)
// 		em := emu.emulator_init(false, allocator)

// 		backend: k2.State
// 		platform := k2.platform(&backend)
// 		fe.run(em, &platform, true)
// 		emu.cartridge_save(em)
// 	}

// 	vm.arena_destroy(&arena)
// }
