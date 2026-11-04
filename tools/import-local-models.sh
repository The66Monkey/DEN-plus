#!/usr/bin/env bash
set -euo pipefail

directory="${1:-/mnt/Games/LocalModels}"
if [[ ! -d "$directory" ]]; then
    printf 'Model directory not found: %s\n' "$directory" >&2
    exit 1
fi
command -v ollama >/dev/null || { echo 'ollama is not on PATH.' >&2; exit 1; }
ollama list >/dev/null

shopt -s nullglob
files=("$directory"/*.gguf)
if (( ${#files[@]} == 0 )); then
    printf 'No top-level .gguf files in %s\n' "$directory" >&2
    exit 1
fi

modelfile="$(mktemp)"
trap 'rm -f "$modelfile"' EXIT
for file in "${files[@]}"; do
    filename="${file##*/}"
    name="${filename%.gguf}"
    name="${name,,}"
    if [[ "$name" == *mmproj* || "$name" == *projector* ]]; then
        printf 'Skipping vision projector: %s\n' "$filename"
        continue
    fi
    if [[ ! "$name" =~ ^[a-z0-9][a-z0-9._-]*$ ]]; then
        printf 'Rename this file using letters, numbers, dots, underscores or hyphens: %s\n' "$file" >&2
        exit 1
    fi
    absolute="$(realpath -- "$file")"
    if [[ "$absolute" == *\"* || "$absolute" == *$'\n'* || "$absolute" == *$'\r'* || "$absolute" == *\\* ]]; then
        printf 'Unsupported characters in model path: %s\n' "$absolute" >&2
        exit 1
    fi
    printf 'FROM "%s"\n' "$absolute" > "$modelfile"
    printf 'Registering %s:latest\n' "$name"
    ollama create "$name:latest" -f "$modelfile"
done

ollama list
