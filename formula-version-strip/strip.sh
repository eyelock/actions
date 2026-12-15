#!/usr/bin/env bash
# Delete the redundant `version "..."` line (two spaces of indent) from a
# Homebrew formula, in place. A formula without that line is left unchanged.
#
# Usage: strip.sh [--help] <formula.rb>
set -euo pipefail

if [[ "${1:-}" == "--help" ]]; then
  echo "usage: strip.sh <formula.rb>" >&2
  echo "Deletes lines matching '^  version \"' from the formula, in place." >&2
  exit 0
fi
if [[ $# -ne 1 || ! -f "$1" ]]; then
  echo "strip.sh: expected the path of one formula file" >&2
  exit 2
fi

formula="$1"
tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
# grep exits 1 when every line is dropped or none match; only 2+ is an error.
status=0
grep -v '^  version "' "$formula" > "$tmp" || status=$?
if [[ "$status" -gt 1 ]]; then exit "$status"; fi
if ! cmp -s "$formula" "$tmp"; then
  cat "$tmp" > "$formula"
  echo "removed the version line from $formula" >&2
else
  echo "no version line in $formula; left unchanged" >&2
fi
