#!/usr/bin/env bash
set -euo pipefail

d=false
a="raylib"

while [[ $# -gt 0 ]]; do
    case "$1" in
        -d)
            d=true
            shift
            ;;
        -a)
            if [[ -n "${2:-}" && "${2:0:1}" != "-" ]]; then
                a="$2"
                shift 2
            else
                echo "Error: Option $1 requires an argument." >&2
                exit 1
            fi
            ;;
        *)
            echo "Unknown option: $1" >&2
            echo "Usage: $0 [-d] [-a <name>]" >&2
            exit 1
            ;;
    esac
done

flags=("-use-separate-modules")

if [[ "$d" == true ]]; then
    flags+=("-o:none" "-debug")
else
    flags+=("-o:speed")
fi

odin build "src/entry/$a" "${flags[@]}" -out:runeboy.exe