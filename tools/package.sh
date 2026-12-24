#!/usr/bin/env bash
# Builds what a release has for this system, into release/. Usage: tools/package.sh aarch64|x86_64
set -euo pipefail
cd "$(dirname "$0")/.."
arch=$1
mkdir -p release
case "$(uname -s)" in
  Darwin)
    zig build -Dtarget="$arch-macos.13.0" -p "build-$arch"
    ditto -c -k --keepParent "build-$arch/Quikk.app" "release/Quikk-macos-$arch.zip"
    ;;
  Linux)
    # Old enough to run on most systems from the last five years.
    zig build -Dtarget="$arch-linux-gnu.2.31" -p "build-$arch"
    zig build -Dtarget="$arch-linux-musl" -p "build-$arch-relay"
    cp "build-$arch-relay/bin/quikk" "release/quikk-relay-linux-$arch"

    command -v mksquashfs > /dev/null || { sudo apt-get update -q && sudo apt-get install -yq squashfs-tools; }
    case "$arch" in
      aarch64) sum=00cbdfcf917cc6c0ff6d3347d59e0ca1f7f45a6df1a428a0d6d8a78664d87444 ;;
      x86_64) sum=2fca8b443c92510f1483a883f60061ad09b46b978b2631c807cd873a47ec260d ;;
    esac
    work=$(mktemp -d)
    curl -fsSL --retry 4 -o "$work/runtime" "https://github.com/AppImage/type2-runtime/releases/download/20251108/runtime-$arch"
    echo "$sum  $work/runtime" | sha256sum -c -
    mkdir -p "$work/app/usr/bin"
    cp "build-$arch/bin/quikk" "$work/app/usr/bin/quikk"
    ln -s usr/bin/quikk "$work/app/AppRun"
    cp public/quikk.svg "$work/app/quikk.svg"
    ln -s quikk.svg "$work/app/.DirIcon"
    cat > "$work/app/quikk.desktop" <<'D'
[Desktop Entry]
Type=Application
Name=Quikk
Comment=Chat without a company in the middle
Exec=quikk
Icon=quikk
Categories=Network;InstantMessaging;
StartupWMClass=quikk
Terminal=false
D
    mksquashfs "$work/app" "$work/files" -root-owned -noappend -comp zstd -quiet -no-progress
    cat "$work/runtime" "$work/files" > "release/Quikk-linux-$arch.AppImage"
    chmod +x release/*
    ;;
  *)
    zig build -Dtarget="$arch-windows-gnu" -p "build-$arch"
    cp "build-$arch/bin/quikk.exe" "release/Quikk-windows-$arch.exe"
    ;;
esac
ls -l release
