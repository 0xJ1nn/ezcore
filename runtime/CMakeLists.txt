# SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

cmake_minimum_required(VERSION 3.21)
project(ezcore_runtime C)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)

# libretro-common headers: the vendored tree when scripts/build_core.sh
# --fetch-headers produced one, otherwise the pinned commit fetched into the
# build tree (see cmake/ezcore_libretro_common.cmake for the order and why).
# Set EZCORE_FETCH_HEADERS=OFF to refuse the download (a build host without
# network access fails loudly instead of silently).
include("${CMAKE_CURRENT_SOURCE_DIR}/../cmake/ezcore_libretro_common.cmake")
if(NOT EZCORE_LIBRETRO_COMMON_INCLUDE)
  message(FATAL_ERROR "ezcore: ${EZCORE_LIBRETRO_COMMON_ERROR}")
endif()

# Platform seams: exactly one dynamic loader and one video-lock implementation
# per target OS. The video lock is used only by the desktop texture bridge.
if(WIN32)
  set(EZCORE_DYNLOAD_SRC src/dynload_win32.c)
  set(EZCORE_VIDEO_LOCK_SRC src/ezcore_video_lock_win32.c)
  set(EZCORE_FILE_REPLACE_SRC src/ezcore_file_replace_win32.c)
  set(EZCORE_PATH_SRC src/ezcore_path_win32.c)
else()
  set(EZCORE_DYNLOAD_SRC src/dynload_posix.c)
  set(EZCORE_VIDEO_LOCK_SRC src/ezcore_video_lock_posix.c)
  set(EZCORE_FILE_REPLACE_SRC src/ezcore_file_replace_posix.c)
  set(EZCORE_PATH_SRC src/ezcore_path_posix.c)
endif()

# GPU render context (the GPU render-context design). ezcore_gpu.c is the only file that
# knows which backend is in play; exactly one *_platform backend is compiled in
# per platform, and the Vulkan backend is portable because it goes through the
# loader rather than linking libvulkan. No EGL/GLES/Vulkan library is linked
# here on purpose -- see the comment at the top of ezcore_gpu_egl.c.
if(WIN32)
  set(EZCORE_GPU_BACKEND src/ezcore_gpu_wgl.c)
elseif(APPLE)
  set(EZCORE_GPU_BACKEND src/ezcore_gpu_cgl.c)
else()
  set(EZCORE_GPU_BACKEND src/ezcore_gpu_egl.c)
endif()

# The path seam as its own small library, so a test core built without the
# runtime can still open a file by a UTF-8 path on every platform.
add_library(ezcore_path_only STATIC ${EZCORE_PATH_SRC})
target_include_directories(ezcore_path_only PUBLIC src)

add_library(ezcore_runtime SHARED
  src/runtime.c
  src/ezcore_audio.c
  src/ezcore_video.c
  src/ezcore_loop.c
  src/ezcore_content_map.c
  src/ezcore_gpu.c
  src/ezcore_gpu_vulkan.c
  src/ezcore_video_texture.c
  ${EZCORE_VIDEO_LOCK_SRC}
  ${EZCORE_GPU_BACKEND}
  ${EZCORE_DYNLOAD_SRC}
  ${EZCORE_FILE_REPLACE_SRC}
)
target_link_libraries(ezcore_runtime PRIVATE ezcore_path_only)
target_include_directories(ezcore_runtime PUBLIC
  include
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
# miniaudio's implementation lives in ezcore_audio.c alone; only that file
# sees the single-header library. Threads and dl are needed by its backends
# on POSIX; MSVC ignores dl and uses its own threading primitives.
target_include_directories(ezcore_runtime PRIVATE external/miniaudio)
find_package(Threads REQUIRED)
if(MSVC)
  target_link_libraries(ezcore_runtime PRIVATE Threads::Threads ${CMAKE_DL_LIBS})
else()
  target_link_libraries(ezcore_runtime PRIVATE Threads::Threads ${CMAKE_DL_LIBS} m)
endif()
if(MINGW)
  # Threads is libwinpthread on a MinGW target, and it also carries
  # clock_gettime/nanosleep, which the C library does not. A shared library
  # records its dependencies in the import table, so the executables that link
  # it need it named too, or they fail at link with clock_gettime64 and
  # nanosleep64 undefined.
  target_link_libraries(ezcore_runtime PUBLIC Threads::Threads)
endif()
if(APPLE)
  set_target_properties(ezcore_runtime PROPERTIES SUFFIX ".dylib")
endif()
if(IOS)
  # miniaudio includes <AVFoundation/AVFoundation.h> and declares an
  # Objective-C notification handler on iOS, so ezcore_audio.c must compile
  # as Objective-C and link the Apple audio frameworks.
  set_source_files_properties(src/ezcore_audio.c PROPERTIES
    COMPILE_OPTIONS "-x;objective-c"
  )
  target_compile_definitions(ezcore_runtime PRIVATE MA_NO_RUNTIME_LINKING)
  target_link_libraries(ezcore_runtime PRIVATE
    "-framework Foundation"
    "-framework AVFoundation"
    "-framework AudioToolbox"
    "-framework CoreAudio"
  )
endif()
if(ANDROID)
  # ANativeWindow_* lives in libandroid.so. Without it the shared library fails
  # to link (--no-undefined) and the Android leg of the runtime build stops.
  target_link_libraries(ezcore_runtime PRIVATE android)
endif()

# Android video texture bridge: the pure row blit and the attach/present state
# machine run on every host; only ANativeWindow locking is Android-specific.
add_executable(test_video_blit test/test_video_blit.c)
target_link_libraries(test_video_blit PRIVATE ezcore_runtime)
target_include_directories(test_video_blit PRIVATE include)
add_test(NAME video_blit COMMAND test_video_blit)

# The run loop presents into an attached window on its own thread: every frame
# reaches the window, a mid-game size change is followed, fast-forward stays
# within the presentation limit, and detach waits for an in-progress present.
# A fake window table replaces ANativeWindow so this runs on every host.
add_executable(test_video_loop test/test_video_loop.c)
target_link_libraries(test_video_loop PRIVATE ezcore_runtime)
target_include_directories(test_video_loop PRIVATE include src)
add_dependencies(test_video_loop synth_libretro synth_dynamic_av_libretro)
add_test(NAME video_loop
  COMMAND test_video_loop
    $<TARGET_FILE:synth_libretro>
    $<TARGET_FILE:synth_dynamic_av_libretro>)

# --- Synthetic test core (deterministic, no ROMs needed) ---
add_library(synth_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_include_directories(synth_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_libretro PROPERTIES SUFFIX ".dylib")
endif()

# Variants used to verify that optional libretro entry points may be absent.
add_library(synth_audio_head_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_audio_head_libretro PRIVATE
  EZCORE_SYNTH_AUDIO_HEAD_ONLY
)
target_include_directories(synth_audio_head_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_audio_head_libretro PROPERTIES SUFFIX ".dylib")
endif()

add_library(synth_no_cheat_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_no_cheat_libretro PRIVATE
  EZCORE_SYNTH_NO_CHEAT
)
target_include_directories(synth_no_cheat_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_no_cheat_libretro PROPERTIES SUFFIX ".dylib")
endif()

add_library(synth_no_reset_cheat_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_no_reset_cheat_libretro PRIVATE
  EZCORE_SYNTH_NO_CHEAT_RESET
)
target_include_directories(synth_no_reset_cheat_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_no_reset_cheat_libretro PROPERTIES SUFFIX ".dylib")
endif()

add_library(synth_no_set_cheat_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_no_set_cheat_libretro PRIVATE
  EZCORE_SYNTH_NO_CHEAT_SET
)
target_include_directories(synth_no_set_cheat_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_no_set_cheat_libretro PROPERTIES SUFFIX ".dylib")
endif()

# A synthetic core that only renders and produces audio when the frontend
# hands it a directory containing a marker file. It verifies that a container
# can be presented to a core as an expanded location while the original file
# still supplies the harness's content identity.
add_library(synth_dir_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_dir_libretro PRIVATE EZCORE_SYNTH_REQUIRE_DIR)
target_include_directories(synth_dir_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_dir_libretro PROPERTIES SUFFIX ".dylib")
endif()

# A core that publishes a writable memory map and applies plain
# address/value cheat codes to it. The app's cheat search reads a value here,
# builds a code for the address, and proves the write through the runtime's
# cheat entry point.
add_library(synth_memory_libretro SHARED
  test/synth_core/synth_memory_core.c
)
target_include_directories(synth_memory_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_memory_libretro PROPERTIES SUFFIX ".dylib")
endif()

# A core with no save states at all (retro_serialize_size returns 0), like the
# LCD-handheld core. The app must learn this from OPEN, so the snapshot
# affordance can be withheld instead of failing after a tap.
add_library(synth_no_save_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_no_save_libretro PRIVATE
  EZCORE_SYNTH_NO_SAVE
)
target_include_directories(synth_no_save_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_no_save_libretro PROPERTIES SUFFIX ".dylib")
endif()

# A core with its own resampler: it asks the frontend for the device rate at
# load time and reports its hardware clock when nobody answers. The colour
# handheld core behaves exactly this way, and the unanswered case is not a
# harmless default -- it produced a 2 MHz rate that no audio device opens.
add_library(synth_target_rate_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_target_rate_libretro PRIVATE
  EZCORE_SYNTH_TARGET_RATE
)
target_include_directories(synth_target_rate_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_target_rate_libretro PROPERTIES SUFFIX ".dylib")
endif()

# A core whose snapshot size grows after content is mounted, the way
# DOSBox-pure's does: the harness must ask for the size at the save point, not
# reuse the boot size, or serialization fails on a core that can save fine.
add_library(synth_growing_save_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_growing_save_libretro PRIVATE
  EZCORE_SYNTH_GROWING_SAVE
)
target_include_directories(synth_growing_save_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_growing_save_libretro PROPERTIES SUFFIX ".dylib")
endif()

# A core that starts its emulation thread on the first frame and reports its
# serialization size only after that frame. The harness must ask again once
# the core is running, while a core that never reports a size still fails.
add_library(synth_lazy_save_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_lazy_save_libretro PRIVATE
  EZCORE_SYNTH_LAZY_SAVE
)
target_include_directories(synth_lazy_save_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_lazy_save_libretro PROPERTIES SUFFIX ".dylib")
endif()

# A core that reports a snapshot size but cannot serialize. The harness must
# record the save-state failure without throwing away the frame and audio
# evidence gathered before and after the failed snapshot.
add_library(synth_save_fail_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_save_fail_libretro PRIVATE
  EZCORE_SYNTH_SAVE_FAIL
)
target_include_directories(synth_save_fail_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_save_fail_libretro PROPERTIES SUFFIX ".dylib")
endif()

# A core whose first frame after loading a snapshot differs in one pixel
# because the render surface is not part of the serialized state. The harness
# must let that frame settle without excusing a real state divergence.
add_library(synth_volatile_frame_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_volatile_frame_libretro PRIVATE
  EZCORE_SYNTH_VOLATILE_FRAME
)
target_include_directories(synth_volatile_frame_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
# A core whose first two frames after loading a snapshot differ for the same
# reason. The harness must settle a bounded window, not a fixed single frame.
add_library(synth_volatile_frames2_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_volatile_frames2_libretro PRIVATE
  EZCORE_SYNTH_VOLATILE_FRAMES2
)
target_include_directories(synth_volatile_frames2_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
# A core that really loads the wrong state. The settling frames may not hide it.
add_library(synth_save_diverge_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_save_diverge_libretro PRIVATE
  EZCORE_SYNTH_SAVE_DIVERGE
)
target_include_directories(synth_save_diverge_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_volatile_frame_libretro PROPERTIES SUFFIX ".dylib")
  set_target_properties(synth_volatile_frames2_libretro PROPERTIES SUFFIX ".dylib")
  set_target_properties(synth_save_diverge_libretro PROPERTIES SUFFIX ".dylib")
endif()

# Battery RAM exposed only through the legacy libretro memory API, with no
# memory-map descriptors. The harness must read it; zero-filled and erased
# variants must not be mistaken for real saves. No fixture contains content.
add_library(synth_legacy_sram_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_legacy_sram_libretro PRIVATE
  EZCORE_SYNTH_LEGACY_SRAM
)
target_include_directories(synth_legacy_sram_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
# A core that ignores retro_reset: the reset gate must fail on it, or the gate
# proves nothing.
add_library(synth_reset_ignored_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_reset_ignored_libretro PRIVATE
  EZCORE_SYNTH_RESET_IGNORED
)
target_include_directories(synth_reset_ignored_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_reset_ignored_libretro PROPERTIES SUFFIX ".dylib")
endif()

# A core with one tint option, read every frame: the option-change gate passes
# on it and must fail on a core that never reads the value.
add_library(synth_option_tint_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_option_tint_libretro PRIVATE
  EZCORE_SYNTH_OPTION_TINT
)
target_include_directories(synth_option_tint_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_option_tint_libretro PROPERTIES SUFFIX ".dylib")
endif()

# A core that registers the same option but reads it once at load time: the
# option-change gate must fail on it, or a cached value would pass.
add_library(synth_option_cached_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_option_cached_libretro PRIVATE
  EZCORE_SYNTH_OPTION_CACHED
)
target_include_directories(synth_option_cached_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_option_cached_libretro PROPERTIES SUFFIX ".dylib")
endif()

# A core that does not run the same way twice, seeded from the clock: the
# option-change gate must refuse it instead of crediting the difference to
# the option.
add_library(synth_nondeterministic_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_nondeterministic_libretro PRIVATE
  EZCORE_SYNTH_NONDETERMINISTIC
)
target_include_directories(synth_nondeterministic_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_nondeterministic_libretro PROPERTIES SUFFIX ".dylib")
endif()
add_library(synth_legacy_sram_zero_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_legacy_sram_zero_libretro PRIVATE
  EZCORE_SYNTH_LEGACY_SRAM EZCORE_SYNTH_LEGACY_SRAM_ZERO
)
target_include_directories(synth_legacy_sram_zero_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
add_library(synth_legacy_sram_erased_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_legacy_sram_erased_libretro PRIVATE
  EZCORE_SYNTH_LEGACY_SRAM EZCORE_SYNTH_LEGACY_SRAM_ERASED
)
target_include_directories(synth_legacy_sram_erased_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
# Battery RAM that a core frees in retro_unload_game, like mGBA unmapping
# its savedata: the host's copy must be taken before that call.
add_library(synth_sram_cleared_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_sram_cleared_libretro PRIVATE
  EZCORE_SYNTH_SRAM_CLEARED_ON_UNLOAD
)
target_include_directories(synth_sram_cleared_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
# Save RAM whose size the core changes while the game runs, as mGBA does
# when it detects the cart type: a save written at the smaller size must come
# back in a later session that starts at the larger one.
add_library(synth_sram_resized_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_sram_resized_libretro PRIVATE
  EZCORE_SYNTH_SRAM_RESIZED
)
target_include_directories(synth_sram_resized_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
# Battery RAM that only appears after the spec's scripted button press.
add_library(synth_input_sram_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_input_sram_libretro PRIVATE
  EZCORE_SYNTH_LEGACY_SRAM EZCORE_SYNTH_LEGACY_SRAM_INPUT
)
target_include_directories(synth_input_sram_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
# Battery RAM a game writes over several frames after the button that
# started the save is released (µCity's MBC5 save): the region is still
# uniform at the release frame and only holds data once the route is over.
add_library(synth_late_sram_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_late_sram_libretro PRIVATE
  EZCORE_SYNTH_LATE_SRAM_WRITE
)
target_include_directories(synth_late_sram_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_legacy_sram_libretro PROPERTIES SUFFIX ".dylib")
  set_target_properties(synth_legacy_sram_zero_libretro PROPERTIES SUFFIX ".dylib")
  set_target_properties(synth_legacy_sram_erased_libretro PROPERTIES SUFFIX ".dylib")
  set_target_properties(synth_input_sram_libretro PROPERTIES SUFFIX ".dylib")
  set_target_properties(synth_late_sram_libretro PROPERTIES SUFFIX ".dylib")
  set_target_properties(synth_sram_cleared_libretro PROPERTIES SUFFIX ".dylib")
  set_target_properties(synth_sram_resized_libretro PROPERTIES SUFFIX ".dylib")
endif()
# The battery check against a region that changes size mid-session (mGBA's
# GBA save: 1M until the cart is detected, then 32K). The save the game wrote
# must survive the reload, so the runtime has to persist the region by what it
# holds, not refuse it because the next session reports a different size.
add_test(NAME ezplay_sram_resized
  COMMAND ezplay
    --core $<TARGET_FILE:synth_sram_resized_libretro>
    --content ${CMAKE_CURRENT_SOURCE_DIR}/test/ezplay_content.synth
    --system-dir ${CMAKE_CURRENT_BINARY_DIR}/ezplay-system
    --save-dir ${CMAKE_CURRENT_BINARY_DIR}/ezplay-save
    --spec ${CMAKE_CURRENT_SOURCE_DIR}/test/ezplay_spec_sram_cleared.json)

# A core that writes its own files into whichever system and save directories
# the frontend answers with. The test runs it from an empty working directory
# and fails if anything appears there, which is what a frontend that declines
# those queries (or answers ".") would cause.
add_library(synth_write_dirs_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_write_dirs_libretro PRIVATE
  EZCORE_SYNTH_WRITE_DIRS
)
target_include_directories(synth_write_dirs_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_write_dirs_libretro PROPERTIES SUFFIX ".dylib")
endif()

# A core that declares serialization quirks (some of which no disk-writing
# host may honour) and asks which savestate context it is in. The test checks
# that the unhonourable flags come back cleared, the honourable ones kept, and
# the context answered as NORMAL.
add_library(synth_quirks_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_quirks_libretro PRIVATE
  EZCORE_SYNTH_QUIRKS
)
target_include_directories(synth_quirks_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_quirks_libretro PROPERTIES SUFFIX ".dylib")
endif()

# A core that saves by file into GET_SAVE_DIRECTORY and exposes no SAVE_RAM
# memory at all, like the SNES core with its .srm. The runtime must give it a
# per-game folder, persist what it wrote, and restore it on the next load.
add_library(synth_file_save_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_file_save_libretro PRIVATE
  EZCORE_SYNTH_FILE_SAVE
)
target_include_directories(synth_file_save_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
# A file-saving game that saves only when the player confirms, so a route
# with no such press leaves the save untouched.
add_library(synth_file_save_input_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_file_save_input_libretro PRIVATE
  EZCORE_SYNTH_FILE_SAVE EZCORE_SYNTH_FILE_SAVE_ON_INPUT
)
target_include_directories(synth_file_save_input_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
# A file-saving core that keeps part of its save in a folder under the save
# directory, like a memory card or SAVEDATA tree.
add_library(synth_file_save_nested_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_file_save_nested_libretro PRIVATE
  EZCORE_SYNTH_FILE_SAVE EZCORE_SYNTH_FILE_SAVE_NESTED
)
target_include_directories(synth_file_save_nested_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_file_save_libretro PROPERTIES SUFFIX ".dylib")
  set_target_properties(synth_file_save_input_libretro PROPERTIES SUFFIX ".dylib")
  set_target_properties(synth_file_save_nested_libretro PROPERTIES SUFFIX ".dylib")
endif()
# A Dreamcast-shaped core: a VMU card named <stem>.A1.bin in the save
# directory, read at load and written back at unload.
add_library(synth_vmu_card_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_vmu_card_libretro PRIVATE
  EZCORE_SYNTH_FILE_SAVE EZCORE_SYNTH_VMU_CARD
)
target_include_directories(synth_vmu_card_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_vmu_card_libretro PROPERTIES SUFFIX ".dylib")
endif()

# --- Synthetic core that exercises core-options & capability env calls ---
add_library(synth_options_libretro SHARED
  test/synth_core/synth_options_core.c
)
target_include_directories(synth_options_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_options_libretro PROPERTIES SUFFIX ".dylib")
endif()

# --- Synthetic cores for the play harness's own checks: one behaviour each of
# what a video or audio check must tell apart (see synth_play_core.c). An
# animated picture that ignores input, a late reaction, an immediate one, a
# core that differs from run to run, and audio variants for DC output, DC with
# a tone, a level ramp and a ramp with a tone. No game content is involved.
foreach(variant
    animated_ignores_input reacts_late reacts_at_once run_varies
    audio_dc audio_dc_tone audio_ramp audio_ramp_tone)
  string(TOUPPER ${variant} VARIANT_UPPER)
  add_library(synth_play_${variant}_libretro SHARED
    test/synth_core/synth_play_core.c
  )
  target_compile_definitions(synth_play_${variant}_libretro PRIVATE
    EZCORE_PLAY_${VARIANT_UPPER}
  )
  target_include_directories(synth_play_${variant}_libretro PRIVATE
    ${EZCORE_LIBRETRO_COMMON_INCLUDE}
  )
  if(APPLE)
    set_target_properties(synth_play_${variant}_libretro PROPERTIES SUFFIX ".dylib")
  endif()
endforeach()

# --- Synthetic core that reads every input device (P3) ---
add_library(synth_input_libretro SHARED
  test/synth_core/synth_input_core.c
)
target_include_directories(synth_input_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_input_libretro PROPERTIES SUFFIX ".dylib")
endif()

# --- Synthetic core that READS its options (GET_VARIABLE / _UPDATE) ---
add_library(synth_variables_libretro SHARED
  test/synth_core/synth_variables_core.c
)
target_include_directories(synth_variables_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_variables_libretro PROPERTIES SUFFIX ".dylib")
endif()

# --- Synthetic core that ASKS TO SHUT DOWN (RETRO_ENVIRONMENT_SHUTDOWN) ---
add_library(synth_shutdown_libretro SHARED
  test/synth_core/synth_shutdown_core.c
)
target_include_directories(synth_shutdown_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_shutdown_libretro PROPERTIES SUFFIX ".dylib")
endif()

# --- P6 spike: core that crashes on demand, so crash containment can be
# exercised against a real signal instead of a simulated one. Same binary runs
# clean or faults, selected by EZCORE_CRASH_AFTER at retro_run time. ---
add_library(crash_libretro SHARED
  test/crash_core.c
)
target_include_directories(crash_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(crash_libretro PROPERTIES SUFFIX ".dylib")
endif()

# --- Synthetic core that echoes every port's button 0 into the audio sample.
# Used by the stuck-input regression test (test_input_reset) so a reset's
# effect on input can be observed through the real input_state path.
add_library(synth_all_ports_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_all_ports_libretro PRIVATE
  EZCORE_SYNTH_ALL_PORTS
)
target_include_directories(synth_all_ports_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_all_ports_libretro PROPERTIES SUFFIX ".dylib")
endif()

# --- Synthetic core that echoes every port AND rejects a content-less load.
# Used by the load-game stuck-input regression test (test_loadgame_input):
# the all-ports build proves a successful load clears held buttons, and this
# build's EZCORE_SYNTH_FAIL_LOAD guard lets the same test prove that a FAILED
# load leaves the still-running session's input untouched.
add_library(synth_all_ports_fail_load_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_all_ports_fail_load_libretro PRIVATE
  EZCORE_SYNTH_ALL_PORTS
  EZCORE_SYNTH_FAIL_LOAD
)
target_include_directories(synth_all_ports_fail_load_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_all_ports_fail_load_libretro PROPERTIES SUFFIX ".dylib")
endif()

# --- Synthetic core that only accepts content carrying a marker byte deep
# inside it. Used by test_content_map: a successful load proves the core saw
# the whole mapped 4 GiB image, not a truncated window or a null buffer.
add_library(synth_content_magic_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_content_magic_libretro PRIVATE
  EZCORE_SYNTH_CONTENT_MAGIC=0x5A
)
target_include_directories(synth_content_magic_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_content_magic_libretro PROPERTIES SUFFIX ".dylib")
endif()

# --- Synthetic core whose geometry, frame rate and rotation change mid-session
# (a resolution switch, a vertical arcade game). It also asks the frontend for
# overscan and its target refresh rate, so the answers a real core depends on
# are checked rather than assumed.
add_library(synth_dynamic_av_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_dynamic_av_libretro PRIVATE
  EZCORE_SYNTH_DYNAMIC_AV
)
target_include_directories(synth_dynamic_av_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_dynamic_av_libretro PROPERTIES SUFFIX ".dylib")
endif()

# A core whose picture changes size every few frames and fills each frame
# with one colour: the loop's slots must hand out whole frames while the core
# resizes its buffer.
add_library(synth_resizing_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_resizing_libretro PRIVATE
  EZCORE_SYNTH_RESIZING
)
target_include_directories(synth_resizing_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_resizing_libretro PROPERTIES SUFFIX ".dylib")
endif()

# --- Synthetic core that asks the frontend's speed questions every frame
# (GET_FASTFORWARDING, GET_THROTTLE_STATE), the way a core with its own frame
# limiter does, and exposes the answers through the memory API.
add_library(synth_throttle_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_throttle_libretro PRIVATE
  EZCORE_SYNTH_THROTTLE
)
target_include_directories(synth_throttle_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_throttle_libretro PROPERTIES SUFFIX ".dylib")
endif()

# --- Tests ---
add_executable(test_abi test/test_abi.c)
target_link_libraries(test_abi PRIVATE ezcore_runtime)
target_include_directories(test_abi PRIVATE include)

# Native core input/reset/audio/frame test using the synthetic core
add_executable(test_core_player test/test_core_player.c)
target_link_libraries(test_core_player PRIVATE ezcore_runtime)
target_include_directories(test_core_player PRIVATE include)

# Desktop video texture bridge: measured snapshot/copy regression using both
# synthetic RGBA frames and a real core frame from the runtime.
add_executable(test_video_texture_bridge test/test_video_texture_bridge.c)
target_link_libraries(test_video_texture_bridge PRIVATE ezcore_runtime)
target_include_directories(test_video_texture_bridge PRIVATE include)
add_dependencies(test_video_texture_bridge synth_libretro)
add_test(NAME video_texture_bridge
  COMMAND test_video_texture_bridge $<TARGET_FILE:synth_libretro>)

# Desktop texture fed by the run loop: whole frames while the core resizes,
# and honest frame accounting for a display-rate reader.
add_executable(test_loop_texture test/test_loop_texture.c)
target_link_libraries(test_loop_texture PRIVATE ezcore_runtime m)
target_include_directories(test_loop_texture PRIVATE include src)
add_dependencies(test_loop_texture synth_libretro synth_resizing_libretro)
add_test(NAME loop_texture
  COMMAND test_loop_texture
    $<TARGET_FILE:synth_resizing_libretro>
    $<TARGET_FILE:synth_libretro>)

# Optional libretro entry points must not make a core unloadable.
add_executable(test_optional_cheats test/test_optional_cheats.c)
target_link_libraries(test_optional_cheats PRIVATE ezcore_runtime)
target_include_directories(test_optional_cheats PRIVATE include)
add_dependencies(test_optional_cheats
  synth_libretro
  synth_no_cheat_libretro
  synth_no_reset_cheat_libretro
  synth_no_set_cheat_libretro
)

# Stuck-input regression: ezcore_reset must release held buttons.
add_executable(test_input_reset test/test_input_reset.c)
target_link_libraries(test_input_reset PRIVATE ezcore_runtime)
target_include_directories(test_input_reset PRIVATE include)
add_dependencies(test_input_reset synth_all_ports_libretro)

# Stuck-input regression: ezcore_load_game must release held buttons on a
# successful load, and must NOT touch them when the load fails.
add_executable(test_loadgame_input test/test_loadgame_input.c)
target_link_libraries(test_loadgame_input PRIVATE ezcore_runtime)
target_include_directories(test_loadgame_input PRIVATE include)
add_dependencies(test_loadgame_input
  synth_all_ports_libretro
  synth_all_ports_fail_load_libretro
)

# Large content: a sparse 4 GiB image loads through a file mapping, the core
# sees the whole image, and the process's memory stays bounded. POSIX-only:
# the fixture is written with ftruncate/pwrite and the memory figure comes
# from getrusage, none of which the Windows CRT provides.
if(NOT WIN32)
  add_executable(test_content_map test/test_content_map.c)
  target_link_libraries(test_content_map PRIVATE ezcore_runtime)
  target_include_directories(test_content_map PRIVATE include)
  add_dependencies(test_content_map synth_content_magic_libretro)
endif()

enable_testing()
add_test(NAME abi_version COMMAND test_abi)

# docs/API.md must describe the ABI the header exports (docs/PLATFORM.md §8).
# stdlib-only python; skipped silently on hosts without python3.
find_program(PYTHON3_EXECUTABLE python3)
if(PYTHON3_EXECUTABLE)
  add_test(NAME api_docs
           COMMAND ${PYTHON3_EXECUTABLE}
                   ${CMAKE_CURRENT_SOURCE_DIR}/../scripts/check_api_docs.py)
  # The kernel capability count ("22 of 98 environment commands") lived in
  # prose and sat wrong in six files simultaneously, because api_docs only
  # checks the ezCORE-owned ABI and could never see a libretro figure. This
  # gate recomputes both numbers from the vendored header and the runtime
  # source on every run and compares them against what the docs claim.
  add_test(NAME env_coverage_docs
           COMMAND ${PYTHON3_EXECUTABLE}
                   ${CMAKE_CURRENT_SOURCE_DIR}/../scripts/check_env_coverage_docs.py)
  # The header this build used: the vendored tree when one was there, else the
  # pinned commit fetched into the build tree.
  set_tests_properties(env_coverage_docs PROPERTIES
    ENVIRONMENT "EZCORE_LIBRETRO_HEADER=${EZCORE_LIBRETRO_COMMON_INCLUDE}/libretro.h")
endif()


# A synthetic core that REQUIRES hardware rendering, in the shape of the six
# cores P8 exists for. Synthetic and CC0: no copyrighted core, no ROM, no
# gameplay. It is the only test that can prove env_cb is actually wired --
# the seam test proves a context can be made, not that a core can get one.
add_library(synth_hw_core SHARED test/synth_core/synth_hw_core.c)
target_include_directories(synth_hw_core PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE})
set_target_properties(synth_hw_core PROPERTIES PREFIX "")

add_executable(test_hw_render_core test/test_hw_render_core.c)
target_include_directories(test_hw_render_core PRIVATE include)
target_link_libraries(test_hw_render_core PRIVATE ezcore_runtime ${CMAKE_DL_LIBS})
add_test(NAME hw_render_core COMMAND test_hw_render_core
         $<TARGET_FILE:synth_hw_core>)

# How a core picks its context type: GET_PREFERRED_HW_RENDER is answered by
# the host, and Vulkan is refused until frames can be handed over.
add_executable(test_hw_negotiation test/test_hw_negotiation.c)
target_include_directories(test_hw_negotiation PRIVATE include
  ${EZCORE_LIBRETRO_COMMON_INCLUDE})
target_link_libraries(test_hw_negotiation PRIVATE ezcore_runtime ${CMAKE_DL_LIBS})
add_dependencies(test_hw_negotiation synth_hw_core)
add_test(NAME hw_negotiation COMMAND test_hw_negotiation
         $<TARGET_FILE:synth_hw_core>)

# Drawing variant of the same core: renders a known picture and submits it
# with RETRO_HW_FRAME_BUFFER_VALID, so GPU readback can be checked.
add_library(synth_hw_draw SHARED test/synth_core/synth_hw_core.c)
target_compile_definitions(synth_hw_draw PRIVATE EZCORE_SYNTH_HW_DRAW)
target_include_directories(synth_hw_draw PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE})
set_target_properties(synth_hw_draw PROPERTIES PREFIX "")

add_executable(test_hw_readback test/test_hw_readback.c)
target_include_directories(test_hw_readback PRIVATE include)
target_link_libraries(test_hw_readback PRIVATE ezcore_runtime)
add_dependencies(test_hw_readback synth_hw_draw)
add_test(NAME hw_readback COMMAND test_hw_readback
         $<TARGET_FILE:synth_hw_draw>)

# libretro teardown order: unload_game, context_destroy, deinit, then the
# context goes away.
add_executable(test_unload_order test/test_unload_order.c)
target_include_directories(test_unload_order PRIVATE include)
target_link_libraries(test_unload_order PRIVATE ezcore_runtime)
add_dependencies(test_unload_order synth_hw_core)
add_test(NAME unload_order COMMAND test_unload_order
         $<TARGET_FILE:synth_hw_core> ${CMAKE_BINARY_DIR}/unload_order.txt)

# Battery-save persistence: a session's save RAM reaches the host's save
# directory and is restored before a later session's first frame.
add_executable(test_battery_persist test/test_battery_persist.c)
target_include_directories(test_battery_persist PRIVATE include
  ${EZCORE_LIBRETRO_COMMON_INCLUDE})
target_link_libraries(test_battery_persist PRIVATE ezcore_runtime)
add_dependencies(test_battery_persist synth_legacy_sram_libretro)
add_test(NAME battery_persist COMMAND test_battery_persist
         $<TARGET_FILE:synth_legacy_sram_libretro>
         ${CMAKE_BINARY_DIR}/battery_persist_work)

# A core's own files go into the folders the frontend configures; with none, the
# core is answered with the current directory as an absolute path. The fixture
# writes one file into each answered directory and records the answers; the test
# runs it from an empty cwd and fails if anything appears there.
add_executable(test_dirs test/test_dirs.c)
target_include_directories(test_dirs PRIVATE include)
target_link_libraries(test_dirs PRIVATE ezcore_runtime)
add_dependencies(test_dirs synth_write_dirs_libretro)
add_test(NAME core_dirs COMMAND test_dirs
         $<TARGET_FILE:synth_write_dirs_libretro>
         ${CMAKE_BINARY_DIR}/core_dirs_work)

# A core asks for every directory call and writes into each answer. The test
# runs it from an empty working directory with relative folders and with none,
# and fails if anything appears there or if an answer is relative.
add_library(synth_dirs_libretro SHARED test/synth_core/synth_dirs_core.c)
target_include_directories(synth_dirs_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_dirs_libretro PROPERTIES SUFFIX ".dylib")
endif()
add_executable(test_core_folders test/test_core_folders.c)
target_include_directories(test_core_folders PRIVATE include)
target_link_libraries(test_core_folders PRIVATE ezcore_runtime)
add_dependencies(test_core_folders synth_dirs_libretro)
add_test(NAME core_folders COMMAND test_core_folders
         $<TARGET_FILE:synth_dirs_libretro>
         ${CMAKE_BINARY_DIR}/core_folders_work)

# Save-state contract: the quirks a core declares come back with only the
# flags this host can honour kept, and the savestate context is answered.
add_executable(test_savestate_contract test/test_savestate_contract.c)
target_include_directories(test_savestate_contract PRIVATE include)
target_link_libraries(test_savestate_contract PRIVATE ezcore_runtime)
add_dependencies(test_savestate_contract synth_quirks_libretro)
add_test(NAME savestate_contract COMMAND test_savestate_contract
         $<TARGET_FILE:synth_quirks_libretro>
         ${CMAKE_BINARY_DIR}/savestate_contract_work)

# A core that saves by file: its per-game save directory persists across
# sessions, and its files come back on the next load.
add_executable(test_file_battery test/test_file_battery.c)
target_include_directories(test_file_battery PRIVATE include)
target_link_libraries(test_file_battery PRIVATE ezcore_runtime)
add_dependencies(test_file_battery synth_file_save_libretro synth_file_save_nested_libretro)
add_test(NAME file_battery COMMAND test_file_battery
         $<TARGET_FILE:synth_file_save_libretro>
         ${CMAKE_BINARY_DIR}/file_battery_work)
# The same core, saving into a folder tree under the save directory (a memory
# card, SAVEDATA): the whole tree must survive a restart, not just the files
# at its top.
add_test(NAME file_battery_nested COMMAND test_file_battery
         $<TARGET_FILE:synth_file_save_nested_libretro>
         ${CMAKE_BINARY_DIR}/file_battery_nested_work)
# The app's path: an old shared card in the system folder reaches the core in
# the per-game folder the runtime gives it, and a restored card wins.
add_executable(test_save_carry_over test/test_save_carry_over.c)
target_include_directories(test_save_carry_over PRIVATE include)
target_link_libraries(test_save_carry_over PRIVATE ezcore_runtime)
add_dependencies(test_save_carry_over synth_vmu_card_libretro)
add_test(NAME save_carry_over COMMAND test_save_carry_over
         $<TARGET_FILE:synth_vmu_card_libretro>
         ${CMAKE_BINARY_DIR}/save_carry_over_work)

# Every path the runtime takes from the frontend is UTF-8, and a folder
# outside the system code page must work like any other: the core library,
# the content and the save/system folders all live in one 日本語 folder, and
# the save folder round-trips through the battery archive. Runs on every
# platform -- on Windows the ANSI calls this replaced could not open the
# folder at all, on POSIX the same code is exercised so the test's own paths
# are proven, not just assumed.
add_library(synth_utf8_libretro SHARED test/synth_core/synth_utf8_core.c)
target_include_directories(synth_utf8_libretro PRIVATE
  src ${EZCORE_LIBRETRO_COMMON_INCLUDE})
target_link_libraries(synth_utf8_libretro PRIVATE ezcore_path_only)
if(APPLE)
  set_target_properties(synth_utf8_libretro PROPERTIES SUFFIX ".dylib")
endif()

add_executable(test_utf8_paths test/test_utf8_paths.c)
target_include_directories(test_utf8_paths PRIVATE include src)
target_link_libraries(test_utf8_paths PRIVATE ezcore_runtime)
add_dependencies(test_utf8_paths synth_utf8_libretro)
add_test(NAME utf8_paths COMMAND test_utf8_paths
         $<TARGET_FILE:synth_utf8_libretro>
         ${CMAKE_BINARY_DIR}/utf8_paths_work)

# The frontend must answer GET_TARGET_SAMPLE_RATE. A core that asks and is
# refused reports its own crystal rate, which for one real core was 2097152 Hz:
# unopenable on every platform and larger than the audio ring. The fixture asks
# like such a core and falls back the same way, so the unanswered case is
# visible instead of silent.
add_executable(test_target_sample_rate test/test_target_sample_rate.c)
target_include_directories(test_target_sample_rate PRIVATE include)
target_link_libraries(test_target_sample_rate PRIVATE ezcore_runtime)
add_dependencies(test_target_sample_rate synth_target_rate_libretro
                 synth_libretro)
add_test(NAME target_sample_rate COMMAND test_target_sample_rate
         $<TARGET_FILE:synth_target_rate_libretro>
         $<TARGET_FILE:synth_libretro>)

# The core changes its picture size, frame rate, aspect and rotation while the
# game runs, and asks for overscan and the target refresh rate. The runtime
# must follow every one of those through its own AV record rather than keeping
# the values it read at load time, or the picture is cropped, stretched or
# sideways for the rest of the session.
add_executable(test_dynamic_av test/test_dynamic_av.c)
target_include_directories(test_dynamic_av PRIVATE include)
target_link_libraries(test_dynamic_av PRIVATE ezcore_runtime)
add_dependencies(test_dynamic_av synth_dynamic_av_libretro)
add_test(NAME dynamic_av COMMAND test_dynamic_av
         $<TARGET_FILE:synth_dynamic_av_libretro>)

# The frontend answers the two speed questions a core with its own frame
# limiter asks, and the answers follow the run loop's fast-forward and slow
# motion controls. Without the answers the core throttles itself to its own
# clock and cancels the frontend's speed, which is what the DOS core did.
add_executable(test_throttle_state test/test_throttle_state.c)
target_include_directories(test_throttle_state PRIVATE include
  ${EZCORE_LIBRETRO_COMMON_INCLUDE})
target_link_libraries(test_throttle_state PRIVATE ezcore_runtime m)
add_dependencies(test_throttle_state synth_throttle_libretro)
add_test(NAME throttle_state COMMAND test_throttle_state
         $<TARGET_FILE:synth_throttle_libretro>)

# GPU context seam test (the GPU render-context design). Exercises a real GLES3 context
# and a real Vulkan device where the host has them, and SKIPS with a printed
# reason where it does not -- a GPU test that fails without a GPU would only
# ever be runnable on one machine, and would get deleted.
add_executable(test_gpu_context test/test_gpu_context.c)
target_include_directories(test_gpu_context PRIVATE src)
target_link_libraries(test_gpu_context PRIVATE ezcore_runtime)
add_test(NAME gpu_context COMMAND test_gpu_context)

# Desktop GL config selection: a core-profile request must produce a context
# that is current in GLX as well as usable through the runtime. Skips when
# there is no X display or no desktop GL backend on the host.
add_executable(test_egl_config test/test_egl_config.c)
target_include_directories(test_egl_config PRIVATE src)
target_link_libraries(test_egl_config PRIVATE ezcore_runtime ${CMAKE_DL_LIBS})
add_test(NAME egl_config COMMAND test_egl_config)

# Native core lifecycle test (synthetic — deterministic, no copyrighted content)
add_test(NAME core_player
  COMMAND test_core_player
  ${CMAKE_BINARY_DIR}/libsynth_libretro${CMAKE_SHARED_LIBRARY_SUFFIX})

# Native audio: the synthetic core feeds the lock-free ring through the real
# libretro audio callbacks; miniaudio's null backend consumes it at 48 kHz.
add_executable(test_native_audio test/test_native_audio.c)
target_link_libraries(test_native_audio PRIVATE ezcore_runtime m)
target_include_directories(test_native_audio PRIVATE include)
add_dependencies(test_native_audio synth_libretro)
add_test(NAME native_audio
  COMMAND test_native_audio $<TARGET_FILE:synth_libretro>)

# Runtime-owned run thread: monotonic and audio-paced runs, atomic input,
# queued controls and a save/load round trip between frames.
add_executable(test_native_loop test/test_native_loop.c)
target_link_libraries(test_native_loop PRIVATE ezcore_runtime m)
target_include_directories(test_native_loop PRIVATE include)
add_dependencies(test_native_loop synth_libretro)
add_test(NAME native_loop
  COMMAND test_native_loop $<TARGET_FILE:synth_libretro>)

# A core that never finishes a frame: the timed stop must give up on it.
add_library(synth_stuck_libretro SHARED test/synth_core/synth_test_core.c)
target_compile_definitions(synth_stuck_libretro PRIVATE EZCORE_SYNTH_STUCK)
target_include_directories(synth_stuck_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_stuck_libretro PROPERTIES SUFFIX ".dylib")
endif()
add_executable(test_stuck_core test/test_stuck_core.c)
target_link_libraries(test_stuck_core PRIVATE ezcore_runtime)
target_include_directories(test_stuck_core PRIVATE include)
add_dependencies(test_stuck_core synth_libretro synth_stuck_libretro)
add_test(NAME stuck_core
  COMMAND test_stuck_core $<TARGET_FILE:synth_stuck_libretro> stuck)
add_test(NAME stuck_core_not_mistaken
  COMMAND test_stuck_core $<TARGET_FILE:synth_libretro> works)
set_tests_properties(stuck_core stuck_core_not_mistaken PROPERTIES TIMEOUT 20)

# Core-options & capability surface test (uses synth_options_libretro)
add_executable(test_core_options test/test_core_options.c)
target_link_libraries(test_core_options PRIVATE ezcore_runtime)
target_include_directories(test_core_options PRIVATE include)
add_dependencies(test_core_options synth_options_libretro)

add_test(NAME core_options
  COMMAND test_core_options
  ${CMAKE_BINARY_DIR}/libsynth_options_libretro${CMAKE_SHARED_LIBRARY_SUFFIX})

# P3: analog, mouse, keyboard (state + callback) and pointer reach a core.
add_executable(test_input_devices test/test_input_devices.c)
target_link_libraries(test_input_devices PRIVATE ezcore_runtime)
target_include_directories(test_input_devices PRIVATE include
  ${EZCORE_LIBRETRO_COMMON_INCLUDE})
add_dependencies(test_input_devices synth_input_libretro)
add_test(NAME input_devices
  COMMAND test_input_devices $<TARGET_FILE:synth_input_libretro>)

# A core publishing several device types per port records which device the
# host selects; the runtime must forward the app's choice to it.
add_library(synth_controller_info_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_controller_info_libretro PRIVATE
  EZCORE_SYNTH_CONTROLLER_INFO
)
target_include_directories(synth_controller_info_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_controller_info_libretro PROPERTIES SUFFIX ".dylib")
endif()
# The same core without retro_set_controller_port_device: choosing a device
# must be refused, not silently dropped.
add_library(synth_no_port_device_libretro SHARED
  test/synth_core/synth_test_core.c
)
target_compile_definitions(synth_no_port_device_libretro PRIVATE
  EZCORE_SYNTH_NO_PORT_DEVICE
)
target_include_directories(synth_no_port_device_libretro PRIVATE
  ${EZCORE_LIBRETRO_COMMON_INCLUDE}
)
if(APPLE)
  set_target_properties(synth_no_port_device_libretro PROPERTIES SUFFIX ".dylib")
endif()
add_executable(test_controller_ports test/test_controller_ports.c)
target_link_libraries(test_controller_ports PRIVATE ezcore_runtime)
target_include_directories(test_controller_ports PRIVATE include
  ${EZCORE_LIBRETRO_COMMON_INCLUDE})
add_dependencies(test_controller_ports synth_controller_info_libretro)
add_test(NAME controller_ports
  COMMAND test_controller_ports $<TARGET_FILE:synth_controller_info_libretro>)

# The same core through the run loop: a device change queued from the control
# channel is applied on the frame thread, between two frames.
add_executable(test_loop_port_device test/test_loop_port_device.c)
target_link_libraries(test_loop_port_device PRIVATE ezcore_runtime)
target_include_directories(test_loop_port_device PRIVATE include
  ${EZCORE_LIBRETRO_COMMON_INCLUDE})
add_dependencies(test_loop_port_device synth_controller_info_libretro)
add_test(NAME loop_port_device
  COMMAND test_loop_port_device $<TARGET_FILE:synth_controller_info_libretro>)

# Regression: an option value the host sets must reach the core through
# GET_VARIABLE, with GET_VARIABLE_UPDATE raised exactly once per change.
add_executable(test_core_variables test/test_core_variables.c)
target_link_libraries(test_core_variables PRIVATE ezcore_runtime)
target_include_directories(test_core_variables PRIVATE include)
add_dependencies(test_core_variables synth_variables_libretro)

add_test(NAME core_variables
  COMMAND test_core_variables
  $<TARGET_FILE:synth_variables_libretro>)

# Every option-registration API (legacy variables, v1, v1 INTL) reaches the
# same host surface, plus SET_VARIABLE and the visibility callback.
add_executable(test_core_option_apis test/test_core_option_apis.c)
target_link_libraries(test_core_option_apis PRIVATE ezcore_runtime)
target_include_directories(test_core_option_apis PRIVATE include)
add_dependencies(test_core_option_apis synth_variables_libretro)

add_test(NAME core_option_apis
  COMMAND test_core_option_apis
  $<TARGET_FILE:synth_variables_libretro>)

# Regression: a core that asks to shut down (RETRO_ENVIRONMENT_SHUTDOWN, as
# ScummVM does when its main loop returns) must be answered, recorded, and no
# longer run -- not answered "unsupported" and called into a dead emulator.
add_executable(test_shutdown_request test/test_shutdown_request.c)
target_link_libraries(test_shutdown_request PRIVATE ezcore_runtime)
target_include_directories(test_shutdown_request PRIVATE include test)
add_dependencies(test_shutdown_request synth_shutdown_libretro)

add_test(NAME shutdown_request
  COMMAND test_shutdown_request
  $<TARGET_FILE:synth_shutdown_libretro>
  ${CMAKE_CURRENT_BINARY_DIR}/shutdown_request.log)

# Regression: a button held at reset time must not stay latched afterwards.
add_test(NAME input_reset_clears_buttons
  COMMAND test_input_reset
  $<TARGET_FILE:synth_all_ports_libretro>)

# Regression: a button held when a second game is loaded must not stay latched
# across the game boundary, and a failed load must leave input alone.
add_test(NAME loadgame_clears_buttons
  COMMAND test_loadgame_input
  $<TARGET_FILE:synth_all_ports_libretro>
  $<TARGET_FILE:synth_all_ports_fail_load_libretro>)

# Large content: the core is handed the whole mapped image and memory stays
# bounded (the fixture is sparse, so the test costs no disk or RAM).
if(NOT WIN32)
  add_test(NAME content_map_loads_large_image
    COMMAND test_content_map $<TARGET_FILE:synth_content_magic_libretro>)
endif()

# Regression coverage for cores that omit each optional cheat symbol.
add_test(NAME optional_cheat_symbols_none
  COMMAND test_optional_cheats
  $<TARGET_FILE:synth_no_cheat_libretro> 0x00 0)
add_test(NAME optional_cheat_symbols_without_reset
  COMMAND test_optional_cheats
  $<TARGET_FILE:synth_no_reset_cheat_libretro> 0x80 1)
add_test(NAME optional_cheat_symbols_without_set
  COMMAND test_optional_cheats
  $<TARGET_FILE:synth_no_set_cheat_libretro> 0x40 0)
add_test(NAME optional_cheat_symbols_supported
  COMMAND test_optional_cheats
  $<TARGET_FILE:synth_libretro> 0xC0 1)

# Crash-isolated per-core boot test (forks a child so one crash doesn't kill the runner)
add_executable(test_core_boot test/test_core_boot.c)
target_link_libraries(test_core_boot PRIVATE ezcore_runtime)
target_include_directories(test_core_boot PRIVATE include)

# Play harness: a spec-driven session that measures video, audio, speed, save
# states, battery saves, cheats and fast-forward and prints a JSON result.
add_executable(ezplay test/ezplay.c)
# The audio statistics are a shared include: the play harness measures with
# them and test_play_audio.c compiles the same code to check them.
target_include_directories(ezplay PRIVATE test)
if(MSVC)
  target_link_libraries(ezplay PRIVATE ezcore_runtime)
else()
  target_link_libraries(ezplay PRIVATE ezcore_runtime m)
endif()
target_include_directories(ezplay PRIVATE include src ${EZCORE_LIBRETRO_COMMON_INCLUDE})
# The adb driver stages ezplay with libezcore_runtime.so beside it. An absolute
# build-tree rpath cannot exist on a device. CMake's Android platform drops
# BUILD_RPATH, so pass the relative search path to the linker directly.
if(APPLE)
  target_link_options(ezplay PRIVATE "LINKER:-rpath,@loader_path")
elseif(UNIX)
  target_link_options(ezplay PRIVATE "LINKER:-rpath,$ORIGIN")
endif()
if(MINGW)
  # ezplay's Windows entry point is wmain (UTF-8 arguments from the wide
  # command line); MinGW's default startup calls main instead.
  target_link_options(ezplay PRIVATE -municode)
endif()
file(MAKE_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/ezplay-system"
                    "${CMAKE_CURRENT_BINARY_DIR}/ezplay-save")

# The play harness's audio statistics on their own: DC is not sound, a tone on
# it is, a slow ramp is not, a tone on the ramp is, and the silent run follows
# the same corrected signal. It compiles the harness's own include, so the
# measurement checked here is the one a play run makes.
add_executable(test_play_audio test/test_play_audio.c)
target_include_directories(test_play_audio PRIVATE include test
  ${EZCORE_LIBRETRO_COMMON_INCLUDE})
if(MSVC)
  target_link_libraries(test_play_audio PRIVATE ezcore_runtime)
else()
  target_link_libraries(test_play_audio PRIVATE ezcore_runtime m)
endif()
add_test(NAME play_audio COMMAND test_play_audio)
# The app's self-check reads its plan and synthetic fixture from the harness
# build directory, so a built harness needs no source tree beside it.
configure_file(test/ezplay_spec_synth.json
               "${CMAKE_CURRENT_BINARY_DIR}/ezplay_spec_synth.json" COPYONLY)
configure_file(test/ezplay_content.synth
               "${CMAKE_CURRENT_BINARY_DIR}/ezplay_content.synth" COPYONLY)
configure_file(test/ezplay_spec_watara.json
               "${CMAKE_CURRENT_BINARY_DIR}/ezplay_spec_watara.json" COPYONLY)
configure_file(test/ezplay_spec_sram_cleared.json
               "${CMAKE_CURRENT_BINARY_DIR}/ezplay_spec_sram_cleared.json" COPYONLY)
configure_file(test/ezplay_spec_late_sram.json
               "${CMAKE_CURRENT_BINARY_DIR}/ezplay_spec_late_sram.json" COPYONLY)
configure_file(test/ezplay_content.synth
               "${CMAKE_CURRENT_BINARY_DIR}/ezplay_content.sv" COPYONLY)
add_test(NAME ezplay
  COMMAND ezplay
    --core $<TARGET_FILE:synth_libretro>
    --content ${CMAKE_CURRENT_SOURCE_DIR}/test/ezplay_content.synth
    --system-dir ${CMAKE_CURRENT_BINARY_DIR}/ezplay-system
    --save-dir ${CMAKE_CURRENT_BINARY_DIR}/ezplay-save
    --spec ${CMAKE_CURRENT_SOURCE_DIR}/test/ezplay_spec_synth.json
    --cheat 0101ABCD)
add_test(NAME ezplay_watara_sv
  COMMAND ezplay
    --core $<TARGET_FILE:synth_libretro>
    --content ${CMAKE_CURRENT_BINARY_DIR}/ezplay_content.sv
    --system-dir ${CMAKE_CURRENT_BINARY_DIR}/ezplay-system
    --save-dir ${CMAKE_CURRENT_BINARY_DIR}/ezplay-save
    --spec ${CMAKE_CURRENT_SOURCE_DIR}/test/ezplay_spec_watara.json)

# Four players: a spec's `port` reaches that controller port. The all-ports
# synthetic core echoes button 0 of every port into its audio sample, so the
# recorded input events and the frame hashes prove each press landed on the
# port it named, not on player one.
add_test(NAME ezplay_ports
  COMMAND ezplay
    --core $<TARGET_FILE:synth_all_ports_libretro>
    --content ${CMAKE_CURRENT_SOURCE_DIR}/test/ezplay_content.synth
    --system-dir ${CMAKE_CURRENT_BINARY_DIR}/ezplay-system
    --save-dir ${CMAKE_CURRENT_BINARY_DIR}/ezplay-save
    --spec ${CMAKE_CURRENT_SOURCE_DIR}/test/ezplay_spec_ports.json)

# A core that asks to shut down mid-route: the harness must finish the session,
# write its result, say the core asked to stop, and leave the checks that need a
# running core as SKIP rather than passing them on repeated frames.
add_test(NAME ezplay_shutdown
  COMMAND ezplay
    --core $<TARGET_FILE:synth_shutdown_libretro>
    --content ${CMAKE_CURRENT_SOURCE_DIR}/test/ezplay_content.synth
    --system-dir ${CMAKE_CURRENT_BINARY_DIR}/ezplay-system
    --save-dir ${CMAKE_CURRENT_BINARY_DIR}/ezplay-save
    --spec ${CMAKE_CURRENT_SOURCE_DIR}/test/ezplay_spec_shutdown.json)

# A core whose save RAM is freed in retro_unload_game (mGBA's GBA savedata):
# the battery check must still see what the game wrote, because the runtime
# copies the region before that call.
add_test(NAME ezplay_sram_cleared
  COMMAND ezplay
    --core $<TARGET_FILE:synth_sram_cleared_libretro>
    --content ${CMAKE_CURRENT_SOURCE_DIR}/test/ezplay_content.synth
    --system-dir ${CMAKE_CURRENT_BINARY_DIR}/ezplay-system
    --save-dir ${CMAKE_CURRENT_BINARY_DIR}/ezplay-save
    --spec ${CMAKE_CURRENT_SOURCE_DIR}/test/ezplay_spec_sram_cleared.json)

# A game whose SRAM write finishes after the button that started it: the
# battery check must run the whole scripted route, not stop at the last
# release, or the region is read while it is still uniform (µCity's MBC5 save
# copies its banks over the frames after the player confirms the slot).
add_test(NAME ezplay_late_sram
  COMMAND ezplay
    --core $<TARGET_FILE:synth_late_sram_libretro>
    --content ${CMAKE_CURRENT_SOURCE_DIR}/test/ezplay_content.synth
    --system-dir ${CMAKE_CURRENT_BINARY_DIR}/ezplay-system
    --save-dir ${CMAKE_CURRENT_BINARY_DIR}/ezplay-save
    --spec ${CMAKE_CURRENT_SOURCE_DIR}/test/ezplay_spec_late_sram.json)

# Battery RAM read path: a core that exposes SRAM only through the legacy
# libretro memory API must round-trip; zero-filled and erased-flash regions
# must not count as battery evidence. The synthetic cores carry no content.
if(PYTHON3_EXECUTABLE)
  add_test(NAME ezplay_legacy_sram
    COMMAND ${PYTHON3_EXECUTABLE} -m unittest
            test_ezplay.EzplayTest.test_battery_reads_legacy_sram
            test_ezplay.EzplayTest.test_zero_filled_sram_is_not_battery_evidence
            test_ezplay.EzplayTest.test_erased_flash_is_not_battery_evidence
            test_ezplay.EzplayTest.test_file_based_save_survives_a_restart
            test_ezplay.EzplayTest.test_battery_session_runs_scripted_input
            test_ezplay.EzplayTest.test_battery_session_runs_the_whole_route
            test_ezplay.EzplayTest.test_battery_check_leaves_the_caller_save_dir_alone
            test_ezplay.EzplayTest.test_battery_check_ignores_an_inherited_save
            test_ezplay.EzplayTest.test_battery_check_ignores_inherited_file_saves
    WORKING_DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR}/test)
  set_tests_properties(ezplay_legacy_sram PROPERTIES
    ENVIRONMENT "EZPLAY_BUILD_DIR=${CMAKE_CURRENT_BINARY_DIR}")
  # The gates the harness runs itself: each passes on the fixture that
  # honours it and fails on the one that does not, and a typo in the spec's
  # checks object is refused rather than silently passing.
  add_test(NAME ezplay_gates
    COMMAND ${PYTHON3_EXECUTABLE} -m unittest
            test_ezplay.EzplayTest.test_reset_gate_passes_on_a_core_that_restarts
            test_ezplay.EzplayTest.test_reset_gate_fails_on_a_core_that_ignores_it
            test_ezplay.EzplayTest.test_option_change_gate_sees_a_mid_session_change
            test_ezplay.EzplayTest.test_option_change_gate_fails_when_the_core_caches_the_value
            test_ezplay.EzplayTest.test_option_change_gate_refuses_a_core_that_varies_between_runs
            test_ezplay.EzplayTest.test_save_cycles_gate_passes_when_state_survives
            test_ezplay.EzplayTest.test_save_cycles_gate_fails_when_state_does_not_survive
            test_ezplay.EzplayTest.test_unknown_check_key_is_refused
    WORKING_DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR}/test)
  set_tests_properties(ezplay_gates PROPERTIES
    ENVIRONMENT "EZPLAY_BUILD_DIR=${CMAKE_CURRENT_BINARY_DIR}")
  # A play spec selects each port's input device; the core must run as it.
  add_test(NAME ezplay_port_devices
    COMMAND ${PYTHON3_EXECUTABLE} -m unittest
            test_ezplay.EzplayTest.test_controller_devices_reach_the_core
            test_ezplay.EzplayTest.test_controller_device_the_core_does_not_export_is_reported
    WORKING_DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR}/test)
  set_tests_properties(ezplay_port_devices PROPERTIES
    ENVIRONMENT "EZPLAY_BUILD_DIR=${CMAKE_CURRENT_BINARY_DIR}")
  # Bad content is a verdict, not a dead harness: an empty file and a core
  # that faults both return JSON on stdout, which the app can read.
  add_test(NAME ezplay_bad_content
    COMMAND ${PYTHON3_EXECUTABLE} -m unittest
            test_ezplay.EzplayTest.test_empty_content_is_a_fail_verdict_with_json
            test_ezplay.EzplayTest.test_crashing_core_is_a_crash_verdict_not_a_dead_harness
    WORKING_DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR}/test)
  set_tests_properties(ezplay_bad_content PROPERTIES
    ENVIRONMENT "EZPLAY_BUILD_DIR=${CMAKE_CURRENT_BINARY_DIR}")
endif()

# P6 exit-code contract: proves crash_libretro still faults on demand and that
# a real signal death is classified as exit 9 (kCrashExitCode), the mapping
# test_core_boot.c already uses. Until this existed the fixture was built and
# never run, so `ctest` could not have told a maintainer it had rotted.
# POSIX-only: needs fork()/WIFSIGNALED to isolate the faulting grandchild.
add_executable(test_crash_signal test/test_crash_signal.c)
target_link_libraries(test_crash_signal PRIVATE ezcore_runtime)
target_include_directories(test_crash_signal PRIVATE include)
add_dependencies(test_crash_signal crash_libretro)

# P6 (crash containment): the helper process that hosts one core session, so a core
# crash ends that process instead of the app. Links the unchanged runtime.
add_executable(ezcore_core_host
  host/ezcore_core_host.c
  host/ezcore_engine.c
  host/ezcore_engine_libretro.c
  host/ezcore_engine_synthetic.c
)
target_link_libraries(ezcore_core_host PRIVATE ezcore_runtime)
target_include_directories(ezcore_core_host PRIVATE include host src)
# Finds libezcore_runtime beside itself, in the build tree and in a release
# bundle alike (release.sh ships the two side by side).
if(APPLE)
  set_target_properties(ezcore_core_host PROPERTIES
    BUILD_RPATH "@loader_path" INSTALL_RPATH "@loader_path")
elseif(UNIX)
  set_target_properties(ezcore_core_host PROPERTIES
    BUILD_RPATH "$ORIGIN" INSTALL_RPATH "$ORIGIN")
endif()

# Drives the host over its pipe protocol: a good core end to end, a core that
# faults mid-frame (only the host dies), and the host exiting when its input
# closes. Both platforms spawn the host as a separate process (fork/exec on
# POSIX, CreateProcess on Windows); see the comment at the top of the test.
add_executable(test_core_host test/test_core_host.c)
target_include_directories(test_core_host PRIVATE test)
add_dependencies(test_core_host ezcore_core_host synth_libretro crash_libretro
  synth_no_save_libretro)

# Generic engine host (Tier 2): the SAME wire protocol, a non-libretro engine
# selected by --engine=synthetic. Spawns the host the same way as
# test_core_host, on both platforms.
add_executable(test_engine_host test/test_engine_host.c)
target_include_directories(test_engine_host PRIVATE test)
add_dependencies(test_engine_host ezcore_core_host)

# crash_signal_exit_code stays POSIX-only: it asserts WIFSIGNALED and
# WTERMSIG == SIGSEGV, which Windows has no equivalent of (a fault is an
# exit code there, not a signal). The host tests below DO run everywhere.
if(NOT WIN32)
  add_test(NAME crash_signal_exit_code
    COMMAND test_crash_signal
    $<TARGET_FILE:crash_libretro>)
endif()
add_test(NAME core_host_contains_crash
  COMMAND test_core_host
  $<TARGET_FILE:ezcore_core_host>
  $<TARGET_FILE:synth_libretro>
  $<TARGET_FILE:crash_libretro>
  $<TARGET_FILE:synth_no_save_libretro>)
# The host is told where a core's own files go, as the app tells it: absolute
# folders under the test's build tree, never the working directory.
set_tests_properties(core_host_contains_crash PROPERTIES
  ENVIRONMENT "EZCORE_TEST_DIRS=${CMAKE_CURRENT_BINARY_DIR}/core_host_dirs")
add_test(NAME engine_host_generic_protocol
  COMMAND test_engine_host $<TARGET_FILE:ezcore_core_host>)

# Boot tests for cores that have test ROMs available.
# Fixture-gated: skipped when native/test-roms/ is absent (fresh clones, CI
# without fixtures). Core tree follows the host platform:
# macos-arm64 -> native/cores, everything else -> native/cores-<plat>-<arch>
# (matches core_platform.sh OUT_DIR). Suffix follows the host platform
# (.so/.dylib/.dll).
if(CMAKE_HOST_SYSTEM_NAME STREQUAL "Darwin")
  set(EZCORE_CORES_ROOT "${CMAKE_SOURCE_DIR}/../native/cores")
else()
  execute_process(COMMAND uname -m OUTPUT_VARIABLE EZCORE_HOST_ARCH
                  OUTPUT_STRIP_TRAILING_WHITESPACE)
  # Match core_platform.sh naming: linux x64 -> cores-linux-x64
  set(EZCORE_HOST_PLAT "${CMAKE_HOST_SYSTEM_NAME}")
  if(EZCORE_HOST_ARCH STREQUAL "x86_64")
    set(EZCORE_HOST_ARCH "x64")
  elseif(EZCORE_HOST_ARCH STREQUAL "aarch64")
    set(EZCORE_HOST_ARCH "arm64")
  endif()
  string(TOLOWER "${EZCORE_HOST_PLAT}" EZCORE_HOST_PLAT)
  set(EZCORE_CORES_ROOT
      "${CMAKE_SOURCE_DIR}/../native/cores-${EZCORE_HOST_PLAT}-${EZCORE_HOST_ARCH}")
endif()
if(EXISTS "${CMAKE_SOURCE_DIR}/../native/test-roms/cpu_instrs.gb" AND
   EXISTS "${EZCORE_CORES_ROOT}/pocketbit/pocketbit_libretro${CMAKE_SHARED_LIBRARY_SUFFIX}")
  add_test(NAME boot_pocketbit COMMAND test_core_boot
    "${EZCORE_CORES_ROOT}/pocketbit/pocketbit_libretro${CMAKE_SHARED_LIBRARY_SUFFIX}"
    "${CMAKE_SOURCE_DIR}/../native/test-roms/cpu_instrs.gb")
endif()
if(EXISTS "${CMAKE_SOURCE_DIR}/../native/test-roms/test.gba" AND
   EXISTS "${EZCORE_CORES_ROOT}/advancebit/advancebit_libretro${CMAKE_SHARED_LIBRARY_SUFFIX}")
  add_test(NAME boot_advancebit COMMAND test_core_boot
    "${EZCORE_CORES_ROOT}/advancebit/advancebit_libretro${CMAKE_SHARED_LIBRARY_SUFFIX}"
    "${CMAKE_SOURCE_DIR}/../native/test-roms/test.gba")
endif()
if(EXISTS "${CMAKE_SOURCE_DIR}/../native/test-roms/ezcore_nes_minimal.nes" AND
   EXISTS "${EZCORE_CORES_ROOT}/nesbyte/nesbyte_libretro${CMAKE_SHARED_LIBRARY_SUFFIX}")
  add_test(NAME boot_nesbyte COMMAND test_core_boot
    "${EZCORE_CORES_ROOT}/nesbyte/nesbyte_libretro${CMAKE_SHARED_LIBRARY_SUFFIX}"
    "${CMAKE_SOURCE_DIR}/../native/test-roms/ezcore_nes_minimal.nes")
endif()
# BIOS-free PS2: Play! ui_libretro (DualVU) boots an ELF without any user
# BIOS. lwx-ps2-guncon-range.elf is CC0 homebrew (kblood/LibretroWebXR) built
# with ps2sdk; it draws a 640x448 target/crosshair from the first frame.
if(EXISTS "${CMAKE_SOURCE_DIR}/../native/test-roms/ps2/lwx-ps2-guncon-range.elf")
  add_test(NAME boot_dualvu COMMAND test_core_boot
    "${EZCORE_CORES_ROOT}/dualvu/dualvu_libretro${CMAKE_SHARED_LIBRARY_SUFFIX}"
    "${CMAKE_SOURCE_DIR}/../native/test-roms/ps2/lwx-ps2-guncon-range.elf")
endif()

# Evidence gate (2026-11-22): a boot is only claimable twice when the FRAME is
# reproduced, not just the exit code. Earlier evidence runs compared exit codes
# and never captured the second frame, so a renderer that paints a different
# picture every boot still counted as reproducible. This test enforces the
# stronger contract on the harness:
# two runs must print the same frame SHA-256, that hash must equal SHA-256 over
# the stored PPM's RGB bytes, and an unwritable capture destination must be
# exit 7 (a loud evidence failure, never a silent skip). Fixture-gated exactly
# like boot_nesbyte so a fresh clone skips it rather than failing.
if(PYTHON3_EXECUTABLE AND
   EXISTS "${CMAKE_SOURCE_DIR}/../native/test-roms/ezcore_nes_minimal.nes" AND
   EXISTS "${EZCORE_CORES_ROOT}/nesbyte/nesbyte_libretro${CMAKE_SHARED_LIBRARY_SUFFIX}")
  add_test(NAME frame_hash_reproducible
    COMMAND ${PYTHON3_EXECUTABLE}
            ${CMAKE_CURRENT_SOURCE_DIR}/test/test_frame_reproducibility.py
            $<TARGET_FILE:test_core_boot>
            "${EZCORE_CORES_ROOT}/nesbyte/nesbyte_libretro${CMAKE_SHARED_LIBRARY_SUFFIX}"
            "${CMAKE_SOURCE_DIR}/../native/test-roms/ezcore_nes_minimal.nes"
            ${CMAKE_CURRENT_BINARY_DIR}/frame-evidence)
endif()

# Debug player (runtime/tools/ezview): one core in a window or headless, driven
# over stdin. Default OFF, so app and CI builds fetch nothing and link nothing
# new; turning it on fetches SDL3 at configure time.
option(EZCORE_BUILD_EZVIEW "Build the ezview debug player (fetches SDL3)" OFF)
if(EZCORE_BUILD_EZVIEW)
  add_subdirectory(tools/ezview)
endif()
