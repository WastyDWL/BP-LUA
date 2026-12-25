#!/bin/bash
# Сборка и запуск тестов на 32-битном Linux (нужны g++ -m32 / gcc-multilib).
set -e
cd "$(dirname "$0")/.."
OUT=${OUT:-/tmp/bplua_test}; mkdir -p $OUT/lua
for f in third_party/lua/*.c; do
  o=$OUT/lua/$(basename $f .c).o
  [ -f $o ] || g++ -m32 -x c++ -std=c++17 -O1 -DLUA_USE_LINUX -c $f -o $o
done
CXX="g++ -m32 -D_FILE_OFFSET_BITS=64 -std=c++17 -O1 -Wall -Wextra -Wno-unused-parameter -Ithird_party/lua"
H=core/host
SRC="$H/native_call.cpp $H/lua_native.cpp $H/lua_bindings.cpp $H/lua_host.cpp $H/log.cpp $H/config.cpp tests/platform_posix.cpp"
# раскладка как в игре: lib/bp из lua/bp + протокол из shared/
stage_lib() { mkdir -p $1 && cp -r lua/bp $1/bp && cp shared/protocol.lua $1/bp/mp/protocol.lua; }
$CXX -o $OUT/test_native tests/test_native.cpp $H/native_call.cpp
$OUT/test_native
$CXX -o $OUT/test_host tests/test_host.cpp $SRC $OUT/lua/*.o -ldl
$OUT/test_host tests/fixture
if [ -f tests/test_hookstubs.cpp ]; then
  $CXX -o $OUT/test_hookstubs tests/test_hookstubs.cpp
  $OUT/test_hookstubs
fi
if [ -f tests/test_runtime.cpp ]; then
  rm -rf $OUT/rt && mkdir -p $OUT/rt/mods $OUT/rt/examples && stage_lib $OUT/rt/lib && cp core/bp-lua.ini $OUT/rt/
  cp -r mods/singleplayer/* mods/multiplayer/* mods/examples/* $OUT/rt/examples/ && cp mods/examples/*.lua $OUT/rt/mods/
  $CXX -o $OUT/test_runtime tests/test_runtime.cpp $SRC $OUT/lua/*.o -ldl
  $OUT/test_runtime $OUT/rt
fi
if [ -f tests/test_api.cpp ]; then
  rm -rf $OUT/api_root && mkdir -p $OUT/api_root && stage_lib $OUT/api_root/lib && cp -r tests/api_root/mods $OUT/api_root/mods
  $CXX -o $OUT/test_api tests/test_api.cpp $SRC $OUT/lua/*.o -ldl
  $OUT/test_api $OUT/api_root
fi
