#!/usr/bin/env bash
# Builds the upstream Munt mt32emu library (LGPL-2.1) as a macOS universal
# dynamic library for the MT-32 FFI spike (stage M2).
#
# Upstream: https://github.com/munt/munt (pinned release tarball below).
# License: LGPL-2.1 — dynamically linked, replaceable binary only.
#
# Build artifact only — never commit build/ output; ROMs are user-supplied
# and are not fetched by this script.
#
# Packaging (macOS app): set MT32EMU_DEST to the destination dylib path
# (e.g. MyApp.app/Contents/Frameworks/libmt32emu.dylib) or pass
# `--dest <path>`; the universal dylib is copied there after the default
# build/ output is produced. The default (unset) behavior is unchanged.
# After copying into a signed .app, re-sign the bundle
# (codesign --force --deep --sign - MyApp.app or with a Developer ID
# identity); Mt32EmuLibrary.load() finds Contents/Frameworks/ when the
# app runs, with no install-name or rpath work required.
set -euo pipefail

DEST="${MT32EMU_DEST:-}"
while [ $# -gt 0 ]; do
  case "$1" in
    --dest)
      if [ $# -lt 2 ]; then
        echo "error: --dest requires a path" >&2
        exit 1
      fi
      DEST="$2"
      shift 2
      ;;
    *)
      echo "error: unknown argument: $1 (usage: build_mt32emu.sh [--dest <path>])" >&2
      exit 1
      ;;
  esac
done

MUNT_VERSION="2.8.4"
MUNT_TARBALL_URL="https://github.com/munt/munt/archive/refs/tags/munt_2_8_4.tar.gz"

# Resolve repo root (this script lives in tool/).
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$REPO_ROOT/build/mt32emu"
SRC_DIR="$BUILD_DIR/src"
EXTRACT_DIR="$SRC_DIR/munt-munt_2_8_4"
GEN_DIR="$BUILD_DIR/gen"
OUT="$BUILD_DIR/libmt32emu.dylib"

mkdir -p "$SRC_DIR"

# --- Fetch + extract (idempotent: skip when the extracted dir exists) ---
if [ -d "$EXTRACT_DIR/mt32emu/src" ]; then
  echo "Using existing extracted source: $EXTRACT_DIR"
else
  TARBALL="$SRC_DIR/munt_${MUNT_VERSION}.tar.gz"
  echo "Downloading $MUNT_TARBALL_URL"
  curl -fsSL -o "$TARBALL" "$MUNT_TARBALL_URL"
  tar -xzf "$TARBALL" -C "$SRC_DIR"
  echo "Extracted to $EXTRACT_DIR"
fi

MT32EMU_SRC="$EXTRACT_DIR/mt32emu/src"
if [ ! -d "$MT32EMU_SRC" ]; then
  echo "error: expected mt32emu sources at $MT32EMU_SRC" >&2
  exit 1
fi

# --- Generate config.h (CMake-less recipe, mirrors upstream CMake values) ---
mkdir -p "$GEN_DIR"
CONFIG_IN="$MT32EMU_SRC/config.h.in"
CONFIG_OUT="$GEN_DIR/config.h"
sed \
  -e 's/@libmt32emu_VERSION@/2.8.4/' \
  -e 's/@libmt32emu_VERSION_MAJOR@/2/' \
  -e 's/@libmt32emu_VERSION_MINOR@/8/' \
  -e 's/@libmt32emu_VERSION_PATCH@/4/' \
  -e 's/@libmt32emu_EXPORTS_TYPE@/1/' \
  -e 's|@libmt32emu_SHARED_DEFINITION@|#define MT32EMU_SHARED|' \
  -e 's/@libmt32emu_RUNTIME_VERSION_CHECK@/0/' \
  "$CONFIG_IN" > "$CONFIG_OUT"
echo "Generated $CONFIG_OUT"

# --- Collect C++ sources (exclude tests and optional SoXR/libsamplerate adapters) ---
# shellcheck disable=SC2046
SOURCES=$(find "$MT32EMU_SRC" -name '*.cpp' \
  | grep -v '/test/' \
  | grep -v '/SoxrAdapter\.cpp$' \
  | grep -v '/SamplerateAdapter\.cpp$' \
  | sort)

if [ -z "$SOURCES" ]; then
  echo "error: no C++ sources found under $MT32EMU_SRC" >&2
  exit 1
fi

CXX="${CXX:-clang++}"
COMMON_FLAGS=(-std=c++11 -O2 -fPIC -shared -dynamiclib
  -DMT32EMU_EXPORTS -DMT32EMU_WITH_INTERNAL_RESAMPLER=1
  -I"$GEN_DIR" -I"$MT32EMU_SRC" -I"$MT32EMU_SRC/srchelper/srctools/include")

build_slice() {
  local arch="$1"
  local slice_out="$BUILD_DIR/libmt32emu.$arch.dylib"
  echo "Building $slice_out ($arch)..."
  # shellcheck disable=SC2086
  "$CXX" -arch "$arch" "${COMMON_FLAGS[@]}" -o "$slice_out" $SOURCES
  echo "Built $slice_out"
}

# Universal dylib: both slices must build; a slice failure fails the script.
build_slice arm64
build_slice x86_64
lipo -create -output "$OUT" "$BUILD_DIR/libmt32emu.arm64.dylib" "$BUILD_DIR/libmt32emu.x86_64.dylib"
rm -f "$BUILD_DIR/libmt32emu.arm64.dylib" "$BUILD_DIR/libmt32emu.x86_64.dylib"

echo "mt32emu dylib: $OUT"
file "$OUT"

# --- Optional packaging copy (MT32EMU_DEST / --dest) ---
if [ -n "$DEST" ]; then
  mkdir -p "$(dirname "$DEST")"
  cp -f "$OUT" "$DEST"
  echo "packaging copy: $DEST"
  file "$DEST"
fi
