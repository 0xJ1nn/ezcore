# SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

# Desktop bundle assembly shared by the Windows and Linux CMake builds: the C
# runtime, the crash-containment host and the cores each OS promises to ship.
# Include from <platform>/CMakeLists.txt once EZCORE_BUNDLE_ROOT (the install
# prefix, i.e. the directory holding the app executable) is final:
#
#   set(EZCORE_BUNDLE_ROOT "${CMAKE_INSTALL_PREFIX}")
#   include("${CMAKE_CURRENT_SOURCE_DIR}/../cmake/ezcore_bundle.cmake")
#
# Layout produced, which is exactly what the Dart side reads:
#   <exeDir>/libezcore_runtime.{dll,so}   RepoLayout.bundledRuntimeLib
#   <exeDir>/ezcore_core_host{.exe,}       runtime_loader.resolveCoreHostPath
#   <exeDir>/cores/<id>/<id>_libretro.*   RepoLayout.bundledCoreRoots
#
# A missing runtime source tree, MinGW toolchain or core artifact is a
# configure-time WARNING in a Debug build, so a checkout without those still
# builds the Flutter shell for development. A Profile or Release build is what
# a user installs, so there the same conditions are errors: shipping a bundle
# whose runtime or bundled cores are silently absent is a broken app that only
# fails when someone tries to play.

get_filename_component(EZCORE_REPO_ROOT "${CMAKE_CURRENT_LIST_DIR}/.." ABSOLUTE)
set(EZCORE_RUNTIME_SRC_DIR "${EZCORE_REPO_ROOT}/runtime")
set(EZCORE_RUNTIME_OUT_DIR "${CMAKE_BINARY_DIR}/runtime-host")
# The runtime headers are located (or fetched at the pinned commit) by the
# same module the runtime build itself includes, so a clean checkout needs no
# manual step here either. It never stops the configure: what a missing header
# costs still depends on the build type, below.
include("${EZCORE_REPO_ROOT}/cmake/ezcore_libretro_common.cmake")
set(EZCORE_RUNTIME_HDR "${EZCORE_LIBRETRO_HEADER}")
# Every install() below is Runtime only, and the Flutter tool installs the
# Runtime component for each of Debug, Profile and Release, so the build type
# is what separates a development bundle from a shippable one. A multi-config
# generator (Visual Studio on Windows) has no build type at configure time: it
# names the configuration per build and install, so there the reasons are
# recorded and raised by the install-time check at the end of this file.
set(EZCORE_BUNDLE_PROBLEMS "")
get_property(EZCORE_BUNDLE_MULTI_CONFIG GLOBAL PROPERTY GENERATOR_IS_MULTI_CONFIG)
if(EZCORE_BUNDLE_MULTI_CONFIG)
  set(EZCORE_BUNDLE_STRICT OFF)
elseif(CMAKE_BUILD_TYPE MATCHES "Debug" OR NOT CMAKE_BUILD_TYPE)
  set(EZCORE_BUNDLE_STRICT OFF)
else()
  set(EZCORE_BUNDLE_STRICT ON)
endif()

if(NOT EZCORE_BUNDLE_ROOT)
  message(FATAL_ERROR "ezcore_bundle.cmake needs EZCORE_BUNDLE_ROOT set")
endif()

# bundle_problem(<message parts...>) -> record a reason the bundle is
# incomplete, and stop a Profile or Release build right here. The parts are
# joined without separators, so a reason written across several arguments reads
# as one sentence.
function(bundle_problem)
  string(CONCAT _message ${ARGN})
  if(EZCORE_BUNDLE_STRICT)
    message(FATAL_ERROR "ezcore: ${_message}")
  endif()
  if(EZCORE_BUNDLE_MULTI_CONFIG)
    list(APPEND EZCORE_BUNDLE_PROBLEMS "${_message}")
    set(EZCORE_BUNDLE_PROBLEMS "${EZCORE_BUNDLE_PROBLEMS}" PARENT_SCOPE)
  endif()
  message(WARNING "ezcore: ${_message}")
endfunction()

# --- Runtime library and crash-containment host -----------------------------

if(WIN32)
  # The runtime is C11 and uses <stdatomic.h> with _Atomic types. MSVC (Visual
  # Studio 17 2022, 19.44) refuses those without /experimental:c11atomics and
  # then rejects atomic_load() on a plain int in src/ezcore_loop.c, so the
  # runtime is compiled by MinGW GCC in its own configure step. -static keeps
  # libgcc/libwinpthread out of the bundle: the remaining imports are Windows
  # system DLLs only (verified with objdump -p).
  set(EZCORE_MINGW_ROOT "" CACHE PATH
    "MinGW-w64 root holding bin/gcc.exe (default: $EZCORE_MINGW_ROOT, then PATH)")
  set(_mingw_hints "")
  if(EZCORE_MINGW_ROOT)
    list(APPEND _mingw_hints "${EZCORE_MINGW_ROOT}/bin")
  endif()
  if(DEFINED ENV{EZCORE_MINGW_ROOT} AND NOT "$ENV{EZCORE_MINGW_ROOT}" STREQUAL "")
    list(APPEND _mingw_hints "$ENV{EZCORE_MINGW_ROOT}/bin")
  endif()
  find_program(EZCORE_MINGW_GCC NAMES gcc gcc.exe HINTS ${_mingw_hints})
  find_program(EZCORE_MINGW_MAKE NAMES mingw32-make mingw32-make.exe HINTS ${_mingw_hints})
  find_program(EZCORE_NINJA NAMES ninja ninja.exe)

  if(EXISTS "${EZCORE_RUNTIME_HDR}" AND EZCORE_MINGW_GCC AND (EZCORE_NINJA OR EZCORE_MINGW_MAKE))
    if(EZCORE_NINJA)
      set(_rt_generator Ninja)
      set(_rt_make_program "${EZCORE_NINJA}")
    else()
      set(_rt_generator "MinGW Makefiles")
      set(_rt_make_program "${EZCORE_MINGW_MAKE}")
    endif()
    set(EZCORE_RUNTIME_DLL "${EZCORE_RUNTIME_OUT_DIR}/libezcore_runtime.dll")
    set(EZCORE_CORE_HOST_EXE "${EZCORE_RUNTIME_OUT_DIR}/ezcore_core_host.exe")
    # The runtime gets its own configure (MinGW + Ninja) because the Flutter
    # project is generated by Visual Studio and its generator cannot be reused.
    file(GLOB_RECURSE _rt_sources
      "${EZCORE_RUNTIME_SRC_DIR}/src/*.c"
      "${EZCORE_RUNTIME_SRC_DIR}/src/*.h"
      "${EZCORE_RUNTIME_SRC_DIR}/host/*.c"
      "${EZCORE_RUNTIME_SRC_DIR}/host/*.h"
      "${EZCORE_RUNTIME_SRC_DIR}/include/*.h")
    add_custom_command(
      OUTPUT "${EZCORE_RUNTIME_DLL}" "${EZCORE_CORE_HOST_EXE}"
      DEPENDS ${_rt_sources}
              "${EZCORE_RUNTIME_SRC_DIR}/CMakeLists.txt"
              "${EZCORE_RUNTIME_HDR}"
      COMMAND "${CMAKE_COMMAND}"
        -G "${_rt_generator}"
        "-DCMAKE_MAKE_PROGRAM=${_rt_make_program}"
        -DCMAKE_BUILD_TYPE=Release
        "-DCMAKE_C_COMPILER=${EZCORE_MINGW_GCC}"
        -DCMAKE_SHARED_LINKER_FLAGS=-static
        -DCMAKE_EXE_LINKER_FLAGS=-static
        -S "${EZCORE_RUNTIME_SRC_DIR}"
        -B "${EZCORE_RUNTIME_OUT_DIR}"
      COMMAND "${CMAKE_COMMAND}" --build "${EZCORE_RUNTIME_OUT_DIR}"
        --target ezcore_runtime ezcore_core_host
      COMMENT "Building the ezCORE runtime and core host with MinGW GCC"
      VERBATIM)
    add_custom_target(ezcore_runtime_host ALL
      DEPENDS "${EZCORE_RUNTIME_DLL}" "${EZCORE_CORE_HOST_EXE}")
    add_dependencies(${BINARY_NAME} ezcore_runtime_host)
    # Both files sit right beside ezcore.exe, where the app looks for them.
    install(FILES "${EZCORE_RUNTIME_DLL}" "${EZCORE_CORE_HOST_EXE}"
      DESTINATION "${EZCORE_BUNDLE_ROOT}" COMPONENT Runtime)
  else()
    if(NOT EZCORE_LIBRETRO_HEADER)
      bundle_problem(
        "the runtime headers are unavailable (${EZCORE_LIBRETRO_COMMON_ERROR}), "
        "so the bundle gets no libezcore_runtime.dll.")
    elseif(NOT EZCORE_MINGW_GCC)
      bundle_problem(
        "no MinGW GCC found (set EZCORE_MINGW_ROOT or put it on PATH), "
        "so the bundle gets no libezcore_runtime.dll. MSVC cannot compile the runtime's C11 atomics.")
    else()
      bundle_problem(
        "no Ninja or mingw32-make found for the MinGW toolchain, "
        "so the bundle gets no libezcore_runtime.dll.")
    endif()
  endif()
else()
  # Linux: the host compiler builds the runtime in-tree, so the runtime library
  # and the core host land in the same build and install tree as the app. The
  # subdirectory is excluded from ALL so the runtime's own test and fixture
  # targets (built by scripts/build_runtime.sh) do not join every app build;
  # the dependency target below keeps the two shipped binaries built.
  if(EXISTS "${EZCORE_RUNTIME_HDR}")
    add_subdirectory("${EZCORE_RUNTIME_SRC_DIR}" "${EZCORE_RUNTIME_OUT_DIR}" EXCLUDE_FROM_ALL)
    add_custom_target(ezcore_bundle_natives ALL
      DEPENDS ezcore_runtime ezcore_core_host)
    install(TARGETS ezcore_runtime ezcore_core_host
      RUNTIME DESTINATION "${EZCORE_BUNDLE_ROOT}"
      LIBRARY DESTINATION "${EZCORE_BUNDLE_ROOT}"
      COMPONENT Runtime)
  else()
    if(NOT EZCORE_LIBRETRO_HEADER)
      bundle_problem(
        "the runtime headers are unavailable (${EZCORE_LIBRETRO_COMMON_ERROR}), "
        "so the bundle gets no libezcore_runtime.so.")
    endif()
  endif()
endif()

# --- Cores this platform bundles --------------------------------------------
# The manifests decide: delivery.<os> == "bundled". Only a core whose artifact
# is already staged is installed; a missing one is a warning, never a configure
# error, so a dev build without cores still succeeds.

if(WIN32)
  set(EZCORE_OS_KEY windows)
  set(EZCORE_CORE_SUFFIX .dll)
  set(_ezcore_default_cores "${EZCORE_REPO_ROOT}/native/cores-windows-x64")
else()
  set(EZCORE_OS_KEY linux)
  set(EZCORE_CORE_SUFFIX .so)
  set(_ezcore_default_cores "${EZCORE_REPO_ROOT}/native/cores-linux-x64")
endif()
# Precedence: EZCORE_CORES_DIR from the environment, then the staged tree for
# this platform. A normal variable (not a cache entry) so a changed environment
# is honoured on the next configure instead of being shadowed by a stale cache.
set(EZCORE_CORES_DIR "${_ezcore_default_cores}")
if(DEFINED ENV{EZCORE_CORES_DIR} AND NOT "$ENV{EZCORE_CORES_DIR}" STREQUAL "")
  set(EZCORE_CORES_DIR "$ENV{EZCORE_CORES_DIR}")
endif()
set(EZCORE_CORES_DEST_DIR "${EZCORE_BUNDLE_ROOT}/cores")

if(CMAKE_VERSION VERSION_LESS 3.19)
  message(WARNING
    "ezcore: CMake ${CMAKE_VERSION} cannot read core manifests (3.19 needed), so no cores are bundled.")
else()
  file(GLOB _ezcore_manifests "${EZCORE_REPO_ROOT}/cores/*/manifest.json")
  foreach(_manifest IN LISTS _ezcore_manifests)
    file(READ "${_manifest}" _manifest_json)
    string(JSON _core_id GET "${_manifest_json}" id)
    string(JSON _delivery ERROR_VARIABLE _delivery_error
      GET "${_manifest_json}" delivery "${EZCORE_OS_KEY}")
    if(_delivery_error OR NOT _delivery STREQUAL "bundled")
      continue() # no bundled promise for this OS
    endif()
    file(GLOB _core_libs "${EZCORE_CORES_DIR}/${_core_id}/*_libretro${EZCORE_CORE_SUFFIX}")
    if(NOT _core_libs)
      bundle_problem(
        "core '${_core_id}' is bundled for ${EZCORE_OS_KEY} but has no artifact in "
        "${EZCORE_CORES_DIR}, so the bundle ships without it.")
      continue()
    endif()
    list(GET _core_libs 0 _core_lib)
    install(FILES "${_core_lib}"
      DESTINATION "${EZCORE_CORES_DEST_DIR}/${_core_id}" COMPONENT Runtime)
  endforeach()
endif()

# --- Deferred report for a multi-config install -----------------------------
# A multi-config generator names the configuration only at build and install
# time, so a Profile or Release install is where an incomplete bundle becomes an
# error. The install script runs on its own and cannot call bundle_problem(), so
# the reasons are spliced into it as a CMake list literal.
if(EZCORE_BUNDLE_MULTI_CONFIG AND EZCORE_BUNDLE_PROBLEMS)
  string(REPLACE "\\" "\\\\" _problems_literal "${EZCORE_BUNDLE_PROBLEMS}")
  string(REPLACE "\"" "\\\"" _problems_literal "${_problems_literal}")
  string(REPLACE ";" "\";\"" _problems_literal "${_problems_literal}")
  install(CODE "
if(CMAKE_INSTALL_CONFIG_NAME MATCHES \"^(Profile|Release)$\")
  set(_ezcore_problems \"${_problems_literal}\")
  foreach(_ezcore_problem IN LISTS _ezcore_problems)
    message(FATAL_ERROR \"ezcore: \${CMAKE_INSTALL_CONFIG_NAME} bundle: \${_ezcore_problem}\")
  endforeach()
endif()" COMPONENT Runtime)
endif()
