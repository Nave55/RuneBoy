param(
    [switch]$d,
    [string]$a = "raylib"
)

$flags = @("-use-separate-modules")

if ($d) {
    $flags += "-o:none"
    $flags += "-debug"
} else {
    $flags += "-o:speed"
}

odin build "src/entry/$a" @flags -out="runeboy.exe" 