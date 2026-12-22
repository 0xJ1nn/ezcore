# SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

# Locates the pinned libretro-common headers for a CMake build of the runtime.
#
# Included by runtime/CMakeLists.txt (every platform's runtime build) and by
# cmake/ezcore_bundle.cmake (the desktop app builds that compile the runtime
# in-tree), so both read the same rule and the same pin.
#
# Order:
#   1. runtime/external/libretro-common/include/libretro.h, when the tree is
#      there. It WINS: it is what a previous fetch produced, and nothing here
#      may shadow it.
#   2. Otherwise the headers are fetched into the build tree by
#      scripts/fetch_headers.py, the same script every other build path calls.
#      The pin is runtime/libretro-common.json and the script refuses anything
#      but that commit, so no platform gets a different header.
#
# Set EZCORE_FETCH_HEADERS=OFF to refuse the fetch: a build host without
# network access then fails with the reason instead of a missing header.
#
# After this module: EZCORE_LIBRETRO_COMMON_INCLUDE is the include directory
# and EZCORE_LIBRETRO_HEADER the pinned header, when the headers are available.
# When they are not, both are unset and EZCORE_LIBRETRO_COMMON_ERROR says why;
# this module never stops the configure itself, because the runtime build must
# and the app bundle only must for Profile and Release (see ezcore_bundle.cmake).
#
# Python 3 (with git) is what fetches; the Windows build already needs both for
# the Flutter tooling, and MSYS2 provides them for the MinGW leg. No shell is
# involved, so the step runs unchanged under PowerShell, MSVC or Ninja.

include_guard(DIRECTORY)

if(NOT DEFINED EZCORE_LIBRETRO_COMMON_INCLUDE)
  set(EZCORE_LIBRETRO_COMMON_VENDORED
      "${CMAKE_CURRENT_LIST_DIR}/../runtime/external/libretro-common"
      CACHE PATH "libretro-common headers produced by scripts/build_core.sh --fetch-headers")
  if(EXISTS "${EZCORE_LIBRETRO_COMMON_VENDORED}/include/libretro.h")
    set(EZCORE_LIBRETRO_COMMON_INCLUDE
        "${EZCORE_LIBRETRO_COMMON_VENDORED}/include")
  else()
    option(EZCORE_FETCH_HEADERS
      "Fetch the pinned libretro-common when no vendored tree is present" ON)
    if(NOT EZCORE_FETCH_HEADERS)
      string(CONCAT EZCORE_LIBRETRO_COMMON_ERROR
        "libretro.h is not vendored (runtime/external/libretro-common) and "
        "EZCORE_FETCH_HEADERS is OFF. Run scripts/build_core.sh "
        "--fetch-headers, or configure with -DEZCORE_FETCH_HEADERS=ON to let "
        "the build fetch the pinned commit.")
    else()
      find_program(EZCORE_PYTHON3 NAMES python3 python)
      if(NOT EZCORE_PYTHON3)
        string(CONCAT EZCORE_LIBRETRO_COMMON_ERROR
          "libretro.h is not vendored and no python3 was found to fetch the "
          "pinned commit with. Run scripts/build_core.sh --fetch-headers.")
      else()
        execute_process(
          COMMAND "${EZCORE_PYTHON3}"
                  "${CMAKE_CURRENT_LIST_DIR}/../scripts/fetch_headers.py"
                  --dest "${CMAKE_BINARY_DIR}/libretro-common"
          RESULT_VARIABLE _ezcore_fetch_result
          OUTPUT_VARIABLE _ezcore_fetch_out
          ERROR_VARIABLE _ezcore_fetch_err)
        if(_ezcore_fetch_result EQUAL 0)
          set(EZCORE_LIBRETRO_COMMON_INCLUDE
              "${CMAKE_BINARY_DIR}/libretro-common/include")
        else()
          string(CONCAT EZCORE_LIBRETRO_COMMON_ERROR
            "fetching the pinned libretro-common failed (scripts/fetch_headers.py "
            "exit ${_ezcore_fetch_result}): ${_ezcore_fetch_out}${_ezcore_fetch_err}")
        endif()
      endif()
    endif()
  endif()
  if(EZCORE_LIBRETRO_COMMON_INCLUDE)
    set(EZCORE_LIBRETRO_HEADER "${EZCORE_LIBRETRO_COMMON_INCLUDE}/libretro.h")
    message(STATUS "libretro-common headers: ${EZCORE_LIBRETRO_COMMON_INCLUDE}")
  else()
    message(STATUS "libretro-common headers: unavailable (${EZCORE_LIBRETRO_COMMON_ERROR})")
  endif()
endif()
