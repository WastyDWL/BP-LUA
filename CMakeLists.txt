cmake_minimum_required(VERSION 3.15)
project(BpLua CXX C)

# Плагин для 32-битного процесса (Xenus.exe / Boiling Point): конфигурируйте с  -A Win32
if(CMAKE_SIZEOF_VOID_P EQUAL 8)
  message(FATAL_ERROR "Нужна 32-битная сборка: cmake -S . -B build -A Win32 (для MinGW: i686-w64-mingw32-*)")
endif()

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# Windows x86 builds use Rust host orchestration by default; keep legacy as an explicit QA control.
if(MSVC)
  set(BP_RUST_DEFAULT ON)
else()
  set(BP_RUST_DEFAULT OFF)
endif()
option(BP_USE_RUST_RUNTIME "Use Rust host lifecycle, mod discovery, events and resources" ${BP_RUST_DEFAULT})
if(BP_USE_RUST_RUNTIME)
  if(NOT MSVC)
    message(FATAL_ERROR "Rust runtime bridge currently requires 32-bit Windows MSVC")
  endif()
  find_program(BP_CARGO cargo REQUIRED)
  set(BP_RUST_LIB "${CMAKE_BINARY_DIR}/cargo/i686-pc-windows-msvc/release/bp_lua_core.lib")
  file(GLOB_RECURSE BP_RUST_SOURCES CONFIGURE_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/core-rust/src/*.rs")
  add_custom_command(OUTPUT "${BP_RUST_LIB}"
    COMMAND ${CMAKE_COMMAND} -E env "RUSTFLAGS=-C target-feature=+crt-static" ${BP_CARGO} build --manifest-path "${CMAKE_CURRENT_SOURCE_DIR}/core-rust/Cargo.toml" --target i686-pc-windows-msvc --release --target-dir "${CMAKE_BINARY_DIR}/cargo"
    DEPENDS ${BP_RUST_SOURCES} "${CMAKE_CURRENT_SOURCE_DIR}/core-rust/Cargo.toml"
    WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/core-rust" VERBATIM)
  add_custom_target(bp-rust-build DEPENDS "${BP_RUST_LIB}")
  add_library(bp-rust-runtime STATIC IMPORTED GLOBAL)
  set_target_properties(bp-rust-runtime PROPERTIES IMPORTED_LOCATION "${BP_RUST_LIB}")
endif()
function(bp_use_rust_runtime target)
  if(BP_USE_RUST_RUNTIME)
    add_dependencies(${target} bp-rust-build)
    target_compile_definitions(${target} PUBLIC BP_USE_RUST_RUNTIME=1)
    target_link_libraries(${target} PUBLIC bp-rust-runtime userenv ws2_32 bcrypt ntdll advapi32 synchronization)
  endif()
endfunction()


set(LUA_DIR     ${CMAKE_CURRENT_SOURCE_DIR}/third_party/lua)
set(MINHOOK_DIR ${CMAKE_CURRENT_SOURCE_DIR}/third_party/minhook)

# Lua собирается КАК C++: ошибки Lua идут через исключения C++, деструкторы в привязках отрабатывают
file(GLOB LUA_SOURCES ${LUA_DIR}/*.c)
set_source_files_properties(${LUA_SOURCES} PROPERTIES LANGUAGE CXX)

# ENet — надёжный UDP для мультиплеера bp (MIT, third_party/enet)
set(ENET_DIR ${CMAKE_CURRENT_SOURCE_DIR}/third_party/enet)
add_library(enet STATIC
  ${ENET_DIR}/callbacks.c ${ENET_DIR}/compress.c ${ENET_DIR}/host.c ${ENET_DIR}/list.c
  ${ENET_DIR}/packet.c ${ENET_DIR}/peer.c ${ENET_DIR}/protocol.c ${ENET_DIR}/win32.c)
target_include_directories(enet PUBLIC ${ENET_DIR}/include)
target_compile_definitions(enet PRIVATE WIN32 _WIN32 _CRT_SECURE_NO_WARNINGS _WINSOCK_DEPRECATED_NO_WARNINGS)
target_link_libraries(enet PUBLIC ws2_32 winmm)
if(MSVC)
  set_property(TARGET enet PROPERTY MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
endif()

set(MINHOOK_SOURCES
  ${MINHOOK_DIR}/src/buffer.c
  ${MINHOOK_DIR}/src/hook.c
  ${MINHOOK_DIR}/src/trampoline.c
  ${MINHOOK_DIR}/src/hde/hde32.c)

# Ядро (ASI): core/host — Lua-хост и привязки, core/game — системы игры, core/mp — сеть мультиплеера
set(BP_CORE_HOST
  core/host/dllmain.cpp core/host/config.cpp core/host/log.cpp core/host/lua_host.cpp core/host/lua_bindings.cpp
  core/host/lua_native.cpp core/host/native_call.cpp core/host/platform_win.cpp core/host/override.cpp
  core/host/crashlog.cpp core/host/compat.cpp)
set(BP_CORE_GAME
  core/game/hooks.cpp core/game/gfx_render.cpp core/game/gfx_input.cpp core/game/gfx_love.cpp core/game/gfx_hooks.cpp
  core/game/hud.cpp core/game/game_tex.cpp core/game/pose.cpp core/game/ragdoll.cpp core/game/ai.cpp
  core/game/combat.cpp core/game/nav.cpp core/game/frontend.cpp)
set(BP_CORE_MP
  core/mp/netfix.cpp core/mp/plrhook.cpp core/mp/gameblock.cpp core/mp/clguard.cpp core/mp/net_lua.cpp
  core/mp/rescache.cpp core/mp/sha256_win.cpp core/mp/aseq.cpp)
set(BP_CORE_INCLUDE core/host core/game core/mp)

add_library(bp-lua SHARED
  ${BP_CORE_HOST}
  ${BP_CORE_GAME}
  ${BP_CORE_MP}
  ${LUA_SOURCES}
  ${MINHOOK_SOURCES})

target_link_libraries(bp-lua PRIVATE ws2_32 enet bcrypt)
bp_use_rust_runtime(bp-lua)

set_target_properties(bp-lua PROPERTIES PREFIX "" OUTPUT_NAME "bp-lua" SUFFIX ".asi")

target_include_directories(bp-lua PRIVATE ${BP_CORE_INCLUDE} ${LUA_DIR} ${MINHOOK_DIR}/include ${CMAKE_CURRENT_SOURCE_DIR}/third_party)
target_compile_definitions(bp-lua PRIVATE WIN32 _WIN32 NOMINMAX _CRT_SECURE_NO_WARNINGS)

if(MSVC)
  # Статический CRT (/MT), как в CraftPoint: не нужен x86-редистрибутив VC++ у игрока
  set_property(TARGET bp-lua PROPERTY MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
  target_compile_options(bp-lua PRIVATE /W3 /MP /EHsc /utf-8)
  # Своего манифеста нет (как в CraftPoint: не нужен rc.exe/mt.exe)
  set(CMAKE_SHARED_LINKER_FLAGS "${CMAKE_SHARED_LINKER_FLAGS} /MANIFEST:NO")
else()
  # MinGW: без внешних зависимостей от libstdc++/libgcc
  target_link_libraries(bp-lua PRIVATE -static -static-libgcc -static-libstdc++)
endif()

# Песочница: проверка Lua-интерфейсов без игры (своё окно и устройство D3D9)
if(MSVC)
  add_executable(bp-lua-sandbox
    tests/sandbox/sandbox.cpp
    core/host/config.cpp core/host/log.cpp core/host/lua_host.cpp core/host/lua_bindings.cpp core/host/lua_native.cpp
    core/host/native_call.cpp core/host/platform_win.cpp core/host/compat.cpp
    core/game/gfx_render.cpp core/game/gfx_input.cpp core/game/gfx_love.cpp core/game/hud.cpp
    ${LUA_SOURCES} ${MINHOOK_SOURCES})
  target_include_directories(bp-lua-sandbox PRIVATE ${BP_CORE_INCLUDE} ${LUA_DIR} ${MINHOOK_DIR}/include ${CMAKE_CURRENT_SOURCE_DIR}/third_party)
  target_compile_definitions(bp-lua-sandbox PRIVATE WIN32 _WIN32 NOMINMAX _CRT_SECURE_NO_WARNINGS)
  target_compile_options(bp-lua-sandbox PRIVATE /W3 /EHsc /utf-8)
  set_property(TARGET bp-lua-sandbox PROPERTY MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
  target_link_libraries(bp-lua-sandbox PRIVATE d3d9 user32 gdi32 shell32 ole32 comdlg32)
  bp_use_rust_runtime(bp-lua-sandbox)
endif()

# Separate multiplayer server and launcher are not part of this source distribution.

# Рядом с .asi — папка bp-lua в том виде, как она лежит в игре (plugins/bp-lua): при каждой сборке
#   lua/bp -> lib/bp, shared/protocol.lua -> lib/bp/mp/protocol.lua, core/bp-lua.ini,
#   mods/singleplayer and mods/examples -> examples/; experimental -> separate folder
set(BP_STAGE ${CMAKE_BINARY_DIR}/bp-lua)
add_custom_target(bp-lua-files ALL
  COMMAND ${CMAKE_COMMAND} -E copy_directory ${CMAKE_CURRENT_SOURCE_DIR}/lua/bp ${BP_STAGE}/lib/bp
  COMMAND ${CMAKE_COMMAND} -E copy_if_different ${CMAKE_CURRENT_SOURCE_DIR}/shared/protocol.lua ${BP_STAGE}/lib/bp/mp/protocol.lua
  COMMAND ${CMAKE_COMMAND} -E copy_if_different ${CMAKE_CURRENT_SOURCE_DIR}/shared/names.lua ${BP_STAGE}/lib/bp/mp/names.lua
  COMMAND ${CMAKE_COMMAND} -E copy_if_different ${CMAKE_CURRENT_SOURCE_DIR}/shared/nettime.lua ${BP_STAGE}/lib/bp/mp/nettime.lua
  COMMAND ${CMAKE_COMMAND} -E copy_if_different ${CMAKE_CURRENT_SOURCE_DIR}/shared/netstats.lua ${BP_STAGE}/lib/bp/mp/netstats.lua
  COMMAND ${CMAKE_COMMAND} -E copy_if_different ${CMAKE_CURRENT_SOURCE_DIR}/core/bp-lua.ini ${BP_STAGE}/bp-lua.ini
  COMMAND ${CMAKE_COMMAND} -E copy_directory ${CMAKE_CURRENT_SOURCE_DIR}/mods/singleplayer ${BP_STAGE}/examples
  COMMAND ${CMAKE_COMMAND} -E copy_directory ${CMAKE_CURRENT_SOURCE_DIR}/mods/experimental ${BP_STAGE}/experimental
  COMMAND ${CMAKE_COMMAND} -E copy_directory ${CMAKE_CURRENT_SOURCE_DIR}/mods/examples ${BP_STAGE}/examples
  COMMENT "Раскладываю lua/, shared/, mods/ -> build/bp-lua/")
add_dependencies(bp-lua-files bp-lua)


# Repeatable host/ABI tests on the same x86 MSVC toolchain used by Xenus.
option(BP_BUILD_TESTS "Build isolated x86 Lua host tests" OFF)
if(BP_BUILD_TESTS AND MSVC)
  enable_testing()
  add_library(bp-test-host-lib STATIC core/host/config.cpp core/host/log.cpp core/host/lua_host.cpp
    core/host/lua_bindings.cpp core/host/lua_native.cpp core/host/native_call.cpp
    tests/platform_win_mock.cpp ${LUA_SOURCES})
  target_include_directories(bp-test-host-lib PUBLIC ${BP_CORE_INCLUDE} ${LUA_DIR} ${CMAKE_CURRENT_SOURCE_DIR}/third_party)
  target_compile_definitions(bp-test-host-lib PUBLIC WIN32 _WIN32 NOMINMAX _CRT_SECURE_NO_WARNINGS)
  target_compile_options(bp-test-host-lib PRIVATE /W3 /EHsc /utf-8)
  set_property(TARGET bp-test-host-lib PROPERTY MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
  target_link_libraries(bp-test-host-lib PUBLIC user32)
  bp_use_rust_runtime(bp-test-host-lib)
  set(_test_data "${CMAKE_BINARY_DIR}/host-test-data")
  file(MAKE_DIRECTORY "${_test_data}/runtime/mods" "${_test_data}/runtime/examples" "${_test_data}/lifecycle/mods" "${_test_data}/api_root")
  file(COPY tests/fixture DESTINATION "${_test_data}")
  file(COPY tests/api_root/mods DESTINATION "${_test_data}/api_root")
  file(COPY tests/lifecycle/mods DESTINATION "${_test_data}/lifecycle")
  foreach(root runtime api_root lifecycle)
    file(COPY lua/bp DESTINATION "${_test_data}/${root}/lib")
    foreach(shared protocol names nettime netstats)
      configure_file("shared/${shared}.lua" "${_test_data}/${root}/lib/bp/mp/${shared}.lua" COPYONLY)
    endforeach()
  endforeach()
  file(COPY core/bp-lua.ini DESTINATION "${_test_data}/runtime")
  foreach(group singleplayer examples)
    file(COPY "mods/${group}/" DESTINATION "${_test_data}/runtime/examples")
  endforeach()
  file(GLOB _runtime_mods "${CMAKE_CURRENT_SOURCE_DIR}/mods/examples/*.lua")
  file(COPY ${_runtime_mods} DESTINATION "${_test_data}/runtime/mods")
  foreach(name native host api runtime lifecycle)
    add_executable(bp-test-${name} "tests/test_${name}.cpp")
    target_link_libraries(bp-test-${name} PRIVATE bp-test-host-lib)
    target_compile_options(bp-test-${name} PRIVATE /W3 /EHsc /utf-8)
    set_property(TARGET bp-test-${name} PROPERTY MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
    if(name STREQUAL "host")
      set(root fixture)
    elseif(name STREQUAL "api")
      set(root api_root)
    else()
      set(root ${name})
    endif()
    add_test(NAME bp-${name} COMMAND bp-test-${name} "${_test_data}/${root}")
    set_tests_properties(bp-${name} PROPERTIES TIMEOUT 30)
  endforeach()
  add_executable(bp-test-platform tests/test_platform_windows.cpp core/host/platform_win.cpp)
  target_compile_definitions(bp-test-platform PRIVATE WIN32 _WIN32 NOMINMAX _CRT_SECURE_NO_WARNINGS)
  target_compile_options(bp-test-platform PRIVATE /W3 /EHsc /utf-8)
  set_property(TARGET bp-test-platform PROPERTY MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
  target_link_libraries(bp-test-platform PRIVATE user32)
  add_test(NAME bp-platform COMMAND bp-test-platform)
  set_tests_properties(bp-platform PROPERTIES TIMEOUT 30)
  add_executable(bp-test-mission-input tests/hotfix/test_mission_input.cpp)
  target_compile_options(bp-test-mission-input PRIVATE /W3 /EHsc /utf-8)
  set_property(TARGET bp-test-mission-input PROPERTY MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
  add_test(NAME bp-mission-input COMMAND bp-test-mission-input)
  set_tests_properties(bp-mission-input PROPERTIES TIMEOUT 30)
  add_executable(bp-test-compat tests/test_compat.cpp)
  target_include_directories(bp-test-compat PRIVATE core/host)
  target_compile_options(bp-test-compat PRIVATE /W3 /EHsc /utf-8)
  add_test(NAME bp-compat COMMAND bp-test-compat)
  set_tests_properties(bp-compat PROPERTIES TIMEOUT 30)
  add_custom_target(bp-host-tests DEPENDS bp-test-compat bp-test-native bp-test-host bp-test-api bp-test-runtime bp-test-lifecycle bp-test-platform bp-test-mission-input)
endif()

if(BP_BUILD_TESTS AND WIN32)
 add_executable(bp-test-focus-policy tests/test_focus_policy.cpp)
 target_include_directories(bp-test-focus-policy PRIVATE core/game)
 add_test(NAME bp-focus-policy COMMAND bp-test-focus-policy)
 add_dependencies(bp-host-tests bp-test-focus-policy)
endif()
