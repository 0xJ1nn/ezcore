# SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception
#
# ezview — windowed and headless debug player for one libretro core, driven by
# the same native run loop the app uses. Build it with:
#   cmake -S runtime -B build/ev -G Ninja -DCMAKE_C_COMPILER=gcc \
#         -DEZCORE_BUILD_EZVIEW=ON
#
# SDL3 is a build-time fetch pinned to a release tag; nothing is vendored into
# the tree. It is built static so a build tree needs no SDL runtime beside it.

include(FetchContent)

set(SDL_SHARED          OFF CACHE BOOL "" FORCE)
set(SDL_STATIC          ON  CACHE BOOL "" FORCE)
set(SDL_TEST_LIBRARY    OFF CACHE BOOL "" FORCE)
set(SDL_TESTS           OFF CACHE BOOL "" FORCE)
set(SDL_EXAMPLES        OFF CACHE BOOL "" FORCE)
set(SDL_INSTALL         OFF CACHE BOOL "" FORCE)
set(SDL_DISABLE_INSTALL_DOCS ON CACHE BOOL "" FORCE)

FetchContent_Declare(sdl3
  GIT_REPOSITORY https://github.com/libsdl-org/SDL.git
  GIT_TAG        release-3.4.22
  GIT_SHALLOW    TRUE)

FetchContent_MakeAvailable(sdl3)

add_executable(ezview
  ezview.c
  png_write.c
)
target_link_libraries(ezview PRIVATE ezcore_runtime SDL3::SDL3-static)
if(NOT MSVC)
  target_link_libraries(ezview PRIVATE m)
endif()

# Windows resolves DLLs beside the executable, not in the build root, so the
# runtime (and the synthetic core for the smoke test) are copied next to the
# player. POSIX targets find them through the build-tree rpath instead.
if(WIN32)
  add_custom_command(TARGET ezview POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E copy_if_different
            $<TARGET_FILE:ezcore_runtime> $<TARGET_FILE_DIR:ezview>)
endif()

# The smoke test drives the player over stdin against the deterministic
# synthetic core the runtime's other tests already build. Nothing here is game
# content: the fixture is a two-line text file, and the script is a plain list
# of control commands.
if(TARGET synth_libretro)
  add_dependencies(ezview synth_libretro)
  file(WRITE "${CMAKE_CURRENT_BINARY_DIR}/ezview_smoke_script.txt"
       "run 30\nscreenshot a\npress start\nrun 30\nsave 1\nload 1\n"
       "stats\nlog 5\nquit\n")
  # execute_process feeds the script on stdin, which a plain add_test COMMAND
  # cannot do portably. The exit code, the screenshot's PNG signature and the
  # absence of any failed reply are all checked here.
  file(WRITE "${CMAKE_CURRENT_BINARY_DIR}/ezview_smoke.cmake"
"if(NOT DEFINED EZVIEW_EXE OR NOT DEFINED EZVIEW_CORE OR NOT DEFINED EZVIEW_CONTENT OR NOT DEFINED EZVIEW_OUT OR NOT DEFINED EZVIEW_SCRIPT)\n\
  message(FATAL_ERROR \"ezview_smoke: missing -D arguments\")\n\
endif()\n\
file(REMOVE_RECURSE \"\${EZVIEW_OUT}\")\n\
file(MAKE_DIRECTORY \"\${EZVIEW_OUT}\")\n\
execute_process(\n\
  COMMAND \"\${EZVIEW_EXE}\" --core \"\${EZVIEW_CORE}\" --content \"\${EZVIEW_CONTENT}\"\n\
          --headless --control stdio --frames 90 --out \"\${EZVIEW_OUT}\"\n\
  INPUT_FILE \"\${EZVIEW_SCRIPT}\"\n\
  OUTPUT_VARIABLE out\n\
  ERROR_VARIABLE  err\n\
  RESULT_VARIABLE rc)\n\
message(\"\${out}\")\n\
if(NOT rc EQUAL 0)\n\
  message(FATAL_ERROR \"ezview_smoke: exit code \${rc}\n\${err}\")\n\
endif()\n\
if(out MATCHES \"\\\"ok\\\":false\")\n\
  message(FATAL_ERROR \"ezview_smoke: a command was refused\n\${out}\")\n\
endif()\n\
file(READ \"\${EZVIEW_OUT}/a.png\" png HEX LIMIT 8)\n\
string(TOLOWER \"\${png}\" png_lower)\n\
if(NOT png_lower STREQUAL \"89504e470d0a1a0a\")\n\
  message(FATAL_ERROR \"ezview_smoke: a.png is not a PNG\")\n\
endif()\n\
if(NOT EXISTS \"\${EZVIEW_OUT}/run.json\")\n\
  message(FATAL_ERROR \"ezview_smoke: run.json was not written\")\n\
endif()\n\
message(STATUS \"ezview_smoke: all replies ok, a.png valid, run.json written\")\n")
  add_test(NAME ezview_smoke
    COMMAND ${CMAKE_COMMAND}
      -DEZVIEW_EXE=$<TARGET_FILE:ezview>
      -DEZVIEW_CORE=$<TARGET_FILE:synth_libretro>
      -DEZVIEW_CONTENT=${CMAKE_CURRENT_SOURCE_DIR}/../../test/ezplay_content.synth
      -DEZVIEW_OUT=${CMAKE_CURRENT_BINARY_DIR}/ezview_smoke_out
      -DEZVIEW_SCRIPT=${CMAKE_CURRENT_BINARY_DIR}/ezview_smoke_script.txt
      -P ${CMAKE_CURRENT_BINARY_DIR}/ezview_smoke.cmake)

  # The control channel drives every port, not only player one: a four-pad
  # session needs it, and a release on the wrong port would leave a button
  # held forever. The synthetic all-ports core reports each port's state.
  if(PYTHON3_EXECUTABLE)
    add_test(NAME ezview_ports
      COMMAND ${PYTHON3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/test_ezview_ports.py
      WORKING_DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR})
    set_tests_properties(ezview_ports PROPERTIES
      ENVIRONMENT "EZPLAY_BUILD_DIR=${CMAKE_BINARY_DIR};EZVIEW_BIN=$<TARGET_FILE:ezview>")
    add_dependencies(ezview synth_all_ports_libretro)
  endif()
endif()
