#!/usr/bin/env bash
#
# Builds the benchmark against the renderers and the real text view, and
# times every file given, or when none is, every sample and a large file of
# each line-based kind, written to build/bench-inputs.
#
#   Bench/run.sh [--runs <n>] [file...]
#
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="$HERE/Sources"
OUT="$HERE/build/qlbench"

SOURCES=()
while IFS= read -r file; do
  SOURCES+=("$file")
done < <(find "$SRC/Core" "$SRC/Formats" -name '*.swift' \
  ! -name '*PreviewViewController.swift' ! -path '*/Folder/*' | sort)
SOURCES+=("$SRC/Formats/Markdown/MarkdownPreviewViewController.swift")

mkdir -p "$HERE/build"
swiftc -O -o "$OUT" -framework Cocoa -framework Quartz \
  "$HERE/Bench/main.swift" "${SOURCES[@]}" -lsqlite3 -lz

RUNS=()
if [ "${1:-}" = "--runs" ]; then RUNS=(--runs "$2"); shift 2; fi
if [ "$#" -eq 0 ]; then
  "$OUT" make "$HERE/build/bench-inputs"
  set -- "$HERE"/samples/* "$HERE"/build/bench-inputs/*
fi
printf 'file\tkind\trender ms\tready ms\tdrawn ms\tcomplete ms\n'
"$OUT" "${RUNS[@]+"${RUNS[@]}"}" "$@"
