#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_ROOT="$SCRIPT_DIR/build"
ML_DIR="$BUILD_ROOT/moonlight-common-c"
NATIVE_BUILD="$BUILD_ROOT/native"
OUT_LIB="$BUILD_ROOT/libflashlink_ios_all.a"

COMMON_PIN="8af4562af672dd6b9ed28553ead172984fd9a683"
PATCH_FILE="$SCRIPT_DIR/Config/moonlight-common-live-settings.patch"

mkdir -p "$BUILD_ROOT"

if [ ! -d "$ML_DIR/.git" ]; then
  rm -rf "$ML_DIR"
  git clone https://github.com/moonlight-stream/moonlight-common-c.git "$ML_DIR"
  git -C "$ML_DIR" checkout "$COMMON_PIN"
  git -C "$ML_DIR" submodule update --init --recursive
  tr -d '\r' < "$PATCH_FILE" | git -C "$ML_DIR" apply -
  python3 "$SCRIPT_DIR/Config/patch_platform_crypto.py" "$ML_DIR/src/PlatformCrypto.c"
fi

cmake -S "$SCRIPT_DIR/Native" -B "$NATIVE_BUILD" -G Ninja \
  -DCMAKE_SYSTEM_NAME=iOS \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 \
  -DCMAKE_BUILD_TYPE=Release \
  -DMOONLIGHT_COMMON_DIR="$ML_DIR"

cmake --build "$NATIVE_BUILD" --target flashlink_ios_native --parallel 4

ARCHIVES=()
while IFS= read -r -d '' lib; do
  ARCHIVES+=("$lib")
done < <(find "$NATIVE_BUILD" -name "*.a" -print0)

if [ ${#ARCHIVES[@]} -eq 0 ]; then
  echo "Error: no static libraries found under $NATIVE_BUILD" >&2
  exit 1
fi

libtool -static -o "$OUT_LIB" "${ARCHIVES[@]}"
echo "Built merged iOS native archive: $OUT_LIB"
