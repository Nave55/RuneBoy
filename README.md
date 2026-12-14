# RuneBoy

A Game Boy and Game Boy Color emulator written in Odin. \
It plays Game Boy and GBC games with sound, and keeps battery saves and the MBC3 clock in `.sav` files.

There's no UI yet. Two backends exist so far, raylib and karl2d. \
The frontend and backend are separate, so adding another one is not much work.

![GBC Game](images/gbc.png)

## Building
Requires the Odin programming language to compile - https://odin-lang.org/

To use karl2d backend - download the libary at https://github.com/karl-zylinski/karl2d and put in vendor then uncomment out files in entry and in backend

Windows:

```
.\build.bat
.\build.bat -d
.\build.bat -a karl2d
.\build.bat -d -a karl2d
```

`build.ps1` takes the same flags.

Linux:

```
chmod +x build.sh
./build.sh
./build.sh -d -a karl2d
```

`-d` makes a debug build (`-o:none -debug`). Without it you get `-o:speed`. `-a <name>` picks the backend from `src/entry/<name>`, and the default is `raylib`. This will produce a binary named `runeboy.*` in the project root.

## Running

```
.\runeboy.exe tetris.gb --boot --dmg --header
```

`--boot` runs the boot ROM. `--dmg` or `--gbc` forces the model `--header` prints the cartridge header info.

Saves go in a `saves` folder next to `roms`, so `roms/tetris.gb` saves to `saves/tetris.sav`.
Very primitive at the moment. Will improve later

## Controls

| Key | Action |
| --- | ------ |
| Arrow keys | D-pad |
| Z, X | A, B |
| Enter | Start |
| Right Shift, Backspace | Select |
| F1 | DMG / GBC |
| F2 | Next palette |
| F3 | Colour correction |
| F5 | Reset |
| F11 | Fullscreen |
| P | Pause |
| M | Mute |
| Tab | Fast forward |

## Layout

```
src/
  emulator/     CPU, PPU, APU, cartridge, timers
  frontend/     main loop, OSD, platform interface
  backends/
    raylib/
    k2d/        vendored karl2d
  entry/
    raylib/     main.odin for the raylib build
    karl2d/     main.odin for the karl2d build
```

## Adding a backend

Write a package that fills in the frontend's `Platform` struct (`video`, `audio`, `input`, `time`). Then add `src/entry/<name>/main.odin`, using the raylib one as a template, and build with `-a <name>`. \
Once you have implemented the backend you just need to implement three emulator functions in main.
```odin
package main

import rlb "../../backends/raylib"
import emu "../../emulator"
import fe "../../frontend"
import "core:mem"
import vm "core:mem/virtual"

main :: proc() {
	arena: vm.Arena
	if err := vm.arena_init_static(&arena, 10 * mem.Megabyte); err == .None {
		allocator := vm.arena_allocator(&arena)
		em := emu.emulator_init(allocator)

		backend: rlb.State
		platform := rlb.platform(&backend)
		fe.run(em, &platform)
	}

	vm.arena_destroy(&arena)
}
```

## TODO

1. Add ui
2. Improve saving with snapshots and allow various save files
3. Allow for key remapping
4. Android support???? Since Odin and Karl2d support it
5. Lots of others 
