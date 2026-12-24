#!/bin/sh
set -eu

if [ -z "${1-}" ] || [ -z "${2-}" ] || [ "${3+x}" = x ]; then
  printf 'Usage: %s TEXT OUTPUT.wav\n' "$0" >&2
  exit 2
fi

case "$2" in
  /*) output=$2 ;;
  *) output=$PWD/$2 ;;
esac
directory=$(dirname "$output")
temporary=$(mktemp -d "$directory/.speech-audio.XXXXXXXX")
trap 'rm -rf "$temporary"' EXIT
trap 'exit 1' HUP INT TERM

printf '%s\n' "$1" | /usr/bin/say -v Kyoko --file-format=WAVE --data-format=LEI16@16000 --channels=1 -o "$temporary/audio.wav" -f -
if ! LC_ALL=C /usr/bin/afinfo "$temporary/audio.wav" | awk '/^audio bytes:/ && $3 > 0 { found = 1 } END { exit !found }'; then
  printf 'No speech audio was written for %s\n' "$output" >&2
  exit 1
fi
mv -f "$temporary/audio.wav" "$output"
