#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/../.."

CACHE="bench/vs_lexbor/.cache"
LXB_SRC="${CACHE}/lexbor"
LXB_BUILD="${CACHE}/lexbor-build"

# Reuse z-css's prebuilt lexbor v2.6.0 if available
if [ -f "../z-css/bench/vs_lexbor/.cache/lexbor-build/liblexbor_static.a" ]; then
  LXB_SRC="../z-css/bench/vs_lexbor/.cache/lexbor"
  LXB_BUILD="../z-css/bench/vs_lexbor/.cache/lexbor-build"
elif [ ! -f "${LXB_BUILD}/liblexbor_static.a" ]; then
  mkdir -p "${CACHE}"
  git clone --depth 1 --branch v2.6.0 https://github.com/lexbor/lexbor.git "${LXB_SRC}"
  cmake -S "${LXB_SRC}" -B "${LXB_BUILD}" -DCMAKE_BUILD_TYPE=Release \
    -DLEXBOR_BUILD_STATIC=ON -DLEXBOR_BUILD_SHARED=OFF -DLEXBOR_BUILD_TESTS=OFF
  cmake --build "${LXB_BUILD}" -j"$(nproc)"
fi

echo "== Building z-html ReleaseFast (libzhtml.a) =="
zig build lib -Dlinkage=static -Doptimize=ReleaseFast

mkdir -p "${CACHE}"
echo "== Compiling harness (-O3 -DNDEBUG -Wall -Wextra -Werror) =="
gcc -O3 -DNDEBUG -Wall -Wextra -Werror \
  -Iinclude \
  -I"${LXB_SRC}/source" \
  bench/vs_lexbor/main.c \
  zig-out/lib/libzhtml.a \
  "${LXB_BUILD}/liblexbor_static.a" \
  -lm -o "${CACHE}/vs_lexbor"

echo ""
"${CACHE}/vs_lexbor"
