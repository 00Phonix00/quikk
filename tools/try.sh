#!/usr/bin/env bash
# Starts what tools/package.sh made, to see that it runs at all. Usage: tools/try.sh <arch> v0.1.0
set -euo pipefail
cd "$(dirname "$0")/../release"
arch=$1 want="quikk ${2#v}"
export QUIKK_NO_SEEDS=1
says() { [ "$("$@" --version | tr -d '\r')" = "$want" ] || { echo "$* does not say $want"; exit 1; }; }
# Still there after a few seconds, with files of its own.
lasts() {
  data=$1; shift
  "$@" > "$data.log" 2>&1 & pid=$!
  sleep 8
  kill -0 $pid 2> /dev/null || { echo "$* stopped:"; cat "$data.log"; exit 1; }
  echo "$* runs"; cat "$data.log"
  kill $pid; wait $pid 2> /dev/null || true
}
work=$(mktemp -d)
case "$(uname -s)" in
  Darwin)
    ditto -x -k "Quikk-macos-$arch.zip" "$work"
    codesign --verify --deep --strict "$work/Quikk.app"
    says "$work/Quikk.app/Contents/MacOS/Quikk"
    QUIKK_DATA="$work/data" lasts "$work/data" "$work/Quikk.app/Contents/MacOS/Quikk"
    ;;
  Linux)
    says "./quikk-relay-linux-$arch"
    lasts "$work/relay" "./quikk-relay-linux-$arch" --headless --update --data "$work/relay" --port 47310
    grep -q "started on port 47310" "$work/relay.log"
    # Build machines have nothing to mount it with.
    export APPIMAGE_EXTRACT_AND_RUN=1
    says "./Quikk-linux-$arch.AppImage"
    command -v xvfb-run > /dev/null || { sudo apt-get update -q && sudo apt-get install -yq xvfb; }
    QUIKK_DATA="$work/data" lasts "$work/data" xvfb-run -a "./Quikk-linux-$arch.AppImage"
    ;;
  *)
    says "./Quikk-windows-$arch.exe"
    QUIKK_DATA="$(cygpath -m "$work")/data" lasts "$work/data" "./Quikk-windows-$arch.exe"
    ;;
esac
