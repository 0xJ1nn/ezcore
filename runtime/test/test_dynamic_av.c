// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* test_dynamic_av.c -- the runtime follows a core's mid-session AV changes.
 *
 * Cores change their picture size, aspect, frame rate or orientation while a
 * game runs: NES and Atari 2600 overscan, PlayStation resolution switches,
 * vertical arcade games. libretro reports each change through an environment
 * call (SET_GEOMETRY, SET_SYSTEM_AV_INFO, SET_ROTATION) and asks the frontend
 * for two values of its own (GET_OVERSCAN, GET_TARGET_REFRESH_RATE). A frontend
 * that declines them keeps the geometry it read once at load, so the picture
 * is cropped, stretched or sideways for the rest of the session.
 *
 * The synthetic core renders 256x240 at 60 fps and, on its fourth frame,
 * reports 192x160 at 50 fps through both SET_GEOMETRY and SET_SYSTEM_AV_INFO,
 * asks the frontend for overscan and its target refresh rate, and requests a
 * 90-degree rotation. Three frames later it changes only the aspect, and
 * three after that only the rotation. Its retro_get_system_av_info keeps
 * returning the initial values on purpose: a frontend must follow the
 * environment calls, not the core's getter.
 *
 * Exit: 0 = pass, 1-9 = step that failed.
 */
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "ezcore_runtime.h"
#include "ezcore_video_texture.h"

#define CHECK(cond, msg)                                                       \
  do {                                                                         \
    if (!(cond)) {                                                             \
      fprintf(stderr, "FAIL: %s\n", msg);                                       \
      return 1;                                                                \
    } else {                                                                   \
      printf("ok: %s\n", msg);                                                  \
    }                                                                          \
  } while (0)

int main(int argc, char **argv) {
  if (argc < 2) {
    fprintf(stderr, "usage: test_dynamic_av <synth_dynamic_av core>\n");
    return 9;
  }
  char err[512] = {0};
  ezcore_session *s = ezcore_load(argv[1], err, sizeof(err));
  CHECK(s != NULL, "dynamic-AV core loads");
  CHECK(ezcore_init(s), "init ok");
  CHECK(ezcore_load_game(s, "/dev/null", NULL, 0), "load_game ok");

  /* Before the switch, the geometry the core reported at load. */
  unsigned w = 0, h = 0;
  double fps = 0.0, aspect = 0.0;
  ezcore_system_geometry(s, &w, &h, &fps);
  CHECK(w == 256 && h == 240, "initial base geometry is 256x240");
  CHECK(fps == 60.0, "initial frame rate is 60 fps");
  CHECK(ezcore_rotation(s) == 0, "initial rotation is 0");

  /* Frame 3 is the switch: both AV calls, the two queries and the rotation. */
  unsigned fw = 0, fh = 0;
  for (int i = 0; i < 4; i++) ezcore_run_frame(s);
  ezcore_frame_size(s, &fw, &fh);
  CHECK(fw == 192 && fh == 160, "frame size follows the core's new video size");

  ezcore_system_geometry(s, &w, &h, &fps);
  CHECK(w == 192 && h == 160, "base geometry follows SET_SYSTEM_AV_INFO");
  CHECK(fps == 50.0, "frame rate follows SET_SYSTEM_AV_INFO");

  ezcore_aspect_ratio(s, &aspect);
  CHECK(aspect > 1.19 && aspect < 1.21, "aspect follows SET_SYSTEM_AV_INFO");

  CHECK(ezcore_rotation(s) == 1, "rotation follows SET_ROTATION");

  /* The two queries a core makes for itself are answered by the frontend. */
  ezcore_av_query_answers answers;
  memset(&answers, 0, sizeof(answers));
  CHECK(ezcore_last_av_answers(s, &answers), "AV answers are recorded");
  CHECK(answers.overscan_asked, "the core asked whether to use overscan");
  CHECK(answers.overscan, "overscan is on: nothing the core draws is cropped");
  CHECK(answers.refresh_asked, "the core asked for the target refresh rate");
  CHECK(answers.target_refresh_rate == 60.0f,
        "target refresh rate is the frontend's 60 Hz");

  /* Aspect only: the same size, a different ratio. */
  for (int i = 0; i < 3; i++) ezcore_run_frame(s);
  ezcore_system_geometry(s, &w, &h, &fps);
  ezcore_aspect_ratio(s, &aspect);
  CHECK(w == 192 && h == 160, "the second SET_GEOMETRY keeps the size");
  CHECK(aspect > 1.49 && aspect < 1.51, "aspect follows the second SET_GEOMETRY");

  /* Rotation only: libretro.h says 1 means 90 degrees counter-clockwise. */
  for (int i = 0; i < 3; i++) ezcore_run_frame(s);
  CHECK(ezcore_rotation(s) == 3, "the second SET_ROTATION replaces the first");

  /* The texture path keeps the frame's own size: rotation is a property the
   * display applies, not something that resizes or rewrites the buffer. */
  ezcore_video_texture *texture = ezcore_video_texture_create();
  CHECK(texture != NULL, "texture bridge created");
  CHECK(ezcore_video_texture_publish_session(texture, s),
        "texture publishes the current frame");
  ezcore_video_texture_stats stats;
  ezcore_video_texture_stats_get(texture, &stats);
  CHECK(stats.width == 192 && stats.height == 160,
        "texture keeps the frame's own size; rotation is a display property");
  ezcore_video_texture_destroy(texture);

  /* A reset clears the rotation and re-reads the core's AV info: a core that
   * never asks again must not stay rotated, and a core that changed its rate
   * must not keep the old pacing. */
  ezcore_reset(s);
  CHECK(ezcore_rotation(s) == 0, "reset clears the rotation");
  ezcore_system_geometry(s, &w, &h, &fps);
  CHECK(w == 256 && h == 240 && fps == 60.0,
        "reset returns to the core's reported AV info");

  ezcore_unload(s);
  printf("\nALL DYNAMIC AV TESTS PASSED\n");
  return 0;
}
