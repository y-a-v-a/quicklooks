#!/usr/bin/env bash
#
# Builds the test runner against the renderers and runs it.
#
#   Tests/run.sh             every test
#   Tests/run.sh --golden    only compare the samples with Tests/golden
#   Tests/run.sh --update    rewrite Tests/golden from the current output
#   Tests/run.sh --damaged --seed 7 --iterations 2000
#                            only the damaged copies of the samples, fonts
#                            included, with another seed and more of them
#
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="$HERE/Sources"
OUT="$HERE/build/qltest"

SOURCES=()
while IFS= read -r file; do
  SOURCES+=("$file")
done < <(find "$SRC/Core" "$SRC/Formats" -name '*.swift' \
  ! -name '*PreviewViewController.swift' ! -name 'TextPreviewController.swift' | sort)

mkdir -p "$HERE/build"
swiftc -O -o "$OUT" "$HERE/Tests/main.swift" "${SOURCES[@]}" -lsqlite3 -lz
"$OUT" "$@"
