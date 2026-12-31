#!/usr/bin/env bash
# Build the packer stubs into ./packer-out/ for packing real release binaries.
#
#   . ./env-win.sh              # or have gcc-mingw-w64 installed
#   tools/packer/build-stubs.sh
#   python3 tools/packer/zpack.py packer-out/zpe-stub.exe \
#       target/x86_64-pc-windows-gnullvm/release/byteshaver.exe \
#       byteshaver-packed.exe --pe
#
# Windows flavour needs a windows cross compiler (llvm-mingw or mingw-gcc);
# the ELF stub needs a host gcc.
set -euo pipefail
cd "$(dirname "$0")/../.."
OUT="$PWD/packer-out"
mkdir -p "$OUT"

ZSTD_URL="https://github.com/facebook/zstd/releases/download/v1.6.0/zstd-1.6.0.tar.gz"
ZSTD_SHA256="2ba599ae2a257976278e7e71e998433a387bfd18aa7b78678229fd5d84f5e9b8"

echo "==> zstd sources"
if [ ! -f zstd-1.6.0/lib/zstd.h ]; then
    rm -rf zstd-1.6.0
    echo "  fetching zstd 1.6.0"
    curl -sL -o zstd-1.6.0.tar.gz "$ZSTD_URL"
    echo "$ZSTD_SHA256  zstd-1.6.0.tar.gz" | sha256sum -c -
    tar xzf zstd-1.6.0.tar.gz
fi

echo "==> ELF stub (linux)"
if command -v gcc >/dev/null; then
    [ -f zstd-1.6.0/lib/libzstd.a ] || \
        make -C zstd-1.6.0/lib libzstd.a -j"$(nproc)" \
            CFLAGS="-Os -ffunction-sections -fdata-sections -DDYNAMIC_BMI2=0" \
            ZSTD_LEGACY_SUPPORT=0 >/dev/null
    gcc -Os -static -s -ffunction-sections -fdata-sections -Wl,--gc-sections \
        tools/packer/zpack_stub.c zstd-1.6.0/lib/libzstd.a \
        -Izstd-1.6.0/lib -lpthread -o "$OUT/zpack-stub"
    echo "  $OUT/zpack-stub ($(stat -c%s "$OUT/zpack-stub") B)"
    # static zstd CLI from the same verified sources: pack with the exact
    # build the stub decodes with (zpack.py refuses a major.minor mismatch
    # and distro CLIs drift) — put $OUT first on PATH when packing
    if make -C zstd-1.6.0/programs zstd -j"$(nproc)" MOREFLAGS="-static -Os -s" >/dev/null 2>&1 \
        && cp zstd-1.6.0/programs/zstd "$OUT/zstd"; then
        echo "  $OUT/zstd ($(stat -c%s "$OUT/zstd") B) — pack with: PATH=\"$OUT:\$PATH\" python3 tools/packer/zpack.py ..."
    else
        echo "  SKIP: static zstd CLI build failed (pack with a host zstd $(sed -n 's/^ZSTD_DECODER_VERSION = "\(.*\..*\)\..*"/\1/p' tools/packer/zpack.py).x on PATH instead)"
    fi
else
    echo "  SKIP: no host gcc"
fi

echo "==> PE stub (windows, zpe v3)"
PE_CC="" ; PE_AR=""
if [ -n "${CC_x86_64_pc_windows_gnullvm:-}" ] && command -v "$CC_x86_64_pc_windows_gnullvm" >/dev/null 2>&1; then
    PE_CC="$CC_x86_64_pc_windows_gnullvm"
    PE_AR="${AR_x86_64_pc_windows_gnullvm:-llvm-ar}"
elif command -v x86_64-w64-mingw32-gcc >/dev/null 2>&1; then
    PE_CC=x86_64-w64-mingw32-gcc
    PE_AR=x86_64-w64-mingw32-ar
fi
if [ -z "$PE_CC" ]; then
    echo "  SKIP: no windows cross compiler (run: . ./env-win.sh)"
else
    # windows-flavoured libzstd in a private copy (clean first: never reuse
    # objects from a host build)
    rm -rf "$OUT/zstd-pe" && mkdir -p "$OUT/zstd-pe"
    cp -r zstd-1.6.0/lib/. "$OUT/zstd-pe/"
    make -C "$OUT/zstd-pe" clean >/dev/null 2>&1 || true
    make -C "$OUT/zstd-pe" libzstd.a -j"$(nproc)" CC="$PE_CC" AR="$PE_AR" \
        CFLAGS="-Os -ffunction-sections -fdata-sections -DDYNAMIC_BMI2=0" \
        ZSTD_LEGACY_SUPPORT=0 >/dev/null
    "$PE_CC" -Os -static -s -ffunction-sections -fdata-sections -Wl,--gc-sections \
        tools/packer/zpe_stub.c "$OUT/zstd-pe/libzstd.a" \
        -I"$OUT/zstd-pe" -o "$OUT/zpe-stub.exe"
    echo "  $OUT/zpe-stub.exe ($(stat -c%s "$OUT/zpe-stub.exe") B)"
    # startup-latency benchmark harness (no zstd, tiny)
    "$PE_CC" -O2 -s -o "$OUT/bench-start.exe" tools/packer/bench-start.c
    echo "  $OUT/bench-start.exe ($(stat -c%s "$OUT/bench-start.exe") B)"
fi
