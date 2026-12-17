#!/bin/sh
# Build libs/_jobhud.dll: JobHUDModule.cpp plus nui (plugin/nui), one static 32-bit DLL.
#
#   sh plugin/build.sh                  (from anywhere)
#   NUI_GXX=<g++> sh plugin/build.sh    pick the compiler
#
# Unload the addon first (//lua unload job-hud): the game locks a loaded DLL.
set -e
cd "$(dirname "$0")"
GXX="${NUI_GXX:-i686-w64-mingw32-g++}"
if ! command -v "$GXX" >/dev/null 2>&1; then
    if command -v g++ >/dev/null 2>&1 && g++ -dumpmachine 2>/dev/null | grep -q i686-w64-mingw32; then GXX=g++; fi
fi
OUT="${NUI_OUT:-../libs/_jobhud.dll}"
mkdir -p "$(dirname "$OUT")"
"$GXX" -std=c++17 -O2 -m32 -shared -Wall -Wextra -Inui \
    JobHUDModule.cpp nui/*.cpp exports.def \
    -o "$OUT" -s -static -static-libgcc -static-libstdc++
echo "built $OUT"
